//! Content digests of file sets, memoized in memory and on disk.
//!
//! Three tiers, hottest first:
//!
//! 1. **The process memo** — path list to the stamps and digest it produced.
//! 2. **The durable stamp store** — one atomically-written file per path list
//!    under a caller-supplied cache directory, holding a stamp over the paths
//!    and fingerprints plus the content digest. A stamp mismatch falls through
//!    to the full hash pass; a warm process only `stat`s the files.
//! 3. **The full hash pass** — SHA-256 of every file, combined in order over
//!    the path bytes and the per-file hashes.
//!
//! The stamp is a shortcut to the same digest, never a substitute: a file
//! rewritten without touching its mtime or size is the one blind spot, the same
//! trade-off make and ninja make. A file under the Nix store is stamped by its
//! path hash instead, which moves with the content by construction.

use std::{
    collections::HashMap,
    fs::File,
    io::Read as _,
    path::{Path, PathBuf},
    sync::{
        Mutex,
        atomic::{AtomicU64, Ordering},
    },
};

use derive_more::{Display, Error};
use rayon::prelude::*;
use sha2::{Digest as _, Sha256};

use crate::{
    digest::{Digest, hex_digest, push_field},
    fingerprint::{self, Fingerprint, FingerprintError},
};

/// The shape of the content hash, the stamp, and the durable file.
///
/// Bump when [`hash_files`] or [`Fingerprint`](crate::Fingerprint) encoding
/// changes shape, so an old stamp can never answer a new hash pass with an old
/// digest.
const DOMAIN: &[u8] = b"common-nix-store file-digest v1";

/// Bytes in one durable entry: a 32-byte stamp and a 32-byte digest.
const ENTRY_LEN: usize = 64;

/// Counter for atomic write temp names.
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Why a file set could not be digested.
#[derive(Debug, Display, Error)]
pub enum FileDigestError {
    /// A file could not be fingerprinted.
    #[display("{source}")]
    Fingerprint {
        /// The underlying fingerprint error.
        #[error(source)]
        source: FingerprintError,
    },
    /// A path could not be resolved to its canonical location.
    #[display("cannot resolve {path}")]
    Canonicalize {
        /// The failing path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
    /// A file could not be opened or read.
    #[display("cannot read {path}")]
    Read {
        /// The failing path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
}

impl From<FingerprintError> for FileDigestError {
    fn from(source: FingerprintError) -> Self {
        Self::Fingerprint { source }
    }
}

/// One memo entry: the stamps a digest was computed under, and the digest.
#[derive(Debug)]
struct MemoEntry {
    fingerprints: Vec<Fingerprint>,
    digest: Digest,
}

/// A process-local and durable content-digest memo for file sets.
///
/// `cache_dir` is the caller's application cache directory; the crate never
/// chooses a user-visible directory or environment variable.
#[derive(Debug)]
pub struct FileDigestCache {
    dir: PathBuf,
    memo: Mutex<HashMap<Vec<PathBuf>, MemoEntry>>,
}

impl FileDigestCache {
    /// Open a digest memo rooted at `cache_dir`.
    #[must_use]
    pub fn new(cache_dir: impl Into<PathBuf>) -> Self {
        Self {
            dir: cache_dir.into(),
            memo: Mutex::new(HashMap::new()),
        }
    }

    /// The cache directory this memo writes its durable stamps under.
    #[must_use]
    pub fn cache_dir(&self) -> &Path {
        &self.dir
    }

    /// The content digest of `files`, in the order given.
    ///
    /// Paths are canonicalized before keying, so a relative path alias reaches
    /// the same memo entry only when it names the same file.
    ///
    /// # Errors
    ///
    /// Returns [`FileDigestError`] when a path cannot be resolved, fingerprinted
    /// or read.
    pub fn digest(&self, files: &[PathBuf]) -> Result<Digest, FileDigestError> {
        let files = canonicalize_paths(files)?;
        loop {
            let stamps = fingerprint::of_paths(&files)?;
            if let Some(digest) = self.memo_get(&files, &stamps) {
                return Ok(digest);
            }
            if let Some(digest) = load_stored(&self.dir, &files, &stamps) {
                self.memo_put(&files, &stamps, digest);
                return Ok(digest);
            }
            let digest = hash_canonical_files(&files)?;
            // A file edited while the hash ran must not be stored under the
            // stamps it was read before.
            if fingerprint::of_paths(&files)? != stamps {
                continue;
            }
            store_stored(&self.dir, &files, &stamps, digest);
            self.memo_put(&files, &stamps, digest);
            return Ok(digest);
        }
    }

    /// The memoized digest, when the stamps still match.
    fn memo_get(&self, files: &[PathBuf], stamps: &[Fingerprint]) -> Option<Digest> {
        let guard = self.memo.lock().ok()?;
        guard
            .get(files)
            .filter(|entry| entry.fingerprints.as_slice() == stamps)
            .map(|entry| entry.digest)
    }

    /// Remember a digest for this process.
    fn memo_put(&self, files: &[PathBuf], stamps: &[Fingerprint], digest: Digest) {
        let Ok(mut guard) = self.memo.lock() else {
            return;
        };
        guard.insert(
            files.to_vec(),
            MemoEntry {
                fingerprints: stamps.to_vec(),
                digest,
            },
        );
    }
}

/// The content digest of `files`, without memoization.
///
/// The digest covers the ordered canonical path bytes and each file's content
/// hash. A missing or unreadable file is an error; the caller decides whether
/// that means running uncached or failing.
///
/// # Errors
///
/// Returns [`FileDigestError`] when a path cannot be resolved, or a file cannot
/// be opened or read.
pub fn hash_files(files: &[PathBuf]) -> Result<Digest, FileDigestError> {
    let files = canonicalize_paths(files)?;
    hash_canonical_files(&files)
}

/// Resolve every input path once so the memo and stamp name files, not spellings.
fn canonicalize_paths(files: &[PathBuf]) -> Result<Vec<PathBuf>, FileDigestError> {
    files
        .iter()
        .map(|path| {
            path.canonicalize()
                .map_err(|source| FileDigestError::Canonicalize {
                    path: path.display().to_string(),
                    source,
                })
        })
        .collect()
}

/// The content digest over already-canonical paths.
fn hash_canonical_files(files: &[PathBuf]) -> Result<Digest, FileDigestError> {
    let content_hashes: Vec<[u8; 32]> = files
        .par_iter()
        .map(|path| hash_file(path))
        .collect::<Result<_, _>>()?;
    let mut hasher = Sha256::new();
    push_field(&mut hasher, DOMAIN);
    for (path, content_hash) in files.iter().zip(content_hashes) {
        push_field(&mut hasher, path.as_os_str().as_encoded_bytes());
        push_field(&mut hasher, &content_hash);
    }
    let bytes: [u8; 32] = hasher.finalize().into();
    Ok(Digest::from(bytes))
}

/// SHA-256 of one file's bytes.
fn hash_file(path: &Path) -> Result<[u8; 32], FileDigestError> {
    let mut file = File::open(path).map_err(|source| FileDigestError::Read {
        path: path.display().to_string(),
        source,
    })?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0_u8; 1 << 16];
    loop {
        let read = file
            .read(&mut buffer)
            .map_err(|source| FileDigestError::Read {
                path: path.display().to_string(),
                source,
            })?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hasher.finalize().into())
}

/// The digest naming this path list's durable stamp file.
fn path_key(files: &[PathBuf]) -> Digest {
    let mut hasher = Sha256::new();
    push_field(&mut hasher, DOMAIN);
    push_field(&mut hasher, b"paths");
    for file in files {
        push_field(&mut hasher, file.as_os_str().as_encoded_bytes());
    }
    let bytes: [u8; 32] = hasher.finalize().into();
    Digest::from(bytes)
}

/// The stamp a durable file must carry to announce these exact inputs.
fn stamp_of(files: &[PathBuf], stamps: &[Fingerprint]) -> Digest {
    let mut hasher = Sha256::new();
    push_field(&mut hasher, DOMAIN);
    push_field(&mut hasher, b"stamp");
    for file in files {
        push_field(&mut hasher, file.as_os_str().as_encoded_bytes());
    }
    for stamp in stamps {
        push_field(&mut hasher, &stamp.encode());
    }
    let bytes: [u8; 32] = hasher.finalize().into();
    Digest::from(bytes)
}

/// The durable file's path for `files`.
fn stored_path(dir: &Path, files: &[PathBuf]) -> PathBuf {
    dir.join(hex_digest(path_key(files).as_bytes()))
}

/// The stored digest, when the file's stamp still matches.
fn load_stored(dir: &Path, files: &[PathBuf], stamps: &[Fingerprint]) -> Option<Digest> {
    let bytes = std::fs::read(stored_path(dir, files)).ok()?;
    let bytes: [u8; ENTRY_LEN] = bytes.try_into().ok()?;
    let (stored_stamp, stored_digest) = bytes.split_at(32);
    if stored_stamp != stamp_of(files, stamps).as_bytes() {
        return None;
    }
    let digest: [u8; 32] = stored_digest.try_into().ok()?;
    Some(Digest::from(digest))
}

/// Best-effort durable stamp write: a failure only costs the next process one
/// hash pass.
fn store_stored(dir: &Path, files: &[PathBuf], stamps: &[Fingerprint], digest: Digest) {
    if std::fs::create_dir_all(dir).is_err() {
        return;
    }
    let path = stored_path(dir, files);
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("entry");
    let counter = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let temporary = dir.join(format!(".{name}.tmp-{}-{counter}", std::process::id()));
    let mut bytes = Vec::with_capacity(ENTRY_LEN);
    bytes.extend_from_slice(stamp_of(files, stamps).as_bytes());
    bytes.extend_from_slice(digest.as_bytes());
    if std::fs::write(&temporary, &bytes).is_err() {
        let _ = std::fs::remove_file(&temporary);
        return;
    }
    if std::fs::rename(&temporary, &path).is_err() {
        let _ = std::fs::remove_file(&temporary);
    }
}

#[cfg(test)]
mod tests {
    use super::{FileDigestCache, hash_files};

    fn scratch(tag: &str) -> std::path::PathBuf {
        let dir =
            std::env::temp_dir().join(format!("common-file-digest-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn content_and_order_move_the_digest() {
        let dir = scratch("hash");
        let one = dir.join("one.csv");
        let two = dir.join("two.csv");
        std::fs::write(&one, b"a").unwrap();
        std::fs::write(&two, b"b").unwrap();
        let left = hash_files(&[one.clone(), two.clone()]).unwrap();
        let reordered = hash_files(&[two, one.clone()]).unwrap();
        assert_ne!(left, reordered);

        std::fs::write(&one, b"changed").unwrap();
        let changed = hash_files(&[one, dir.join("two.csv")]).unwrap();
        assert_ne!(left, changed);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_window_reuses_its_stamp_and_invalidates_on_edit() {
        let dir = scratch("cache");
        let source = dir.join("ticks.csv");
        let cache_dir = dir.join("cache");
        std::fs::write(&source, b"one\n").unwrap();
        let files = vec![source.clone()];

        let cache = FileDigestCache::new(&cache_dir);
        let first = cache.digest(&files).unwrap();
        assert_eq!(cache.digest(&files).unwrap(), first);
        let stored = std::fs::read_dir(&cache_dir).unwrap().count();
        assert_eq!(stored, 1, "one file per path list");

        let second = FileDigestCache::new(&cache_dir);
        assert_eq!(second.digest(&files).unwrap(), first, "durable stamp hits");

        std::fs::write(&source, b"one\ntwo\n").unwrap();
        let changed = second.digest(&files).unwrap();
        assert_ne!(first, changed);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn path_aliases_reach_the_same_digest() {
        let dir = scratch("alias");
        let source = dir.join("ticks.csv");
        std::fs::write(&source, b"ticks\n").unwrap();
        let alias = dir.join(".").join("ticks.csv");
        assert_eq!(
            hash_files(std::slice::from_ref(&source)).unwrap(),
            hash_files(std::slice::from_ref(&alias)).unwrap()
        );
        let cache = FileDigestCache::new(dir.join("cache"));
        let first = cache.digest(std::slice::from_ref(&source)).unwrap();
        assert_eq!(cache.digest(&[alias]).unwrap(), first);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_corrupt_durable_stamp_is_a_miss() {
        let dir = scratch("corrupt");
        let source = dir.join("ticks.csv");
        let cache_dir = dir.join("cache");
        std::fs::write(&source, b"ticks").unwrap();
        let files = vec![source];

        let cache = FileDigestCache::new(&cache_dir);
        let digest = cache.digest(&files).unwrap();
        let stored = std::fs::read_dir(&cache_dir)
            .unwrap()
            .next()
            .unwrap()
            .unwrap()
            .path();
        std::fs::write(&stored, b"not a stamp").unwrap();

        let fresh = FileDigestCache::new(&cache_dir);
        assert_eq!(fresh.digest(&files).unwrap(), digest);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
