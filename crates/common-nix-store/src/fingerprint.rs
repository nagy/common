//! Cheap metadata fingerprints for input files.
//!
//! A fingerprint is metadata, never file bytes, so it stays cheap enough for a
//! per-cache-lookup validation and a workspace status digest. Three states
//! exist:
//!
//! - [`Fingerprint::Absent`] — the file does not exist, distinct from an
//!   existing empty file.
//! - [`Fingerprint::Stat`] — an ordinary file: `(mtime ns, size)`.
//! - [`Fingerprint::Store`] — a file directly inside the Nix store. Nix stamps
//!   store files with a fixed mtime, so the pathname's 32-character
//!   `nix-base32` hash is the stamp instead.
//!
//! Every state encodes a kind tag, so absence, an empty file, and a file that
//! moves into or out of the store never compare equal.

use std::{
    io::ErrorKind,
    path::{Path, PathBuf},
};

use derive_more::{Display, Error};

use crate::store::store_dir;

/// `Fingerprint::Absent`'s encode tag.
const ABSENT_TAG: u8 = 0;

/// `Fingerprint::Stat`'s encode tag.
const STAT_TAG: u8 = 1;

/// `Fingerprint::Store`'s encode tag.
const STORE_TAG: u8 = 2;

/// The `nix-base32` alphabet: base32 without `e`, `o`, `u`, and `t`.
const NIX_BASE32: &[u8; 32] = b"0123456789abcdfghijklmnpqrsvwxyz";

/// Why a file could not be fingerprinted.
#[derive(Debug, Display, Error)]
pub enum FingerprintError {
    /// An existing file could not be stated.
    #[display("cannot state {path}")]
    Stat {
        /// The failing path.
        path: String,
        /// The underlying I/O error.
        #[error(source)]
        source: std::io::Error,
    },
}

/// A cheap freshness fingerprint of one file: metadata only, never contents.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Fingerprint {
    /// The file does not exist.
    Absent,
    /// An ordinary file's (mtime ns, size).
    Stat {
        /// Modification time in nanoseconds since the Unix epoch (0 when the
        /// filesystem reports a time before the epoch).
        mtime_ns: u128,
        /// File size in bytes.
        size: u64,
    },
    /// A Nix store file's (path hash, size).
    Store {
        /// The store pathname's 20-byte path hash, decoded from its
        /// 32-character `nix-base32` part.
        path_hash: [u8; 20],
        /// File size in bytes.
        size: u64,
    },
}

impl Fingerprint {
    /// Stamp `path`.
    ///
    /// A missing file yields [`Fingerprint::Absent`], so a stamp tracks
    /// creation and deletion without colliding with an existing empty file.
    ///
    /// # Errors
    ///
    /// Returns [`FingerprintError`] when an existing file cannot be stated or
    /// its modification time cannot be read.
    pub fn of(path: &Path) -> Result<Self, FingerprintError> {
        let path_hash = store_path_hash(path);
        let metadata = match std::fs::metadata(path) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(Self::Absent),
            Err(source) => {
                return Err(FingerprintError::Stat {
                    path: path.display().to_string(),
                    source,
                });
            }
        };
        let size = metadata.len();
        if let Some(path_hash) = path_hash {
            return Ok(Self::Store { path_hash, size });
        }
        let modified = metadata
            .modified()
            .map_err(|source| FingerprintError::Stat {
                path: path.display().to_string(),
                source,
            })?;
        let mtime_ns = modified
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |since| since.as_nanos());
        Ok(Self::Stat { mtime_ns, size })
    }

    /// Encode the fingerprint with its kind tag.
    ///
    /// The encoding is a fixed byte sequence per kind: the tag, the stamp
    /// fields, and the size. It feeds the durable digest stamp and any consumer
    /// digest that wants to include file freshness.
    #[must_use]
    pub fn encode(self) -> Vec<u8> {
        let mut out = Vec::with_capacity(29);
        match self {
            Self::Absent => out.push(ABSENT_TAG),
            Self::Stat { mtime_ns, size } => {
                out.push(STAT_TAG);
                out.extend_from_slice(&mtime_ns.to_le_bytes());
                out.extend_from_slice(&size.to_le_bytes());
            }
            Self::Store { path_hash, size } => {
                out.push(STORE_TAG);
                out.extend_from_slice(&path_hash);
                out.extend_from_slice(&size.to_le_bytes());
            }
        }
        out
    }
}

/// The fingerprint of every path, in order.
///
/// # Errors
///
/// Returns [`FingerprintError`] when any existing file cannot be stated.
pub fn of_paths(paths: &[PathBuf]) -> Result<Vec<Fingerprint>, FingerprintError> {
    paths.iter().map(|path| Fingerprint::of(path)).collect()
}

/// The Nix store path hash of `path`, or `None` when `path` does not name an
/// entry directly inside a store directory.
#[must_use]
pub fn store_path_hash(path: &Path) -> Option<[u8; 20]> {
    if !is_in_store(path) {
        return None;
    }
    let name = path.file_name()?.to_str()?;
    let (hash, rest) = name.split_at_checked(32)?;
    if !rest.starts_with('-') || rest.len() == 1 {
        return None;
    }
    nix_base32_decode(hash)
}

/// `true` when `path` lies directly inside a Nix store directory
/// (`$NIX_STORE_DIR` when set and non-empty, else `/nix/store`).
#[must_use]
pub fn is_in_store(path: &Path) -> bool {
    path.parent() == Some(store_dir().as_path())
}

/// Decode a 32-character `nix-base32` hash into its 20 bytes.
///
/// The encoding is little-endian in 5-bit groups: the group at text position
/// `i` (from the left) sits at bit offset `5 × (31 - i)`. The leftmost
/// character holds the low five bits of byte 0.
#[must_use]
pub fn nix_base32_decode(text: &str) -> Option<[u8; 20]> {
    if text.len() != 32 {
        return None;
    }
    let mut out = [0u8; 20];
    for (position, byte) in text.bytes().enumerate() {
        let value = NIX_BASE32.iter().position(|alpha| *alpha == byte)?;
        let bits = (31 - position) * 5;
        let index = bits / 8;
        let shift = bits % 8;
        let low = (value << shift) & 0xff;
        out[index] |= u8::try_from(low).ok()?;
        if shift > 3 {
            out[index + 1] |= u8::try_from((value >> (8 - shift)) & 0xff).ok()?;
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_store_path(name: &str) -> PathBuf {
        store_dir().join(name)
    }

    const SAMPLE_STORE_NAME: &str = "ddqhyjfds78z7ppsbbripigs0r2d7q0d-a.csv";
    const SAMPLE_STORE_ID: &str = "0de0d34406fac51bf35afadef3d1d1cd490f716b";

    fn sample_store_bytes() -> [u8; 20] {
        let mut out = [0u8; 20];
        for (index, byte) in out.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&SAMPLE_STORE_ID[index * 2..index * 2 + 2], 16)
                .expect("valid hex");
        }
        out
    }

    #[test]
    fn nix_base32_pins_a_real_store_hash() {
        assert_eq!(
            nix_base32_decode("ddqhyjfds78z7ppsbbripigs0r2d7q0d"),
            Some(sample_store_bytes())
        );
        assert_eq!(nix_base32_decode("short"), None);
        assert_eq!(nix_base32_decode(&"e".repeat(32)), None);
    }

    #[test]
    fn store_path_hash_needs_the_store_directory_and_a_dashed_name() {
        assert_eq!(
            store_path_hash(&sample_store_path(SAMPLE_STORE_NAME)),
            Some(sample_store_bytes())
        );
        assert_eq!(
            store_path_hash(Path::new("/tmp/ddqhyjfds78z7ppsbbripigs0r2d7q0d-a.csv")),
            None
        );
        assert_eq!(
            store_path_hash(&sample_store_path("ddqhyjfds78z7ppsbbripigs0r2d7q0d")),
            None
        );
        assert_eq!(
            store_path_hash(&sample_store_path("ddqhyjfds78z7ppsbbripigs0r2d7q0d-")),
            None
        );
    }

    #[test]
    fn fingerprints_are_tagged_and_round_trip_their_fields() {
        let absent = Fingerprint::Absent;
        assert_eq!(absent.encode(), vec![ABSENT_TAG]);
        assert_ne!(
            absent,
            Fingerprint::Stat {
                mtime_ns: 0,
                size: 0
            }
        );

        let stat = Fingerprint::Stat {
            mtime_ns: 0x0102_0304_0506_0708,
            size: 0x1112_1314_1516_1718,
        };
        let bytes = stat.encode();
        assert_eq!(bytes[0], STAT_TAG);
        assert_eq!(bytes.len(), 25);
        assert_eq!(
            Fingerprint::Stat {
                mtime_ns: u128::from_le_bytes(bytes[1..17].try_into().unwrap()),
                size: u64::from_le_bytes(bytes[17..25].try_into().unwrap()),
            },
            stat
        );

        let store = Fingerprint::Store {
            path_hash: [7; 20],
            size: 9,
        };
        let bytes = store.encode();
        assert_eq!(bytes[0], STORE_TAG);
        assert_eq!(bytes.len(), 29);
        assert_eq!(&bytes[1..21], &[7; 20]);
        assert_ne!(bytes[0], stat.encode()[0]);
    }

    #[test]
    fn a_missing_file_is_not_an_existing_empty_file() {
        let dir =
            std::env::temp_dir().join(format!("common-fingerprint-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let missing = dir.join("missing.csv");
        assert_eq!(Fingerprint::of(&missing).unwrap(), Fingerprint::Absent);
        let empty = dir.join("empty.csv");
        std::fs::write(&empty, b"").unwrap();
        assert_ne!(Fingerprint::of(&empty).unwrap(), Fingerprint::Absent);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_edit_moves_its_stat_stamp() {
        let dir = std::env::temp_dir().join(format!(
            "common-fingerprint-edit-test-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("ticks.csv");
        std::fs::write(&path, b"one").unwrap();
        let first = Fingerprint::of(&path).unwrap();
        std::fs::write(&path, b"two-two").unwrap();
        let second = Fingerprint::of(&path).unwrap();
        assert_ne!(first, second);
        assert!(matches!(second, Fingerprint::Stat { size: 7, .. }));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
