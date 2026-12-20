;;; ob-bandi-coot.el --- Org Babel support for bandi-coot  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Blaine Mooers

;; Author: Blaine Mooers <blaine-mooers@ou.edu>
;; Keywords: tools, languages

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;;; Commentary:

;; Run Coot commands from Org source blocks:
;;
;;     #+begin_src bandi-coot
;;     (molecule-name 0)
;;     #+end_src
;;
;; The body is Emacs Lisp by default and is translated to Scheme.  The
;; header argument :lang scheme or :lang python sends the body as it is.
;; With :results output the block returns what Bandicoot printed.

;;; Code:

(require 'ob)
(require 'bandi-coot)

(defvar org-babel-default-header-args:bandi-coot '((:lang . "elisp"))
  "Default header arguments for bandi-coot source blocks.")

(with-eval-after-load 'org-src
  (add-to-list 'org-src-lang-modes '("bandi-coot" . emacs-lisp)))

(defun org-babel-bandi-coot--send-elisp (body)
  "Send the Emacs Lisp forms in the text BODY and return the last value."
  (with-temp-buffer
    (insert body)
    (bandi-coot-send-forms
     (mapcar #'bandi-coot--resolve
             (bandi-coot--forms-in (point-min) (point-max))))))

;;;###autoload
(defun org-babel-execute:bandi-coot (body params)
  "Send BODY to Bandicoot according to PARAMS and return the result."
  (let* ((language (or (alist-get :lang params) "elisp"))
         (result-params (alist-get :result-params params))
         (value (pcase language
                  ("scheme" (bandi-coot-send-scheme body))
                  ("python" (bandi-coot-send-python body))
                  (_ (org-babel-bandi-coot--send-elisp body)))))
    (if (member "output" result-params)
        (alist-get 'output bandi-coot-last-result)
      value)))

(provide 'ob-bandi-coot)
;;; ob-bandi-coot.el ends here
