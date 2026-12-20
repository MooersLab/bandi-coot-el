;;; bandi-coot-test.el --- Tests for bandi-coot  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run the translator tests with:  make test
;; Run the round-trip tests against a stand-in bridge with:
;;   make integration BANDICOOT_PY_DIR=/path/to/site-packages/coot

;;; Code:

(require 'ert)
(require 'bandi-coot)
(require 'ob-bandi-coot)

(defmacro bandi-coot-test--is (form scheme)
  "Assert that FORM translates to the text SCHEME."
  `(should (equal (bandi-coot-to-scheme ',form) ,scheme)))

(ert-deftest bandi-coot-test-atoms ()
  (bandi-coot-test--is t "#t")
  (bandi-coot-test--is nil "#f")
  (bandi-coot-test--is 42 "42")
  (bandi-coot-test--is -1.5 "-1.5")
  (bandi-coot-test--is "a \"b\"" "\"a \\\"b\\\"\"")
  (bandi-coot-test--is imol "imol")
  (bandi-coot-test--is :main "'main"))

(ert-deftest bandi-coot-test-coot-calls ()
  (bandi-coot-test--is (set-rotation-centre 1.0 2.0 3.0)
                       "(set-rotation-centre 1.0 2.0 3.0)")
  (bandi-coot-test--is (graphics-n-molecules) "(graphics-n-molecules)")
  (bandi-coot-test--is (refine-zone 0 "A" 10 20 "")
                       "(refine-zone 0 \"A\" 10 20 \"\")")
  (bandi-coot-test--is (valid-model-molecule? (read-pdb "x.pdb"))
                       "(valid-model-molecule? (read-pdb \"x.pdb\"))"))

(ert-deftest bandi-coot-test-quote ()
  (bandi-coot-test--is '(1 "a" b) "'(1 \"a\" b)")
  (bandi-coot-test--is '(a . 1) "'(a . 1)")
  (bandi-coot-test--is '(1 nil t) "'(1 () #t)")
  (bandi-coot-test--is [1 2 x] "(list 1 2 x)")
  (bandi-coot-test--is (list) "(list)")
  (bandi-coot-test--is `(1 ,x ,@ys) "(append (list '1) (list x) ys)")
  (bandi-coot-test--is `(a ,(+ 1 2)) "(list 'a (+ 1 2))"))

(ert-deftest bandi-coot-test-control ()
  (bandi-coot-test--is (progn (a) (b)) "(begin (a) (b))")
  (bandi-coot-test--is (if x (a) (b) (c)) "(if x (a) (begin (b) (c)))")
  (bandi-coot-test--is (if x (a)) "(if x (a))")
  (bandi-coot-test--is (when x (a) (b)) "(when x (a) (b))")
  (bandi-coot-test--is (unless x (a)) "(unless x (a))")
  (bandi-coot-test--is (cond ((= i 0) "zero") (t "other"))
                       "(cond ((= i 0) \"zero\") (else \"other\"))")
  (bandi-coot-test--is (and a (not b)) "(and a (not b))")
  (bandi-coot-test--is (while (< i 3) (setq i (1+ i)))
                       "(while (< i 3) (set! i (1+ i)))")
  (bandi-coot-test--is (dolist (c (chain-ids 0)) (print c))
                       "(for-each (lambda (c) (display c)) (chain-ids 0))")
  (bandi-coot-test--is (dotimes (i 3) (f i))
                       "(do ((i 0 (+ i 1))) ((>= i 3)) (f i))"))

(ert-deftest bandi-coot-test-binding ()
  (bandi-coot-test--is (let ((a 1) b) (+ a 2)) "(let ((a 1) (b #f)) (+ a 2))")
  (bandi-coot-test--is (let* ((a 1) (b a)) b) "(let* ((a 1) (b a)) b)")
  (bandi-coot-test--is (setq) "#f")
  (bandi-coot-test--is (setq a 1) "(set! a 1)")
  (bandi-coot-test--is (setq a 1 b 2) "(begin (set! a 1) (set! b 2))")
  (bandi-coot-test--is (defvar imol 0) "(define imol 0)")
  (bandi-coot-test--is (defun centre (x &rest more) "Doc." (list x more))
                       "(define (centre x . more) (list x more))")
  (bandi-coot-test--is (defun hello () (print "hi"))
                       "(define (hello) (display \"hi\"))")
  (bandi-coot-test--is (lambda (x) (* x x)) "(lambda (x) (* x x))")
  (should-error (bandi-coot-to-scheme '(lambda (&optional x) x))
                :type 'bandi-coot-translation-error))

(ert-deftest bandi-coot-test-renames ()
  (bandi-coot-test--is (mapcar #'molecule-name (list 0 1))
                       "(map molecule-name (list 0 1))")
  (bandi-coot-test--is (mapcar (lambda (i) (1+ i)) xs)
                       "(map (lambda (i) (1+ i)) xs)")
  (bandi-coot-test--is (concat "a" (number-to-string 1))
                       "(string-append \"a\" (number->string 1))")
  (bandi-coot-test--is (nth 2 xs) "(list-ref xs 2)")
  (bandi-coot-test--is (funcall f 1 2) "(f 1 2)")
  (bandi-coot-test--is (funcall f) "(f)")
  (bandi-coot-test--is (/= a b) "(not (= a b))")
  (bandi-coot-test--is (equal a b) "(equal? a b)")
  (bandi-coot-test--is (number-sequence 1 5) "(iota (+ 1 (- 5 1)) 1)")
  (bandi-coot-test--is (format "%d of %s: %S ~ 100%%" 1 "a" "b")
                       "(format #f \"~a of ~a: ~s ~~ 100%\" 1 \"a\" \"b\")")
  (bandi-coot-test--is (format "plain") "(format #f \"plain\")")
  (bandi-coot-test--is (message "n=%d" n)
                       "(begin (display (format #f \"n=~a\" n)) (newline))"))

(ert-deftest bandi-coot-test-macros-and-errors ()
  ;; An unknown macro is expanded first.
  (should (string-match-p "set! n (1\\+ n)\\|set! n (\\+ n 1)"
                          (bandi-coot-to-scheme '(cl-incf n))))
  (should-error (bandi-coot-to-scheme '(save-excursion (f)))
                :type 'bandi-coot-translation-error)
  (should-error (bandi-coot-to-scheme '(f ,x))
                :type 'bandi-coot-translation-error))

(ert-deftest bandi-coot-test-unquote ()
  ;; Unquoted parts are computed by Emacs before the translation.
  (should (equal (bandi-coot-to-scheme
                  (bandi-coot--resolve
                   '(read-pdb ,(concat "/tmp/" "a b.pdb") ,(* 2 3))))
                 "(read-pdb \"/tmp/a b.pdb\" 6)"))
  (should (equal (macroexpand '(bandi-coot (f ,x) (g)))
                 '(bandi-coot-send-forms (list `(f ,x) `(g))))))

(ert-deftest bandi-coot-test-no-bridge ()
  (let ((bandi-coot-bridge-file "/nonexistent/bridge.json"))
    (should-error (bandi-coot-send-scheme "(+ 1 2)")
                  :type 'bandi-coot-connection-error)))

;;;; Round trip through a running bridge (skipped when there is none)

(defun bandi-coot-test--live-p ()
  "Return non-nil when a bridge answers."
  (and (getenv "BANDI_COOT_LIVE")
       (ignore-errors (bandi-coot--request "status"))))

(ert-deftest bandi-coot-test-live-round-trip ()
  (skip-unless (bandi-coot-test--live-p))
  (should (equal (bandi-coot (+ 1 2 3)) 6))
  (should (equal (bandi-coot (molecule-name 0)) "model.pdb"))
  (should (eq (bandi-coot (valid-model-molecule? 0)) t))
  (should (eq (bandi-coot (valid-model-molecule? 1)) nil))
  (should (equal (bandi-coot (mapcar #'molecule-name (list 0 1)))
                 '("model.pdb" "map.mtz")))
  (let ((n 4))
    (should (equal (bandi-coot (* ,n 2.5)) 10.0))
    (should (equal (bandi-coot (length ',(number-sequence 1 n))) 4)))
  (should (equal (bandi-coot
                   (defun count-models ()
                     (let ((count 0))
                       (dotimes (i (graphics-n-molecules))
                         (when (valid-model-molecule? i)
                           (setq count (1+ count))))
                       count))
                   (count-models))
                 1))
  (bandi-coot (message "centre %s" (list 1 2)))
  (should (equal (alist-get 'output bandi-coot-last-result) "centre (1 2)\n"))
  (should (equal (bandi-coot (format "%s has %d chains" "A" 2))
                 "A has 2 chains"))
  (should (equal (bandi-coot-send-python "molecule_name(1)") "map.mtz"))
  (should-error (bandi-coot (no-such-coot-function 1))
                :type 'bandi-coot-eval-error)
  (should (alist-get 'molecules
                     (alist-get 'state (bandi-coot-status)))))

(ert-deftest bandi-coot-test-live-commands ()
  (skip-unless (bandi-coot-test--live-p))
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(defvar zz 20)\n(+ zz 1)\n(* zz 2)")
    (bandi-coot-eval-buffer)
    (should (equal (alist-get 'value bandi-coot-last-result) 40))
    (bandi-coot-eval-last-sexp)
    (should (equal (alist-get 'value bandi-coot-last-result) 40))
    (bandi-coot-eval-region (point-min) (line-end-position 0))
    (should (equal (alist-get 'value bandi-coot-last-result) 21)))
  (should (equal (org-babel-execute:bandi-coot
                  "(molecule-name 0)" '((:lang . "elisp")))
                 "model.pdb"))
  (should (equal (org-babel-execute:bandi-coot
                  "(display \"x\")" '((:lang . "scheme")
                                      (:result-params "output")))
                 "x"))
  (with-current-buffer bandi-coot-log-buffer
    (should (string-match-p "molecule-name" (buffer-string)))))

(provide 'bandi-coot-test)
;;; bandi-coot-test.el ends here
