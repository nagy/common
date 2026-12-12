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
          # The `emacs' option needs a second `nagy.emacs' to point at a
          # different Emacs, and a perSystem holds only one.
          otherEmacs = flake-parts.lib.mkFlake { inherit inputs; } {
            imports = [ ../modules/emacs.nix ];
            systems = [ system ];

            perSystem =
              { pkgs, ... }:
              let
                # Dependencies belong to the Emacs that builds them, so setting
                # the option means taking them from its package set.
                noxPackages = pkgs.emacsPackagesFor pkgs.emacs-nox;
              in
              {
                nagy.emacs = {
                  enable = true;
                  src = ./emacs-demo;
                  name = "greeting-demo";
                  emacs = pkgs.emacs-nox;
                  # The fixture's optional layer needs them, and this instance
                  # exists to prove the Emacs choice, not to be built.
                  buildRequires = [
                    noxPackages.dash
                    (noxPackages.treesit-grammars.with-grammars (g: [ g.tree-sitter-json ]))
                  ];
                };
              };
          };

          # A package whose own name ends in `-pkg' cannot be linted against its
          # own main file, so `lint.mainFileCopy' needs a second `nagy.emacs' too:
          # a perSystem holds only one.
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

          # A package that declares a runtime dependency, which `greeting-demo'
          # keeps out on purpose so the `buildRequires' leak check has something
          # to prove. The dev-shell half of `packageRequires' needs its own
          # instance: a perSystem holds only one `nagy.emacs'.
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

          # A fixture whose secondary file carries the marker in no accepted shape.
          # The two instances below differ in that file alone, so one failing and
          # the other evaluating cannot be the fixture's own shape.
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
              # The main file alone: the control has to evaluate.
              filter = path: type: !(lib.hasSuffix "bad-annotation-extra.el" (toString path));
            }
          );

          # A flake whose own crate owns `packages.<name>' already: the Emacs
          # package moves to `attributeName' and keeps its MELPA name. The same
          # fixture with the default attribute name is the collision the option
          # exists for.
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

                  # Guards `extraCheckCommands': the marker has to land in the
                  # test output of the member it names and nowhere else.
                  extraCheckCommands.ws-core = ''
                    mkdir -p $out
                    touch $out/extra-check-ran
                  '';
                };
              };
          };

          # The same fixture with the suite left in the package build, which is
          # the one option it differs in: a guard compares the two derivations
          # to prove the switch reaches them.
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

          # The same workspace with a member missing from the list: the shape
          # `checks.workspace-members' exists to catch. It is only evaluated,
          # because the guard it produces is meant to fail.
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
            # crane comes from this flake's own inputs, not from `inputs'`:
            # `inputs'` only carries the transposed per-system attributes.
            craneLib = crane.mkLib pkgs;
            # Guards the devShell env merge: mkShell refuses an `env` attribute
            # that is also passed as a derivation argument.
            env.LD_LIBRARY_PATH = "";
            # Guards the `RUSTFLAGS` join: a table merge would keep this string
            # and drop the rpath beside it.
            buildInputs = [ pkgs.zlib ];
            env.RUSTFLAGS = "-C debuginfo=1";
            # Guards the install hook: only the package runs it, so the file it
            # writes is the one place a completion script generated from the
            # installed binary can end up.
            postInstall = ''
              mkdir -p $out/share/rust-simple
              echo post-install > $out/share/rust-simple/hook
            '';
            # Guards `extraCheckCommands' in the single-package shape: the key is
            # the package name, not the directory name.
            extraCheckCommands.rust-simple = ''
              mkdir -p $out
              touch $out/extra-check-ran
            '';
            # The part derives a test check, so this instance leaves the suite
            # out of the package build.
            testInPackage = false;
          };

          # Both parts claim `devShells.default` as an `mkDefault`, which is an
          # evaluation conflict, so the harness names the winner. A flake with
          # one part needs no such line.
          devShells.default = config.devShells.rust;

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

          # Guards `checks.workspace-members': the list of names the guard
          # compares against cargo has to be the member set, read back from the
          # derivation that does the comparing. The failing direction cannot be
          # built here (a failing derivation cannot be an input of a passing
          # check), so the assertions are the input list, the drift fixture that
          # must change it, and the linkFarm above that builds the guard.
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

          # Guards `postInstall': the package installs the hook's output, and
          # the doc tree, which installs nothing, has to stay untouched by it.
          checks.rust-post-install = pkgs.runCommand "rust-post-install" { } ''
            grep -qx post-install ${config.packages.rust-simple}/share/rust-simple/hook
            test ! -e ${config.packages.rust-simple-doc}/share/rust-simple/hook
            touch $out
          '';

          # Guards `extraCheckCommands': the command has to run inside the test
          # check of the member it names, in both the workspace and the
          # single-package shape, and in no sibling's check.
          checks.rust-extra-check-commands = pkgs.runCommand "rust-extra-check-commands" { } ''
            test -e ${workspace.checks.${system}.ws-core-tests}/extra-check-ran
            test ! -e ${workspace.checks.${system}.ws-cli-tests}/extra-check-ran
            test -e ${config.checks.default}/extra-check-ran
            touch $out
          '';

          # Guards `testInPackage`: the switch has to reach the package
          # derivation, and the fixture with the suite left on still builds.
          checks.rust-test-in-package = pkgs.runCommand "rust-test-in-package" { } ''
            test "${packageChecked.packages.${system}.rust-simple.drvPath}" \
              != "${config.packages.rust-simple.drvPath}"
            test -e ${packageChecked.packages.${system}.rust-simple}
            touch $out
          '';

          # Guards the profile split: every check reads `CARGO_PROFILE' as dev,
          # and the package, which ships optimized, reads none.
          checks.rust-check-profile = pkgs.runCommand "rust-check-profile" { } ''
            grep -qF '"CARGO_PROFILE","dev"' ${config.checks.default.drvPath}
            grep -qF '"CARGO_PROFILE","dev"' ${config.checks.clippy.drvPath}
            ! grep -qF '"CARGO_PROFILE"' ${config.packages.rust-simple.drvPath}
            touch $out
          '';

          # `nix flake check` evaluates devShells but never builds them, so a
          # shell broken at build time would leave the checks green.
          checks.rust-shell = config.devShells.rust;

          # Guards the `RUSTFLAGS` join in the devShell. A table merge would keep
          # the consumer's flag alone, so the derived rpath would vanish from the
          # one place it is meant to reach.
          checks.rust-shell-flags = pkgs.runCommand "rust-shell-flags" { } ''
            grep -qF -- '-Wl,-rpath' ${config.devShells.rust.drvPath}
            grep -qF -- 'debuginfo=1' ${config.devShells.rust.drvPath}
            touch $out
          '';
          checks.emacs-shell = config.devShells.emacs;
          # Guards the `mkDefault' claim: with both parts enabled the bare claim
          # is an evaluation conflict, so this line proves the pick resolves.
          checks.dev-shell-default = config.devShells.default;

          # Guards the `;; NIX-EMACS-PROGRAM:' patch: the fixture's annotation
          # has to reach the installed package as the program's store path. A
          # build that skipped it would install the bare name and break only at
          # runtime, where nothing looks in $PATH.
          checks.emacs-program-patch = pkgs.runCommand "emacs-program-patch" { } ''
            grep -rqF -- '${lib.getExe pkgs.hello}' ${config.packages.greeting-demo}
            touch $out
          '';

          # Guards the annotation scan against the one mistake that leaves the
          # gate green: a line carrying the marker that the scan walks past. The
          # same fixture has to evaluate with the offending file filtered out and
          # to stop evaluating with it in place, so neither half passes on an
          # unrelated error. `tryEval' is the only way a check sees an evaluation
          # failure at all.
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

          # Guards `lint.mainFileCopy': package-lint reads a `-pkg.el' main file as
          # an old-style descriptor, so the fixture's lint gate only builds when the
          # test pass points at the copied main file.  The grep reads the gate's
          # derivation to prove which file it names, because that name is the whole
          # mechanism; naming the built gate as well is what proves package-lint
          # accepts the fixture at all.
          checks.emacs-main-file-copy = pkgs.runCommand "emacs-main-file-copy" { } ''
            grep -qF -- 'pkg-demo-core.el' ${pkgDemo.checks.${system}.lint.drvPath} \
              || { echo "the lint gate did not point package-lint at the copy of the main file, so a -pkg.el package cannot be linted" >&2; exit 1; }
            test -e ${pkgDemo.checks.${system}.lint}
            touch $out
          '';

          # Guards the `makeOverridable' wrapper: the arguments a consumer can
          # override must reach `melpaBuild', and nothing else may move. An
          # empty override has to resolve to the same derivation, or the
          # defaults stopped being the ones the option tree produced.
          checks.emacs-override =
            let
              plain = config.packages.greeting-demo;
              # `f { }.drvPath' would parse as `f ({ }.drvPath)', hence the parens.
              same = plain.override { };
              nox = plain.override { emacs = pkgs.emacs-nox; };
            in
            assert lib.assertMsg (
              same.drvPath == plain.drvPath
            ) "an empty override rebuilt the package, so the default arguments are not the ones used";
            assert lib.assertMsg (nox.drvPath != plain.drvPath) "overriding emacs did not reach melpaBuild";
            # The ERT phase is inside the package, so the runner it names has to
            # come from the overridden package set too. Everything else in the
            # phase is identical between the two, so a changed text is the whole
            # signal, without leaning on a wrapper's name.
            assert lib.assertMsg (nox.checkPhase != plain.checkPhase)
              "the ERT runner ignored the overridden emacs, so the suite would test bytecode another Emacs produced";
            assert lib.assertMsg (
              nox.pname == plain.pname && nox.version == plain.version
            ) "the override changed more than the build Emacs";
            pkgs.runCommand "emacs-override" { } ''
              # The generated program patch comes from `src' and is not an argument
              # of the overridable function, so it has to survive an override.
              grep -rqF -- '${lib.getExe pkgs.hello}' ${nox}
              touch $out
            '';

          # Guards `buildRequires': the optional file has to byte-compile
          # against a package the build only knows, and the installed package
          # must not carry that package. `nix flake check' evaluates packages
          # but builds only checks, so the compiled file is asserted on the
          # derivation's output rather than on the option.
          checks.emacs-build-requires =
            assert lib.assertMsg (
              !(lib.elem pkgs.emacsPackages.dash config.packages.greeting-demo.propagatedBuildInputs)
            ) "buildRequires leaked into propagatedBuildInputs, so it installs for every user";
            pkgs.runCommand "emacs-build-requires" { } ''
              compiled=$(echo ${config.packages.greeting-demo}/share/emacs/site-lisp/elpa/*/greeting-demo-optional.elc)
              test -e "$compiled"
              # A build-only dependency leaves no store path behind. A
              # `packageRequires' entry does: it is propagated, so the built
              # package names it even where no `.elc' could. grep exits 2 when it
              # cannot read a path, so only a clean 1 counts as no match.
              grep -rqF -- ${lib.escapeShellArg (toString pkgs.emacsPackages.dash)} \
                ${config.packages.greeting-demo} \
                && { echo "buildRequires is mentioned in the installed package" >&2; exit 1; }
              test $? -eq 1
              touch $out
            '';

          # Guards the `emacs' option: the package must be built by the Emacs it
          # names, and the wrapped runner that the tests, the lint gate and the
          # shell share has to be rebuilt for it. Both are read off a
          # derivation, and the nested instance is only evaluated, so no second
          # Emacs tree is built here.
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

          # Guards `attributeName': the package and its ERT check land under the
          # attribute it names, the MELPA name stays `name', and the collision it
          # exists for is real -- the same fixture with the default attribute
          # name has to stop evaluating, or this check proves nothing.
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

          # Guards the devShell half of `buildRequires': the shell is what a
          # human loads the optional layer in, and `nix flake check' only
          # evaluates a devShell, so the check builds its inputs and requires
          # dash through Emacs.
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

          # Guards the devShell half of `packageRequires': the shell is what a
          # human loads the package's own runtime dependencies in, and
          # `nix flake check' only evaluates a devShell, so the check builds its
          # inputs and requires the declared dependency through Emacs. Without
          # `packageRequires' in the wrapper this is the one Emacs in the repo
          # that cannot see them.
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

          # Guards `checkInputs': the tool has to reach the ERT phase through
          # `nativeCheckInputs', so the installed package keeps no reference to
          # it. The fixture's `greeting-demo-check-input-test.el' is the other
          # half: it drives git, and no other option puts git on that `PATH'.
          # `nativeCheckInputs' is not an attribute of the built derivation (the
          # build uses `__structuredAttrs'), so the input is grepped out of the
          # `.drv', where a check input appears as the tool's own derivation.
          checks.emacs-check-inputs = pkgs.runCommand "emacs-check-inputs" { } ''
            grep -qF -- ${lib.escapeShellArg (toString pkgs.git)} \
              ${config.packages.greeting-demo.drvPath} \
              || { echo "checkInputs did not reach the ERT phase" >&2; exit 1; }
            # A check-only tool must not appear in the package's closure; a
            # propagated dependency would, so this grep is the split itself.
            grep -rqF -- ${lib.escapeShellArg (toString pkgs.git)} \
              ${config.packages.greeting-demo} \
              && { echo "checkInputs is mentioned in the installed package" >&2; exit 1; }
            test $? -eq 1
            touch $out
          '';

          # Guards `tests.byteCompile': `nix flake check' builds the package, so
          # the fixture's suite is already compiled in the gate; the grep proves
          # the compile step is the phase's, not the fixture's own. Without the
          # option the phase would load the tests only and stay green through a
          # warning-only defect.
          checks.emacs-byte-compile-tests = pkgs.runCommand "emacs-byte-compile-tests" { } ''
            grep -qF -- 'batch-byte-compile test/*-test.el' ${config.packages.greeting-demo.drvPath} \
              || { echo "tests.byteCompile did not reach the ERT phase" >&2; exit 1; }
            touch $out
          '';

          # Guards the devShell half of `checkInputs': the suite runs ad hoc in
          # the shell, and only the shell's `PATH' makes that work.
          checks.emacs-check-inputs-in-shell =
            pkgs.runCommand "emacs-check-inputs-in-shell"
              {
                nativeBuildInputs = config.devShells.emacs.nativeBuildInputs;
              }
              ''
                git --version > /dev/null
                touch $out
              '';

          # Guards the automatic package check: `nix flake check' builds the
          # checks and only evaluates the packages, so without this entry the
          # fixture's ERT suite would never run in its consumer's gate.
          checks.emacs-package-check =
            assert lib.assertMsg (
              config.checks ? greeting-demo
            ) "the package is not in checks, so `nix flake check' would skip the ERT run";
            config.packages.greeting-demo;

          # Guards the header parse: every field below comes from the fixture's
          # package header, so a header the module stops reading leaves `meta'
          # stale or empty while the build stays green.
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

          # The package build keeps the annotated program in its closure; the
          # shell is what a human uses. Running the program with the shell's own
          # inputs on PATH is the environment `nix develop' produces, so a shell
          # that lost the program fails here.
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
            # Backs `greeting-demo-optional.el', which the package does not
            # declare: the fixture keeps dash off `packageRequires' so that a
            # leak into the user's environment shows up in
            # `checks.emacs-build-requires'.
            buildRequires = [
              pkgs.emacsPackages.dash
              (pkgs.emacsPackages.treesit-grammars.with-grammars (g: [ g.tree-sitter-json ]))
            ];
            # Only the ERT run needs a CLI, never the package: git is put on the
            # `PATH' of `checkPhase' and the shell, and nowhere else.
            checkInputs = [ pkgs.git ];
            # The suite is compiled with warnings as errors before ERT runs it,
            # so the fixture covers the option's whole path.
            tests.byteCompile = true;
            # No `meta' on purpose: description, homepage, license,
            # maintainers and version all come from the fixture's header.
          };

          # The format check covers the repository, not only this harness.
          # cleanSource keeps .git out of the check's input.
          treefmt.projectRoot = lib.cleanSource ./..;
        };
    };
}
