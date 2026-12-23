{
  description = "Cargo workspace for the shared Rust crates in common";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    crane.url = "github:ipetkov/crane";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      flake-parts,
      crane,
      treefmt-nix,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        treefmt-nix.flakeModule
        ../modules/treefmt.nix
        ../modules/rust.nix
      ];

      systems = [ "x86_64-linux" ];

      perSystem =
        {
          lib,
          pkgs,
          ...
        }:
        {
          # The format check covers the repository, not only this nested flake.
          treefmt.projectRoot = lib.cleanSource ../.;

          nagy.rust = {
            enable = true;
            # The Cargo workspace sits at the repository root; this flake is a
            # separate build entry point so the published root flake stays
            # input-free. Reference it as `<repo>?dir=rust`.
            src = ../.;
            craneLib = crane.mkLib pkgs;
            members = {
              common-nix-store = ../crates/common-nix-store/Cargo.toml;
            };
            primary = "common-nix-store";
            app = false;
            testInPackage = false;
          };
        };
    };
}
