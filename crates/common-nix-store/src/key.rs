//! Length-delimited cache-key hashing.
//!
//! A key chain starts with the consumer's program identity and a domain, then
//! appends whatever fields the artifact is a function of. Every field is length
//! framed, so two different field lists cannot hash alike by concatenation.

use sha2::{Digest as _, Sha256};

use crate::digest::{Digest, push_field};

/// The framing version of a key built by [`KeyHasher`].
///
/// Bump it when the field framing changes, so old keys can never match.
const KEY_DOMAIN: &[u8] = b"common-nix-store key v1";

/// A builder for one SHA-256 cache key.
///
/// # Examples
///
/// ```
/// use common_nix_store::KeyHasher;
///
/// let key = KeyHasher::new("program", "series").text("1m").finish();
/// assert_eq!(key, KeyHasher::new("program", "series").text("1m").finish());
/// assert_ne!(key, KeyHasher::new("program", "series").text("5m").finish());
/// ```
#[derive(Debug, Clone)]
pub struct KeyHasher {
    hasher: Sha256,
}

impl KeyHasher {
    /// Start a key for `program_id` in `domain`.
    #[must_use]
    pub fn new(program_id: &str, domain: &str) -> Self {
        let mut hasher = Sha256::new();
        push_field(&mut hasher, KEY_DOMAIN);
        push_field(&mut hasher, program_id.as_bytes());
        push_field(&mut hasher, domain.as_bytes());
        Self { hasher }
    }

    /// Append one length-delimited field.
    #[must_use]
    pub fn field(mut self, bytes: impl AsRef<[u8]>) -> Self {
        push_field(&mut self.hasher, bytes.as_ref());
        self
    }

    /// Append one length-delimited text field.
    #[must_use]
    pub fn text(self, text: &str) -> Self {
        self.field(text.as_bytes())
    }

    /// Finish the key.
    #[must_use]
    pub fn finish(self) -> Digest {
        let bytes: [u8; 32] = self.hasher.finalize().into();
        Digest::from(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::KeyHasher;

    #[test]
    fn fields_are_order_and_boundary_sensitive() {
        let ab_c = KeyHasher::new("program", "domain")
            .field("ab")
            .field("c")
            .finish();
        let a_bc = KeyHasher::new("program", "domain")
            .field("a")
            .field("bc")
            .finish();
        let cb_a = KeyHasher::new("program", "domain")
            .field("c")
            .field("ba")
            .finish();
        assert_ne!(ab_c, a_bc);
        assert_ne!(ab_c, cb_a);
    }

    #[test]
    fn program_and_domain_are_part_of_the_key() {
        let base = KeyHasher::new("program", "domain").field("x").finish();
        let other_program = KeyHasher::new("other", "domain").field("x").finish();
        let other_domain = KeyHasher::new("program", "other").field("x").finish();
        assert_eq!(
            base,
            KeyHasher::new("program", "domain").field("x").finish()
        );
        assert_ne!(base, other_program);
        assert_ne!(base, other_domain);
    }
}
