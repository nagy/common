//! The Nix store as a cache's address space.
//!
//! A cache entry is a store path the cache names itself: the entry's key is the
//! inner digest of an input-addressed store path, so a reader derives the path
//! and asks the file system whether it exists. No index, no enumeration, no
//! ref bookkeeping. A plain file can instead be stored content-addressed, where
//! Nix derives the path from the file's bytes and the entry name.
//! Three properties come with the store:
//!
//! - **A path appears whole.** The daemon restores the NAR, checks its hash and
//!   size, and registers the path only at the end, so "the file exists" means
//!   "the entry is complete".
//! - **A path never changes.** A reader may map it and keep the mapping; a
//!   collector that unlinks the entry leaves the open mapping valid.
//! - **Nothing here prunes.** Entries are unrooted, so the user's own
//!   `nix store gc` reclaims them.
//!
//! Reading needs no daemon: [`Store::map`] and [`Store::read`] are plain file
//! system calls. Writing does, because neither an input-addressed nor a
//! content-addressed path is something a client can hand the store by copying a
//! file into it.

use std::{
    fs::{File, OpenOptions},
    io::{ErrorKind, Write as _},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use derive_more::{AsRef, Display, Error};
use hallmark::{
    hash::Hash,
    store_path::{ContentAddress, StoreDir, StorePath as HallmarkStorePath},
};
use memmap2::Mmap;
use sha2::{Digest as _, Sha256};

use crate::digest::Digest;

mod daemon;

/// The store directory used when `NIX_STORE_DIR` is unset.
const DEFAULT_STORE_DIR: &str = "/nix/store";

/// The store-path kind every cache entry is addressed under.
const KIND: &str = "output:out";

/// Counter for atomic write temp names inside one process.
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Longest name Nix accepts in a store path.
const MAX_NAME_LEN: usize = 211;

/// Directory of the local store, honouring `$NIX_STORE_DIR`.
#[must_use]
pub fn store_dir() -> PathBuf {
    std::env::var_os("NIX_STORE_DIR")
        .filter(|dir| !dir.is_empty())
        .map_or_else(|| PathBuf::from(DEFAULT_STORE_DIR), PathBuf::from)
}

/// Why a store directory cannot be used.
#[derive(Debug, Clone, PartialEq, Eq, Display, Error)]
pub enum StoreRootError {
    /// The directory is not UTF-8, which a Nix store path requires.
    #[display("the store directory is not valid UTF-8")]
    NotUtf8,
    /// The directory is not an absolute canonical path.
    #[display("the store directory {path} is not a canonical absolute path")]
    Invalid {
        /// The rejected directory.
        path: String,
    },
}

/// Why a string is not a valid store entry name.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Display, Error)]
pub enum InvalidEntryName {
    /// An entry name may not be empty.
    #[display("a store entry name cannot be empty")]
    Empty,
    /// An entry name may not exceed the Nix limit.
    #[display("a store entry name is at most 211 bytes, got {len} bytes")]
    TooLong {
        /// The rejected length in bytes.
        len: usize,
    },
    /// An entry name may contain only the Nix store-name alphabet.
    #[display("a store entry name contains invalid byte {byte:#04x}")]
    InvalidByte {
        /// The first rejected byte.
        byte: u8,
    },
    /// Nix reserves `.` and `..`, including as the first dash-separated part.
    #[display("a store entry name may not be '.' or '..' or start with one before a dash")]
    Reserved,
}

/// A validated Nix store entry name.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Display, AsRef)]
#[display("{_0}")]
#[as_ref(str)]
pub struct EntryName(String);

impl EntryName {
    /// Validate `raw` as a Nix store entry name.
    ///
    /// # Errors
    ///
    /// Returns [`InvalidEntryName`] when the name is empty, longer than 211
    /// bytes, contains a byte outside the store-name alphabet, or is a dot
    /// component Nix rejects.
    pub fn new(raw: &str) -> Result<Self, InvalidEntryName> {
        if raw.is_empty() {
            return Err(InvalidEntryName::Empty);
        }
        if raw.len() > MAX_NAME_LEN {
            return Err(InvalidEntryName::TooLong { len: raw.len() });
        }
        if let Some(byte) = raw.bytes().find(|byte| !is_name_byte(*byte)) {
            return Err(InvalidEntryName::InvalidByte { byte });
        }
        if raw == "."
            || raw == ".."
            || raw
                .split_once('-')
                .is_some_and(|(first, _)| first == "." || first == "..")
        {
            return Err(InvalidEntryName::Reserved);
        }
        Ok(Self(raw.to_owned()))
    }

    /// Turn an arbitrary string into a valid entry name.
    ///
    /// Invalid bytes become `-`, a leading `.` becomes `_`, the name is
    /// truncated to 211 bytes, and an empty result becomes `_`.
    #[must_use]
    pub fn sanitize(raw: &str) -> Self {
        let mut name: String = raw
            .bytes()
            .map(|byte| {
                if is_name_byte(byte) {
                    char::from(byte)
                } else {
                    '-'
                }
            })
            .collect();
        if name.starts_with('.') {
            name.replace_range(..1, "_");
        }
        name.truncate(MAX_NAME_LEN);
        if name.is_empty() {
            name.push('_');
        }
        Self(name)
    }

    /// The validated name.
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

const fn is_name_byte(byte: u8) -> bool {
    matches!(
        byte,
        b'0'..=b'9' | b'A'..=b'Z' | b'a'..=b'z' | b'+' | b'-' | b'_' | b'?' | b'=' | b'.'
    )
}

/// A validated store path.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Display, AsRef)]
#[display("{_0}")]
#[as_ref(str)]
pub struct StorePath(HallmarkStorePath);

impl StorePath {
    /// The path as a string.
    #[must_use]
    pub fn as_str(&self) -> &str {
        self.0.as_str()
    }

    /// The path as a filesystem path.
    #[must_use]
    pub fn as_path(&self) -> &Path {
        Path::new(self.0.as_str())
    }
}

impl AsRef<Path> for StorePath {
    fn as_ref(&self) -> &Path {
        self.as_path()
    }
}

/// How a [`Store`] reaches the store when writing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum WriteMode {
    /// Through the Nix daemon, the only way to register a path we named.
    Daemon,
    /// Straight to the file. Tests and relocated stores only.
    Direct,
}

/// The cache's view of a store: the directory paths are resolved in, plus how
/// a write reaches it.
#[derive(Debug, Clone)]
pub struct Store {
    root: StoreDir,
    mode: WriteMode,
}

impl Store {
    /// The local store, or `None` when Nix is not installed.
    ///
    /// Discovery only: a consumer that wants an enable switch applies it before
    /// constructing the store. The daemon is used for `/nix/store`; a relocated
    /// store directory is written directly.
    #[must_use]
    pub fn nix() -> Option<Self> {
        let root = store_dir();
        if !root.is_dir() {
            return None;
        }
        let root = store_root(&root).ok()?;
        let mode = if root.as_str() == DEFAULT_STORE_DIR {
            WriteMode::Daemon
        } else {
            WriteMode::Direct
        };
        Some(Self { root, mode })
    }

    /// A store rooted at `root`, writing straight to the file system.
    ///
    /// For tests and for a store on a scratch directory: no daemon is
    /// consulted, so no collector knows these paths.
    ///
    /// # Errors
    ///
    /// Returns [`StoreRootError`] when `root` is not UTF-8 or not an absolute
    /// canonical path.
    pub fn at(root: impl Into<PathBuf>) -> Result<Self, StoreRootError> {
        let root = store_root(&root.into())?;
        Ok(Self {
            root,
            mode: WriteMode::Direct,
        })
    }

    /// The store directory this handle resolves paths in.
    #[must_use]
    pub fn root(&self) -> &Path {
        Path::new(self.root.as_str())
    }

    /// The store path for `key` and `name`.
    ///
    /// `key` is the entry's SHA-256 key and `name` is the human-facing entry
    /// name hashed into the path. Both are validated before they arrive, so the
    /// derived path is always a valid Nix store path.
    ///
    /// # Panics
    ///
    /// Never: [`EntryName`] and [`StoreDir`] validate every input Nix checks.
    #[must_use]
    pub fn path(&self, key: &Digest, name: &EntryName) -> StorePath {
        let Ok(path) = self
            .root
            .make_store_path(KIND, key.as_bytes(), name.as_str())
        else {
            unreachable!("validated store inputs cannot fail path construction");
        };
        StorePath(path)
    }

    /// The content-addressed store path for a file holding `bytes` under
    /// `name`.
    ///
    /// The content address hashes the file bytes directly (Nix's flat method),
    /// so the same bytes under the same name always name one path.
    ///
    /// # Panics
    ///
    /// Never: [`EntryName`] and [`StoreDir`] validate every input Nix checks.
    #[must_use]
    pub fn content_addressed_path(&self, name: &EntryName, bytes: &[u8]) -> StorePath {
        content_addressed_path_in(&self.root, &content_address(bytes), name)
    }

    /// Whether `path` exists as a regular file in this store.
    #[must_use]
    pub fn exists(&self, path: &StorePath) -> bool {
        path.as_path().is_file()
    }

    /// The bytes of a cache entry, or `None` when it is absent or empty.
    ///
    /// # Errors
    ///
    /// Returns [`ReadError`] when the path exists but cannot be read.
    pub fn read(&self, path: &StorePath) -> Result<Option<Vec<u8>>, ReadError> {
        match std::fs::read(path.as_path()) {
            Ok(bytes) if bytes.is_empty() => Ok(None),
            Ok(bytes) => Ok(Some(bytes)),
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
            Err(source) => Err(ReadError::Read {
                path: path.to_string(),
                source,
            }),
        }
    }

    /// A cache entry mapped read-only, or `None` when it is absent or empty.
    ///
    /// The mapping borrows nothing from this handle and stays valid if the path
    /// is unlinked afterwards: a store path is never rewritten, and a collector
    /// that removes one only drops a directory entry.
    ///
    /// # Errors
    ///
    /// Returns [`ReadError`] when the path exists but cannot be opened, stated
    /// or mapped.
    #[allow(
        unsafe_code,
        reason = "mapping a file read-only is the one unsafe call in the crate; the store never \
                  rewrites a path, so the mapping cannot be invalidated"
    )]
    pub fn map(&self, path: &StorePath) -> Result<Option<Mapping>, ReadError> {
        let file = match File::open(path.as_path()) {
            Ok(file) => file,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
            Err(source) => {
                return Err(ReadError::Open {
                    path: path.to_string(),
                    source,
                });
            }
        };
        let metadata = file.metadata().map_err(|source| ReadError::Open {
            path: path.to_string(),
            source,
        })?;
        if metadata.len() == 0 {
            return Ok(None);
        }
        // SAFETY: the mapping is read-only, and a store path is immutable for
        // as long as it exists.
        let mapping = unsafe { Mmap::map(&file) }.map_err(|source| ReadError::Map {
            path: path.to_string(),
            source,
        })?;
        Ok(Some(Mapping(mapping)))
    }

    /// Store `bytes` as a flat content-addressed file named `name`, answering
    /// the store path it landed on.
    ///
    /// The path comes from the bytes and the name, so a repeated write of the
    /// same bytes is a no-op at the same path. Writing different bytes at the
    /// same path can only be a hash collision or a damaged entry and is a
    /// [`WriteError::Conflict`].
    ///
    /// # Errors
    ///
    /// Returns [`WriteError`] when the entry cannot be written or conflicts
    /// with an existing entry.
    pub fn write_content_addressed(
        &self,
        name: &EntryName,
        bytes: &[u8],
    ) -> Result<StorePath, WriteError> {
        let content_address = content_address(bytes);
        let path = content_addressed_path_in(&self.root, &content_address, name);
        if path.as_path().is_file() {
            verify_existing(path.as_path(), bytes)?;
            return Ok(path);
        }
        match self.mode {
            WriteMode::Direct => write_atomically(path.as_path(), bytes)?,
            WriteMode::Daemon => {
                let content_address = content_address.to_string();
                daemon::add_file(&path, bytes, Some(&content_address))?;
            }
        }
        Ok(path)
    }

    /// Put `bytes` at `path` in the store.
    ///
    /// A path that already exists with the same bytes is not an error: two
    /// processes may miss on the same key, and the second write has nothing to
    /// do. An existing path with different bytes is a [`WriteError::Conflict`].
    ///
    /// # Errors
    ///
    /// Returns [`WriteError`] when the entry cannot be written or conflicts
    /// with an existing entry.
    pub fn write(&self, path: &StorePath, bytes: &[u8]) -> Result<(), WriteError> {
        if path.as_path().is_file() {
            return verify_existing(path.as_path(), bytes);
        }
        match self.mode {
            WriteMode::Direct => write_atomically(path.as_path(), bytes),
            WriteMode::Daemon => daemon::add_file(path, bytes, None),
        }
    }

    /// Remove the entry at `path` after a reader found it unusable.
    ///
    /// A store this process writes directly can repair itself this way: the
    /// next miss writes a fresh entry. A daemon store owns its paths, so a
    /// damaged entry there stays until `nix store gc` collects it.
    pub fn discard(&self, path: &StorePath) {
        if self.mode == WriteMode::Direct {
            let _ = std::fs::remove_file(path.as_path());
        }
    }
}

/// The flat content address of `bytes` under SHA-256.
fn content_address(bytes: &[u8]) -> ContentAddress {
    let digest: [u8; 32] = Sha256::digest(bytes).into();
    ContentAddress::Flat(Hash::Sha256(digest))
}

/// The store path for `content_address` in `root` under `name`.
fn content_addressed_path_in(
    root: &StoreDir,
    content_address: &ContentAddress,
    name: &EntryName,
) -> StorePath {
    let Ok(path) = content_address.store_path_in(root, name.as_str()) else {
        unreachable!("validated store inputs cannot fail path construction");
    };
    StorePath(path)
}

/// A cache entry mapped read-only.
#[derive(derive_more::Debug, AsRef)]
#[debug("Mapping {{ len: {} }}", _0.len())]
#[as_ref([u8])]
pub struct Mapping(Mmap);

impl Mapping {
    /// The mapped bytes.
    #[must_use]
    pub fn as_slice(&self) -> &[u8] {
        &self.0
    }

    /// The mapped length in bytes.
    #[must_use]
    pub fn len(&self) -> usize {
        self.0.len()
    }

    /// Whether the mapping is empty.
    ///
    /// Always `false`: an empty file is not mapped.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

/// Why a store directory cannot be used.
fn store_root(root: &Path) -> Result<StoreDir, StoreRootError> {
    let text = root.to_str().ok_or(StoreRootError::NotUtf8)?;
    StoreDir::new(text).map_err(|_| StoreRootError::Invalid {
        path: text.to_owned(),
    })
}

/// Check an existing entry against the bytes a duplicate write would put there.
///
/// A store path never changes, so the same bytes are a no-op and different bytes
/// are a conflict, not a silent overwrite.
pub(super) fn verify_existing(path: &Path, bytes: &[u8]) -> Result<(), WriteError> {
    let metadata = std::fs::metadata(path).map_err(|source| WriteError::Write {
        path: path.display().to_string(),
        source,
    })?;
    let expected_len = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
    if metadata.len() != expected_len {
        return Err(WriteError::Conflict {
            path: path.display().to_string(),
        });
    }
    let existing = std::fs::read(path).map_err(|source| WriteError::Write {
        path: path.display().to_string(),
        source,
    })?;
    if existing == bytes {
        Ok(())
    } else {
        Err(WriteError::Conflict {
            path: path.display().to_string(),
        })
    }
}

/// Write one entry the way a store does: whole, or not at all.
///
/// A reader here may hold a mapping over an entry, and a plain truncate-and-write
/// would leave it looking at a shorter file — a SIGBUS. So the bytes land in a
/// fresh sibling file and one hard link publishes them without replacing an
/// existing path; a concurrent writer gets [`WriteError::Conflict`] if it wrote
/// different bytes.
#[cfg(unix)]
fn write_atomically(path: &Path, bytes: &[u8]) -> Result<(), WriteError> {
    use std::os::unix::fs::PermissionsExt as _;

    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent).map_err(|source| WriteError::Write {
        path: parent.display().to_string(),
        source,
    })?;
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("entry");

    let (temporary, mut file) = open_temporary(parent, name)?;
    if let Err(source) = file.write_all(bytes) {
        drop(file);
        let _ = std::fs::remove_file(&temporary);
        return Err(WriteError::Write {
            path: temporary.display().to_string(),
            source,
        });
    }
    drop(file);
    // A store entry is read-only, so a reader cannot confuse a half-written
    // file with a stale one.
    if let Err(source) =
        std::fs::set_permissions(&temporary, std::fs::Permissions::from_mode(0o444))
    {
        let _ = std::fs::remove_file(&temporary);
        return Err(WriteError::Write {
            path: temporary.display().to_string(),
            source,
        });
    }
    match std::fs::hard_link(&temporary, path) {
        Ok(()) => {
            let _ = std::fs::remove_file(&temporary);
            Ok(())
        }
        Err(error) if error.kind() == ErrorKind::AlreadyExists => {
            let _ = std::fs::remove_file(&temporary);
            verify_existing(path, bytes)
        }
        Err(source) => {
            let _ = std::fs::remove_file(&temporary);
            Err(WriteError::Write {
                path: path.display().to_string(),
                source,
            })
        }
    }
}

/// Create a fresh sibling file for an atomic publish.
#[cfg(unix)]
fn open_temporary(parent: &Path, name: &str) -> Result<(PathBuf, File), WriteError> {
    for _ in 0..8 {
        let counter = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let candidate = parent.join(format!(".{name}.tmp-{}-{counter}", std::process::id()));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(file) => return Ok((candidate, file)),
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
            Err(source) => {
                return Err(WriteError::Write {
                    path: candidate.display().to_string(),
                    source,
                });
            }
        }
    }
    Err(WriteError::Write {
        path: parent.join(name).display().to_string(),
        source: std::io::Error::new(ErrorKind::AlreadyExists, "no free temporary entry name"),
    })
}

/// Non-Unix platforms cannot publish an entry with link and permission bits.
#[cfg(not(unix))]
fn write_atomically(path: &Path, _bytes: &[u8]) -> Result<(), WriteError> {
    Err(WriteError::Unsupported {
        path: path.display().to_string(),
    })
}

/// A store path could not be read.
#[derive(Debug, Display, Error)]
pub enum ReadError {
    /// Opening or stating the entry failed.
    #[display("cannot open store path {path}")]
    Open {
        /// The store path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
    /// Reading the entry failed.
    #[display("cannot read store path {path}")]
    Read {
        /// The store path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
    /// Mapping the entry failed.
    #[display("cannot map store path {path}")]
    Map {
        /// The store path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
}

/// A store path could not be written.
#[derive(Debug, Display, Error)]
pub enum WriteError {
    /// The daemon answered the write with an error.
    #[display("the Nix daemon rejected {path}: {message}")]
    Rejected {
        /// Store path the write named.
        path: String,
        /// What the daemon said.
        message: String,
    },
    /// The daemon's socket could not be reached.
    #[display("cannot reach the Nix daemon at {socket}")]
    Connect {
        /// Socket the client tried.
        socket: String,
        /// Underlying I/O failure.
        #[error(source)]
        source: std::io::Error,
    },
    /// The daemon does not speak the protocol this client speaks.
    #[display("the Nix daemon does not speak protocol 1.18")]
    Protocol,
    /// The conversation with the daemon failed part way.
    #[display("talking to the Nix daemon failed")]
    Daemon {
        /// Underlying I/O failure.
        #[error(source)]
        source: std::io::Error,
    },
    /// A direct write failed.
    #[display("cannot write store path {path}")]
    Write {
        /// Path the write named.
        path: String,
        /// Underlying I/O failure.
        #[error(source)]
        source: std::io::Error,
    },
    /// The platform cannot publish an entry with Nix store semantics.
    #[display("the Nix store cache needs Unix file semantics; {path} cannot be written")]
    Unsupported {
        /// Store path the write named.
        path: String,
    },
    /// The store path already exists with different contents.
    #[display("store path {path} already exists with different contents")]
    Conflict {
        /// Store path the write named.
        path: String,
    },
}

#[cfg(test)]
mod tests {
    use sha2::Digest as _;

    use super::{EntryName, InvalidEntryName, Store, StoreRootError, WriteError};
    use crate::digest::Digest;

    #[test]
    fn a_path_matches_nix_for_the_same_fingerprint() {
        // Contract value: `nix eval --raw --impure --expr
        // 'builtins.toFile "hello.txt" "hello nix-cache"'` renders this path
        // for the "text" kind over that content, which pins the fingerprint
        // layout, the digest fold and the Nix32 rendering against Nix itself.
        let digest: [u8; 32] = sha2::Sha256::digest(b"hello nix-cache").into();
        let path = hallmark::store_path::StoreDir::new("/nix/store")
            .unwrap()
            .make_store_path("text", &digest, "hello.txt")
            .unwrap();
        assert_eq!(
            path.as_str(),
            "/nix/store/5c0c1dymms011cdrjimzjc1c2m402pbx-hello.txt"
        );
    }

    #[test]
    fn a_cache_path_is_pinned() {
        // Every entry ever written lands at this path; if the formula moves,
        // every warm cache silently re-aggregates.
        let store = Store::at("/nix/store").unwrap();
        let digest = Digest::from([0; 32]);
        let name = EntryName::new("test-entry").unwrap();
        assert_eq!(
            store.path(&digest, &name).as_str(),
            "/nix/store/6jbqvv4rlskxvwkayvw84b0d6pg2w46i-test-entry"
        );
    }

    #[test]
    fn a_content_addressed_path_matches_nix() {
        // Contract value: `nix store add --mode flat --name chart.png` on a
        // file holding "hello nix-cache" (Nix 2.34.9) prints this path.
        let store = Store::at("/nix/store").unwrap();
        let name = EntryName::new("chart.png").unwrap();
        assert_eq!(
            store
                .content_addressed_path(&name, b"hello nix-cache")
                .as_str(),
            "/nix/store/mci6lsphdh65frxmh5cqicb93lkbpx7b-chart.png"
        );
    }

    #[test]
    fn a_content_addressed_entry_round_trips() {
        let dir = std::env::temp_dir().join(format!(
            "common-store-content-addressed-test-{}",
            std::process::id()
        ));
        let store = Store::at(&dir).unwrap();
        let name = EntryName::new("chart.png").unwrap();
        let a = store.write_content_addressed(&name, b"one").unwrap();
        let b = store.write_content_addressed(&name, b"one").unwrap();
        assert_eq!(a, b, "identical bytes name one path");
        assert_eq!(store.read(&a).unwrap().as_deref(), Some(&b"one"[..]));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let mode = std::fs::metadata(a.as_path()).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o444, "read-only store entry");
        }
        let other = store.write_content_addressed(&name, b"two").unwrap();
        assert_ne!(a, other, "different bytes name a different path");
        assert_eq!(store.read(&other).unwrap().as_deref(), Some(&b"two"[..]));

        // The content-addressed path cannot hold different bytes.
        std::fs::remove_file(a.as_path()).unwrap();
        std::fs::write(a.as_path(), b"corrupt").unwrap();
        assert!(matches!(
            store.write_content_addressed(&name, b"one"),
            Err(WriteError::Conflict { .. })
        ));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn entry_names_are_validated() {
        assert_eq!(EntryName::new("").unwrap_err(), InvalidEntryName::Empty);
        assert!(matches!(
            EntryName::new(&"a".repeat(300)).unwrap_err(),
            InvalidEntryName::TooLong { len: 300 }
        ));
        assert!(matches!(
            EntryName::new("bad name").unwrap_err(),
            InvalidEntryName::InvalidByte { byte: b' ' }
        ));
        for reserved in [".", "..", ".-x", "..-x"] {
            assert_eq!(
                EntryName::new(reserved).unwrap_err(),
                InvalidEntryName::Reserved,
                "{reserved}"
            );
        }
        assert!(EntryName::new(".hidden").is_ok());
        assert_eq!(
            EntryName::new("sample-ohlcv-1m").unwrap().as_str(),
            "sample-ohlcv-1m"
        );
    }

    #[test]
    fn sanitize_keeps_a_valid_name() {
        assert_eq!(
            EntryName::sanitize("weird name/with:stuff").as_str(),
            "weird-name-with-stuff"
        );
        assert_eq!(EntryName::sanitize(".hidden").as_str(), "_hidden");
        assert_eq!(EntryName::sanitize("").as_str(), "_");
        assert_eq!(EntryName::sanitize(&"a".repeat(300)).as_str().len(), 211);
    }

    #[test]
    fn a_store_root_must_be_canonical() {
        assert_eq!(
            Store::at("relative").unwrap_err(),
            StoreRootError::Invalid {
                path: "relative".to_owned()
            }
        );
        assert!(Store::at("/nix/store/").is_err());
    }

    #[test]
    fn a_direct_store_round_trips_an_entry() {
        let dir = std::env::temp_dir().join(format!("common-store-test-{}", std::process::id()));
        let store = Store::at(&dir).unwrap();
        let key = Digest::from([0; 32]);
        let name = EntryName::new("common-test-entry").unwrap();
        let path = store.path(&key, &name);
        assert!(!store.exists(&path));
        assert_eq!(store.read(&path).unwrap(), None);
        assert!(store.map(&path).unwrap().is_none());

        store.write(&path, b"entry").unwrap();
        assert!(store.exists(&path));
        assert_eq!(store.read(&path).unwrap().as_deref(), Some(&b"entry"[..]));
        assert_eq!(store.map(&path).unwrap().unwrap().as_slice(), b"entry");

        // A duplicate write of the same bytes is a no-op, and different bytes
        // are a conflict: a path a reader has mapped never changes.
        store.write(&path, b"entry").unwrap();
        assert!(matches!(
            store.write(&path, b"other"),
            Err(WriteError::Conflict { .. })
        ));
        assert_eq!(store.read(&path).unwrap().as_deref(), Some(&b"entry"[..]));

        store.discard(&path);
        assert!(!store.exists(&path));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_empty_entry_is_not_mapped() {
        let dir =
            std::env::temp_dir().join(format!("common-store-empty-test-{}", std::process::id()));
        let store = Store::at(&dir).unwrap();
        let path = store.path(
            &Digest::from([1; 32]),
            &EntryName::new("common-empty-entry").unwrap(),
        );
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(path.as_path(), b"").unwrap();
        assert_eq!(store.read(&path).unwrap(), None);
        assert!(store.map(&path).unwrap().is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
