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
	diamond   = 4
	polyline  = 5
}

enum StrokeStyle {
	solid  = 0
	dashed = 1
	dotted = 2
}

enum FillStyle {
	none        = 0
	solid       = 1
	hachure     = 2
	cross_hatch = 3
	zigzag      = 4
}

enum ArrowheadKind {
	none                 = 0
	arrow                = 1
	bar                  = 2
	dot                  = 3
	circle_outline       = 4
	triangle             = 5
	triangle_outline     = 6
	diamond              = 7
	diamond_outline      = 8
	crowfoot_one         = 9
	crowfoot_many        = 10
	crowfoot_one_or_many = 11
}

enum TextAlign {
	left   = 0
	center = 1
	right  = 2
}

enum VerticalAlign {
	top    = 0
	middle = 1
	bottom = 2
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
	color             ColorRGBA
	width             f32
	points            []Point
	pressures         []f32
	simulate_pressure bool
	fill_color        ColorRGBA // a > 0 => fill closed freedraw path
	fill_style        FillStyle = .solid
	timestamp         i64
	stroke_id         i64
	is_highlighter    bool
	link              string
	group_ids         []string
	locked            bool
	ex_id             string
}

struct Shape {
mut:
	kind                ShapeKind
	color               ColorRGBA
	width               f32
	timestamp           i64
	p0                  Point
	p1                  Point
	points              []Point // multi-point geometry for polyline / curved line / multi-point arrow
	closed              bool
	curved              bool
	elbowed             bool
	x                   f32
	y                   f32
	w                   f32
	h                   f32
	rotation            f32 // degrees
	fill_color          ColorRGBA // a == 0 => transparent (no fill)
	fill_style          FillStyle     = .solid
	stroke_style        StrokeStyle   = .solid
	roundness           f32           // corner radius in Scrivano units (u)
	roundness_type      int           // 0=none, 2=proportional, 3=adaptive
	roughness           int           // 0=architect, 1=artist, 2=cartoonist
	start_arrowhead     ArrowheadKind = .none
	end_arrowhead       ArrowheadKind = .none
	explicit_arrowheads bool
	start_binding_id    string
	end_binding_id      string
	link                string
	group_ids           []string
	locked              bool
	ex_id               string
}

struct TextBox {
mut:
	x              f32
	y              f32
	w              f32
	h              f32
	rotation       f32 // degrees
	text           string
	font_family    string
	ex_font_family int // 0=auto, 1=Virgil, 2=Helvetica, 3=Cascadia, 4=Assistant, 5=Excalifont, 6=Nunito, 7=Lilita One, 8=Comic Shanns
	font_size      f32 // pt
	font_weight    int
	italic         bool
	color          ColorRGBA
	text_align     TextAlign     = .left
	vertical_align VerticalAlign = .top
	line_height    f32           // 0 => default (1.25 / 1.32)
	container_id   string        // Excalidraw containerId for bound text
	timestamp      i64
	link           string
	group_ids      []string
	locked         bool
	ex_id          string
}

struct ImageItem {
mut:
	name      string // key in Document.images, e.g. "{uuid}.png"
	mime_type string = 'image/png'
	x         f32
	y         f32
	w         f32
	h         f32
	rotation  f32 // degrees
	alpha     u8  = 255
	scale_x   f32 = 1.0
	scale_y   f32 = 1.0
	timestamp i64
	extra_f4  f32
	link      string
	group_ids []string
	locked    bool
	ex_id     string
}

struct Page {
mut:
	uuid     string
	name     string // optional frame/page name (e.g. from Excalidraw frame)
	width_u  f32    // 0 => inherit Document.style dimensions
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

@[inline]
fn rotate_pt(px f64, py f64, cx f64, cy f64, rad f64) Point {
	if rad == 0.0 {
		return Point{f32(px), f32(py)}
	}
	cos_r := math.cos(rad)
	sin_r := math.sin(rad)
	dx := px - cx
	dy := py - cy
	return Point{
		x: f32(cx + dx * cos_r - dy * sin_r)
		y: f32(cy + dx * sin_r + dy * cos_r)
	}
}

@[inline]
fn shape_effective_arrowheads(sh &Shape) (ArrowheadKind, ArrowheadKind) {
	if sh.explicit_arrowheads || sh.start_arrowhead != .none || sh.end_arrowhead != .none {
		return sh.start_arrowhead, sh.end_arrowhead
	}
	if sh.kind == .arrow {
		return .none, .arrow
	}
	return .none, .none
}

@[inline]
fn shape_effective_roundness_u(sh &Shape) f64 {
	if sh.roundness > 0.0 {
		max_r := math.min(math.abs(f64(sh.w)), math.abs(f64(sh.h))) * 0.5
		return if f64(sh.roundness) < max_r { f64(sh.roundness) } else { max_r }
	}
	if sh.roundness_type == 0 {
		return 0.0
	}
	min_dim := math.min(math.abs(f64(sh.w)), math.abs(f64(sh.h)))
	if min_dim <= 0.0 {
		return 0.0
	}
	if sh.roundness_type == 3 {
		// Excalidraw adaptive radius: min(min_dim * 0.25, 32px in Scrivano units)
		cap_u := 32.0 * (u_per_inch / 96.0)
		r := min_dim * 0.25
		return if r < cap_u { r } else { cap_u }
	}
	// Proportional radius (type 2): 25% of min dimension
	return min_dim * 0.25
}

// Returns the sampled polyline points for a line, polyline, or arrow shape (in Scrivano units).
fn shape_path_points(sh &Shape) []Point {
	raw := if sh.points.len >= 2 { sh.points } else { [sh.p0, sh.p1] }
	if sh.curved && raw.len >= 3 {
		return sample_curve_points(raw, sh.closed, 10)
	}
	if sh.closed && raw.len >= 3 {
		first := raw[0]
		last := raw[raw.len - 1]
		if math.hypot(f64(first.x - last.x), f64(first.y - last.y)) > 0.5 {
			mut out := raw.clone()
			out << first
			return out
		}
	}
	return raw
}

// Sample a smooth quadratic midpoint spline (matching Excalidraw's roundness on lines/arrows).
@[direct_array_access]
fn sample_curve_points(pts []Point, closed bool, segs_per_span int) []Point {
	n := pts.len
	if n < 3 {
		return pts.clone()
	}
	steps := if segs_per_span > 2 { segs_per_span } else { 8 }
	mut out := []Point{cap: n * steps + 2}
	if closed {
		// Closed quadratic B-spline through midpoints
		mut m := n
		if math.hypot(f64(pts[0].x - pts[n - 1].x), f64(pts[0].y - pts[n - 1].y)) < 0.5 {
			m = n - 1
		}
		if m < 3 {
			return pts.clone()
		}
		for i := 0; i < m; i++ {
			p_prev := pts[(i + m - 1) % m]
			p_curr := pts[i]
			p_next := pts[(i + 1) % m]
			m0x := (f64(p_prev.x) + f64(p_curr.x)) * 0.5
			m0y := (f64(p_prev.y) + f64(p_curr.y)) * 0.5
			m1x := (f64(p_curr.x) + f64(p_next.x)) * 0.5
			m1y := (f64(p_curr.y) + f64(p_next.y)) * 0.5
			if i == 0 {
				out << Point{f32(m0x), f32(m0y)}
			}
			for s := 1; s <= steps; s++ {
				t := f64(s) / f64(steps)
				u := 1.0 - t
				px := u * u * m0x + 2.0 * u * t * f64(p_curr.x) + t * t * m1x
				py := u * u * m0y + 2.0 * u * t * f64(p_curr.y) + t * t * m1y
				out << Point{f32(px), f32(py)}
			}
		}
		return out
	}

	// Open quadratic midpoint spline (passes through endpoints pts[0] and pts[n-1])
	out << pts[0]
	for i := 1; i < n - 1; i++ {
		p_prev := pts[i - 1]
		p_curr := pts[i]
		p_next := pts[i + 1]
		start_x := if i == 1 { f64(p_prev.x) } else { (f64(p_prev.x) + f64(p_curr.x)) * 0.5 }
		start_y := if i == 1 { f64(p_prev.y) } else { (f64(p_prev.y) + f64(p_curr.y)) * 0.5 }
		end_x := if i == n - 2 { f64(p_next.x) } else { (f64(p_curr.x) + f64(p_next.x)) * 0.5 }
		end_y := if i == n - 2 { f64(p_next.y) } else { (f64(p_curr.y) + f64(p_next.y)) * 0.5 }
		for s := 1; s <= steps; s++ {
			t := f64(s) / f64(steps)
			u := 1.0 - t
			px := u * u * start_x + 2.0 * u * t * f64(p_curr.x) + t * t * end_x
			py := u * u * start_y + 2.0 * u * t * f64(p_curr.y) + t * t * end_y
			out << Point{f32(px), f32(py)}
		}
	}
	return out
}

fn sample_rotated_rect_points(x f32, y f32, w f32, h f32, rot_deg f32) []Point {
	cx := f64(x) + f64(w) * 0.5
	cy := f64(y) + f64(h) * 0.5
	rad := f64(rot_deg) * math.pi / 180.0
	p0 := rotate_pt(f64(x), f64(y), cx, cy, rad)
	p1 := rotate_pt(f64(x + w), f64(y), cx, cy, rad)
	p2 := rotate_pt(f64(x + w), f64(y + h), cx, cy, rad)
	p3 := rotate_pt(f64(x), f64(y + h), cx, cy, rad)
	return [p0, p1, p2, p3, p0]
}

fn sample_rounded_rect_points(x f32, y f32, w f32, h f32, radius f64, rot_deg f32, corner_segs int) []Point {
	if radius <= 0.2 {
		return sample_rotated_rect_points(x, y, w, h, rot_deg)
	}
	r := math.min(radius, math.min(math.abs(f64(w)), math.abs(f64(h))) * 0.5)
	segs := if corner_segs > 1 { corner_segs } else { 6 }
	cx := f64(x) + f64(w) * 0.5
	cy := f64(y) + f64(h) * 0.5
	rad := f64(rot_deg) * math.pi / 180.0
	fx := f64(x)
	fy := f64(y)
	fw := f64(w)
	fh := f64(h)

	corners := [
		[fx + fw - r, fy + r, -math.pi * 0.5, 0.0], // top-right
		[fx + fw - r, fy + fh - r, 0.0, math.pi * 0.5], // bottom-right
		[fx + r, fy + fh - r, math.pi * 0.5, math.pi], // bottom-left
		[fx + r, fy + r, math.pi, math.pi * 1.5], // top-left
	]
	mut pts := []Point{cap: 4 * (segs + 1) + 1}
	for c in corners {
		for s := 0; s <= segs; s++ {
			a := c[2] + (c[3] - c[2]) * (f64(s) / f64(segs))
			px := c[0] + r * math.cos(a)
			py := c[1] + r * math.sin(a)
			pts << rotate_pt(px, py, cx, cy, rad)
		}
	}
	if pts.len > 0 {
		pts << pts[0]
	}
	return pts
}

fn sample_diamond_points(x f32, y f32, w f32, h f32, radius f64, rot_deg f32) []Point {
	cx := f64(x) + f64(w) * 0.5
	cy := f64(y) + f64(h) * 0.5
	rad := f64(rot_deg) * math.pi / 180.0
	fx := f64(x)
	fy := f64(y)
	fw := f64(w)
	fh := f64(h)
	verts := [
		[cx, fy], // top
		[fx + fw, cy], // right
		[cx, fy + fh], // bottom
		[fx, cy], // left
	]
	if radius <= 0.2 {
		mut pts := []Point{cap: 5}
		for v in verts {
			pts << rotate_pt(v[0], v[1], cx, cy, rad)
		}
		pts << pts[0]
		return pts
	}
	// Rounded diamond: round each vertex with quadratic Bezier fillet
	edge_len := math.hypot(fw * 0.5, fh * 0.5)
	t_off := math.min(0.25, radius / (if edge_len > 1.0 { edge_len } else { 1.0 }))
	mut pts := []Point{cap: 36}
	for i := 0; i < 4; i++ {
		prev := verts[(i + 3) % 4]
		curr := verts[i]
		next := verts[(i + 1) % 4]
		ax := curr[0] + (prev[0] - curr[0]) * t_off
		ay := curr[1] + (prev[1] - curr[1]) * t_off
		bx := curr[0] + (next[0] - curr[0]) * t_off
		by := curr[1] + (next[1] - curr[1]) * t_off
		for s := 0; s <= 6; s++ {
			t := f64(s) / 6.0
			u := 1.0 - t
			px := u * u * ax + 2.0 * u * t * curr[0] + t * t * bx
			py := u * u * ay + 2.0 * u * t * curr[1] + t * t * by
			pts << rotate_pt(px, py, cx, cy, rad)
		}
	}
	if pts.len > 0 {
		pts << pts[0]
	}
	return pts
}

fn shape_outline_polygon(sh &Shape) []Point {
	match sh.kind {
		.rectangle {
			r := shape_effective_roundness_u(sh)
			return sample_rounded_rect_points(sh.x, sh.y, sh.w, sh.h, r, sh.rotation, 6)
		}
		.diamond {
			r := shape_effective_roundness_u(sh)
			return sample_diamond_points(sh.x, sh.y, sh.w, sh.h, r, sh.rotation)
		}
		.ellipse {
			return sample_ellipse_points(sh.x, sh.y, sh.w, sh.h, sh.rotation, 48)
		}
		.polyline, .line {
			return shape_path_points(sh)
		}
		.arrow {
			return shape_path_points(sh)
		}
	}
}

// Compute diagonal hatch segments clipped cleanly to an arbitrary polygon (hachure / cross-hatch / zigzag).
@[direct_array_access]
fn compute_hachure_lines(poly []Point, spacing f64, angle_deg f64, cross bool, zigzag bool) [][2]Point {
	mut segs := [][2]Point{cap: 32}
	if poly.len < 3 || spacing <= 0.5 {
		return segs
	}
	angles := if cross { [angle_deg, angle_deg + 90.0] } else { [angle_deg] }
	for ang_d in angles {
		rad := ang_d * math.pi / 180.0
		cos_a := math.cos(rad)
		sin_a := math.sin(rad)
		// Rotate polygon into scanline space where hatch lines are horizontal (constant y')
		mut rpts := []Point{len: poly.len}
		mut min_y := 1e30
		mut max_y := -1e30
		for i := 0; i < poly.len; i++ {
			px := f64(poly[i].x)
			py := f64(poly[i].y)
			rx := px * cos_a + py * sin_a
			ry := -px * sin_a + py * cos_a
			rpts[i] = Point{f32(rx), f32(ry)}
			if ry < min_y {
				min_y = ry
			}
			if ry > max_y {
				max_y = ry
			}
		}
		mut y := min_y + spacing * 0.5
		mut prev_end := Point{}
		mut has_prev := false
		mut flip := false
		for y < max_y {
			mut xs := []f64{cap: 8}
			for i := 0; i < rpts.len; i++ {
				j := (i + 1) % rpts.len
				y0 := f64(rpts[i].y)
				y1 := f64(rpts[j].y)
				if (y0 <= y && y1 > y) || (y1 <= y && y0 > y) {
					t := (y - y0) / (y1 - y0)
					x_int := f64(rpts[i].x) + t * (f64(rpts[j].x) - f64(rpts[i].x))
					xs << x_int
				}
			}
			xs.sort()
			for k := 0; k + 1 < xs.len; k += 2 {
				mut x0 := xs[k]
				mut x1 := xs[k + 1]
				if x1 - x0 < 0.2 {
					continue
				}
				if zigzag && flip {
					tmp := x0
					x0 = x1
					x1 = tmp
				}
				// Transform back to original space
				p0 := Point{f32(x0 * cos_a - y * sin_a), f32(x0 * sin_a + y * cos_a)}
				p1 := Point{f32(x1 * cos_a - y * sin_a), f32(x1 * sin_a + y * cos_a)}
				if zigzag && has_prev && k == 0 {
					segs << [prev_end, p0]!
				}
				segs << [p0, p1]!
				if zigzag && k == 0 {
					prev_end = p1
					has_prev = true
					flip = !flip
				}
			}
			y += spacing
		}
	}
	return segs
}

struct ArrowheadDraw {
mut:
	strokes         [][]Point
	filled_polys    [][]Point
	outline_polys   [][]Point
	filled_circles  [][3]f64 // cx, cy, r
	outline_circles [][3]f64 // cx, cy, r
}

// Compute vector geometry for any Excalidraw arrowhead style at `tip` pointing along `angle` (radians).
fn build_arrowhead_draw(tip Point, angle f64, size f64, kind ArrowheadKind) ArrowheadDraw {
	mut ad := ArrowheadDraw{}
	if kind == .none || size <= 0.1 {
		return ad
	}
	tx := f64(tip.x)
	ty := f64(tip.y)
	ca := math.cos(angle)
	sa := math.sin(angle)
	px := -sa // perpendicular unit vector
	py := ca

	match kind {
		.arrow {
			spread := 0.45
			p_l := Point{f32(tx - size * math.cos(angle - spread)), f32(ty - size * math.sin(angle - spread))}
			p_r := Point{f32(tx - size * math.cos(angle + spread)), f32(ty - size * math.sin(angle + spread))}
			ad.strokes << [p_l, tip, p_r]
		}
		.bar {
			half := size * 0.55
			p0 := Point{f32(tx + px * half), f32(ty + py * half)}
			p1 := Point{f32(tx - px * half), f32(ty - py * half)}
			ad.strokes << [p0, p1]
		}
		.dot {
			r := size * 0.35
			ad.filled_circles << [tx - ca * r, ty - sa * r, r]!
		}
		.circle_outline {
			r := size * 0.38
			ad.outline_circles << [tx - ca * r, ty - sa * r, r]!
		}
		.triangle, .triangle_outline {
			spread := 0.42
			p_l := Point{f32(tx - size * math.cos(angle - spread)), f32(ty - size * math.sin(angle - spread))}
			p_r := Point{f32(tx - size * math.cos(angle + spread)), f32(ty - size * math.sin(angle + spread))}
			poly := [tip, p_l, p_r, tip]
			if kind == .triangle {
				ad.filled_polys << poly
			} else {
				ad.outline_polys << poly
			}
		}
		.diamond, .diamond_outline {
			half_l := size * 0.65
			half_w := size * 0.38
			mid_x := tx - ca * half_l
			mid_y := ty - sa * half_l
			back := Point{f32(tx - ca * (half_l * 2.0)), f32(ty - sa * (half_l * 2.0))}
			left := Point{f32(mid_x + px * half_w), f32(mid_y + py * half_w)}
			right := Point{f32(mid_x - px * half_w), f32(mid_y - py * half_w)}
			poly := [tip, left, back, right, tip]
			if kind == .diamond {
				ad.filled_polys << poly
			} else {
				ad.outline_polys << poly
			}
		}
		.crowfoot_one {
			off := size * 0.45
			half := size * 0.45
			bx := tx - ca * off
			by := ty - sa * off
			ad.strokes << [Point{f32(bx + px * half), f32(by + py * half)}, Point{f32(bx - px * half), f32(by - py * half)}]
		}
		.crowfoot_many {
			off := size * 0.85
			half := size * 0.48
			bx := tx - ca * off
			by := ty - sa * off
			base := Point{f32(bx), f32(by)}
			p_l := Point{f32(tx + px * half), f32(ty + py * half)}
			p_r := Point{f32(tx - px * half), f32(ty - py * half)}
			ad.strokes << [base, p_l]
			ad.strokes << [base, p_r]
		}
		.crowfoot_one_or_many {
			off := size * 0.85
			half := size * 0.48
			bx := tx - ca * off
			by := ty - sa * off
			base := Point{f32(bx), f32(by)}
			p_l := Point{f32(tx + px * half), f32(ty + py * half)}
			p_r := Point{f32(tx - px * half), f32(ty - py * half)}
			ad.strokes << [base, p_l]
			ad.strokes << [base, p_r]
			ad.strokes << [Point{f32(bx + px * half), f32(by + py * half)}, Point{f32(bx - px * half), f32(by - py * half)}]
		}
		.none {}
	}
	return ad
}
