package scrvn2write

import "core:encoding/base64"
import "core:encoding/xml"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// =====================================================================
// STYLUS LABS WRITE (.svgz) READER & WRITER
// Coordinate system: 150 px/in (A4 = 1240 x 1755 px) => Scrivano->Write = 150/160
// =====================================================================

WRITE_DPI :: 150.0

@(private = "file")
Matrix2D :: [6]f64 // a, b, c, d, e, f

@(private = "file")
MAT_IDENT :: Matrix2D{1, 0, 0, 1, 0, 0}

@(private = "file")
mat_mul :: proc(m, n: Matrix2D) -> Matrix2D {
	return Matrix2D{
		m[0] * n[0] + m[2] * n[1],
		m[1] * n[0] + m[3] * n[1],
		m[0] * n[2] + m[2] * n[3],
		m[1] * n[2] + m[3] * n[3],
		m[0] * n[4] + m[2] * n[5] + m[4],
		m[1] * n[4] + m[3] * n[5] + m[5],
	}
}

@(private = "file")
mat_apply :: proc(m: Matrix2D, x, y: f64) -> [2]f64 {
	return {m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]}
}

@(private = "file")
mat_scale :: proc(m: Matrix2D) -> f64 {
	return math.sqrt(math.abs(m[0] * m[3] - m[1] * m[2]))
}

@(private = "file")
parse_f64_prefix :: proc(s: string, fallback := 0.0) -> f64 {
	t := strings.trim_space(s)
	if len(t) == 0 do return fallback
	// Strip trailing units like "px"
	end := 0
	for end < len(t) {
		ch := t[end]
		if (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '+' || ch == 'e' || ch == 'E' {
			end += 1
		} else {
			break
		}
	}
	if end == 0 do return fallback
	v, ok := strconv.parse_f64(t[:end])
	return ok ? v : fallback
}

@(private = "file")
extract_floats :: proc(s: string, allocator := context.temp_allocator) -> [dynamic]f64 {
	out := make([dynamic]f64, 0, 16, allocator)
	i := 0
	n := len(s)
	for i < n {
		// Skip delimiters
		for i < n {
			ch := s[i]
			if (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '+' {
				break
			}
			i += 1
		}
		if i >= n do break
		start := i
		if s[i] == '-' || s[i] == '+' do i += 1
		has_dot := false
		for i < n {
			ch := s[i]
			if ch >= '0' && ch <= '9' {
				i += 1
			} else if ch == '.' && !has_dot {
				has_dot = true
				i += 1
			} else if (ch == 'e' || ch == 'E') && i > start {
				i += 1
				if i < n && (s[i] == '-' || s[i] == '+') do i += 1
			} else {
				break
			}
		}
		if i > start {
			if v, ok := strconv.parse_f64(s[start:i]); ok {
				append(&out, v)
			}
		}
	}
	return out
}

@(private = "file")
parse_svg_transform :: proc(s: string) -> Matrix2D {
	m := MAT_IDENT
	if len(s) == 0 do return m
	i := 0
	for i < len(s) {
		// Skip whitespace/commas
		for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == ',') do i += 1
		name_start := i
		for i < len(s) && ((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z')) do i += 1
		name := strings.to_lower(s[name_start:i], context.temp_allocator)
		for i < len(s) && s[i] != '(' do i += 1
		if i >= len(s) do break
		i += 1 // skip '('
		arg_start := i
		for i < len(s) && s[i] != ')' do i += 1
		args_str := s[arg_start:i]
		if i < len(s) do i += 1

		a := extract_floats(args_str, context.temp_allocator)
		t := MAT_IDENT
		switch name {
		case "matrix":
			if len(a) >= 6 do t = Matrix2D{a[0], a[1], a[2], a[3], a[4], a[5]}
		case "translate":
			if len(a) >= 1 do t = Matrix2D{1, 0, 0, 1, a[0], len(a) >= 2 ? a[1] : 0}
		case "scale":
			if len(a) >= 1 do t = Matrix2D{a[0], 0, 0, len(a) >= 2 ? a[1] : a[0], 0, 0}
		case "rotate":
			if len(a) >= 1 {
				rad := a[0] * math.PI / 180.0
				c, sn := math.cos(rad), math.sin(rad)
				t = Matrix2D{c, sn, -sn, c, 0, 0}
				if len(a) >= 3 {
					t = mat_mul(mat_mul(Matrix2D{1, 0, 0, 1, a[1], a[2]}, t), Matrix2D{1, 0, 0, 1, -a[1], -a[2]})
				}
			}
		case "skewx":
			if len(a) >= 1 do t = Matrix2D{1, 0, math.tan(a[0] * math.PI / 180.0), 1, 0, 0}
		case "skewy":
			if len(a) >= 1 do t = Matrix2D{1, math.tan(a[0] * math.PI / 180.0), 0, 1, 0, 0}
		}
		m = mat_mul(m, t)
	}
	return m
}

@(private = "file")
Path_Tok :: struct {
	is_cmd: bool,
	cmd:    u8,
	num:    f64,
}

@(private = "file")
tokenize_svg_path :: proc(d: string, allocator := context.temp_allocator) -> [dynamic]Path_Tok {
	toks := make([dynamic]Path_Tok, 0, 64, allocator)
	i := 0
	n := len(d)
	for i < n {
		ch := d[i]
		if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == ',' {
			i += 1
			continue
		}
		if (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') {
			append(&toks, Path_Tok{is_cmd = true, cmd = ch})
			i += 1
			continue
		}
		start := i
		if ch == '-' || ch == '+' do i += 1
		has_dot := false
		for i < n {
			c2 := d[i]
			if c2 >= '0' && c2 <= '9' {
				i += 1
			} else if c2 == '.' && !has_dot {
				has_dot = true
				i += 1
			} else if (c2 == 'e' || c2 == 'E') && i > start {
				i += 1
				if i < n && (d[i] == '-' || d[i] == '+') do i += 1
			} else {
				break
			}
		}
		if i > start {
			if v, ok := strconv.parse_f64(d[start:i]); ok {
				append(&toks, Path_Tok{is_cmd = false, num = v})
			}
		} else {
			i += 1
		}
	}
	return toks
}

@(private = "file")
parse_svg_path :: proc(d: string, allocator := context.temp_allocator) -> [dynamic][dynamic][2]f64 {
	toks := tokenize_svg_path(d, context.temp_allocator)
	subs := make([dynamic][dynamic][2]f64, 0, 4, allocator)
	cur := make([dynamic][2]f64, 0, 32, allocator)
	x, y, sx, sy := 0.0, 0.0, 0.0, 0.0
	cmd: u8 = 0
	has_lastc := false
	lastc := [2]f64{0, 0}

	sample_cubic :: proc(cur: ^[dynamic][2]f64, p0, p1, p2, p3: [2]f64, steps := 8) {
		for k in 1..=steps {
			t := f64(k) / f64(steps)
			u := 1.0 - t
			px := u*u*u*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t*t*t*p3[0]
			py := u*u*u*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t*t*t*p3[1]
			append(cur, [2]f64{px, py})
		}
	}

	i := 0
	for i < len(toks) {
		if toks[i].is_cmd {
			cmd = toks[i].cmd
			i += 1
			if cmd == 'Z' || cmd == 'z' {
				if len(cur) > 0 {
					append(&subs, cur)
					cur = make([dynamic][2]f64, 0, 16, allocator)
				}
				x, y = sx, sy
				has_lastc = false
				continue
			}
		} else if cmd == 0 || cmd == 'Z' || cmd == 'z' {
			break
		} else if cmd == 'M' {
			cmd = 'L'
		} else if cmd == 'm' {
			cmd = 'l'
		}

		rel := cmd >= 'a' && cmd <= 'z'
		up := rel ? (cmd - 32) : cmd
		argc := 0
		switch up {
		case 'M', 'L', 'T': argc = 2
		case 'H', 'V':      argc = 1
		case 'C':           argc = 6
		case 'S', 'Q':      argc = 4
		case 'A':           argc = 7
		case:               break
		}
		if i + argc > len(toks) do break
		ok_args := true
		v: [7]f64
		for j in 0..<argc {
			if toks[i + j].is_cmd {
				ok_args = false
				break
			}
			v[j] = toks[i + j].num
		}
		if !ok_args do break
		i += argc

		ox := rel ? x : 0.0
		oy := rel ? y : 0.0
		switch up {
		case 'M':
			if len(cur) > 0 {
				append(&subs, cur)
				cur = make([dynamic][2]f64, 0, 16, allocator)
			}
			x, y = ox + v[0], oy + v[1]
			sx, sy = x, y
			append(&cur, [2]f64{x, y})
			has_lastc = false
		case 'L':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			x, y = ox + v[0], oy + v[1]
			append(&cur, [2]f64{x, y})
			has_lastc = false
		case 'H':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			x = ox + v[0]
			append(&cur, [2]f64{x, y})
			has_lastc = false
		case 'V':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			y = oy + v[0]
			append(&cur, [2]f64{x, y})
			has_lastc = false
		case 'C':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			p1 := [2]f64{ox + v[0], oy + v[1]}
			p2 := [2]f64{ox + v[2], oy + v[3]}
			p3 := [2]f64{ox + v[4], oy + v[5]}
			sample_cubic(&cur, {x, y}, p1, p2, p3, 8)
			x, y = p3[0], p3[1]
			lastc = p2
			has_lastc = true
		case 'S':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			p1 := has_lastc ? [2]f64{2*x - lastc[0], 2*y - lastc[1]} : [2]f64{x, y}
			p2 := [2]f64{ox + v[0], oy + v[1]}
			p3 := [2]f64{ox + v[2], oy + v[3]}
			sample_cubic(&cur, {x, y}, p1, p2, p3, 8)
			x, y = p3[0], p3[1]
			lastc = p2
			has_lastc = true
		case 'Q', 'T':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			q1, q2: [2]f64
			if up == 'Q' {
				q1 = {ox + v[0], oy + v[1]}
				q2 = {ox + v[2], oy + v[3]}
			} else {
				q1 = has_lastc ? [2]f64{2*x - lastc[0], 2*y - lastc[1]} : [2]f64{x, y}
				q2 = {ox + v[0], oy + v[1]}
			}
			p0 := [2]f64{x, y}
			c1 := [2]f64{p0[0] + (2.0/3.0)*(q1[0]-p0[0]), p0[1] + (2.0/3.0)*(q1[1]-p0[1])}
			c2 := [2]f64{q2[0] + (2.0/3.0)*(q1[0]-q2[0]), q2[1] + (2.0/3.0)*(q1[1]-q2[1])}
			sample_cubic(&cur, p0, c1, c2, q2, 6)
			x, y = q2[0], q2[1]
			lastc = q1
			has_lastc = true
		case 'A':
			if len(cur) == 0 do append(&cur, [2]f64{x, y})
			x, y = ox + v[5], oy + v[6]
			append(&cur, [2]f64{x, y})
			has_lastc = false
		}
	}
	if len(cur) > 0 do append(&subs, cur)
	return subs
}

// Recover centreline + width from a Write filled pen ribbon outline.
@(private = "file")
ribbon_to_centerline :: proc(poly_in: [][2]f64, allocator := context.temp_allocator) -> (pts: [dynamic][2]f64, width: f64, ok: bool) {
	poly := poly_in
	if len(poly) >= 2 && math.hypot(poly[0][0] - poly[len(poly)-1][0], poly[0][1] - poly[len(poly)-1][1]) < 1e-6 {
		poly = poly[:len(poly)-1]
	}
	n := len(poly)
	if n == 0 do return nil, 0, false

	min_x, max_x := poly[0][0], poly[0][0]
	min_y, max_y := poly[0][1], poly[0][1]
	sum_x, sum_y := 0.0, 0.0
	for p in poly {
		if p[0] < min_x do min_x = p[0]
		if p[0] > max_x do max_x = p[0]
		if p[1] < min_y do min_y = p[1]
		if p[1] > max_y do max_y = p[1]
		sum_x += p[0]
		sum_y += p[1]
	}
	if max_x - min_x < 4.0 && max_y - min_y < 4.0 {
		cx, cy := sum_x / f64(n), sum_y / f64(n)
		r_sum := 0.0
		for p in poly do r_sum += math.hypot(p[0] - cx, p[1] - cy)
		pts = make([dynamic][2]f64, 0, 1, allocator)
		append(&pts, [2]f64{cx, cy})
		return pts, max(2.0 * r_sum / f64(n), 0.5), true
	}
	if n < 4 || (n % 2) != 0 do return nil, 0, false

	half := n / 2
	pts = make([dynamic][2]f64, 0, half, allocator)
	w_sum, w_max := 0.0, 0.0
	for i in 0..<half {
		a, b := poly[i], poly[n - 1 - i]
		mx, my := (a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5
		w := math.hypot(a[0] - b[0], a[1] - b[1])
		if w > w_max do w_max = w
		w_sum += w
		if len(pts) == 0 || math.hypot(mx - pts[len(pts)-1][0], my - pts[len(pts)-1][1]) > 1e-3 {
			append(&pts, [2]f64{mx, my})
		}
	}
	if w_max > 40.0 do return nil, 0, false
	return pts, w_sum / f64(half), true
}

@(private = "file")
Svg_Style :: struct {
	fill:           string,
	stroke:         string,
	stroke_width:   f64,
	opacity:        f64,
	fill_opacity:   f64,
	stroke_opacity: f64,
}

@(private = "file")
default_svg_style :: proc() -> Svg_Style {
	return Svg_Style{
		fill           = "#000000",
		stroke         = "none",
		stroke_width   = 1.0,
		opacity        = 1.0,
		fill_opacity   = 1.0,
		stroke_opacity = 1.0,
	}
}

@(private = "file")
svg_attr :: proc(el: ^xml.Element, key: string) -> (string, bool) {
	for a in el.attribs {
		if a.key == key do return a.val, true
	}
	return "", false
}

@(private = "file")
svg_local_tag :: proc(ident: string) -> string {
	if idx := strings.last_index_byte(ident, ':'); idx >= 0 {
		return ident[idx + 1:]
	}
	return ident
}

@(private = "file")
merge_svg_style :: proc(el: ^xml.Element, inh: Svg_Style) -> Svg_Style {
	st := inh
	apply_kv :: proc(st: ^Svg_Style, k, v: string) {
		switch k {
		case "fill":           st.fill = v
		case "stroke":         st.stroke = v
		case "stroke-width":   st.stroke_width = parse_f64_prefix(v, st.stroke_width)
		case "opacity":        st.opacity = parse_f64_prefix(v, st.opacity)
		case "fill-opacity":   st.fill_opacity = parse_f64_prefix(v, st.fill_opacity)
		case "stroke-opacity": st.stroke_opacity = parse_f64_prefix(v, st.stroke_opacity)
		}
	}
	for a in el.attribs {
		if a.key == "style" {
			parts := strings.split(a.val, ";", context.temp_allocator)
			for p in parts {
				if idx := strings.index_byte(p, ':'); idx >= 0 {
					apply_kv(&st, strings.trim_space(p[:idx]), strings.trim_space(p[idx+1:]))
				}
			}
		} else {
			apply_kv(&st, a.key, a.val)
		}
	}
	return st
}

@(private = "file")
apply_alpha :: proc(c: ColorRGBA, op1, op2: f64) -> ColorRGBA {
	a := (f64(c.a) / 255.0) * op1 * op2
	return ColorRGBA{c.r, c.g, c.b, u8(clamp(int(math.round(clamp(a, 0.0, 1.0) * 255.0)), 0, 255))}
}

@(private = "file")
write_walk_svg :: proc(xdoc: ^xml.Document, eid: xml.Element_ID, mat: Matrix2D, inh: Svg_Style, k: f64, doc: ^Document, pg: ^Page, sid: ^i64) {
	el := &xdoc.elements[eid]
	for val in el.value {
		cid, is_id := val.(xml.Element_ID)
		if !is_id do continue
		ch := &xdoc.elements[cid]
		tag := svg_local_tag(ch.ident)
		cls, _ := svg_attr(ch, "class")
		if tag == "defs" || tag == "script" || tag == "style" || tag == "title" || tag == "desc" || tag == "metadata" || strings.contains(cls, "ruleline") {
			continue
		}
		tf_s, _ := svg_attr(ch, "transform")
		m := mat_mul(mat, parse_svg_transform(tf_s))
		p := merge_svg_style(ch, inh)

		switch tag {
		case "g", "svg":
			write_walk_svg(xdoc, cid, m, p, k, doc, pg, sid)

		case "path":
			d_s, has_d := svg_attr(ch, "d")
			if !has_d || len(d_s) == 0 do continue
			fill_none := strings.to_lower(strings.trim_space(p.fill), context.temp_allocator) == "none"
			stroke_none := strings.to_lower(strings.trim_space(p.stroke), context.temp_allocator) == "none"
			subs := parse_svg_path(d_s, context.temp_allocator)
			sc := mat_scale(m)

			if !fill_none && stroke_none {
				col := apply_alpha(parse_color_argb(p.fill, COLOR_BLACK), p.opacity, p.fill_opacity)
				for sub in subs {
					if len(sub) < 2 do continue
					poly := make([dynamic][2]f64, len(sub), context.temp_allocator)
					for pt, pi in sub do poly[pi] = mat_apply(m, pt[0], pt[1])
					if center, wpx, ok := ribbon_to_centerline(poly[:], context.temp_allocator); ok {
						sid^ += 1
						st := Stroke{
							color          = col,
							width          = f32(max(0.3, wpx * k)),
							stroke_id      = sid^,
							is_highlighter = col.a < 255,
						}
						for pt in center do append(&st.points, Point{f32(pt[0] * k), f32(pt[1] * k)})
						append(&pg.strokes, st)
					} else {
						sid^ += 1
						st := Stroke{
							color          = col,
							width          = f32(max(0.5, 1.5 * k)),
							stroke_id      = sid^,
							is_highlighter = col.a < 255,
						}
						for pt in poly do append(&st.points, Point{f32(pt[0] * k), f32(pt[1] * k)})
						append(&st.points, Point{f32(poly[0][0] * k), f32(poly[0][1] * k)})
						append(&pg.strokes, st)
					}
				}
			} else if !stroke_none {
				col := apply_alpha(parse_color_argb(p.stroke, COLOR_BLACK), p.opacity, p.stroke_opacity)
				w_u := f32(max(0.3, p.stroke_width * sc * k))
				for sub in subs {
					if len(sub) == 0 do continue
					sid^ += 1
					st := Stroke{color = col, width = w_u, stroke_id = sid^, is_highlighter = col.a < 255}
					for pt in sub {
						tp := mat_apply(m, pt[0], pt[1])
						append(&st.points, Point{f32(tp[0] * k), f32(tp[1] * k)})
					}
					append(&pg.strokes, st)
				}
			}

		case "line":
			x1 := parse_f64_prefix(svg_attr(ch, "x1") or_else "0", 0)
			y1 := parse_f64_prefix(svg_attr(ch, "y1") or_else "0", 0)
			x2 := parse_f64_prefix(svg_attr(ch, "x2") or_else "0", 0)
			y2 := parse_f64_prefix(svg_attr(ch, "y2") or_else "0", 0)
			p0 := mat_apply(m, x1, y1)
			p1 := mat_apply(m, x2, y2)
			col := apply_alpha(parse_color_argb(p.stroke != "none" ? p.stroke : p.fill, COLOR_BLACK), p.opacity, p.stroke_opacity)
			append(&pg.shapes, Shape{
				kind  = .Line,
				color = col,
				width = f32(max(0.3, p.stroke_width * mat_scale(m) * k)),
				p0    = {f32(p0[0] * k), f32(p0[1] * k)},
				p1    = {f32(p1[0] * k), f32(p1[1] * k)},
			})

		case "polyline", "polygon":
			pts_s, _ := svg_attr(ch, "points")
			nums := extract_floats(pts_s, context.temp_allocator)
			if len(nums) >= 4 {
				col := apply_alpha(parse_color_argb(p.stroke != "none" ? p.stroke : p.fill, COLOR_BLACK), p.opacity, p.stroke_opacity)
				sid^ += 1
				st := Stroke{color = col, width = f32(max(0.3, p.stroke_width * mat_scale(m) * k)), stroke_id = sid^}
				for idx := 0; idx + 1 < len(nums); idx += 2 {
					tp := mat_apply(m, nums[idx], nums[idx + 1])
					append(&st.points, Point{f32(tp[0] * k), f32(tp[1] * k)})
				}
				if tag == "polygon" && len(st.points) > 0 do append(&st.points, st.points[0])
				append(&pg.strokes, st)
			}

		case "image":
			id_s, _ := svg_attr(ch, "id")
			if id_s == "thumbnail" do continue
			href, has_h := svg_attr(ch, "xlink:href")
			if !has_h do href, has_h = svg_attr(ch, "href")
			if !has_h do continue
			b64_idx := strings.index(href, "base64,")
			if b64_idx < 0 do continue
			b64_raw := strings.trim_space(href[b64_idx + 7:])
			b64_clean, _ := strings.remove_all(b64_raw, "\n", context.temp_allocator)
			b64_clean, _ = strings.remove_all(b64_clean, "\r", context.temp_allocator)
			if decoded, derr := base64.decode(b64_clean); derr == nil && len(decoded) > 0 {
				ix := parse_f64_prefix(svg_attr(ch, "x") or_else "0", 0)
				iy := parse_f64_prefix(svg_attr(ch, "y") or_else "0", 0)
				iw := parse_f64_prefix(svg_attr(ch, "width") or_else "100", 100)
				ih := parse_f64_prefix(svg_attr(ch, "height") or_else "100", 100)
				c0 := mat_apply(m, ix, iy)
				c1 := mat_apply(m, ix + iw, iy)
				c2 := mat_apply(m, ix + iw, iy + ih)
				c3 := mat_apply(m, ix, iy + ih)
				min_x := min(c0[0], c1[0], c2[0], c3[0])
				max_x := max(c0[0], c1[0], c2[0], c3[0])
				min_y := min(c0[1], c1[1], c2[1], c3[1])
				max_y := max(c0[1], c1[1], c2[1], c3[1])
				img_name := fmt.aprintf("%s.png", gen_braced_uuid(context.temp_allocator))
				doc.images[img_name] = decoded
				append(&pg.images, ImageItem{
					name     = img_name,
					x        = f32(min_x * k),
					y        = f32(min_y * k),
					w        = f32(max(1.0, (max_x - min_x) * k)),
					h        = f32(max(1.0, (max_y - min_y) * k)),
					extra_f4 = 360.0,
				})
			}

		case "text":
			sb := strings.builder_make(context.temp_allocator)
			for tv in ch.value {
				if s, is_s := tv.(string); is_s {
					strings.write_string(&sb, s)
				} else if tcid, is_tid := tv.(xml.Element_ID); is_tid {
					for sub_v in xdoc.elements[tcid].value {
						if s2, is_s2 := sub_v.(string); is_s2 do strings.write_string(&sb, s2)
					}
				}
			}
			txt := strings.trim_space(strings.to_string(sb))
			if len(txt) > 0 {
				tx := parse_f64_prefix(svg_attr(ch, "x") or_else "20", 20)
				ty := parse_f64_prefix(svg_attr(ch, "y") or_else "20", 20)
				tp := mat_apply(m, tx, ty)
				col := apply_alpha(parse_color_argb(p.fill, COLOR_BLACK), p.opacity, p.fill_opacity)
				append(&pg.texts, TextBox{
					x           = f32(tp[0] * k),
					y           = f32(tp[1] * k),
					w           = 800,
					h           = 40,
					text        = strings.clone(txt),
					font_family = "Sans",
					font_size   = 14.0,
					font_weight = 400,
					color       = col,
				})
			}
		}
	}
}

read_write_svgz :: proc(path: string, dpi := WRITE_DPI) -> (doc: Document, ok: bool) {
	raw, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(raw) == 0 do return doc, false

	svg_bytes, dec_ok := gzip_decompress(raw, context.temp_allocator)
	if !dec_ok || len(svg_bytes) == 0 do return doc, false

	xdoc, xerr := xml.parse_bytes(svg_bytes, xml.Options{
		flags = {.Decode_SGML_Entities, .Unbox_CDATA},
	}, allocator = context.temp_allocator)
	if xerr != .None || xdoc == nil do return doc, false

	doc.title = strings.clone(strings.trim_suffix(filepath.base(path), filepath.ext(path)))
	doc.style = default_paper_style()
	doc.style.paper_type = .Blank
	doc.style.show_margin = false

	// Collect write-page <svg> elements
	page_ids := make([dynamic]xml.Element_ID, 0, 8, context.temp_allocator)
	for &el, idx in xdoc.elements {
		if svg_local_tag(el.ident) == "svg" {
			cls, _ := svg_attr(&el, "class")
			if strings.contains(cls, "write-page") {
				append(&page_ids, xml.Element_ID(idx))
			}
		}
	}
	if len(page_ids) == 0 && len(xdoc.elements) > 0 {
		append(&page_ids, xml.Element_ID(0))
	}

	k := U_PER_INCH / dpi
	sid: i64 = 128

	for pid, page_idx in page_ids {
		pg_el := &xdoc.elements[pid]
		// Find inner <g class="write-content ..."> if present
		content_id := pid
		for val in pg_el.value {
			if cid, is_id := val.(xml.Element_ID); is_id {
				cls, _ := svg_attr(&xdoc.elements[cid], "class")
				if strings.contains(cls, "write-content") {
					content_id = cid
					break
				}
			}
		}
		content_el := &xdoc.elements[content_id]

		pw := parse_f64_prefix(svg_attr(pg_el, "width") or_else (svg_attr(content_el, "width") or_else "1240"), 1240)
		ph := parse_f64_prefix(svg_attr(pg_el, "height") or_else (svg_attr(content_el, "height") or_else "1755"), 1755)
		if page_idx == 0 {
			w_mm := f32(pw / dpi * MM_PER_INCH)
			h_mm := f32(ph / dpi * MM_PER_INCH)
			doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)

			xr := parse_f64_prefix(svg_attr(content_el, "xruling") or_else "0", 0)
			yr := parse_f64_prefix(svg_attr(content_el, "yruling") or_else "0", 0)
			ml := parse_f64_prefix(svg_attr(content_el, "marginLeft") or_else "0", 0)
			if pc, has_pc := svg_attr(content_el, "papercolor"); has_pc {
				doc.style.paper_color = fmt_color_rgb(parse_color_argb(pc, COLOR_WHITE))
			}
			if rc, has_rc := svg_attr(content_el, "rulecolor"); has_rc {
				doc.style.rule_color = fmt_color_rgb(parse_color_argb(rc, COLOR_RULE_DEFAULT))
			}
			if xr > 0 && yr > 0 {
				doc.style.paper_type = .Grid
				doc.style.x_spacing_mm = f32(math.round((xr / dpi * MM_PER_INCH) * 2.0) / 2.0)
				doc.style.y_spacing_mm = f32(math.round((yr / dpi * MM_PER_INCH) * 2.0) / 2.0)
			} else if yr > 0 {
				doc.style.paper_type = .Ruled
				sp := f32(math.round((yr / dpi * MM_PER_INCH) * 2.0) / 2.0)
				doc.style.x_spacing_mm = sp
				doc.style.y_spacing_mm = sp
			}
			if ml > 0 {
				doc.style.show_margin = true
				doc.style.margin_mm = f32(math.round((ml / dpi * MM_PER_INCH) * 2.0) / 2.0)
			}
		}

		pg := Page{
			uuid     = gen_braced_uuid(),
			width_u  = f32(pw * k),
			height_u = f32(ph * k),
		}
		write_walk_svg(xdoc, content_id, MAT_IDENT, default_svg_style(), k, &doc, &pg, &sid)
		append(&doc.pages, pg)
	}

	return doc, len(doc.pages) > 0
}

// =====================================================================
// STYLUS LABS WRITE (.svgz) WRITER
// =====================================================================

@(private = "file")
make_write_ribbon_d :: proc(pts: [][2]f64, width_px: f64, allocator := context.temp_allocator) -> string {
	hw := max(width_px * 0.5, 0.3)
	p := make([dynamic][2]f64, 0, len(pts), context.temp_allocator)
	append(&p, pts[0])
	for q in pts[1:] {
		last := p[len(p) - 1]
		if math.hypot(q[0] - last[0], q[1] - last[1]) >= 0.05 {
			append(&p, q)
		}
	}

	poly := make([dynamic][2]f64, 0, len(p) * 2 + 2, context.temp_allocator)
	if len(p) == 1 {
		for i in 0..<8 {
			ang := f64(i) * math.PI / 4.0
			append(&poly, [2]f64{p[0][0] + hw * math.cos(ang), p[0][1] + hw * math.sin(ang)})
		}
	} else {
		n := len(p)
		normals := make([dynamic][2]f64, n - 1, context.temp_allocator)
		for i in 0..<(n - 1) {
			dx := p[i + 1][0] - p[i][0]
			dy := p[i + 1][1] - p[i][1]
			ln := max(1e-6, math.hypot(dx, dy))
			normals[i] = {-dy / ln, dx / ln}
		}
		left := make([dynamic][2]f64, n, context.temp_allocator)
		right := make([dynamic][2]f64, n, context.temp_allocator)
		for i in 0..<n {
			nx, ny, sc := 0.0, 0.0, 1.0
			if i == 0 {
				nx, ny = normals[0][0], normals[0][1]
			} else if i == n - 1 {
				nx, ny = normals[n - 2][0], normals[n - 2][1]
			} else {
				mx := normals[i - 1][0] + normals[i][0]
				my := normals[i - 1][1] + normals[i][1]
				ml := math.hypot(mx, my)
				if ml < 1e-6 {
					nx, ny = normals[i][0], normals[i][1]
				} else {
					nx, ny = mx / ml, my / ml
					sc = min(2.0 / ml, 2.5)
				}
			}
			left[i]  = {p[i][0] + nx * hw * sc, p[i][1] + ny * hw * sc}
			right[i] = {p[i][0] - nx * hw * sc, p[i][1] - ny * hw * sc}
		}
		for pt in left do append(&poly, pt)
		for i := n - 1; i >= 0; i -= 1 do append(&poly, right[i])
	}

	sb := strings.builder_make(allocator)
	cx := math.round(poly[0][0] * 100.0) / 100.0
	cy := math.round(poly[0][1] * 100.0) / 100.0
	fmt.sbprintf(&sb, "M%.2f %.2f l", cx, cy)
	for i in 1..<len(poly) {
		dx := math.round((poly[i][0] - cx) * 100.0) / 100.0
		dy := math.round((poly[i][1] - cy) * 100.0) / 100.0
		if i > 1 do strings.write_byte(&sb, ' ')
		fmt.sbprintf(&sb, "%.2f %.2f", dx, dy)
		cx = math.round((cx + dx) * 100.0) / 100.0
		cy = math.round((cy + dy) * 100.0) / 100.0
	}
	return strings.to_string(sb)
}

@(private = "file")
write_svgz_stroke :: proc(sb: ^strings.Builder, pts_u: []Point, col: ColorRGBA, width_u: f32, s: f64) {
	if len(pts_u) == 0 do return
	pts := make([dynamic][2]f64, len(pts_u), context.temp_allocator)
	sx, sy := 0.0, 0.0
	for pt, i in pts_u {
		px, py := f64(pt.x) * s, f64(pt.y) * s
		pts[i] = {px, py}
		sx += px
		sy += py
	}
	wpx := max(0.5, f64(width_u) * s)
	d := make_write_ribbon_d(pts[:], wpx, context.temp_allocator)
	comx := sx / f64(len(pts))
	comy := sy / f64(len(pts))
	rgb := strings.to_upper(fmt_color_rgb(col, context.temp_allocator), context.temp_allocator)
	if col.a < 255 {
		fmt.sbprintf(sb, "    <path class=\"write-flat-pen\" fill=\"%s\" fill-opacity=\"%.3f\" stroke-width=\"%.3f\" __comx=\"%.3f\" __comy=\"%.3f\" d=\"%s\" />\n",
			rgb, f64(col.a) / 255.0, wpx, comx, comy, d)
	} else {
		fmt.sbprintf(sb, "    <path class=\"write-flat-pen\" fill=\"%s\" stroke-width=\"%.3f\" __comx=\"%.3f\" __comy=\"%.3f\" d=\"%s\" />\n",
			rgb, wpx, comx, comy, d)
	}
}

export_write_svgz :: proc(doc: ^Document, out_path: string, dpi := WRITE_DPI, dark_override := false, light_override := false) -> bool {
	if len(doc.pages) == 0 do return false

	s := dpi / U_PER_INCH
	w0_u, h0_u := page_size_u(doc, 0)
	pw := int(math.round(w0_u * s))
	ph := int(math.round(h0_u * s))
	if dpi == 150.0 && math.abs(doc.style.width_mm - 210.0) < 0.5 && math.abs(doc.style.height_mm - 297.0) < 0.5 {
		pw, ph = 1240, 1755
	}

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override, light_override)
	paper_hex := strings.to_upper(fmt_color_rgb(paper_col, context.temp_allocator), context.temp_allocator)
	rule_hex  := strings.to_upper(fmt_color_rgb(rule_col, context.temp_allocator), context.temp_allocator)
	mcol_hex  := strings.to_upper(fmt_color_rgb(margin_col, context.temp_allocator), context.temp_allocator)
	rule_argb := strings.to_upper(fmt_color_argb(ColorRGBA{rule_col.r, rule_col.g, rule_col.b, 255}, context.temp_allocator), context.temp_allocator)

	sb := strings.builder_make(context.temp_allocator)
	use_sb := strings.builder_make(context.temp_allocator)

	strings.write_string(&sb, "<svg id=\"write-document\" xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\">\n")
	strings.write_string(&sb, "<rect id=\"write-doc-background\" width=\"100%\" height=\"100%\" fill=\"#808080\"/>\n")

	x_off, gap := 10, 10
	y_cursor := 10

	for i in 0..<len(doc.pages) {
		pg := &doc.pages[i]
		wu, hu := page_size_u(doc, i)
		pg_w := int(math.round(wu * s))
		pg_h := int(math.round(hu * s))
		if dpi == 150.0 && math.abs(wu - 210.0 * U_PER_MM) < 3.0 && math.abs(hu - 297.0 * U_PER_MM) < 3.0 {
			pg_w, pg_h = 1240, 1755
		}
		pid := fmt.tprintf("page_%03d", i + 1)
		fmt.sbprintf(&use_sb, "  <use id=\"use_%s\" href=\"#%s\" x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\"/>\n",
			pid, pid, x_off, y_cursor, pg_w, pg_h)

		geo := compute_ruling(doc.style, wu, hu, context.temp_allocator)
		margin_px := geo.has_margin ? int(math.round(geo.margin_x * s)) : 0
		yruling := (doc.style.paper_type == .Ruled || doc.style.paper_type == .Grid) ? int(math.round(f64(doc.style.y_spacing_mm) / MM_PER_INCH * dpi)) : 0
		xruling := (doc.style.paper_type == .Grid) ? int(math.round(f64(doc.style.x_spacing_mm) / MM_PER_INCH * dpi)) : 0

		fmt.sbprintf(&sb, "<svg id=\"%s\" class=\"write-page\" color-interpolation=\"linearRGB\" x=\"%d\" y=\"%d\" width=\"%dpx\" height=\"%dpx\" xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\">\n",
			pid, x_off, y_cursor, pg_w, pg_h)
		fmt.sbprintf(&sb, "  <g class=\"write-content write-v3\" width=\"%d\" height=\"%d\" xruling=\"%d\" yruling=\"%d\" marginLeft=\"%d\" papercolor=\"%s\" rulecolor=\"%s\">\n",
			pg_w, pg_h, xruling, yruling, margin_px, paper_hex, rule_argb)
		fmt.sbprintf(&sb, "    <g class=\"ruleline write-std-ruling write-scale-down\" fill=\"none\" stroke=\"%s\" stroke-width=\"1\" shape-rendering=\"crispEdges\" vector-effect=\"non-scaling-stroke\">\n", rule_hex)
		fmt.sbprintf(&sb, "      <rect class=\"pagerect\" fill=\"%s\" stroke=\"none\" x=\"0\" y=\"0\" width=\"%d\" height=\"%d\" />\n", paper_hex, pg_w, pg_h)
		for y, yi in geo.h_lines {
			cls_s := yi == 0 ? " class=\"yrule_1\"" : ""
			fmt.sbprintf(&sb, "      <path%s d=\"M0 %d l%d 0\" />\n", cls_s, int(math.round(y * s)), pg_w)
		}
		for x in geo.v_lines {
			fmt.sbprintf(&sb, "      <path d=\"M%d 0 l0 %d\" />\n", int(math.round(x * s)), pg_h)
		}
		if len(geo.dot_rows) > 0 && len(geo.dot_cols) > 0 {
			for y in geo.dot_rows {
				for x in geo.dot_cols {
					fmt.sbprintf(&sb, "      <circle cx=\"%.2f\" cy=\"%.2f\" r=\"1.2\" fill=\"%s\" stroke=\"none\" />\n", x * s, y * s, rule_hex)
				}
			}
		}
		if margin_px > 0 {
			fmt.sbprintf(&sb, "      <path class=\"leftmargin\" stroke=\"%s\" d=\"M%d 0 l0 %d\" />\n", mcol_hex, margin_px, pg_h)
		}
		strings.write_string(&sb, "    </g>\n")

		// Images
		for im, ni in pg.images {
			data, has := doc.images[im.name]
			if !has || len(data) == 0 do continue
			b64 := base64.encode(data, allocator = context.temp_allocator)
			ix, iy, iw, ih := f64(im.x) * s, f64(im.y) * s, f64(im.w) * s, f64(im.h) * s
			fmt.sbprintf(&sb, "    <image id=\"img_%03d_%d\" x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" preserveAspectRatio=\"none\" xlink:href=\"data:image/png;base64,%s\" />\n",
				i + 1, ni + 1, ix, iy, iw, ih, b64)
		}

		// Strokes
		for sk in pg.strokes {
			col := adapt_ink_color(sk.color, is_dark, light_override)
			write_svgz_stroke(&sb, sk.points[:], col, sk.width, s)
		}

		// Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			switch sh.kind {
			case .Line:
				pts := [2]Point{sh.p0, sh.p1}
				write_svgz_stroke(&sb, pts[:], col, sh.width, s)
			case .Arrow:
				pts := [2]Point{sh.p0, sh.p1}
				write_svgz_stroke(&sb, pts[:], col, sh.width, s)
				ang := math.atan2(f64(sh.p1.y - sh.p0.y), f64(sh.p1.x - sh.p0.x))
				head := max(8.0, f64(sh.width) * 4.5)
				spread := 0.45
				head_pts := [3]Point{
					{f32(f64(sh.p1.x) - head * math.cos(ang - spread)), f32(f64(sh.p1.y) - head * math.sin(ang - spread))},
					sh.p1,
					{f32(f64(sh.p1.x) - head * math.cos(ang + spread)), f32(f64(sh.p1.y) - head * math.sin(ang + spread))},
				}
				write_svgz_stroke(&sb, head_pts[:], col, sh.width, s)
			case .Ellipse:
				pts := sample_ellipse_points(sh.x, sh.y, sh.w, sh.h, sh.rotation, 48, context.temp_allocator)
				write_svgz_stroke(&sb, pts[:], col, sh.width, s)
			case .Rectangle:
				pts := sample_rect_points(sh.x, sh.y, sh.w, sh.h, context.temp_allocator)
				write_svgz_stroke(&sb, pts[:], col, sh.width, s)
			}
		}

		// Text boxes
		for tb in pg.texts {
			if len(tb.text) == 0 do continue
			col := adapt_ink_color(tb.color, is_dark, light_override)
			fpx := f64(tb.font_size > 1.0 ? tb.font_size : 14.0) * dpi / 72.0
			fmt.sbprintf(&sb, "    <text x=\"%.2f\" y=\"%.2f\" fill=\"%s\" font-size=\"%.1f\">%s</text>\n",
				f64(tb.x) * s, f64(tb.y) * s + fpx,
				fmt_color_rgb(col, context.temp_allocator), fpx,
				strings.clone(tb.text, context.temp_allocator))
		}

		strings.write_string(&sb, "  </g>\n</svg>\n")
		y_cursor += pg_h + gap
	}

	thumb_b64 := ""
	if thumb, tok := render_page_png_bytes(doc, 0, 200, dark_override, light_override, context.temp_allocator); tok {
		thumb_b64 = base64.encode(thumb, allocator = context.temp_allocator)
	}
	strings.write_string(&sb, "<defs id=\"write-defs\">\n")
	if len(thumb_b64) > 0 {
		fmt.sbprintf(&sb, "<image id=\"thumbnail\" xlink:href=\"data:image/png;base64,%s\"/>\n", thumb_b64)
	}
	strings.write_string(&sb, "<g id=\"write-pages\">\n")
	strings.write_string(&sb, strings.to_string(use_sb))
	strings.write_string(&sb, "</g>\n<script type=\"text/writeconfig\">\n  <int name=\"docFormatVersion\" value=\"2\" />\n  <int name=\"pageNum\" value=\"0\" />\n  <float name=\"xOffset\" value=\"0.0\" />\n  <float name=\"yOffset\" value=\"0.0\" />\n</script>\n<style type=\"text/css\"><![CDATA[\n")
	fmt.sbprintf(&sb, "  #write-document, #write-doc-background {{ width: %dpx; height: %dpx; }}\n", pw + 2 * x_off, y_cursor)
	strings.write_string(&sb, "]]></style>\n</defs>\n</svg>\n")

	gz, gok := gzip_compress(transmute([]u8)strings.to_string(sb), context.temp_allocator)
	if !gok do return false
	return os.write_entire_file(out_path, gz) == nil
}
