# cygnus-wm

A window manager for the [river](https://codeberg.org/river/river)
compositor, written in Common Lisp as a client of its
`river-window-management-v1` protocol, and developed at the REPL.

## REPL workflow

Lisp dependencies come from Nix only (`sbcl.withPackages` in
`nix/lisp.nix`); there is no Quicklisp. The dev shell's `sbcl` finds the
Nix-provided systems, and the dev shell adds the checkout to
`CL_SOURCE_REGISTRY` so ASDF finds `cygnus-wm.asd`.

The Wayland client library, [wayflan](https://git.sr.ht/~shunter/wayflan),
is loaded from a local checkout, by default `~/personal-workspace/wayflan`
(a clone of the fork https://forgejo.lynx-lizard.ts.net/binarin/wayflan).
To use another one, put `export CYGNUS_WM_WAYFLAN=/path/to/wayflan` in the
gitignored `.envrc.local`. `nix flake check` uses the `wayflan-src` flake
input instead.

The dev shell also provides river built from upstream main (the
`river-src` flake input), `foot`, `wtype` and `grim`, and sets
`CYGNUS_WM_RIVER_PROTOCOLS` to river's protocol XML directory, from which
cygnus-wm generates its protocol bindings at compile time. After bumping
`river-src`, recompile with `(asdf:load-system "cygnus-wm" :force t)`.

1. Run `direnv allow` once in the repository root. With direnv.el, Emacs
   buffers in the project then get the dev shell's environment.
2. Run the window manager in a nested river with `scripts/nested-river`
   (below), and connect to its SBCL from Emacs with
   `M-x cygnus-wm-connect`.
3. At the REPL:

   ```lisp
   (cygnus-wm:greeting)
   (asdf:test-system "cygnus-wm")
   ```

Without Emacs, the same from a shell:

```sh
nix develop -c sbcl --non-interactive --eval '(require :asdf)' \
  --eval '(asdf:test-system "cygnus-wm")'
```

`nix flake check` loads the system and runs the FiveAM suite headlessly.

## Running the window manager in a nested river

From a terminal in the project's dev shell, inside your Wayland session:

```sh
scripts/nested-river
```

This opens river in a window. River's init is an SBCL
(`scripts/nested-river.lisp`) that starts a slynk server on 127.0.0.1,
port `CYGNUS_WM_SLYNK_PORT` (default 4008), then loads cygnus-wm and
starts the window manager on the nested river. SBCL runs as long as
river; closing river ends it. Connect from Emacs:

```
M-x cygnus-wm-connect
```

`cygnus-wm-connect` and `~/.local/share/sly` come from the Emacs config in
swan-lake-common, which has to be deployed. slynk is loaded from
`$CYGNUS_WM_SLY_DIR/slynk`, by default `~/.local/share/sly/slynk`: the
package dir of the Sly that Emacs is built with, so that the slynk core
matches the contribs Emacs makes it load. Without that directory, SBCL
stops with a message saying so; there is no other slynk.

If loading or starting the window manager fails, the error is logged in
the terminal, and SBCL and slynk keep running: connect, fix it and run
`(cygnus-wm:start)`, which connects to the nested river's
`WAYLAND_DISPLAY`; `(cygnus-wm:start :display "wayland-1")` names
another.

The event loop runs in a background thread and logs to the terminal, or
to the REPL when started from there. Alt-t in
the nested river opens `foot`; each window fills the output, less a
gap on every edge, and gets the keyboard focus. Redefined functions, such as `cygnus-wm::manage`, take
effect on the next event. An error in an event handler is logged with a
backtrace; set `cygnus-wm:*debug-on-error*` to `t` to get the debugger in
the event loop thread instead (its `skip-handler` restart continues).

```lisp
(cygnus-wm:stop)    ; detaches cleanly; river keeps running
(cygnus-wm:start)   ; binds again and takes over the existing windows
```

### The look

The output is painted in a background colour, through a river shell
surface placed below all windows. Every window gets rounded corners, and
the focused one a focus ring, drawn by a river decoration surface above
the window. river can only clip windows to rectangles, so the rounded
corners are masks painted in the background colour: this looks right
only over a plain background and with windows that do not overlap.

The settings are special variables; colours are strings `"#rrggbb"` or
lists `(red green blue)` of integers from 0 to 255:

| Variable                       | Default     |
|--------------------------------|-------------|
| `cygnus-wm:*gap*`              | `16`        |
| `cygnus-wm:*focus-ring-width*` | `4`         |
| `cygnus-wm:*focus-ring-color*` | `"#7fc8ff"` |
| `cygnus-wm:*corner-radius*`    | `12`        |
| `cygnus-wm:*background-color*` | `"#00807F"` |

After changing one at the REPL, repaint:

```lisp
(setf cygnus-wm:*focus-ring-color* "#ff8000")
(cygnus-wm:redecorate)
```

A change of `*gap*` resizes and moves the existing windows too.

`scripts/nested-river --wm` runs the window manager as river's init
instead, without slynk, through `(cygnus-wm:main)`, which connects to
`WAYLAND_DISPLAY`.

Without a Wayland session or GPU, `scripts/river-headless` is a smoke
test: it runs river headless with the pixman renderer and the window
manager as init, presses Alt-t with `wtype`, and passes if a `foot`
window was managed and decorated, the background was painted, `grim`
screenshots show the default background and focus ring colours and,
after a change of `*gap*` and `(cygnus-wm:redecorate)`, the ring at the
new gap, and no protocol error was logged.

## License

MIT; see `LICENSE`.
