# The Lisp toolchain. Lisp dependencies come only from Nix, through
# sbcl.withPackages; there is no Quicklisp. Slynk is left out on purpose:
# scripts/nested-river loads the slynk of Emacs's own Sly
# (~/.local/share/sly), which matches the contribs Emacs makes it load.
#
# wayflan itself is not taken from nixpkgs (that one predates the
# empty-string fix river needs): the dev shell loads a local checkout and
# checks.default the wayflan-src input. sbcl.withPackages provides only
# wayflan's dependencies.
{ inputs, ... }:
{
  perSystem =
    { pkgs, lib, self', ... }:
    let
      sbcl = pkgs.sbcl.withPackages (ps: [
        ps.fiveam
        # wayflan's dependencies, from wayflan.asd and wayflan-client.asd.
        ps.alexandria
        ps.babel
        ps.cffi
        ps.cffi-grovel
        ps.closer-mop
        ps.plump
      ]);
      river = self'.packages.river;
      # src/protocols.lisp reads the river protocol XMLs from here at
      # compile time.
      riverProtocols = "${river}/share/river-protocols/stable";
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
      # mkShell's stdenv provides the C compiler wayflan's cffi-grovel file
      # needs when it is first compiled.
      devShells.default = pkgs.mkShell {
        packages = [
          sbcl
          river
          pkgs.foot
          pkgs.wtype
          # Screenshots through river's wlr-screencopy, for scripts/river-headless.
          pkgs.grim
        ];
        CYGNUS_WM_RIVER_PROTOCOLS = riverProtocols;
        # The sbcl wrapper prepends the Nix-provided systems to
        # CL_SOURCE_REGISTRY; add the wayflan checkout and then this checkout
        # so ASDF finds wayflan.asd and cygnus-wm.asd. .envrc.local may export
        # CYGNUS_WM_WAYFLAN to use another wayflan checkout. direnv evaluates
        # this in the repository root.
        shellHook = ''
          export CL_SOURCE_REGISTRY="''${CYGNUS_WM_WAYFLAN:-$HOME/personal-workspace/wayflan}:$PWD''${CL_SOURCE_REGISTRY:+:$CL_SOURCE_REGISTRY}"
        '';
      };

      # Load the system and run its FiveAM suite; the test-op perform in
      # cygnus-wm.asd signals an error on failure, which makes sbcl exit non-zero.
      # runCommandCC for the C compiler wayflan's cffi-grovel file needs.
      checks.default =
        pkgs.runCommandCC "cygnus-wm-tests"
          {
            nativeBuildInputs = [ sbcl ];
            CYGNUS_WM_RIVER_PROTOCOLS = riverProtocols;
          }
          ''
            export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/cache
            export CL_SOURCE_REGISTRY=${inputs.wayflan-src}:${src}
            sbcl --noinform --no-userinit --non-interactive \
              --eval '(require :asdf)' \
              --eval '(asdf:load-system "cygnus-wm")' \
              --eval '(asdf:test-system "cygnus-wm")'
            touch $out
          '';
    };
}
