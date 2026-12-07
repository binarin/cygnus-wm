# cygnus-wm

A window manager for the [river](https://codeberg.org/river/river)
compositor, written in Common Lisp as a client of its
`river-window-management-v1` protocol, and developed at the REPL.

## REPL workflow

Lisp dependencies come from Nix only (`sbcl.withPackages` in
`nix/lisp.nix`); there is no Quicklisp. The dev shell's `sbcl` finds the
Nix-provided systems, and the dev shell adds the checkout to
`CL_SOURCE_REGISTRY` so ASDF finds `cygnus-wm.asd`.

1. Run `direnv allow` once in the repository root. With direnv.el, Emacs
   buffers in the project then get the dev shell's environment.
2. From a buffer in the project, run `M-x sly`. It starts the project's
   `sbcl`; Sly loads its own slynk.
3. At the REPL:

   ```lisp
   (asdf:load-system "cygnus-wm")
   (cygnus-wm:greeting)
   (asdf:test-system "cygnus-wm")
   ```

Without Emacs, the same from a shell:

```sh
nix develop -c sbcl --non-interactive --eval '(require :asdf)' \
  --eval '(asdf:test-system "cygnus-wm")'
```

`nix flake check` loads the system and runs the FiveAM suite headlessly.

## License

MIT; see `LICENSE`.
