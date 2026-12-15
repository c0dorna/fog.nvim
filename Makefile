NVIM_BIN ?= nvim
DEPS_DIR ?= .deps
PLENARY_DIR := $(DEPS_DIR)/plenary.nvim
MINIMAL_INIT := tests/minimal_init.lua

.PHONY: all test deps lint format format-check clean

all: format-check lint test

deps: $(PLENARY_DIR)

$(PLENARY_DIR):
	git clone --depth 1 https://github.com/nvim-lua/plenary.nvim $(PLENARY_DIR)

# iris.nvim is looked up next to this checkout, in IRIS_PATH, then under lazy.nvim.
test: deps
	$(NVIM_BIN) --headless --noplugin -u $(MINIMAL_INIT) \
		-c "PlenaryBustedDirectory tests/ { minimal_init = '$(MINIMAL_INIT)', sequential = true }"

lint:
	luacheck lua plugin tests

format:
	stylua lua plugin tests

format-check:
	stylua --check lua plugin tests

clean:
	rm -rf $(DEPS_DIR)
