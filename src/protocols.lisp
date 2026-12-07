(in-package #:cygnus-wm.river)

;;; wl-include, from wayflan's scanner package, is the macro wayflan uses
;;; for the core protocol. It reads the XML when the form is macroexpanded,
;;; so the directory must be known at compile time. ASDF does not track the
;;; XMLs: after river-src is bumped, force a recompile of cygnus-wm.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun river-protocol-pathname (file)
    "Return the pathname of the river protocol XML FILE in the directory
named by $CYGNUS_WM_RIVER_PROTOCOLS, which the dev shell and the flake
check set to river's share/river-protocols/stable."
    (let ((directory (uiop:getenv-absolute-directory "CYGNUS_WM_RIVER_PROTOCOLS")))
      (unless directory
        (error "CYGNUS_WM_RIVER_PROTOCOLS is not set to river's protocol XML ~
                directory; load cygnus-wm from the dev shell."))
      (merge-pathnames file directory))))

(xyz.shunter.wayflan.client.scanner:wl-include
 (river-protocol-pathname "river-window-management-v1.xml") :export t)
(xyz.shunter.wayflan.client.scanner:wl-include
 (river-protocol-pathname "river-xkb-bindings-v1.xml") :export t)
