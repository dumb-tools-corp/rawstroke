package scrvn2write

import "core:math"

// Scrivano coordinate system (verified against MECE 311/312 & Lab 5 reference PDFs):
//   1 Scrivano unit = 1/160 inch = 0.45 pt
//   A4 (210 x 297 mm) = 1322.8346 x 1870.8661 units = 595.2756 x 841.8898 pt
U_PER_INCH :: 160.0
MM_PER_INCH :: 25.4
U_PER_MM :: U_PER_INCH / MM_PER_INCH
PT_PER_U :: 72.0 / U_PER_INCH // 0.45
U_PER_PT :: U_PER_INCH / 72.0

// Rnote uses 96 DPI (1 Rnote unit = 1/96 inch = 0.75 pt)
RNOTE_DPI :: 96.0
RNOTE_PER_U :: RNOTE_DPI / U_PER_INCH // 0.6
U_PER_RNOTE :: U_PER_INCH / RNOTE_DPI

// Vertical offset of the first horizontal rule line in Scrivano units (16.89 pt = 37.5 u)
RULE_FIRST_OFFSET_U :: 37.5

Paper_Type :: enum int {
	Blank  = 0,
	Grid   = 1,
	Ruled  = 2,
	Dotted = 3,
}

Shape_Kind :: enum int {
	Line      = 0,
	Ellipse   = 1,
	Arrow     = 2,
	Rectangle = 3,
}

Point :: struct {
	x: f32,
	y: f32,
}

PaperStyle :: struct {
	paper_type:   Paper_Type,
	x_spacing_mm: f32,
	y_spacing_mm: f32,
	rule_color:   string,
	paper_color:  string,
	show_margin:  bool,
	margin_mm:    f32,
	margin_color: string,
	size_name:    string,
	width_mm:     f32,
	height_mm:    f32,
}

default_paper_style :: proc() -> PaperStyle {
	return PaperStyle{
		paper_type   = .Ruled,
		x_spacing_mm = 10.0,
		y_spacing_mm = 10.0,
		rule_color   = "#e0e0e0",
		paper_color  = "#ffffff",
		show_margin  = true,
		margin_mm    = 15.0,
		margin_color = "#db544b",
		size_name    = "A4",
		width_mm     = 210.0,
		height_mm    = 297.0,
	}
}

Stroke :: struct {
	color:          ColorRGBA,
	width:          f32, // Scrivano units
	points:         [dynamic]Point,
	timestamp:      i64,
	stroke_id:      i64,
	is_highlighter: bool,
}

Shape :: struct {
	kind:      Shape_Kind,
	color:     ColorRGBA,
	width:     f32, // Scrivano units
	timestamp: i64,
	// For Line / Arrow: p0 -> p1 (and optional polyline points)
	p0:        Point,
	p1:        Point,
	// For Ellipse / Rectangle: bounding rect in Scrivano units + rotation (deg)
	x, y, w, h: f32,
	rotation:   f32,
}

TextBox :: struct {
	x, y, w, h:  f32, // Scrivano units
	text:        string,
	font_family: string,
	font_size:   f32, // pt
	font_weight: int,
	italic:      bool,
	color:       ColorRGBA,
	timestamp:   i64,
}

ImageItem :: struct {
	name:      string, // key in Document.images, e.g. "{uuid}.png"
	x, y, w, h: f32,   // Scrivano units
	timestamp: i64,
	extra_f4:  f32,    // rotation/meta float stored by Scrivano (default 360.0)
}

Page :: struct {
	uuid:       string,
	width_u:    f32, // 0 => inherit Document.style dimensions
	height_u:   f32,
	strokes:    [dynamic]Stroke,
	shapes:     [dynamic]Shape,
	texts:      [dynamic]TextBox,
	images:     [dynamic]ImageItem,
}

Document :: struct {
	title:    string,
	style:    PaperStyle,
	pages:    [dynamic]Page,
	images:   map[string][]u8, // name -> PNG bytes
	warnings: [dynamic]string,
}

page_size_u :: proc(doc: ^Document, page_idx: int) -> (w_u: f64, h_u: f64) {
	if page_idx >= 0 && page_idx < len(doc.pages) {
		pg := &doc.pages[page_idx]
		if pg.width_u > 1.0 && pg.height_u > 1.0 {
			return f64(pg.width_u), f64(pg.height_u)
		}
	}
	w := f64(doc.style.width_mm) * U_PER_MM
	h := f64(doc.style.height_mm) * U_PER_MM
	if w < 10.0 do w = 210.0 * U_PER_MM
	if h < 10.0 do h = 297.0 * U_PER_MM
	return w, h
}

PagePreset :: struct {
	name: string,
	w_mm: f32,
	h_mm: f32,
}

PAGE_PRESETS :: [?]PagePreset{
	{"A3",     297.0, 420.0},
	{"A4",     210.0, 297.0},
	{"A5",     148.0, 210.0},
	{"A6",     105.0, 148.0},
	{"B5",     176.0, 250.0},
	{"Letter", 215.9, 279.4},
	{"Legal",  215.9, 355.6},
}

match_page_size :: proc(w_mm, h_mm: f32) -> (name: string, out_w, out_h: f32) {
	for p in PAGE_PRESETS {
		if math.abs(w_mm - p.w_mm) < 2.0 && math.abs(h_mm - p.h_mm) < 2.0 {
			return p.name, p.w_mm, p.h_mm
		}
		if math.abs(w_mm - p.h_mm) < 2.0 && math.abs(h_mm - p.w_mm) < 2.0 {
			return p.name, p.h_mm, p.w_mm
		}
	}
	return "Custom", math.round(w_mm * 10.0) / 10.0, math.round(h_mm * 10.0) / 10.0
}

RulingGeometry :: struct {
	h_lines:  [dynamic]f64,
	v_lines:  [dynamic]f64,
	dot_rows: [dynamic]f64,
	dot_cols: [dynamic]f64,
	has_margin: bool,
	margin_x: f64,
}

compute_ruling :: proc(st: PaperStyle, page_w_u, page_h_u: f64, allocator := context.temp_allocator) -> RulingGeometry {
	geo: RulingGeometry
	geo.h_lines  = make([dynamic]f64, 0, 32, allocator)
	geo.v_lines  = make([dynamic]f64, 0, 32, allocator)
	geo.dot_rows = make([dynamic]f64, 0, 32, allocator)
	geo.dot_cols = make([dynamic]f64, 0, 32, allocator)

	ysp := f64(st.y_spacing_mm) * U_PER_MM
	xsp := f64(st.x_spacing_mm) * U_PER_MM

	if (st.paper_type == .Ruled || st.paper_type == .Grid || st.paper_type == .Dotted) && ysp > 1.0 {
		y := RULE_FIRST_OFFSET_U
		for y < page_h_u - 0.5 {
			if st.paper_type == .Dotted {
				append(&geo.dot_rows, y)
			} else {
				append(&geo.h_lines, y)
			}
			y += ysp
		}
	}

	if (st.paper_type == .Grid || st.paper_type == .Dotted) && xsp > 1.0 {
		x := xsp
		for x < page_w_u - 0.5 {
			if st.paper_type == .Dotted {
				append(&geo.dot_cols, x)
			} else {
				append(&geo.v_lines, x)
			}
			x += xsp
		}
	}

	if st.show_margin && st.margin_mm > 0.0 {
		geo.has_margin = true
		geo.margin_x = f64(st.margin_mm) * U_PER_MM
	}
	return geo
}

// Approximate an ellipse as a closed polyline in Scrivano units (used by formats lacking native ellipse primitives).
sample_ellipse_points :: proc(x, y, w, h, rot_deg: f32, segments := 48, allocator := context.allocator) -> [dynamic]Point {
	pts := make([dynamic]Point, 0, segments + 1, allocator)
	cx := f64(x) + f64(w) * 0.5
	cy := f64(y) + f64(h) * 0.5
	rx := f64(w) * 0.5
	ry := f64(h) * 0.5
	rad := f64(rot_deg) * math.PI / 180.0
	cos_r := math.cos(rad)
	sin_r := math.sin(rad)

	for i in 0..=segments {
		theta := (2.0 * math.PI * f64(i)) / f64(segments)
		lx := rx * math.cos(theta)
		ly := ry * math.sin(theta)
		px := cx + lx * cos_r - ly * sin_r
		py := cy + lx * sin_r + ly * cos_r
		append(&pts, Point{f32(px), f32(py)})
	}
	return pts
}

sample_rect_points :: proc(x, y, w, h: f32, allocator := context.allocator) -> [dynamic]Point {
	pts := make([dynamic]Point, 0, 5, allocator)
	append(&pts, Point{x, y})
	append(&pts, Point{x + w, y})
	append(&pts, Point{x + w, y + h})
	append(&pts, Point{x, y + h})
	append(&pts, Point{x, y})
	return pts
}
