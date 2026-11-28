# Reusable flake part: the house Emacs Lisp package build (melpaBuild).
#
# Like `modules/rust.nix`, this file imports nothing: `pkgs` arrives as a
# flake-parts perSystem argument and no input of the consumer is read.
#
#   imports = [ common.flakeModules.emacs ];
#   perSystem = { ... }: {
#     nagy.emacs = {
#       enable = true;
#       src = ./.;
#       name = "my-package";
#       meta.description = "What it does";
#     };
#   };
{
  lib,
  self,
  flake-parts-lib,
  ...
}:
let
  # Date of the consumer flake's last commit as YYYY-MM-DD, folded into the
  # version below. Read from the top-level module arguments: the perSystem-only
  # `self'` is built by transposing this flake's own outputs, so reading it from
  # a perSystem module re-enters evaluation (infinite recursion).
  #
  # `lastModifiedDate` is a UTC timestamp such as 20260922133522; a dirty or
  # non-git source has none, so fall back to the epoch instead of failing.
  lastModifiedDate = (self.sourceInfo or { }).lastModifiedDate or "19700101000000";
  commitDate = "${builtins.substring 0 4 lastModifiedDate}-${
    builtins.substring 4 2 lastModifiedDate
  }-${builtins.substring 6 2 lastModifiedDate}";
in
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { lib, ... }:
    {
      options.nagy.emacs = {
        enable = lib.mkEnableOption "the house Emacs Lisp package build (melpaBuild)";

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

        version = lib.mkOption {
          type = lib.types.str;
          default = "0.1.0";
          description = ''
            Upstream version. With `unstable = true` the module appends
            `-unstable-<date>`, so bumping this is not needed for every commit.
          '';
        };

        unstable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Append `-unstable-<YYYY-MM-DD>` to `version`, using the date of the
            consumer's last commit. Nix cannot parse arbitrary version strings,
            and an unreleased package has no tag to point at.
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

          mainFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Value for `package-lint-main-file`. Defaults to `<name>.el`.
              Mandatory once test files join the lint surface, otherwise
              package-lint treats every test file as its own package.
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
        };

        meta = {
          description = lib.mkOption {
            type = lib.types.str;
            description = "One line, without the package name and without a trailing period.";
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
            description = "License read from the file header, not guessed.";
          };

          homepage = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Project URL.";
          };

          maintainers = lib.mkOption {
            type = lib.types.listOf lib.types.unspecified;
            default = [ ];
            example = lib.literalExpression "with lib.maintainers; [ alice ]";
            description = "Maintainers.";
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

          isDefault = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Also expose the shell as `devShells.default`. Leave it off when
              another part also wants that name.
            '';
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

      cleanSrc = lib.cleanSource cfg.src;

      version = if cfg.unstable then "${cfg.version}-unstable-${commitDate}" else cfg.version;

      testsDir = if cfg.tests.dir != null then cfg.tests.dir else (cfg.src + "/test");
      testsEnabled = if cfg.tests.enable != null then cfg.tests.enable else builtins.pathExists testsDir;

      lintMainFile = if cfg.lint.mainFile != null then cfg.lint.mainFile else "${cfg.name}.el";
      lintFiles = "*.el" + lib.optionalString testsEnabled " test/*.el";

      # Program pinning, declared in the Elisp next to the defcustom it affects:
      #
      #   ;; NIX-EMACS-PROGRAM: my-package-curl-program curl
      #   ;; NIX-EMACS-PROGRAM: my-package-python-program python3 python3.12
      #
      # The line names a defcustom, the nixpkgs attribute of the program it
      # holds and, optionally, the binary inside that package. Everything else
      # is derived from the source: the `substituteInPlace' pattern includes the
      # default as written, so the annotation cannot drift away from a flake
      # copy of the same string. Every `.el' under `src' is scanned, tests
      # included: annotate the file that defines the defcustom. Reading `src' is
      # why it must be a plain path or a fetched source, not a derivation output
      # (that would be an IFD).
      #
      # The one accepted shape. Leading whitespace and extra semicolons are
      # tolerated, because the defcustom may sit inside a nested form; anything
      # else that mentions the marker is an error. A line the scan does not see
      # would ship the bare program name and keep the gate green, which is the
      # mistake this mechanism exists to prevent.
      annotationMarker = "NIX-EMACS-PROGRAM";
      annotationPattern = "[[:space:]]*;;+[[:space:]]*NIX-EMACS-PROGRAM:[[:space:]]+(.*)";

      elispFiles =
        map
          (file: {
            rel = lib.removePrefix "${toString cleanSrc}/" (toString file);
            text = builtins.readFile file;
          })
          (
            lib.filter (file: lib.hasSuffix ".el" (toString file)) (lib.filesystem.listFilesRecursive cleanSrc)
          );

      programAnnotations = lib.concatMap (
        file:
        lib.concatMap (
          index:
          let
            line = lib.elemAt (lib.splitString "\n" file.text) index;
            where = "${file.rel}:${toString (index + 1)}";
            rest = builtins.match annotationPattern line;
            # `lib.trim' also drops the `\r' of a CRLF checkout, which would
            # otherwise end up inside the last field and produce an error that
            # names a package which does exist.
            fields =
              if rest == null then
                [ ]
              else
                lib.filter (field: field != "") (
                  lib.splitString " " (builtins.replaceStrings [ "\t" ] [ " " ] (lib.trim (lib.head rest)))
                );
            count = lib.length fields;
          in
          if rest == null then
            if lib.hasInfix annotationMarker line then
              throw "${where}: an annotation must read exactly `;; NIX-EMACS-PROGRAM: <defcustom> <nixpkgs attribute> [<binary>]', got `${lib.trim line}'"
            else
              [ ]
          else if count != 2 && count != 3 then
            throw "${where}: expected a defcustom, a nixpkgs attribute and optionally a binary after `;; NIX-EMACS-PROGRAM:', got `${lib.trim line}'"
          else
            [
              {
                inherit (file) rel text;
                inherit where;
                symbol = lib.elemAt fields 0;
                package = lib.elemAt fields 1;
                binary = if count == 3 then lib.elemAt fields 2 else null;
              }
            ]
        ) (lib.range 0 (lib.length (lib.splitString "\n" file.text) - 1))
      ) elispFiles;

      # One pair of substitutions per annotation. `--replace-fail' is the point
      # of the exercise: a defcustom that moved, was reflowed or lost its string
      # default stops the build instead of shipping a package that looks a bare
      # program name up in `$PATH' at runtime.
      programPatch =
        {
          rel,
          text,
          where,
          symbol,
          package,
          binary,
        }:
        let
          pkg =
            if pkgs ? ${package} then
              pkgs.${package}
            else
              throw "${where}: `NIX-EMACS-PROGRAM: ${symbol}' names `${package}', which is not an attribute of pkgs";

          # `lib.getExe' only when the annotation names the binary: a package
          # without `meta.mainProgram' cannot answer `lib.getExe'. Neither
          # checks that the binary exists, which is why the patch below does.
          exe =
            if binary != null then
              lib.getExe' pkg binary
            else if (pkg.meta.mainProgram or null) != null then
              lib.getExe pkg
            else
              throw "${where}: `${package}' declares no meta.mainProgram; name the binary as the third field of `NIX-EMACS-PROGRAM: ${symbol}'";

          # The defcustom head up to and including the opening quote, plus the
          # default, exactly as written. Group 1 therefore carries the
          # whitespace after the symbol, which is what makes the pattern match
          # a form broken over several lines.
          head = builtins.match ".*(\\(defcustom[[:space:]]+${lib.escapeRegex symbol}[[:space:]]+)\"([^\"]*)\".*" text;
        in
        if head == null then
          throw "${where}: `NIX-EMACS-PROGRAM: ${symbol}' needs a `(defcustom ${symbol} \"...\")' whose default is a literal string on the same form"
        else if lib.hasSuffix "\\" (lib.elemAt head 1) then
          throw "${where}: the default of `${symbol}' holds an escaped quote; pin it in `postPatch' instead"
        else
          ''
            # `lib.getExe' only concatenates; a mistyped binary name would
            # patch in a path that nothing provides and fail at runtime.
            if [ ! -x ${lib.escapeShellArg exe} ]; then
              # No backticks in this message: the shell would read them as
              # command substitution.
              echo "${where}: ${exe} is not an executable; check the binary field of the NIX-EMACS-PROGRAM annotation for ${symbol}" >&2
              exit 1
            fi
            substituteInPlace ${lib.escapeShellArg rel} \
              --replace-fail ${lib.escapeShellArg "${lib.elemAt head 0}\"${lib.elemAt head 1}\""} \
              ${lib.escapeShellArg "${lib.elemAt head 0}\"${exe}\""}
          '';

      # Annotated patches first: `postPatch' is the escape hatch and may build
      # on what they produced.
      postPatch = lib.concatMapStrings programPatch programAnnotations + cfg.postPatch;

      # One "--eval <expr>" pair per expression. Escaping happens once, on the
      # whole argument list: the expressions routinely contain quotes,
      # parentheses and `\\|' alternations.
      elisp = expr: [
        "--eval"
        expr
      ];

      packageLintArgs = [
        "--batch"
        "-l"
        "package-lint"
      ]
      ++ elisp "(setq package-lint-main-file \"${lintMainFile}\")"
      ++ lib.concatMap (
        prefix:
        elisp "(setq package-lint--sane-prefixes (concat package-lint--sane-prefixes \"\\\\|${prefix}\"))"
      ) cfg.lint.prefixes
      ++ lib.concatMap elisp cfg.lint.extraEval
      ++ [
        "-f"
        "package-lint-batch-and-exit"
      ];

      # Byte-compilation warnings fail the build: the cheapest lint the package
      # will ever get. Silence only noisy third-party warnings, never your own.
      checkPhase = ''
        runHook preCheck

        # melpaBuild stages only the files matched by `files' (root *.el by
        # default), so the test tree is not in the build directory. Copy it back
        # from the store.
        cp -r ${testsDir} ./test

        # Glob the test files so a new test/<unit>-test.el needs no flake edit.
        # printf repeats "-l %s" per match. failglob turns an empty glob into a
        # shell error, so the || guard fires even without `set -e'. Restore the
        # default immediately: later globs must not inherit failglob semantics.
        # The unquoted $test_args is intentional: the words must split back into
        # -l <file> pairs.
        shopt -s failglob
        test_args=$(printf -- "-l %s " test/*-test.el) || { echo 'no tests matched test/*-test.el' >&2; exit 1; }
        shopt -u failglob
        emacs -batch -L . -L test \
          $test_args \
          -f ert-run-tests-batch-and-exit

        runHook postCheck
      '';

      package = pkgs.emacsPackages.melpaBuild (
        {
          pname = cfg.name;
          inherit version;
          src = cleanSrc;
          inherit (cfg) packageRequires;
          turnCompilationWarningToError = true;
          meta = lib.filterAttrs (_: v: v != null) {
            inherit (cfg.meta)
              description
              longDescription
              license
              homepage
              maintainers
              platforms
              ;
          };
        }
        // lib.optionalAttrs (postPatch != "") { inherit postPatch; }
        // lib.optionalAttrs testsEnabled {
          doCheck = true;
          inherit checkPhase;
        }
      );

      hasTreefmt = options ? treefmt;

      lintCheck =
        pkgs.runCommand "${cfg.name}-lint"
          {
            nativeBuildInputs = [
              (pkgs.emacsPackages.emacsWithPackages (p: [ p.package-lint ]))
              # Gives Emacs a private writable HOME (it writes ~/.emacs.d and tramp
              # caches), so checks cannot leak state into each other.
              pkgs.writableTmpDirAsHomeHook
            ];
          }
          ''
            # `src' may be pre-filtered; copy the whole tree because test/ is part
            # of the lint surface.
            cp -r ${cleanSrc}/. .

            emacs ${lib.escapeShellArgs packageLintArgs} ${lintFiles}

            # checkdoc exits 0 even when it finds problems, so gate on output.
            lint_log=$(emacs --batch -l checkdoc \
              ${lib.escapeShellArgs (elisp "(setq checkdoc-arguments-in-order-flag t)")} \
              ${lib.escapeShellArgs (elisp "(mapc (lambda (f) (checkdoc-file f)) command-line-args-left)")} \
              ${lintFiles} 2>&1)
            if [ -n "$lint_log" ]; then printf '%s\n' "$lint_log"; exit 1; fi
            touch $out
          '';

      devShell = pkgs.mkShell {
        packages = [
          pkgs.emacs
        ]
        ++ cfg.devShell.extraPackages
        ++ lib.optional hasTreefmt config.treefmt.build.wrapper;
      };
    in
    lib.mkIf cfg.enable {
      packages = {
        ${cfg.name} = package;
        default = lib.mkDefault package;
      };

      checks = lib.mkIf cfg.lint.enable {
        lint = lintCheck;
      };

      devShells = lib.mkIf cfg.devShell.enable (
        {
          ${cfg.devShell.name} = devShell;
        }
        // lib.optionalAttrs cfg.devShell.isDefault {
          default = devShell;
        }
      );
    };
}
