.PHONY: build app run test qa gallery clean install

# With Command Line Tools only (no Xcode), SwiftPM does not find the swift-testing macro plugin.
CLT_TESTING_PLUGINS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
TEST_FLAGS := $(if $(and $(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)),$(wildcard $(CLT_TESTING_PLUGINS))),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS),)

build:
	swift build

app:
	./scripts/bundle.sh release

run: app
	open build.noindex/VibeNotch.app

test:
	swift test $(TEST_FLAGS)

# End-to-end check of the release app (isolated, out of the way; report in build.noindex/qa-report).
qa: app
	./scripts/qa.sh

# One window with the main states of the notch, its events and the open panel (made-up data).
gallery: app
	open -n build.noindex/VibeNotch.app --args --gallery

install: app
	rm -rf /Applications/VibeNotch.app && cp -R build.noindex/VibeNotch.app /Applications/

clean:
	rm -rf .build build.noindex
