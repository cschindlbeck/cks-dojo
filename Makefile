SHELL_FILES := $(shell git ls-files '*.sh')

# Exact Biome version. Keep it in sync with local development.
BIOME_VERSION := 2.6.4

.PHONY: lint lint-sh lint-go lint-js fmt build test test-js

# Check only. CI runs this target.
lint: lint-sh lint-go lint-js

lint-sh:
	shellcheck $(SHELL_FILES)
	shfmt -d $(SHELL_FILES)

lint-go:
	cd ui && golangci-lint run ./...

# Biome reads ui/web/biome.json. It covers js/ and jstest/, never vendor/.
lint-js:
	cd ui/web && npx --yes @biomejs/biome@$(BIOME_VERSION) ci .

# Rewrite shell, Go and JS files in place.
fmt:
	shfmt -w $(SHELL_FILES)
	gofmt -w ui
	cd ui/web && npx --yes @biomejs/biome@$(BIOME_VERSION) format --write .

# Build the exam UI binary.
build:
	go build -C ui -o ../bin/cks-dojo-ui .

# Run the Go tests and the JS logic tests.
test: test-js
	cd ui && go test -race ./...

# Run the tests of the pure UI logic (Node's built-in test runner).
test-js:
	node --test 'ui/web/jstest/*.test.js'
