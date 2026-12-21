EMACS ?= emacs
PYTHON ?= python3
RASS_DIR ?=

.PHONY: all compile checkdoc test test-elisp test-python test-e2e clean

all: compile checkdoc test

compile:
	$(EMACS) -Q --batch -L . \
	  --eval "(setq byte-compile-error-on-warn t)" \
	  -f batch-byte-compile rustowl-eglot.el

checkdoc:
	$(EMACS) -Q --batch \
	  --eval "(require 'checkdoc)" \
	  --eval "(let ((checkdoc-diagnostic-buffer \"*Warnings*\")) \
	            (checkdoc-file \"rustowl-eglot.el\") \
	            (when (get-buffer \"*Warnings*\") \
	              (with-current-buffer \"*Warnings*\" \
	                (let ((txt (string-trim (buffer-string)))) \
	                  (unless (string-empty-p txt) \
	                    (princ txt) (terpri) (kill-emacs 1))))))"

test-elisp:
	$(EMACS) -Q --batch -L . -L tests \
	  -l ert -l rustowl-eglot-test \
	  -f ert-run-tests-batch-and-exit

test-python:
	PYTHONPATH="$(if $(RASS_DIR),$(RASS_DIR)/src:)$(PYTHONPATH)" \
	  $(PYTHON) -m unittest discover -s tests -p "test_*.py" -v

test-e2e:
	PYTHONPATH="$(if $(RASS_DIR),$(RASS_DIR)/src:)$(PYTHONPATH)" \
	  $(EMACS) -Q --batch -L . -L tests \
	  -l ert -l e2e_eglot_test \
	  -f ert-run-tests-batch-and-exit

test: test-elisp test-python test-e2e

clean:
	rm -f *.elc tests/*.elc
