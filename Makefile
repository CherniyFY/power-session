SCRIPT = power-session
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin

.PHONY: test install uninstall

test:
	bash -n $(SCRIPT)
	bash tests/run-tests.sh

install:
	install -d -- "$(BINDIR)"
	ln -sfT -- "$(CURDIR)/$(SCRIPT)" "$(BINDIR)/$(SCRIPT)"

uninstall:
	rm -f -- "$(BINDIR)/$(SCRIPT)"
