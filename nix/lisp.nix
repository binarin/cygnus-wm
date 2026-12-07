# The Lisp toolchain. Lisp dependencies come only from Nix, through
# sbcl.withPackages; there is no Quicklisp. Slynk is left out on purpose:
# Emacs's Sly loads its own matching slynk.
{ ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      sbcl = pkgs.sbcl.withPackages (ps: [ ps.fiveam ]);
      src = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../cygnus-wm.asd
          ../src
          ../tests
        ];
      };
    in
    {
      devShells.default = pkgs.mkShell {
        packages = [ sbcl ];
        # The sbcl wrapper prepends the Nix-provided systems to
        # CL_SOURCE_REGISTRY; add the checkout so ASDF finds cygnus-wm.asd.
        # direnv evaluates this in the repository root.
        shellHook = ''
          export CL_SOURCE_REGISTRY="$PWD''${CL_SOURCE_REGISTRY:+:$CL_SOURCE_REGISTRY}"
        '';
      };

      # Load the system and run its FiveAM suite; the test-op perform in
      # cygnus-wm.asd signals an error on failure, which makes sbcl exit non-zero.
      checks.default =
        pkgs.runCommand "cygnus-wm-tests"
          {
            nativeBuildInputs = [ sbcl ];
          }
          ''
            export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/cache
            export CL_SOURCE_REGISTRY=${src}
            sbcl --noinform --no-userinit --non-interactive \
              --eval '(require :asdf)' \
              --eval '(asdf:load-system "cygnus-wm")' \
              --eval '(asdf:test-system "cygnus-wm")'
            touch $out
          '';
    };
}
