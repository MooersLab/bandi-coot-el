;;; bandi-coot.el --- Send Emacs Lisp forms to Coot as Scheme  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Blaine Mooers

;; Author: Blaine Mooers <blaine-mooers@ou.edu>
;; Maintainer: Blaine Mooers <blaine-mooers@ou.edu>
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: tools, languages, processes

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; bandi-coot lets you drive the molecular model-building program Coot
;; (the Bandicoot fork) from Emacs by writing Coot commands as Emacs
;; Lisp forms:
;;
;;     (bandi-coot (set-rotation-centre 12.0 4.5 -3.2))
;;     (bandi-coot (molecule-name 0))          ; => "model.pdb"
;;
;; Each form is translated into Scheme and sent to the bridge that the
;; bandicoot_ai extension runs inside Bandicoot.  Bandicoot is built
;; without Guile, so the bridge evaluates the Scheme with a small
;; interpreter that maps every procedure onto the matching Python
;; function of the Coot API.  The value comes back to Emacs as Lisp data.
;;
;; Think of it as a pneumatic tube between two buildings: Emacs rolls
;; the form up as Scheme, the tube (a local HTTP connection) carries
;; it, and Bandicoot unrolls it and does the work.
;;
;; Start Bandicoot with `M-x bandi-coot-start' (or run bcoot-ai in a
;; terminal), turn on `bandi-coot-mode' in a buffer of forms, and use
;; the keys under the prefix `C-c ;'.  The Info manual (C-h i m Bandi-coot)
;; and README.md have the details.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'pcase)
(require 'subr-x)
(require 'url)
(require 'url-http)

(defvar url-http-end-of-headers)
(defvar url-http-response-status)

(defgroup bandi-coot nil
  "Send Emacs Lisp forms to Coot as Scheme."
  :group 'tools
  :prefix "bandi-coot-")

(defcustom bandi-coot-bridge-file
  (expand-file-name "~/.bandicoot-ai/bridge.json")
  "File in which Bandicoot records the port and token of its bridge."
  :type 'file)

(defcustom bandi-coot-program
  (let ((local (expand-file-name "~/software/bandicoot-0.3.1.2/bin/bcoot-ai")))
    (if (file-executable-p local) local "bcoot-ai"))
  "Program that starts Bandicoot with the bridge switched on."
  :type 'string)

(defcustom bandi-coot-program-arguments '("--no-browser")
  "Arguments passed to `bandi-coot-program' by `bandi-coot-start'."
  :type '(repeat string))

(defcustom bandi-coot-timeout 600
  "Seconds to wait for Bandicoot to finish a command."
  :type 'integer)

(defcustom bandi-coot-keymap-prefix "C-c ;"
  "Prefix key for the commands of `bandi-coot-mode'.
Set this before the package is loaded."
  :type 'string)

(defcustom bandi-coot-log-buffer "*bandi-coot*"
  "Name of the buffer that records what was sent and what came back."
  :type 'string)

(define-error 'bandi-coot-error "Bandi-coot error")
(define-error 'bandi-coot-translation-error
  "Cannot translate to Scheme" 'bandi-coot-error)
(define-error 'bandi-coot-connection-error
  "Cannot reach Bandicoot" 'bandi-coot-error)
(define-error 'bandi-coot-eval-error
  "Bandicoot reported an error" 'bandi-coot-error)

;;;; Translation from Emacs Lisp to Scheme

(defconst bandi-coot-function-names
  '((progn . "begin") (mapcar . "map") (mapc . "for-each")
    (concat . "string-append") (equal . "equal?") (eq . "eq?")
    (eql . "eqv?") (string= . "string=?") (string-equal . "string=?")
    (null . "null?") (numberp . "number?") (integerp . "integer?")
    (stringp . "string?") (listp . "list?") (consp . "pair?")
    (symbolp . "symbol?") (functionp . "procedure?") (zerop . "zero?")
    (cl-evenp . "even?") (cl-oddp . "odd?")
    (cl-plusp . "positive?") (cl-minusp . "negative?")
    (number-to-string . "number->string")
    (string-to-number . "string->number")
    (symbol-name . "symbol->string") (intern . "string->symbol")
    (mod . "modulo") (% . "remainder") (float . "exact->inexact")
    (upcase . "string-upcase") (downcase . "string-downcase")
    (seq-filter . "filter") (cl-remove-if-not . "filter")
    (princ . "display") (print . "display") (terpri . "newline")
    (cl-first . "car") (cl-second . "cadr") (cl-third . "caddr")
    (cl-rest . "cdr"))
  "Emacs Lisp function names and the Scheme procedures that replace them.
A name that is not listed is passed through unchanged, which is what
you want for the Coot commands themselves.")

(defun bandi-coot--fail (format-string &rest args)
  "Signal a translation error built from FORMAT-STRING and ARGS."
  (signal 'bandi-coot-translation-error
          (list (apply #'format format-string args))))

(defun bandi-coot--symbol (symbol)
  "Return the Scheme name for the function SYMBOL."
  (or (cdr (assq symbol bandi-coot-function-names))
      (symbol-name symbol)))

(defun bandi-coot--number (number)
  "Return the Scheme text for NUMBER."
  (cond ((integerp number) (number-to-string number))
        ((isnan number) (bandi-coot--fail "NaN has no Scheme form here"))
        ((= number 1.0e+INF) "1e308")
        ((= number -1.0e+INF) "-1e308")
        (t (number-to-string number))))

(defun bandi-coot--string (string)
  "Return the Scheme text for STRING."
  (let ((print-escape-newlines nil))
    (prin1-to-string (substring-no-properties string))))

(defun bandi-coot--datum (datum)
  "Return the Scheme text for the quoted DATUM."
  (cond ((null datum) "()")
        ((eq datum t) "#t")
        ((symbolp datum) (symbol-name datum))
        ((numberp datum) (bandi-coot--number datum))
        ((stringp datum) (bandi-coot--string datum))
        ((vectorp datum)
         (bandi-coot--datum (append datum nil)))
        ((consp datum)
         (let ((parts nil) (tail datum))
           (while (consp tail)
             (push (bandi-coot--datum (car tail)) parts)
             (setq tail (cdr tail)))
           (when tail
             (push "." parts)
             (push (bandi-coot--datum tail) parts))
           (concat "(" (string-join (nreverse parts) " ") ")")))
        (t (bandi-coot--fail "No Scheme form for %S" datum))))

(defun bandi-coot--backquote (datum)
  "Return Scheme code that builds the backquoted DATUM."
  (cond ((and (consp datum) (eq (car datum) '\,))
         (bandi-coot--translate (cadr datum)))
        ((and (consp datum) (proper-list-p datum))
         (if (cl-some (lambda (x) (and (consp x) (eq (car x) '\,@))) datum)
             (format "(append %s)"
                     (mapconcat
                      (lambda (x)
                        (if (and (consp x) (eq (car x) '\,@))
                            (bandi-coot--translate (cadr x))
                          (format "(list %s)" (bandi-coot--backquote x))))
                      datum " "))
           (format "(list %s)"
                   (mapconcat #'bandi-coot--backquote datum " "))))
        (t (concat "'" (bandi-coot--datum datum)))))

(defun bandi-coot--body (forms)
  "Translate FORMS and join them with spaces."
  (mapconcat #'bandi-coot--translate forms " "))

(defun bandi-coot--call (head args)
  "Return a Scheme call of the text HEAD on the translated forms ARGS."
  (if args
      (format "(%s %s)" head (bandi-coot--body args))
    (format "(%s)" head)))

(defun bandi-coot--one (forms)
  "Translate FORMS into a single Scheme expression."
  (cond ((null forms) "#f")
        ((null (cdr forms)) (bandi-coot--translate (car forms)))
        (t (format "(begin %s)" (bandi-coot--body forms)))))

(defun bandi-coot--arglist (args)
  "Return the Scheme parameter list for the Emacs Lisp ARGS."
  (let ((parts nil))
    (while args
      (pcase (car args)
        ('&rest
         (push "." parts)
         (push (symbol-name (cadr args)) parts)
         (setq args nil))
        ('&optional
         (bandi-coot--fail "&optional has no Scheme form; use &rest"))
        (arg (push (symbol-name arg) parts)
             (setq args (cdr args)))))
    (concat "(" (string-join (nreverse parts) " ") ")")))

(defun bandi-coot--bindings (bindings)
  "Return the Scheme text for the let BINDINGS."
  (concat "("
          (mapconcat
           (lambda (binding)
             (if (consp binding)
                 (format "(%s %s)" (car binding)
                         (bandi-coot--translate (cadr binding)))
               (format "(%s #f)" binding)))
           bindings " ")
          ")"))

(defun bandi-coot--format-string (string)
  "Convert the `format' control STRING to a Scheme format string."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "%[-+ #0-9.]*\\([a-zA-Z%]\\)"
     (lambda (match)
       (pcase (aref match (1- (length match)))
         (?% "%")
         (?S "~s")
         (_ "~a")))
     (replace-regexp-in-string "~" "~~" string t t)
     t t)))

(defun bandi-coot--format (control args)
  "Return a Scheme format call for CONTROL and ARGS."
  (unless (stringp control)
    (bandi-coot--fail "The format string must be a literal string"))
  (bandi-coot--call
   (concat "format #f "
           (bandi-coot--string (bandi-coot--format-string control)))
   args))

(defun bandi-coot--strip-defun-body (body)
  "Drop a docstring and an `interactive' form from the defun BODY."
  (when (and (stringp (car body)) (cdr body))
    (setq body (cdr body)))
  (when (eq (car-safe (car body)) 'interactive)
    (setq body (cdr body)))
  (or body '(nil)))

(defun bandi-coot--translate (form)
  "Return the Scheme text for the Emacs Lisp FORM."
  (pcase form
    ('nil "#f")
    ('t "#t")
    ((pred keywordp) (concat "'" (substring (symbol-name form) 1)))
    ((pred symbolp) (symbol-name form))
    ((pred numberp) (bandi-coot--number form))
    ((pred stringp) (bandi-coot--string form))
    ((pred vectorp)
     (format "(list %s)" (bandi-coot--body (append form nil))))
    (`(quote ,datum) (concat "'" (bandi-coot--datum datum)))
    (`(function ,fn)
     (if (symbolp fn) (bandi-coot--symbol fn) (bandi-coot--translate fn)))
    (`(,'\` ,datum) (bandi-coot--backquote datum))
    (`(,(or '\, '\,@) . ,_)
     (bandi-coot--fail "Unquote outside a backquote: %S" form))
    (`(setq . ,pairs)
     (when (cl-oddp (length pairs))
       (bandi-coot--fail "setq needs pairs: %S" form))
     (let ((sets (cl-loop for (name value) on pairs by #'cddr
                          collect (format "(set! %s %s)" name
                                          (bandi-coot--translate value)))))
       (if (cdr sets)
           (format "(begin %s)" (string-join sets " "))
         (car sets))))
    (`(,(or 'defvar 'defconst 'defvar-local) ,name . ,rest)
     (format "(define %s %s)" name (bandi-coot--translate (car rest))))
    (`(defun ,name ,args . ,body)
     (format "(define %s %s)"
             (concat "(" (symbol-name name)
                     (let ((params (substring (bandi-coot--arglist args)
                                              1 -1)))
                       (if (string-empty-p params) "" (concat " " params)))
                     ")")
             (bandi-coot--body (bandi-coot--strip-defun-body body))))
    (`(lambda ,args . ,body)
     (format "(lambda %s %s)" (bandi-coot--arglist args)
             (bandi-coot--body (or body '(nil)))))
    (`(,(and (or 'let 'let*) head) ,bindings . ,body)
     (format "(%s %s %s)" head (bandi-coot--bindings bindings)
             (bandi-coot--body (or body '(nil)))))
    (`(if ,test ,then . ,else)
     (if else
         (format "(if %s %s %s)" (bandi-coot--translate test)
                 (bandi-coot--translate then) (bandi-coot--one else))
       (format "(if %s %s)" (bandi-coot--translate test)
               (bandi-coot--translate then))))
    (`(,(and (or 'when 'unless 'while) head) ,test . ,body)
     (format "(%s %s %s)" head (bandi-coot--translate test)
             (bandi-coot--body (or body '(nil)))))
    (`(cond . ,clauses)
     (format "(cond %s)"
             (mapconcat
              (lambda (clause)
                (let ((test (car clause)) (body (cdr clause)))
                  (cond ((and (eq test t) body)
                         (format "(else %s)" (bandi-coot--body body)))
                        (body (format "(%s %s)" (bandi-coot--translate test)
                                      (bandi-coot--body body)))
                        (t (format "(%s)" (bandi-coot--translate test))))))
              clauses " ")))
    (`(,(and (or 'and 'or) head) . ,args)
     (bandi-coot--call (symbol-name head) args))
    (`(not ,arg) (format "(not %s)" (bandi-coot--translate arg)))
    (`(dolist (,var ,list . ,_) . ,body)
     (format "(for-each (lambda (%s) %s) %s)" var
             (bandi-coot--body (or body '(nil)))
             (bandi-coot--translate list)))
    (`(dotimes (,var ,count . ,_) . ,body)
     (format "(do ((%s 0 (+ %s 1))) ((>= %s %s)) %s)" var var var
             (bandi-coot--translate count)
             (bandi-coot--body (or body '(nil)))))
    (`(funcall ,fn . ,args)
     (bandi-coot--call (bandi-coot--translate fn) args))
    (`(nth ,index ,list)
     (format "(list-ref %s %s)" (bandi-coot--translate list)
             (bandi-coot--translate index)))
    (`(elt ,list ,index)
     (format "(list-ref %s %s)" (bandi-coot--translate list)
             (bandi-coot--translate index)))
    (`(nthcdr ,index ,list)
     (format "(list-tail %s %s)" (bandi-coot--translate list)
             (bandi-coot--translate index)))
    (`(/= ,a ,b)
     (format "(not (= %s %s))" (bandi-coot--translate a)
             (bandi-coot--translate b)))
    (`(number-sequence ,from ,to)
     (let ((from (bandi-coot--translate from)))
       (format "(iota (+ 1 (- %s %s)) %s)" (bandi-coot--translate to)
               from from)))
    (`(format ,control . ,args) (bandi-coot--format control args))
    (`(message ,control . ,args)
     (format "(begin (display %s) (newline))"
             (bandi-coot--format control args)))
    (`(,(and (pred symbolp) head) . ,args)
     (cond ((and (macrop head)
                 (not (assq head bandi-coot-function-names)))
            (let ((expansion (macroexpand-1 form)))
              (when (eq expansion form)
                (bandi-coot--fail "Cannot translate the macro %s" head))
              (bandi-coot--translate expansion)))
           ((and (special-form-p head)
                 (not (assq head bandi-coot-function-names)))
            (bandi-coot--fail "The special form %s has no Scheme form" head))
           (t (bandi-coot--call (bandi-coot--symbol head) args))))
    (`(,(and (pred consp) head) . ,args)
     (bandi-coot--call (bandi-coot--translate head) args))
    (_ (bandi-coot--fail "Cannot translate %S" form))))

;;;###autoload
(defun bandi-coot-to-scheme (form)
  "Return the Scheme source text for the Emacs Lisp FORM.
Coot commands keep their names, so (set-rotation-centre 1 2 3)
stays as it is.  The control structures of Emacs Lisp become their
Scheme relatives: `progn' becomes begin, `setq' becomes set!,
`dolist' becomes for-each, t and nil become #t and #f, and so on.
Write (list) for an empty list, because a bare nil means false."
  (bandi-coot--translate form))

;;;; Talking to the bridge

(defun bandi-coot--bridge ()
  "Return the bridge description as an alist, or signal an error."
  (unless (file-readable-p bandi-coot-bridge-file)
    (signal 'bandi-coot-connection-error
            (list (format "No bridge file at %s.  Start Bandicoot with \
M-x bandi-coot-start (or bcoot-ai), or run start_ai_panels() in its \
Python console" bandi-coot-bridge-file))))
  (with-temp-buffer
    (insert-file-contents bandi-coot-bridge-file)
    (let ((json-object-type 'alist) (json-key-type 'symbol))
      (json-read))))

(defun bandi-coot--json-encode (object)
  "Return OBJECT as unibyte UTF-8 JSON text."
  (encode-coding-string (json-encode object) 'utf-8 t))

(defun bandi-coot--json-decode (text)
  "Parse the JSON TEXT.  Arrays become lists; false and null become nil."
  (let ((json-object-type 'alist) (json-array-type 'list)
        (json-key-type 'symbol) (json-false nil) (json-null nil))
    (json-read-from-string text)))

(defun bandi-coot--request (path &optional payload)
  "Send PAYLOAD (an alist) to the bridge PATH and return the reply alist.
A request without PAYLOAD is a GET."
  (let* ((bridge (bandi-coot--bridge))
         (url (format "http://127.0.0.1:%d/api/%s"
                      (alist-get 'port bridge) path))
         (url-request-method (if payload "POST" "GET"))
         (url-request-extra-headers
          `(("Content-Type" . "application/json")
            ("X-Bandicoot-Token" . ,(alist-get 'token bridge))))
         (url-request-data (and payload (bandi-coot--json-encode payload)))
         (url-proxy-services nil)
         (url-show-status nil)
         (url-automatic-caching nil)
         (buffer (condition-case err
                     (url-retrieve-synchronously url t t bandi-coot-timeout)
                   (error
                    (signal 'bandi-coot-connection-error
                            (list (error-message-string err)))))))
    (unless buffer
      (signal 'bandi-coot-connection-error
              (list "Bandicoot is not answering.  Is it still running?")))
    (unwind-protect
        (with-current-buffer buffer
          (unless (and (boundp 'url-http-end-of-headers)
                       url-http-end-of-headers)
            (signal 'bandi-coot-connection-error
                    (list "Bandicoot is not answering.  Is it running?")))
          (let* ((status url-http-response-status)
                 (text (decode-coding-string
                        (buffer-substring-no-properties
                         (min (point-max) (1+ url-http-end-of-headers))
                         (point-max))
                        'utf-8))
                 (reply (condition-case nil
                            (bandi-coot--json-decode text)
                          (error nil))))
            (cond ((eq status 401)
                   (signal 'bandi-coot-connection-error
                           (list "Bandicoot refused the token.  It may have \
been restarted; try again")))
                  ((not (eq status 200))
                   (signal 'bandi-coot-connection-error
                           (list (format "HTTP %s: %s" status
                                         (or (alist-get 'error reply)
                                             text)))))
                  (t reply))))
      (kill-buffer buffer))))

(defvar bandi-coot-last-result nil
  "The complete reply to the most recent command, as an alist.
The keys are ok, value, repr, output and error.")

(defun bandi-coot--log (language code reply)
  "Record that CODE in LANGUAGE was sent and that REPLY came back."
  (with-current-buffer (get-buffer-create bandi-coot-log-buffer)
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert (format ";; %s  [%s]\n%s\n" (format-time-string "%H:%M:%S")
                      language code))
      (let ((output (alist-get 'output reply)))
        (when (and output (not (string-empty-p output)))
          (insert (string-trim-right output) "\n")))
      (if (alist-get 'ok reply)
          (insert "=> " (let ((repr (alist-get 'repr reply)))
                          (if (string-empty-p (or repr "")) "(no value)" repr))
                  "\n\n")
        (insert "!! " (or (alist-get 'error reply) "error") "\n\n")))
    (unless (derived-mode-p 'special-mode)
      (special-mode))))

(defun bandi-coot--eval (language code)
  "Have Bandicoot evaluate CODE written in LANGUAGE.
Return the value as Lisp data and signal `bandi-coot-eval-error' when
Bandicoot reports an error."
  (let ((reply (bandi-coot--request "eval" `((lang . ,language)
                                             (code . ,code)))))
    (setq bandi-coot-last-result reply)
    (bandi-coot--log language code reply)
    (unless (alist-get 'ok reply)
      (signal 'bandi-coot-eval-error
              (list (or (alist-get 'error reply) "unknown error"))))
    (alist-get 'value reply)))

;;;###autoload
(defun bandi-coot-send-scheme (code)
  "Send the Scheme source CODE to Bandicoot and return the value."
  (interactive "sScheme: ")
  (let ((value (bandi-coot--eval "scheme" code)))
    (when (called-interactively-p 'interactive)
      (bandi-coot--report))
    value))

;;;###autoload
(defun bandi-coot-send-python (code)
  "Send the Python source CODE to Bandicoot and return the value."
  (interactive "sPython: ")
  (let ((value (bandi-coot--eval "python" code)))
    (when (called-interactively-p 'interactive)
      (bandi-coot--report))
    value))

;;;###autoload
(defun bandi-coot-send-forms (forms)
  "Translate the list of Emacs Lisp FORMS to Scheme and send them.
Return the value of the last form."
  (bandi-coot-send-scheme (mapconcat #'bandi-coot-to-scheme forms "\n")))

;;;###autoload
(defun bandi-coot-send-form (form)
  "Translate the Emacs Lisp FORM to Scheme, send it, and return the value."
  (bandi-coot-send-forms (list form)))

;;;###autoload
(defmacro bandi-coot (&rest forms)
  "Run FORMS in Bandicoot and return the value of the last one.
FORMS are not evaluated by Emacs.  They are translated to Scheme and
evaluated by Bandicoot.  To splice in a value that Emacs computes,
unquote it with a comma, as inside a backquote:

    (bandi-coot (handle-read-draw-molecule ,(buffer-file-name)))

An unquoted list is spliced in as code, so quote it when it is data:
\\=',(list 1 2 3)."
  (declare (indent 0) (debug t))
  `(bandi-coot-send-forms
    (list ,@(mapcar (lambda (form) (list '\` form)) forms))))

(defun bandi-coot--resolve (form)
  "Evaluate the unquoted parts of FORM in Emacs and return the result."
  (eval (list '\` form) t))

(defun bandi-coot--report ()
  "Show the most recent result in the echo area."
  (let* ((reply bandi-coot-last-result)
         (output (string-trim (or (alist-get 'output reply) "")))
         (repr (or (alist-get 'repr reply) "")))
    (message "%s"
             (string-join
              (delq nil (list (unless (string-empty-p output) output)
                              (if (string-empty-p repr)
                                  (and (string-empty-p output) "Done")
                                (concat "=> " repr))))
              "\n"))))

(defun bandi-coot--forms-in (start end)
  "Return the Emacs Lisp forms between START and END."
  (save-excursion
    (save-restriction
      (narrow-to-region start end)
      (goto-char (point-min))
      (let ((forms nil))
        (condition-case nil
            (while t (push (read (current-buffer)) forms))
          (end-of-file nil))
        (nreverse forms)))))

(defun bandi-coot--send-interactively (forms)
  "Resolve, translate and send FORMS, then report the result."
  (unless forms
    (user-error "No form to send"))
  (bandi-coot-send-forms (mapcar #'bandi-coot--resolve forms))
  (bandi-coot--report))

;;;###autoload
(defun bandi-coot-eval-last-sexp ()
  "Send the form before point to Bandicoot."
  (interactive)
  (bandi-coot--send-interactively
   (list (save-excursion (backward-sexp) (read (current-buffer))))))

;;;###autoload
(defun bandi-coot-eval-defun ()
  "Send the top-level form around point to Bandicoot."
  (interactive)
  (save-excursion
    (end-of-defun)
    (let ((end (point)))
      (beginning-of-defun)
      (bandi-coot--send-interactively (bandi-coot--forms-in (point) end)))))

;;;###autoload
(defun bandi-coot-eval-region (start end)
  "Send every form between START and END to Bandicoot."
  (interactive "r")
  (bandi-coot--send-interactively (bandi-coot--forms-in start end)))

;;;###autoload
(defun bandi-coot-eval-buffer ()
  "Send every form in the buffer to Bandicoot."
  (interactive)
  (bandi-coot-eval-region (point-min) (point-max)))

;;;###autoload
(defun bandi-coot-show-scheme ()
  "Show the Scheme translation of the form before point without sending it."
  (interactive)
  (let ((form (save-excursion (backward-sexp) (read (current-buffer)))))
    (message "%s" (bandi-coot-to-scheme (bandi-coot--resolve form)))))

;;;; Convenience commands

;;;###autoload
(defun bandi-coot-start (&optional directory)
  "Start Bandicoot with its bridge on, in DIRECTORY.
With a prefix argument, ask for the directory."
  (interactive
   (list (if current-prefix-arg
             (read-directory-name "Start Bandicoot in: ")
           default-directory)))
  (let ((default-directory (or directory default-directory)))
    (unless (executable-find bandi-coot-program)
      (user-error "Cannot find %s; set `bandi-coot-program'"
                  bandi-coot-program))
    (apply #'start-process "bandicoot" "*bandicoot*" bandi-coot-program
           bandi-coot-program-arguments)
    (message "Starting Bandicoot.  Its output is in the buffer *bandicoot*.")))

;;;###autoload
(defun bandi-coot-status ()
  "Report whether Bandicoot answers and what it has loaded."
  (interactive)
  (let* ((status (bandi-coot--request "status"))
         (molecules (alist-get 'molecules (alist-get 'state status))))
    (message "Bandicoot is up with %d molecule(s)%s" (length molecules)
             (if molecules
                 (concat ": "
                         (mapconcat
                          (lambda (m)
                            (format "%s %s" (alist-get 'imol m)
                                    (file-name-nondirectory
                                     (alist-get 'name m))))
                          molecules ", "))
               ""))
    status))

;;;###autoload
(defun bandi-coot-load-file (file)
  "Open the coordinate FILE in Bandicoot and return its molecule number."
  (interactive "fCoordinate file: ")
  (let ((imol (bandi-coot (handle-read-draw-molecule ,(expand-file-name file)))))
    (when (called-interactively-p 'interactive)
      (message "Loaded as molecule %s" imol))
    imol))

;;;###autoload
(defun bandi-coot-go-to-residue (chain residue-number &optional atom-name)
  "Centre Bandicoot on RESIDUE-NUMBER of CHAIN at ATOM-NAME."
  (interactive "sChain: \nnResidue number: ")
  (bandi-coot
    (set-go-to-atom-chain-residue-atom-name
     ,chain ,residue-number ,(or atom-name " CA "))))

;;;###autoload
(defun bandi-coot-open-chat ()
  "Open the Bandicoot chatbot window in the web browser."
  (interactive)
  (bandi-coot-send-python "open_ai_chat()"))

;;;###autoload
(defun bandi-coot-open-agent ()
  "Open the Bandicoot AI agent window in the web browser."
  (interactive)
  (bandi-coot-send-python "open_ai_agent()"))

;;;###autoload
(defun bandi-coot-open-wiring ()
  "Open the window that wires model back ends to the Bandicoot AI panels."
  (interactive)
  (bandi-coot-send-python "open_ai_wiring()"))

;;;###autoload
(defun bandi-coot-show-log ()
  "Show the buffer that records what was sent and what came back."
  (interactive)
  (display-buffer (get-buffer-create bandi-coot-log-buffer)))

;;;; Minor mode

(defvar bandi-coot-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "e" #'bandi-coot-eval-last-sexp)
    (define-key map "d" #'bandi-coot-eval-defun)
    (define-key map "r" #'bandi-coot-eval-region)
    (define-key map "b" #'bandi-coot-eval-buffer)
    (define-key map "s" #'bandi-coot-show-scheme)
    (define-key map "l" #'bandi-coot-show-log)
    (define-key map "f" #'bandi-coot-load-file)
    (define-key map "g" #'bandi-coot-go-to-residue)
    (define-key map "c" #'bandi-coot-open-chat)
    (define-key map "a" #'bandi-coot-open-agent)
    (define-key map "w" #'bandi-coot-open-wiring)
    (define-key map "?" #'bandi-coot-status)
    map)
  "Commands of `bandi-coot-mode', reached through `bandi-coot-keymap-prefix'.")
(fset 'bandi-coot-command-map bandi-coot-command-map)

(defvar bandi-coot-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd bandi-coot-keymap-prefix) 'bandi-coot-command-map)
    map)
  "Keymap of `bandi-coot-mode'.")

;;;###autoload
(define-minor-mode bandi-coot-mode
  "Minor mode for sending Emacs Lisp forms to Bandicoot as Scheme.

\\{bandi-coot-mode-map}"
  :lighter " BCoot"
  :keymap bandi-coot-mode-map)

(provide 'bandi-coot)
;;; bandi-coot.el ends here
