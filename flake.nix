{
  description = "Reusable flake parts shared across my projects";

  # No inputs: the parts read `pkgs` from perSystem and crane from the consumer,
  # so this flake adds nothing to a consumer's lock file.
  # The test harness in `tests/` keeps its own inputs, which is why no fixture
  # lives here.
  outputs = _: {
    flakeModules = {
      default = ./modules/default.nix;
      rust = ./modules/rust.nix;
      emacs = ./modules/emacs.nix;
      treefmt = ./modules/treefmt.nix;
    };

    # The recipe behind `perSystem.nagy.emacs`, for a consumer that builds an
    # upstream package with its own `pkgs` instead of importing the part.
    lib.mkEmacsPackage = import ./lib/mkEmacsPackage.nix;
  };
}
