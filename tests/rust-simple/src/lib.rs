//! Fixture crate for the shared Rust flake part.
//!
//! It exists so that `nix flake check` in this repository exercises the part:
//! a library target (doctests run), a binary target (`apps.default`), one unit
//! test and no dependencies.

/// Adds two numbers.
///
/// ```
/// assert_eq!(rust_simple::add(2, 3), 5);
/// ```
pub fn add(a: i32, b: i32) -> i32 {
    a + b
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adds() {
        assert_eq!(add(2, 3), 5);
    }
}
