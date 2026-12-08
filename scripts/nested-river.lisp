;;;; River's init in scripts/nested-river, loaded by `sbcl --load`.
;;;;
;;;; Loads slynk from the Sly package dir in CYGNUS_WM_SLY_DIR, starts its
;;;; server on 127.0.0.1, port CYGNUS_WM_SLYNK_PORT, then loads cygnus-wm and
;;;; starts the window manager on WAYLAND_DISPLAY, the nested river. If
;;;; loading or starting the window manager fails, the error is logged and
;;;; SBCL keeps running with slynk, to fix it after M-x cygnus-wm-connect.
;;;; SBCL runs until river exits, which sends SIGTERM to its init's process
;;;; group.

(require :asdf)

(defun nested-river-log (control &rest arguments)
  (format *error-output* "~&nested-river: ~?~%" control arguments)
  (finish-output *error-output*))

(let* ((sly-dir (uiop:ensure-directory-pathname
                 (uiop:parse-native-namestring (uiop:getenv "CYGNUS_WM_SLY_DIR"))))
       (slynk-asd (uiop:subpathname sly-dir "slynk/slynk.asd")))
  ;; The slynk of Emacs's Sly only: the Emacs side makes slynk load its
  ;; contribs from Emacs's install, so they must match this slynk core.
  (unless (probe-file slynk-asd)
    (nested-river-log "no ~A: the Sly package dir ~A is missing. ~
~~/.local/share/sly comes from the Emacs config in swan-lake-common; ~
or set CYGNUS_WM_SLY_DIR to the package dir of your Emacs's Sly."
                      (uiop:native-namestring slynk-asd)
                      (uiop:native-namestring sly-dir))
    (uiop:quit 1))
  (asdf:load-asd slynk-asd)
  (asdf:load-system "slynk"))

(let ((port (parse-integer (uiop:getenv "CYGNUS_WM_SLYNK_PORT"))))
  (handler-case
      (uiop:symbol-call :slynk :create-server
                        :port port :interface "127.0.0.1" :dont-close t)
    (error (condition)
      (nested-river-log "slynk could not listen on 127.0.0.1:~D: ~A" port condition)
      (uiop:quit 1)))
  (nested-river-log "slynk listens on 127.0.0.1:~D; connect with M-x cygnus-wm-connect"
                    port))

(handler-case
    (progn
      (asdf:load-system "cygnus-wm")
      (uiop:symbol-call :cygnus-wm :start))
  (error (condition)
    (nested-river-log "the window manager did not start: ~A~%~
After M-x cygnus-wm-connect, fix it and run (cygnus-wm:start)."
                      condition)))

(loop (sleep 3600))
