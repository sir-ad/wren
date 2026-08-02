# claude-voice — build & install the macOS menu-bar app
#
#   make install   build ClaudeVoice.app and install it to /Applications

.PHONY: app install clean

app:
	cd macapp && ./build.sh

install: app
	rm -rf /Applications/ClaudeVoice.app
	cp -R macapp/ClaudeVoice.app /Applications/
	open /Applications/ClaudeVoice.app
	@echo "✓ ClaudeVoice installed."
	@echo "  First run: grant Microphone + Accessibility (System Settings →"
	@echo "  Privacy & Security), then relaunch the app."

clean:
	rm -rf macapp/.build macapp/ClaudeVoice.app
