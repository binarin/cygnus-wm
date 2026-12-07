(in-package #:cygnus-wm)

;;; A minimal window manager speaking river-window-management-v1: each new
;;; window gets the output's size, is placed at the output's origin on top
;;; of the others, and the newest window has keyboard focus. Alt-t starts a
;;; terminal.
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

(defconstant +window-manager-version+ 7
  "The river_window_manager_v1 version this code is written against.")

(defconstant +xkb-bindings-version+ 3
  "The river_xkb_bindings_v1 version this code is written against.")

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

(defstruct output
  proxy
  (x 0)
  (y 0)
  (width 0)
  (height 0)
  (removed nil))

(defstruct window
  proxy
  node
  (app-id nil)
  (managed nil)
  (placed nil)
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
  (outputs '())
  ;; Oldest first.
  (windows '())
  (seats '())
  thread
  (stop-requested nil)
  ;; Internal real time after which to stop waiting for the finished event.
  (stop-deadline nil)
  (finished nil))

(defvar *session* nil
  "The session START made, or NIL.")

;;; Display file

(defun display-file-pathname
    (&optional (runtime-directory (uiop:getenv-absolute-directory "XDG_RUNTIME_DIR")))
  "Return the file scripts/nested-river writes the nested river's
WAYLAND_DISPLAY to: cygnus-wm/display in RUNTIME-DIRECTORY, by default
$XDG_RUNTIME_DIR."
  (unless runtime-directory
    (error "XDG_RUNTIME_DIR is not set to an absolute directory."))
  (uiop:subpathname runtime-directory "cygnus-wm/display"))

(defun read-display-file (&optional (pathname (display-file-pathname)))
  "Return the Wayland display name in PATHNAME's first line."
  (let ((name (and (probe-file pathname)
                   (string-trim '(#\Space #\Tab #\Newline #\Return)
                                (or (first (uiop:read-file-lines pathname)) "")))))
    (when (zerop (length name))
      (error "No Wayland display name in ~A; run scripts/nested-river first."
             (uiop:native-namestring pathname)))
    name))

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
      (river:river-node-v1.destroy (window-node window))
      (river:river-window-v1.destroy (window-proxy window))))
  (setf (session-windows session) (remove-if #'window-closed (session-windows session)))
  (dolist (output (session-outputs session))
    (when (output-removed output)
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

(defun manage (session)
  "Handle manage_start: give new windows the output's size, focus the
newest window and bind Alt-t on new seats."
  (forget-removed-objects session)
  (let ((output (current-output session)))
    (dolist (window (session-windows session))
      (unless (window-managed window)
        (log-message "managing a new window with app_id ~S" (window-app-id window))
        (river:river-window-v1.propose-dimensions
         (window-proxy window)
         (if output (output-width output) 0)
         (if output (output-height output) 0))
        (setf (window-managed window) t))))
  (let ((newest (car (last (session-windows session)))))
    (dolist (seat (session-seats session))
      (unless (seat-terminal-binding seat)
        (bind-terminal session seat))
      (unless (eq (seat-focused seat) newest)
        (if newest
            (river:river-seat-v1.focus-window (seat-proxy seat) (window-proxy newest))
            (river:river-seat-v1.clear-focus (seat-proxy seat)))
        (setf (seat-focused seat) newest)))))

(defun render (session)
  "Handle render_start: place new windows at the output's origin, on top."
  (let ((output (current-output session)))
    (dolist (window (session-windows session))
      (when (and (window-managed window) (not (window-placed window)))
        (river:river-node-v1.set-position (window-node window)
                                          (if output (output-x output) 0)
                                          (if output (output-y output) 0))
        (river:river-node-v1.place-top (window-node window))
        (setf (window-placed window) t)))))

;;; Connection and event loop

(defun display-fd (display)
  "Return the file descriptor of DISPLAY's socket. wayflan exports no
accessor for it."
  (slot-value (xyz.shunter.wayflan.client::%wl-display-socket display)
              'xyz.shunter.wayflan.wire::%fd))

(defun bind-globals (session)
  "Bind river_window_manager_v1 and river_xkb_bindings_v1 on SESSION's
display and hook the window manager's events."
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
      (setf (session-xkb-bindings session)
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
      (log-message "disconnected from ~A" (session-display-name session)))))

(defun running-p ()
  "Return true while START's event loop runs."
  (and *session* (sb-thread:thread-alive-p (session-thread *session*))))

(defun start (&key display)
  "Connect to river's Wayland DISPLAY, by default the name in the file
scripts/nested-river writes, bind the window manager globals and run the
event loop in a background thread. Return the display name."
  (when (running-p)
    (error "cygnus-wm is already running on ~A; call (cygnus-wm:stop) first."
           (session-display-name *session*)))
  (let* ((display-name (or display (read-display-file)))
         (session (make-session :display-name display-name
                                :display (wl:wl-display-connect display-name)))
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
    (log-message "managing windows on ~A" display-name)
    display-name))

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

(defun main ()
  "Manage windows on the display in $WAYLAND_DISPLAY until river finishes
with the window manager or the connection is lost. For use as river's
init or from a shell."
  (let ((display (uiop:getenv "WAYLAND_DISPLAY")))
    (unless (and display (plusp (length display)))
      (error "WAYLAND_DISPLAY is not set."))
    (start :display display)
    (sb-thread:join-thread (session-thread *session*) :default nil)))
