# AGENTS.md — common

## Purpose

`common` holds the flake-parts modules that every other repository of mine
imports instead of copying: the house Rust build on crane, the house Emacs Lisp
build on `melpaBuild`, and the shared treefmt settings. It also holds the Cargo
workspace of shared Rust crates (`common-nix-store`). Nix with flakes, no
nixpkgs floor of its own — the consumer's `pkgs` is what the parts see. License:
AGPL-3.0-or-later.

`README.md` is the page for a consumer and carries the usage examples. This file
is for the person editing the modules.

## Layout

- `flake.nix` — the published flake. Exports `flakeModules.{default,rust,emacs,treefmt}` and `lib.mkEmacsPackage`, and declares no inputs.
- `Cargo.toml`, `Cargo.lock`, `crates/` — the shared Rust workspace; its first member is `crates/common-nix-store/`.
- `rust/flake.nix` — the build flake for the shared Rust workspace, with its own inputs and the house Rust and treefmt parts. Reference it as `<repo>?dir=rust`; the root flake stays input-free.
- `lib/mkEmacsPackage.nix` — the Emacs recipe as a plain function: the option values come in, `{ package, lintCheck, devShell }` comes out. `modules/emacs.nix` and `flake.lib.mkEmacsPackage` both call it.
- `modules/rust.nix` — `perSystem.nagy.rust`: crane packages, docs, tests, clippy, doctests, apps and devShell, plus the `workspace-members` guard.
- `modules/emacs.nix` — `perSystem.nagy.emacs`: the option tree and the flake outputs, built by calling `lib/mkEmacsPackage.nix` with the option values.
- `modules/treefmt.nix` — the formatter settings: nixfmt, rustfmt with its option string, taplo.
- `modules/default.nix` — imports the Rust and the Emacs part and owns nothing else.
- `tests/flake.nix` — the harness that applies the parts to the fixtures; the only place the test-only inputs live.
- `tests/rust-simple/` — single-crate fixture; backs `packages.default`, the shell checks and `nix build ./tests`.
- `tests/rust-workspace/` — two-member workspace fixture, exercised in a nested evaluation.
- `tests/emacs-demo/` — Emacs fixture with a test suite and the package-lint/checkdoc gate.
- `tests/emacs-pkg-demo/` — Emacs fixture whose name ends in `-pkg`, for `lint.mainFileCopy`.
- `tests/emacs-shell-demo/` — Emacs fixture that declares a runtime dependency, for the dev-shell side of `packageRequires`.
- `tests/emacs-clash-demo/` — Emacs fixture named after the Rust fixture crate, for `attributeName`.
- `tests/emacs-bad-annotation/` — Emacs fixture with a marker line in no accepted shape, for `checks.emacs-malformed-annotation`.

## Build and test

- `nix flake check ./tests` — the gate for the flake parts. Run it before done.
- `nix build ./tests` — the single-crate fixture only, for a fast loop.
- `nix run ./tests#formatter.x86_64-linux` — treefmt. `nix fmt ./tests` cannot work: Nix drops the `?dir=` part of a directory flake for that command, so the formatter app is the entry point.
- `cd rust && nix flake check` — the gate for the shared Rust workspace (`cargo test` runs inside `nix develop` in that directory).

## Architecture

- Data flow: root `flake.nix` → `flakeModules.<part>` → the consumer's `flake-parts.lib.mkFlake` → `perSystem.nagy.<part>` options → packages, checks, apps, devShells. Nothing runs from this repository alone.
- The Emacs recipe has a second entry point: `flake.lib.mkEmacsPackage` is the same file called directly with a consumer's `pkgs`, for a package built outside the part. The two paths must not diverge, which is why only one copy of the recipe exists.
- A part reads nothing from the consumer. `pkgs` arrives as a `perSystem` argument, `craneLib` arrives as an option, and no `inputs` attribute is traversed, so this flake adds no input and nothing to `follows`.
- The harness imports the parts by path (`../modules/default.nix`) rather than through the flake, because the root flake has no inputs to follow.

### rust.nix

Owns the `nagy.rust` options and everything crane derives from them. A target is
either the single root manifest or one workspace member; each target becomes a
package and a `-doc` package. A single crate derives `checks.default`,
`checks.clippy` and `checks.doctests`; a workspace derives one workspace check
set: `checks.tests`, `checks.clippy` and `checks.doctests`, beside
`checks.workspace-members`.

`commonArgs` is the one place a cargo invocation is built. The per-target
dependency derivation, package and docs all consume that same attribute set,
and every per-target difference (the `-p <member>` argument, the inherited
version) is resolved before it is called. The workspace checks use their own
`--workspace` argument set so they can share one cache.

`cargoVendorPatches` keys unified diffs by crate `<name>-<version>`. When
non-empty, one `craneLib.vendorCargoDeps` tree with
`overrideVendorCargoPackage` is built and passed as `cargoVendorDir` to both
`commonArgs` and `workspaceCheckArgs`; the lockfile and `--locked` stay
unchanged because only the vendored crate source carries the patch.

A workspace check compiles the dependency graph once under `--workspace` and
reuses that cache for tests, clippy and doctests; per-member checks would each
resolve a different feature set and recompile the graph. The workspace dev
cache runs `cargo check --all-targets` for clippy's metadata and `cargo test
--no-run` for the test targets, skipping `cargo build` because that would compile
the graph again for artifacts the checks do not consume. Checks are leaves, so
they set `doInstallCargoArtifacts = false`: storing a target archive that no
other derivation reads only costs compression time and disk space.

Every check runs in the `dev` profile while the package and its docs keep the
release one: a test binary gains nothing from link-time optimization, and a
shipped binary is optimized. Debug info stays off in the check profile: it
slows the compile and grows the cached target archive, while panic messages still
carry file and line. Cargo keys every artifact on its profile, so
the workspace dev cache and the single-crate `cargoArtifactsDev` differ from the
package's `cargoArtifacts` in `env`: a release cache answers no dev-profile
request, and a flag or an input that drifted would silently recompile the graph
inside every check.

`testInPackage` reaches `buildPackage` as `doCheck`, which crane turns on by
default. The part derives the test check either way, so a consumer that builds
the package too can run the suite once, in the check. With it off, the package's
release dependency derivation runs only `cargo build`: it skips the check and
test targets the package never uses.

`extraCheckCommands` reaches the test derivation as `postCheck`, keyed by member
name, because crane ends its own check phase with `runHook postCheck`. The
single-crate check runs its own key; the workspace test check runs every key
after `cargo test --workspace`, in attribute order. A command that names an
`#[ignore]`d test therefore runs on the binary the suite already linked.

`postInstall` is threaded into `buildPackage` alone, because the package is the
only output that installs a binary: the doc tree, the tests and clippy have
nothing to finish, so an install hook there would only add a phase that does
nothing. Tools the snippet needs travel in `nativeBuildInputs`, which the
dependency derivation gets too.

`targetCpu` is resolved once: an explicit option value wins, then
`stdenv.hostPlatform.gcc.arch` on x86_64 Linux, then the `x86-64-v3` fallback;
other platforms get no automatic flag. `envWithRustFlags` appends
`-C target-cpu=...` to `env.RUSTFLAGS` for `commonArgs` and
`workspaceCheckArgs`, so every derivation sharing a cargo cache sees the same
flags. Only Rust follows the option: C/C++ uses cc-wrapper's `gcc.arch`, and
builder capability is declared by `gcc.arch`'s automatic `gccarch-<arch>`
system feature. Setting `RUSTFLAGS` shadows Cargo target-config rustflags;
keep it on this one merge path.

The devShell joins `RUSTFLAGS` instead of letting `env` replace it. A table merge
replaces the whole string, so a consumer that names a linker would silently drop
the rpath or architecture flag beside it and fall back on `LD_LIBRARY_PATH`,
which only the shell carries: a binary built there then breaks the moment it is
run elsewhere. The joined value keeps all of them, so an interactive `cargo
build` finds the `dlopen`ed libraries from the binary's own RUNPATH and targets
the same CPU as the package.

`checks.workspace-members` is the part's only check about the flake rather than
about a member. `members` is hand-written because the package and doc
derivations are keyed at evaluation time, and the workspace's real member set is
a question only cargo can answer, in a build. The guard therefore compares the
option's keys against `cargo metadata --no-deps` run in the already filtered
`src`. Names, not paths, because the keys are what becomes `-p`: a key holding a
directory name builds nothing and leaves the real package out of the gate.
`--no-deps` keeps the run offline and lockfile-free, and the filtered source
makes a member the cargo filter dropped fail here instead of building half a
workspace. The mismatch is a failing build, not an evaluation error: evaluation
knows only the expected set, and auto-detecting the members from the root
manifest would mean reimplementing cargo's globs and its implicit path-dependency
members in Nix, where being wrong is silent.

### emacs.nix

Owns `nagy.emacs` and the flake outputs. The `melpaBuild` call, the ERT
`checkPhase` that globs `test/*-test.el`, `checks.lint` (package-lint and
checkdoc over the package and its tests) and the Emacs devShell live in
`lib/mkEmacsPackage.nix`, which the module calls with the option values and
`flake.lib.mkEmacsPackage` calls with a consumer's `pkgs`. The unstable version
suffix needs the consumer's commit date, which the module reads once at the top
of the file from top-level module arguments and passes in as
`lastModifiedDate`; the shared file cannot read it and defaults to the epoch.
`treefmtWrapper` arrives the same way, from the module's `options ? treefmt`
probe.

`name` is the MELPA package; `attributeName` is the flake attribute the package
and its check are published under, defaulting to `name`. The split exists
because one attribute takes one plain definition: a flake whose crane member is
called like the Elisp package would otherwise stop evaluating. Only the
attribute moves — `name` still drives the main file, the header, the `pname`
and the lint prefixes — so code reading either one must not conflate them.

Underneath all of that the `melpaBuild` call is a `lib.makeOverridable`
result. Its arguments are the Emacs, that Emacs's package set and `melpaBuild`,
so a downstream flake can write
`inputs.<repo>.packages.${system}.<name>.override { emacs = pkgs.emacs31; }`.
Its default is the `nagy.emacs.emacs` option, which is what keeps the package,
the tests, the lint gate and the shell on one Emacs: the option moves all four,
an override moves the package alone. Nothing else is an argument, and that is
the design, not an omission: `src`, `version`, `meta` and the annotated patches
are read at evaluation time from `cfg.src`, so an argument for them would leave
one artifact disagreeing with the others. Overriding `src` in particular would
ship the fork's code while the ERT phase still ran the configured source's
tests.

`emacs` takes a plain Emacs derivation, never an `emacsWithPackages` result,
and its `apply` refuses one. The wrapper is a `runCommand`: it carries no setup
hook, so nothing would put the dependencies on `EMACSLOADPATH` and both
`packageRequires` and `buildRequires` would stop reaching the build, and it
carries no `withNativeCompilation`, so `melpaBuild` would silently skip its
native-compile stage. Extra Elisp packages belong in the two dependency
options, which the part wraps itself; a flake that sets `emacs` takes them from
`pkgs.emacsPackagesFor` that Emacs, because the module receives derivations and
cannot re-resolve them.

It also owns the package header. `elispFiles` reads every `.el` under
`cleanSrc` at evaluation time and serves both features: `mainFile` is located
by its relative path, and `headerField`/`summary` take `Version:`, `URL:`,
`Homepage:`, `SPDX-License-Identifier:`, `License:`, `Maintainer:`, `Author:`
and the `;;; <file> --- <summary>` line from it. The `meta` options stay as
overrides: a non-default value wins and skips the parse. Field names are
matched case-insensitively (`lm-header` sets `case-fold-search t`, and
package-build reads headers that way), the values are not.

`Package-Requires` is read through the same route. `packageRequires = null`
(the default in the shared file) means "take them from the header and resolve
each name in `packageRequiresScope`": the part passes its option list instead,
because the option tree already carries derivations, and a caller of
`flake.lib.mkEmacsPackage` leaves it null so upstream's declaration is the only
one. `buildRequires` and `checkInputs` stay arguments, because no Elisp header
field names a build-only or non-Elisp input.

It also owns the `;; NIX-EMACS-PROGRAM:` annotations: each line is resolved
against the consumer's `pkgs`, and the result becomes a
`substituteInPlace --replace-fail` run before `cfg.postPatch`. The pattern is
cut out of the source itself, so a
defcustom and its flake-side pin cannot disagree. An annotated program also
joins `devShell`'s inputs, which is why no consumer needs an `extraPackages`
entry for the program its defcustom defaults to.

The scan behind those annotations is the part's only work that grows with the
repository, so it has two shapes. A file whose text holds no marker is one
literal split of that text and nothing more; the walk over lines, with a regex
per line, only runs for a file that does mention the marker. Inside the walk the
malformed-line test is a `builtins.match` rather than a `lib.hasInfix`, because
the latter builds a regex per call and this runs on every line of the file.

It owns the dependency split. `packageRequires` becomes `melpaBuild`'s
`propagatedBuildInputs` and `propagatedUserEnvPkgs`, so everything listed there
is installed into every user's environment. A package the source only needs to
byte-compile an optional file belongs in `buildRequires` instead, which reaches
the build twice: as `buildInputs`, where the Emacs setup hook puts its
`site-lisp` on `EMACSLOADPATH` for the install-time compile, and through
`wrapEmacs`, so the ERT run, `checks.lint` and the devShell see it too. The
output keeps no reference to either. `nativeBuildInputs` would not do, because
`strictDeps` keeps that list out of the env hooks and the compile fails on the
missing library.

The `checkPhase` prepares the test tree before Emacs runs. It merges
`tests.dir` into `./test` instead of copying it there, because `melpaBuild`
unpacks the whole source tree, so a plain `cp -r` of the default `<src>/test`
nests a second tree inside the first; and it calls `patchShebangs` on the
result, because a fixture script keeps its portable `#!/usr/bin/env bash` line
while a build sandbox has no `/usr/bin/env`. Both belong to the phase: it owns
turning the source tree into something a batch Emacs can load and spawn.

`tests.byteCompile` is off by default and adds a byte-compile of
`test/*-test.el` with `byte-compile-error-on-warn` between the test tree
preparation and the ERT run. It is off because ERT only loads the suite: a
consumer that never compiles it still passes on every executed line, which is why
a repo that wants the warning gate asks for it.

`checkInputs` is the other half of the split: a program the ERT run drives, or
a setup hook such as `writableTmpDirAsHomeHook`, becomes `nativeCheckInputs`, so
it is on `PATH` for `checkPhase` alone and the output names none of it.
`buildInputs` would put it in the package's closure, and `buildRequires` would
send a non-Elisp package through `emacsWithPackages`.

`lint.mainFileCopy` exists for one package-lint defect: a `-pkg.el` main file is
read as an old-style `(define-package ...)` descriptor, so a package whose name
ends in `-pkg` cannot be linted against its own header. The gate then runs twice: the
main file first with no `package-lint-main-file`, so the real header keeps its
main-file checks, then every other top-level `*.el` file and `test/*.el` against
`.lint-main/<name>-core.el`. The copy sits in a directory that neither
`*.el` nor `test/*.el` matches, so checkdoc never sees it and the first pass
never lints it as a secondary file; its stem is not the package name, which is
why `name` joins the sane prefixes for the second pass. A secondary library such
as an `ol-` file must not restate `Package-Requires` there: the copy carries the
header, and package-lint reads the dependencies from it.

The setup hook only adds `<pkg>/share/emacs/site-lisp`, and a nixpkgs Emacs
package keeps its files one level below that in `elpa/<pkg>-<version>`, a
directory `require` does not descend into. `elpa2nix` therefore calls
`package-initialize` before it compiles, and the ERT `checkPhase` must do the
same: without it every declared dependency, `packageRequires` included, is
unloadable in the test run, so a test that loads the package under test fails
on `Cannot open load file` while the build stays green. `wrapEmacs` is what a
plain Emacs cannot do: its `emacsWithPackages` sets `treesit-extra-load-path`
from the packages' `lib` directories, which is the only way a tree-sitter
grammar becomes visible to a batch run. It carries `packageRequires` as well as
`buildRequires`, so the shell a human hacks in can `require` the dependencies
the package itself declares; `checks.emacs-package-requires-in-shell` holds that
half, because `nix flake check` evaluates a devShell but never builds it.

`wrapEmacs` is applied twice on purpose. The lint gate and the devShell are
separate derivations built from the option tree, so they wrap `cfg.emacs`. The
ERT phase lives inside the package, so it wraps the package set it is built
with: an `.override` of the build Emacs then moves the suite with the bytecode
it tests, instead of running one Emacs's output under another. The devShell
also keeps the plain `cfg.emacs` beside the wrapper, because only a real Emacs
carries the setup hook that exports `EMACSLOADPATH` for `extraPackages`; the
plain one wins the `emacs` name on `PATH` either way, so a hook puts the
wrapper's `bin` in front.

### treefmt.nix

Owns the formatter settings and nothing else. It stays a separate module because
whether the `treefmt` option exists is knowable only from the module arguments;
the other two parts probe it with `options ? treefmt` and add the wrapper to
their shell when it is there.

## Rules

- Never add an input to the root `flake.nix`. It is the published flake, and every input of an input lands in the consumer's lock file. Test-only inputs belong in `tests/flake.nix`.
- Define no checks, packages or fixtures at the root, for the same reason. They live under `tests/`.
- Never import nixpkgs or crane from a module, and never read `inputs` there. A part that pinned its own would overrule the consumer's `follows`.
- Never read the perSystem `self'` argument. It is built by transposing this flake's own outputs, so reading it re-enters evaluation; the commit date comes from top-level `self.sourceInfo` instead.
- Keep `packageRequires = null` reading the `Package-Requires` header against `packageRequiresScope`, and pass an explicit list only where the header cannot be the source (the part's option tree). `buildRequires` and `checkInputs` stay arguments: they are not header fields.
- Keep the Emacs recipe in `lib/mkEmacsPackage.nix` only. `modules/emacs.nix` may not restate it, and `flake.lib.mkEmacsPackage` must stay that same function: a second copy of the header parser or the annotation scan is the drift this layout prevents.
- Keep `lib/mkEmacsPackage.nix` free of the module system. No `config`, no `options`, no `self`: the commit date, the `treefmt` wrapper and every option value are arguments, because only the module can read them.
- Keep default-name claims as `mkDefault` (`packages.default`, `devShells.default`). A flake that enables both parts names the winner itself; a part that forces the name takes that choice away.
- Do not move the treefmt settings into `rust.nix` or `emacs.nix`. Whether `options.treefmt` exists evaluates before a perSystem module builds its key structure, and the read recurses.
- Feed every derivation of one target the identical `commonArgs`. Cargo fingerprints dependencies per invocation, so one differing argument silently recompiles the dependency graph inside every package and check.
- Feed the workspace checks the identical `workspaceCheckArgs` and one workspace dev cache. A per-member cache cannot answer a `--workspace` check, and per-member checks each recompile the graph under their own feature set.
- Keep the checks on the dev profile and the package on the release one. `CARGO_PROFILE` is the whole switch, and `cargoWithProfile` reads it inside the builder, so a check that lost it would compile the graph a second time or ship a debug binary.
- Give every workspace package and docs target its own release dependency derivation. One shared release derivation compiles the whole graph once per member. The workspace checks are the exception: one `--workspace` dev derivation serves all of them.
- Keep `doInstallCargoArtifacts = false` on checks. Nothing consumes a check's cargo archive, so compressing and installing it is pure cost.
- Keep `testInPackage = false` package dependency derivations build-only. The test targets belong to the workspace test check; building them in the release cache is wasted work.
- Key `members` by cargo package name, and keep `checks.workspace-members` in the gate. The keys are the `-p` argument of every package derivation, so a key that is a directory name builds nothing while the real package drops out of the gate; the guard is what turns that silent drift into a failing build.
- Never add a repo-local `rustfmt.toml` or `rust-toolchain.toml`. The edition and the rustfmt options live in `modules/treefmt.nix`, and nixpkgs pins the compiler.
- Never silence a byte-compile warning of the package under build. `turnCompilationWarningToError` stays on; only a noisy third-party package may be silenced.
- Never hand-write a `substituteInPlace` for a `defcustom` holding a program name. Put `;; NIX-EMACS-PROGRAM: <defcustom> <pkgs attribute> [<binary>]` next to the defcustom, so the default string exists once and the flake stays free of the pattern.
- Set `lint.mainFileCopy` for a package whose own name ends in `-pkg`. package-lint reads that main file name as an old-style descriptor, so the gate has to lint the tests through a copy; the option is the whole fix, and a hand-written lint check in the consumer only repeats it.
- Never add a build-only dependency to `packageRequires`. It propagates into every user's environment through `propagatedUserEnvPkgs`; an optional layer's package goes in `buildRequires`, which reaches the load path of the build and the shell and nothing else.
- Keep a program the ERT run drives, and a check-only setup hook, in `checkInputs`. It reaches `checkPhase` as `nativeCheckInputs`, so it is on that `PATH` and in no other, and the installed package names none of it; `buildRequires` is for Elisp and cannot carry a non-Elisp package, because `wrapEmacs` hands the list to `emacsWithPackages`.
- Never drop `--eval '(package-initialize)'` from the ERT `checkPhase`. The setup hook puts `share/emacs/site-lisp` on `EMACSLOADPATH`, but the libraries sit in its `elpa/<pkg>-<version>` subdirectory, which `require` does not search; only `package-initialize` turns those into package dirs.
- Keep `patchShebangs` in the ERT `checkPhase`, after the test tree is in place. A fixture keeps its portable shebang so the same file also runs from a checkout, and a sandbox cannot execute `#!/usr/bin/env`; a consumer whose fixture names an interpreter the build lacks still owes a `checkInputs` entry, because `patchShebangs` rewrites that `#!` to nothing instead of failing.
- Keep the test tree copy a merge (`mkdir -p ./test`, then `cp -r ${testsDir}/. ./test`), never `cp -r ${testsDir} ./test`: `melpaBuild` unpacks the whole source tree, so the destination usually exists and a plain `cp -r` nests the tree inside itself.
- Keep the overridable arguments at the `melpaBuild` leaf: the Emacs, its package set and `melpaBuild`, with the option's Emacs as the default. Everything else is read from `cfg` during evaluation or built as a separate derivation, so an argument for it would produce a package that disagrees with the gate and the shell.
- Keep `emacs` a plain Emacs derivation, and keep the `apply` that enforces it. An `emacsWithPackages` result has no setup hook, so the dependencies' load path disappears and both dependency options stop working, and it has no `withNativeCompilation`, so the native compile drops out silently; the type alone accepts one.
- Never call `emacs` from `PATH` in the ERT `checkPhase` or the lint gate. The build's own Emacs sees neither `elpa` packages nor tree-sitter grammars; a `wrapEmacs` binary is the one that carries both, so name it.
- Keep the generated substitution on `--replace-fail`, and keep its `test -x`. A plain in-place edit that silently stops matching, or a binary name that `lib.getExe` concatenated without checking, ships a package which finds the program only if `$PATH` has it.
- Match the annotation marker, not only the exact prefix, and tolerate leading whitespace and extra semicolons while doing it. A line carrying `NIX-EMACS-PROGRAM` in any other shape is an error, because an annotation that drops out of the scan is the one mistake that would leave the gate green.
- Split a source file once and walk the result; never reach a line through `lib.elemAt (lib.splitString "\n" text) i`. That form re-splits the whole file per line, so a 5 000-line test file costs minutes of evaluation before the scan finds its single annotation.
- Keep the annotation scan gated on one whole-file `lib.splitString` of the marker, and keep the malformed-line test inside the walk on `builtins.match`. Without the gate every `.el` file pays a regex per line, which measured 15 % of a 20 000-line repository's evaluation; with `lib.hasInfix` per line instead of `builtins.match`, an annotated file pays four times as much again.
- Keep the annotation next to the defcustom it pins. The default is cut out of the source text, so the extractor only accepts `(defcustom <name> "..."`; a form it cannot read is an evaluation error, which is intended, and keeping the two together is what makes that error easy to fix.
- Keep the workspace fixture in its nested `mkFlake` evaluation in `tests/flake.nix`. One `perSystem` can hold only one `nagy.rust`.
- Keep the `checks.rust-shell` and `checks.emacs-shell` entries. `nix flake check` evaluates a devShell without building it, so a shell that breaks at build time would leave the gate green.

## Conventions

- Option descriptions state the consequence of a setting, not its type: which output changes, which build breaks.
- `lib.mkIf cfg.enable` wraps the whole `config.perSystem` body, so the option tree stays available with the part switched off.
- `pname`, `version` and the description come from the manifest. Never restate them in the flake. For an Emacs package the manifest is the `;;; <name>.el` header, so a flake sets `name`, `src` and at most the fields the consumer wants to overrule.
- Read maintainers through `pkgs.lib.maintainers`, never `lib.maintainers`. flake-parts hands a perSystem module its own `nixpkgs.lib`, whose maintainer list is resolved relative to a flake-input path that lazy trees may never materialize; the consumer's `pkgs` always has it.
- Keep header parsing on the main file only, and keep the main file at the top level of `src`. One `nagy.emacs` is one MELPA package: reconciling the banners of secondary files or tests invents a conflict that has no meaning, and a nested main file would build without its own ERT run.
- A comment earns its line only when it names something the code cannot show: an external behavior, a failure the naive version has. Anything a reader sees in the next line goes.
- Shell fragments inside derivations escape once, over the whole argument list, as `elisp` does in `emacs.nix`.
- Check names: plain `<suffix>` for a single crate, `<member>-<suffix>` for a workspace member, so they cannot collide.
- Commit messages: imperative subject line, one semantic change per commit.

## Testing

- The harness is the whole suite. A module change is correct when `nix flake check ./tests` passes, so a fix needs a fixture or a check that fails without it. A change in `lib/mkEmacsPackage.nix` is a module change: the Emacs checks exercise it through the part.
- Name a regression check after the defect it guards, as `checks.rust-workspace-version` does.
- `checks.emacs-program-patch` reads the built package and fails when the annotation did not reach it. Keep it: the substitution is generated, so only a built artifact proves the pattern still matches.
- `checks.emacs-malformed-annotation` guards the other direction of the same scan: a line carrying the marker in no accepted shape has to stop evaluation. It evaluates the fixture twice, once with the offending file filtered out and once with it in place, because `tryEval` cannot say why evaluation failed; without the control a broken fixture would pass the check on any defect. Keep both halves.
- `checks.emacs-package-check` asserts that the package is in `checks`. `nix flake check` builds the checks and only evaluates the packages, so a part that stopped claiming it would leave every consumer's ERT run out of the gate while the gate stayed green.
- `checks.emacs-meta-from-header` and `checks.emacs-program-in-shell` guard the two directions of the same idea: metadata read out of the file, and a program written back into the shell. Both assert on a derivation, not on an option.
- `tests/emacs-demo` is the lint gate's fixture. `tests/emacs-pkg-demo` is the guard for `lint.mainFileCopy`: package-lint reads a `-pkg.el` main file as an old-style descriptor, so its gate only builds when the copied main file is what the test pass names.
- `checks.emacs-main-file-copy` guards `lint.mainFileCopy`. It greps the nested fixture's lint derivation for the copy's name, because that name is the mechanism, and names the built gate as a dependency so a package-lint failure is a failure here. Keep it: the option's absence shows up as a red gate, never as a silent skip.
- `checks.emacs-override` guards the `.override` surface: an empty override must resolve to the same derivation, an `emacs` override must change it, the ERT runner has to follow it, and the generated program patch must survive it. Only a derivation proves the argument reached `melpaBuild`.
- `checks.emacs-option` guards the `emacs` option against a nested evaluation: the package's `buildInputs` must name the configured Emacs and the lint gate's wrapped runner must be rebuilt for it. Both assertions are on derivations, and the nested instance is never built.
- `checks.emacs-build-requires` guards the dependency split: the fixture's optional file byte-compiles against a package that `packageRequires` does not name, and the installed package must not carry it. Without the fixture's `buildRequires` the package build fails on the missing library, so the check cannot go green on an option that stopped reaching `buildInputs`. The install-time compile of its optional file is what proves `buildInputs` carries the list, its test file is what proves the wrapped ERT run resolves it, and `checks.emacs-build-requires-in-shell` proves the devShell does. The fixture's `greeting-demo-treesit-test.el` is the same guard for a grammar, which only a wrapped Emacs can see; its assertion passes no DETAIL argument, because that form returns a non-nil reason list when the grammar is missing and would pass regardless.
- `checks.emacs-byte-compile-tests` guards `tests.byteCompile`: the fixture's suite is compiled with warnings as errors inside the package build, and the grep proves the compile step belongs to the phase. `nix flake check` builds the package, so the fixture is the gate itself; the grep is what fails when the option stops reaching `checkPhase`.
- `checks.emacs-check-inputs` guards `checkInputs`: the option has to reach the derivation as `nativeCheckInputs`, and the tool must stay out of the installed package's closure. Its fixture test drives git under ERT, which fails without the option, so the guard does not restate the fixture; `checks.emacs-check-inputs-in-shell` proves the development shell carries it too.
- `greeting-demo-script-test.el` is the guard for the shebang patch: the fixture's `hello-script` carries `#!/usr/bin/env bash` and a `[[`, so the ERT run fails in the sandbox without `patchShebangs` in the phase and passes with it. Keep both halves; the script alone proves nothing and the test alone proves nothing.
- A new option needs a consumer in a fixture plus a check that reads the resulting derivation, not only evaluation.
- `checks.rust-post-install` guards `postInstall`: the package installs the hook's output and the doc tree stays untouched.
- `checks.rust-shell-flags` guards the `RUSTFLAGS` join in the devShell: the fixture names a flag and a library path, and the shell derivation has to carry the rpath, the consumer flag and the architecture flag. Keep it: a plain `//` merge leaves a green gate and a shell whose binaries lose their RUNPATH.
- `checks.rust-target-cpu` guards the architecture resolution: the v3 fallback reaches packages, docs, checks and workspace derivations, while nixpkgs `gcc.arch`, the `targetCpu` option and the `"x86-64"` baseline override it. It reads `RUSTFLAGS` off the derivations without building the nested `gcc.arch` package sets, whose stdenv derivations require the newer CPU feature.
- `tests/rust-workspace` runs in a nested `mkFlake` because a workspace and a single crate cannot share one `perSystem`; its checks are gathered into `checks.rust-workspace` through a `linkFarm`.
- `checks.rust-extra-check-commands` guards `extraCheckCommands`: the workspace marker lands in `checks.tests`, the single-crate marker in `checks.default`, and no per-member test check survives beside them. The fixture writes it into `$out`, so an option that stopped reaching `postCheck` leaves the file out.
- `checks.rust-test-in-package` guards `testInPackage`. `doCheck` never shows up as a derivation attribute, so the guard compares the drv paths of the same fixture with the switch on and off, and builds the one with the suite left on. `checks.rust-package-deps` reads the release dependency derivation of the off fixture and checks it only runs `cargo build`.
- `checks.rust-check-profile` guards the profile split and check leaves by reading the derivations: `CARGO_PROFILE=dev`, no debug info and `doInstallCargoArtifacts` off in the checks, and no `CARGO_PROFILE` in the package, which ships optimized. Keep it: a check that lost these would still pass, only slower.
- `checks.rust-workspace-members` guards the `workspace-members` guard: the names it compares against cargo come from its `wanted` file, and a second nested evaluation with a member missing from the list has to change that file. The failing direction itself cannot be built here — a failing derivation cannot be an input of a passing check — so the guard's own comparison is exercised by hand (`members` with a member dropped, `nix build .#checks.<system>.workspace-members`, expect the diff in the log).
