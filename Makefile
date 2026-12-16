PREFIX ?= $(HOME)/.local
BIN    := build/rawstroke
V      ?= v
VFLAGS := -prod -cc gcc -cflags "-O3 -march=native"

.PHONY: all build test install clean

all: build

build: $(BIN)

$(BIN): src/*.v
	@mkdir -p build
	$(V) $(VFLAGS) -o $(BIN) src

test:
	$(V) test src

install: build
	install -Dm755 $(BIN) "$(PREFIX)/bin/rawstroke"

clean:
	rm -rf build
