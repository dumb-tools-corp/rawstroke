module main

import math
import os

// =====================================================================
// STYLUS LABS WRITE (.svgz / .svg) ZERO-COPY STREAMING READER & WRITER
// Coordinate system: 150 px/in (A4 = 1240 x 1755 px) => Scrivano->Write = 150/160
// =====================================================================

struct Matrix2D {
	a f64 = 1.0
	b f64
	c f64
	d f64 = 1.0
	e f64
	f f64
}

const mat_ident = Matrix2D{1.0, 0.0, 0.0, 1.0, 0.0, 0.0}

@[inline]
fn mat_mul(m Matrix2D, n Matrix2D) Matrix2D {
	return Matrix2D{
		a: m.a * n.a + m.c * n.b
		b: m.b * n.a + m.d * n.b
		c: m.a * n.c + m.c * n.d
		d: m.b * n.c + m.d * n.d
		e: m.a * n.e + m.c * n.f + m.e
		f: m.b * n.e + m.d * n.f + m.f
	}
}

@[inline]
fn mat_apply_x(m Matrix2D, x f64, y f64) f64 {
	return m.a * x + m.c * y + m.e
}

@[inline]
fn mat_apply_y(m Matrix2D, x f64, y f64) f64 {
	return m.b * x + m.d * y + m.f
}

@[inline]
fn mat_scale(m Matrix2D) f64 {
	return math.sqrt(math.abs(m.a * m.d - m.b * m.c))
}

@[direct_array_access]
fn extract_floats_str(s string) []f64 {
	mut out := []f64{cap: 16}
	mut i := 0
	n := s.len
	for i < n {
		for i < n {
			ch := s[i]
			if (ch >= `0` && ch <= `9`) || ch == `.` || ch == `-` || ch == `+` {
				break
			}
			i++
		}
		if i >= n {
			break
		}
		v, next_i, ok := fast_parse_f64_at(s.str, n, i)
		if ok {
			out << v
			i = next_i
		} else {
			i++
		}
	}
	return out
}

@[direct_array_access]
fn parse_svg_transform(s string) Matrix2D {
	mut m := mat_ident
	if s.len == 0 {
		return m
	}
	mut i := 0
	n := s.len
	for i < n {
		for i < n && (s[i] == ` ` || s[i] == `\t` || s[i] == `\n` || s[i] == `,`) {
			i++
		}
		name_start := i
		for i < n && ((s[i] >= `a` && s[i] <= `z`) || (s[i] >= `A` && s[i] <= `Z`)) {
			i++
		}
		name := s[name_start..i].to_lower()
		for i < n && s[i] != `(` {
			i++
		}
		if i >= n {
			break
		}
		i++
		arg_start := i
		for i < n && s[i] != `)` {
			i++
		}
		args_str := s[arg_start..i]
		if i < n {
			i++
		}
		a := extract_floats_str(args_str)
		mut t := mat_ident
		match name {
			'matrix' {
				if a.len >= 6 {
					t = Matrix2D{a[0], a[1], a[2], a[3], a[4], a[5]}
				}
			}
			'translate' {
				if a.len >= 1 {
					t = Matrix2D{1, 0, 0, 1, a[0], if a.len >= 2 { a[1] } else { 0.0 }}
				}
			}
			'scale' {
				if a.len >= 1 {
					t = Matrix2D{a[0], 0, 0, if a.len >= 2 { a[1] } else { a[0] }, 0, 0}
				}
			}
			'rotate' {
				if a.len >= 1 {
					rad := a[0] * math.pi / 180.0
					c := math.cos(rad)
					sn := math.sin(rad)
					t = Matrix2D{c, sn, -sn, c, 0, 0}
					if a.len >= 3 {
						t = mat_mul(mat_mul(Matrix2D{1, 0, 0, 1, a[1], a[2]}, t), Matrix2D{1, 0, 0, 1, -a[1], -a[2]})
					}
				}
			}
			'skewx' {
				if a.len >= 1 {
					t = Matrix2D{1, 0, math.tan(a[0] * math.pi / 180.0), 1, 0, 0}
				}
			}
			'skewy' {
				if a.len >= 1 {
					t = Matrix2D{1, math.tan(a[0] * math.pi / 180.0), 0, 1, 0, 0}
				}
			}
			else {}
		}
		m = mat_mul(m, t)
	}
	return m
}

struct Vec2 {
	x f64
	y f64
}

@[direct_array_access]
fn sample_cubic_svg(mut cur []Vec2, p0 Vec2, p1 Vec2, p2 Vec2, p3 Vec2, steps int) {
	for k := 1; k <= steps; k++ {
		t := f64(k) / f64(steps)
		u := 1.0 - t
		u2 := u * u
		t2 := t * t
		px := u2 * u * p0.x + 3.0 * u2 * t * p1.x + 3.0 * u * t2 * p2.x + t2 * t * p3.x
		py := u2 * u * p0.y + 3.0 * u2 * t * p1.y + 3.0 * u * t2 * p2.y + t2 * t * p3.y
		cur << Vec2{px, py}
	}
}

// Zero-token-allocation direct SVG path parser!
@[direct_array_access]
fn parse_svg_path_direct(d string) [][]Vec2 {
	mut subs := [][]Vec2{cap: 2}
	mut cur := []Vec2{cap: 64}
	mut x := 0.0
	mut y := 0.0
	mut sx := 0.0
	mut sy := 0.0
	mut cmd := u8(0)
	mut has_lastc := false
	mut lastc := Vec2{}

	n := d.len
	mut i := 0
	for i < n {
		for i < n && (d[i] == ` ` || d[i] == `\t` || d[i] == `\n` || d[i] == `\r` || d[i] == `,`) {
			i++
		}
		if i >= n {
			break
		}
		ch := d[i]
		if (ch >= `A` && ch <= `Z`) || (ch >= `a` && ch <= `z`) {
			cmd = ch
			i++
			if cmd == `Z` || cmd == `z` {
				if cur.len > 0 {
					subs << cur
					cur = []Vec2{cap: 16}
				}
				x = sx
				y = sy
				has_lastc = false
				continue
			}
		} else if cmd == 0 || cmd == `Z` || cmd == `z` {
			break
		} else if cmd == `M` {
			cmd = `L`
		} else if cmd == `m` {
			cmd = `l`
		}

		rel := cmd >= `a` && cmd <= `z`
		up := if rel { cmd - 32 } else { cmd }
		mut argc := 0
		match up {
			`M`, `L`, `T` { argc = 2 }
			`H`, `V` { argc = 1 }
			`C` { argc = 6 }
			`S`, `Q` { argc = 4 }
			`A` { argc = 7 }
			else { break }
		}

		mut v := [7]f64{}
		mut ok_args := true
		for j := 0; j < argc; j++ {
			for i < n
				&& (d[i] == ` ` || d[i] == `\t` || d[i] == `\n` || d[i] == `\r` || d[i] == `,`) {
				i++
			}
			val, next_i, ok := fast_parse_f64_at(d.str, n, i)
			if !ok {
				ok_args = false
				break
			}
			v[j] = val
			i = next_i
		}
		if !ok_args {
			break
		}

		ox := if rel { x } else { 0.0 }
		oy := if rel { y } else { 0.0 }
		match up {
			`M` {
				if cur.len > 0 {
					subs << cur
					cur = []Vec2{cap: 16}
				}
				x = ox + v[0]
				y = oy + v[1]
				sx = x
				sy = y
				cur << Vec2{x, y}
				has_lastc = false
			}
			`L` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				x = ox + v[0]
				y = oy + v[1]
				cur << Vec2{x, y}
				has_lastc = false
			}
			`H` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				x = ox + v[0]
				cur << Vec2{x, y}
				has_lastc = false
			}
			`V` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				y = oy + v[0]
				cur << Vec2{x, y}
				has_lastc = false
			}
			`C` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				p1 := Vec2{ox + v[0], oy + v[1]}
				p2 := Vec2{ox + v[2], oy + v[3]}
				p3 := Vec2{ox + v[4], oy + v[5]}
				sample_cubic_svg(mut cur, Vec2{x, y}, p1, p2, p3, 8)
				x = p3.x
				y = p3.y
				lastc = p2
				has_lastc = true
			}
			`S` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				p1 := if has_lastc {
					Vec2{2.0 * x - lastc.x, 2.0 * y - lastc.y}
				} else {
					Vec2{x, y}
				}
				p2 := Vec2{ox + v[0], oy + v[1]}
				p3 := Vec2{ox + v[2], oy + v[3]}
				sample_cubic_svg(mut cur, Vec2{x, y}, p1, p2, p3, 8)
				x = p3.x
				y = p3.y
				lastc = p2
				has_lastc = true
			}
			`Q`, `T` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				q1 := if up == `Q` {
					Vec2{ox + v[0], oy + v[1]}
				} else if has_lastc {
					Vec2{2.0 * x - lastc.x, 2.0 * y - lastc.y}
				} else {
					Vec2{x, y}
				}
				q2 := if up == `Q` {
					Vec2{ox + v[2], oy + v[3]}
				} else {
					Vec2{ox + v[0], oy + v[1]}
				}
				p0 := Vec2{x, y}
				c1 := Vec2{p0.x + (2.0 / 3.0) * (q1.x - p0.x), p0.y + (2.0 / 3.0) * (q1.y - p0.y)}
				c2 := Vec2{q2.x + (2.0 / 3.0) * (q1.x - q2.x), q2.y + (2.0 / 3.0) * (q1.y - q2.y)}
				sample_cubic_svg(mut cur, p0, c1, c2, q2, 6)
				x = q2.x
				y = q2.y
				lastc = q1
				has_lastc = true
			}
			`A` {
				if cur.len == 0 {
					cur << Vec2{x, y}
				}
				x = ox + v[5]
				y = oy + v[6]
				cur << Vec2{x, y}
				has_lastc = false
			}
			else {}
		}
	}
	if cur.len > 0 {
		subs << cur
	}
	return subs
}

@[direct_array_access]
fn ribbon_to_centerline(poly_in []Vec2) ([]Vec2, f64, bool) {
	mut n := poly_in.len
	if n >= 2 {
		dx := poly_in[0].x - poly_in[n - 1].x
		dy := poly_in[0].y - poly_in[n - 1].y
		if dx * dx + dy * dy < 1e-12 {
			n--
		}
	}
	if n == 0 {
		return []Vec2{}, 0.0, false
	}

	mut min_x := poly_in[0].x
	mut max_x := poly_in[0].x
	mut min_y := poly_in[0].y
	mut max_y := poly_in[0].y
	mut sum_x := 0.0
	mut sum_y := 0.0
	for i := 0; i < n; i++ {
		p := poly_in[i]
		if p.x < min_x {
			min_x = p.x
		}
		if p.x > max_x {
			max_x = p.x
		}
		if p.y < min_y {
			min_y = p.y
		}
		if p.y > max_y {
			max_y = p.y
		}
		sum_x += p.x
		sum_y += p.y
	}
	if max_x - min_x < 4.0 && max_y - min_y < 4.0 {
		cx := sum_x / f64(n)
		cy := sum_y / f64(n)
		mut r_sum := 0.0
		for i := 0; i < n; i++ {
			r_sum += math.hypot(poly_in[i].x - cx, poly_in[i].y - cy)
		}
		w := 2.0 * r_sum / f64(n)
		return [Vec2{cx, cy}], if w > 0.5 { w } else { 0.5 }, true
	}
	if n < 4 || (n % 2) != 0 {
		return []Vec2{}, 0.0, false
	}

	half := n / 2
	mut pts := []Vec2{cap: half}
	mut w_sum := 0.0
	mut w_max := 0.0
	for i := 0; i < half; i++ {
		a := poly_in[i]
		b := poly_in[n - 1 - i]
		mx := (a.x + b.x) * 0.5
		my := (a.y + b.y) * 0.5
		w := math.hypot(a.x - b.x, a.y - b.y)
		if w > w_max {
			w_max = w
		}
		w_sum += w
		if pts.len == 0 {
			pts << Vec2{mx, my}
		} else {
			dx := mx - pts[pts.len - 1].x
			dy := my - pts[pts.len - 1].y
			if dx * dx + dy * dy > 1e-6 {
				pts << Vec2{mx, my}
			}
		}
	}
	if w_max > 40.0 {
		return []Vec2{}, 0.0, false
	}
	return pts, w_sum / f64(half), true
}

struct SvgStyle {
mut:
	fill           string = '#000000'
	stroke         string = 'none'
	stroke_width   f64    = 1.0
	opacity        f64    = 1.0
	fill_opacity   f64    = 1.0
	stroke_opacity f64    = 1.0
}

@[inline]
fn svg_apply_kv(mut st SvgStyle, k string, v string) {
	match k {
		'fill' { st.fill = v }
		'stroke' { st.stroke = v }
		'stroke-width' { st.stroke_width = fast_parse_f64_str(v, st.stroke_width) }
		'opacity' { st.opacity = fast_parse_f64_str(v, st.opacity) }
		'fill-opacity' { st.fill_opacity = fast_parse_f64_str(v, st.fill_opacity) }
		'stroke-opacity' { st.stroke_opacity = fast_parse_f64_str(v, st.stroke_opacity) }
		else {}
	}
}

fn merge_svg_style_attrs(attrs []XmlAttr, inh SvgStyle) SvgStyle {
	mut st := inh
	for a in attrs {
		if a.key == 'style' {
			parts := a.val.split(';')
			for p in parts {
				idx := p.index_u8(`:`)
				if idx >= 0 {
					svg_apply_kv(mut st, p[..idx].trim_space(), p[idx + 1..].trim_space())
				}
			}
		} else {
			svg_apply_kv(mut st, a.key, a.val)
		}
	}
	return st
}

@[inline]
fn svg_apply_alpha(c ColorRGBA, op1 f64, op2 f64) ColorRGBA {
	a := (f64(c.a) / 255.0) * op1 * op2
	return ColorRGBA{
		r: c.r
		g: c.g
		b: c.b
		a: u8(clamp_int(int(math.round(clamp_f64(a, 0.0, 1.0) * 255.0)), 0, 255))
	}
}

@[inline]
fn svg_local_tag_name(ident string) string {
	idx := ident.last_index_u8(`:`)
	if idx >= 0 {
		return ident[idx + 1..]
	}
	return ident
}

struct SvgStackFrame {
	mat          Matrix2D
	style        SvgStyle
	is_page      bool
	skip_subtree bool
}

@[direct_array_access]
fn read_write_svgz(path string, dpi f64) (Document, bool) {
	mut doc := Document{
		title: file_stem(path)
		style: default_paper_style()
	}
	doc.style.paper_type = .blank
	doc.style.show_margin = false

	raw := os.read_bytes(path) or { return doc, false }
	if raw.len == 0 {
		return doc, false
	}

	svg_bytes, dec_ok := gzip_decompress(raw)
	if !dec_ok || svg_bytes.len == 0 {
		return doc, false
	}

	k := u_per_inch / dpi
	mut sid := i64(128)
	n := svg_bytes.len
	mut i := 0

	mut stack := []SvgStackFrame{cap: 16}
	stack << SvgStackFrame{
		mat:          mat_ident
		style:        SvgStyle{}
		is_page:      false
		skip_subtree: false
	}

	mut has_write_pages := false
	mut in_page := false
	mut cur_page := Page{}
	mut got_first_page_meta := false
	mut skip_depth := 0

	// Quick check if document uses write-page <svg class="write-page">
	// (avoids creating a spurious page for the outer <svg id="write-document">)
	raw_view := unsafe { tos(svg_bytes.data, svg_bytes.len) }
	if raw_view.contains('write-page') {
		has_write_pages = true
	}

	for i < n {
		for i < n && svg_bytes[i] != `<` {
			i++
		}
		if i + 1 >= n {
			break
		}
		i++ // skip '<'

		// Processing instructions / comments / CDATA
		if svg_bytes[i] == `?` {
			for i + 1 < n && !(svg_bytes[i] == `?` && svg_bytes[i + 1] == `>`) {
				i++
			}
			i += 2
			continue
		}
		if svg_bytes[i] == `!` {
			if i + 2 < n && svg_bytes[i + 1] == `-` && svg_bytes[i + 2] == `-` {
				i += 3
				for i + 2 < n
					&& !(svg_bytes[i] == `-` && svg_bytes[i + 1] == `-` && svg_bytes[i + 2] == `>`) {
					i++
				}
				i += 3
			} else if i + 7 < n && svg_bytes[i + 1] == `[` {
				// <![CDATA[ ... ]]>
				i += 8
				for i + 2 < n
					&& !(svg_bytes[i] == `]` && svg_bytes[i + 1] == `]` && svg_bytes[i + 2] == `>`) {
					i++
				}
				i += 3
			} else {
				for i < n && svg_bytes[i] != `>` {
					i++
				}
				i++
			}
			continue
		}

		// Closing tag </...>
		if svg_bytes[i] == `/` {
			for i < n && svg_bytes[i] != `>` {
				i++
			}
			if i < n {
				i++
			}
			if stack.len > 1 {
				top := stack.pop()
				if top.skip_subtree && skip_depth > 0 {
					skip_depth--
				}
				if top.is_page && in_page {
					doc.pages << cur_page
					in_page = false
				}
			}
			continue
		}

		// Opening tag <name ...>
		t_start := i
		for i < n && svg_bytes[i] != ` ` && svg_bytes[i] != `\t` && svg_bytes[i] != `\n`
			&& svg_bytes[i] != `\r` && svg_bytes[i] != `>` && svg_bytes[i] != `/` {
			i++
		}
		tag := svg_local_tag_name(unsafe { tos(&u8(svg_bytes.data) + t_start, i - t_start) })
		attr_start := i

		mut in_q := u8(0)
		for i < n {
			c := svg_bytes[i]
			if in_q != 0 {
				if c == in_q {
					in_q = 0
				}
			} else if c == `"` || c == `'` {
				in_q = c
			} else if c == `>` {
				break
			}
			i++
		}
		tag_end := i
		self_closing := tag_end > attr_start && svg_bytes[tag_end - 1] == `/`
		if i < n {
			i++
		}

		// If currently skipping a subtree (defs, script, style, ruleline, etc.)
		if skip_depth > 0 {
			if !self_closing {
				stack << SvgStackFrame{
					mat:          mat_ident
					style:        SvgStyle{}
					is_page:      false
					skip_subtree: true
				}
				skip_depth++
			}
			continue
		}

		parent := stack[stack.len - 1]
		attrs := parse_xml_attrs(svg_bytes, attr_start, tag_end)
		cls, _ := find_xml_attr(attrs, 'class')

		if tag == 'defs' || tag == 'script' || tag == 'style' || tag == 'title' || tag == 'desc'
			|| tag == 'metadata' || cls.contains('ruleline') {
			if !self_closing {
				stack << SvgStackFrame{
					mat:          parent.mat
					style:        parent.style
					is_page:      false
					skip_subtree: true
				}
				skip_depth++
			}
			continue
		}

		mut is_page_tag := false
		if tag == 'svg' {
			if !has_write_pages || cls.contains('write-page') {
				pw_s, _ := find_xml_attr(attrs, 'width')
				ph_s, _ := find_xml_attr(attrs, 'height')
				pw := fast_parse_f64_str(pw_s, 1240.0)
				ph := fast_parse_f64_str(ph_s, 1755.0)
				if !got_first_page_meta {
					w_mm := f32(pw / dpi * mm_per_inch)
					h_mm := f32(ph / dpi * mm_per_inch)
					doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm,
						h_mm)
				}
				cur_page = Page{
					uuid:     gen_braced_uuid()
					width_u:  f32(pw * k)
					height_u: f32(ph * k)
					strokes:  []Stroke{cap: 128}
				}
				in_page = true
				is_page_tag = true
			}
		} else if tag == 'g' && in_page && cls.contains('write-content') && !got_first_page_meta {
			got_first_page_meta = true
			xr_s, _ := find_xml_attr(attrs, 'xruling')
			yr_s, _ := find_xml_attr(attrs, 'yruling')
			ml_s, _ := find_xml_attr(attrs, 'marginLeft')
			xr := fast_parse_f64_str(xr_s, 0.0)
			yr := fast_parse_f64_str(yr_s, 0.0)
			ml := fast_parse_f64_str(ml_s, 0.0)
			pc, has_pc := find_xml_attr(attrs, 'papercolor')
			if has_pc {
				doc.style.paper_color = fmt_color_rgb(parse_color_argb(pc, color_white))
			}
			rc, has_rc := find_xml_attr(attrs, 'rulecolor')
			if has_rc {
				doc.style.rule_color = fmt_color_rgb(parse_color_argb(rc, color_rule_default))
			}
			if xr > 0 && yr > 0 {
				doc.style.paper_type = .grid
				doc.style.x_spacing_mm = f32(math.round((xr / dpi * mm_per_inch) * 2.0) / 2.0)
				doc.style.y_spacing_mm = f32(math.round((yr / dpi * mm_per_inch) * 2.0) / 2.0)
			} else if yr > 0 {
				doc.style.paper_type = .ruled
				sp := f32(math.round((yr / dpi * mm_per_inch) * 2.0) / 2.0)
				doc.style.x_spacing_mm = sp
				doc.style.y_spacing_mm = sp
			}
			if ml > 0 {
				doc.style.show_margin = true
				doc.style.margin_mm = f32(math.round((ml / dpi * mm_per_inch) * 2.0) / 2.0)
			}
		}

		tf_s, _ := find_xml_attr(attrs, 'transform')
		m := if is_page_tag {
			mat_ident
		} else if tf_s.len > 0 {
			mat_mul(parent.mat, parse_svg_transform(tf_s))
		} else {
			parent.mat
		}
		p := if is_page_tag { SvgStyle{} } else { merge_svg_style_attrs(attrs, parent.style) }

		if in_page {
			match tag {
				'path' {
					d_s, has_d := find_xml_attr(attrs, 'd')
					if has_d && d_s.len > 0 {
						fill_none := p.fill.trim_space().to_lower() == 'none'
						stroke_none := p.stroke.trim_space().to_lower() == 'none'
						subs := parse_svg_path_direct(d_s)
						sc := mat_scale(m)

						if !fill_none && stroke_none {
							col := svg_apply_alpha(parse_color_argb(p.fill, color_black),
								p.opacity, p.fill_opacity)
							for sub in subs {
								if sub.len < 2 {
									continue
								}
								mut poly := []Vec2{len: sub.len}
								for pi := 0; pi < sub.len; pi++ {
									poly[pi] = Vec2{mat_apply_x(m, sub[pi].x, sub[pi].y), mat_apply_y(m,
										sub[pi].x, sub[pi].y)}
								}
								center, wpx, ok := ribbon_to_centerline(poly)
								if ok {
									sid++
									mut pts := []Point{cap: center.len}
									for pt in center {
										pts << Point{f32(pt.x * k), f32(pt.y * k)}
									}
									wu := wpx * k
									cur_page.strokes << Stroke{
										color:          col
										width:          f32(if wu > 0.3 { wu } else { 0.3 })
										points:         pts
										stroke_id:      sid
										is_highlighter: col.a < 255
									}
								} else {
									sid++
									mut pts := []Point{cap: poly.len + 1}
									for pt in poly {
										pts << Point{f32(pt.x * k), f32(pt.y * k)}
									}
									pts << Point{f32(poly[0].x * k), f32(poly[0].y * k)}
									wu := 1.5 * k
									cur_page.strokes << Stroke{
										color:          col
										width:          f32(if wu > 0.5 { wu } else { 0.5 })
										points:         pts
										stroke_id:      sid
										is_highlighter: col.a < 255
									}
								}
							}
						} else if !stroke_none {
							col := svg_apply_alpha(parse_color_argb(p.stroke, color_black),
								p.opacity, p.stroke_opacity)
							wu_raw := p.stroke_width * sc * k
							w_u := f32(if wu_raw > 0.3 { wu_raw } else { 0.3 })
							for sub in subs {
								if sub.len == 0 {
									continue
								}
								sid++
								mut pts := []Point{cap: sub.len}
								for pt in sub {
									pts << Point{f32(mat_apply_x(m, pt.x, pt.y) * k), f32(mat_apply_y(m,
										pt.x, pt.y) * k)}
								}
								cur_page.strokes << Stroke{
									color:          col
									width:          w_u
									points:         pts
									stroke_id:      sid
									is_highlighter: col.a < 255
								}
							}
						}
					}
				}
				'line' {
					x1_s, _ := find_xml_attr(attrs, 'x1')
					y1_s, _ := find_xml_attr(attrs, 'y1')
					x2_s, _ := find_xml_attr(attrs, 'x2')
					y2_s, _ := find_xml_attr(attrs, 'y2')
					x1 := fast_parse_f64_str(x1_s, 0)
					y1 := fast_parse_f64_str(y1_s, 0)
					x2 := fast_parse_f64_str(x2_s, 0)
					y2 := fast_parse_f64_str(y2_s, 0)
					col := svg_apply_alpha(parse_color_argb(if p.stroke != 'none' {
						p.stroke
					} else {
						p.fill
					}, color_black), p.opacity, p.stroke_opacity)
					wu := p.stroke_width * mat_scale(m) * k
					cur_page.shapes << Shape{
						kind:  .line
						color: col
						width: f32(if wu > 0.3 { wu } else { 0.3 })
						p0:    Point{f32(mat_apply_x(m, x1, y1) * k), f32(mat_apply_y(m, x1, y1) * k)}
						p1:    Point{f32(mat_apply_x(m, x2, y2) * k), f32(mat_apply_y(m, x2, y2) * k)}
					}
				}
				'polyline', 'polygon' {
					pts_s, _ := find_xml_attr(attrs, 'points')
					nums := extract_floats_str(pts_s)
					if nums.len >= 4 {
						col := svg_apply_alpha(parse_color_argb(if p.stroke != 'none' {
							p.stroke
						} else {
							p.fill
						}, color_black), p.opacity, p.stroke_opacity)
						sid++
						mut pts := []Point{cap: nums.len / 2 + 1}
						for idx := 0; idx + 1 < nums.len; idx += 2 {
							pts << Point{f32(mat_apply_x(m, nums[idx], nums[idx + 1]) * k), f32(mat_apply_y(m,
								nums[idx], nums[idx + 1]) * k)}
						}
						if tag == 'polygon' && pts.len > 0 {
							pts << pts[0]
						}
						wu := p.stroke_width * mat_scale(m) * k
						cur_page.strokes << Stroke{
							color:     col
							width:     f32(if wu > 0.3 { wu } else { 0.3 })
							points:    pts
							stroke_id: sid
						}
					}
				}
				'image' {
					id_s, _ := find_xml_attr(attrs, 'id')
					if id_s != 'thumbnail' {
						mut href, mut has_h := find_xml_attr(attrs, 'xlink:href')
						if !has_h {
							href, has_h = find_xml_attr(attrs, 'href')
						}
						if has_h {
							if b64_idx := href.index('base64,') {
								decoded := fast_base64_decode(unsafe { href.str + b64_idx + 7 },
									href.len - (b64_idx + 7))
								if decoded.len > 0 {
									ix_s, _ := find_xml_attr(attrs, 'x')
									iy_s, _ := find_xml_attr(attrs, 'y')
									iw_s, _ := find_xml_attr(attrs, 'width')
									ih_s, _ := find_xml_attr(attrs, 'height')
									ix := fast_parse_f64_str(ix_s, 0)
									iy := fast_parse_f64_str(iy_s, 0)
									iw := fast_parse_f64_str(iw_s, 100)
									ih := fast_parse_f64_str(ih_s, 100)
									c0x, c0y := mat_apply_x(m, ix, iy), mat_apply_y(m, ix, iy)
									c1x, c1y := mat_apply_x(m, ix + iw, iy), mat_apply_y(m,
										ix + iw, iy)
									c2x, c2y := mat_apply_x(m, ix + iw, iy + ih), mat_apply_y(m,
										ix + iw, iy + ih)
									c3x, c3y := mat_apply_x(m, ix, iy + ih), mat_apply_y(m, ix,
										iy + ih)
									min_x := math.min(math.min(c0x, c1x), math.min(c2x, c3x))
									max_x := math.max(math.max(c0x, c1x), math.max(c2x, c3x))
									min_y := math.min(math.min(c0y, c1y), math.min(c2y, c3y))
									max_y := math.max(math.max(c0y, c1y), math.max(c2y, c3y))
									img_name := '${gen_braced_uuid()}.png'
									doc.images[img_name] = decoded
									rw := (max_x - min_x) * k
									rh := (max_y - min_y) * k
									cur_page.images << ImageItem{
										name:     img_name
										x:        f32(min_x * k)
										y:        f32(min_y * k)
										w:        f32(if rw > 1.0 { rw } else { 1.0 })
										h:        f32(if rh > 1.0 { rh } else { 1.0 })
										extra_f4: 360.0
									}
								}
							}
						}
					}
				}
				'text' {
					if !self_closing {
						// Read inner text (including any <tspan> children) until </text>
						mut tbuf := []u8{cap: 64}
						for i < n {
							if svg_bytes[i] == `<` {
								if i + 6 < n && svg_bytes[i + 1] == `/`
									&& svg_bytes[i + 2] == `t` && svg_bytes[i + 3] == `e`
									&& svg_bytes[i + 4] == `x` && svg_bytes[i + 5] == `t` {
									for i < n && svg_bytes[i] != `>` {
										i++
									}
									if i < n {
										i++
									}
									break
								}
								for i < n && svg_bytes[i] != `>` {
									i++
								}
								if i < n {
									i++
								}
								continue
							}
							tbuf << svg_bytes[i]
							i++
						}
						txt := xml_unescape(tbuf.bytestr()).trim_space()
						if txt.len > 0 {
							tx_s, _ := find_xml_attr(attrs, 'x')
							ty_s, _ := find_xml_attr(attrs, 'y')
							tx := fast_parse_f64_str(tx_s, 20)
							ty := fast_parse_f64_str(ty_s, 20)
							col := svg_apply_alpha(parse_color_argb(p.fill, color_black),
								p.opacity, p.fill_opacity)
							cur_page.texts << TextBox{
								x:           f32(mat_apply_x(m, tx, ty) * k)
								y:           f32(mat_apply_y(m, tx, ty) * k)
								w:           800
								h:           40
								text:        txt
								font_family: 'Sans'
								font_size:   14.0
								font_weight: 400
								color:       col
							}
						}
						continue
					}
				}
				else {}
			}
		}

		if !self_closing {
			stack << SvgStackFrame{
				mat:          m
				style:        p
				is_page:      is_page_tag
				skip_subtree: false
			}
		}
	}

	if in_page {
		doc.pages << cur_page
	}

	return doc, doc.pages.len > 0
}

// =====================================================================
// STYLUS LABS WRITE (.svgz) FAST WRITER
// =====================================================================

@[direct_array_access]
fn append_write_ribbon_d(mut sb []u8, pts []Vec2, width_px f64) {
	hw := if width_px * 0.5 > 0.3 { width_px * 0.5 } else { 0.3 }
	mut p := []Vec2{cap: pts.len}
	p << pts[0]
	for i := 1; i < pts.len; i++ {
		last := p[p.len - 1]
		dx := pts[i].x - last.x
		dy := pts[i].y - last.y
		if dx * dx + dy * dy >= 0.0025 {
			p << pts[i]
		}
	}

	mut poly := []Vec2{cap: p.len * 2 + 2}
	if p.len == 1 {
		for i := 0; i < 8; i++ {
			ang := f64(i) * math.pi / 4.0
			poly << Vec2{p[0].x + hw * math.cos(ang), p[0].y + hw * math.sin(ang)}
		}
	} else {
		n := p.len
		mut normals := []Vec2{len: n - 1}
		for i := 0; i < n - 1; i++ {
			dx := p[i + 1].x - p[i].x
			dy := p[i + 1].y - p[i].y
			ln_raw := math.hypot(dx, dy)
			ln := if ln_raw > 1e-6 { ln_raw } else { 1e-6 }
			normals[i] = Vec2{-dy / ln, dx / ln}
		}
		mut left := []Vec2{len: n}
		mut right := []Vec2{len: n}
		for i := 0; i < n; i++ {
			mut nx := 0.0
			mut ny := 0.0
			mut sc := 1.0
			if i == 0 {
				nx = normals[0].x
				ny = normals[0].y
			} else if i == n - 1 {
				nx = normals[n - 2].x
				ny = normals[n - 2].y
			} else {
				mx := normals[i - 1].x + normals[i].x
				my := normals[i - 1].y + normals[i].y
				ml := math.hypot(mx, my)
				if ml < 1e-6 {
					nx = normals[i].x
					ny = normals[i].y
				} else {
					nx = mx / ml
					ny = my / ml
					sc = if 2.0 / ml < 2.5 { 2.0 / ml } else { 2.5 }
				}
			}
			left[i] = Vec2{p[i].x + nx * hw * sc, p[i].y + ny * hw * sc}
			right[i] = Vec2{p[i].x - nx * hw * sc, p[i].y - ny * hw * sc}
		}
		for pt in left {
			poly << pt
		}
		for i := n - 1; i >= 0; i-- {
			poly << right[i]
		}
	}

	mut cx := math.round(poly[0].x * 100.0) / 100.0
	mut cy := math.round(poly[0].y * 100.0) / 100.0
	sb << `M`
	buf_push_f64_2(mut sb, cx)
	sb << ` `
	buf_push_f64_2(mut sb, cy)
	buf_push_str(mut sb, ' l')
	for i := 1; i < poly.len; i++ {
		dx := math.round((poly[i].x - cx) * 100.0) / 100.0
		dy := math.round((poly[i].y - cy) * 100.0) / 100.0
		if i > 1 {
			sb << ` `
		}
		buf_push_f64_2(mut sb, dx)
		sb << ` `
		buf_push_f64_2(mut sb, dy)
		cx = math.round((cx + dx) * 100.0) / 100.0
		cy = math.round((cy + dy) * 100.0) / 100.0
	}
}

@[direct_array_access]
fn write_svgz_stroke(mut sb []u8, pts_u []Point, col ColorRGBA, width_u f32, s f64) {
	if pts_u.len == 0 {
		return
	}
	mut pts := []Vec2{len: pts_u.len}
	mut sx := 0.0
	mut sy := 0.0
	for i := 0; i < pts_u.len; i++ {
		px := f64(pts_u[i].x) * s
		py := f64(pts_u[i].y) * s
		pts[i] = Vec2{px, py}
		sx += px
		sy += py
	}
	wpx_raw := f64(width_u) * s
	wpx := if wpx_raw > 0.5 { wpx_raw } else { 0.5 }
	comx := sx / f64(pts.len)
	comy := sy / f64(pts.len)

	buf_push_str(mut sb, '    <path class="write-flat-pen" fill="')
	buf_push_color_rgb_upper(mut sb, col)
	if col.a < 255 {
		buf_push_str(mut sb, '" fill-opacity="')
		buf_push_f64_3(mut sb, f64(col.a) / 255.0)
	}
	buf_push_str(mut sb, '" stroke-width="')
	buf_push_f64_3(mut sb, wpx)
	buf_push_str(mut sb, '" __comx="')
	buf_push_f64_3(mut sb, comx)
	buf_push_str(mut sb, '" __comy="')
	buf_push_f64_3(mut sb, comy)
	buf_push_str(mut sb, '" d="')
	append_write_ribbon_d(mut sb, pts, wpx)
	buf_push_str(mut sb, '" />\n')
}

fn write_svgz_path_d(mut sb []u8, pts []Point, s f64, close bool) {
	if pts.len == 0 {
		return
	}
	sb << `M`
	buf_push_f64_2(mut sb, f64(pts[0].x) * s)
	sb << ` `
	buf_push_f64_2(mut sb, f64(pts[0].y) * s)
	for i := 1; i < pts.len; i++ {
		buf_push_str(mut sb, ' L')
		buf_push_f64_2(mut sb, f64(pts[i].x) * s)
		sb << ` `
		buf_push_f64_2(mut sb, f64(pts[i].y) * s)
	}
	if close {
		buf_push_str(mut sb, ' Z')
	}
}

fn write_svgz_stroked_path(mut sb []u8, pts []Point, col ColorRGBA, width_u f32, st StrokeStyle, fill_col ColorRGBA, close bool, s f64) {
	if pts.len < 2 {
		return
	}
	wpx := math.max(0.5, f64(width_u) * s)
	buf_push_str(mut sb, '    <path fill="')
	if fill_col.a > 0 {
		buf_push_color_rgb(mut sb, fill_col)
		if fill_col.a < 255 {
			buf_push_str(mut sb, '" fill-opacity="')
			buf_push_f64_3(mut sb, f64(fill_col.a) / 255.0)
		}
	} else {
		buf_push_str(mut sb, 'none')
	}
	buf_push_str(mut sb, '" stroke="')
	buf_push_color_rgb(mut sb, col)
	if col.a < 255 {
		buf_push_str(mut sb, '" stroke-opacity="')
		buf_push_f64_3(mut sb, f64(col.a) / 255.0)
	}
	buf_push_str(mut sb, '" stroke-width="')
	buf_push_f64_2(mut sb, wpx)
	buf_push_str(mut sb, '" stroke-linecap="round" stroke-linejoin="round"')
	match st {
		.dashed {
			buf_push_str(mut sb, ' stroke-dasharray="')
			buf_push_f64_1(mut sb, wpx * 4.0 + 2.0)
			sb << `,`
			buf_push_f64_1(mut sb, wpx * 2.5 + 2.0)
			sb << `"`
		}
		.dotted {
			buf_push_str(mut sb, ' stroke-dasharray="0.1,')
			buf_push_f64_1(mut sb, wpx * 2.5 + 1.5)
			sb << `"`
		}
		.solid {}
	}
	buf_push_str(mut sb, ' d="')
	write_svgz_path_d(mut sb, pts, s, close)
	buf_push_str(mut sb, '" />\n')
}

fn write_svgz_fill(mut sb []u8, poly []Point, fill_col ColorRGBA, fill_style FillStyle, width_u f32, s f64) {
	if fill_col.a == 0 || fill_style == .none || poly.len < 3 {
		return
	}
	match fill_style {
		.solid {
			buf_push_str(mut sb, '    <path fill="')
			buf_push_color_rgb(mut sb, fill_col)
			if fill_col.a < 255 {
				buf_push_str(mut sb, '" fill-opacity="')
				buf_push_f64_3(mut sb, f64(fill_col.a) / 255.0)
			}
			buf_push_str(mut sb, '" stroke="none" d="')
			write_svgz_path_d(mut sb, poly, s, true)
			buf_push_str(mut sb, '" />\n')
		}
		.hachure, .cross_hatch, .zigzag {
			spacing_u := math.max(8.0, f64(width_u) * 3.5)
			segs := compute_hachure_lines(poly, spacing_u, -41.0, fill_style == .cross_hatch,
				fill_style == .zigzag)
			if segs.len > 0 {
				wpx := math.max(0.5, f64(width_u) * s * 0.65)
				buf_push_str(mut sb, '    <path fill="none" stroke="')
				buf_push_color_rgb(mut sb, fill_col)
				if fill_col.a < 255 {
					buf_push_str(mut sb, '" stroke-opacity="')
					buf_push_f64_3(mut sb, f64(fill_col.a) / 255.0)
				}
				buf_push_str(mut sb, '" stroke-width="')
				buf_push_f64_2(mut sb, wpx)
				buf_push_str(mut sb, '" stroke-linecap="round" d="')
				for si, sg in segs {
					if si > 0 {
						sb << ` `
					}
					sb << `M`
					buf_push_f64_2(mut sb, f64(sg[0].x) * s)
					sb << ` `
					buf_push_f64_2(mut sb, f64(sg[0].y) * s)
					buf_push_str(mut sb, ' L')
					buf_push_f64_2(mut sb, f64(sg[1].x) * s)
					sb << ` `
					buf_push_f64_2(mut sb, f64(sg[1].y) * s)
				}
				buf_push_str(mut sb, '" />\n')
			}
		}
		.none {}
	}
}

fn write_svgz_arrowhead(mut sb []u8, tip Point, angle f64, size_u f64, kind ArrowheadKind, col ColorRGBA, paper_col ColorRGBA, width_u f32, s f64) {
	if kind == .none {
		return
	}
	ad := build_arrowhead_draw(tip, angle, size_u, kind)
	wpx := math.max(0.5, f64(width_u) * s)
	for st in ad.strokes {
		write_svgz_stroked_path(mut sb, st, col, width_u, .solid, ColorRGBA{}, false, s)
	}
	for poly in ad.filled_polys {
		write_svgz_stroked_path(mut sb, poly, col, width_u, .solid, col, true, s)
	}
	for poly in ad.outline_polys {
		write_svgz_stroked_path(mut sb, poly, col, width_u, .solid, paper_col, true, s)
	}
	for c in ad.filled_circles {
		buf_push_str(mut sb, '    <circle cx="')
		buf_push_f64_2(mut sb, c[0] * s)
		buf_push_str(mut sb, '" cy="')
		buf_push_f64_2(mut sb, c[1] * s)
		buf_push_str(mut sb, '" r="')
		buf_push_f64_2(mut sb, c[2] * s)
		buf_push_str(mut sb, '" fill="')
		buf_push_color_rgb(mut sb, col)
		buf_push_str(mut sb, '" stroke="')
		buf_push_color_rgb(mut sb, col)
		buf_push_str(mut sb, '" stroke-width="')
		buf_push_f64_2(mut sb, wpx)
		buf_push_str(mut sb, '" />\n')
	}
	for c in ad.outline_circles {
		buf_push_str(mut sb, '    <circle cx="')
		buf_push_f64_2(mut sb, c[0] * s)
		buf_push_str(mut sb, '" cy="')
		buf_push_f64_2(mut sb, c[1] * s)
		buf_push_str(mut sb, '" r="')
		buf_push_f64_2(mut sb, c[2] * s)
		buf_push_str(mut sb, '" fill="')
		buf_push_color_rgb(mut sb, paper_col)
		buf_push_str(mut sb, '" stroke="')
		buf_push_color_rgb(mut sb, col)
		buf_push_str(mut sb, '" stroke-width="')
		buf_push_f64_2(mut sb, wpx)
		buf_push_str(mut sb, '" />\n')
	}
}

fn export_write_svgz(doc &Document, out_path string, dpi f64, dark_override bool, light_override bool) bool {
	if doc.pages.len == 0 {
		return false
	}

	s := dpi / u_per_inch
	w0_u, _ := page_size_u(doc, 0)
	mut pw := int(math.round(w0_u * s))
	if dpi == 150.0 && math.abs(doc.style.width_mm - 210.0) < 0.5
		&& math.abs(doc.style.height_mm - 297.0) < 0.5 {
		pw = 1240
	}

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override,
		light_override)
	paper_hex := fmt_color_rgb_upper(paper_col)
	rule_hex := fmt_color_rgb_upper(rule_col)
	mcol_hex := fmt_color_rgb_upper(margin_col)
	rule_argb := fmt_color_argb(ColorRGBA{rule_col.r, rule_col.g, rule_col.b, 255}).to_upper()

	mut est := 8192
	for pg in doc.pages {
		for sk in pg.strokes {
			est += sk.points.len * 28 + 160
		}
	}
	mut sb := []u8{cap: est}
	mut use_sb := []u8{cap: doc.pages.len * 96}

	buf_push_str(mut sb, '<svg id="write-document" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">\n')
	buf_push_str(mut sb, '<rect id="write-doc-background" width="100%" height="100%" fill="#808080"/>\n')

	x_off := 10
	gap := 10
	mut y_cursor := 10

	for i in 0 .. doc.pages.len {
		pg := &doc.pages[i]
		wu, hu := page_size_u(doc, i)
		mut pg_w := int(math.round(wu * s))
		mut pg_h := int(math.round(hu * s))
		if dpi == 150.0 && math.abs(wu - 210.0 * u_per_mm) < 3.0
			&& math.abs(hu - 297.0 * u_per_mm) < 3.0 {
			pg_w = 1240
			pg_h = 1755
		}
		pid := 'page_${i + 1:03d}'
		buf_push_str(mut use_sb, '  <use id="use_${pid}" href="#${pid}" x="${x_off}" y="${y_cursor}" width="${pg_w}" height="${pg_h}"/>\n')

		geo := compute_ruling(doc.style, wu, hu)
		margin_px := if geo.has_margin { int(math.round(geo.margin_x * s)) } else { 0 }
		yruling := if doc.style.paper_type == .ruled || doc.style.paper_type == .grid {
			int(math.round(f64(doc.style.y_spacing_mm) / mm_per_inch * dpi))
		} else {
			0
		}
		xruling := if doc.style.paper_type == .grid {
			int(math.round(f64(doc.style.x_spacing_mm) / mm_per_inch * dpi))
		} else {
			0
		}

		buf_push_str(mut sb, '<svg id="${pid}" class="write-page" color-interpolation="linearRGB" x="${x_off}" y="${y_cursor}" width="${pg_w}px" height="${pg_h}px" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">\n')
		buf_push_str(mut sb, '  <g class="write-content write-v3" width="${pg_w}" height="${pg_h}" xruling="${xruling}" yruling="${yruling}" marginLeft="${margin_px}" papercolor="${paper_hex}" rulecolor="${rule_argb}">\n')
		buf_push_str(mut sb, '    <g class="ruleline write-std-ruling write-scale-down" fill="none" stroke="${rule_hex}" stroke-width="1" shape-rendering="crispEdges" vector-effect="non-scaling-stroke">\n')
		buf_push_str(mut sb, '      <rect class="pagerect" fill="${paper_hex}" stroke="none" x="0" y="0" width="${pg_w}" height="${pg_h}" />\n')

		for yi, y in geo.h_lines {
			if yi == 0 {
				buf_push_str(mut sb, '      <path class="yrule_1" d="M0 ')
			} else {
				buf_push_str(mut sb, '      <path d="M0 ')
			}
			buf_push_int(mut sb, int(math.round(y * s)))
			buf_push_str(mut sb, ' l')
			buf_push_int(mut sb, pg_w)
			buf_push_str(mut sb, ' 0" />\n')
		}
		for x in geo.v_lines {
			buf_push_str(mut sb, '      <path d="M')
			buf_push_int(mut sb, int(math.round(x * s)))
			buf_push_str(mut sb, ' 0 l0 ')
			buf_push_int(mut sb, pg_h)
			buf_push_str(mut sb, '" />\n')
		}
		if geo.dot_rows.len > 0 && geo.dot_cols.len > 0 {
			for y in geo.dot_rows {
				ys := y * s
				for x in geo.dot_cols {
					buf_push_str(mut sb, '      <circle cx="')
					buf_push_f64_2(mut sb, x * s)
					buf_push_str(mut sb, '" cy="')
					buf_push_f64_2(mut sb, ys)
					buf_push_str(mut sb, '" r="1.2" fill="${rule_hex}" stroke="none" />\n')
				}
			}
		}
		if margin_px > 0 {
			buf_push_str(mut sb, '      <path class="leftmargin" stroke="${mcol_hex}" d="M${margin_px} 0 l0 ${pg_h}" />\n')
		}
		buf_push_str(mut sb, '    </g>\n')

		// Images
		for ni, im in pg.images {
			data := doc.images[im.name] or { continue }
			if data.len == 0 {
				continue
			}
			mime := if im.mime_type.len > 0 { im.mime_type } else { 'image/png' }
			ix := f64(im.x) * s
			iy := f64(im.y) * s
			iw := f64(im.w) * s
			ih := f64(im.h) * s
			if im.link.len > 0 {
				buf_push_str(mut sb, '    <a xlink:href="')
				buf_push_xml_escaped(mut sb, im.link)
				buf_push_str(mut sb, '">\n')
			}
			buf_push_str(mut sb, '    <image id="img_${i + 1:03d}_${ni + 1}" x="')
			buf_push_f64_2(mut sb, ix)
			buf_push_str(mut sb, '" y="')
			buf_push_f64_2(mut sb, iy)
			buf_push_str(mut sb, '" width="')
			buf_push_f64_2(mut sb, iw)
			buf_push_str(mut sb, '" height="')
			buf_push_f64_2(mut sb, ih)
			if im.alpha < 255 {
				buf_push_str(mut sb, '" opacity="')
				buf_push_f64_3(mut sb, f64(im.alpha) / 255.0)
			}
			sx := if im.scale_x < 0.0 { -1.0 } else { 1.0 }
			sy := if im.scale_y < 0.0 { -1.0 } else { 1.0 }
			if (im.rotation != 0.0 && im.rotation != 360.0) || sx != 1.0 || sy != 1.0 {
				cx := ix + iw * 0.5
				cy := iy + ih * 0.5
				buf_push_str(mut sb, '" transform="translate(')
				buf_push_f64_2(mut sb, cx)
				sb << ` `
				buf_push_f64_2(mut sb, cy)
				sb << `)`
				if im.rotation != 0.0 && im.rotation != 360.0 {
					buf_push_str(mut sb, ' rotate(')
					buf_push_f64_2(mut sb, f64(im.rotation))
					sb << `)`
				}
				if sx != 1.0 || sy != 1.0 {
					buf_push_str(mut sb, ' scale(')
					buf_push_f64_1(mut sb, sx)
					sb << ` `
					buf_push_f64_1(mut sb, sy)
					sb << `)`
				}
				buf_push_str(mut sb, ' translate(')
				buf_push_f64_2(mut sb, -cx)
				sb << ` `
				buf_push_f64_2(mut sb, -cy)
				sb << `)`
			}
			buf_push_str(mut sb, '" preserveAspectRatio="none" xlink:href="data:')
			buf_push_str(mut sb, mime)
			buf_push_str(mut sb, ';base64,')
			buf_push_base64(mut sb, data)
			buf_push_str(mut sb, '" />\n')
			if im.link.len > 0 {
				buf_push_str(mut sb, '    </a>\n')
			}
		}

		// Strokes
		for sk in pg.strokes {
			if sk.fill_color.a > 0 && sk.points.len >= 3 {
				write_svgz_fill(mut sb, sk.points, sk.fill_color, sk.fill_style, sk.width, s)
			}
			col := adapt_ink_color(sk.color, is_dark, light_override)
			write_svgz_stroke(mut sb, sk.points, col, sk.width, s)
		}

		// Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			if sh.link.len > 0 {
				buf_push_str(mut sb, '    <a xlink:href="')
				buf_push_xml_escaped(mut sb, sh.link)
				buf_push_str(mut sb, '">\n')
			}
			match sh.kind {
				.line, .polyline {
					pts := shape_path_points(&sh)
					if pts.len >= 2 {
						if sh.closed && sh.fill_color.a > 0 && pts.len >= 3 {
							write_svgz_fill(mut sb, pts, sh.fill_color, sh.fill_style, sh.width,
								s)
						}
						if sh.stroke_style != .solid || sh.closed {
							write_svgz_stroked_path(mut sb, pts, col, sh.width, sh.stroke_style,
								ColorRGBA{}, sh.closed, s)
						} else {
							write_svgz_stroke(mut sb, pts, col, sh.width, s)
						}
					}
				}
				.arrow {
					pts := shape_path_points(&sh)
					if pts.len >= 2 {
						if sh.stroke_style != .solid {
							write_svgz_stroked_path(mut sb, pts, col, sh.width, sh.stroke_style,
								ColorRGBA{}, false, s)
						} else {
							write_svgz_stroke(mut sb, pts, col, sh.width, s)
						}
						s_ah, e_ah := shape_effective_arrowheads(&sh)
						h2 := f64(sh.width) * 4.5
						head := if h2 > 8.0 { h2 } else { 8.0 }
						if s_ah != .none {
							ang0 := math.atan2(f64(pts[0].y - pts[1].y), f64(pts[0].x - pts[1].x))
							write_svgz_arrowhead(mut sb, pts[0], ang0, head, s_ah, col, paper_col,
								sh.width, s)
						}
						if e_ah != .none {
							last := pts[pts.len - 1]
							prev := pts[pts.len - 2]
							ang1 := math.atan2(f64(last.y - prev.y), f64(last.x - prev.x))
							write_svgz_arrowhead(mut sb, last, ang1, head, e_ah, col, paper_col,
								sh.width, s)
						}
					}
				}
				.ellipse, .rectangle, .diamond {
					poly := shape_outline_polygon(&sh)
					if poly.len >= 3 {
						if sh.fill_color.a > 0 && sh.fill_style != .none {
							write_svgz_fill(mut sb, poly, sh.fill_color, sh.fill_style, sh.width,
								s)
						}
						if sh.stroke_style != .solid {
							write_svgz_stroked_path(mut sb, poly, col, sh.width, sh.stroke_style,
								ColorRGBA{}, true, s)
						} else {
							write_svgz_stroke(mut sb, poly, col, sh.width, s)
						}
					}
				}
			}
			if sh.link.len > 0 {
				buf_push_str(mut sb, '    </a>\n')
			}
		}

		// Text boxes
		for tb in pg.texts {
			if tb.text.len == 0 {
				continue
			}
			col := adapt_ink_color(tb.color, is_dark, light_override)
			fpx := f64(if tb.font_size > 1.0 { tb.font_size } else { f32(14.0) }) * dpi / 72.0
			lh_mult := if tb.line_height > 0.5 { f64(tb.line_height) } else { 1.25 }
			line_h := fpx * lh_mult
			tx_base := f64(tb.x) * s
			tw_px := f64(if tb.w > 4.0 { tb.w } else { f32(400.0) }) * s
			th_px := f64(if tb.h > 4.0 { tb.h } else { f32(40.0) }) * s
			anchor := match tb.text_align {
				.center { 'middle' }
				.right { 'end' }
				else { 'start' }
			}
			tx := match tb.text_align {
				.center { tx_base + tw_px * 0.5 }
				.right { tx_base + tw_px }
				else { tx_base }
			}
			lines := tb.text.split_into_lines()
			total_h := f64(lines.len) * line_h
			mut ty := f64(tb.y) * s + fpx
			if tb.vertical_align == .middle && th_px > total_h {
				ty = f64(tb.y) * s + (th_px - total_h) * 0.5 + fpx * 0.85
			} else if tb.vertical_align == .bottom && th_px > total_h {
				ty = f64(tb.y) * s + (th_px - total_h) + fpx * 0.85
			}
			if tb.link.len > 0 {
				buf_push_str(mut sb, '    <a xlink:href="')
				buf_push_xml_escaped(mut sb, tb.link)
				buf_push_str(mut sb, '">\n')
			}
			buf_push_str(mut sb, '    <text x="')
			buf_push_f64_2(mut sb, tx)
			buf_push_str(mut sb, '" y="')
			buf_push_f64_2(mut sb, ty)
			buf_push_str(mut sb, '" fill="')
			buf_push_color_rgb(mut sb, col)
			if col.a < 255 {
				buf_push_str(mut sb, '" fill-opacity="')
				buf_push_f64_3(mut sb, f64(col.a) / 255.0)
			}
			buf_push_str(mut sb, '" font-size="')
			buf_push_f64_1(mut sb, fpx)
			if tb.font_family.len > 0 {
				buf_push_str(mut sb, '" font-family="')
				buf_push_xml_escaped(mut sb, tb.font_family)
			}
			if anchor != 'start' {
				buf_push_str(mut sb, '" text-anchor="')
				buf_push_str(mut sb, anchor)
			}
			if tb.rotation != 0.0 && tb.rotation != 360.0 {
				cx := tx_base + tw_px * 0.5
				cy := f64(tb.y) * s + th_px * 0.5
				buf_push_str(mut sb, '" transform="rotate(')
				buf_push_f64_2(mut sb, f64(tb.rotation))
				sb << ` `
				buf_push_f64_2(mut sb, cx)
				sb << ` `
				buf_push_f64_2(mut sb, cy)
				sb << `)`
			}
			buf_push_str(mut sb, '">')
			if lines.len <= 1 {
				buf_push_xml_escaped(mut sb, tb.text)
			} else {
				for li, line in lines {
					buf_push_str(mut sb, '<tspan x="')
					buf_push_f64_2(mut sb, tx)
					if li > 0 {
						buf_push_str(mut sb, '" dy="')
						buf_push_f64_2(mut sb, line_h)
					}
					buf_push_str(mut sb, '">')
					buf_push_xml_escaped(mut sb, line)
					buf_push_str(mut sb, '</tspan>')
				}
			}
			buf_push_str(mut sb, '</text>\n')
			if tb.link.len > 0 {
				buf_push_str(mut sb, '    </a>\n')
			}
		}

		buf_push_str(mut sb, '  </g>\n</svg>\n')
		y_cursor += pg_h + gap
	}

	buf_push_str(mut sb, '<defs id="write-defs">\n')
	thumb, tok := render_page_png_bytes(doc, 0, 200, dark_override, light_override, false)
	if tok && thumb.len > 0 {
		buf_push_str(mut sb, '<image id="thumbnail" xlink:href="data:image/png;base64,')
		buf_push_base64(mut sb, thumb)
		buf_push_str(mut sb, '"/>\n')
	}
	buf_push_str(mut sb, '<g id="write-pages">\n')
	if use_sb.len > 0 {
		unsafe { sb.push_many(use_sb.data, use_sb.len) }
	}
	buf_push_str(mut sb, '</g>\n<script type="text/writeconfig">\n  <int name="docFormatVersion" value="2" />\n  <int name="pageNum" value="0" />\n  <float name="xOffset" value="0.0" />\n  <float name="yOffset" value="0.0" />\n</script>\n<style type="text/css"><![CDATA[\n')
	buf_push_str(mut sb, '  #write-document, #write-doc-background { width: ${pw + 2 * x_off}px; height: ${y_cursor}px; }\n')
	buf_push_str(mut sb, ']]></style>\n</defs>\n</svg>\n')

	gz, gok := gzip_compress(sb)
	if !gok {
		return false
	}
	os.write_file_array(out_path, gz) or { return false }
	return true
}
