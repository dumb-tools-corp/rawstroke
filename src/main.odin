package scrvn2write

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

VERSION :: "2.0.0-odin"

Format :: enum {
	Unknown,
	Scrvn,
	Pdf,
	Xopp,
	Rnote,
	WriteSvgz,
}

detect_format :: proc(path: string) -> Format {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	switch ext {
	case ".scrvn":
		return .Scrvn
	case ".pdf":
		return .Pdf
	case ".xopp":
		return .Xopp
	case ".rnote":
		return .Rnote
	case ".svgz", ".svg":
		return .WriteSvgz
	}
	return .Unknown
}

load_document :: proc(path: string, dpi: f64) -> (doc: Document, ok: bool) {
	switch detect_format(path) {
	case .Scrvn:
		return read_scrvn(path)
	case .Pdf:
		return read_pdf(path, dpi)
	case .Xopp:
		return read_xopp(path)
	case .Rnote:
		return read_rnote(path)
	case .WriteSvgz:
		return read_write_svgz(path, dpi)
	case .Unknown:
		// Sniff magic bytes: ZIP = .scrvn, %PDF = .pdf
		raw, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil || len(raw) < 4 do return {}, false
		if raw[0] == 'P' && raw[1] == 'K' do return read_scrvn(path)
		if raw[0] == '%' && raw[1] == 'P' && raw[2] == 'D' && raw[3] == 'F' do return read_pdf(path, dpi)
		return {}, false
	}
	return {}, false
}

save_document :: proc(
	doc: ^Document,
	out_path: string,
	target_override: Format,
	dpi: f64,
	xopp_ruling: string,
	dark_mode, light_mode: bool,
) -> bool {
	fmt_out := target_override != .Unknown ? target_override : detect_format(out_path)
	switch fmt_out {
	case .Scrvn:
		return export_scrvn(doc, out_path)
	case .Pdf:
		return export_pdf(doc, out_path, dark_mode, light_mode)
	case .Xopp:
		return export_xopp(doc, out_path, xopp_ruling, dark_mode, light_mode)
	case .Rnote:
		return export_rnote(doc, out_path, dark_mode, light_mode)
	case .WriteSvgz:
		return export_write_svgz(doc, out_path, dpi, dark_mode, light_mode)
	case .Unknown:
		fmt.eprintfln(
			"error: unsupported output extension for '%s' (expected .scrvn, .pdf, .xopp, .rnote, or .svgz)",
			out_path,
		)
		return false
	}
	return false
}

print_usage :: proc() {
	fmt.println(
		`scrvn2write (Odin) - Bidirectional converter & renderer for .scrvn, .pdf, .xopp, .rnote, .svgz

Usage:
  scrvn2write convert <input> <output> [options]
  scrvn2write to-pdf|to-xopp|to-rnote|to-scrvn|to-write <input> <output> [options]
  scrvn2write info   <input>
  scrvn2write text   <input>
  scrvn2write render <input> -p <page> -o <out.png> [options]

Options:
  --dpi <N>, --write-dpi <N>  PDF / Write DPI (default: 150)
  --xopp-ruling <mode>        layer (default) or native
  --scale-to <px>             Longest edge in pixels for 'render' (default: 900)
  --dark-mode                 Force dark paper + light ink rendering
  --light-mode                Force light paper + dark ink rendering
  --ocr                       Clean OCR mode: pure white paper, no grid/ruling/highlighters, solid black ink
  --version, -v               Print version
  --help, -h                  Show this help`,
	)
}

escape_json_minimal :: proc(s: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		ch := s[i]
		switch ch {
		case '"':
			strings.write_string(&sb, "\\\"")
		case '\\':
			strings.write_string(&sb, "\\\\")
		case '\n':
			strings.write_string(&sb, "\\n")
		case '\r':
			strings.write_string(&sb, "\\r")
		case '\t':
			strings.write_string(&sb, "\\t")
		case:
			strings.write_byte(&sb, ch)
		}
	}
	return strings.to_string(sb)
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 {
		print_usage()
		os.exit(1)
	}

	cmd := args[0]
	if cmd == "--help" || cmd == "-h" || cmd == "help" {
		print_usage()
		return
	}
	if cmd == "--version" || cmd == "-v" {
		fmt.printfln("scrvn2write %s", VERSION)
		return
	}

	dpi := 150.0
	xopp_ruling := "layer"
	scale_to := 900
	page_num := 1
	out_path := ""
	dark_mode := false
	light_mode := false
	ocr_mode := false
	pos := make([dynamic]string, 0, 4, context.temp_allocator)

	i := 1
	for i < len(args) {
		a := args[i]
		switch a {
		case "--dpi", "--write-dpi":
			if i + 1 < len(args) {
				if v, ok := strconv.parse_f64(args[i + 1]); ok do dpi = v
				i += 2
				continue
			}
		case "--xopp-ruling":
			if i + 1 < len(args) {
				xopp_ruling = args[i + 1]
				i += 2
				continue
			}
		case "--scale-to":
			if i + 1 < len(args) {
				if v, ok := strconv.parse_int(args[i + 1]); ok do scale_to = v
				i += 2
				continue
			}
		case "-p", "--page":
			if i + 1 < len(args) {
				if v, ok := strconv.parse_int(args[i + 1]); ok do page_num = v
				i += 2
				continue
			}
		case "-o", "--output":
			if i + 1 < len(args) {
				out_path = args[i + 1]
				i += 2
				continue
			}
		case "--dark-mode":
			dark_mode = true
		case "--light-mode":
			light_mode = true
		case "--ocr":
			ocr_mode = true
			light_mode = true
		case:
			append(&pos, a)
		}
		i += 1
	}

	switch cmd {
	case "convert", "to-pdf", "to-xopp", "to-rnote", "to-scrvn", "to-write":
		if len(pos) < 2 {
			fmt.eprintln("error: expected <input> <output>")
			os.exit(2)
		}
		in_file := pos[0]
		out_file := pos[1]
		doc, ok := load_document(in_file, dpi)
		if !ok {
			fmt.eprintfln("error: failed to read '%s'", in_file)
			os.exit(1)
		}
		target: Format = .Unknown
		switch cmd {
		case "to-pdf":
			target = .Pdf
		case "to-xopp":
			target = .Xopp
		case "to-rnote":
			target = .Rnote
		case "to-scrvn":
			target = .Scrvn
		case "to-write":
			target = .WriteSvgz
		}
		if !save_document(&doc, out_file, target, dpi, xopp_ruling, dark_mode, light_mode) {
			fmt.eprintfln("error: failed to write '%s'", out_file)
			os.exit(1)
		}
		total_strokes, total_shapes, total_texts, total_imgs := 0, 0, 0, 0
		for pg in doc.pages {
			total_strokes += len(pg.strokes)
			total_shapes += len(pg.shapes)
			total_texts += len(pg.texts)
			total_imgs += len(pg.images)
		}
		fmt.printfln(
			"[OK] %d pages, %d strokes, %d shapes, %d texts, %d images -> %s",
			len(doc.pages),
			total_strokes,
			total_shapes,
			total_texts,
			total_imgs,
			out_file,
		)

	case "info":
		if len(pos) < 1 {
			fmt.eprintln("error: expected <input>")
			os.exit(2)
		}
		doc, ok := load_document(pos[0], dpi)
		if !ok {
			fmt.println("{\"ok\":false}")
			os.exit(1)
		}
		total_strokes, total_shapes, total_texts, total_imgs := 0, 0, 0, 0
		for pg in doc.pages {
			total_strokes += len(pg.strokes)
			total_shapes += len(pg.shapes)
			total_texts += len(pg.texts)
			total_imgs += len(pg.images)
		}
		fmt.printfln(
			"{{\"ok\":true,\"title\":\"%s\",\"pages\":%d,\"strokes\":%d,\"shapes\":%d,\"texts\":%d,\"images\":%d,\"widthMm\":%.2f,\"heightMm\":%.2f}}",
			escape_json_minimal(doc.title),
			len(doc.pages),
			total_strokes,
			total_shapes,
			total_texts,
			total_imgs,
			doc.style.width_mm,
			doc.style.height_mm,
		)

	case "text":
		if len(pos) < 1 {
			fmt.eprintln("error: expected <input>")
			os.exit(2)
		}
		doc, ok := load_document(pos[0], dpi)
		if !ok {
			os.exit(1)
		}
		for pg, idx in doc.pages {
			if idx > 0 do fmt.print("\f")
			for tb, ti in pg.texts {
				if ti > 0 do fmt.print("\n")
				fmt.print(tb.text)
			}
		}

	case "render":
		if len(pos) < 1 || len(out_path) == 0 {
			fmt.eprintln(
				"error: usage: scrvn2write render <input> -p <page> -o <out.png> [--scale-to 900] [--ocr]",
			)
			os.exit(2)
		}
		doc, ok := load_document(pos[0], dpi)
		if !ok {
			fmt.eprintfln("error: failed to read '%s'", pos[0])
			os.exit(1)
		}
		idx := page_num - 1
		if idx < 0 || idx >= len(doc.pages) {
			fmt.eprintfln("error: page %d out of range (1..%d)", page_num, len(doc.pages))
			os.exit(2)
		}
		if !render_page_png_file(&doc, idx, out_path, scale_to, dark_mode, light_mode, ocr_mode) {
			fmt.eprintfln("error: failed rendering page %d to '%s'", page_num, out_path)
			os.exit(1)
		}

	case:
		fmt.eprintfln("error: unknown command '%s'", cmd)
		print_usage()
		os.exit(2)
	}
}
