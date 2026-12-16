module main

import os

const version = '3.0.0'

enum Format {
	unknown
	scrvn
	pdf
	xopp
	write_svgz
	excalidraw
}

fn detect_format(path string) Format {
	ext := os.file_ext(path).to_lower()
	match ext {
		'.scrvn' { return .scrvn }
		'.pdf' { return .pdf }
		'.xopp' { return .xopp }
		'.svgz', '.svg' { return .write_svgz }
		'.excalidraw' { return .excalidraw }
		else { return .unknown }
	}
}

fn load_document(path string, dpi f64) (Document, bool) {
	match detect_format(path) {
		.scrvn {
			return read_scrvn(path)
		}
		.pdf {
			return read_pdf(path, dpi)
		}
		.xopp {
			return read_xopp(path)
		}
		.write_svgz {
			return read_write_svgz(path, dpi)
		}
		.excalidraw {
			return read_excalidraw(path)
		}
		.unknown {
			raw := os.read_bytes(path) or { return Document{}, false }
			if raw.len < 4 {
				return Document{}, false
			}
			if raw[0] == `P` && raw[1] == `K` {
				return read_scrvn(path)
			}
			if raw[0] == `%` && raw[1] == `P` && raw[2] == `D` && raw[3] == `F` {
				return read_pdf(path, dpi)
			}
			if raw[0] == `{` {
				return read_excalidraw(path)
			}
			return Document{}, false
		}
	}
}

fn save_document(mut doc Document, out_path string, target_override Format, dpi f64, xopp_ruling string, dark_mode bool, light_mode bool) bool {
	fmt_out := if target_override != .unknown { target_override } else { detect_format(out_path) }
	match fmt_out {
		.scrvn {
			return export_scrvn(mut doc, out_path)
		}
		.pdf {
			return export_pdf(&doc, out_path, dark_mode, light_mode)
		}
		.xopp {
			return export_xopp(&doc, out_path, xopp_ruling, dark_mode, light_mode)
		}
		.write_svgz {
			return export_write_svgz(&doc, out_path, dpi, dark_mode, light_mode)
		}
		.excalidraw {
			return export_excalidraw(&doc, out_path, dark_mode, light_mode)
		}
		.unknown {
			eprintln("error: unsupported output extension for '${out_path}' (expected .scrvn, .pdf, .xopp, .excalidraw, or .svgz)")
			return false
		}
	}
}

fn print_usage() {
	println('rawstroke (V) - Bidirectional converter & renderer for .scrvn, .pdf, .xopp, .excalidraw, .svgz

Usage:
  rawstroke convert <input> <output> [options]
  rawstroke to-pdf|to-xopp|to-excalidraw|to-scrvn|to-write <input> <output> [options]
  rawstroke info   <input>
  rawstroke text   <input>
  rawstroke render <input> -p <page> -o <out.png> [options]

Options:
  --dpi <N>, --write-dpi <N>  PDF / Write DPI (default: 150)
  --xopp-ruling <mode>        layer (default) or native
  --scale-to <px>             Longest edge in pixels for \'render\' (default: 900)
  --dark-mode                 Force dark paper + light ink rendering
  --light-mode                Force light paper + dark ink rendering
  --ocr                       Clean OCR mode: pure white paper, no grid/ruling/highlighters, solid black ink
  --version, -v               Print version
  --help, -h                  Show this help')
}

fn escape_json_minimal(s string) string {
	mut sb := []u8{cap: s.len + 8}
	for i := 0; i < s.len; i++ {
		ch := s[i]
		match ch {
			`"` { buf_push_str(mut sb, '\\"') }
			`\\` { buf_push_str(mut sb, '\\\\') }
			`\n` { buf_push_str(mut sb, '\\n') }
			`\r` { buf_push_str(mut sb, '\\r') }
			`\t` { buf_push_str(mut sb, '\\t') }
			else { sb << ch }
		}
	}
	return sb.bytestr()
}

fn main() {
	args := os.args[1..]
	if args.len == 0 {
		print_usage()
		exit(1)
	}

	cmd := args[0]
	if cmd == '--help' || cmd == '-h' || cmd == 'help' {
		print_usage()
		return
	}
	if cmd == '--version' || cmd == '-v' {
		println('rawstroke ${version}')
		return
	}

	mut dpi := 150.0
	mut xopp_ruling := 'layer'
	mut scale_to := 900
	mut page_num := 1
	mut out_path := ''
	mut dark_mode := false
	mut light_mode := false
	mut ocr_mode := false
	mut pos := []string{cap: 4}

	mut i := 1
	for i < args.len {
		a := args[i]
		match a {
			'--dpi', '--write-dpi' {
				if i + 1 < args.len {
					dpi = fast_parse_f64_str(args[i + 1], dpi)
					i += 2
					continue
				}
			}
			'--xopp-ruling' {
				if i + 1 < args.len {
					xopp_ruling = args[i + 1]
					i += 2
					continue
				}
			}
			'--scale-to' {
				if i + 1 < args.len {
					scale_to = args[i + 1].int()
					i += 2
					continue
				}
			}
			'-p', '--page' {
				if i + 1 < args.len {
					page_num = args[i + 1].int()
					i += 2
					continue
				}
			}
			'-o', '--output' {
				if i + 1 < args.len {
					out_path = args[i + 1]
					i += 2
					continue
				}
			}
			'--dark-mode' {
				dark_mode = true
			}
			'--light-mode' {
				light_mode = true
			}
			'--ocr' {
				ocr_mode = true
				light_mode = true
			}
			else {
				pos << a
			}
		}
		i++
	}

	match cmd {
		'convert', 'to-pdf', 'to-xopp', 'to-excalidraw', 'to-scrvn', 'to-write' {
			if pos.len < 2 {
				eprintln('error: expected <input> <output>')
				exit(2)
			}
			in_file := pos[0]
			out_file := pos[1]
			mut doc, ok := load_document(in_file, dpi)
			if !ok {
				eprintln("error: failed to read '${in_file}'")
				exit(1)
			}
			mut target := Format.unknown
			match cmd {
				'to-pdf' { target = .pdf }
				'to-xopp' { target = .xopp }
				'to-excalidraw' { target = .excalidraw }
				'to-scrvn' { target = .scrvn }
				'to-write' { target = .write_svgz }
				else {}
			}
			if !save_document(mut doc, out_file, target, dpi, xopp_ruling, dark_mode, light_mode) {
				eprintln("error: failed to write '${out_file}'")
				exit(1)
			}
			mut total_strokes := 0
			mut total_shapes := 0
			mut total_texts := 0
			mut total_imgs := 0
			for pg in doc.pages {
				total_strokes += pg.strokes.len
				total_shapes += pg.shapes.len
				total_texts += pg.texts.len
				total_imgs += pg.images.len
			}
			println('[OK] ${doc.pages.len} pages, ${total_strokes} strokes, ${total_shapes} shapes, ${total_texts} texts, ${total_imgs} images -> ${out_file}')
		}
		'info' {
			if pos.len < 1 {
				eprintln('error: expected <input>')
				exit(2)
			}
			if detect_format(pos[0]) == .scrvn {
				info, ok := read_scrvn_info_fast(pos[0])
				if !ok {
					println('{"ok":false}')
					exit(1)
				}
				println('{"ok":true,"title":"${escape_json_minimal(info.title)}","pages":${info.pages},"strokes":${info.strokes},"shapes":${info.shapes},"texts":${info.texts},"images":${info.images},"widthMm":${info.width_mm:.2f},"heightMm":${info.height_mm:.2f}}')
				return
			}
			doc, ok := load_document(pos[0], dpi)
			if !ok {
				println('{"ok":false}')
				exit(1)
			}
			mut total_strokes := 0
			mut total_shapes := 0
			mut total_texts := 0
			mut total_imgs := 0
			for pg in doc.pages {
				total_strokes += pg.strokes.len
				total_shapes += pg.shapes.len
				total_texts += pg.texts.len
				total_imgs += pg.images.len
			}
			println('{"ok":true,"title":"${escape_json_minimal(doc.title)}","pages":${doc.pages.len},"strokes":${total_strokes},"shapes":${total_shapes},"texts":${total_texts},"images":${total_imgs},"widthMm":${doc.style.width_mm:.2f},"heightMm":${doc.style.height_mm:.2f}}')
		}
		'text' {
			if pos.len < 1 {
				eprintln('error: expected <input>')
				exit(2)
			}
			if detect_format(pos[0]) == .scrvn {
				pages_txt, ok := read_scrvn_text_fast(pos[0])
				if !ok {
					exit(1)
				}
				for idx, txts in pages_txt {
					if idx > 0 {
						print('\f')
					}
					for ti, t in txts {
						if ti > 0 {
							print('\n')
						}
						print(t)
					}
				}
				return
			}
			doc, ok := load_document(pos[0], dpi)
			if !ok {
				exit(1)
			}
			for idx, pg in doc.pages {
				if idx > 0 {
					print('\f')
				}
				for ti, tb in pg.texts {
					if ti > 0 {
						print('\n')
					}
					print(tb.text)
				}
			}
		}
		'render' {
			if pos.len < 1 || out_path.len == 0 {
				eprintln('error: usage: rawstroke render <input> -p <page> -o <out.png> [--scale-to 900] [--ocr]')
				exit(2)
			}
			idx := page_num - 1
			if detect_format(pos[0]) == .scrvn {
				doc, total_pages, ok := read_scrvn_single_page(pos[0], idx)
				if !ok {
					if total_pages > 0 && (idx < 0 || idx >= total_pages) {
						eprintln('error: page ${page_num} out of range (1..${total_pages})')
						exit(2)
					}
					eprintln("error: failed to read '${pos[0]}'")
					exit(1)
				}
				if !render_page_png_file(&doc, 0, out_path, scale_to, dark_mode, light_mode,
					ocr_mode) {
					eprintln("error: failed rendering page ${page_num} to '${out_path}'")
					exit(1)
				}
				return
			}
			doc, ok := load_document(pos[0], dpi)
			if !ok {
				eprintln("error: failed to read '${pos[0]}'")
				exit(1)
			}
			if idx < 0 || idx >= doc.pages.len {
				eprintln('error: page ${page_num} out of range (1..${doc.pages.len})')
				exit(2)
			}
			if !render_page_png_file(&doc, idx, out_path, scale_to, dark_mode, light_mode,
				ocr_mode) {
				eprintln("error: failed rendering page ${page_num} to '${out_path}'")
				exit(1)
			}
		}
		else {
			eprintln("error: unknown command '${cmd}'")
			print_usage()
			exit(2)
		}
	}
}
