SHELL_FILES := $(shell git ls-files '*.sh')

.PHONY: lint fmt build test test-js

# Check only. CI runs this target.
lint:
	shellcheck $(SHELL_FILES)
	shfmt -d $(SHELL_FILES)

# Rewrite the shell scripts in place.
fmt:
	shfmt -w $(SHELL_FILES)

# Build the exam UI binary.
build:
	go build -C ui -o ../bin/cks-dojo-ui .

# Run the Go tests and the JS logic tests.
test: test-js
	cd ui && go test -race ./...

# Run the tests of the pure UI logic (Node's built-in test runner).
test-js:
	node --test 'ui/web/jstest/*.test.js'
