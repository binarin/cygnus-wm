(defsystem "cygnus-wm"
  :description "A window manager for the river compositor."
  :author "Alexey Lebedeff"
  :license "MIT"
  :depends-on ("wayflan-client" (:require "sb-posix"))
  :serial t
  :pathname "src/"
  :components ((:file "package")
               (:file "protocols")
               (:file "main")
               (:file "rasterizer")
               (:file "wm"))
  :in-order-to ((test-op (test-op "cygnus-wm/tests"))))

(defsystem "cygnus-wm/tests"
  :depends-on ("cygnus-wm" "fiveam")
  :serial t
  :pathname "tests/"
  :components ((:file "package")
               (:file "main"))
  :perform (test-op (o c)
             (unless (symbol-call :fiveam :run! (find-symbol* :cygnus-wm :cygnus-wm/tests))
               (error "cygnus-wm tests failed"))))
