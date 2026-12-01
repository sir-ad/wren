# app — build & install the macOS menu-bar app
#
#   make install   build Wren.app and install it to /Applications

.PHONY: app install clean

app:
	cd macapp && ./build.sh

install: app
	rm -rf /Applications/Wren.app
	cp -R macapp/Wren.app /Applications/
	open /Applications/Wren.app
	@echo "✓ Wren installed."
	@echo "  First run: grant Microphone + Accessibility (System Settings →"
	@echo "  Privacy & Security), then relaunch the app."

clean:
	rm -rf macapp/.build macapp/Wren.app
