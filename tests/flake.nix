{
  # Test harness, not the published flake. The parts live in modules/ and are
  # imported here by path, because the root flake has no inputs by design.
  description = "Test harness for the shared flake parts in modules/";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    # crane itself has no inputs; it is only needed to build the fixtures.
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
        ../modules/default.nix
      ];

      systems = [ "x86_64-linux" ];

      perSystem =
        {
          config,
          lib,
          pkgs,
          system,
          ...
        }:
        let
          # The workspace code path (one dependency derivation per member) needs a
          # second `nagy.rust` instance, and a perSystem can only hold one, so it
          # runs in a nested evaluation.
          workspace = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/rust.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              {
                nagy.rust = {
                  enable = true;
                  src = ./rust-workspace;
                  craneLib = crane.mkLib pkgs;
                  members = {
                    ws-core = ./rust-workspace/crates/ws-core/Cargo.toml;
                    ws-cli = ./rust-workspace/crates/ws-cli/Cargo.toml;
                  };
                  primary = "ws-cli";
                };
              };
          };
        in
        {
          nagy.rust = {
            enable = true;
            src = ./rust-simple;
            # crane comes from this flake's own inputs, not from `inputs'`:
            # `inputs'` only carries the transposed per-system attributes.
            craneLib = crane.mkLib pkgs;
            devShell.isDefault = true;
            # Guards the devShell env merge: mkShell refuses an `env` attribute
            # that is also passed as a derivation argument.
            env.LD_LIBRARY_PATH = "";
          };

          # Both parts offer a default package; the harness says which one wins.
          packages.default = lib.mkForce config.packages.rust-simple;

          # Every check of the nested workspace evaluation, to prove the
          # per-member artifacts are wired up.
          checks.rust-workspace = pkgs.linkFarm "rust-workspace-checks" (
            lib.mapAttrsToList (name: path: { inherit name path; }) workspace.checks.${system}
          );

          # Guards the workspace-inheritance fix: crane alone names a member that
          # says `version.workspace = true` as 0.0.1.
          checks.rust-workspace-version = pkgs.runCommand "rust-workspace-version" { } ''
            test "${workspace.packages.${system}.ws-core.version}" = "0.1.0"
            touch $out
          '';

          # `nix flake check` evaluates devShells but never builds them, so a
          # shell broken at build time would leave the checks green.
          checks.rust-shell = config.devShells.rust;
          checks.emacs-shell = config.devShells.emacs;

          # Guards the `;; NIX-EMACS-PROGRAM:' patch: the fixture's annotation
          # has to reach the installed package as the program's store path. A
          # build that skipped it would install the bare name and break only at
          # runtime, where nothing looks in $PATH.
          checks.emacs-program-patch = pkgs.runCommand "emacs-program-patch" { } ''
            grep -rqF -- '${lib.getExe pkgs.hello}' ${config.packages.greeting-demo}
            touch $out
          '';

          nagy.emacs = {
            enable = true;
            src = ./emacs-demo;
            name = "greeting-demo";
            meta = {
              description = "Fixture package for the shared Emacs flake part";
              license = lib.licenses.gpl3Plus;
              homepage = "https://github.com/nagy/common";
            };
          };

          # The format check covers the repository, not only this harness.
          # cleanSource keeps .git out of the check's input.
          treefmt.projectRoot = lib.cleanSource ./..;
        };
    };
}
