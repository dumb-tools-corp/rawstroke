# scrvn2write (Odin)

Fast native bidirectional converter and page renderer for handwritten note formats:

- **Scrivano** (`.scrvn` — ZIP/Zstd protobuf: strokes, highlighters, shapes/ellipses/arrows, embedded PNGs, rich text boxes, paper ruling & dark paper)
- **Stylus Labs Write** (`.svgz` / `.svg` — gzipped SVG with ribbon pen strokes, ruling/grid/dots/margin, embedded images, text)
- **PDF** (`.pdf` — vector export via Cairo, import via Poppler-GLib)
- **Xournal++** (`.xopp` — gzipped XML with ruling layer/native background, strokes, shapes, images, text)
- **Rnote** (`.rnote` — gzipped JSON `EngineSnapshot` with brushstrokes, shapestrokes, textstrokes, bitmap images)

Also provides `info`, `text`, and `render` subcommands for direct integration with `dsearch` indexing, OCR, and previews.

## Build & Install

Requires Odin + system libraries: `libzstd`, `zlib`, `cairo`, `poppler-glib`.

```bash
make test
make install   # installs ~/.local/bin/scrvn2write
```

## Usage

```bash
# Convert between any supported formats (.scrvn, .svgz, .pdf, .xopp, .rnote)
scrvn2write convert "Note.scrvn" "Note.pdf"
scrvn2write convert "Note.scrvn" "Note.svgz"
scrvn2write convert "Note.scrvn" "Note.xopp" --xopp-ruling layer
scrvn2write convert "Note.scrvn" "Note.rnote"
scrvn2write convert "Note.pdf"   "Note.scrvn" --dpi 150

# Metadata, native text extraction (\f-separated pages), and page PNG rendering
scrvn2write info   "Note.scrvn"
scrvn2write text   "Note.scrvn"
scrvn2write render "Note.scrvn" -p 1 -o page1.png --scale-to 900 --ocr
```
