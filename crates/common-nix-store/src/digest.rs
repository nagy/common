//! SHA-256 digests and their lowercase hex spelling.
//!
//! Cache keys, content hashes and store addresses all carry a [`Digest`];
//! lowercase hex is only its display and parse form.

use std::{fmt, str::FromStr};

use derive_more::{Display, Error};

/// A SHA-256 digest in binary form.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Digest([u8; 32]);

impl Digest {
    /// Wrap 32 digest bytes.
    #[must_use]
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    /// The 32 digest bytes.
    #[must_use]
    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl From<[u8; 32]> for Digest {
    fn from(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }
}

impl fmt::Display for Digest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&hex_digest(&self.0))
    }
}

impl FromStr for Digest {
    type Err = ParseDigestError;

    /// Parse 64 lowercase hex digits.
    ///
    /// # Examples
    ///
    /// ```
    /// use common_nix_store::Digest;
    ///
    /// let text = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    /// let digest: Digest = text.parse().unwrap();
    /// assert_eq!(digest.as_bytes()[0], 0x01);
    /// assert_eq!(digest.to_string(), text);
    /// assert!("not-a-digest".parse::<Digest>().is_err());
    /// ```
    fn from_str(text: &str) -> Result<Self, Self::Err> {
        let bytes = text.as_bytes();
        if bytes.len() != 64 {
            return Err(ParseDigestError::Length { len: bytes.len() });
        }
        let mut digest = [0_u8; 32];
        for (out, pair) in digest.iter_mut().zip(bytes.as_chunks::<2>().0) {
            let high = hex_value(pair[0]).ok_or(ParseDigestError::Hex)?;
            let low = hex_value(pair[1]).ok_or(ParseDigestError::Hex)?;
            *out = (high << 4) | low;
        }
        Ok(Self(digest))
    }
}

/// Why a string is not a SHA-256 digest in lowercase hex.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Display, Error)]
pub enum ParseDigestError {
    /// The input is not 64 bytes long.
    #[display("a SHA-256 digest is 64 lowercase hex digits, got {len} bytes")]
    Length {
        /// The length of the rejected input in bytes.
        len: usize,
    },
    /// A byte is not a lowercase hex digit.
    #[display("invalid lowercase hex digit in SHA-256 digest")]
    Hex,
}

const fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        _ => None,
    }
}

/// Lowercase hex of a digest.
#[must_use]
pub fn hex_digest(digest: &[u8; 32]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut text = String::with_capacity(64);
    for byte in digest {
        text.push(char::from(HEX[usize::from(byte >> 4)]));
        text.push(char::from(HEX[usize::from(byte & 0x0f)]));
    }
    text
}

/// Append one length-delimited field to a key hasher.
///
/// The eight-byte length prefix keeps two field lists apart that would
/// otherwise concatenate to the same bytes: `["ab", "c"]` and `["a", "bc"]`.
pub(crate) fn push_field(hasher: &mut sha2::Sha256, bytes: &[u8]) {
    use sha2::Digest as _;

    let len = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
    hasher.update(len.to_le_bytes());
    hasher.update(bytes);
}

#[cfg(test)]
mod tests {
    use super::{Digest, hex_digest};

    #[test]
    fn digest_round_trips_through_lowercase_hex() {
        let text = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
        let digest: Digest = text.parse().expect("valid hex");
        assert_eq!(digest.to_string(), text);
        assert_eq!(hex_digest(digest.as_bytes()), text);
        assert_eq!(&digest.as_bytes()[..4], &[0x00, 0x11, 0x22, 0x33]);
    }

    #[test]
    fn uppercase_and_wrong_lengths_are_refused() {
        assert!(
            "00112233445566778899AABBCCDDEEFF00112233445566778899AABBCCDDEEFF"
                .parse::<Digest>()
                .is_err()
        );
        assert!("00".parse::<Digest>().is_err());
        assert!("g".repeat(64).parse::<Digest>().is_err());
    }
}
