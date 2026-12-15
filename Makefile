# --- Swift Testing toolchain wiring -----------------------------------------------------------
# A Command Line Tools-only install ships Swift Testing but doesn't wire it into SwiftPM's test
# build, so load its macro plugin and add the rpaths. Under Xcode the plugin isn't there and
# TEST_FLAGS stays empty.
DEVDIR          := $(shell xcode-select -p 2>/dev/null)
TESTING_PLUGIN  := $(DEVDIR)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
TESTING_FWK     := $(DEVDIR)/Library/Developer/Frameworks
TESTING_INTEROP := $(DEVDIR)/Library/Developer/usr/lib

ifeq ($(wildcard $(TESTING_PLUGIN)),)
  TEST_FLAGS :=
else
  TEST_FLAGS := -Xswiftc -load-plugin-library -Xswiftc $(TESTING_PLUGIN) \
                -Xlinker -rpath -Xlinker $(TESTING_FWK) \
                -Xlinker -rpath -Xlinker $(TESTING_INTEROP)
endif

# --- Linker search-path noise -------------------------------------------------------------------
# On a CLT-only install SwiftPM passes `-F`/`-L` search paths into Xcode's Developer subtree on every
# link, and ld warns once per target. Only those lines are filtered, and only on stderr: stdout keeps
# its tty, and a redirect rather than a pipe keeps the exit status. `>(...)` needs bash.
SHELL   := /bin/bash
LD_NOISE = ld: warning: search path '$(DEVDIR)/Developer/.*' not found
QUIET    = 2> >(grep -vE "$(LD_NOISE)" >&2)

.PHONY: build test example clean app icon zip dist install uninstall print-version \
        demo demo-take demo-render demo-studio
build:
	swift build $(QUIET)

test:
	swift test $(TEST_FLAGS) $(QUIET)

# --- The golden config file ----------------------------------------------------------------------
# `config.example.toml` is written by the test that pins it, run with `EMIRA_UPDATE_GOLDEN`, so there's
# no second rendering of the schema. Nothing in CI sets it: `make test` only checks.
example:
	EMIRA_UPDATE_GOLDEN=1 swift test $(TEST_FLAGS) \
		--filter theGeneratedDocumentIsTheGoldenFile $(QUIET)
	@git --no-pager diff --stat -- config.example.toml

clean:
	swift package clean
	rm -rf $(DIST)

# --- Version -------------------------------------------------------------------------------------
GIT_DESCRIBE := $(shell git describe --tags --match 'v[0-9]*' --dirty 2>/dev/null)
VERSION      ?= $(if $(GIT_DESCRIBE),$(patsubst v%,%,$(GIT_DESCRIBE)),0.0.0)
BUILD        ?= $(shell git rev-list --count HEAD 2>/dev/null || echo 0)

print-version:
	@echo $(VERSION)

# --- emira.app ---------------------------------------------------------------------------------
# The CLI rides along at `Contents/MacOS/emira`, so a machine has one copy of the wire protocol and a
# CLI never talks to a daemon from another build. The Homebrew cask's `binary` stanza puts it on $PATH.
#
# Signed with the self-signed `emira` certificate when it's in the login keychain, ad hoc otherwise; a
# real identity also turns on the hardened runtime. The CLI is signed before the bundle, whose
# signature seals everything in `Contents`.
APP_NAME := emira
DIST     := dist
BUNDLE   := $(DIST)/$(APP_NAME).app
CONTENTS := $(BUNDLE)/Contents
RELEASE  := .build/release

# By hash, since codesign matches a name as a substring.
ifeq ($(origin CODESIGN_IDENTITY),undefined)
  EMIRA_CERT        := $(shell security find-identity -p codesigning 2>/dev/null | awk '/"emira"/ { print $$2; exit }')
  CODESIGN_IDENTITY := $(or $(EMIRA_CERT),-)
  TIMESTAMP         := --timestamp=none
else
  TIMESTAMP         := --timestamp
endif

ifeq ($(CODESIGN_IDENTITY),-)
  SIGN_FLAGS :=
else
  SIGN_FLAGS := --options runtime $(TIMESTAMP)
endif

# --- The app icon --------------------------------------------------------------------------------
# `actool` comes with Xcode, not the Command Line Tools, so without it the bundle builds with no icon.
# `xcrun --find` is the probe, since `/usr/bin/actool` exists either way. Its partial plist goes unused
# (`Info.plist` names the icon), and the legacy `.icns` it always writes is deleted: macOS 26 doesn't
# read it.
ICON   := Resources/$(APP_NAME).icon
ACTOOL := $(shell xcrun --find actool 2>/dev/null)

# Absolute paths only: actool hands the work to `ibtoold`, a daemon shared across checkouts, which
# resolves a relative path against its own working directory.
icon:
ifeq ($(ACTOOL),)
	@echo "warning: no actool — needs Xcode, not Command Line Tools. Bundle gets no icon."
else
	@$(ACTOOL) $(abspath $(ICON)) --compile $(abspath $(CONTENTS)/Resources) \
		--app-icon $(APP_NAME) --include-all-app-icons \
		--platform macosx --target-device mac \
		--minimum-deployment-target 26.0 --development-region en \
		--output-partial-info-plist $(abspath $(DIST)/icon-partial.plist) \
		--output-format human-readable-text --notices --warnings --errors
	@rm -f $(CONTENTS)/Resources/$(APP_NAME).icns
endif

app:
	swift build -c release $(QUIET)
	rm -rf $(BUNDLE)
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp Resources/Info.plist $(CONTENTS)/Info.plist
	@$(MAKE) --no-print-directory icon
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" \
	                        -c "Set :CFBundleVersion $(BUILD)" $(CONTENTS)/Info.plist
	cp $(RELEASE)/emira-daemon $(CONTENTS)/MacOS/emira-daemon
	cp $(RELEASE)/emira        $(CONTENTS)/MacOS/emira
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(SIGN_FLAGS) $(CONTENTS)/MacOS/emira
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(SIGN_FLAGS) $(BUNDLE)
	@echo "built $(BUNDLE) — version $(VERSION) ($(BUILD))"

# --- The release archive -------------------------------------------------------------------------
# `ditto`, not `zip`, which mangles symlinks, xattrs and the signature. `zip` doesn't depend on `app`:
# notarization runs between them, and a re-sign would discard the stapled ticket.
ZIP_NAME ?= $(APP_NAME)-$(VERSION).zip
ZIP      := $(DIST)/$(ZIP_NAME)

zip:
	rm -f $(ZIP)
	ditto -c -k --keepParent $(BUNDLE) $(ZIP)
	@shasum -a 256 $(ZIP)

dist: app zip

# The login item records the bundle's path, so it has to be in /Applications, not a build directory.
install: app
	rm -rf /Applications/$(APP_NAME).app
	cp -R $(BUNDLE) /Applications/
	@echo "installed /Applications/$(APP_NAME).app — launch it; it asks for the grants it needs"

uninstall:
	rm -rf /Applications/$(APP_NAME).app

# --- The demo video ------------------------------------------------------------------------------
# A take borrows the desktop and the keyboard for about a minute.
DEMO     := .github/demo
TAPE     ?= readme
CUT      ?= $(TAPE)
DIRECTOR := $(DEMO)/director/.build/release/director

demo: demo-take demo-render

demo-take:
	swift build -c release $(QUIET)
	swift build -c release --package-path $(DEMO)/director $(QUIET)
	$(DIRECTOR) $(DEMO)/tapes/$(TAPE).tape

# `npm ci` only when the lockfile changes: it empties node_modules, and the browser Remotion
# downloads to render with lives there.
STUDIO_MODULES := $(DEMO)/studio/node_modules/.package-lock.json

$(STUDIO_MODULES): $(DEMO)/studio/package-lock.json
	cd $(DEMO)/studio && npm ci --silent

demo-render: $(STUDIO_MODULES)
	cd $(DEMO)/studio && npx remotion render src/index.ts $(CUT) out/$(CUT)-master.mp4 && \
		./encode.sh out/$(CUT)-master.mp4 out/$(CUT).webp

demo-studio: $(STUDIO_MODULES)
	cd $(DEMO)/studio && npx remotion studio src/index.ts
