(in-package #:cygnus-wm)

;;; Pure functions that compute the pixels cygnus-wm paints, in
;;; premultiplied ARGB8888 (one (unsigned-byte 32) per pixel, alpha in the
;;; top byte), so they can be tested without a compositor.
;;;
;;; A decoration buffer covers a window plus RING-WIDTH pixels on each
;;; side. Its content rectangle is the window; the outer rectangle is the
;;; whole buffer. Edges are antialiased with the signed distance to a
;;; rounded box: a pixel's coverage is clamp(0.5 - d) at its centre.

(deftype pixel ()
  "A premultiplied ARGB8888 pixel."
  '(unsigned-byte 32))

(deftype pixel-vector ()
  "Row-major pixels of a buffer, without row padding."
  '(simple-array (unsigned-byte 32) (*)))

(deftype buffer-side ()
  "A buffer's width or height, small enough for fixnum pixel indices."
  '(integer 0 65535))

(defun color-rgb (color)
  "Return the red, green and blue bytes of COLOR, either a string
\"#rrggbb\" or a list (red green blue) of integers from 0 to 255."
  (flet ((invalid ()
           (error "Invalid colour ~S: expected \"#rrggbb\" or a list (red green blue) ~
                   of integers from 0 to 255." color)))
    (etypecase color
      (string
       (let ((value (and (= (length color) 7)
                         (char= (char color 0) #\#)
                         (every (lambda (char) (digit-char-p char 16)) (subseq color 1))
                         (parse-integer color :start 1 :radix 16))))
         (unless value (invalid))
         (values (ldb (byte 8 16) value) (ldb (byte 8 8) value) (ldb (byte 8 0) value))))
      (list
       (unless (and (= (length color) 3)
                    (every (lambda (byte) (typep byte '(integer 0 255))) color))
         (invalid))
       (values-list color)))))

(defun opaque-pixel (color)
  "Return the opaque pixel of COLOR, a colour as COLOR-RGB takes."
  (multiple-value-bind (red green blue) (color-rgb color)
    (logior #xff000000 (ash red 16) (ash green 8) blue)))

(declaim (inline rounded-box-distance coverage))

(defun rounded-box-distance (x y half-width half-height radius)
  "Return the signed distance from the point X, Y, relative to the centre
of a box with HALF-WIDTH, HALF-HEIGHT and corners of RADIUS, to the
box's edge: negative inside."
  (declare (type single-float x y half-width half-height radius)
           (optimize speed))
  (let ((qx (+ (- (abs x) half-width) radius))
        (qy (+ (- (abs y) half-height) radius)))
    (- (+ (sqrt (+ (expt (max qx 0.0) 2) (expt (max qy 0.0) 2)))
          (min (max qx qy) 0.0))
       radius)))

(defun coverage (distance)
  "Return the part of a pixel covered by a shape whose signed DISTANCE
from the pixel's centre is DISTANCE, from 0.0 to 1.0."
  (declare (type single-float distance)
           (optimize speed))
  (min 1.0 (max 0.0 (- 0.5 distance))))

(defun decoration-pixels (width height &key ring-width radius ring-color background-color
                                         focused)
  "Return the WIDTH x HEIGHT pixels of a window's decoration above: the
window is the content rectangle, inset by RING-WIDTH on each side, and
rounded with RADIUS. Outside the rounded content, inside the content
rectangle, the corner masks are painted in BACKGROUND-COLOR. When FOCUSED,
the ring between the rounded content and the outer rectangle, rounded
with RADIUS + RING-WIDTH, is painted in RING-COLOR instead. Every other
pixel is fully transparent. Colours are as COLOR-RGB takes."
  (check-type width (and buffer-side (integer 1)))
  (check-type height (and buffer-side (integer 1)))
  (check-type ring-width buffer-side)
  (check-type radius (real 0))
  (let ((pixels (make-array (* width height) :element-type 'pixel :initial-element 0))
        (content-width (- width (* 2 ring-width)))
        (content-height (- height (* 2 ring-width))))
    (when (and (plusp content-width) (plusp content-height))
      (multiple-value-bind (ring-red ring-green ring-blue) (color-rgb ring-color)
        (multiple-value-bind (background-red background-green background-blue)
            (color-rgb background-color)
          (draw-decoration pixels width height ring-width
                           (float (min radius (/ content-width 2) (/ content-height 2)) 1.0)
                           ring-red ring-green ring-blue
                           background-red background-green background-blue
                           (and focused t)))))
    pixels))

(defun draw-decoration (pixels width height ring-width radius
                        ring-red ring-green ring-blue
                        background-red background-green background-blue
                        focused)
  "Draw DECORATION-PIXELS's decoration into the zeroed PIXELS. RADIUS is
the content's corner radius, at most half its width and height. Only the
corner squares need the distance function; the ring's straight edges are
filled directly."
  (declare (type pixel-vector pixels)
           (type buffer-side width height ring-width)
           (type single-float radius)
           (type (unsigned-byte 8) ring-red ring-green ring-blue
                 background-red background-green background-blue)
           (type boolean focused)
           (optimize speed))
  (let* ((outer-radius (+ radius ring-width))
         (half-width (* 0.5 width))
         (half-height (* 0.5 height))
         (content-half-width (- half-width ring-width))
         (content-half-height (- half-height ring-width))
         ;; The corner squares hold every pixel that a rounded corner
         ;; touches. They meet or overlap in buffers smaller than two
         ;; corners; overlapping pixels are drawn twice, the same way.
         (corner-width (min (ceiling outer-radius) (ceiling width 2)))
         (corner-height (min (ceiling outer-radius) (ceiling height 2))))
    (declare (type single-float outer-radius half-width half-height
                   content-half-width content-half-height)
             (type buffer-side corner-width corner-height))
    (flet ((draw-pixel (x y)
             (declare (type buffer-side x y))
             (let* ((cx (- (+ x 0.5) half-width))
                    (cy (- (+ y 0.5) half-height))
                    (inner (coverage (rounded-box-distance
                                      cx cy content-half-width content-half-height radius)))
                    (outer (coverage (rounded-box-distance
                                      cx cy half-width half-height outer-radius)))
                    (ring (if focused (max 0.0 (- outer inner)) 0.0))
                    ;; The content rectangle's part outside the rounded
                    ;; content and not under the ring.
                    (mask (if (and (<= ring-width x (- width ring-width 1))
                                   (<= ring-width y (- height ring-width 1)))
                              (max 0.0 (- 1.0 inner ring))
                              0.0)))
               (declare (type single-float inner outer ring mask))
               (flet ((channel (ring-byte background-byte)
                        (declare (type (unsigned-byte 8) ring-byte background-byte))
                        (the (unsigned-byte 8)
                             (round (+ (* ring ring-byte) (* mask background-byte))))))
                 (setf (aref pixels (+ (* y width) x))
                       (logior (ash (the (unsigned-byte 8) (round (* 255.0 (+ ring mask)))) 24)
                               (ash (channel ring-red background-red) 16)
                               (ash (channel ring-green background-green) 8)
                               (channel ring-blue background-blue)))))))
      (when (and focused (plusp ring-width))
        (let ((ring (logior #xff000000 (ash ring-red 16) (ash ring-green 8) ring-blue)))
          (loop for x of-type buffer-side from corner-width below (- width corner-width)
                do (dotimes (i ring-width)
                     (setf (aref pixels (+ (* i width) x)) ring
                           (aref pixels (+ (* (- height i 1) width) x)) ring)))
          (loop for y of-type buffer-side from corner-height below (- height corner-height)
                for row of-type (unsigned-byte 32) = (* y width)
                do (dotimes (i ring-width)
                     (setf (aref pixels (+ row i)) ring
                           (aref pixels (+ row (- width i 1))) ring)))))
      (dotimes (y corner-height)
        (dotimes (x corner-width)
          (draw-pixel x y)
          (draw-pixel (- width x 1) y)
          (draw-pixel x (- height y 1))
          (draw-pixel (- width x 1) (- height y 1)))))))
