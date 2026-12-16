module main

import math

const u_per_inch = 160.0
const mm_per_inch = 25.4
const u_per_mm = u_per_inch / mm_per_inch
const pt_per_u = 72.0 / u_per_inch // 0.45
const u_per_pt = u_per_inch / 72.0

// Vertical offset of the first horizontal rule line in Scrivano units (16.89 pt = 37.5 u)
const rule_first_offset_u = 37.5

enum PaperType {
	blank  = 0
	grid   = 1
	ruled  = 2
	dotted = 3
}

enum ShapeKind {
	line      = 0
	ellipse   = 1
	arrow     = 2
	rectangle = 3
}

struct Point {
mut:
	x f32
	y f32
}

struct PaperStyle {
mut:
	paper_type   PaperType = .ruled
	x_spacing_mm f32       = 10.0
	y_spacing_mm f32       = 10.0
	rule_color   string    = '#e0e0e0'
	paper_color  string    = '#ffffff'
	show_margin  bool      = true
	margin_mm    f32       = 15.0
	margin_color string    = '#db544b'
	size_name    string    = 'A4'
	width_mm     f32       = 210.0
	height_mm    f32       = 297.0
}

fn default_paper_style() PaperStyle {
	return PaperStyle{
		paper_type:   .ruled
		x_spacing_mm: 10.0
		y_spacing_mm: 10.0
		rule_color:   '#e0e0e0'
		paper_color:  '#ffffff'
		show_margin:  true
		margin_mm:    15.0
		margin_color: '#db544b'
		size_name:    'A4'
		width_mm:     210.0
		height_mm:    297.0
	}
}

struct Stroke {
mut:
	color          ColorRGBA
	width          f32
	points         []Point
	timestamp      i64
	stroke_id      i64
	is_highlighter bool
}

struct Shape {
mut:
	kind      ShapeKind
	color     ColorRGBA
	width     f32
	timestamp i64
	p0        Point
	p1        Point
	x         f32
	y         f32
	w         f32
	h         f32
	rotation  f32
}

struct TextBox {
mut:
	x           f32
	y           f32
	w           f32
	h           f32
	text        string
	font_family string
	font_size   f32 // pt
	font_weight int
	italic      bool
	color       ColorRGBA
	timestamp   i64
}

struct ImageItem {
mut:
	name      string // key in Document.images, e.g. "{uuid}.png"
	x         f32
	y         f32
	w         f32
	h         f32
	timestamp i64
	extra_f4  f32
}

struct Page {
mut:
	uuid     string
	width_u  f32 // 0 => inherit Document.style dimensions
	height_u f32
	strokes  []Stroke
	shapes   []Shape
	texts    []TextBox
	images   []ImageItem
}

struct Document {
mut:
	title    string
	style    PaperStyle = default_paper_style()
	pages    []Page
	images   map[string][]u8 // name -> PNG bytes
	warnings []string
}

@[inline]
fn page_size_u(doc &Document, page_idx int) (f64, f64) {
	if page_idx >= 0 && page_idx < doc.pages.len {
		pg := doc.pages[page_idx]
		if pg.width_u > 1.0 && pg.height_u > 1.0 {
			return f64(pg.width_u), f64(pg.height_u)
		}
	}
	mut w := f64(doc.style.width_mm) * u_per_mm
	mut h := f64(doc.style.height_mm) * u_per_mm
	if w < 10.0 {
		w = 210.0 * u_per_mm
	}
	if h < 10.0 {
		h = 297.0 * u_per_mm
	}
	return w, h
}

struct PagePreset {
	name string
	w_mm f32
	h_mm f32
}

const page_presets = [
	PagePreset{'A3', 297.0, 420.0},
	PagePreset{'A4', 210.0, 297.0},
	PagePreset{'A5', 148.0, 210.0},
	PagePreset{'A6', 105.0, 148.0},
	PagePreset{'B5', 176.0, 250.0},
	PagePreset{'Letter', 215.9, 279.4},
	PagePreset{'Legal', 215.9, 355.6},
]

fn match_page_size(w_mm f32, h_mm f32) (string, f32, f32) {
	for p in page_presets {
		if math.abs(w_mm - p.w_mm) < 2.0 && math.abs(h_mm - p.h_mm) < 2.0 {
			return p.name, p.w_mm, p.h_mm
		}
		if math.abs(w_mm - p.h_mm) < 2.0 && math.abs(h_mm - p.w_mm) < 2.0 {
			return p.name, p.h_mm, p.w_mm
		}
	}
	return 'Custom', f32(math.round(f64(w_mm) * 10.0) / 10.0), f32(math.round(f64(h_mm) * 10.0) / 10.0)
}

struct RulingGeometry {
mut:
	h_lines    []f64
	v_lines    []f64
	dot_rows   []f64
	dot_cols   []f64
	has_margin bool
	margin_x   f64
}

fn compute_ruling(st PaperStyle, page_w_u f64, page_h_u f64) RulingGeometry {
	mut geo := RulingGeometry{
		h_lines:  []f64{cap: 32}
		v_lines:  []f64{cap: 32}
		dot_rows: []f64{cap: 32}
		dot_cols: []f64{cap: 32}
	}

	ysp := f64(st.y_spacing_mm) * u_per_mm
	xsp := f64(st.x_spacing_mm) * u_per_mm

	if (st.paper_type == .ruled || st.paper_type == .grid || st.paper_type == .dotted) && ysp > 1.0 {
		mut y := rule_first_offset_u
		for y < page_h_u - 0.5 {
			if st.paper_type == .dotted {
				geo.dot_rows << y
			} else {
				geo.h_lines << y
			}
			y += ysp
		}
	}

	if (st.paper_type == .grid || st.paper_type == .dotted) && xsp > 1.0 {
		mut x := xsp
		for x < page_w_u - 0.5 {
			if st.paper_type == .dotted {
				geo.dot_cols << x
			} else {
				geo.v_lines << x
			}
			x += xsp
		}
	}

	if st.show_margin && st.margin_mm > 0.0 {
		geo.has_margin = true
		geo.margin_x = f64(st.margin_mm) * u_per_mm
	}
	return geo
}

fn sample_ellipse_points(x f32, y f32, w f32, h f32, rot_deg f32, segments int) []Point {
	mut pts := []Point{cap: segments + 1}
	cx := f64(x) + f64(w) * 0.5
	cy := f64(y) + f64(h) * 0.5
	rx := f64(w) * 0.5
	ry := f64(h) * 0.5
	rad := f64(rot_deg) * math.pi / 180.0
	cos_r := math.cos(rad)
	sin_r := math.sin(rad)

	for i := 0; i <= segments; i++ {
		theta := (2.0 * math.pi * f64(i)) / f64(segments)
		lx := rx * math.cos(theta)
		ly := ry * math.sin(theta)
		px := cx + lx * cos_r - ly * sin_r
		py := cy + lx * sin_r + ly * cos_r
		pts << Point{f32(px), f32(py)}
	}
	return pts
}

fn sample_rect_points(x f32, y f32, w f32, h f32) []Point {
	return [
		Point{x, y},
		Point{x + w, y},
		Point{x + w, y + h},
		Point{x, y + h},
		Point{x, y},
	]
}
