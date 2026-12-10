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

      # Every `.el' under `src', read at evaluation time. Both the package
      # header and the `;; NIX-EMACS-PROGRAM:' annotations come from here, so
      # neither is restated in the consumer's flake. Reading `src' is why it must
      # be a plain path or a fetched source, not a derivation output (IFD).
      elispFiles =
        map
          (file: {
            rel = lib.removePrefix "${toString cleanSrc}/" (toString file);
            text = builtins.readFile file;
          })
          (
            lib.filter (file: lib.hasSuffix ".el" (toString file)) (lib.filesystem.listFilesRecursive cleanSrc)
          );

      # The file that carries the package header. One `nagy.emacs' is one MELPA
      # package and one MELPA package has one header, so secondary files and
      # tests may repeat the banner freely: only this file is authoritative.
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

      # A library header field, e.g. `;; URL: https://example.org'. The field
      # name is matched case-insensitively, like `lm-header' with its
      # `case-fold-search t': `;; Url:' is a spelling package-build accepts, and
      # a flake that only saw the other one would report the MELPA homepage
      # while the generated `-pkg.el' carried the real URL. The value keeps its
      # case; only the name is lowercased for comparison.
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

      # `;;; <file> --- <summary>  -*- lexical-binding: t; -*-' holds the summary
      # melpaBuild derives the `-pkg.el' description from, so `meta.description'
      # reads it instead of repeating it. The `---' is anchored right after the
      # file name: a summary containing ` --- ' must survive, and a greedy scan
      # to the last one would cut it off. Trailing period dropped: nixpkgs style.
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

      # Two copies of a version string are one copy too many, so the header owns
      # it and the flake cannot disagree.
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

      # Every `lib.licenses' entry carries its SPDX ids, some of them a list, so
      # the SPDX header resolves to the attrset the flake used to name by hand.
      # nixpkgs has no two entries for one id, which is what makes the lookup
      # unambiguous; a compound expression (`MIT OR Apache-2.0') matches nothing
      # and stops evaluation.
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

      # `;; Author: Name <mail>' becomes the record `lib.maintainers.<handle>'
      # would give, matched by address because that is what the header states.
      #
      # Read through `pkgs.lib': flake-parts hands its own nixpkgs.lib to a
      # perSystem module, and that copy resolves `maintainers/maintainer-list.nix'
      # relative to a flake-input path which lazy trees may never materialize.
      # The consumer's `pkgs' always has the list.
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

      # `Name <mail>' one or more times; a bare address is accepted too, because
      # that is also legal in the header, so the fallback takes the word that
      # holds the `@' rather than the whole `Name mail' piece.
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

      # A `-pkg.el' main file cannot be handed to package-lint: it reads that name
      # as an old-style `(define-package ...)' descriptor and stops with
      # "Malformed package descriptor file". The copy is what the second pass
      # reads instead; it lives in a directory no glob descends into, so checkdoc
      # never sees it and the first pass never lints it as a second file.
      mainFileCopyPath = ".lint-main/${cfg.name}-core.el";

      # Every top-level `.el' but the main file itself. Under `mainFileCopy' the
      # lint pass becomes two: the main file alone, where its header keeps the
      # main-file checks, then everything else as a secondary file of the copy. A
      # secondary library therefore must not restate the package's headers; the
      # copy carries them, which is the same rule the package follows.
      secondaryFiles = map (file: file.rel) (
        lib.filter (file: !(lib.hasInfix "/" file.rel) && file.rel != mainFile) elispFiles
      );

      # `name' joins the list only when the copy is the main file, because here
      # package-lint derives a secondary file's prefix from the copy's stem
      # (`<name>-core') instead of from the package name.
      sanePrefixes =
        mainFileArg:
        cfg.lint.prefixes ++ lib.optional (mainFileArg == mainFileCopyPath) (lib.escapeRegex cfg.name);

      # One wrapper carries the `packageRequires' and `buildRequires' packages
      # into every Emacs that runs the package rather than builds it: a plain
      # Emacs cannot see them, because a package installed by `elpa' sits in
      # `elpa/<pkg>-<version>', and a tree-sitter grammar is only found through
      # `treesit-extra-load-path', which the wrapper's `site-start.el' fills from
      # the packages' `lib' directories. The compile keeps `melpaBuild''s own
      # Emacs: a wrapper carries no setup hook, so passing one there would drop
      # `EMACSLOADPATH' altogether, and it carries no `withNativeCompilation', so
      # the native compile would silently stop.
      #
      # `packageRequires' belongs here for the devShell's sake: a human hacks on
      # the package together with the dependencies it declares, and without them
      # the shell is the one Emacs in the repo that cannot `require' the
      # package's own runtime dependencies. `checks.emacs-package-requires-in-shell'
      # in tests/flake.nix holds that half.
      wrapEmacs =
        emacsPackages:
        emacsPackages.emacsWithPackages (p: cfg.packageRequires ++ cfg.buildRequires ++ [ p.package-lint ]);

      # The lint gate and the devShell are separate derivations built from the
      # option tree, so they take the option's Emacs. The ERT run is part of the
      # package and takes the wrapper of the package set it is built with --
      # `ertPhase' below -- so an override of the build Emacs tests the bytecode
      # it produced instead of another Emacs's.
      runEmacs = wrapEmacs (pkgs.emacsPackagesFor cfg.emacs);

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

      programAnnotations = lib.concatMap (
        file:
        # A file that never mentions the marker is one literal split of its text,
        # not a walk of every line: `lib.hasInfix` builds a regex per call and
        # `builtins.match` compiles one per line, so the walk alone was 15% of a
        # 20 000-line repository's evaluation.  This test splits no line either
        # way, because it answers on the whole text.
        if lib.length (lib.splitString annotationMarker file.text) < 2 then
          [ ]
        else
          # Split once and walk the result.  Splitting the whole text per line
          # makes the scan quadratic in the file length, which turns a 5 000-line
          # test file into minutes of evaluation.  `concatLists` flattens the one
          # list each line answers, so the outer `concatMap` still sees annotations.
          lib.concatLists (
            lib.imap0 (
              index: line:
              let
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
                # `builtins.match` rather than `lib.hasInfix`: the latter builds a
                # regex per call, which measures four times the cost of one match,
                # and this runs on every line of a file that does carry the marker.
                # The marker is a plain word, so interpolating it needs no escaping.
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

      # The package an annotation names, looked up once: the patch below needs
      # it for `lib.getExe', the devShell needs it for PATH, and both want the
      # annotation's file and line when the attribute is wrong.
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

      # One substitution per annotation. `--replace-fail' is the point of the
      # exercise: a defcustom that moved, was reflowed or lost its string default
      # stops the build instead of shipping a package that looks a bare program
      # name up in `$PATH' at runtime.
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

      annotatedPrograms = lib.unique (map programPackage programAnnotations);

      # One "--eval <expr>" pair per expression. Escaping happens once, on the
      # whole argument list: the expressions routinely contain quotes,
      # parentheses and `\\|' alternations.
      elisp = expr: [
        "--eval"
        expr
      ];

      # A null `mainFileArg' is the first pass of `mainFileCopy': every
      # top-level file is then linted as its own main file, which is the only way
      # the package's own header keeps its main-file checks.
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

      # Byte-compilation warnings fail the build: the cheapest lint the package
      # will ever get. Silence only noisy third-party warnings, never your own.
      #
      # Takes the wrapper explicitly: the package build supplies its own, so that
      # an override moves the suite with the bytecode.
      ertPhase = emacs: ''
        runHook preCheck

        # melpaBuild unpacks the whole source tree, so the default `test' of
        # `src' is already in the build directory; a `tests.dir' pointing
        # elsewhere is not. Merge instead of copying into it, because `cp -r'
        # with an existing destination nests a second tree inside it.
        mkdir -p ./test
        cp -r ${testsDir}/. ./test

        # A fixture the suite spawns keeps a portable `#!/usr/bin/env bash'
        # line, and a build sandbox has no /usr/bin/env, so it would not run
        # here.  Rewrite the `#!' line of every executable script in the test
        # tree to an interpreter the build has; data fixtures stay untouched,
        # because only files with the exec bit are considered.  An interpreter
        # the build does not have is still the consumer's problem: it belongs
        # in `checkInputs'.
        patchShebangs ./test

        # Glob the test files so a new test/<unit>-test.el needs no flake edit.
        # printf repeats "-l %s" per match. failglob turns an empty glob into a
        # shell error, so the || guard fires even without `set -e'. Restore the
        # default immediately: later globs must not inherit failglob semantics.
        # The unquoted $test_args is intentional: the words must split back into
        # -l <file> pairs.
        shopt -s failglob
        test_args=$(printf -- "-l %s " test/*-test.el) || { echo 'no tests matched test/*-test.el' >&2; exit 1; }
        shopt -u failglob

        # ERT loads a test file rather than compiling it, so a warning-only
        # defect in the suite (an undefined function, a wrong arity, an unused
        # argument) would only fire on the line that runs. `package-initialize'
        # first, or the compile cannot resolve a declared dependency.
        ${lib.optionalString cfg.tests.byteCompile ''
          ${emacs}/bin/emacs -batch -L . -L test \
            --eval '(package-initialize)' \
            --eval '(setq byte-compile-error-on-warn t)' \
            -f batch-byte-compile test/*-test.el
        ''}

        # The dependencies are on `EMACSLOADPATH' as `<pkg>/share/emacs/site-lisp',
        # and a nixpkgs Emacs package keeps its files one level below that, in
        # `elpa/<pkg>-<version>'. `require' does not descend, so the setup hook
        # alone leaves every declared dependency unloadable here, including the
        # `packageRequires' ones. `package-initialize' is what turns those
        # directories into package dirs, the same call `elpa2nix' makes for the
        # compile; without it a test that loads the package under test, or a
        # `buildRequires' layer, fails on `Cannot open load file'.
        ${emacs}/bin/emacs -batch -L . -L test \
          --eval '(package-initialize)' \
          $test_args \
          -f ert-run-tests-batch-and-exit

        runHook postCheck
      '';

      # The package stays overridable, so a flake that consumes it as an input
      # can rebuild it against another Emacs:
      #
      #   inputs.my-package.packages.${system}.my-package.override {
      #     emacs = pkgs.emacs31;
      #   }
      #
      # The surface is the leaf of the build and nothing else, and its default
      # is the `emacs' option, so the package and the rest of the part name the
      # same Emacs. `melpaBuild' closes over the Emacs of its package set, so the
      # set is derived from `emacs' here rather than passed through: an override
      # of one argument moves every dependency with it, and a package set for a
      # different Emacs cannot ride along unnoticed. Everything else the
      # arguments below omit -- `version', `meta', the `;; NIX-EMACS-PROGRAM:'
      # patches, `testsDir' -- is computed from `cfg.src' above, at evaluation
      # time, where an override applied afterwards cannot reach it. `src' stays
      # out for that reason: an overridden source would ship the fork's code
      # while the ERT phase still ran the configured source's tests. `runEmacs'
      # stays out as well, which is the argument for the option: an override
      # moves the package alone, the option moves the tests, the lint gate and
      # the shell with it.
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
            # Never take this package from a substituter, and never ship the
            # build to a remote builder. Two different escapes, hence two
            # attributes: `allowSubstitutes = false' stops Nix substituting the
            # output (unless `always-allow-substitutes' overrides it), and
            # `preferLocalBuild' keeps the build on this machine when
            # distributed building is on. A cache can then never answer with a
            # package built from another source tree.
            allowSubstitutes = false;
            preferLocalBuild = true;
            inherit (cfg) packageRequires;
            # `packageRequires' becomes `propagatedBuildInputs' and
            # `propagatedUserEnvPkgs', which is what installs a dependency into
            # the user's environment. A build-only dependency takes the other
            # side of that split: `buildInputs' is enough for the Emacs setup
            # hook to put its `site-lisp' on `EMACSLOADPATH' for the build and
            # the install-time compile, and the output keeps no reference.
            # `nativeBuildInputs' would not: under `strictDeps' the setup hook
            # skips that list, and the compile fails on the missing library.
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
            # Only `checkPhase' sees these, so the byte-compile above is not
            # given a program it must not depend on, and the output names none
            # of them. `buildInputs' would leak them into the package's closure.
            nativeCheckInputs = cfg.checkInputs;
          }
        )
      ) { };

      hasTreefmt = options ? treefmt;

      lintCheck =
        pkgs.runCommand "${cfg.name}-lint"
          {
            # Same two attributes as the package: the gate is cheap, so a
            # cached or remotely built result is never worth having.
            allowSubstitutes = false;
            preferLocalBuild = true;
            nativeBuildInputs = [
              runEmacs
              # Gives Emacs a private writable HOME (it writes ~/.emacs.d and tramp
              # caches), so checks cannot leak state into each other.
              pkgs.writableTmpDirAsHomeHook
            ];
          }
          ''
            # `src' may be pre-filtered; copy the whole tree because test/ is part
            # of the lint surface.
            cp -r ${cleanSrc}/. .

            ${runEmacs}/bin/emacs ${
              lib.escapeShellArgs (packageLintArgs (if cfg.lint.mainFileCopy then null else mainFile))
            } ${if cfg.lint.mainFileCopy then lib.escapeShellArgs [ mainFile ] else lintFiles}
            ${lib.optionalString (cfg.lint.mainFileCopy && testsEnabled) ''
              # The copy stands in for the main file, because package-lint cannot
              # read one whose name ends in `-pkg.el'. Every other file lints as a
              # secondary file of it, so the package's own header stays the only
              # place that declares its dependencies.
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
          # The wrapper is a `runCommand' and carries no setup hook, so the plain
          # Emacs stays for its own: it is what exports the `EMACSLOADPATH' that
          # `extraPackages' and the dependencies below need, and the wrapper
          # inherits and extends it.
          cfg.emacs
        ]
        ++ cfg.devShell.extraPackages
        # A build-only dependency is exactly the optional layer a human hacks on
        # in this shell, so it arrives here rather than in a second
        # `extraPackages' entry that could disagree with the build.
        ++ cfg.buildRequires
        # The suite runs ad hoc in the shell too, so the tools the checkPhase
        # gets belong on its `PATH' as well. A setup hook in the list is a no-op
        # here: it only redirects `HOME' when the real one is not writable.
        ++ cfg.checkInputs
        # The annotated programs are already in the package's closure through the
        # substituted path. On the shell's PATH they make the documented default
        # work while hacking, instead of a hand-written `extraPackages' entry per
        # annotation.
        ++ annotatedPrograms
        ++ lib.optional hasTreefmt config.treefmt.build.wrapper;

        # The plain Emacs wins the `emacs' name on `PATH' whatever the order
        # above, and only the wrapper carries the dependencies and fills
        # `treesit-extra-load-path', so the hook puts the wrapper in front.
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
        # `nix flake check' builds every `checks.*' but only evaluates
        # `packages.*', so the ERT run inside the package build would stay out
        # of the gate. The check carries the package's name, not `default': the
        # Rust part claims `checks.default', and an `mkDefault' that lost to it
        # would drop the suite from a flake that enables both parts.
        ${cfg.attributeName} = package;
      }
      // lib.optionalAttrs cfg.lint.enable {
        lint = lintCheck;
      };

      devShells = lib.mkIf cfg.devShell.enable {
        ${cfg.devShell.name} = devShell;
        # `mkDefault' so a flake that enables one part gets a default shell for
        # free, and one that enables two can still name the winner itself. The
        # same claim on both sides is the signal, not a silent coin toss.
        default = lib.mkDefault devShell;
      };
    };
}
