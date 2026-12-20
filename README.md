# bandi-coot: send Emacs Lisp forms to Coot as Scheme

`bandi-coot` lets you drive Bandicoot (the macOS-native fork of Coot 0.9) from Emacs.
You write Coot commands as Emacs Lisp forms.
The package translates each form into Scheme and sends it to a bridge that runs inside Bandicoot.
The value comes back to Emacs as Lisp data.

```elisp
(bandi-coot (set-rotation-centre 12.0 4.5 -3.2))
(bandi-coot (molecule-name 0))                    ; => "model.pdb"
(bandi-coot (mapcar #'molecule-name (list 0 1)))  ; => ("model.pdb" "map.mtz")
```

An analogy may help.
The package works like a pneumatic tube between two buildings.
Emacs rolls the form up as Scheme, the tube (a local HTTP connection) carries it, and Bandicoot unrolls it and does the work.

## Why Scheme when Bandicoot has no Guile

Bandicoot is built without Guile, so it cannot run Scheme by itself.
The `bandicoot_ai` extension therefore includes a small Scheme interpreter written in Python.
This extension is still under development; contact the developer for early access.

The interpreter maps each procedure name to the matching Python function in the Coot API.
For example, `(valid-model-molecule? 0)` becomes `valid_model_molecule_qm(0)`.
Scheme lists are Python lists, `#t` and `#f` are `True` and `False`, and a `lambda` is a Python callable.

## Requirements

- Emacs 27.1 or newer. No packages from outside Emacs are needed.
- Bandicoot with the `bandicoot_ai` extension (installed in `~/software/bandicoot-0.3.1.2`).

## Installation

```elisp
(add-to-list 'load-path "~/6112MooersLabGitHubLabRepos/bandi-coot-el")
(require 'bandi-coot)
(require 'ob-bandi-coot)   ; optional, for Org source blocks
(add-hook 'lisp-interaction-mode-hook #'bandi-coot-mode)
```

The variable `bandi-coot-program` holds the path to the `bcoot-ai` launcher.
Set it when Bandicoot lives somewhere other than `~/software/bandicoot-0.3.1.2`.

## Documentation

The full manual ships in Emacs Info format (`bandi-coot.info`, built from `bandi-coot.texi`).
Add the package folder to the list of Info folders to read it inside Emacs.

```elisp
(add-to-list 'Info-directory-list "~/6112MooersLabGitHubLabRepos/bandi-coot-el")
```

Then press `C-h i m Bandi-coot RET`.
Inside the manual, `i` followed by a command name, a variable name, or a key jumps to its description.
Run `make info` to rebuild the manual after you edit the Texinfo source.
This needs the `makeinfo` and `install-info` programs from GNU Texinfo.

## Quick start

1. Run `M-x bandi-coot-start`. Bandicoot opens with its bridge switched on.
   Running `bcoot-ai` in a terminal does the same thing and also opens the AI panels in the browser.
2. Open a scratch buffer and run `M-x bandi-coot-mode`.
3. Type a form, put point after it, and press `C-c ; e`.

The echo area shows what Bandicoot printed and the returned value.
The buffer `*bandi-coot*` keeps a log of the Scheme that was sent and what came back.

![Animation: two forms are typed and sent with C-c ; e, and C-c ; l opens the log](images/eval-last-sexp.gif)

The animations in this file were recorded in a terminal Emacs with a small stand-in for Coot, so the molecule names are examples.

## Keys

All keys sit under the prefix `C-c ;`, which you can change with `bandi-coot-keymap-prefix` before the package loads.

| Key       | Command                     | Action                                      |
|-----------|-----------------------------|---------------------------------------------|
| `C-c ; e` | `bandi-coot-eval-last-sexp` | Send the form before point                  |
| `C-c ; d` | `bandi-coot-eval-defun`     | Send the top-level form around point        |
| `C-c ; r` | `bandi-coot-eval-region`    | Send every form in the region               |
| `C-c ; b` | `bandi-coot-eval-buffer`    | Send every form in the buffer               |
| `C-c ; s` | `bandi-coot-show-scheme`    | Show the Scheme translation without sending |
| `C-c ; l` | `bandi-coot-show-log`       | Show the log buffer                         |
| `C-c ; f` | `bandi-coot-load-file`      | Open a coordinate file in Bandicoot         |
| `C-c ; g` | `bandi-coot-go-to-residue`  | Centre on a residue                         |
| `C-c ; c` | `bandi-coot-open-chat`      | Open the chatbot window                     |
| `C-c ; a` | `bandi-coot-open-agent`     | Open the AI agent window                    |
| `C-c ; w` | `bandi-coot-open-wiring`    | Open the model wiring window                |
| `C-c ; ?` | `bandi-coot-status`         | Report whether Bandicoot answers            |

## Writing forms

Coot commands keep their Scheme names, so the Coot Scheme documentation applies directly.
The control structures of Emacs Lisp are converted to their Scheme relatives.

| Emacs Lisp                               | Scheme                                |
|------------------------------------------|---------------------------------------|
| `t`, `nil`                               | `#t`, `#f`                            |
| `(list)`                                 | the empty list                        |
| `(progn a b)`                            | `(begin a b)`                         |
| `(setq x 1)`                             | `(set! x 1)`                          |
| `(defvar x 1)`                           | `(define x 1)`                        |
| `(defun f (a &rest more) ...)`           | `(define (f a . more) ...)`           |
| `(dolist (c xs) ...)`                    | `(for-each (lambda (c) ...) xs)`      |
| `(dotimes (i n) ...)`                    | `(do ((i 0 (+ i 1))) ((>= i n)) ...)` |
| `(mapcar #'f xs)`                        | `(map f xs)`                          |
| `(nth 2 xs)`                             | `(list-ref xs 2)`                     |
| `(concat a b)`                           | `(string-append a b)`                 |
| `(format "%d of %s" i s)`                | `(format #f "~a of ~a" i s)`          |
| `(message "n=%d" n)`                     | prints through `display`              |
| `let`, `let*`, `if`, `when`, `cond`      | the same form in Scheme               |

Press `C-c ; s` to see the translation of a form before you send it.

![Animation: C-c ; s shows the Scheme for a dolist loop, and C-c ; e then runs it](images/show-scheme.gif)

Four points deserve attention.

- Write `(list)` for an empty list because a bare `nil` means false.
- Pass functions with `#'name`, not `'name`.
- Other Emacs macros are expanded first and then translated. Special forms with no Scheme relative (for example `save-excursion`) raise `bandi-coot-translation-error`.
- Division follows Scheme, so `(/ 7 2)` is 3.5 in Bandicoot.

### Splicing in values from Emacs

Forms inside `bandi-coot` are not evaluated by Emacs.
To insert a value that Emacs computes, unquote it with a comma, as inside a backquote.

```elisp
(bandi-coot (handle-read-draw-molecule ,(buffer-file-name)))
(let ((n 42))
  (bandi-coot (set-go-to-atom-chain-residue-atom-name "A" ,n " CA ")))
(bandi-coot (length ',(number-sequence 1 5)))   ; quote a list that is data
```

### Calling from Lisp programs

| Function                 | Purpose                                              |
|--------------------------|------------------------------------------------------|
| `bandi-coot` (macro)     | Translate and send forms, return the last value      |
| `bandi-coot-send-form`   | The same for one form held in a variable             |
| `bandi-coot-to-scheme`   | Return the Scheme text for a form without sending it |
| `bandi-coot-send-scheme` | Send Scheme source text as it is                     |
| `bandi-coot-send-python` | Send Python source text as it is                     |
| `bandi-coot-last-result` | Variable with the value, printed output, and error   |

Errors arrive as Lisp conditions.
`bandi-coot-connection-error` means that the bridge did not answer, and `bandi-coot-eval-error` means that Bandicoot ran the code and reported a failure.

## Org Babel

After `(require 'ob-bandi-coot)`, source blocks with the language `bandi-coot` run in Bandicoot.

```org
#+begin_src bandi-coot
(mapcar #'molecule-name (list 0 1))
#+end_src

#+begin_src bandi-coot :lang python :results output
for imol in model_molecule_list():
    print(imol, molecule_name(imol))
#+end_src
```

![Animation: C-c C-c runs a bandi-coot source block and inserts a results table](images/org-babel.gif)

The body is Emacs Lisp by default.
The header argument `:lang scheme` or `:lang python` sends the body unchanged.

## How the connection works

The bridge listens on 127.0.0.1 only.
Each time it starts, it writes its port and a fresh random token to `~/.bandicoot-ai/bridge.json`, which only you can read.
Emacs reads that file and sends the token with every request.
Commands run on Bandicoot's main thread, so they are safe to mix with interactive work.

## Tests

```sh
make compile       # byte-compile with warnings as errors
make test          # translator tests, no Bandicoot needed
make integration   # round trip through the real bridge code with a stand-in for Coot
make info          # rebuild the Info manual
make gifs          # record the GIFs again (needs tmux and the Python package Pillow)
```

## Limits

- The Scheme interpreter covers the subset that Coot scripts use: `define`, `lambda`, `let`, named `let`, `let*`, `if`, `cond`, `case`, `and`, `or`, `when`, `unless`, `do`, `while`, `begin`, `set!`, quoting, and about one hundred list, string, and number procedures. It has no macros, continuations, or tail-call optimization.
- A few Coot procedures have Scheme names that do not follow the usual pattern. If one is reported as unbound, call it by its Python name with `bandi-coot-send-python`.

## License

The code and the manual are licensed under GPL-3.0-or-later. See [LICENSE](LICENSE).

The images in the `images` folder are copyright 2026 Blaine Mooers and are licensed under the Creative Commons Attribution 4.0 International License (CC BY 4.0). See [images/LICENSE](images/LICENSE).

## Update History

| Version    | Changes                                                                                                                                                                     | Date       |
|:-----------|:----------------------------------------------------------------------------------------------------------------------------------------------------------------------------|:-----------|
| 0.1.0      | Initial commit.                                                                                                                                                             | 2026-11-20 |
| 0.1.0      | Edited the README.md.                                                                                                                                                       | 2026-12-03 |
| 0.1.1      | Refactored the code for readability without changing its behavior. Added animated demos, the `make gifs` target, a CC BY 4.0 license for the images, and this table. Fixed the translation of an empty `(setq)`, which is now `#f`. | 2026-12-19 |
