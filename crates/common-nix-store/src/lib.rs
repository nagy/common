//! Nix store cache primitives and digest helpers shared by the house crates.
//!
//! The crate owns the Nix store address space, daemon writes, mapped entries,
//! digests, fingerprints and the best-effort cache wrapper. Domain key fields,
//! archive codecs and application policy stay in the consumer crate.

pub mod cache;
pub mod digest;
pub mod file_digest;
pub mod fingerprint;
pub mod key;
pub mod store;

pub use cache::Cache;
pub use digest::{Digest, ParseDigestError, hex_digest};
pub use file_digest::{FileDigestCache, FileDigestError, hash_files};
pub use fingerprint::{Fingerprint, FingerprintError, of_paths, store_path_hash};
pub use key::KeyHasher;
pub use store::{
    EntryName, InvalidEntryName, Mapping, ReadError, Store, StorePath, StoreRootError, WriteError,
    store_dir,
};
