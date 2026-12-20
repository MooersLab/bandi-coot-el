EMACS ?= emacs
PYTHON ?= python3
MAKEINFO ?= makeinfo
INSTALL_INFO ?= install-info
# Folder that holds the bandicoot_ai package, for the integration target.
BANDICOOT_PY_DIR ?= $(HOME)/software/bandicoot-0.3.1.2/lib/python3.13/site-packages/coot
LOAD = -Q --batch -L . -L test

.PHONY: all compile test integration gifs info clean

all: compile test

compile:
	$(EMACS) $(LOAD) --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile bandi-coot.el ob-bandi-coot.el

test:
	$(EMACS) $(LOAD) -l bandi-coot-test -f ert-run-tests-batch-and-exit

# Round trip through the real bridge code with a stand-in for Coot.
integration:
	@scratch=$$(mktemp -d); \
	HOME=$$scratch $(PYTHON) test/fake-bridge.py "$(BANDICOOT_PY_DIR)" & pid=$$!; \
	sleep 2; \
	BANDI_COOT_LIVE=1 $(EMACS) $(LOAD) \
	  --eval "(setq bandi-coot-bridge-file \"$$scratch/.bandicoot-ai/bridge.json\")" \
	  -l bandi-coot-test -f ert-run-tests-batch-and-exit; status=$$?; \
	kill $$pid; rm -rf $$scratch; exit $$status

# Record the GIFs in images/ again.  Needs tmux and the Python package Pillow.
gifs:
	EMACS="$(EMACS)" $(PYTHON) demo/make-gifs.py "$(BANDICOOT_PY_DIR)"

# Rebuild the Info manual and the dir file that lets C-h i list it.
info: bandi-coot.info dir

bandi-coot.info: bandi-coot.texi
	$(MAKEINFO) --no-split bandi-coot.texi

dir: bandi-coot.info
	$(INSTALL_INFO) --dir-file=dir bandi-coot.info

clean:
	rm -f *.elc test/*.elc
