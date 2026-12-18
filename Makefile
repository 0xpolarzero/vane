.PHONY: build release test icon app install benchmark clean help

SWIFT_RELEASE_FLAGS := -c release --arch arm64 --product Vane -Xswiftc -O -Xswiftc -whole-module-optimization

help:
	@echo "Vane build & verification targets:"
	@echo "  make build      - Build debug Swift package"
	@echo "  make release    - Build optimized arm64 release binary"
	@echo "  make test       - Run full Swift unit test suite"
	@echo "  make icon       - Generate Resources/AppIcon.icns"
	@echo "  make app        - Build, strip, assemble, and sign build/Vane.app"
	@echo "  make install    - Build and install /Applications/Vane.app"
	@echo "  make benchmark  - Run empirical performance & budget audit"
	@echo "  make clean      - Remove .build and build directories"

build:
	swift build

release:
	swift build $(SWIFT_RELEASE_FLAGS)

test:
	swift test

icon:
	swift Scripts/generate-icon.swift Resources/AppIcon.icns

app:
	./Scripts/build-app.sh

install:
	./Scripts/build-app.sh --install

benchmark:
	./Scripts/benchmark.sh

clean:
	rm -rf .build build
