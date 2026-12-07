(in-package #:cygnus-wm)

(defun greeting (&optional (name "river"))
  "Return a greeting for NAME."
  (format nil "Hello, ~A, from cygnus-wm!" name))
