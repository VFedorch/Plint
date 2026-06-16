APP_NAME    := Plint
BUNDLE_ID   := com.vfedorch.plint
SIGN_ID     := Plint Dev

# Source layout (modern flat).
SRC_DIR     := Sources
RES_DIR     := Resources
HLP_DIR     := Helpers

BUILD_DIR   := build
OBJ_DIR     := $(BUILD_DIR)/obj
APP_BUNDLE  := $(BUILD_DIR)/$(APP_NAME).app
CONTENTS    := $(APP_BUNDLE)/Contents
MACOS_DIR   := $(CONTENTS)/MacOS
RESOURCES   := $(CONTENTS)/Resources
FRAMEWORKS_DIR := $(CONTENTS)/Frameworks
HELPER_DIR  := $(RESOURCES)/MediaHelper
EXECUTABLE  := $(MACOS_DIR)/$(APP_NAME)
PLIST_SRC   := $(RES_DIR)/Info.plist
PLIST_DST   := $(CONTENTS)/Info.plist
ICON_SRC    := $(RES_DIR)/Plint.icns
ICON_DST    := $(RESOURCES)/Plint.icns

# Main app sources (under $(SRC_DIR)).
SOURCES     := $(SRC_DIR)/main.m \
               $(wildcard $(SRC_DIR)/Core/*.m) \
               $(wildcard $(SRC_DIR)/Media/*.m) \
               $(wildcard $(SRC_DIR)/Browser/*.m) \
               $(wildcard $(SRC_DIR)/Launcher/*.m) \
               $(wildcard $(SRC_DIR)/SystemMonitor/*.m) \
               $(wildcard $(SRC_DIR)/Calendar/*.m) \
               $(wildcard $(SRC_DIR)/Docker/*.m) \
               $(wildcard $(SRC_DIR)/Clipboard/*.m) \
               $(wildcard $(SRC_DIR)/Snippets/*.m)
OBJECTS     := $(patsubst %.m,$(OBJ_DIR)/%.o,$(SOURCES))

# Include both the umbrella ("Core/Foundation.h" style) and per-module
# ("Foundation.h" style) — the codebase mixes both forms.
CFLAGS      := -fobjc-arc -Wall -Wextra -O2 -fmodules \
               -I$(SRC_DIR) \
               -I$(SRC_DIR)/Core -I$(SRC_DIR)/Media -I$(SRC_DIR)/Browser \
               -I$(SRC_DIR)/Launcher -I$(SRC_DIR)/SystemMonitor \
               -I$(SRC_DIR)/Calendar \
               -I$(SRC_DIR)/Docker \
               -I$(SRC_DIR)/Clipboard \
               -I$(SRC_DIR)/Snippets
FRAMEWORKS  := -framework Cocoa -framework ApplicationServices -framework Carbon \
                -framework ScriptingBridge -framework IOKit -framework CoreWLAN \
                -framework ScreenCaptureKit

# Helper dylib — loaded into /usr/bin/perl via DynaLoader.
HELPER_SRC      := $(HLP_DIR)/MediaHelper/helper.m
HELPER_DYLIB    := $(HELPER_DIR)/libMediaHelper.dylib
HELPER_PL_SRC   := $(HLP_DIR)/MediaHelper/run.pl
HELPER_PL_DST   := $(HELPER_DIR)/run.pl
HELPER_CFLAGS   := -fobjc-arc -Wall -Wextra -O2 -fmodules
HELPER_LDFLAGS  := -dynamiclib -framework Foundation -framework AppKit

.PHONY: all clean run sign rebuild helper

all: $(EXECUTABLE) $(PLIST_DST) $(ICON_DST) helper sign

helper: $(HELPER_DYLIB) $(HELPER_PL_DST)

$(EXECUTABLE): $(OBJECTS) | $(MACOS_DIR)
	clang $(CFLAGS) $(FRAMEWORKS) $(OBJECTS) -o $@

# Pattern rule — preserves source dir structure under $(OBJ_DIR).
$(OBJ_DIR)/%.o: %.m
	@mkdir -p $(dir $@)
	clang $(CFLAGS) -c $< -o $@

$(PLIST_DST): $(PLIST_SRC) | $(CONTENTS)
	cp $< $@

$(ICON_DST): $(ICON_SRC) | $(RESOURCES)
	cp $< $@

$(MACOS_DIR):
	@mkdir -p $@

$(CONTENTS):
	@mkdir -p $@

$(RESOURCES):
	@mkdir -p $@

$(HELPER_DIR):
	@mkdir -p $@

# Build the dylib that perl will load. install_name uses @rpath so it can
# move with the bundle. The dylib gets its own signature so SIP/translocation
# don't reject it when perl tries to load it.
$(HELPER_DYLIB): $(HELPER_SRC) | $(HELPER_DIR)
	clang $(HELPER_CFLAGS) $(HELPER_LDFLAGS) \
	      -install_name @rpath/libMediaHelper.dylib \
	      $(HELPER_SRC) -o $@
	codesign --force --sign "$(SIGN_ID)" --identifier $(BUNDLE_ID).helper $@

$(HELPER_PL_DST): $(HELPER_PL_SRC) | $(HELPER_DIR)
	cp $< $@
	chmod +x $@

# Ad-hoc codesign — required so TCC (Accessibility) can identify the binary.
sign: $(EXECUTABLE) $(PLIST_DST) helper
	codesign --force --sign "$(SIGN_ID)" --identifier $(BUNDLE_ID) $(APP_BUNDLE)

run: all
	@# Direct exec — fine for quick dev iteration, but TCC will attribute
	@# Apple-Event requests to the parent shell process (Terminal / VS Code),
	@# which breaks SB calls to apps that aren't already allowed there.
	@# Use `make launch` instead when testing browser/media TCC flows.
	$(EXECUTABLE)

# Launch via Launch Services so TCC sees `com.vfedorch.plint` as the
# requester (and shows the prompt under Plint, not the parent shell).
# Logs are redirected to /tmp/plint.log automatically when no TTY is
# attached (see RedirectLogsIfNoTTY in main.m).
.PHONY: launch
launch: all
	@pkill -x Plint 2>/dev/null || true
	@rm -f /tmp/plint.log
	@touch /tmp/plint.log
	open -n $(APP_BUNDLE)
	@echo ""
	@echo "── tailing /tmp/plint.log (Ctrl-C exits tail; app keeps running) ──"
	@echo "── kill app:  pkill -x Plint ──"
	@echo ""
	@sleep 0.5
	@if ! pgrep -x Plint >/dev/null; then \
	    echo "!! Plint process not running — likely crashed at launch"; \
	    echo "!! check Console.app, or run: log show --predicate 'process == \"Plint\"' --last 1m"; \
	fi
	tail -f /tmp/plint.log

rebuild: clean all

clean:
	rm -rf $(BUILD_DIR)

# Convenience target: run the helper standalone (Phase 1 sanity check).
# Usage:  make helper-test
# Then switch tracks in Spotify/Music and watch JSON appear.
# /usr/bin/perl is a hardened binary and rejects relative dlopen paths,
# so we resolve both arguments to absolute via $(abspath ...).
.PHONY: helper-test
helper-test: helper
	/usr/bin/perl $(abspath $(HELPER_PL_DST)) $(abspath $(HELPER_DYLIB)) loop
