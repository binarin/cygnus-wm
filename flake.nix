{
  description = "cygnus-wm: a window manager for the river compositor, in Common Lisp";

  inputs = {
    flake-parts.url = "github:binarin/flake-parts/swan-lake-current";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    nixpkgs.url = "github:binarin/nixpkgs/swan-lake-current/nixos-26.11";

    import-tree.url = "github:binarin/import-tree/swan-lake-current";

    # river main, built by overriding pkgs.river (nix/river.nix). The lock
    # pins the commit; bump it on purpose with `nix flake update river-src`.
    river-src.url = "git+https://codeberg.org/river/river?ref=main";
    river-src.flake = false;

    # wayflan for checks.default only; the dev shell uses the local checkout
    # (nix/lisp.nix). The nixpkgs wayflan predates the empty-string fix river
    # needs.
    wayflan-src.url = "git+https://forgejo.lynx-lizard.ts.net/binarin/wayflan?ref=master";
    wayflan-src.flake = false;
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ (inputs.import-tree ./nix) ];
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
    };
}
