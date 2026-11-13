SHELL_FILES := $(shell git ls-files '*.sh')

.PHONY: lint fmt build test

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

# Run the Go tests.
test:
	cd ui && go test -race ./...
