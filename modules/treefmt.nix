# The formatter settings of the house flakes.
#
# treefmt-nix stays the consumer's input, so a consumer imports
# `treefmt-nix.flakeModule` beside this one. This cannot live in `rust.nix`:
# reading `options.treefmt` while a perSystem module builds its key structure
# recurses.
{ ... }:
{
  perSystem =
    { lib, ... }:
    {
      treefmt = {
        programs.nixfmt.enable = true;

        # Never a repo-local rustfmt.toml: the edition follows the compiler
        # nixpkgs pins.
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
