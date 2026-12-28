# Claude Apple Bridges — Makefile
# Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
#
# Usage:
#   make install           Install all bridges to ~/.claude/
#   make install-reminders Install only reminders-bridge
#   make install-calendar  Install only calendar-bridge
#   make install-contacts  Install only contacts-bridge
#   make install-notes     Install only notes-bridge
#   make install-mail      Install only mail-bridge
#   make install-tmux      Install only tmux-bridge
#   make install-messages  Install only messages-bridge
#   make install-calls     Install only calls-bridge (call history, read-only)
#   make install-skills    Install skills to ~/.claude/skills/apple-bridges/
#   make install-mcp       Install the MCP server for Claude Desktop (optional)
#   make test              Run smoke tests (triggers permission dialogs on first run)
#   make clean             Remove compiled binaries from ~/.claude/

INSTALL_DIR := $(HOME)/.claude
PLIST_DIR   := /tmp
CODESIGN_IDENTITY ?= -

.PHONY: install install-reminders install-calendar install-contacts install-notes install-mail install-tmux install-messages install-calls install-skills install-mcp test clean

SKILLS_DIR := $(INSTALL_DIR)/skills/apple-bridges

install: install-reminders install-contacts install-calendar install-notes install-mail install-tmux install-messages install-calls install-skills
	@echo ""
	@echo "✅ All bridges installed to $(INSTALL_DIR)"
	@echo ""
	@echo "Next: run each binary once to grant permissions:"
	@echo "  ~/.claude/reminders-bridge lists"
	@echo "  ~/.claude/calendar-bridge today"
	@echo "  ~/.claude/contacts-bridge search test"
	@echo "  ~/.claude/notes-bridge accounts"
	@echo "  ~/.claude/mail-bridge accounts"
	@echo "  ~/.claude/tmux-bridge sessions"
	@echo "  ~/.claude/messages-bridge chats   (needs Full Disk Access)"
	@echo "  ~/.claude/calls-bridge recent     (needs Full Disk Access)"

install-skills:
	@echo "→ Installing skills..."
	@mkdir -p $(SKILLS_DIR)
	@cp skills/apple-bridges/*.md $(SKILLS_DIR)/
	@echo "  ✓ Skills installed to $(SKILLS_DIR)"

install-mcp:
	@echo "→ Building apple-bridges-mcp..."
	swiftc -O apple-bridges-mcp.swift -o $(INSTALL_DIR)/apple-bridges-mcp
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.apple-bridges-mcp $(INSTALL_DIR)/apple-bridges-mcp
	@echo "  ✓ apple-bridges-mcp installed"
	@echo ""
	@echo "Next: add it to ~/Library/Application Support/Claude/claude_desktop_config.json and restart Claude Desktop:"
	@echo '  "mcpServers": { "apple-bridges": { "command": "$(INSTALL_DIR)/apple-bridges-mcp" } }'

install-calls:
	@echo "→ Building calls-bridge..."
	@printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>NSContactsUsageDescription</key><string>Claude Code needs access to Contacts to show caller names.</string></dict></plist>' > $(PLIST_DIR)/calls-info.plist
	swiftc -O calls-bridge.swift -o $(INSTALL_DIR)/calls-bridge \
	  -framework Contacts -lsqlite3 \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(PLIST_DIR)/calls-info.plist
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.calls-bridge $(INSTALL_DIR)/calls-bridge
	@echo "  ✓ calls-bridge installed (read-only; needs Full Disk Access)"

install-messages:
	@echo "→ Building messages-bridge..."
	@printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>NSContactsUsageDescription</key><string>Claude Code needs access to Contacts to show sender names for messages.</string></dict></plist>' > $(PLIST_DIR)/messages-info.plist
	swiftc -O messages-bridge.swift -o $(INSTALL_DIR)/messages-bridge \
	  -framework Contacts -lsqlite3 \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(PLIST_DIR)/messages-info.plist
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.messages-bridge $(INSTALL_DIR)/messages-bridge
	@echo "  ✓ messages-bridge installed (reading chat.db needs Full Disk Access)"

install-tmux:
	@echo "→ Building tmux-bridge..."
	swiftc tmux-bridge.swift -o $(INSTALL_DIR)/tmux-bridge
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.tmux-bridge $(INSTALL_DIR)/tmux-bridge
	@echo "  ✓ tmux-bridge installed"

install-reminders:
	@echo "→ Building reminders-bridge..."
	@printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>NSRemindersFullAccessUsageDescription</key><string>Claude Code needs access to Reminders to manage tasks.</string></dict></plist>' > $(PLIST_DIR)/reminders-info.plist
	swiftc reminders-bridge.swift -o $(INSTALL_DIR)/reminders-bridge \
	  -framework EventKit \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(PLIST_DIR)/reminders-info.plist
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.reminders-bridge $(INSTALL_DIR)/reminders-bridge
	@echo "  ✓ reminders-bridge installed"

install-contacts:
	@echo "→ Building contacts-bridge..."
	@printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>NSContactsUsageDescription</key><string>Claude Code needs access to Contacts to look up and manage contacts.</string></dict></plist>' > $(PLIST_DIR)/contacts-info.plist
	swiftc contacts-bridge.swift -o $(INSTALL_DIR)/contacts-bridge \
	  -framework Contacts \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(PLIST_DIR)/contacts-info.plist
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.contacts-bridge $(INSTALL_DIR)/contacts-bridge
	@echo "  ✓ contacts-bridge installed"

install-calendar:
	@echo "→ Building calendar-bridge..."
	@printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>NSCalendarsFullAccessUsageDescription</key><string>Claude Code needs access to Calendar to schedule and view events.</string></dict></plist>' > $(PLIST_DIR)/calendar-info.plist
	swiftc calendar-bridge.swift -o $(INSTALL_DIR)/calendar-bridge \
	  -framework EventKit \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(PLIST_DIR)/calendar-info.plist
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.calendar-bridge $(INSTALL_DIR)/calendar-bridge
	@echo "  ✓ calendar-bridge installed"

install-notes:
	@echo "→ Building notes-bridge..."
	swiftc notes-bridge.swift -o $(INSTALL_DIR)/notes-bridge
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.notes-bridge $(INSTALL_DIR)/notes-bridge
	@echo "  ✓ notes-bridge installed"

install-mail:
	@echo "→ Building mail-bridge..."
	swiftc mail-bridge.swift -o $(INSTALL_DIR)/mail-bridge
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier com.claude.mail-bridge $(INSTALL_DIR)/mail-bridge
	@echo "  ✓ mail-bridge installed"

test:
	@echo "Running integration tests (may trigger permission dialogs on first run)..."
	@bash test.sh

clean:
	rm -f $(INSTALL_DIR)/reminders-bridge
	rm -f $(INSTALL_DIR)/calendar-bridge
	rm -f $(INSTALL_DIR)/contacts-bridge
	rm -f $(INSTALL_DIR)/notes-bridge
	rm -f $(INSTALL_DIR)/mail-bridge
	rm -f $(INSTALL_DIR)/tmux-bridge
	rm -f $(INSTALL_DIR)/messages-bridge
	rm -f $(INSTALL_DIR)/calls-bridge
	rm -f $(INSTALL_DIR)/apple-bridges-mcp
	@echo "Removed all bridges from $(INSTALL_DIR)"
