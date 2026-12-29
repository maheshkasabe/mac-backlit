APP_NAME := MacBacklit
BUILD_DIR := build
DIST_DIR := dist
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
DIST_APP := $(DIST_DIR)/$(APP_NAME).app
MACOS_DIR := $(APP_BUNDLE)/Contents/MacOS
RESOURCES_DIR := $(APP_BUNDLE)/Contents/Resources
INSTALL_APP := $(HOME)/Applications/$(APP_NAME).app
AGENT_PLIST := $(HOME)/Library/LaunchAgents/com.mahesh.macbacklit.plist
SIGN_ID ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $$2; exit}')
ifeq ($(strip $(SIGN_ID)),)
SIGN_ID := -
endif

.PHONY: all build dist install install-source install-prebuilt uninstall run clean

all: build

build:
	mkdir -p "$(MACOS_DIR)" "$(RESOURCES_DIR)"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	cp Resources/AppIcon.icns "$(RESOURCES_DIR)/AppIcon.icns"
	swiftc -O -framework AppKit -framework ApplicationServices -framework IOKit Sources/main.swift -o "$(MACOS_DIR)/$(APP_NAME)"
	codesign -s "$(SIGN_ID)" --force --deep --timestamp=none "$(APP_BUNDLE)"

dist: build
	mkdir -p "$(DIST_DIR)"
	rm -rf "$(DIST_APP)"
	cp -R "$(APP_BUNDLE)" "$(DIST_APP)"

install: install-source

install-source: build
	$(MAKE) install-app APP_TO_INSTALL="$(APP_BUNDLE)"

install-prebuilt:
	@test -d "$(DIST_APP)" || (echo "Missing $(DIST_APP). Build it with: make dist" && exit 1)
	$(MAKE) install-app APP_TO_INSTALL="$(DIST_APP)"

install-app:
	mkdir -p "$(HOME)/Applications" "$(HOME)/Library/LaunchAgents"
	rm -rf "$(INSTALL_APP)"
	cp -R "$(APP_TO_INSTALL)" "$(INSTALL_APP)"
	sed "s|__APP_PATH__|$(INSTALL_APP)/Contents/MacOS/$(APP_NAME)|g" LaunchAgent.plist > "$(AGENT_PLIST)"
	launchctl bootout gui/$$(id -u)/com.mahesh.macbacklit >/dev/null 2>&1 || true
	killall MacBacklit >/dev/null 2>&1 || true
	launchctl bootstrap gui/$$(id -u) "$(AGENT_PLIST)"
	launchctl enable gui/$$(id -u)/com.mahesh.macbacklit

uninstall:
	launchctl bootout gui/$$(id -u)/com.mahesh.macbacklit >/dev/null 2>&1 || true
	rm -f "$(AGENT_PLIST)"
	rm -rf "$(INSTALL_APP)"

run: build
	open "$(APP_BUNDLE)"

clean:
	rm -rf "$(BUILD_DIR)"
