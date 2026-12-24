# Portage-ng
#
# Requires SWI-Prolog >= 10.0.0, preferably a development build.
# `make help` lists the targets.

SUDO                 = sudo
TARGET               = portage-ng
BUILDDIR             = $(shell pwd)

IPCCLIENT            = Source/Application/Wrapper/ipcclient
IPCCLIENT_SRC        = Source/Application/Client/ipcclient.cpp
CXX                 ?= c++
CXXFLAGS            ?= -O3 -Wall -march=native -Wextra
UNAME_S             := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
IPCCLIENT_LDFLAGS    = -Wl,-dead_strip -Wl,-dead_strip_dylibs
else
IPCCLIENT_LDFLAGS    = -Wl,--as-needed -Wl,--gc-sections
endif
# Flags for the native IPC client. C++17 stays on even when the environment
# overrides CXXFLAGS. The client is built without exceptions and run-time type
# information, and the linker drops the code and the libraries it does not
# use, so that the program needs only the system C library when it starts.
# The Linux linker flags have not been tried since the client was rewritten.
IPCCLIENT_CXXFLAGS   = $(CXXFLAGS) -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections

CERTDIR              = Certificates
HOST                ?= $(shell hostname)
PREFIX              ?= /usr/local
SHARE                = $(PREFIX)/share/portage-ng
STATEDIR             = /var/lib/portage-ng

.PHONY: help check all build install test test-ledger test-overlay coverage ipcclient clean certs passwordfile certs-check certs-renew

# Show this help.
help:
	@awk '\
	  /^# / { desc = substr($$0, 3); next } \
	  /^[a-zA-Z0-9_.-]+:/ { \
	    if (desc != "") { \
	      tgt = $$1; sub(/:.*/, "", tgt); \
	      printf "%-16s %s\n", tgt ":", desc; \
	      desc = "" \
	    } \
	    next \
	  } \
	  { desc = "" } \
	' $(MAKEFILE_LIST)

# Verify development environment (SWI-Prolog, shell aliases).
check:
	@ok=true; \
	if ! command -v swipl >/dev/null 2>&1; then \
	  echo "ERROR: swipl not found in PATH."; \
	  echo "  Install SWI-Prolog >= 10.0.0: https://www.swi-prolog.org/download/devel"; \
	  ok=false; \
	else \
	  echo "OK: swipl found ($$(swipl --version 2>&1 | head -1))"; \
	fi; \
	if ! zsh -ic 'alias portage-ng-dev' >/dev/null 2>&1; then \
	  echo "WARNING: portage-ng-dev not found as alias."; \
	  echo "  Add the following to your ~/.zshrc or ~/.bash_profile:"; \
	  echo ""; \
	  echo "  alias portage-ng-dev=\"swipl -O \\\\"; \
	  echo "    --stack-limit=32G \\\\"; \
	  echo "    -f $(BUILDDIR)/portage-ng.pl \\\\"; \
	  echo "    -p portage=$(BUILDDIR) \\\\"; \
	  echo "    -Dverbose_autoload=false \\\\"; \
	  echo "    -g main --\""; \
	  echo ""; \
	  echo "  Then reload your shell: source ~/.zshrc or ~/.bash_profile"; \
	else \
	  echo "OK: portage-ng-dev alias found"; \
	fi; \
	if [ "$$ok" = false ]; then exit 1; fi

# Build and install.
all:
	check build install

# Build the application.
build:
	swipl -O --stack_limit=32G -o $(TARGET) -q -f portage-ng.pl -p portage=${BUILDDIR} -g main --stand_alone=true -c portage-ng.pl

# Install the binary under PREFIX, assets under share, state under /var/lib.
install:
	$(SUDO) mkdir -p $(PREFIX)/bin $(SHARE)/Documentation $(STATEDIR)/Knowledge
	$(SUDO) cp $(TARGET) $(PREFIX)/bin/portage-ng
	$(SUDO) cp -R Documentation/Assets Documentation/Images $(SHARE)/Documentation/
	$(SUDO) cp -R Source $(SHARE)/
	$(SUDO) rm -rf $(SHARE)/Source/Config/Private

# Run PLUnit tests.
test:
	printf '%s\n' \
	  "load_files(portage('Source/Test/unittest'), [if(true)])." \
	  "run_tests." \
	  "halt." | \
	  ./Source/Application/Wrapper/portage-ng-dev --mode standalone --shell

# Run the standalone ledger PLUnit suite. Does not load the Gentoo tree.
test-ledger:
	swipl -q -g "load_files('Ledger/Test/ledgertest.pl', [if(true)]), run_tests, halt." -t "halt(1)"

# Run overlay regression tests (requires loaded overlay repository).
test-overlay:
	printf '%s\n' \
	  "loader:load_test_modules." \
	  "test:run(cases)." \
	  "halt." | \
	  ./Source/Application/Wrapper/portage-ng-dev --mode standalone --shell

# Run PLUnit + overlay suites under library(prolog_coverage) and report clause coverage.
coverage:
	swipl --stack-limit=4G \
	  -f portage-ng.pl \
	  -p portage=$(BUILDDIR) \
	  -Dverbose_autoload=false \
	  -g "load_modules(common), load_modules(standalone), load_files(portage('Source/Test/coverage'), [if(true)]), (coverage_run -> halt(0) ; halt(1))" \
	  -t 'halt(2)'

# Build the native Unix-socket IPC client (C++ prototype).
ipcclient:
	$(CXX) $(IPCCLIENT_CXXFLAGS) $(IPCCLIENT_LDFLAGS) -o $(IPCCLIENT) $(IPCCLIENT_SRC)

# Remove built binaries and the compiled module cache.
clean:
	rm -f $(TARGET) $(IPCCLIENT)
	rm -rf Build

# Generate local CA and per-host TLS certificates (make certs HOST=mac-pro.local).
certs:
	sh $(CERTDIR)/Scripts/generate.sh $(HOST)
	@if [ ! -f $(CERTDIR)/passwordfile ]; then \
	  echo "NOTE: $(CERTDIR)/passwordfile missing."; \
	  echo "  Set Source/Config/Private/passwords.pl then: make passwordfile"; \
	fi

# Derive Certificates/passwordfile from Source/Config/Private/passwords.pl.
passwordfile:
	sh $(CERTDIR)/Scripts/digestpassword.sh

# Check TLS certificate expiry for all hosts.
certs-check:
	@sh $(CERTDIR)/Scripts/generate.sh --check

# Renew expired or expiring TLS certificates.
certs-renew:
	sh $(CERTDIR)/Scripts/generate.sh --renew
