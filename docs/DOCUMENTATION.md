# rawstroke Documentation

`rawstroke` is a fast, native V-language bidirectional converter and page renderer for handwritten note formats:

- **Scrivano** (`.scrvn`) — ZIP (Store / Deflate / Zstd) + Protobuf
- **Stylus Labs Write** (`.svgz` / `.svg`) — Gzipped SVG with filled pen ribbons
- **PDF** (`.pdf`) — Direct native vector PDF 1.4 export; multi-threaded Poppler-GLib import
- **Xournal++** (`.xopp`) — Gzipped XML with ruling layer or native background
- **Excalidraw** (`.excalidraw`) — JSON canvas with freedraw strokes, shapes, text, and images

It also provides `info`, `text`, and `render` subcommands for indexing, OCR, and preview generation.

---

## 1. Build, Dependencies & Tests

### Dependencies
- **V** (`v` >= 0.5) and a C compiler (`gcc` / `clang`)
- System libraries (discovered via `pkg-config`): `cairo`, `libzstd`, `zlib`
- Optional runtime library (lazy-loaded via `dlopen` only when reading `.pdf`): `poppler-glib` (`libpoppler-glib.so.8`)

### Commands
```bash
make build     # builds build/rawstroke with -prod -cc gcc -cflags "-O3 -march=native"
make test      # runs v test src (unit + roundtrip + res/ integration tests)
make install   # installs ~/.local/bin/rawstroke
make clean     # removes build/
```

---

## 2. CLI Reference

```bash
rawstroke convert <input> <output> [options]
rawstroke to-pdf|to-xopp|to-excalidraw|to-scrvn|to-write <input> <output> [options]
rawstroke info   <input>
rawstroke text   <input>
rawstroke render <input> -p <page> -o <out.png> [options]
```

### Options
| Flag | Default | Description |
|---|---|---|
| `--dpi <N>`, `--write-dpi <N>` | `150` | DPI for PDF raster import and Write `.svgz` coordinates |
| `--xopp-ruling <mode>` | `layer` | Xournal++ ruling export: `layer` (explicit Ruling layer) or `native` |
| `--scale-to <px>` | `900` | Longest edge in pixels for `render` |
| `--dark-mode` | `false` | Force dark paper + light ink rendering |
| `--light-mode` | `false` | Force light paper + dark ink rendering |
| `--ocr` | `false` | Pure white paper, no ruling/grid/highlighters, solid black ink |
| `--version`, `-v` | — | Print version |
| `--help`, `-h` | — | Print usage |

### Fast Subcommands
- **`info`**: Prints a single-line JSON summary (`ok`, `title`, `pages`, `strokes`, `shapes`, `texts`, `images`, `widthMm`, `heightMm`). On `.scrvn`, skips decompressing images/thumbnails and skips decoding stroke points.
- **`text`**: Extracts native text boxes separated by `\n` within a page and `\f` between pages. On `.scrvn`, parses only textbox fields.
- **`render`**: Renders a 1-based page to PNG. On `.scrvn`, decompresses and parses only the requested page.

---

## 3. Canonical In-Memory IR (`src/model.v`)

All conversions pass through a single canonical `Document` IR using **Scrivano units** (`1 u = 1/160 in = 0.45 pt`):

| Unit System | Conversion from Scrivano Units (`u`) |
|---|---|
| Points (PDF / Xournal++) | `pt = u * 0.45` (`72 / 160`) |
| Millimeters | `mm = u / (160 / 25.4)` |
| Write SVGZ (150 DPI) | `px = u * (150 / 160)` |
| Excalidraw (96 DPI) | `px = u * (96 / 160) = u * 0.6` |

### Core Types
- `Document`: `title`, `style: PaperStyle`, `pages: []Page`, `images: map[string][]u8` (PNG bytes), `warnings`
- `Page`: `uuid`, `width_u`, `height_u`, `strokes: []Stroke`, `shapes: []Shape`, `texts: []TextBox`, `images: []ImageItem`
- `PaperStyle`: `paper_type` (`blank` / `grid` / `ruled` / `dotted`), `x_spacing_mm`, `y_spacing_mm`, `rule_color`, `paper_color`, `show_margin`, `margin_mm`, `margin_color`, `size_name`, `width_mm`, `height_mm`
- `Stroke`: `color: ColorRGBA`, `width: f32`, `points: []Point`, `timestamp`, `stroke_id`, `is_highlighter`
- `Shape`: `kind` (`line` / `ellipse` / `arrow` / `rectangle`), `color`, `width`, endpoints `p0`/`p1`, bounding box `x, y, w, h`, `rotation` (degrees)
- `TextBox`: `x, y, w, h`, `text`, `font_family`, `font_size` (pt), `font_weight`, `italic`, `color`
- `ImageItem`: `name` (key in `Document.images`), `x, y, w, h`, `timestamp`, `extra_f4`

### Dark Paper & Ink Adaptation (`src/color.v`)
Scrivano's dark-paper preset (`paper_color="black"`, `rule_color="black"`) maps to `#1e1e1e` paper and `#424242` ruling. On dark paper, dark neutral ink (`r, g, b <= 25`) flips to white (`#ffffff`) and very dark colored strokes (`luma < 0.22`) are lifted for legibility. `--light-mode` / `--ocr` invert near-white ink (`luma > 0.85`) back to crisp black.

---

## 4. Format Implementations

| File | Format | Key Implementation Details |
|---|---|---|
| `src/scrvn.v` | `.scrvn` | Lazy ZIP central directory (`archive.v`) supporting Store (0), Deflate (8), and Zstd (93). Zero-copy protobuf reader (`protobuf.v`) and direct fixed-size point/rect writer. Skips thumbnail decompression on read and skips re-compressing PNGs on write. |
| `src/pdf_out.v` | `.pdf` / PNG | Direct native vector PDF 1.4 writer with FlateDecode (level 1) streams, batched opaque strokes, `/ExtGState` alpha for highlighters, cubic-Bezier ellipses, Type1 Helvetica text, and FlateDecode RGB image XObjects. PNG rendering uses Cairo + a direct RGB24-to-PNG fast encoder (`fast_encode_png_from_cairo_rgb24`). |
| `src/pdf_in.v` | `.pdf` import | Lazy-loads `libpoppler-glib.so.8` via `dlopen` (zero startup cost for non-PDF commands) and rasterizes multi-page PDFs in parallel across CPU cores. |
| `src/xopp.v` | `.xopp` | Zero-copy streaming XML scanner (no DOM tree, direct byte-slice float parsing and base64 decoding) and fast fixed-point byte-buffer writer. |
| `src/write_svgz.v` | `.svgz` / `.svg` | Streaming SVG scanner with transform/style stack, direct zero-token SVG path parser, ribbon-to-centerline recovery on read, and ribbon outline generation on write. |
| `src/excalidraw.v` | `.excalidraw` | Zero-copy streaming JSON scanner (`json_scan.v`) and fast JSON writer supporting all Excalidraw v2 features: `freedraw` (pressures, fills), `line`/polygons/polylines, `arrow` (multi-point, curved, elbowed, bindings, all 11 start/end arrowhead styles), `ellipse`, `rectangle`, `diamond`, rounded corners, `solid`/`hachure`/`cross-hatch`/`zigzag` fills, `solid`/`dashed`/`dotted` strokes, `roughness`, `opacity`, `angle` rotation, `text` (`fontFamily` 1–8, `textAlign`, `verticalAlign`, `lineHeight`, `containerId` bound text), `image` (`scale` flip, rotation, opacity, MIME types), `link` (exported as PDF URI annotations & SVG `<a>` links), `groupIds`, `locked`, `appState`, multi-`frame` artboards, and negative-coordinate infinite canvas auto-framing. |
| `src/fastfmt.v` | Shared | Allocation-free fixed-point float formatter, byte-slice float parser, XML/JSON escaping, and fast base64 encode/decode. |
