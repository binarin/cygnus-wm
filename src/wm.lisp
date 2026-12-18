(in-package #:cygnus-wm)

;;; A minimal window manager speaking river-window-management-v1: each
;;; window fills the output minus *GAP* on every edge, a new one is placed
;;; on top of the others, and the newest window has keyboard focus. Alt-t
;;; starts a terminal.
;;;
;;; The look: a river shell surface below all windows paints each output
;;; in *BACKGROUND-COLOR*, and a decoration above each window paints its
;;; corner masks and, on the focused window, the focus ring (see
;;; DECORATION-PIXELS). river can only clip windows to integer rectangles,
;;; so the rounded corners are faked by masks in the background colour;
;;; that is right only over a plain background with windows that do not
;;; overlap.
;;;
;;; The event loop runs in its own thread. Event hooks are closures that
;;; call the named functions below, so redefining one at the REPL takes
;;; effect on the next event.

(defvar *debug-on-error* nil
  "When true, an error in an event handler enters the debugger in the
event loop thread; its SKIP-HANDLER restart continues with the next
step. When NIL, the error and a backtrace are logged and the handler is
skipped. Either way a manage or render sequence is still finished,
though river may disconnect a window manager that sits in the debugger
too long.")

(defconstant +keysym-t+ #x74
  "The xkbcommon keysym XKB_KEY_t.")

(defparameter *terminal-modifiers* '(:mod1)
  "Modifiers of the terminal binding, as river_seat_v1.modifiers
keywords: Alt.")

(defparameter *terminal-command* '("foot")
  "The command the terminal binding runs.")

;;; Look. Colours are strings "#rrggbb" or lists (red green blue) of
;;; integers from 0 to 255. After a change at the REPL, call REDECORATE.

(defparameter *gap* 16
  "Pixels between a window's content and each edge of the output.")

(defparameter *focus-ring-width* 4
  "Width in pixels of the ring around the focused window.")

(defparameter *focus-ring-color* "#7fc8ff"
  "Colour of the ring around the focused window.")

(defparameter *corner-radius* 12
  "Corner radius in pixels of every window's content. The focus ring's
outer radius is this plus *FOCUS-RING-WIDTH*.")

(defparameter *background-color* "#00807F"
  "Colour of the outputs' background and of the corner masks.")

(defconstant +window-manager-version+ 7
  "The river_window_manager_v1 version this code is written against.")

(defconstant +xkb-bindings-version+ 3
  "The river_xkb_bindings_v1 version this code is written against.")

(defconstant +compositor-version+ 1
  "The wl_compositor version this code is written against.")

(defconstant +shm-version+ 1
  "The wl_shm version this code is written against.")

(defconstant +stop-timeout+ 5
  "Seconds to wait for river's finished event after the stop request.")

;;; Logging

(defun log-message (control &rest arguments)
  "Write a line prefixed with cygnus-wm to *STANDARD-OUTPUT*."
  (format *standard-output* "~&cygnus-wm: ~?~%" control arguments)
  (finish-output *standard-output*))

(defun call-with-handler-errors (context thunk)
  "Call THUNK, an event handler for CONTEXT. Unless *DEBUG-ON-ERROR*, log
an error it signals with a backtrace and return NIL."
  (with-simple-restart (skip-handler "Skip the rest of the ~A handler." context)
    (handler-bind ((error (lambda (condition)
                            (unless *debug-on-error*
                              (log-message "error in the ~A handler: ~A" context condition)
                              (uiop:print-condition-backtrace
                               condition :stream *standard-output* :count 40)
                              (invoke-restart 'skip-handler)))))
      (funcall thunk))))

(defmacro with-handler-errors ((context) &body body)
  "Run BODY as an event handler for CONTEXT; see CALL-WITH-HANDLER-ERRORS."
  `(call-with-handler-errors ,context (lambda () ,@body)))

;;; State

(defstruct shm-buffer
  "A wl_buffer in its own memfd, mapped at SAP. BUSY from the commit that
attaches it until river releases it."
  proxy
  fd
  sap
  size
  width
  height
  (busy nil))

(defstruct canvas
  "A wl_surface that cygnus-wm paints from shm-buffers."
  surface
  ;; The buffer being painted and those river still holds.
  (buffers '())
  ;; The size of the last buffer painted.
  (width 0)
  (height 0)
  ;; What was last painted, or NIL to paint again.
  (painted nil))

(defstruct (decoration (:include canvas))
  "A window's river_decoration_v1 above it."
  proxy)

(defstruct (background (:include canvas))
  "An output's river_shell_surface_v1, below all windows."
  proxy
  node)

(defstruct output
  proxy
  (x 0)
  (y 0)
  (width 0)
  (height 0)
  (background nil)
  (removed nil))

(defstruct window
  proxy
  node
  (app-id nil)
  ;; From the last dimensions event; 0 before the first.
  (width 0)
  (height 0)
  (decoration nil)
  (managed nil)
  ;; The last proposed (width height), and the last (x y) the node was
  ;; set to; NIL before the first.
  (proposed nil)
  (position nil)
  (closed nil))

(defstruct seat
  proxy
  (terminal-binding nil)
  (focused nil)
  (removed nil))

(defstruct session
  display
  display-name
  window-manager
  xkb-bindings
  compositor
  shm
  (outputs '())
  ;; Oldest first.
  (windows '())
  (seats '())
  thread
  (stop-requested nil)
  ;; Internal real time after which to stop waiting for the finished event.
  (stop-deadline nil)
  ;; Set by REDECORATE in another thread; the event loop clears it.
  (redecorate-requested nil)
  ;; Whether the next render sequence repaints every canvas.
  (repaint-all nil)
  (finished nil))

(defvar *session* nil
  "The session START made, or NIL.")

;;; Event handlers

(defun spawn-terminal (session)
  "Run *TERMINAL-COMMAND* as a client of SESSION's river."
  (log-message "starting ~{~A~^ ~}" *terminal-command*)
  (uiop:launch-program
   (list* "env" (format nil "WAYLAND_DISPLAY=~A" (session-display-name session))
          *terminal-command*)))

(defun handle-output-event (session output event &rest arguments)
  (declare (ignore session))
  (case event
    (:position (destructuring-bind (x y) arguments
                 (setf (output-x output) x
                       (output-y output) y)))
    (:dimensions (destructuring-bind (width height) arguments
                   (setf (output-width output) width
                         (output-height output) height)))
    (:removed (setf (output-removed output) t))))

(defun handle-window-event (session window event &rest arguments)
  (declare (ignore session))
  (case event
    (:app-id (setf (window-app-id window) (first arguments)))
    (:dimensions (destructuring-bind (width height) arguments
                   (setf (window-width window) width
                         (window-height window) height)))
    (:closed (setf (window-closed window) t))))

(defun handle-seat-event (session seat event &rest arguments)
  (declare (ignore session arguments))
  (case event
    (:removed (setf (seat-removed seat) t))))

(defun handle-terminal-binding-event (session event &rest arguments)
  (declare (ignore arguments))
  (case event
    (:pressed (spawn-terminal session))))

(defun add-hook (proxy context function &rest leading-arguments)
  "Make PROXY's events call the function named FUNCTION with
LEADING-ARGUMENTS, the event name and its arguments, as a handler for
CONTEXT."
  (push (lambda (&rest event)
          (with-handler-errors (context)
            (apply function (append leading-arguments event))))
        (wl:wl-proxy-hooks proxy)))

(defun handle-window-manager-event (session event &rest arguments)
  (case event
    (:window
     (let* ((proxy (first arguments))
            (window (make-window :proxy proxy
                                 :node (river:river-window-v1.get-node proxy))))
       (add-hook proxy "river_window_v1" 'handle-window-event session window)
       (setf (session-windows session)
             (append (session-windows session) (list window)))))
    (:output
     (let* ((proxy (first arguments))
            (output (make-output :proxy proxy)))
       (add-hook proxy "river_output_v1" 'handle-output-event session output)
       (setf (session-outputs session)
             (append (session-outputs session) (list output)))))
    (:seat
     (let* ((proxy (first arguments))
            (seat (make-seat :proxy proxy)))
       (add-hook proxy "river_seat_v1" 'handle-seat-event session seat)
       (setf (session-seats session)
             (append (session-seats session) (list seat)))))
    (:unavailable
     (log-message "window management is unavailable; is another window manager running?")
     (setf (session-finished session) t))
    (:finished
     (river:river-window-manager-v1.destroy (session-window-manager session))
     (setf (session-finished session) t))))

(defun window-manager-hook (session)
  "Return the hook for SESSION's river_window_manager_v1. It finishes
every manage and render sequence, whatever MANAGE and RENDER do."
  (lambda (event &rest arguments)
    (let ((window-manager (session-window-manager session)))
      (case event
        (:manage-start
         (with-handler-errors ("manage") (manage session))
         (river:river-window-manager-v1.manage-finish window-manager))
        (:render-start
         (with-handler-errors ("render") (render session))
         (river:river-window-manager-v1.render-finish window-manager))
        (t
         (with-handler-errors ("river_window_manager_v1")
           (apply 'handle-window-manager-event session event arguments)))))))

;;; Shared-memory buffers and canvases

(defun memfd-create (name)
  "Return a new close-on-exec memfd named NAME."
  (let ((fd (sb-alien:alien-funcall
             (sb-alien:extern-alien "memfd_create"
                                    (function sb-alien:int sb-alien:c-string
                                              sb-alien:unsigned-int))
             name
             1)))                       ; MFD_CLOEXEC
    (when (minusp fd)
      (sb-posix:syscall-error 'memfd-create))
    fd))

(defun make-shm-buffer* (session width height)
  "Return a new WIDTH x HEIGHT ARGB8888 shm-buffer, zeroed, from SESSION's
wl_shm. Its pool is destroyed at once; river keeps the memory while the
buffer exists."
  (let* ((size (* 4 width height))
         (fd (memfd-create "cygnus-wm"))
         (sap nil)
         (buffer nil))
    (unwind-protect
         (progn
           (sb-posix:ftruncate fd size)
           (setf sap (sb-posix:mmap nil size (logior sb-posix:prot-read sb-posix:prot-write)
                                    sb-posix:map-shared fd 0))
           (let* ((pool (wl:wl-shm.create-pool (session-shm session) fd size))
                  (proxy (wl:wl-shm-pool.create-buffer pool 0 width height (* 4 width)
                                                       :argb8888)))
             (wl:wl-shm-pool.destroy pool)
             (setf buffer (make-shm-buffer :proxy proxy :fd fd :sap sap :size size
                                           :width width :height height))))
      (unless buffer
        (when sap (sb-posix:munmap sap size))
        (sb-posix:close fd)))
    buffer))

(defun free-shm-buffer-memory (buffer)
  "Unmap BUFFER's memory and close its memfd."
  (when (shm-buffer-sap buffer)
    (sb-posix:munmap (shm-buffer-sap buffer) (shm-buffer-size buffer))
    (sb-posix:close (shm-buffer-fd buffer))
    (setf (shm-buffer-sap buffer) nil
          (shm-buffer-fd buffer) nil)))

(defun destroy-shm-buffer (buffer)
  "Destroy BUFFER's wl_buffer and free its memory."
  (wl:wl-buffer.destroy (shm-buffer-proxy buffer))
  (free-shm-buffer-memory buffer))

(defun handle-buffer-event (canvas buffer event &rest arguments)
  (declare (ignore arguments))
  (case event
    (:release
     (setf (shm-buffer-busy buffer) nil)
     ;; Keep released buffers of the canvas's size for the next paint.
     (unless (and (= (shm-buffer-width buffer) (canvas-width canvas))
                  (= (shm-buffer-height buffer) (canvas-height canvas)))
       (destroy-shm-buffer buffer)
       (setf (canvas-buffers canvas) (remove buffer (canvas-buffers canvas)))))))

(defun idle-canvas-buffer (session canvas width height)
  "Return a WIDTH x HEIGHT buffer of CANVAS that river does not hold,
making one if needed, after destroying the idle buffers of other sizes."
  (setf (canvas-buffers canvas)
        (remove-if (lambda (buffer)
                     (when (and (not (shm-buffer-busy buffer))
                                (or (/= (shm-buffer-width buffer) width)
                                    (/= (shm-buffer-height buffer) height)))
                       (destroy-shm-buffer buffer)
                       t))
                   (canvas-buffers canvas)))
  (or (find-if (lambda (buffer)
                 (and (not (shm-buffer-busy buffer))
                      (= (shm-buffer-width buffer) width)
                      (= (shm-buffer-height buffer) height)))
               (canvas-buffers canvas))
      (let ((buffer (make-shm-buffer* session width height)))
        (add-hook (shm-buffer-proxy buffer) "wl_buffer" 'handle-buffer-event canvas buffer)
        (push buffer (canvas-buffers canvas))
        buffer)))

(defun copy-pixels (pixels sap)
  "Copy the pixel-vector PIXELS to the memory at SAP."
  (declare (type pixel-vector pixels)
           (type sb-sys:system-area-pointer sap)
           (optimize speed))
  (dotimes (i (length pixels))
    (setf (sb-sys:sap-ref-32 sap (* 4 i)) (aref pixels i))))

(defun fill-pixels (sap count pixel)
  "Set COUNT pixels at SAP to PIXEL."
  (declare (type sb-sys:system-area-pointer sap)
           (type (integer 0 #.(floor most-positive-fixnum 4)) count)
           (type pixel pixel)
           (optimize speed))
  (dotimes (i count)
    (setf (sb-sys:sap-ref-32 sap (* 4 i)) pixel)))

(defun paint-canvas (session canvas width height draw before-commit)
  "Call DRAW with the system area pointer of an idle WIDTH x HEIGHT buffer
of CANVAS, then BEFORE-COMMIT, which makes the role's rendering requests
and ends with its sync_next_commit, then attach the buffer to CANVAS's
surface, damage it and commit, in that order, so that river applies the
new buffer with the next render_finish."
  (let ((buffer (idle-canvas-buffer session canvas width height))
        (surface (canvas-surface canvas)))
    (funcall draw (shm-buffer-sap buffer))
    (setf (canvas-width canvas) width
          (canvas-height canvas) height)
    (funcall before-commit)
    (wl:wl-surface.attach surface (shm-buffer-proxy buffer) 0 0)
    (wl:wl-surface.damage surface 0 0 width height)
    (wl:wl-surface.commit surface)
    (setf (shm-buffer-busy buffer) t)))

(defun destroy-canvas-surface (canvas)
  "Destroy CANVAS's surface, after its role object, and its buffers,
including those river still holds."
  (wl:wl-surface.destroy (canvas-surface canvas))
  (mapc #'destroy-shm-buffer (canvas-buffers canvas))
  (setf (canvas-buffers canvas) '()))

(defun destroy-decoration (window)
  "Destroy WINDOW's decoration, if any."
  (let ((decoration (window-decoration window)))
    (when decoration
      (river:river-decoration-v1.destroy (decoration-proxy decoration))
      (destroy-canvas-surface decoration)
      (setf (window-decoration window) nil))))

(defun destroy-background (output)
  "Destroy OUTPUT's background, if any."
  (let ((background (output-background output)))
    (when background
      (river:river-node-v1.destroy (background-node background))
      (river:river-shell-surface-v1.destroy (background-proxy background))
      (destroy-canvas-surface background)
      (setf (output-background output) nil))))

(defun free-session-memory (session)
  "Free the memory of SESSION's buffers after the display is disconnected."
  (flet ((free (canvas)
           (when canvas
             (mapc #'free-shm-buffer-memory (canvas-buffers canvas))
             (setf (canvas-buffers canvas) '()))))
    (dolist (window (session-windows session))
      (free (window-decoration window)))
    (dolist (output (session-outputs session))
      (free (output-background output)))))

;;; Manage and render sequences

(defun current-output (session)
  "Return the first output of SESSION that is not removed, or NIL."
  (find-if-not #'output-removed (session-outputs session)))

(defun forget-removed-objects (session)
  "Destroy and forget the closed windows and the removed outputs and seats."
  (dolist (window (session-windows session))
    (when (window-closed window)
      (dolist (seat (session-seats session))
        (when (eq (seat-focused seat) window)
          (setf (seat-focused seat) nil)))
      (destroy-decoration window)
      (river:river-node-v1.destroy (window-node window))
      (river:river-window-v1.destroy (window-proxy window))))
  (setf (session-windows session) (remove-if #'window-closed (session-windows session)))
  (dolist (output (session-outputs session))
    (when (output-removed output)
      (destroy-background output)
      (river:river-output-v1.destroy (output-proxy output))))
  (setf (session-outputs session) (remove-if #'output-removed (session-outputs session)))
  (dolist (seat (session-seats session))
    (when (seat-removed seat)
      (when (seat-terminal-binding seat)
        (river:river-xkb-binding-v1.destroy (seat-terminal-binding seat)))
      (river:river-seat-v1.destroy (seat-proxy seat))))
  (setf (session-seats session) (remove-if #'seat-removed (session-seats session))))

(defun bind-terminal (session seat)
  "Create and enable SEAT's binding of Alt-t to SPAWN-TERMINAL."
  (let ((binding (river:river-xkb-bindings-v1.get-xkb-binding
                  (session-xkb-bindings session) (seat-proxy seat)
                  +keysym-t+ *terminal-modifiers*)))
    (add-hook binding "river_xkb_binding_v1" 'handle-terminal-binding-event session)
    (river:river-xkb-binding-v1.enable binding)
    (log-message "Alt-t starts ~{~A~^ ~}" *terminal-command*)
    (setf (seat-terminal-binding seat) binding)))

(defun window-target-dimensions (output)
  "Return the (width height) a window should have on OUTPUT, or on no
output if it is NIL."
  (if output
      (list (max 0 (- (output-width output) (* 2 *gap*)))
            (max 0 (- (output-height output) (* 2 *gap*))))
      (list 0 0)))

(defun window-target-position (output)
  "Return the (x y) of a window's content on OUTPUT, or on no output if it
is NIL."
  (list (+ (if output (output-x output) 0) *gap*)
        (+ (if output (output-y output) 0) *gap*)))

(defun manage (session)
  "Handle manage_start: ask new windows to use server-side decorations,
ask every window whose target dimensions changed since the last proposal,
such as after a change of *GAP* or of the output, to fill the output minus
*GAP* on each edge, focus the newest window and bind Alt-t on new seats."
  (forget-removed-objects session)
  (let* ((output (current-output session))
         (dimensions (window-target-dimensions output)))
    (dolist (window (session-windows session))
      (unless (window-managed window)
        (log-message "managing a new window with app_id ~S" (window-app-id window))
        (river:river-window-v1.use-ssd (window-proxy window))
        (setf (window-managed window) t))
      ;; Only on a change: a client may choose other dimensions than
      ;; proposed, and proposing the same again would fight it.
      (unless (equal dimensions (window-proposed window))
        (apply #'river:river-window-v1.propose-dimensions (window-proxy window) dimensions)
        (setf (window-proposed window) dimensions))))
  (let ((newest (car (last (session-windows session)))))
    (dolist (seat (session-seats session))
      (unless (seat-terminal-binding seat)
        (bind-terminal session seat))
      (unless (eq (seat-focused seat) newest)
        (if newest
            (river:river-seat-v1.focus-window (seat-proxy seat) (window-proxy newest))
            (river:river-seat-v1.clear-focus (seat-proxy seat)))
        (setf (seat-focused seat) newest)))))

(defun window-focused-p (session window)
  "Return true if a seat of SESSION focuses WINDOW."
  (find window (session-seats session) :key #'seat-focused))

(defun update-background (session output)
  "Make OUTPUT's background if it has none and paint it, positioned on
OUTPUT and below every window, unless it is painted already."
  (let ((background (output-background output))
        (x (output-x output))
        (y (output-y output))
        (width (output-width output))
        (height (output-height output)))
    (when (and (plusp width) (plusp height))
      (unless background
        (let* ((surface (wl:wl-compositor.create-surface (session-compositor session)))
               (proxy (river:river-window-manager-v1.get-shell-surface
                       (session-window-manager session) surface)))
          (setf background (make-background :surface surface :proxy proxy
                                            :node (river:river-shell-surface-v1.get-node proxy))
                (output-background output) background)))
      (let* ((pixel (opaque-pixel *background-color*))
             (look (list x y width height pixel)))
        (unless (equal look (background-painted background))
          (let ((node (background-node background)))
            (paint-canvas session background width height
                          (lambda (sap) (fill-pixels sap (* width height) pixel))
                          (lambda ()
                            (river:river-node-v1.set-position node x y)
                            (river:river-node-v1.place-bottom node)
                            (river:river-shell-surface-v1.sync-next-commit
                             (background-proxy background)))))
          (setf (background-painted background) look)
          (log-message "painted the background of the ~Dx~D output at ~D,~D"
                       width height x y))))))

(defun update-decoration (session window)
  "Make WINDOW's decoration if it has none and paint it for WINDOW's
dimensions and focus, unless it is painted already."
  (let ((decoration (window-decoration window))
        (ring-width *focus-ring-width*))
    (unless decoration
      (let ((surface (wl:wl-compositor.create-surface (session-compositor session))))
        (setf decoration (make-decoration
                          :surface surface
                          :proxy (river:river-window-v1.get-decoration-above
                                  (window-proxy window) surface))
              (window-decoration window) decoration)))
    (let* ((width (+ (window-width window) (* 2 ring-width)))
           (height (+ (window-height window) (* 2 ring-width)))
           (focused (and (window-focused-p session window) t))
           (look (list width height focused ring-width *corner-radius*
                       (opaque-pixel *focus-ring-color*)
                       (opaque-pixel *background-color*))))
      (unless (equal look (decoration-painted decoration))
        (let ((pixels (decoration-pixels width height
                                         :ring-width ring-width
                                         :radius *corner-radius*
                                         :ring-color *focus-ring-color*
                                         :background-color *background-color*
                                         :focused focused))
              (proxy (decoration-proxy decoration))
              (first-paint (zerop (decoration-width decoration))))
          (paint-canvas session decoration width height
                        (lambda (sap) (copy-pixels pixels sap))
                        (lambda ()
                          (river:river-decoration-v1.set-offset proxy (- ring-width) (- ring-width))
                          (river:river-decoration-v1.sync-next-commit proxy)))
          (when first-paint
            (log-message "painted the first decoration of the window with app_id ~S"
                         (window-app-id window))))
        (setf (decoration-painted decoration) look)))))

(defun render (session)
  "Handle render_start: paint the backgrounds, move windows *GAP* from the
output's corner where they are not yet, placing new ones on top, and paint
the decorations of windows whose dimensions, focus or look changed, or all
of them after REDECORATE."
  (when (session-repaint-all session)
    (dolist (output (session-outputs session))
      (when (output-background output)
        (setf (background-painted (output-background output)) nil)))
    (dolist (window (session-windows session))
      (when (window-decoration window)
        (setf (decoration-painted (window-decoration window)) nil)))
    (setf (session-repaint-all session) nil))
  (dolist (output (session-outputs session))
    (unless (output-removed output)
      (update-background session output)))
  (let ((position (window-target-position (current-output session))))
    (dolist (window (session-windows session))
      (when (and (window-managed window)
                 (not (equal position (window-position window))))
        (apply #'river:river-node-v1.set-position (window-node window) position)
        (unless (window-position window)
          (river:river-node-v1.place-top (window-node window)))
        (setf (window-position window) position))))
  (dolist (window (session-windows session))
    (when (and (plusp (window-width window))
               (not (window-closed window)))
      (update-decoration session window))))

;;; Connection and event loop

(defun display-fd (display)
  "Return the file descriptor of DISPLAY's socket. wayflan exports no
accessor for it."
  (slot-value (xyz.shunter.wayflan.client::%wl-display-socket display)
              'xyz.shunter.wayflan.wire::%fd))

(defun bind-globals (session)
  "Bind river_window_manager_v1, river_xkb_bindings_v1, wl_compositor and
wl_shm on SESSION's display and hook the window manager's events."
  (let* ((display (session-display session))
         (registry (wl:wl-display.get-registry display))
         (globals '()))
    (push (lambda (event &rest arguments)
            (when (eq event :global)
              (destructuring-bind (name interface version) arguments
                (push (list interface name version) globals))))
          (wl:wl-proxy-hooks registry))
    (wl:wl-display-roundtrip display)
    (flet ((bind (interface class supported-version)
             (destructuring-bind (&optional name version)
                 (rest (assoc interface globals :test #'string=))
               (unless name
                 (error "The compositor at ~A does not offer ~A; is it river?"
                        (session-display-name session) interface))
               (wl:wl-registry.bind registry name (find-class class)
                                    (min version supported-version)))))
      (setf (session-compositor session)
            (bind "wl_compositor" 'wl:wl-compositor +compositor-version+)
            (session-shm session)
            (bind "wl_shm" 'wl:wl-shm +shm-version+)
            (session-xkb-bindings session)
            (bind "river_xkb_bindings_v1" 'river:river-xkb-bindings-v1
                  +xkb-bindings-version+)
            (session-window-manager session)
            (bind "river_window_manager_v1" 'river:river-window-manager-v1
                  +window-manager-version+)))
    (push (window-manager-hook session)
          (wl:wl-proxy-hooks (session-window-manager session)))))

(defun request-stop-if-asked (session)
  "Send the stop request once STOP has asked for it."
  (when (and (session-stop-requested session)
             (not (session-stop-deadline session)))
    (river:river-window-manager-v1.stop (session-window-manager session))
    (setf (session-stop-deadline session)
          (+ (get-internal-real-time)
             (* +stop-timeout+ internal-time-units-per-second)))))

(defun request-redecorate-if-asked (session)
  "Ask river for a manage sequence once REDECORATE has asked for one, and
make the render sequence after it repaint everything."
  (when (and (not (session-stop-requested session))
             (sb-ext:compare-and-swap (session-redecorate-requested session) t nil))
    (setf (session-repaint-all session) t)
    (river:river-window-manager-v1.manage-dirty (session-window-manager session))))

(defun run-event-loop (session)
  "Dispatch SESSION's events until river finishes with the window manager
or the connection is lost, then disconnect."
  (let ((display (session-display session)))
    (unwind-protect
         (handler-case
             (loop
               (request-stop-if-asked session)
               (when (session-finished session)
                 (return))
               (request-redecorate-if-asked session)
               (when (and (session-stop-deadline session)
                          (> (get-internal-real-time) (session-stop-deadline session)))
                 (log-message "no finished event ~D s after stop; disconnecting" +stop-timeout+)
                 (return))
               (cond ((wl:wl-display-listen display)
                      (wl:wl-display-dispatch-event display))
                     ;; Readable but nothing to read: the peer closed the socket.
                     ((sb-sys:wait-until-fd-usable (display-fd display) :input 0.1)
                      (unless (wl:wl-display-listen display)
                        (log-message "river closed the connection")
                        (return)))))
           (wl:wl-error (condition)
             (log-message "Wayland error: ~A" condition)))
      (wl:wl-display-disconnect display)
      (free-session-memory session)
      (log-message "disconnected from ~A" (session-display-name session)))))

(defun running-p ()
  "Return true while START's event loop runs."
  (and *session* (sb-thread:thread-alive-p (session-thread *session*))))

(defun start (&key (display (uiop:getenv "WAYLAND_DISPLAY")))
  "Connect to river's Wayland DISPLAY, by default $WAYLAND_DISPLAY (in
the SBCL that scripts/nested-river runs, the nested river's), bind the
window manager globals and run the event loop in a background thread.
Return the display name."
  (when (running-p)
    (error "cygnus-wm is already running on ~A; call (cygnus-wm:stop) first."
           (session-display-name *session*)))
  (unless (and display (plusp (length display)))
    (error "No Wayland display: WAYLAND_DISPLAY is not set; pass :display."))
  (let* ((session (make-session :display-name display
                                :display (wl:wl-display-connect display)))
         (output *standard-output*))
    (handler-bind ((error (lambda (condition)
                            (declare (ignore condition))
                            (wl:wl-display-disconnect (session-display session)))))
      (bind-globals session))
    (setf (session-thread session)
          (sb-thread:make-thread (lambda ()
                                   (let ((*standard-output* output))
                                     (run-event-loop session)))
                                 :name "cygnus-wm event loop")
          *session* session)
    (log-message "managing windows on ~A" display)
    display))

(defun stop ()
  "Ask river to stop sending window management events, wait for the event
loop to finish and disconnect. Return true if cygnus-wm was running."
  (let ((session *session*))
    (when (and session (sb-thread:thread-alive-p (session-thread session)))
      (setf (session-stop-requested session) t)
      (sb-thread:join-thread (session-thread session)
                             :default nil :timeout (+ 1 +stop-timeout+))
      (when (sb-thread:thread-alive-p (session-thread session))
        (log-message "the event loop thread did not finish; is it in the debugger?"))
      (setf *session* nil)
      t)))

(defun redecorate ()
  "Apply the current settings, such as *FOCUS-RING-COLOR* and *GAP*, to
every window and background through a manage and a render sequence: resize
and move the windows if *GAP* changed, and repaint everything.
Return true if cygnus-wm is running."
  (when (running-p)
    (setf (session-redecorate-requested *session*) t)
    t))

(defun main ()
  "Manage windows on the display in $WAYLAND_DISPLAY until river finishes
with the window manager or the connection is lost. For use as river's
init or from a shell."
  (start)
  (sb-thread:join-thread (session-thread *session*) :default nil))
