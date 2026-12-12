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
  commitDate = "${builtins.substring 0 4 lastModifiedDate}-${
    builtins.substring 4 2 lastModifiedDate
  }-${builtins.substring 6 2 lastModifiedDate}";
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

      cleanSrc = lib.cleanSource cfg.src;

      # Read at evaluation time, so `src` must be a plain path or a fetched source,
      # not a derivation output.
      elispFiles =
        map
          (file: {
            rel = lib.removePrefix "${toString cleanSrc}/" (toString file);
            text = builtins.readFile file;
          })
          (
            lib.filter (file: lib.hasSuffix ".el" (toString file)) (lib.filesystem.listFilesRecursive cleanSrc)
          );

      # One package has one header, so only the main file is authoritative.
      mainFile =
        if cfg.mainFile == null then
          "${cfg.name}.el"
        else if lib.hasInfix "/" cfg.mainFile then
          throw "${cfg.mainFile}: mainFile must be a top-level file of src; melpaBuild unpacks the package at the root and the ERT phase loads from `.`"
        else
          cfg.mainFile;

      mainText =
        let
          found = lib.findFirst (file: file.rel == mainFile) null elispFiles;
        in
        if found == null then
          throw "${cfg.name}: no `${mainFile}' under src; set mainFile to the file that carries the package header"
        else
          found.text;

      # The field name is matched case-insensitively, like `lm-header`, because
      # package-build accepts both spellings; the value keeps its case.
      headerField =
        field: text:
        let
          wanted = lib.toLower field;
          values = lib.filter (value: value != null) (
            map (
              line:
              let
                parts = builtins.match ";;+[[:space:]]*([^:[:space:]]+):[[:space:]]+(.+)" line;
              in
              if parts != null && lib.toLower (lib.head parts) == wanted then lib.elemAt parts 1 else null
            ) (lib.splitString "\n" text)
          );
        in
        if values == [ ] then null else lib.trim (lib.head values);

      # The `---` is anchored right after the file name, so a summary holding
      # ` --- ` survives. Trailing period dropped, nixpkgs style.
      summary =
        let
          values = lib.filter (value: value != null) (
            map (
              line:
              let
                parts = builtins.match ";;;[[:space:]]+[^[:space:]]+[[:space:]]+---[[:space:]]+(.*)" line;
              in
              if parts == null then null else lib.trim (lib.head parts)
            ) (lib.splitString "\n" mainText)
          );
        in
        if values == [ ] then
          null
        else
          let
            value = lib.removeSuffix "." (lib.trim (lib.head (lib.splitString "-*-" (lib.head values))));
          in
          if value == "" then null else value;

      description =
        if cfg.meta.description != null then
          cfg.meta.description
        else if summary != null then
          summary
        else
          throw "${mainFile}: no summary in a `;;; <file> --- <summary>' line; set meta.description";

      # The header owns the version, so the flake cannot disagree.
      headerVersion =
        let
          value = headerField "Version" mainText;
        in
        if value == null then
          throw "${mainFile}: no `;; Version:' header, which melpaBuild requires"
        else
          value;

      version = if cfg.unstable then "${headerVersion}-unstable-${commitDate}" else headerVersion;

      homepage =
        if cfg.meta.homepage != null then
          cfg.meta.homepage
        else
          let
            url = headerField "URL" mainText;
          in
          if url != null then url else headerField "Homepage" mainText;

      # Some entries carry a list of SPDX ids. A compound expression
      # (`MIT OR Apache-2.0`) matches nothing and stops evaluation.
      licensesBySPDX = lib.listToAttrs (
        lib.concatMap (
          name:
          map (id: {
            name = lib.toLower id;
            value = pkgs.lib.licenses.${name};
          }) (lib.filter lib.isString (lib.toList (pkgs.lib.licenses.${name}.spdxId or [ ])))
        ) (lib.attrNames pkgs.lib.licenses)
      );

      licenseText =
        let
          spdx = headerField "SPDX-License-Identifier" mainText;
        in
        if spdx != null then spdx else headerField "License" mainText;

      license =
        if cfg.meta.license != null then
          cfg.meta.license
        else if licenseText == null then
          null
        else if licensesBySPDX ? ${lib.toLower licenseText} then
          licensesBySPDX.${lib.toLower licenseText}
        else if pkgs.lib.licenses ? ${licenseText} then
          pkgs.lib.licenses.${licenseText}
        else
          throw "${mainFile}: cannot map the license `${licenseText}' to a lib.licenses entry; set meta.license";

      # Matched by address, which is what the header states.
      # Read through `pkgs.lib`: the perSystem copy resolves
      # `maintainers/maintainer-list.nix` against a flake-input path that lazy trees
      # may never materialize.
      maintainersByEmail = lib.listToAttrs (
        lib.concatMap (
          handle:
          map
            (email: {
              name = lib.toLower email;
              value = pkgs.lib.maintainers.${handle};
            })
            (
              lib.filter (email: lib.isString email && lib.hasInfix "@" email) (
                lib.toList (pkgs.lib.maintainers.${handle}.email or null)
              )
            )
        ) (lib.attrNames pkgs.lib.maintainers)
      );

      # `Name <mail>` one or more times, or a bare address, which the header allows.
      emailsIn =
        value:
        let
          pieces = lib.splitString "," value;
          bracketed = lib.filter (match: match != null) (
            map (piece: builtins.match ".*<([^<>]+)>.*" piece) pieces
          );
        in
        if bracketed != [ ] then
          map lib.head bracketed
        else
          lib.filter (word: lib.hasInfix "@" word) (
            lib.concatMap (piece: lib.splitString " " (lib.replaceStrings [ "\t" ] [ " " ] piece)) pieces
          );

      maintainerHeader =
        let
          maintainer = headerField "Maintainer" mainText;
        in
        if maintainer != null then maintainer else headerField "Author" mainText;

      maintainers =
        if cfg.meta.maintainers != null then
          cfg.meta.maintainers
        else if maintainerHeader == null then
          [ ]
        else
          map (
            email:
            if maintainersByEmail ? ${lib.toLower email} then
              maintainersByEmail.${lib.toLower email}
            else
              throw "${mainFile}: no nixpkgs maintainer with the email `${email}'; set meta.maintainers instead"
          ) (emailsIn maintainerHeader);

      testsDir = if cfg.tests.dir != null then cfg.tests.dir else (cfg.src + "/test");
      testsEnabled = if cfg.tests.enable != null then cfg.tests.enable else builtins.pathExists testsDir;

      lintFiles = "*.el" + lib.optionalString testsEnabled " test/*.el";

      # package-lint reads a `-pkg.el` name as an old-style descriptor and stops with
      # "Malformed package descriptor file". The copy sits where no glob descends, so
      # checkdoc never sees it.
      mainFileCopyPath = ".lint-main/${cfg.name}-core.el";

      # Under `mainFileCopy` the pass runs twice: the main file alone, then everything
      # else as a secondary file of the copy.
      secondaryFiles = map (file: file.rel) (
        lib.filter (file: !(lib.hasInfix "/" file.rel) && file.rel != mainFile) elispFiles
      );

      # package-lint derives a secondary prefix from the copy's stem, not the name.
      sanePrefixes =
        mainFileArg:
        cfg.lint.prefixes ++ lib.optional (mainFileArg == mainFileCopyPath) (lib.escapeRegex cfg.name);

      # Carries `packageRequires` and `buildRequires` into every Emacs that runs the
      # package rather than builds it: a plain Emacs sees neither `elpa/<pkg>-<version>`
      # nor `treesit-extra-load-path`. The compile keeps `melpaBuild`'s own Emacs,
      # because a wrapper has no setup hook and no `withNativeCompilation`.
      wrapEmacs =
        emacsPackages:
        emacsPackages.emacsWithPackages (p: cfg.packageRequires ++ cfg.buildRequires ++ [ p.package-lint ]);

      # The lint gate and the shell take the option's Emacs; the ERT run takes the
      # wrapper of the Emacs it is built with, so an override tests its own bytecode.
      runEmacs = wrapEmacs (pkgs.emacsPackagesFor cfg.emacs);

      # Program pinning, declared next to the defcustom it affects:
      #
      #   ;; NIX-EMACS-PROGRAM: my-package-curl-program curl
      #   ;; NIX-EMACS-PROGRAM: my-package-python-program python3 python3.12
      #
      # The line names a defcustom and the nixpkgs attribute of the program, then
      # optionally the binary. Every `.el` under `src` is scanned; leading whitespace
      # and extra semicolons are tolerated, and anything else carrying the marker is an
      # error, because a line the scan misses ships a bare program name.
      annotationMarker = "NIX-EMACS-PROGRAM";
      annotationPattern = "[[:space:]]*;;+[[:space:]]*NIX-EMACS-PROGRAM:[[:space:]]+(.*)";

      programAnnotations = lib.concatMap (
        file:
        # `lib.hasInfix` builds a regex per call, so an unannotated file answers on one
        # split of its text instead of a match per line.
        if lib.length (lib.splitString annotationMarker file.text) < 2 then
          [ ]
        else
          # Split once, then walk: a per-line `lib.splitString` is quadratic in the length.
          lib.concatLists (
            lib.imap0 (
              index: line:
              let
                where = "${file.rel}:${toString (index + 1)}";
                rest = builtins.match annotationPattern line;
                # `lib.trim` also drops the `\r` of a CRLF checkout.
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
                # `builtins.match`, not `lib.hasInfix`: this runs on every line of an annotated
                # file.
                if builtins.match ".*${annotationMarker}.*" line != null then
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
            ) (lib.splitString "\n" file.text)
          )
      ) elispFiles;

      # Looked up once: the patch, the shell PATH and both error messages need it.
      programPackage =
        {
          where,
          symbol,
          package,
          ...
        }:
        if pkgs ? ${package} then
          pkgs.${package}
        else
          throw "${where}: `NIX-EMACS-PROGRAM: ${symbol}' names `${package}', which is not an attribute of pkgs";

      # `--replace-fail`: a defcustom that moved stops the build instead of shipping a
      # package that looks a bare name up in `$PATH`.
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
          pkg = programPackage { inherit where symbol package; };

          # `lib.getExe` needs a `meta.mainProgram`, so only when the binary is named.
          exe =
            if binary != null then
              lib.getExe' pkg binary
            else if (pkg.meta.mainProgram or null) != null then
              lib.getExe pkg
            else
              throw "${where}: `${package}' declares no meta.mainProgram; name the binary as the third field of `NIX-EMACS-PROGRAM: ${symbol}'";

          # Group 1 carries the whitespace after the symbol, so a form broken over several
          # lines still matches.
          head = builtins.match ".*(\\(defcustom[[:space:]]+${lib.escapeRegex symbol}[[:space:]]+)\"([^\"]*)\".*" text;
        in
        if head == null then
          throw "${where}: `NIX-EMACS-PROGRAM: ${symbol}' needs a `(defcustom ${symbol} \"...\")' whose default is a literal string on the same form"
        else if lib.hasSuffix "\\" (lib.elemAt head 1) then
          throw "${where}: the default of `${symbol}' holds an escaped quote; pin it in `postPatch' instead"
        else
          ''
            # `lib.getExe` only concatenates, so a mistyped binary fails at runtime.
            if [ ! -x ${lib.escapeShellArg exe} ]; then
              # No backticks: the shell would read them as command substitution.
              echo "${where}: ${exe} is not an executable; check the binary field of the NIX-EMACS-PROGRAM annotation for ${symbol}" >&2
              exit 1
            fi
            substituteInPlace ${lib.escapeShellArg rel} \
              --replace-fail ${lib.escapeShellArg "${lib.elemAt head 0}\"${lib.elemAt head 1}\""} \
              ${lib.escapeShellArg "${lib.elemAt head 0}\"${exe}\""}
          '';

      # `postPatch` is the escape hatch and may build on the annotated patches.
      postPatch = lib.concatMapStrings programPatch programAnnotations + cfg.postPatch;

      annotatedPrograms = lib.unique (map programPackage programAnnotations);

      # One `--eval` pair per expression, escaped once over the argument list.
      elisp = expr: [
        "--eval"
        expr
      ];

      # A null `mainFileArg` is the first pass of `mainFileCopy`.
      packageLintArgs =
        mainFileArg:
        [
          "--batch"
          "-l"
          "package-lint"
        ]
        ++ lib.optionals (mainFileArg != null) (elisp "(setq package-lint-main-file \"${mainFileArg}\")")
        ++ lib.concatMap (
          prefix:
          elisp "(setq package-lint--sane-prefixes (concat package-lint--sane-prefixes \"\\\\|${prefix}\"))"
        ) (sanePrefixes mainFileArg)
        ++ lib.concatMap elisp cfg.lint.extraEval
        ++ [
          "-f"
          "package-lint-batch-and-exit"
        ];

      # A warning fails the build. The wrapper arrives as an argument, so an override
      # moves the suite with the bytecode.
      ertPhase = emacs: ''
        runHook preCheck

        # `cp -r` onto an existing destination nests a tree inside itself, so merge.
        mkdir -p ./test
        cp -r ${testsDir}/. ./test

        # A fixture keeps a portable `#!/usr/bin/env bash`, which a sandbox lacks. An
        # interpreter the build does not have belongs in `checkInputs`.
        patchShebangs ./test

        # `failglob` makes an empty glob a shell error even without `set -e`, and the
        # restore has to follow at once. The unquoted `$test_args` splits back into
        # `-l <file>` pairs.
        shopt -s failglob
        test_args=$(printf -- "-l %s " test/*-test.el) || { echo 'no tests matched test/*-test.el' >&2; exit 1; }
        shopt -u failglob

        # ERT loads test files, so a warning-only defect would only fire on the line
        # that runs.
        ${lib.optionalString cfg.tests.byteCompile ''
          ${emacs}/bin/emacs -batch -L . -L test \
            --eval '(package-initialize)' \
            --eval '(setq byte-compile-error-on-warn t)' \
            -f batch-byte-compile test/*-test.el
        ''}

        # `require` does not descend into `elpa/<pkg>-<version>`, so the setup hook alone
        # leaves every declared dependency unloadable. `package-initialize` is what turns
        # those directories into package dirs.
        ${emacs}/bin/emacs -batch -L . -L test \
          --eval '(package-initialize)' \
          $test_args \
          -f ert-run-tests-batch-and-exit

        runHook postCheck
      '';

      # The surface is the leaf of the build: the Emacs, its package set and
      # `melpaBuild`, defaulting to the option's Emacs. Everything else is computed
      # from `cfg.src` at evaluation time, where an override cannot reach it: an
      # overridden `src` would ship the fork's code with the configured tests.
      package = lib.makeOverridable (
        {
          emacs ? cfg.emacs,
          emacsPackages ? pkgs.emacsPackagesFor emacs,
          melpaBuild ? emacsPackages.melpaBuild,
        }:
        melpaBuild (
          {
            pname = cfg.name;
            inherit version;
            src = cleanSrc;
            # `allowSubstitutes` and `preferLocalBuild` are two escapes, so no cache can
            # answer with a package built from another source tree.
            allowSubstitutes = false;
            preferLocalBuild = true;
            inherit (cfg) packageRequires;
            # `packageRequires` is propagated into the user's environment. A build-only
            # dependency in `buildInputs` reaches `EMACSLOADPATH` and the install-time
            # compile, and the output names none of it; `nativeBuildInputs` is skipped under
            # `strictDeps`.
            buildInputs = cfg.buildRequires;
            turnCompilationWarningToError = true;
            meta = lib.filterAttrs (_: v: v != null) {
              inherit
                description
                homepage
                license
                maintainers
                ;
              inherit (cfg.meta) longDescription platforms;
            };
          }
          // lib.optionalAttrs (postPatch != "") { inherit postPatch; }
          // lib.optionalAttrs testsEnabled {
            doCheck = true;
            checkPhase = ertPhase (wrapEmacs emacsPackages);
            # Only `checkPhase` sees these, and the output names none of them.
            nativeCheckInputs = cfg.checkInputs;
          }
        )
      ) { };

      hasTreefmt = options ? treefmt;

      lintCheck =
        pkgs.runCommand "${cfg.name}-lint"
          {
            # Two attributes, like the package: a cached or remote result is not worth having.
            allowSubstitutes = false;
            preferLocalBuild = true;
            nativeBuildInputs = [
              runEmacs
              # Emacs needs a writable HOME, or checks leak state into each other.
              pkgs.writableTmpDirAsHomeHook
            ];
          }
          ''
            # `src` may be pre-filtered, and test/ is part of the lint surface.
            cp -r ${cleanSrc}/. .

            ${runEmacs}/bin/emacs ${
              lib.escapeShellArgs (packageLintArgs (if cfg.lint.mainFileCopy then null else mainFile))
            } ${if cfg.lint.mainFileCopy then lib.escapeShellArgs [ mainFile ] else lintFiles}
            ${lib.optionalString (cfg.lint.mainFileCopy && testsEnabled) ''
              # package-lint cannot read a `-pkg.el` main file, so the copy carries the header
              # and every other file lints as its secondary.
              mkdir -p ${lib.dirOf mainFileCopyPath}
              cp ${mainFile} ${mainFileCopyPath}
              ${runEmacs}/bin/emacs ${lib.escapeShellArgs (packageLintArgs mainFileCopyPath)} ${lib.escapeShellArgs secondaryFiles} test/*.el
            ''}

            # checkdoc exits 0 even when it finds problems, so gate on output.
            lint_log=$(${runEmacs}/bin/emacs --batch -l checkdoc \
              ${lib.escapeShellArgs (elisp "(setq checkdoc-arguments-in-order-flag t)")} \
              ${lib.escapeShellArgs (elisp "(mapc (lambda (f) (checkdoc-file f)) command-line-args-left)")} \
              ${lintFiles} 2>&1)
            if [ -n "$lint_log" ]; then printf '%s\n' "$lint_log"; exit 1; fi
            touch $out
          '';

      devShell = pkgs.mkShell {
        packages = [
          runEmacs
          # The wrapper is a `runCommand` with no setup hook, so the plain Emacs stays for
          # the `EMACSLOADPATH` the dependencies need.
          cfg.emacs
        ]
        ++ cfg.devShell.extraPackages
        # The optional layer a human hacks on, taken from the build option.
        ++ cfg.buildRequires
        # The tools `checkPhase` gets belong on the shell's PATH too.
        ++ cfg.checkInputs
        # Already in the closure through the substituted path; here they make the
        # documented default work.
        ++ annotatedPrograms
        ++ lib.optional hasTreefmt config.treefmt.build.wrapper;

        # Only the wrapper carries the dependencies, so put it in front.
        shellHook = ''
          export PATH="${runEmacs}/bin:$PATH"
        '';
      };
    in
    lib.mkIf cfg.enable {
      packages = {
        ${cfg.attributeName} = package;
        default = lib.mkDefault package;
      };

      checks = {
        # `nix flake check` builds the checks and only evaluates the packages. The name
        # is the attribute, not `default`, which the Rust part claims.
        ${cfg.attributeName} = package;
      }
      // lib.optionalAttrs cfg.lint.enable {
        lint = lintCheck;
      };

      devShells = lib.mkIf cfg.devShell.enable {
        ${cfg.devShell.name} = devShell;
        # `mkDefault`, so a flake with two parts names the winner itself.
        default = lib.mkDefault devShell;
      };
    };
}
