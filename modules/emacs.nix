# The house Emacs package build, `melpaBuild`-based.
#
# Imports nothing: `pkgs` arrives from perSystem and no consumer input is read.
# The version carries the consumer flake's last commit date.
{
  lib,
  self,
  flake-parts-lib,
  ...
}:
let
  # The consumer flake's last commit date, part of the unstable version below.
  # Read from the top-level arguments: the perSystem `self` is built by
  # transposing this flake's own outputs and re-enters evaluation.
  lastModifiedDate = (self.sourceInfo or { }).lastModifiedDate or "19700101000000";
in
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    {
      lib,
      pkgs,
      config,
      ...
    }:
    {
      options.nagy.emacs = {
        enable = lib.mkEnableOption "the house Emacs Lisp package build (melpaBuild)";

        emacs = lib.mkOption {
          type = lib.types.package;
          default = pkgs.emacs;
          defaultText = lib.literalExpression "pkgs.emacs";
          example = lib.literalExpression "pkgs.emacs-nox";
          description = ''
            Emacs that builds the package, runs its tests and the lint gate, and
            fills the dev shell. A plain Emacs derivation only: an
            `emacsWithPackages` result carries no setup hook, so the build would
            lose the load path of every dependency, and no
            `withNativeCompilation`, so the native compile would silently stop.
            Extra Elisp packages belong in `packageRequires' and
            `buildRequires'; the part wraps them itself.
          '';
          apply =
            value:
            if value ? withNativeCompilation then
              value
            else
              throw "nagy.emacs.emacs must be a plain Emacs derivation, not an `emacsWithPackages' result: a wrapper carries no setup hook, so the load path of every dependency would disappear, and no `withNativeCompilation', so the native compile would be skipped";
        };

        src = lib.mkOption {
          type = lib.types.path;
          description = ''
            Directory holding the package's `*.el` files. Relative paths
            resolve against the consumer's flake, e.g. `src = ./.`.
          '';
        };

        name = lib.mkOption {
          type = lib.types.str;
          example = "my-package";
          description = ''
            Package name. Must match the `;;; <name>.el ---` header and the
            file name, or `require` breaks after installation.
          '';
        };

        attributeName = lib.mkOption {
          type = lib.types.str;
          default = config.nagy.emacs.name;
          defaultText = lib.literalExpression "config.nagy.emacs.name";
          example = "my-package-emacs";
          description = ''
            Flake attribute the package and its ERT check land under:
            `packages.<attributeName>` and `checks.<attributeName>`. Defaults to
            `name`, which is right until another part of the same flake claims
            the same attribute, e.g. a crane member whose crate carries the
            package's name. Only the attribute moves: the MELPA name, the main
            file and the header stay `name`.
          '';
        };

        mainFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "other-name.el";
          description = ''
            File that carries the package header, at the top level of `src`.
            Defaults to `<name>.el`. Every `meta` field not set below is read
            from it, and package-lint treats it as the package, so secondary
            files and tests may repeat the banner without becoming a second
            truth. A file in a subdirectory is refused: melpaBuild unpacks the
            package at the source root and the ERT phase loads from `.`, so a
            nested file would build without its own tests running.
          '';
        };

        unstable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Append `-unstable-<YYYY-MM-DD>` to the `Version:` header, using the
            date of the consumer's last commit. Nix cannot parse arbitrary
            version strings, and an unreleased package has no tag to point at.
          '';
        };

        packageRequires = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.emacsPackages.magit ]";
          description = ''
            Elisp dependencies from the `Package-Requires` header, as
            derivations. Anything without an `emacsPackages` entry has to be
            built by another part of the same flake and passed here.
          '';
        };

        buildRequires = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.emacsPackages.evil ]";
          description = ''
            Elisp packages the source needs to byte-compile and test but not to
            run: an optional integration layer that `require`s its target only
            when the user asks for it. They join the load path of the build and
            the test run, and the dev shell, without joining `packageRequires',
            so installing this package never installs them for its users.
          '';
        };

        checkInputs = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.git ]";
          description = ''
            Packages the ERT run needs on `PATH': a program the suite drives
            with `call-process', or a setup hook such as
            `pkgs.writableTmpDirAsHomeHook' for a suite that writes to `HOME'.
            They are native check inputs, so they exist only while `checkPhase'
            runs and the installed package names none of them. Elisp
            dependencies belong in `buildRequires', which also fills the load
            path.
          '';
        };

        postPatch = lib.mkOption {
          type = lib.types.lines;
          default = "";
          example = lib.literalExpression ''
            substituteInPlace other.el --replace-fail "old" "new"
          '';
          description = ''
            Shell lines run before the package is byte-compiled, after the
            patches generated from `;; NIX-EMACS-PROGRAM:` annotations. The
            usual use is rewriting a hardcoded value to a store path, so the
            installed package does not depend on `$PATH`. A program name held
            by a `defcustom` needs none of this: annotate the defcustom
            instead.
          '';
        };

        tests = {
          enable = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = ''
              Run `test/*-test.el` under ERT during the package build. `null`
              (the default) enables it when `<src>/test` exists.
            '';
          };

          dir = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = ''
              Test directory. Defaults to `<src>/test`. Tests live outside the
              installed files: MELPA `files` specs never descend into
              subdirectories, so the test tree never ships.
            '';
          };

          byteCompile = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Byte-compile `test/*-test.el` with `byte-compile-error-on-warn`
              before the ERT run. ERT loads a test file, it does not compile it,
              so without this a warning-only defect in the suite (an undefined
              function, a wrong arity, an unused argument) reaches the gate only
              if the offending line happens to run.
            '';
          };
        };

        lint = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Add `checks.lint`: package-lint and checkdoc over the package and
              its tests. Byte-compilation alone does not catch missing headers,
              unprefixed definitions or docstring problems.
            '';
          };

          prefixes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            example = [ "my-prefix" ];
            description = ''
              Extra regexp alternatives for `package-lint--sane-prefixes`, for
              symbols that use a shorter prefix than the file name suggests.
            '';
          };

          extraEval = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = ''
              Raw Elisp evaluated before package-lint runs. package-lint assumes
              online ELPA; dependencies missing from it need stub entries, which
              are one `advice-add` on `package-initialize` each.
            '';
          };

          mainFileCopy = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Lint the tests through a renamed copy of the main file. package-lint
              reads a `package-lint-main-file` whose name ends in `-pkg.el` as an
              old-style `(define-package ...)` descriptor, so a package named
              `foo-pkg` cannot be linted against its own main file: it stops with
              "Malformed package descriptor file". With this option the gate lints
              the main file on its own first, so its header keeps the main-file
              checks, then lints the other top-level `*.el` files and `test/*.el`
              against `.lint-main/<name>-core.el`, a copy that no glob or checkdoc
              run reaches. Its stem is not the package name, so `name` joins the
              sane prefixes for that second pass.
            '';
          };
        };

        meta = {
          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              One line, without the package name and without a trailing period.
              `null` (the default) reads the `;;; <file> --- <summary>` line of
              the main file, which is also what melpaBuild puts in the
              generated `-pkg.el`.
            '';
          };

          longDescription = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Two to five sentences: what it does, how, and any non-obvious setup.";
          };

          license = lib.mkOption {
            type = lib.types.unspecified;
            default = null;
            example = lib.literalExpression "lib.licenses.gpl3Plus";
            description = ''
              License as a `lib.licenses` entry. `null` (the default) reads
              `;; SPDX-License-Identifier:` from the header, falling back to
              `;; License:`, and fails when the value matches no `spdxId`.
            '';
          };

          homepage = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Project URL. `null` (the default) reads `;; URL:` from the header,
              falling back to `;; Homepage:`. With neither, melpaBuild supplies
              its own default, the `https://melpa.org/#/<name>` page.
            '';
          };

          maintainers = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.unspecified);
            default = null;
            example = lib.literalExpression "with lib.maintainers; [ alice ]";
            description = ''
              Maintainers. `null` (the default) reads `;; Maintainer:`, falling
              back to `;; Author:`, and maps every `<email>` to its nixpkgs
              maintainer; an empty list claims none. An address that nixpkgs
              does not know stops evaluation, so a typo cannot ship silently.
              An address written without `@` is not an address and is ignored.
            '';
          };

          platforms = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = lib.platforms.linux;
            description = "Platforms the package and its dependencies support.";
          };
        };

        devShell = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Provide a development shell with Emacs.";
          };

          name = lib.mkOption {
            type = lib.types.str;
            default = "emacs";
            description = "Attribute name of the development shell.";
          };

          extraPackages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [ ];
            description = "Extra packages for the development shell, e.g. the CLI the package drives.";
          };
        };
      };
    }
  );

  config.perSystem =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.nagy.emacs;
      built = (import ../lib/mkEmacsPackage.nix) {
        inherit pkgs lib lastModifiedDate;
        inherit (cfg)
          emacs
          src
          name
          mainFile
          unstable
          packageRequires
          buildRequires
          checkInputs
          postPatch
          tests
          lint
          meta
          devShell
          ;
        treefmtWrapper = if options ? treefmt then config.treefmt.build.wrapper else null;
      };
    in
    lib.mkIf cfg.enable {
      packages = {
        ${cfg.attributeName} = built.package;
        default = lib.mkDefault built.package;
      };

      checks = {
        # `nix flake check` builds the checks and only evaluates the packages. The name
        # is the attribute, not `default`, which the Rust part claims.
        ${cfg.attributeName} = built.package;
      }
      // lib.optionalAttrs cfg.lint.enable {
        lint = built.lintCheck;
      };

      devShells = lib.mkIf cfg.devShell.enable {
        ${cfg.devShell.name} = built.devShell;
        # `mkDefault`, so a flake with two parts names the winner itself.
        default = lib.mkDefault built.devShell;
      };
    };
}
