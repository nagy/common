# Reusable flake part: the house Rust build (crane-based).
#
# The module deliberately imports nothing. `pkgs` arrives as a flake-parts
# perSystem argument, `craneLib` as an option, so this file cannot pin a
# nixpkgs or a crane behind the consumer's back and cannot read the
# consumer's inputs (flake.parts best practices: no assumptions about, no
# traversal of, `inputs`).
#
# Consumers wire it up like this:
#
#   imports = [ common.flakeModules.rust ];
#   perSystem = { pkgs, inputs', ... }: {
#     nagy.rust = {
#       enable = true;
#       src = ./.;
#       craneLib = inputs'.crane.mkLib pkgs;
#     };
#   };
#
# Everything the flake itself used to spell out (packages, apps, checks,
# devShell, formatter settings) is derived from that. A workspace also gets
# `checks.workspace-members`, the one check that is about the flake rather
# than about a member.
{ lib, flake-parts-lib, ... }:
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { lib, ... }:
    {
      options.nagy.rust = {
        enable = lib.mkEnableOption "the house Rust build (crane)";

        src = lib.mkOption {
          type = lib.types.path;
          description = ''
            Repository root. Relative paths resolve against the consumer's
            flake, e.g. `src = ./.`.
          '';
        };

        craneLib = lib.mkOption {
          type = lib.types.attrs;
          description = ''
            A crane library evaluated against the same `pkgs`, e.g.
            `craneLib = inputs'.crane.mkLib pkgs;`. Passed in rather than
            imported so the consumer owns the crane version.
          '';
        };

        cleanSource = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Pass `src` through crane's `cleanCargoSource`, which keeps
            directories, `*.rs`, `*.toml`, `Cargo.lock` and `.cargo/config` and
            drops every other file. Turn it off and hand in an already filtered
            source when the crate reads non-Rust assets (locales, migrations,
            templates) at build time.
          '';
        };

        cargoToml = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = ''
            Manifest of the single package to build. Defaults to
            `<src>/Cargo.toml`. Ignored when `members` is non-empty.
          '';
        };

        members = lib.mkOption {
          type = lib.types.attrsOf lib.types.path;
          default = { };
          description = ''
            Workspace members, as `{ <cargo package name> = <Cargo.toml>; }`.
            Each member gets its own dependency derivation and its own set of
            packages, checks and docs, because cargo fingerprints dependencies
            per invocation: one shared dependency derivation would silently
            recompile the whole graph inside every package.

            The keys are what becomes `-p <member>`, so they must be cargo
            package names, not directory names. `checks.workspace-members`
            compares them against the workspace cargo reports and fails the
            build when the two sets differ, which is how a member added to the
            workspace anywhere gains its tests, clippy run and docs.
          '';
        };

        primary = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Member that backs `packages.default` and `apps.default`. Required
            once `members` is non-empty.
          '';
        };

        buildInputs = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.openssl ]";
          description = ''
            System libraries the crate compiles against (through its `-sys`
            crate) and links at runtime.
          '';
        };

        nativeBuildInputs = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.pkg-config pkgs.cmake pkgs.llvmPackages.libclang ]";
          description = ''
            Build tools the `-sys` crates need: pkg-config for `.pc` probes,
            cmake for vendored C libraries, libclang for bindgen.
          '';
        };

        env = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = lib.literalExpression ''{ LIBCLANG_PATH = "''${pkgs.llvmPackages.libclang.lib}/lib"; }'';
          description = ''
            Extra environment for every derivation and the devShell, e.g.
            `LIBCLANG_PATH` for bindgen.
          '';
        };

        postInstall = lib.mkOption {
          type = lib.types.lines;
          default = "";
          example = "installShellCompletion --cmd foo --bash <($out/bin/foo complete bash)";
          description = ''
            Shell snippet for `buildPackage`'s `postInstall`, run once cargo has
            installed the binary into `$out`. Assets that are not part of `cargo
            install` belong here: shell completions, man pages, icons. A
            completion script may therefore call the installed program back.

            Only the package runs it. `-doc`, the tests and clippy install
            nothing, so they ignore it. Tools the snippet needs go in
            `nativeBuildInputs`.
          '';
        };

        testInPackage = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Run the member's test suite in the package's own check phase, in the
            package's profile. The module derives `checks.<member>-tests` in the
            debug profile either way, so a consumer that builds the package too
            can turn this off and run the suite once, in the check.
          '';
        };

        linkRunpath = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Bake `buildInputs` into the binary's DT_RUNPATH by adding
            `autoPatchelfHook` in postFixup. Needed for libraries that are
            `dlopen`ed at runtime: Nix's fixup shrinks RUNPATH to the
            DT_NEEDED libs, and a plain `-C link-arg=-Wl,-rpath` does not
            survive that.
          '';
        };

        cargoExtraArgs = lib.mkOption {
          type = lib.types.str;
          default = "";
          example = "--features wayland";
          description = ''
            Extra cargo arguments, appended to `--locked` and (for workspace
            members) `-p <member>`. The same string is used by every
            derivation that shares a member's dependency artifacts, which is
            what keeps them reusable.
          '';
        };

        extraCheckCommands = lib.mkOption {
          type = lib.types.attrsOf lib.types.lines;
          default = { };
          example = lib.literalExpression ''
            { my-cli = "cargoWithProfile test -p my-cli --test paints --locked -- --ignored"; }
          '';
          description = ''
            Shell commands appended to a member's test check, keyed by member
            name (by `pname` in a single-package repository), after the plain
            suite has run. `cargoWithProfile` is in scope, so a second invocation
            names the same profile and the same arguments, and the binary it runs
            was already linked by the suite.
          '';
        };

        app = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Expose `apps.default` for the primary package. Turn off for a
            library-only repository, or when the package installs no binary.
          '';
        };

        bin = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Binary inside the primary package that `apps.default` runs.
            Defaults to the crate name.
          '';
        };

        doctests = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Run a `cargo test --doc` check. `null` (the default) derives it
            from the manifest directory: on when `<manifest>/src/lib.rs`
            exists, off otherwise, because `cargo test --doc` fails on a
            binary-only package with "no library targets found".
          '';
        };

        devShell = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Provide a crane development shell.";
          };

          name = lib.mkOption {
            type = lib.types.str;
            default = "rust";
            description = "Attribute name of the development shell.";
          };

          extraPackages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [ ];
            description = "Extra packages for the development shell.";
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
      cfg = config.nagy.rust;

      # crane reads pname, version and the package description from the
      # manifest, so the flake never restates them. The module asks crane for
      # the names only to key its own outputs.
      pnameOf = manifest: (cfg.craneLib.crateNameFromCargoToml { cargoToml = manifest; }).pname;

      singleManifest = if cfg.cargoToml != null then cfg.cargoToml else (cfg.src + "/Cargo.toml");

      rootToml = builtins.fromTOML (builtins.readFile singleManifest);
      rootVersion = lib.attrByPath [ "workspace" "package" "version" ] (throw ''
        nagy.rust: a member inherits `version` from the workspace, but
        ${singleManifest} has no [workspace.package] version
      '') rootToml;

      # cargo's workspace inheritance is resolved here: crane reads only the
      # manifest it is pointed at and would fall back to 0.0.1 (with a warning)
      # for every member that says `version.workspace = true`.
      versionOf =
        manifest:
        let
          version = ((builtins.fromTOML (builtins.readFile manifest)).package or { }).version or null;
        in
        if builtins.isAttrs version && (version.workspace or false) then rootVersion else version;

      # Buildable packages: the one root manifest, or every workspace member.
      targets =
        if cfg.members == { } then
          [
            {
              name = pnameOf singleManifest;
              manifest = singleManifest;
              cargoExtraArgs = "";
              version = versionOf singleManifest;
            }
          ]
        else
          lib.mapAttrsToList (name: manifest: {
            inherit name manifest;
            cargoExtraArgs = "-p ${name}";
            version = versionOf manifest;
          }) cfg.members;

      # crane's cargo filter keeps directories, `*.rs`, `*.toml`, `Cargo.lock`
      # and `.cargo/config`; git-tracked assets of any other kind (locales,
      # migrations, fixtures read with `include_str!`) are dropped, which is why
      # `cleanSource` can be turned off.
      src = if cfg.cleanSource then cfg.craneLib.cleanCargoSource cfg.src else cfg.src;

      # The one cargo invocation per target. Dependencies are fingerprinted per
      # invocation, so deps drv, package, checks and docs must all receive
      # byte-identical arguments or the artifacts stop being reusable.
      commonArgs =
        target:
        {
          inherit src;
          inherit (cfg) env buildInputs nativeBuildInputs;
          cargoToml = target.manifest;
          cargoExtraArgs = lib.concatStringsSep " " (
            [ "--locked" ]
            ++ lib.optional (target.cargoExtraArgs != "") target.cargoExtraArgs
            ++ lib.optional (cfg.cargoExtraArgs != "") cfg.cargoExtraArgs
          );
        }
        // lib.optionalAttrs (target.version != null) { inherit (target) version; };

      # The profile of every check. A test binary gains nothing from link-time
      # optimization: the suite links in a fraction of the time and keeps line
      # tables, so a failure still names its line. `debug = 1` writes line tables
      # only and skips the full debuginfo.
      # cargo keys every artifact on its profile, so the checks need their own
      # dependency derivation: a release cache answers no dev-profile request.
      devEnv = {
        CARGO_PROFILE = "dev";
        CARGO_PROFILE_DEV_DEBUG = "1";
        CARGO_PROFILE_TEST_DEBUG = "1";
      };

      buildTarget =
        target:
        let
          args = commonArgs target;

          # The same build in the profile of the checks. Only `env` differs, so
          # the flags, the inputs and the arguments stay byte-identical.
          checkArgs = args // {
            env = args.env // devEnv;
          };

          # The cache of the package and of its docs.
          cargoArtifacts = cfg.craneLib.buildDepsOnly args;

          # The cache of the checks below.
          cargoArtifactsDev = cfg.craneLib.buildDepsOnly checkArgs;

          package = cfg.craneLib.buildPackage (
            args
            // {
              inherit cargoArtifacts;
              inherit (cfg) postInstall;
              doCheck = cfg.testInPackage;
            }
            // lib.optionalAttrs cfg.linkRunpath {
              # autoPatchelfHook runs after the RUNPATH shrink, so the appended
              # paths survive into the final binary.
              nativeBuildInputs = args.nativeBuildInputs ++ [ pkgs.autoPatchelfHook ];
              # An empty entry would reach patchelf as `--append-rpaths ""`,
              # which means `.`, so only append a real library path.
              appendRunpaths = lib.optional (cfg.buildInputs != [ ]) (lib.makeLibraryPath cfg.buildInputs);
            }
          );

          # crane fills meta.description for buildPackage outputs only, so
          # every check below states its own.
          docs = cfg.craneLib.cargoDoc (
            args
            // {
              inherit cargoArtifacts;
              meta.description = "API documentation";
            }
          );

          tests = cfg.craneLib.cargoTest (
            checkArgs
            // {
              cargoArtifacts = cargoArtifactsDev;
              # Crane's check phase ends with `runHook postCheck`, so these run
              # after the plain suite, over the binary it already linked.
              postCheck = lib.attrByPath [ target.name ] "" cfg.extraCheckCommands;
              meta.description = "${target.name} test suite";
            }
          );

          # `--all-features` lints feature-gated code, but those features are not
          # in the dependency derivation, so clippy recompiles dependencies once
          # per lockfile change. The check itself is cached by Nix.
          clippy = cfg.craneLib.cargoClippy (
            checkArgs
            // {
              cargoArtifacts = cargoArtifactsDev;
              cargoClippyExtraArgs = "--all-targets --all-features -- --deny warnings";
              meta.description = "Clippy check";
            }
          );

          doctests = cfg.craneLib.cargoDocTest (
            checkArgs
            // {
              cargoArtifacts = cargoArtifactsDev;
              meta.description = "Doctests";
            }
          );

          runDoctests =
            if cfg.doctests != null then
              cfg.doctests
            else
              builtins.pathExists (builtins.dirOf target.manifest + "/src/lib.rs");
        in
        {
          inherit
            target
            package
            docs
            tests
            clippy
            doctests
            runDoctests
            ;
        };

      built = map buildTarget targets;

      byName = map (t: {
        name = t.target.name;
        value = t;
      }) built;

      # Package outputs: the build itself plus the static rustdoc tree, which
      # reuses the same cargoArtifacts, so only doc crates compile.
      packageOutputs = lib.concatMap (t: [
        {
          name = t.target.name;
          value = t.package;
        }
        {
          name = "${t.target.name}-doc";
          value = t.docs;
        }
      ]) built;

      primaryName =
        if cfg.primary != null then
          cfg.primary
        else if cfg.members == { } then
          (lib.head built).target.name
        else
          throw "nagy.rust.primary must name the member that backs packages.default";

      primary =
        (lib.listToAttrs byName).${primaryName} or (throw ''
          nagy.rust.primary: no buildable package named "${primaryName}"
        '');

      # `members' is a hand-written list and cargo keeps its own idea of the
      # workspace, so a member the list misses loses its tests, clippy run and
      # docs from the gate without any evaluation failing. The two sets are
      # compared in a build, the only place cargo can answer. Names only: the
      # attribute keys are what becomes `-p <member>'.
      membersCheck =
        let
          # Sorted here so the diff below reports only real differences.
          wanted = pkgs.writeText "workspace-members-wanted" (
            lib.concatMapStrings (name: "${name}\n") (lib.sort (a: b: a < b) (lib.attrNames cfg.members))
          );
        in
        pkgs.runCommand "workspace-members"
          {
            nativeBuildInputs = [
              pkgs.cargo
              pkgs.jq
              # A sandbox home is `/homeless-shelter', which cargo would try to
              # write its config into. The hook points `HOME' at `$TMPDIR'.
              pkgs.writableTmpDirAsHomeHook
            ];
            # The filtered source, so this reads exactly the manifests the builds
            # get; a member the filter dropped fails here instead of building
            # half a workspace.
            inherit src;
            inherit wanted;
          }
          ''
            cargo metadata --no-deps --offline --format-version 1 \
              --manifest-path $src/Cargo.toml > $TMPDIR/metadata.json
            jq -r '.packages[].name' $TMPDIR/metadata.json | sort -u > $TMPDIR/found
            if ! diff -u $wanted $TMPDIR/found; then
              echo "" >&2
              echo "nagy.rust.members does not match the workspace cargo reports:" >&2
              echo "  '-' is listed by the flake but is no workspace member," >&2
              echo "  '+' is a workspace member the flake does not list, so its tests," >&2
              echo "      clippy run and docs would stay out of the gate." >&2
              exit 1
            fi
            touch $out
          '';

      # Single-crate repositories keep the plain check names the house style
      # uses; workspaces prefix them per member so they cannot collide, and a
      # workspace gets no `checks.default` because picking one member would
      # hide the others from `nix build .#checks`.
      checkName = t: suffix: if cfg.members == { } then suffix else "${t.target.name}-${suffix}";
      testsCheckName = t: checkName t (if cfg.members == { } then "default" else "tests");

      hasTreefmt = options ? treefmt;

      # Kept identical to the package's rpath handling so that `cargo run` in
      # the devShell links the same way the sandboxed build does.
      rpathFlags = lib.concatStringsSep " " (
        map (p: "-C link-arg=-Wl,-rpath,${p}") (
          lib.filter (p: p != "") (lib.splitString ":" (lib.makeLibraryPath cfg.buildInputs))
        )
      );

      devShell = cfg.craneLib.devShell {
        packages = cfg.devShell.extraPackages ++ lib.optional hasTreefmt config.treefmt.build.wrapper;
        inherit (cfg) buildInputs;
        # The sandbox wires these up itself; an interactive `cargo build` does
        # not, so the shell has to carry them explicitly. They go inside `env`
        # because mkShell rejects an `env` attribute that is also a derivation
        # argument.
        # The consumer's `env` wins, except on `RUSTFLAGS`: a table merge replaces
        # the whole string, so a consumer that names a linker would drop the
        # rpath beside it. The two are joined instead, and a `cargo build` in the
        # shell then finds the `dlopen`ed libraries from the binary's own
        # RUNPATH, with no help from `LD_LIBRARY_PATH`.
        env = {
          LD_LIBRARY_PATH = lib.makeLibraryPath cfg.buildInputs;
          RUSTFLAGS = rpathFlags;
        }
        // cfg.env
        // lib.optionalAttrs (cfg.env ? RUSTFLAGS) {
          RUSTFLAGS = lib.concatStringsSep " " (
            lib.filter (flag: flag != "") [
              rpathFlags
              cfg.env.RUSTFLAGS
            ]
          );
        };
      };
    in
    lib.mkIf cfg.enable {
      packages = (lib.listToAttrs packageOutputs) // {
        # A default priority: a flake with several parts has more than one
        # candidate, and then the consumer names the one it wants instead of
        # this module picking silently.
        default = lib.mkDefault primary.package;
      };

      checks =
        lib.listToAttrs (
          lib.concatMap (
            t:
            [
              {
                name = testsCheckName t;
                value = t.tests;
              }
              {
                name = checkName t "clippy";
                value = t.clippy;
              }
            ]
            ++ lib.optional t.runDoctests {
              name = checkName t "doctests";
              value = t.doctests;
            }
          ) built
        )
        // lib.optionalAttrs (cfg.members != { }) {
          # Only a workspace can drift from its list, so only a workspace
          # carries the guard.
          workspace-members = membersCheck;
        };

      apps = lib.mkIf cfg.app {
        default = {
          type = "app";
          program = lib.getExe' primary.package (if cfg.bin != null then cfg.bin else primary.target.name);
          meta.description = primary.package.meta.description or primary.target.name;
        };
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
