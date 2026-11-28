# Both parts in one import.
#
# Neither part enables itself: each is opt-in with `nagy.<part>.enable = true`,
# so a consumer can take the whole set and only switch on what it needs.
{
  imports = [
    ./rust.nix
    ./emacs.nix
  ];
}
