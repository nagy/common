# Formatter settings shared by the house flakes.
#
# treefmt-nix is the consumer's input, so this module does not import it; the
# consumer imports `treefmt-nix.flakeModule` as well. Module order does not
# matter, only that it is imported at all:
#
#   imports = [
#     treefmt-nix.flakeModule
#     common.flakeModules.treefmt
#   ];
#
# It cannot live in `modules/rust.nix`: whether the `treefmt` option exists is
# only knowable from the module arguments, and reading those while a perSystem
# module builds its own key structure is an infinite recursion in flake-parts.
{ ... }:
{
  perSystem =
    { lib, ... }:
    {
      treefmt = {
        programs.nixfmt.enable = true;

        # Rust formatting lives here, never in a repo-local rustfmt.toml. The
        # edition is pinned because nixpkgs pins the compiler, so a
        # rust-toolchain.toml would only add a second source of truth.
        programs.rustfmt.enable = true;
        programs.rustfmt.edition = "2024";
        settings.formatter.rustfmt.options = lib.mkAfter [
          "--config"
          "max_width=100,comment_width=100,wrap_comments=false,group_imports=StdExternalCrate,imports_granularity=Crate,condense_wildcard_suffixes=true,format_code_in_doc_comments=true,format_macro_matchers=true,format_macro_bodies=true,format_strings=true,use_field_init_shorthand=true"
        ];

        programs.taplo.enable = true;
      };
    };
}
