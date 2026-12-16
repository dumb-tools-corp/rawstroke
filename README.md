# rawstroke (V)

Blazing-fast native bidirectional converter and page renderer for handwritten note formats:

- **Scrivano** (`.scrvn` — ZIP/Zstd protobuf: strokes, highlighters, shapes/ellipses/arrows, embedded PNGs, rich text boxes, paper ruling & dark paper)
- **Stylus Labs Write** (`.svgz` / `.svg` — gzipped SVG with ribbon pen strokes, ruling/grid/dots/margin, embedded images, text)
- **PDF** (`.pdf` — vector export via Cairo, multi-threaded import via Poppler-GLib)
- **Xournal++** (`.xopp` — gzipped XML with ruling layer/native background, strokes, shapes, images, text)
- **Excalidraw** (`.excalidraw` — JSON canvas with freedraw strokes, lines, arrows, ellipses, rectangles, text, embedded images)

Also provides `info`, `text`, and `render` subcommands for direct integration with `dsearch` indexing, OCR, and previews.

## Build & Install

Requires V + system libraries: `libzstd`, `zlib`, `cairo`, `poppler-glib`.

```bash
make test
make install   # installs ~/.local/bin/rawstroke
```

## Usage

```bash
# Convert between any supported formats (.scrvn, .svgz, .pdf, .xopp, .excalidraw)
rawstroke convert "Note.scrvn" "Note.pdf"
rawstroke convert "Note.scrvn" "Note.svgz"
rawstroke convert "Note.scrvn" "Note.xopp" --xopp-ruling layer
rawstroke convert "Note.scrvn" "Note.excalidraw"
rawstroke convert "Note.pdf"   "Note.scrvn" --dpi 150

# Metadata, native text extraction (\f-separated pages), and page PNG rendering
rawstroke info   "Note.scrvn"
rawstroke text   "Note.scrvn"
rawstroke render "Note.scrvn" -p 1 -o page1.png --scale-to 900 --ocr
```
