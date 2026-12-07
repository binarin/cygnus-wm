{
  description = "cygnus-wm: a window manager for the river compositor, in Common Lisp";

  inputs = {
    flake-parts.url = "github:binarin/flake-parts/swan-lake-current";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    nixpkgs.url = "github:binarin/nixpkgs/swan-lake-current/nixos-26.11";

    import-tree.url = "github:binarin/import-tree/swan-lake-current";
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
