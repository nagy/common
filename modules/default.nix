# Every part is opt-in with `nagy.<part>.enable = true`, so a consumer can take
# the whole set and switch on what it needs.
{
  imports = [
    ./rust.nix
    ./emacs.nix
  ];
}
