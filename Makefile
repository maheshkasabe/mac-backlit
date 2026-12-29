APP_NAME := MacBacklit
BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
MACOS_DIR := $(APP_BUNDLE)/Contents/MacOS
INSTALL_APP := $(HOME)/Applications/$(APP_NAME).app
AGENT_PLIST := $(HOME)/Library/LaunchAgents/com.mahesh.macbacklit.plist
SIGN_ID ?= Apple Development: Mahesh Kasbe (947HMW8QPY)

.PHONY: all build install uninstall run clean

all: build

build:
	mkdir -p "$(MACOS_DIR)"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	swiftc -O -framework AppKit -framework ApplicationServices -framework IOKit Sources/main.swift -o "$(MACOS_DIR)/$(APP_NAME)"
	codesign -s "$(SIGN_ID)" --force --deep --timestamp=none "$(APP_BUNDLE)"

install: build
	mkdir -p "$(HOME)/Applications" "$(HOME)/Library/LaunchAgents"
	rm -rf "$(INSTALL_APP)"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_APP)"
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
