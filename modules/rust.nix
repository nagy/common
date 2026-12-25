# The house Rust build, crane-based.
#
# Imports nothing: `pkgs` arrives from perSystem and `craneLib` from the
# consumer, so no nixpkgs or crane is pinned behind a consumer's back.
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
            Each member gets its own package and docs target, with its own
            release dependency derivation: cargo fingerprints dependencies per
            invocation, so one shared release dependency derivation would
            recompile the graph inside every package. The workspace checks run
            once over `--workspace` and share one dev dependency derivation.

            The keys are what becomes `-p <member>`, so they must be cargo
            package names, not directory names. `checks.workspace-members`
            compares them against the workspace cargo reports and fails the
            build when the two sets differ, which is how a member added to the
            workspace anywhere gains its packages and docs.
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

        targetCpu = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "znver4";
          description = ''
            Rust `-C target-cpu` value for every crate and dependency
            compilation unit, and for the devShell. `null` uses the
            nixpkgs-configured `stdenv.hostPlatform.gcc.arch` when set,
            otherwise `x86-64-v3` on x86_64 Linux. The built binaries then
            require that CPU level; set `"x86-64"` for the portable baseline.
            Only Rust is affected: C/C++ code follows nixpkgs `gcc.arch`
            through cc-wrapper.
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
            Run the test suite in the package's own check phase, in the
            package's profile. The workspace test check runs in the debug
            profile either way, so a consumer that builds the package too can
            turn this off and run the suite once, in the check. With it off the
            package's release dependency derivation builds only the binary.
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

        cargoVendorPatches = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.path);
          default = { };
          example = lib.literalExpression ''
            { "crate-name-1.2.3" = [ ./patches/crate-name.patch ]; }
          '';
          description = ''
            Patches applied to vendored registry crates, keyed by
            `<name>-<version>` from `Cargo.lock`. Each value is a list of
            unified diffs applied at the extracted crate root. Crane patches
            the source before Cargo sees it, so `Cargo.lock` and `--locked`
            stay unchanged and no vendored source enters the repository.
          '';
        };

        extraCheckCommands = lib.mkOption {
          type = lib.types.attrsOf lib.types.lines;
          default = { };
          example = lib.literalExpression ''
            { my-cli = "cargoWithProfile test -p my-cli --test paints --locked -- --ignored"; }
          '';
          description = ''
            Shell commands appended after the test suite, keyed by member name
            (by `pname` in a single-package repository). They run in the single
            test check: the workspace test check runs every member's commands
            after `cargo test --workspace`. `cargoWithProfile` is in scope, so a
            second invocation names the same profile and the same arguments,
            and the binary it runs was already linked by the suite.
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
            from the manifests: on when a target has `<manifest>/src/lib.rs`,
            off otherwise, because `cargo test --doc` fails on a binary-only
            package with "no library targets found".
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

      targetCpu =
        if cfg.targetCpu != null then
          cfg.targetCpu
        else if !(pkgs.stdenv.hostPlatform.isx86_64 && pkgs.stdenv.hostPlatform.isLinux) then
          null
        else
          pkgs.stdenv.hostPlatform.gcc.arch or "x86-64-v3";

      archFlags = lib.optionalString (targetCpu != null) "-C target-cpu=${targetCpu}";

      joinRustFlags = flags: lib.concatStringsSep " " (lib.filter (flag: flag != "") flags);

      envWithRustFlags =
        cfg.env
        // lib.optionalAttrs (archFlags != "") {
          RUSTFLAGS = joinRustFlags [
            (cfg.env.RUSTFLAGS or "")
            archFlags
          ];
        };

      pnameOf = manifest: (cfg.craneLib.crateNameFromCargoToml { cargoToml = manifest; }).pname;

      singleManifest = if cfg.cargoToml != null then cfg.cargoToml else (cfg.src + "/Cargo.toml");

      rootToml = builtins.fromTOML (builtins.readFile singleManifest);
      rootVersion = lib.attrByPath [ "workspace" "package" "version" ] (throw ''
        nagy.rust: a member inherits `version` from the workspace, but
        ${singleManifest} has no [workspace.package] version
      '') rootToml;

      # Resolve workspace inheritance here: crane reads only the manifest it is
      # pointed at and would answer 0.0.1 for a member that inherits.
      versionOf =
        manifest:
        let
          version = ((builtins.fromTOML (builtins.readFile manifest)).package or { }).version or null;
        in
        if builtins.isAttrs version && (version.workspace or false) then rootVersion else version;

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

      src = if cfg.cleanSource then cfg.craneLib.cleanCargoSource cfg.src else cfg.src;

      # One patched vendor tree shared by every member and every derivation,
      # so the lockfile stays untouched and Cargo sees the patches under the
      # same `--locked` graph.
      vendorCargoDir =
        if cfg.cargoVendorPatches == { } then
          null
        else
          cfg.craneLib.vendorCargoDeps {
            inherit src;
            overrideVendorCargoPackage =
              p: drv:
              let
                patches = cfg.cargoVendorPatches."${p.name}-${p.version}" or [ ];
              in
              if patches == [ ] then
                drv
              else
                drv.overrideAttrs (old: {
                  patches = (old.patches or [ ]) ++ patches;
                });
          };

      vendorCargoArgs = lib.optionalAttrs (vendorCargoDir != null) {
        cargoVendorDir = vendorCargoDir;
      };

      # One cargo invocation per target: identical arguments or cargo
      # recompiles the graph inside every package.
      commonArgs =
        target:
        {
          inherit src;
          inherit (cfg) buildInputs nativeBuildInputs;
          env = envWithRustFlags;
          cargoToml = target.manifest;
          cargoExtraArgs = lib.concatStringsSep " " (
            [ "--locked" ]
            ++ lib.optional (target.cargoExtraArgs != "") target.cargoExtraArgs
            ++ lib.optional (cfg.cargoExtraArgs != "") cfg.cargoExtraArgs
          );
        }
        // lib.optionalAttrs (target.version != null) { inherit (target) version; }
        // vendorCargoArgs;

      # Checks build in the dev profile: a test binary gains nothing from LTO.
      # Debug info stays off: it slows the compile and grows the cached target
      # archive, while panic messages still carry file and line.
      devEnv = {
        CARGO_PROFILE = "dev";
        CARGO_PROFILE_DEV_DEBUG = "0";
        CARGO_PROFILE_TEST_DEBUG = "0";
      };

      workspaceCargoExtraArgs = lib.concatStringsSep " " (
        [
          "--locked"
          "--workspace"
        ]
        ++ lib.optional (cfg.cargoExtraArgs != "") cfg.cargoExtraArgs
      );

      # The workspace checks share one dependency cache: per-member checks
      # each resolve a different feature set and recompile the graph, while
      # one `--workspace` invocation answers tests, clippy and doctests.
      workspaceCheckArgs = {
        inherit src;
        inherit (cfg) buildInputs nativeBuildInputs;
        cargoToml = singleManifest;
        cargoExtraArgs = workspaceCargoExtraArgs;
        pname = "workspace";
        version = rootVersion;
        env = envWithRustFlags // devEnv;
      }
      // vendorCargoArgs;

      workspaceDevArtifacts =
        if cfg.members == { } then
          null
        else
          cfg.craneLib.buildDepsOnly (
            workspaceCheckArgs
            // {
              # `cargo check` caches clippy's metadata; `test --no-run` caches
              # the test targets. `cargo build` would compile the graph again
              # for artifacts the checks never consume.
              buildPhaseCargoCommand = "cargoWithProfile check ${workspaceCargoExtraArgs} --all-targets";
            }
          );

      buildTarget =
        target:
        let
          args = commonArgs target;

          # With the suite left to the check, the package needs only the
          # artifacts of `cargo build`; the default dependency derivation
          # would also check every target and build the test targets.
          cargoArtifacts =
            if cfg.testInPackage then
              cfg.craneLib.buildDepsOnly args
            else
              cfg.craneLib.buildDepsOnly (
                args
                // {
                  buildPhaseCargoCommand = "cargoWithProfile build ${args.cargoExtraArgs}";
                  doCheck = false;
                }
              );

          package = cfg.craneLib.buildPackage (
            args
            // {
              inherit cargoArtifacts;
              inherit (cfg) postInstall;
              doCheck = cfg.testInPackage;
            }
            // lib.optionalAttrs cfg.linkRunpath {
              nativeBuildInputs = args.nativeBuildInputs ++ [ pkgs.autoPatchelfHook ];
              # `--append-rpaths ""` means `.`, so only append a real path.
              appendRunpaths = lib.optional (cfg.buildInputs != [ ]) (lib.makeLibraryPath cfg.buildInputs);
            }
          );

          # buildPackage reads meta.description from the manifest; a check states
          # its own.
          docs = cfg.craneLib.cargoDoc (
            args
            // {
              inherit cargoArtifacts;
              meta.description = "API documentation";
            }
          );
        in
        {
          inherit
            target
            args
            package
            docs
            ;
        };

      built = map buildTarget targets;

      runDoctests =
        target:
        if cfg.doctests != null then
          cfg.doctests
        else
          builtins.pathExists (builtins.dirOf target.manifest + "/src/lib.rs");

      testsCheck =
        checkArgs: description: postCheck:
        cfg.craneLib.cargoTest (
          checkArgs
          // {
            inherit postCheck;
            doInstallCargoArtifacts = false;
            meta.description = description;
          }
        );

      # `--all-features` lints feature-gated code, which costs one dependency
      # rebuild per lockfile change.
      clippyCheck =
        checkArgs: description:
        cfg.craneLib.cargoClippy (
          checkArgs
          // {
            cargoClippyExtraArgs = "--all-targets --all-features -- --deny warnings";
            doInstallCargoArtifacts = false;
            meta.description = description;
          }
        );

      doctestsCheck =
        checkArgs: description:
        cfg.craneLib.cargoDocTest (
          checkArgs
          // {
            doInstallCargoArtifacts = false;
            meta.description = description;
          }
        );

      singleTarget = lib.head targets;

      singleCheckArgs =
        let
          base = commonArgs singleTarget;
          checkBase = base // {
            env = base.env // devEnv;
          };
        in
        checkBase
        // {
          cargoArtifacts = cfg.craneLib.buildDepsOnly checkBase;
        };

      singleChecks = {
        default = testsCheck singleCheckArgs "${singleTarget.name} test suite" (
          lib.attrByPath [ singleTarget.name ] "" cfg.extraCheckCommands
        );
        clippy = clippyCheck singleCheckArgs "Clippy check";
      }
      // lib.optionalAttrs (runDoctests singleTarget) {
        doctests = doctestsCheck singleCheckArgs "Doctests";
      };

      workspaceCheckArgsWithArtifacts = workspaceCheckArgs // {
        cargoArtifacts = workspaceDevArtifacts;
      };

      workspaceChecks = {
        tests = testsCheck workspaceCheckArgsWithArtifacts "Workspace test suite" (
          lib.concatStringsSep "\n" (lib.attrValues cfg.extraCheckCommands)
        );
        clippy = clippyCheck workspaceCheckArgsWithArtifacts "Clippy check";
      }
      // lib.optionalAttrs (lib.any runDoctests targets) {
        doctests = doctestsCheck workspaceCheckArgsWithArtifacts "Doctests";
      };

      byName = map (t: {
        name = t.target.name;
        value = t;
      }) built;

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

      # `members` is hand-written and cargo holds the real set, so the two are
      # compared in a build and a missing member fails the gate instead of
      # silently losing its tests. Names only: the key is the `-p` argument.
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
              # A sandbox `HOME` is `/homeless-shelter`, which cargo would write
              # its config into.
              pkgs.writableTmpDirAsHomeHook
            ];
            # The filtered source, so this reads the manifests the builds get.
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
              echo "  '+' is a workspace member the flake does not list, so its" >&2
              echo "      packages and docs would stay out of the gate." >&2
              exit 1
            fi
            touch $out
          '';

      hasTreefmt = options ? treefmt;

      # The same flags the package's rpath gate bakes in, so a build in the
      # shell links alike.
      rpathFlags = lib.concatStringsSep " " (
        map (p: "-C link-arg=-Wl,-rpath,${p}") (
          lib.filter (p: p != "") (lib.splitString ":" (lib.makeLibraryPath cfg.buildInputs))
        )
      );

      devShell = cfg.craneLib.devShell {
        packages = cfg.devShell.extraPackages ++ lib.optional hasTreefmt config.treefmt.build.wrapper;
        inherit (cfg) buildInputs;
        # Inside `env`, because mkShell rejects an `env` attribute that is also a
        # derivation argument. `RUSTFLAGS` is joined, not replaced: a table merge
        # would drop the rpath or architecture flag beside a consumer's own flag.
        env = {
          LD_LIBRARY_PATH = lib.makeLibraryPath cfg.buildInputs;
        }
        // envWithRustFlags
        // {
          RUSTFLAGS = joinRustFlags [
            rpathFlags
            (envWithRustFlags.RUSTFLAGS or "")
          ];
        };
      };
    in
    lib.mkIf cfg.enable {
      packages = (lib.listToAttrs packageOutputs) // {
        # `mkDefault`, so a flake with two parts names the winner itself.
        default = lib.mkDefault primary.package;
      };

      checks =
        (if cfg.members == { } then singleChecks else workspaceChecks)
        // lib.optionalAttrs (cfg.members != { }) {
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
        default = lib.mkDefault devShell;
      };
    };
}
