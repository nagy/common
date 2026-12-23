//! Nix store cache primitives and digest helpers shared by the house crates.
//!
//! The crate owns the Nix store address space, daemon writes, mapped entries,
//! digests, fingerprints and the best-effort cache wrapper. Domain key fields,
//! archive codecs and application policy stay in the consumer crate.
