# Builds and tests git-url-rfc: the C library with cc alone, the Swift
# package and the Internet-Draft. The app which claims git: URLs is
# Switchboard, in its own repository.  POSIX make.
#
#     make                     build c/test-git-url, and compile_flags.txt for
#                              clangd, from the flags below
#     make test                build it and run it over Fixtures/
#     make test-cxx            build it as C++ and run that over Fixtures/,
#                              to show the header and source work from C++
#     make swift               build the Swift package: GitURL and git-url
#     make swift-test          run the fixtures through the Swift wrapper
#     make check               test, test-cxx and swift-test
#     make linux               on Linux: test and test-cxx with clang, and
#                              swift-test, all into .build/linux, so a
#                              folder shared with macOS keeps both builds
#     make orb                 make linux in an OrbStack machine, ubuntu or
#                              ORB_MACHINE, which sees this folder at the
#                              same path
#     make orb-setup           dry run: print the plan to install make in
#                              that machine, as root
#     make orb-setup GO=YES    run that plan
#     make draft               render the Internet-Draft as text and HTML,
#                              with kramdown-rfc and xml2rfc
#     make install             dry run: build git-url for release and print
#                              the plan to install it in /usr/local/bin,
#                              or PREFIX=/another/prefix
#     make install GO=YES      run that plan
#     make uninstall           dry run: print the plan to remove it
#     make uninstall GO=YES    run that plan
#     make clean
#
# The variables can be given on the command line; WARNINGS always applies,
# so after `make clean`, `make CC=c++ CFLAGS=-xc++ test` is a C++ build too.
# install, uninstall and orb-setup change the system, so each prints its
# plan, a script with every path literal, and runs it with sh -e -x only
# with GO=YES.  install and uninstall build as you and put sudo in the plan
# only where the folder isn't yours to write, so don't run make with sudo.

.POSIX:
.PHONY: all test test-cxx swift swift-test check linux orb orb-setup draft \
	install uninstall clean

# The C library and its test helper
CC = cc
CFLAGS = -std=c99 -O2 -Wdeclaration-after-statement -Wstrict-prototypes \
	-Wold-style-definition
CXX = c++
CXXFLAGS = -xc++ -std=c++11 -O2
WARNINGS = -Wall -Wextra -Werror -pedantic -Wvla
INCLUDES = -ISources/CGitURL/include

SOURCES = Sources/CGitURL/git-url.c c/test-git-url.c
HEADERS = Sources/CGitURL/include/git-url.h
TOOL = c/test-git-url
TOOL_CXX = c/test-git-url-cxx

# The Swift package
SWIFT = swift
SWIFTFLAGS =

# Linux, which has no cc unless a compiler package is installed: swiftly's
# clang, which the Swift toolchain brings anyway
LINUX_CC = clang
LINUX_CXX = clang++
LINUX_BUILD = .build/linux
ORB = orb
ORB_MACHINE = ubuntu

GO = NO

# Where git-url is installed; PREFIX must be an absolute path
PREFIX = /usr/local
BINDIR = $(PREFIX)/bin

# The Internet-Draft
DRAFT = draft-git-uri-scheme
KRAMDOWN_RFC = kramdown-rfc
XML2RFC = xml2rfc

all: $(TOOL) compile_flags.txt

# One step, compiling and linking, so that CFLAGS=-xc++ applies to the
# sources and not to object files.
$(TOOL): $(SOURCES) $(HEADERS)
	$(CC) $(CFLAGS) $(WARNINGS) $(INCLUDES) -o $@ $(SOURCES)

$(TOOL_CXX): $(SOURCES) $(HEADERS)
	$(CXX) $(CXXFLAGS) $(WARNINGS) $(INCLUDES) -o $@ $(SOURCES)

# clangd's flags, the C build's without -Werror; -xc first, so it reads the
# header as C too
compile_flags.txt: Makefile
	printf '%s\n' -xc $(CFLAGS) $(INCLUDES) $(WARNINGS) | \
		grep -v '^-Werror$$' > $@

test: $(TOOL)
	./$(TOOL) run-fixtures Fixtures

test-cxx: $(TOOL_CXX)
	./$(TOOL_CXX) run-fixtures Fixtures

swift:
	$(SWIFT) build $(SWIFTFLAGS)

swift-test:
	$(SWIFT) test $(SWIFTFLAGS)

check: test test-cxx swift-test

linux:
	mkdir -p $(LINUX_BUILD)
	$(MAKE) CC=$(LINUX_CC) CXX=$(LINUX_CXX) TOOL=$(LINUX_BUILD)/test-git-url \
		TOOL_CXX=$(LINUX_BUILD)/test-git-url-cxx test test-cxx
	$(SWIFT) test --scratch-path $(LINUX_BUILD) $(SWIFTFLAGS)

orb:
	$(ORB) -m $(ORB_MACHINE) sh -c 'cd "$$1" && make linux' sh "$$(pwd)"

orb-setup:
	@if $(ORB) -m $(ORB_MACHINE) sh -c 'command -v make' > /dev/null; then \
		echo "make: $(ORB_MACHINE) already has make, nothing to do"; exit 0; \
	fi; \
	ROOT=$$(pwd) GO='$(GO)' PLAN_NAME=make-orb-setup PLAN_AGAIN='run make orb-setup GO=YES'; \
	. bin/plan.sh; \
	plan_init; \
	plan $(ORB) -m '$(ORB_MACHINE)' -u root apt-get install -y make; \
	plan_finish

draft: $(DRAFT).txt $(DRAFT).html

$(DRAFT).xml: $(DRAFT).md
	$(KRAMDOWN_RFC) $(DRAFT).md > $@

$(DRAFT).txt: $(DRAFT).xml
	$(XML2RFC) --text -o $@ $(DRAFT).xml

$(DRAFT).html: $(DRAFT).xml
	$(XML2RFC) --html -o $@ $(DRAFT).xml

# The plan uses sudo when the nearest folder that exists, BINDIR or one above
# it, isn't writable.
install:
	$(SWIFT) build -c release --product git-url $(SWIFTFLAGS)
	@ROOT=$$(pwd) GO='$(GO)' PLAN_NAME=make-install PLAN_AGAIN='run make install GO=YES'; \
	PREFIX='$(PREFIX)' BINDIR='$(BINDIR)'; \
	. bin/plan.sh; \
	plan_init; \
	plan_target "$$BINDIR/git-url" "$$PREFIX"; \
	DIR=$$BINDIR; while [ ! -e "$$DIR" ]; do DIR=$$(dirname "$$DIR"); done; \
	SUDO=; [ -w "$$DIR" ] || SUDO=sudo; \
	plan $$SUDO install -d "$$BINDIR"; \
	plan $$SUDO install -m 755 "$$ROOT/.build/release/git-url" "$$BINDIR/git-url"; \
	plan_finish

uninstall:
	@ROOT=$$(pwd) GO='$(GO)' PLAN_NAME=make-uninstall PLAN_AGAIN='run make uninstall GO=YES'; \
	PREFIX='$(PREFIX)' BINDIR='$(BINDIR)'; \
	. bin/plan.sh; \
	plan_init; \
	plan_target "$$BINDIR/git-url" "$$PREFIX"; \
	if [ ! -e "$$BINDIR/git-url" ]; then \
		echo "make: no $$BINDIR/git-url, nothing to do"; exit 0; \
	fi; \
	SUDO=; [ -w "$$BINDIR" ] || SUDO=sudo; \
	plan $$SUDO rm -f "$$BINDIR/git-url"; \
	plan_finish

clean:
	rm -f $(TOOL) $(TOOL_CXX) $(LINUX_BUILD)/test-git-url \
		$(LINUX_BUILD)/test-git-url-cxx compile_flags.txt $(DRAFT).xml \
		$(DRAFT).txt $(DRAFT).html
