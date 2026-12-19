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

(test start-needs-a-display
  (signals error (cygnus-wm:start :display "")))

(test window-target-geometry-follows-gap
  (let ((output (cygnus-wm::make-output :x 100 :y 50 :width 800 :height 600)))
    (let ((cygnus-wm:*gap* 16))
      (is (equal '(768 568) (cygnus-wm::window-target-dimensions output)))
      (is (equal '(116 66) (cygnus-wm::window-target-position output))))
    (let ((cygnus-wm:*gap* 40))
      (is (equal '(720 520) (cygnus-wm::window-target-dimensions output)))
      (is (equal '(140 90) (cygnus-wm::window-target-position output))))
    (let ((cygnus-wm:*gap* 500))
      (is (equal '(0 0) (cygnus-wm::window-target-dimensions output))))
    (is (equal '(0 0) (cygnus-wm::window-target-dimensions nil)))))

(test handler-errors-are-logged
  (let* ((cygnus-wm:*debug-on-error* nil)
         (log (with-output-to-string (*standard-output*)
                (is (null (cygnus-wm::call-with-handler-errors
                           "test" (lambda () (error "boom"))))))))
    (is (search "cygnus-wm: error in the test handler: boom" log))))

;;; Rasterizer. A 92x72 window with a 4-pixel ring makes a 100x80
;;; decoration; the content's corner arcs are centred 16 pixels in from the
;;; buffer's corners, with radius 12 inside and 16 outside.

(defun decoration (&key focused (width 100) (height 80))
  (cygnus-wm::decoration-pixels width height
                                :ring-width 4 :radius 12
                                :ring-color "#7fc8ff" :background-color "#00807F"
                                :focused focused))

(defun pixel-at (pixels x y &optional (width 100))
  (aref pixels (+ (* y width) x)))

(defun pixel-bytes (pixel)
  "Return a pixel's alpha, red, green and blue as a list."
  (list (ldb (byte 8 24) pixel) (ldb (byte 8 16) pixel)
        (ldb (byte 8 8) pixel) (ldb (byte 8 0) pixel)))

(defun bytes-near-p (expected pixel)
  "Whether PIXEL's bytes are each within 1 of the list EXPECTED."
  (every (lambda (e a) (<= (abs (- e a)) 1)) expected (pixel-bytes pixel)))

(test color-rgb
  (is (equal '(0 128 127) (multiple-value-list (cygnus-wm::color-rgb "#00807F"))))
  (is (equal '(127 200 255) (multiple-value-list (cygnus-wm::color-rgb "#7fc8ff"))))
  (is (equal '(1 2 3) (multiple-value-list (cygnus-wm::color-rgb '(1 2 3)))))
  (is (= #xff00807f (cygnus-wm::opaque-pixel "#00807F")))
  (signals error (cygnus-wm::color-rgb "00807F"))
  (signals error (cygnus-wm::color-rgb "#00807"))
  (signals error (cygnus-wm::color-rgb "#00807G"))
  (signals error (cygnus-wm::color-rgb '(0 256 0))))

(test decoration-straight-edge-coverage
  (let ((focused (decoration :focused t))
        (unfocused (decoration)))
    ;; Along the straight edges the ring covers whole pixels, and the
    ;; content starts right after it.
    (dolist (y '(0 1 2 3 76 77 78 79))
      (is (= #xff7fc8ff (pixel-at focused 50 y))))
    (dolist (x '(0 1 2 3 96 97 98 99))
      (is (= #xff7fc8ff (pixel-at focused x 40))))
    (dolist (xy '((50 4) (50 75) (4 40) (95 40)))
      (is (zerop (pixel-at focused (first xy) (second xy))))
      (is (zerop (pixel-at unfocused (first xy) (second xy)))))
    (is (zerop (pixel-at unfocused 50 0)))
    (is (zerop (pixel-at unfocused 0 40)))))

(test decoration-corner-arc-coverage
  (let ((focused (decoration :focused t))
        (unfocused (decoration)))
    ;; The content rectangle's corner pixel, deep outside the content's
    ;; arc, is masked in the background colour.
    (is (= #xff00807f (pixel-at unfocused 4 4)))
    ;; (7.5, 7.5) is 8.5*sqrt(2) = 12.02 from the arc centre: coverage
    ;; 0.479 by the content, so the mask's alpha is 0.521.
    (is (bytes-near-p (list 133 0 67 66) (pixel-at unfocused 7 7)))
    ;; The same pixel on every corner.
    (is (= (pixel-at unfocused 7 7) (pixel-at unfocused 92 7)))
    (is (= (pixel-at unfocused 7 7) (pixel-at unfocused 7 72)))
    (is (= (pixel-at unfocused 7 7) (pixel-at unfocused 92 72)))
    ;; On the focused window the ring covers it instead.
    (is (bytes-near-p (list 133 66 104 133) (pixel-at focused 7 7)))
    ;; (4.5, 4.5), in the content rectangle, is 11.5*sqrt(2) = 16.26 from
    ;; the arc centre: the ring covers 0.237 of it and the mask the rest.
    (is (bytes-near-p (list 255 30 145 157) (pixel-at focused 4 4)))
    ;; (1.5, 8.5), outside the content rectangle, is 16.33 from the arc
    ;; centre: the ring covers 0.175 of it.
    (is (bytes-near-p (list 45 22 35 45) (pixel-at focused 1 8)))
    (is (zerop (pixel-at unfocused 1 8)))))

(test decoration-interior-is-transparent
  (dolist (focused '(nil t))
    (let ((pixels (decoration :focused focused)))
      (is (zerop (pixel-at pixels 50 40)))
      ;; Inside the content, past the corner arc.
      (is (zerop (pixel-at pixels 12 12)))
      (is (zerop (pixel-at pixels 16 4))))))

(test decoration-outside-is-transparent
  (let ((focused (decoration :focused t))
        (unfocused (decoration)))
    ;; Outside the ring's outer arc.
    (dolist (xy '((0 0) (1 1) (3 3) (99 0) (0 79) (99 79) (96 3)))
      (is (zerop (pixel-at focused (first xy) (second xy)))))
    ;; Without the ring, everything outside the content rectangle.
    (is (loop for y below 80
              always (loop for x below 100
                           always (or (and (<= 4 x 95) (<= 4 y 75))
                                      (zerop (pixel-at unfocused x y))))))))

(test decoration-pixels-are-premultiplied
  (dolist (focused '(nil t))
    (let ((pixels (decoration :focused focused)))
      (is (every (lambda (pixel)
                   (destructuring-bind (alpha red green blue) (pixel-bytes pixel)
                     (and (<= red alpha) (<= green alpha) (<= blue alpha))))
                 pixels))
      ;; Partly covered pixels hold the colour scaled by the alpha.
      (let ((pixel (pixel-at pixels 7 7)))
        (destructuring-bind (alpha red green blue) (pixel-bytes pixel)
          (is (< 0 alpha 255))
          (multiple-value-bind (r g b) (cygnus-wm::color-rgb (if focused "#7fc8ff" "#00807F"))
            (is (<= (abs (- red (round (* r alpha) 255))) 1))
            (is (<= (abs (- green (round (* g alpha) 255))) 1))
            (is (<= (abs (- blue (round (* b alpha) 255))) 1))))))))

(test decoration-of-a-tiny-window
  ;; Smaller than two corners: the radius shrinks to fit and the corner
  ;; squares overlap.
  (let ((pixels (decoration :focused t :width 9 :height 9)))
    (is (= 81 (length pixels)))
    (is (zerop (pixel-at pixels 4 4 9)))
    (is (= #xff7fc8ff (pixel-at pixels 4 0 9)))))
