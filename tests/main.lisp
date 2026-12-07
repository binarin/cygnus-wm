(in-package #:cygnus-wm/tests)

(def-suite cygnus-wm
  :description "All cygnus-wm tests.")

(in-suite cygnus-wm)

(test greeting
  (is (string= "Hello, river, from cygnus-wm!" (cygnus-wm:greeting))))

(test terminal-binding-is-alt-t
  (is (= #x74 cygnus-wm::+keysym-t+))
  (is (= 8 (wayflan-client:wl-enum-value 'cygnus-wm.river:river-seat-v1.modifiers
                                         cygnus-wm::*terminal-modifiers*))))

(test display-file-pathname
  (is (equal "/run/user/1234/cygnus-wm/display"
             (uiop:native-namestring
              (cygnus-wm::display-file-pathname #p"/run/user/1234/")))))

(test read-display-file
  (uiop:with-temporary-file (:stream stream :pathname pathname)
    (format stream "wayland-3~%")
    (finish-output stream)
    (is (string= "wayland-3" (cygnus-wm::read-display-file pathname)))))

(test read-display-file-without-a-name
  (uiop:with-temporary-file (:stream stream :pathname pathname)
    (finish-output stream)
    (signals error (cygnus-wm::read-display-file pathname)))
  (signals error (cygnus-wm::read-display-file #p"/nonexistent/cygnus-wm/display")))

(test handler-errors-are-logged
  (let* ((cygnus-wm:*debug-on-error* nil)
         (log (with-output-to-string (*standard-output*)
                (is (null (cygnus-wm::call-with-handler-errors
                           "test" (lambda () (error "boom"))))))))
    (is (search "cygnus-wm: error in the test handler: boom" log))))
