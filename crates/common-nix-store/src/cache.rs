//! Best-effort cache access over a [`Store`].
//!
//! A cache read never fails its caller: an absent or unreadable entry is a
//! miss, a payload the decoder rejects is a miss (and is discarded on a
//! directly-written store), and the consumer rebuilds. A write the store refuses
//! is reported once with the consumer's own disable-switch hint, because the
//! usual cause is a configuration mistake rather than a transient failure.

use std::{fmt, sync::Once};

use tracing::{error, warn};

use crate::{
    digest::Digest,
    store::{EntryName, Mapping, ReadError, Store, StorePath},
};

/// A best-effort cache handle over one store.
pub struct Cache {
    store: Store,
    disable_hint: Option<String>,
    unusable_warned: Once,
    write_warned: Once,
}

impl fmt::Debug for Cache {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Cache")
            .field("store", &self.store)
            .field("disable_hint", &self.disable_hint)
            .finish_non_exhaustive()
    }
}

impl Cache {
    /// Wrap `store` in a best-effort cache.
    #[must_use]
    pub const fn new(store: Store) -> Self {
        Self {
            store,
            disable_hint: None,
            unusable_warned: Once::new(),
            write_warned: Once::new(),
        }
    }

    /// Open the cache unless `disable_env` is set or no store is available.
    ///
    /// `disable_env` is the consumer's own kill switch; its name is also used
    /// in the write-failure hint. The crate chooses no environment variable
    /// itself.
    #[must_use]
    pub fn from_env(disable_env: &str) -> Option<Self> {
        if std::env::var_os(disable_env).is_some() {
            return None;
        }
        let store = Store::nix()?;
        Some(Self::new(store).with_hint(disable_env))
    }

    /// Attach the disable-switch name used in write-failure hints.
    #[must_use]
    pub fn with_hint(mut self, disable_env: impl Into<String>) -> Self {
        self.disable_hint = Some(disable_env.into());
        self
    }

    /// The store this cache reads and writes.
    #[must_use]
    pub const fn store(&self) -> &Store {
        &self.store
    }

    /// The store path for `key` and `name`.
    #[must_use]
    pub fn path(&self, key: &Digest, name: &EntryName) -> StorePath {
        self.store.path(key, name)
    }

    /// Whether a cache entry exists at `key` and `name`.
    #[must_use]
    pub fn exists(&self, key: &Digest, name: &EntryName) -> bool {
        self.store.exists(&self.store.path(key, name))
    }

    /// The mapped entry, or `None` on any miss.
    #[must_use]
    pub fn get(&self, key: &Digest, name: &EntryName) -> Option<Mapping> {
        let path = self.store.path(key, name);
        match self.store.map(&path) {
            Ok(mapping) => mapping,
            Err(error) => {
                self.warn_read_error(&path, &error);
                None
            }
        }
    }

    /// The mapped entry decoded by `decode`, or `None` on any miss.
    ///
    /// A decoder that rejects the bytes is treated as a corrupt entry: it warns
    /// once and discards the entry where the store is directly writable.
    #[must_use]
    pub fn get_with<T>(
        &self,
        key: &Digest,
        name: &EntryName,
        decode: impl FnOnce(Mapping) -> Option<T>,
    ) -> Option<T> {
        let path = self.store.path(key, name);
        let mapping = match self.store.map(&path) {
            Ok(Some(mapping)) => mapping,
            Ok(None) => return None,
            Err(error) => {
                self.warn_read_error(&path, &error);
                return None;
            }
        };
        decode(mapping).map_or_else(
            || {
                self.reject(&path);
                None
            },
            Some,
        )
    }

    /// The bytes of an entry, or `None` on any miss.
    #[must_use]
    pub fn get_bytes(&self, key: &Digest, name: &EntryName) -> Option<Vec<u8>> {
        let path = self.store.path(key, name);
        match self.store.read(&path) {
            Ok(bytes) => bytes,
            Err(error) => {
                self.warn_read_error(&path, &error);
                None
            }
        }
    }

    /// The bytes of an entry decoded by `decode`, or `None` on any miss.
    ///
    /// A decoder that rejects the bytes warns once and discards the entry where
    /// the store is directly writable.
    #[must_use]
    pub fn get_bytes_with<T>(
        &self,
        key: &Digest,
        name: &EntryName,
        decode: impl FnOnce(&[u8]) -> Option<T>,
    ) -> Option<T> {
        let path = self.store.path(key, name);
        let bytes = match self.store.read(&path) {
            Ok(Some(bytes)) => bytes,
            Ok(None) => return None,
            Err(error) => {
                self.warn_read_error(&path, &error);
                return None;
            }
        };
        decode(&bytes).map_or_else(
            || {
                self.reject(&path);
                None
            },
            Some,
        )
    }

    /// Store `bytes` at `key` and `name`, answering whether the entry is there
    /// with these bytes now.
    ///
    /// An empty payload is not written: an empty file is not a readable entry.
    /// Best-effort: a refused or conflicting write is reported once and the
    /// caller keeps its answer.
    pub fn put(&self, key: &Digest, name: &EntryName, bytes: &[u8]) -> bool {
        if bytes.is_empty() {
            return false;
        }
        let path = self.store.path(key, name);
        match self.store.write(&path, bytes) {
            Ok(()) => true,
            Err(error) => {
                self.warn_write_error(&error);
                false
            }
        }
    }

    /// Remove an entry this reader found unusable.
    pub fn discard(&self, path: &StorePath) {
        self.store.discard(path);
    }

    /// Warn once and discard an entry the decoder rejected.
    fn reject(&self, path: &StorePath) {
        self.store.discard(path);
        self.unusable_warned
            .call_once(|| warn!("ignoring unusable cache entry {path}"));
    }

    /// Warn once about an entry that exists but cannot be read.
    fn warn_read_error(&self, path: &StorePath, error: &ReadError) {
        self.unusable_warned
            .call_once(|| warn!("ignoring unreadable cache entry {path}: {error}"));
    }

    /// Warn once about a refused write, using the caller's disable-switch name.
    fn warn_write_error(&self, error: &crate::store::WriteError) {
        self.write_warned.call_once(|| {
            if let Some(variable) = &self.disable_hint {
                error!(
                    "cannot write the cache: {error}\nhint: set {variable}=1 to run without the \
                     cache"
                );
            } else {
                error!("cannot write the cache: {error}");
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use crate::{Cache, Digest, EntryName, Store};

    fn scratch(tag: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("common-cache-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_cache_entry_round_trips_and_rejects_corruption() {
        let dir = scratch("roundtrip");
        let cache = Cache::new(Store::at(&dir).unwrap());
        let key = Digest::from([7; 32]);
        let name = EntryName::new("common-cache-entry").unwrap();

        assert!(cache.get(&key, &name).is_none());
        assert!(cache.put(&key, &name, b"payload"));
        assert!(cache.exists(&key, &name));
        assert_eq!(
            cache.get_bytes(&key, &name).as_deref(),
            Some(&b"payload"[..])
        );
        let len = cache
            .get_with(&key, &name, |mapping| Some(mapping.as_slice().len()))
            .unwrap();
        assert_eq!(len, 7);

        let decoded = cache
            .get_bytes_with(&key, &name, |bytes| {
                (bytes == b"payload").then(|| bytes.to_vec())
            })
            .unwrap();
        assert_eq!(decoded, b"payload");

        let rejected = cache.get_with(&key, &name, |_| None::<()>);
        assert!(rejected.is_none());
        assert!(!cache.exists(&key, &name), "corrupt entry is discarded");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_empty_payload_is_not_written() {
        let dir = scratch("empty");
        let cache = Cache::new(Store::at(&dir).unwrap());
        let key = Digest::from([8; 32]);
        let name = EntryName::new("common-cache-empty").unwrap();
        assert!(!cache.put(&key, &name, b""));
        assert!(!cache.exists(&key, &name));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_second_put_does_not_replace_an_entry() {
        let dir = scratch("immutable");
        let cache = Cache::new(Store::at(&dir).unwrap());
        let key = Digest::from([9; 32]);
        let name = EntryName::new("common-cache-immutable").unwrap();
        assert!(cache.put(&key, &name, b"first"));
        assert!(cache.put(&key, &name, b"first"));
        assert!(!cache.put(&key, &name, b"second"));
        assert_eq!(cache.get_bytes(&key, &name).as_deref(), Some(&b"first"[..]));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
