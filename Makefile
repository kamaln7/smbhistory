# make build: build and sign "build/SMB History.app".
# make install: also copy it to ~/Applications and add its entry to Finder's menu, once.
.PHONY: build install

build:
	scripts/build-app.sh

install:
	scripts/build-app.sh --install
