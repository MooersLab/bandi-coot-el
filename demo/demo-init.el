;;; demo-init.el --- Emacs setup for recording the GIFs  -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded by make-gifs.py into a terminal Emacs started with -Q.

;;; Code:

(setq frame-background-mode 'light
      inhibit-startup-screen t
      initial-scratch-message nil
      org-confirm-babel-evaluate nil
      make-backup-files nil
      auto-save-default nil)
(menu-bar-mode -1)
(global-eldoc-mode -1)
(setq-default mode-line-format " %b   %m%n")

(require 'bandi-coot)
(require 'ob-bandi-coot)
;; The scratch buffer already has its major mode by now, so a hook is too late.
(with-current-buffer "*scratch*"
  (bandi-coot-mode))

(provide 'demo-init)
;;; demo-init.el ends here
