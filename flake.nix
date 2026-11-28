{
  description = "Reusable flake parts shared across my projects";

  # No inputs on purpose. The parts take `pkgs` from the flake-parts perSystem
  # arguments and their external libraries (craneLib) from the flake that
  # imports them, so importing this flake adds nothing to a consumer's lock file
  # and there is nothing to `follows`:
  #
  #   inputs.common.url = "github:nagy/common";
  #
  # The build/test harness lives in tests/flake.nix. Its inputs are test-only
  # and never reach a consumer, which is why the fixtures and checks are not
  # defined here: a flake input's lock entry records all of its own inputs.
  outputs = _: {
    flakeModules = {
      default = ./modules/default.nix;
      rust = ./modules/rust.nix;
      emacs = ./modules/emacs.nix;
      treefmt = ./modules/treefmt.nix;
    };
  };
}
