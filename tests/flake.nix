{
  # The parts under modules/, imported by path: the published flake has no
  # inputs.
  description = "Test harness for the shared flake parts in modules/";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    # Only the fixtures build with crane.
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
          # A perSystem holds one `nagy.emacs` and one `nagy.rust`, so the
          # fixtures below run in nested evaluations.
          otherEmacs = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/emacs.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              let
                noxPackages = pkgs.emacsPackagesFor pkgs.emacs-nox;
              in
              {
                nagy.emacs = {
                  enable = true;
                  src = ./emacs-demo;
                  name = "greeting-demo";
                  emacs = pkgs.emacs-nox;
                  buildRequires = [
                    noxPackages.dash
                    (noxPackages.treesit-grammars.with-grammars (g: [ g.tree-sitter-json ]))
                  ];
                };
              };
          };

          # `-pkg' fixtures are linted through a copy of the main file.
          pkgDemo = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/emacs.nix ];
            systems = [ system ];

            perSystem =
              { ... }:
              {
                nagy.emacs = {
                  enable = true;
                  src = ./emacs-pkg-demo;
                  name = "pkg-demo";
                  lint.mainFileCopy = true;
                };
              };
          };

          # Declares a runtime dependency, for the devShell half of
          # `packageRequires`.
          shellDemo = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/emacs.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              {
                nagy.emacs = {
                  enable = true;
                  src = ./emacs-shell-demo;
                  name = "shell-demo";
                  packageRequires = [ pkgs.emacsPackages.magit-section ];
                };
              };
          };

          # The two instances differ in one file alone, so a failure cannot be
          # the fixture's own shape.
          annotationFixture =
            src:
            flake-parts.lib.mkFlake { inherit inputs; } {
              imports = [ ../modules/emacs.nix ];
              systems = [ system ];

              perSystem =
                { ... }:
                {
                  nagy.emacs = {
                    enable = true;
                    inherit src;
                    name = "bad-annotation";
                  };
                };
            };

          malformedAnnotations = annotationFixture ./emacs-bad-annotation;

          controlAnnotations = annotationFixture (
            lib.cleanSourceWith {
              src = ./emacs-bad-annotation;
              filter = path: type: !(lib.hasSuffix "bad-annotation-extra.el" (toString path));
            }
          );

          # A crate already owns `packages.rust-simple`, so `attributeName` moves
          # the Emacs package beside it; the default name is the collision.
          namedEmacs =
            attributeName:
            flake-parts.lib.mkFlake { inherit inputs; } {
              imports = [
                ../modules/rust.nix
                ../modules/emacs.nix
              ];
              systems = [ system ];

              perSystem =
                { pkgs, ... }:
                {
                  nagy.rust = {
                    enable = true;
                    src = ./rust-simple;
                    craneLib = crane.mkLib pkgs;
                  };
                  nagy.emacs = {
                    enable = true;
                    src = ./emacs-clash-demo;
                    name = "rust-simple";
                    inherit attributeName;
                  };
                };
            };

          splitNames = namedEmacs "rust-simple-emacs";
          collidingNames = namedEmacs "rust-simple";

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

                  # The marker `checks.rust-extra-check-commands` reads.
                  extraCheckCommands.ws-core = ''
                    mkdir -p $out
                    touch $out/extra-check-ran
                  '';
                };
              };
          };

          # Differs from the top-level instance in `testInPackage` alone.
          packageChecked = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/rust.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              {
                nagy.rust = {
                  enable = true;
                  src = ./rust-simple;
                  craneLib = crane.mkLib pkgs;
                  testInPackage = true;
                };
              };
          };

          # A registry crate whose source gains a symbol only the patch adds.
          patched = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/rust.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              {
                nagy.rust = {
                  enable = true;
                  src = ./rust-patched;
                  craneLib = crane.mkLib pkgs;
                  cargoVendorPatches."cfg-if-1.0.5" = [ ./rust-patched/cfg-if.patch ];
                };
              };
          };

          # nixpkgs-configured architecture wins over the x86-64-v3 fallback.
          gccArchitecture = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/rust.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              {
                _module.args.pkgs = import inputs.nixpkgs {
                  localSystem = {
                    system = "x86_64-linux";
                    gcc.arch = "znver4";
                  };
                };
                nagy.rust = {
                  enable = true;
                  src = ./rust-simple;
                  craneLib = crane.mkLib pkgs;
                };
              };
          };

          cpuFixture =
            targetCpu:
            flake-parts.lib.mkFlake { inherit inputs; } {
              imports = [ ../modules/rust.nix ];
              systems = [ system ];

              perSystem =
                { pkgs, ... }:
                {
                  nagy.rust = {
                    enable = true;
                    src = ./rust-simple;
                    craneLib = crane.mkLib pkgs;
                    inherit targetCpu;
                  };
                };
            };

          explicitCpu = cpuFixture "x86-64-v4";
          baselineCpu = cpuFixture "x86-64";

          # One member missing: the shape `checks.workspace-members` exists to
          # catch. Evaluated, never built, because the guard is meant to fail.
          driftWorkspace = flake-parts.lib.mkFlake { inherit inputs; } {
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
            craneLib = crane.mkLib pkgs;
            # mkShell rejects an `env` attribute also passed as a derivation
            # argument.
            env.LD_LIBRARY_PATH = "";
            # A flag and a library path, for the RUSTFLAGS join checks.
            buildInputs = [ pkgs.zlib ];
            env.RUSTFLAGS = "-C debuginfo=1";
            # The installed hook, for `checks.rust-post-install`.
            postInstall = ''
              mkdir -p $out/share/rust-simple
              echo post-install > $out/share/rust-simple/hook
            '';
            # The single-package key of `extraCheckCommands`.
            extraCheckCommands.rust-simple = ''
              mkdir -p $out
              touch $out/extra-check-ran
            '';
            testInPackage = false;
          };

          # Both parts claim these with `mkDefault`; the harness names the winner.
          devShells.default = config.devShells.rust;
          packages.default = lib.mkForce config.packages.rust-simple;

          checks.rust-workspace = pkgs.linkFarm "rust-workspace-checks" (
            lib.mapAttrsToList (name: path: { inherit name path; }) workspace.checks.${system}
          );

          # crane alone names an inheriting member 0.0.1.
          checks.rust-workspace-version = pkgs.runCommand "rust-workspace-version" { } ''
            test "${workspace.packages.${system}.ws-core.version}" = "0.1.0"
            touch $out
          '';

          # Guards the guard: `wanted` has to carry the member set, the drift
          # instance has to change it, and the linkFarm above builds the
          # comparison. A failing derivation cannot be an input of a passing check.
          checks.rust-workspace-members =
            assert lib.assertMsg (
              driftWorkspace.checks.${system}.workspace-members.wanted
              != workspace.checks.${system}.workspace-members.wanted
            ) "a member list missing a member left the guard's expected names unchanged";
            pkgs.runCommand "rust-workspace-members" { } ''
              grep -qx ws-core ${workspace.checks.${system}.workspace-members.wanted}
              grep -qx ws-cli ${workspace.checks.${system}.workspace-members.wanted}
              test -e ${workspace.checks.${system}.workspace-members}
              touch $out
            '';

          # The package installs the hook's output; the doc tree does not.
          checks.rust-post-install = pkgs.runCommand "rust-post-install" { } ''
            grep -qx post-install ${config.packages.rust-simple}/share/rust-simple/hook
            test ! -e ${config.packages.rust-simple-doc}/share/rust-simple/hook
            touch $out
          '';

          # The marker in the one workspace test check and in the single-crate
          # test check; no per-member check survives to carry its own copy.
          checks.rust-extra-check-commands =
            assert lib.assertMsg (
              workspace.checks.${system} ? tests
            ) "the workspace test check is not named tests";
            assert lib.assertMsg (
              !(workspace.checks.${system} ? ws-core-tests)
            ) "a per-member test check survived beside the workspace check";
            pkgs.runCommand "rust-extra-check-commands" { } ''
              test -e ${workspace.checks.${system}.tests}/extra-check-ran
              test -e ${config.checks.default}/extra-check-ran
              touch $out
            '';

          # The switch moves the derivation, and the suite-on fixture builds.
          checks.rust-test-in-package = pkgs.runCommand "rust-test-in-package" { } ''
            test "${packageChecked.packages.${system}.rust-simple.drvPath}" \
              != "${config.packages.rust-simple.drvPath}"
            test -e ${packageChecked.packages.${system}.rust-simple}
            touch $out
          '';

          # `dev` with no debug info in the checks, absent in the optimized
          # package, and every check a leaf that stores no cargo archive.
          checks.rust-check-profile = pkgs.runCommand "rust-check-profile" { } ''
            grep -qF '("CARGO_PROFILE","dev")' ${config.checks.default.drvPath}
            grep -qF '("CARGO_PROFILE_DEV_DEBUG","0")' ${config.checks.default.drvPath}
            grep -qF '("CARGO_PROFILE","dev")' ${config.checks.clippy.drvPath}
            grep -qF '("doInstallCargoArtifacts","")' ${config.checks.default.drvPath}
            grep -qF '("doInstallCargoArtifacts","")' ${config.checks.clippy.drvPath}
            grep -qF '("doInstallCargoArtifacts","")' ${config.checks.doctests.drvPath}
            ! grep -qF '("CARGO_PROFILE"' ${config.packages.rust-simple.drvPath}
            touch $out
          '';

          # With the suite left to the check, the release deps run only the
          # package's `cargo build`: no check, no test targets.
          checks.rust-package-deps = pkgs.runCommand "rust-package-deps" { } ''
            deps=${config.packages.rust-simple.cargoArtifacts.drvPath}
            grep -qF 'cargoWithProfile build --locked' "$deps"
            ! grep -qF 'cargoWithProfile check' "$deps"
            ! grep -qF '("doCheck","1")' "$deps"
            touch $out
          '';

          # A patched vendored crate adds a symbol the upstream source lacks,
          # so only a build whose vendor tree carries the patch can pass.
          checks.rust-cargo-vendor-patch = pkgs.runCommand "rust-cargo-vendor-patch" { } ''
            test "$(${patched.packages.${system}.rust-patched}/bin/rust-patched)" = true
            touch $out
          '';

          # The gate evaluates the shell and never builds it.
          checks.rust-shell = config.devShells.rust;

          # A table merge would keep `debuginfo=1` and drop the rpath or the
          # architecture flag.
          checks.rust-shell-flags = pkgs.runCommand "rust-shell-flags" { } ''
            grep -qF -- '-Wl,-rpath' ${config.devShells.rust.drvPath}
            grep -qF -- 'debuginfo=1' ${config.devShells.rust.drvPath}
            grep -qF -- 'target-cpu=x86-64-v3' ${config.devShells.rust.drvPath}
            touch $out
          '';

          # The v3 fallback reaches every shared derivation; nixpkgs gcc.arch
          # and the targetCpu option override it, and "x86-64" opts out.
          checks.rust-target-cpu =
            let
              v3 = "target-cpu=x86-64-v3";
              has = drv: flag: lib.hasInfix flag drv.RUSTFLAGS;
              carries =
                name: drv: flag:
                lib.assertMsg (has drv flag) "rust-target-cpu: ${name} lacks ${flag}: ${drv.RUSTFLAGS}";
              omits =
                name: drv: flag:
                lib.assertMsg (!(has drv flag)) "rust-target-cpu: ${name} unexpectedly carries ${flag}";
            in
            assert carries "rust-simple" config.packages.rust-simple v3;
            assert carries "rust-simple-doc" config.packages.rust-simple-doc v3;
            assert carries "checks.default" config.checks.default v3;
            assert carries "checks.clippy" config.checks.clippy v3;
            assert carries "checks.doctests" config.checks.doctests v3;
            assert carries "checks.default" config.checks.default "debuginfo=1";
            assert carries "workspace ws-core" workspace.packages.${system}.ws-core v3;
            assert carries "workspace tests" workspace.checks.${system}.tests v3;
            assert carries "workspace clippy" workspace.checks.${system}.clippy v3;
            assert carries "gcc.arch" gccArchitecture.packages.${system}.rust-simple "target-cpu=znver4";
            assert omits "gcc.arch" gccArchitecture.packages.${system}.rust-simple v3;
            assert carries "targetCpu override" explicitCpu.packages.${system}.rust-simple
              "target-cpu=x86-64-v4";
            assert omits "targetCpu override" explicitCpu.packages.${system}.rust-simple v3;
            assert carries "baseline targetCpu" baselineCpu.packages.${system}.rust-simple "target-cpu=x86-64";
            assert omits "baseline targetCpu" baselineCpu.packages.${system}.rust-simple v3;
            assert omits "baseline targetCpu" baselineCpu.packages.${system}.rust-simple "target-cpu=x86-64-v4";
            pkgs.runCommand "rust-target-cpu" { } ''
              touch $out
            '';

          checks.emacs-shell = config.devShells.emacs;
          # Both parts claim it with `mkDefault`; this proves the pick resolves.
          checks.dev-shell-default = config.devShells.default;

          # The annotation reaches the installed package as a store path.
          checks.emacs-program-patch = pkgs.runCommand "emacs-program-patch" { } ''
            grep -rqF -- '${lib.getExe pkgs.hello}' ${config.packages.greeting-demo}
            touch $out
          '';

          # The scan's blind spot: a marker line the walk passes over. One half
          # must evaluate and the other must not, or a broken fixture passes on
          # any defect. `tryEval` is the only way a check sees one.
          checks.emacs-malformed-annotation =
            assert lib.assertMsg
              ((builtins.tryEval controlAnnotations.packages.${system}.bad-annotation.drvPath).success)
              "the fixture does not evaluate without its malformed file, so this check would pass on any defect";
            assert lib.assertMsg (
              !(builtins.tryEval malformedAnnotations.packages.${system}.bad-annotation.drvPath).success
            ) "a marker line in no accepted shape evaluated anyway, so an annotation can drop out of the scan";
            pkgs.runCommand "emacs-malformed-annotation" { } ''
              touch $out
            '';

          # `lint.mainFileCopy` names the copied main file; the grep reads that
          # name off the gate, and the built gate proves package-lint accepts it.
          checks.emacs-main-file-copy = pkgs.runCommand "emacs-main-file-copy" { } ''
            grep -qF -- 'pkg-demo-core.el' ${pkgDemo.checks.${system}.lint.drvPath} \
              || { echo "the lint gate did not point package-lint at the copy of the main file, so a -pkg.el package cannot be linted" >&2; exit 1; }
            test -e ${pkgDemo.checks.${system}.lint}
            touch $out
          '';

          # The overridable surface: an empty override must resolve to the same
          # derivation, and an `emacs` override must reach every phase.
          checks.emacs-override =
            let
              plain = config.packages.greeting-demo;
              # `f { }.drvPath` would parse as `f ({ }.drvPath)`.
              same = plain.override { };
              nox = plain.override { emacs = pkgs.emacs-nox; };
            in
            assert lib.assertMsg (
              same.drvPath == plain.drvPath
            ) "an empty override rebuilt the package, so the default arguments are not the ones used";
            assert lib.assertMsg (nox.drvPath != plain.drvPath) "overriding emacs did not reach melpaBuild";
            # The ERT phase lives inside the package, so its runner has to come
            # from the overridden package set too.
            assert lib.assertMsg (nox.checkPhase != plain.checkPhase)
              "the ERT runner ignored the overridden emacs, so the suite would test bytecode another Emacs produced";
            assert lib.assertMsg (
              nox.pname == plain.pname && nox.version == plain.version
            ) "the override changed more than the build Emacs";
            pkgs.runCommand "emacs-override" { } ''
              # The generated program patch is not an argument of the
              # overridable function, so it has to survive an override.
              grep -rqF -- '${lib.getExe pkgs.hello}' ${nox}
              touch $out
            '';

          # `buildRequires` byte-compiles the optional file and must not reach
          # the closure: the built package names no build-only store path.
          checks.emacs-build-requires =
            assert lib.assertMsg (
              !(lib.elem pkgs.emacsPackages.dash config.packages.greeting-demo.propagatedBuildInputs)
            ) "buildRequires leaked into propagatedBuildInputs, so it installs for every user";
            pkgs.runCommand "emacs-build-requires" { } ''
              compiled=$(echo ${config.packages.greeting-demo}/share/emacs/site-lisp/elpa/*/greeting-demo-optional.elc)
              test -e "$compiled"
              # `packageRequires` propagates, so it would appear here; a clean
              # 1 is a no-match, and grep exits 2 on an unreadable path.
              grep -rqF -- ${lib.escapeShellArg (toString pkgs.emacsPackages.dash)} \
                ${config.packages.greeting-demo} \
                && { echo "buildRequires is mentioned in the installed package" >&2; exit 1; }
              test $? -eq 1
              touch $out
            '';

          # The exported recipe reads `Package-Requires` when the caller names
          # no dependencies, and resolves them in `packageRequiresScope`.
          checks.emacs-lib-package-requires =
            let
              built = (import ../lib/mkEmacsPackage.nix) {
                inherit pkgs;
                src = ./emacs-shell-demo;
                name = "shell-demo";
                lastModifiedDate = "19700101000000";
              };
            in
            assert lib.assertMsg (
              built.package.packageRequires == [ pkgs.emacsPackages.magit-section ]
            ) "the recipe did not resolve the header's Package-Requires in the given set";
            pkgs.runCommand "emacs-lib-package-requires" { } ''
              test -e ${built.package}
              touch $out
            '';

          # The `emacs` option reaches `melpaBuild` and the shared runner, read
          # off two derivations; the nested instance is never built.
          checks.emacs-option =
            assert lib.assertMsg (lib.elem pkgs.emacs-nox
              otherEmacs.packages.${system}.greeting-demo.buildInputs
            ) "the emacs option did not reach melpaBuild";
            assert lib.assertMsg (
              otherEmacs.checks.${system}.lint.nativeBuildInputs != config.checks.lint.nativeBuildInputs
            ) "the wrapped runner ignores the emacs option";
            pkgs.runCommand "emacs-option" { } ''
              touch $out
            '';

          # `attributeName` moves the package and its ERT check, keeps the MELPA
          # name, and the default name is a real collision.
          checks.emacs-attribute-name =
            assert lib.assertMsg (
              !(builtins.tryEval collidingNames.packages.${system}.rust-simple.drvPath).success
            ) "two plain claims on `packages.rust-simple' evaluated anyway, so `attributeName' solves nothing";
            assert lib.assertMsg (
              splitNames.packages.${system}.rust-simple-emacs.pname == "rust-simple"
            ) "the attribute name reached the MELPA package name";
            assert lib.assertMsg (
              splitNames.checks.${system}.rust-simple-emacs.drvPath
              == splitNames.packages.${system}.rust-simple-emacs.drvPath
            ) "the ERT check did not follow the attribute";
            pkgs.runCommand "emacs-attribute-name" { } ''
              test -e ${splitNames.packages.${system}.rust-simple-emacs}/share/emacs/site-lisp/elpa
              touch $out
            '';

          # The shell half of `buildRequires`: the gate evaluates a devShell and
          # builds nothing, so this builds its inputs.
          checks.emacs-build-requires-in-shell =
            pkgs.runCommand "emacs-build-requires-in-shell"
              {
                nativeBuildInputs = config.devShells.emacs.nativeBuildInputs;
              }
              ''
                emacs -batch \
                  --eval '(package-initialize)' \
                  --eval '(require (quote dash))'
                touch $out
              '';

          # The shell half of `packageRequires`, the one Emacs in the repo that
          # cannot see it without the wrapper.
          checks.emacs-package-requires-in-shell =
            pkgs.runCommand "emacs-package-requires-in-shell"
              {
                nativeBuildInputs = shellDemo.devShells.${system}.emacs.nativeBuildInputs;
              }
              ''
                emacs -batch \
                  --eval '(package-initialize)' \
                  --eval '(require (quote magit-section))'
                touch $out
              '';

          # `checkInputs` reaches `nativeCheckInputs` and stays out of the
          # closure. It is not an attribute of the built derivation, so the drv
          # is grepped instead.
          checks.emacs-check-inputs = pkgs.runCommand "emacs-check-inputs" { } ''
            grep -qF -- ${lib.escapeShellArg (toString pkgs.git)} \
              ${config.packages.greeting-demo.drvPath} \
              || { echo "checkInputs did not reach the ERT phase" >&2; exit 1; }
            # A check-only tool must not appear in the closure; a propagated
            # dependency would.
            grep -rqF -- ${lib.escapeShellArg (toString pkgs.git)} \
              ${config.packages.greeting-demo} \
              && { echo "checkInputs is mentioned in the installed package" >&2; exit 1; }
            test $? -eq 1
            touch $out
          '';

          # `tests.byteCompile` is the phase's step, not the fixture's, and the
          # gate builds the package either way.
          checks.emacs-byte-compile-tests = pkgs.runCommand "emacs-byte-compile-tests" { } ''
            grep -qF -- 'batch-byte-compile test/*-test.el' ${config.packages.greeting-demo.drvPath} \
              || { echo "tests.byteCompile did not reach the ERT phase" >&2; exit 1; }
            touch $out
          '';

          # The shell half of `checkInputs`, where the suite runs ad hoc.
          checks.emacs-check-inputs-in-shell =
            pkgs.runCommand "emacs-check-inputs-in-shell"
              {
                nativeBuildInputs = config.devShells.emacs.nativeBuildInputs;
              }
              ''
                git --version > /dev/null
                touch $out
              '';

          # `nix flake check` builds the checks and only evaluates the packages,
          # so the package belongs in `checks` or the ERT run leaves the gate.
          checks.emacs-package-check =
            assert lib.assertMsg (
              config.checks ? greeting-demo
            ) "the package is not in checks, so `nix flake check' would skip the ERT run";
            config.packages.greeting-demo;

          # Every field of `meta` comes from the package header.
          checks.emacs-meta-from-header =
            assert lib.assertMsg (
              config.packages.greeting-demo.meta.license.spdxId == "GPL-3.0-or-later"
            ) "license was not read from the SPDX header";
            assert lib.assertMsg (
              config.packages.greeting-demo.meta.maintainers == [ pkgs.lib.maintainers.nagy ]
            ) "maintainers were not matched by email against lib.maintainers";
            assert lib.assertMsg (lib.hasPrefix "0.1.0-unstable-" config.packages.greeting-demo.version)
              "version was not read from the Version header";
            pkgs.runCommand "emacs-meta-from-header" { } ''
              test ${lib.escapeShellArg config.packages.greeting-demo.meta.homepage} = "https://github.com/nagy/common"
              test ${lib.escapeShellArg config.packages.greeting-demo.meta.description} = "Demo package for the shared flake part"
              touch $out
            '';

          # The annotated program, reached the way `nix develop` reaches it.
          checks.emacs-program-in-shell =
            pkgs.runCommand "emacs-program-in-shell"
              {
                nativeBuildInputs = config.devShells.emacs.nativeBuildInputs;
              }
              ''
                hello > /dev/null
                touch $out
              '';

          nagy.emacs = {
            enable = true;
            src = ./emacs-demo;
            name = "greeting-demo";
            # Byte-compiles `greeting-demo-optional.el`; dash stays out of
            # `packageRequires` so `checks.emacs-build-requires` has a leak to find.
            buildRequires = [
              pkgs.emacsPackages.dash
              (pkgs.emacsPackages.treesit-grammars.with-grammars (g: [ g.tree-sitter-json ]))
            ];
            # On the `PATH` of `checkPhase` and the shell, nowhere else.
            checkInputs = [ pkgs.git ];
            tests.byteCompile = true;
            # No `meta`: every field comes from the fixture's header.
          };

          # The format check covers the repository, not only this harness.
          treefmt.projectRoot = lib.cleanSource ./..;
        };
    };
}
