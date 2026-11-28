//! Fixture workspace member for the shared Rust flake part.
//!
//! It is a library, so the part also builds a doctest check for it.

/// Doubles a number.
///
/// ```
/// assert_eq!(ws_core::double(21), 42);
/// ```
pub fn double(n: i32) -> i32 {
    n * 2
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn doubles() {
        assert_eq!(double(21), 42);
    }
}
