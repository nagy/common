# common

Reusable flake parts shared across my projects.

Each part is a
[flake-parts module](https://flake.parts/best-practices-for-module-writing.html)
that codifies the flake boilerplate every repository used to repeat.
The modules import nothing themselves: `pkgs` arrives as a `perSystem`
argument, external libraries arrive through options, and no input of the
consumer is read or traversed.

The repository root is the published flake and declares no inputs, so it adds
nothing to your lock file and there is nothing to `follows`:

```nix
inputs.common.url = "github:nagy/common";
```

The build and test harness lives in `tests/flake.nix`. Its inputs are test-only
and never reach a consumer, which is also why no checks or fixtures are defined
at the root: a flake input's lock entry records every input of its inputs.

## Exports

| `flakeModules` | What it provides |
| --- | --- |
| `rust` | crane-based packages, apps, checks, docs and devShell under `perSystem.nagy.rust` |
| `emacs` | `melpaBuild` package, ERT run, package-lint/checkdoc gate and devShell under `perSystem.nagy.emacs` |
| `treefmt` | the house formatter settings (nixfmt, rustfmt + options, taplo) |
| `default` | `rust` and `emacs` in one import |

`flake.lib.mkEmacsPackage` is the recipe behind the Emacs part, for a flake that
builds an upstream package with its own `pkgs` instead of importing the part
(see [Building a package outside the part](#building-a-package-outside-the-part)).

`treefmt` is separate because it needs `treefmt-nix`'s own flake module to be
imported as well (order does not matter); import it only in repositories that
use treefmt.

## Rust

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    crane.url = "github:ipetkov/crane";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    common.url = "github:nagy/common";
  };

  outputs =
    inputs@{
      flake-parts,
      crane,
      treefmt-nix,
      common,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        treefmt-nix.flakeModule
        common.flakeModules.treefmt
        common.flakeModules.rust
      ];
      systems = [ "x86_64-linux" ];

      perSystem =
        { pkgs, ... }:
        {
          nagy.rust = {
            enable = true;
            src = ./.;
            craneLib = crane.mkLib pkgs;
          };
        };
    };
}
```

That yields `packages.<crate>` (named from `Cargo.toml`), `packages.<crate>-doc`,
`apps.default`, `checks.default` (tests), `checks.clippy`, `checks.doctests`
(only when the crate has a library target), `devShells.rust` and, because this
flake enables one part, `devShells.default`.

A Cargo workspace lists its members and the binary that backs the defaults.
Every member gets its own package and docs target, with its own release
dependency derivation, because cargo fingerprints dependencies per invocation.
The workspace checks run once over `--workspace` and share one dev cache:

```nix
nagy.rust = {
  enable = true;
  src = ./.;
  craneLib = crane.mkLib pkgs;
  members = {
    my-app = ./crates/my-app/Cargo.toml;
    my-core = ./crates/my-core/Cargo.toml;
  };
  primary = "my-app";
};
```

The keys are cargo package names, not directory names: each one becomes the
`-p <member>` of its package derivations. The list stays hand-written, because
the per-member packages have to be keyed before a build exists, so
`checks.workspace-members` compares it against the workspace `cargo metadata`
reports and fails the build when the two sets differ. Adding a crate to the
workspace without adding it here is a red gate naming the crate, not a member
whose package and docs quietly stay out of it.

The workspace checks are `checks.tests`, `checks.clippy` and, when a member has
a library target, `checks.doctests`. A single crate keeps `checks.default`,
`checks.clippy` and `checks.doctests`.

### Rust target architecture

On `x86_64-linux` the part compiles Rust with `-C target-cpu=x86-64-v3` unless
the consumer configures another architecture. Setting `gcc.arch` on the
`pkgs` passed to the part overrides that fallback; the same value reaches
cc-wrapper's `-march`, so C/C++ code inside the build follows it too. In a
flake-parts flake that means instantiating `pkgs` with `localSystem`:

```nix
perSystem = { system, ... }: {
  _module.args.pkgs = import inputs.nixpkgs {
    localSystem = {
      inherit system;
      gcc.arch = "znver4"; # or x86-64-v4, x86-64-v3, ...
    };
  };
};
```

On NixOS `nixpkgs.hostPlatform.gcc.arch` configures the NixOS package set; a
flake's `perSystem.pkgs` still needs the `localSystem` form unless it reuses
that set. For one flake that needs a different target, set the option:

```nix
nagy.rust = {
  targetCpu = "x86-64-v4"; # "x86-64" is the portable baseline
};
```

`null` (the default) keeps the resolution above. `targetCpu` only changes Rust
compilation; the prebuilt Rust standard library stays at its baseline. Builder
CPU capability is declared through nixpkgs `gcc.arch`, which adds the matching
`gccarch-<arch>` required system feature.

To patch a registry dependency without vendoring its source in the repository,
list the unified diff under `cargoVendorPatches`, keyed by the crate's
`<name>-<version>` from `Cargo.lock`:

```nix
nagy.rust = {
  enable = true;
  src = ./.;
  craneLib = crane.mkLib pkgs;
  cargoVendorPatches."vello-0.12.1" = [ ./nix/patches/vello.patch ];
};
```

The patch runs at the extracted crate root before Cargo compiles it, so
`Cargo.lock`, `--locked` and dependency hashes stay unchanged.

Native bindings go through the same data as before:

```nix
nagy.rust = {
  buildInputs = with pkgs; [ openssl ];
  nativeBuildInputs = with pkgs; [ pkg-config cmake llvmPackages.libclang ];
  env.LIBCLANG_PATH = "${pkgs.llvmPackages.libclang.lib}/lib";
  linkRunpath = true; # libraries that are dlopen'd at runtime
};
```

`pname`, `version` and the package description are read from the manifest by
crane. The flake never restates them.

Assets that cargo does not install, shell completions above all, go in
`postInstall`. It runs after the binary is in `$out`, so a completion script can
call the installed program back for its own definitions, and the tools it needs
belong in `nativeBuildInputs`:

```nix
nagy.rust = {
  nativeBuildInputs = [ pkgs.installShellFiles ];
  postInstall = ''
    installShellCompletion --cmd my-app \
      --bash <($out/bin/my-app complete bash) \
      --zsh <($out/bin/my-app complete zsh)
  '';
};
```

## Emacs

```nix
imports = [
  treefmt-nix.flakeModule
  common.flakeModules.treefmt
  common.flakeModules.emacs
];

perSystem = {
  nagy.emacs = {
    enable = true;
    src = ./.;
    name = "my-package";
  };
};
```

### Everything the header already says

`name` and `src` are the only fields a flake has to state. The rest is read
from the package header of the main file, `<name>.el` unless `mainFile` says
otherwise:

| header | field |
| --- | --- |
| `;; Version: 0.1.0` | `version`, with `-unstable-<date of the last commit>` appended unless `unstable = false` |
| `;;; my-package.el --- What it does` | `meta.description`, without the trailing period |
| `;; URL:` then `;; Homepage:` | `meta.homepage` |
| `;; SPDX-License-Identifier: GPL-3.0-or-later` then `;; License:` | `meta.license`, resolved through the license's `spdxId` |
| `;; Maintainer:` then `;; Author:` | `meta.maintainers`, each `<email>` mapped to its nixpkgs maintainer |

Each field can still be set explicitly, and setting it skips the parse;
`meta.maintainers = [ ]` is how you claim no maintainer. A missing header
leaves its field unset, with four exceptions, all loud: no `Version:` header,
no summary, a maintainer address that no nixpkgs entry carries, and a
`License:` value that matches no SPDX id all stop evaluation rather than
shipping a stale or empty value. `meta.homepage`, `meta.license` and
`meta.maintainers` stay absent when their headers are, so a package without
`URL:` gets no homepage from this part and melpaBuild's own fallback applies:
its `https://melpa.org/#/<name>` page.

Fields are matched case-insensitively, as `lm-header` does: `;; Url:` and
`;; Version:` are read like their capitalised spellings, so the generated
`-pkg.el` and `meta` cannot disagree.

The header is read only from the main file. One `nagy.emacs` is one MELPA
package and has one header, so secondary files and tests may repeat the banner
without becoming a second truth. A file with a different name is `mainFile`:

```nix
nagy.emacs = {
  mainFile = "other-name.el";
};
```

It must sit at the top level of `src`: melpaBuild unpacks the package at the
source root and the ERT phase loads from `.`, so a nested main file would build
while its own tests never ran. The part refuses one.

### When the attribute is taken

`name` names two things: the MELPA package and the flake attribute it is
published under. A flake whose own crate claims `packages.<name>` cannot have
both — two plain claims on one attribute stop evaluation — so `attributeName`
moves the attribute and nothing else:

```nix
nagy.emacs = {
  name = "my-package";
  attributeName = "my-package-emacs";
};
```

The package is `packages.my-package-emacs` and its ERT check
`checks.my-package-emacs`. The installed package, its `-pkg.el` and the
`(require 'my-package)` are the ones `name` and `mainFile` describe.

Tests in `test/*-test.el` run under ERT during the package build, and
`checks.lint` runs package-lint and checkdoc over the package and its tests.
`packageRequires` takes derivations.

ERT loads a test file, it does not compile it, so a warning-only defect in the
suite stays invisible. `tests.byteCompile` compiles `test/*-test.el` with
`byte-compile-error-on-warn` before the run:

```nix
nagy.emacs = {
  tests.byteCompile = true;
};
```

A package whose own name ends in `-pkg` needs `lint.mainFileCopy`, because
package-lint reads a main file called `<something>-pkg.el` as an old-style
`(define-package ...)` descriptor and refuses to lint against it:

```nix
nagy.emacs = {
  name = "foo-pkg";
  lint.mainFileCopy = true;
};
```

The gate then lints the main file on its own first, and lints the other
top-level `*.el` files and `test/*.el` against `.lint-main/<name>-core.el`, a
copy of the main file. The copy's stem is not the package name, so `name` joins
the sane prefixes for that second pass on its own.

An optional layer that `require`s a package most users never install goes in
`buildRequires`, not `packageRequires`:

```nix
nagy.emacs = {
  packageRequires = [ pkgs.emacsPackages.magit-section ];
  buildRequires = [ pkgs.emacsPackages.evil ];
};
```

`packageRequires` becomes `propagatedBuildInputs` and `propagatedUserEnvPkgs`,
so listing a dependency there installs it into every user's
`emacsWithPackages` environment, which is wrong for a layer they never load.
`buildRequires` reaches the build only: the installed package keeps no
reference to it, and nothing has to declare it in `Package-Requires`, because
the header describes what users need. The source byte-compiles against it with
warnings as errors, and the part wraps it into the Emacs that runs the ERT
suite, `checks.lint` and the development shell, so the optional layer is
loadable while hacking.

A tree-sitter grammar belongs here too, and it has to be the aggregated form,
because an individual `tree-sitter-*` derivation keeps its library in `parser/`
where no Emacs looks:

```nix
buildRequires = [
  (pkgs.emacsPackages.treesit-grammars.with-grammars (g: [ g.tree-sitter-rust ]))
];
```

The wrapper is also what sets `treesit-extra-load-path` from the packages'
`lib` directories, and that is the only way a grammar becomes visible to a
batch Emacs.

A suite that drives an external program needs it in `checkInputs`, which are
native check inputs: they sit on `PATH` during `checkPhase` and in the
development shell, and the installed package keeps no reference to them. Elisp
belongs in `buildRequires`; this option is for the CLI and for setup hooks.

```nix
nagy.emacs = {
  checkInputs = [ pkgs.git pkgs.writableTmpDirAsHomeHook ];
};
```

The package is also `checks.<name>`. `nix flake check` builds every
`checks.*` but only evaluates `packages.*`, so a package outside `checks`
would leave the suite unrun in the gate. The check is named after the package
rather than `default` so that a flake enabling the Rust part as well keeps both
its `checks.default` and this one.

A fixture the suite spawns keeps its portable shebang. The ERT phase merges
`test/` into the build directory and runs `patchShebangs` over it, so
`#!/usr/bin/env bash` becomes the builder's bash: a build sandbox has no
`/usr/bin/env`, and the same file has to stay runnable from a checkout. An
interpreter the build does not carry is still yours to provide, through
`checkInputs`; a `#!` naming a missing program is rewritten to an empty one and
fails when spawned, which reads as a missing file rather than a missing input.

### Overriding the build Emacs

`packages.<name>` is a `lib.makeOverridable` result, so a flake that consumes
this package as an input can rebuild it against another Emacs:

```nix
inputs.my-package.packages.${system}.my-package.override {
  emacs = pkgs.emacs-nox; # or emacs31, or any build carrying its own `pkgs`
}
```

`emacsPackages` and `melpaBuild` default to that Emacs's own package set, so
overriding `emacs` moves every dependency with it, and the ERT suite moves too,
because it wraps that same package set. `checks.lint` and the development shell
are separate derivations built from the option tree, where an override applied
afterwards cannot reach.

To move every artifact at once, set the option instead:

```nix
nagy.emacs = {
  emacs = pkgs.emacs-nox;
};
```

That value is also the `.override` default, so the package and the rest of the
part name the same Emacs. It takes a plain Emacs derivation, not an
`emacsWithPackages` result, and evaluation stops on one: a wrapper carries no
setup hook, so the build would lose the load path of both dependency options,
and no `withNativeCompilation`, so the native compile would quietly stop.

Elisp packages that the build, the tests or the shell need go in
`packageRequires` and `buildRequires`, and a flake that sets `emacs` takes them
from that Emacs's own set, since the derivations are passed through as given:

```nix
let
  emacs = pkgs.emacs-nox;
  emacsPackages = pkgs.emacsPackagesFor emacs;
in
nagy.emacs = {
  inherit emacs;
  buildRequires = [ emacsPackages.evil ];
};
```

Version, metadata, the annotated `;; NIX-EMACS-PROGRAM:` patches and the test
directory are read from `src` while the module evaluates, which is before any
override exists, so they are not arguments of it. Set them in your flake, not
through `.override`.

### Building a package outside the part

`flake.lib.mkEmacsPackage` is the same recipe, for a flake that builds an
upstream package with its own `pkgs` instead of importing the part:

```nix
let
  upstream = builtins.getFlake "github:nagy/tired/<rev>";
in
(common.lib.mkEmacsPackage {
  inherit pkgs;
  emacs = pkgs.emacs31; # optional, defaults to pkgs.emacs
  src = upstream.outPath; # plain path or fetched source, not a derivation
  name = "tired";
  lastModifiedDate = upstream.lastModifiedDate; # the `-unstable-` date
}).package
```

The arguments are the option values of `perSystem.nagy.emacs`, so the header
parsing, the `;; NIX-EMACS-PROGRAM:` patches, the ERT run and the metadata rules
are the same code. `packageRequires` defaults to `null`, which reads the main
file's `Package-Requires` header and resolves each name in
`packageRequiresScope` (default: the package set of `emacs`); pass a list to
override it. `buildRequires` and `checkInputs` have no header field and arrive
as derivations. `tests`, `lint` and `devShell` take the option attrsets and keep
their defaults, including `tests.enable = null`, which still means "when
`<src>/test` exists".

The result is `{ package; lintCheck; devShell; }`. `package` is a
`lib.makeOverridable` result like the part's, and the other two are only built
when a caller names them, so a flake that wants the package alone pays nothing
for the gate or the shell.

### Pinning a program held by a `defcustom`

A program name in a `defcustom` needs no `postPatch`: annotate it, and the part
rewrites the default to the program's store path.

```elisp
;; NIX-EMACS-PROGRAM: my-package-curl-program curl
(defcustom my-package-curl-program "curl"
  "Curl executable used to fetch the index.
The Nix build pins this to the store path of `pkgs.curl'; elsewhere,
install curl and leave the default."
  :type 'string)
```

The second field is an attribute of the consumer's `pkgs`, so a program that
does not come from nixpkgs arrives through an overlay. A third field picks the
binary inside the package, for the packages `lib.getExe` cannot answer for:

```elisp
;; NIX-EMACS-PROGRAM: my-package-python-program python3 python3.12
```

These lines are read from `src` during evaluation, which is why `src` must be a
plain path or a fetched source and not another derivation's output. Leading
whitespace and extra semicolons are tolerated, because a `defcustom` may sit
inside a nested form; any other line that mentions `NIX-EMACS-PROGRAM` fails
evaluation rather than dropping out of the scan. The generated step uses
`--replace-fail` and checks that the binary it patched in is executable, so a
mistyped field, a renamed `defcustom` and a default that is no longer a literal
string all stop the gate instead of shipping a package that looks a bare name
up in `$PATH`. Anything the annotation cannot express (a list of programs, a
plist of arguments) still goes through the `postPatch` hook, which runs after
the generated patches.

Every annotated program is also added to the development shell, because it is
already in the package's closure: the default value in the docstring works
under `nix develop` without a second `devShell.extraPackages` entry per
annotation.

## Things worth knowing

- **The published flake has no inputs.** The root `flake.nix` exports the four
  `flakeModules` and `flake.lib.mkEmacsPackage`, nothing else. `nix flake
  metadata` has no `Inputs:` section, and a consumer's lock gets a `common`
  node with no children.
  Everything that needs `pkgs` lives in `tests/flake.nix` instead.
- **No nixpkgs import.** `perSystem.pkgs` is what flake-parts hands over from
  the consumer's `nixpkgs` input. A flake without that input sets
  `perSystem._module.args.pkgs` itself. Inputs may be named anything.
- **`craneLib` is an option.** Crane stays the consumer's input, so its
  version is pinned in the consumer's lock file, not in this one.
- **`packages.default` and `devShells.default` use `mkDefault`.** Each part
  claims both names at the lowest priority, so a flake that enables one part
  gets them for free: `nix build` and `nix develop` need no extra line. A flake
  that enables two has two candidates, and evaluation reports the option as
  defined twice; name the winner with
  `packages.default = config.packages.<name>;` and
  `devShells.default = config.devShells.<part>;`. The shells stay available as
  `devShells.<part>` either way.
- **The Rust source is filtered, not just cleaned of VCS files.** Crane's
  `cleanCargoSource` keeps directories, `*.rs`, `*.toml`, `Cargo.lock` and
  `.cargo/config`, so a crate that reads locales, migrations or templates at
  build time would lose them. Set `cleanSource = false` and hand in your own
  `lib.cleanSourceWith` result in that case.
- **Nothing here assumes the `treefmt` option exists.** Without the `treefmt`
  module the shell simply has no formatter in it.
- **The perSystem-only `self'` argument must not be read from these modules.**
  It is built by transposing the flake's own outputs, so reading it re-enters
  evaluation. The Emacs date comes from `self.sourceInfo` at flake level
  instead.

## Repository layout

```text
flake.nix           the published flake: no inputs, only flakeModules and flake.lib
lib/mkEmacsPackage.nix  the Emacs recipe, shared by the part and flake.lib
modules/*.nix       the parts themselves
tests/flake.nix     the test harness: applies the parts to the fixtures
tests/*/            fixtures (a single crate, a workspace, an Emacs package)
```

`tests/rust-simple` and `tests/rust-workspace` exercise single-crate and
workspace mode; the workspace runs in a nested evaluation because one
`perSystem` can hold only one `nagy.rust`. `tests/emacs-demo` exercises the
Emacs part, including its lint gate, and `tests/emacs-pkg-demo` is the same for
a package whose name ends in `-pkg`.

The harness is a flake of its own, so its commands take the path:

```bash
nix flake check ./tests   # fixtures: rust tests, clippy, doctests, ERT, lint
nix build ./tests         # the single-crate fixture
nix develop ./tests       # rust devShell

# The formatter lives in the harness too. `nix fmt ./tests` does not work (Nix
# drops the `?dir=` part of a directory flake for that command), so run the
# formatter directly; it finds the repository root from the current directory.
nix run ./tests#formatter.x86_64-linux
```
