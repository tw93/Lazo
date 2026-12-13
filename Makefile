.PHONY: build test check check-privacy app install clean

CONFIG ?= release
APP_DEST ?= /Applications/Lazo.app
CLI_DEST ?= $(HOME)/.local/bin/lazo

build:
	swift build -c $(CONFIG)

test:
	swift test

check: check-privacy
	plutil -lint assets/l10n/*.lproj/Localizable.strings
	swift test

check-privacy:
	./scripts/check-privacy.sh

app:
	./scripts/bundle-app.sh dist/Lazo.app $(CONFIG)

install:
	./scripts/bundle-app.sh "$(APP_DEST)" $(CONFIG)
	@mkdir -p "$(dir $(CLI_DEST))"
	cp -f "$$(swift build -c $(CONFIG) --show-bin-path)/lazo" "$(CLI_DEST)"
	chmod +x "$(CLI_DEST)"
	@echo "Installed app: $(APP_DEST)"
	@echo "Installed CLI: $(CLI_DEST)"

clean:
	rm -rf .build dist
