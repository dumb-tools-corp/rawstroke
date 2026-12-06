PREFIX ?= $(HOME)/.local
BIN    := build/scrvn2write
ODIN   ?= odin
LIBS   := -lzstd -lz -lcairo -lpoppler-glib -lgobject-2.0 -lglib-2.0

.PHONY: all build test install clean

all: build

build: $(BIN)

$(BIN): src/*.odin
	@mkdir -p build
	$(ODIN) build src -out:$(BIN) -o:speed -extra-linker-flags:"$(LIBS)"

test:
	$(ODIN) test src -extra-linker-flags:"$(LIBS)"

install: build
	install -Dm755 $(BIN) "$(PREFIX)/bin/scrvn2write"

clean:
	rm -rf build
