(in-package #:cygnus-wm/tests)

(def-suite cygnus-wm
  :description "All cygnus-wm tests.")

(in-suite cygnus-wm)

(test greeting
  (is (string= "Hello, river, from cygnus-wm!" (cygnus-wm:greeting))))
