module main

import math

struct ColorRGBA {
mut:
	r u8
	g u8
	b u8
	a u8
}

const color_black = ColorRGBA{0, 0, 0, 255}
const color_white = ColorRGBA{255, 255, 255, 255}
const color_rule_default = ColorRGBA{224, 224, 224, 255}
const color_margin_default = ColorRGBA{219, 84, 75, 255}

@[inline]
fn hex_nibble(ch u8) (u8, bool) {
	if ch >= `0` && ch <= `9` {
		return ch - `0`, true
	}
	if ch >= `a` && ch <= `f` {
		return ch - `a` + 10, true
	}
	if ch >= `A` && ch <= `F` {
		return ch - `A` + 10, true
	}
	return 0, false
}

@[direct_array_access; inline]
fn hex_byte(s string, off int) (u8, bool) {
	if off + 2 > s.len {
		return 0, false
	}
	hi, ok1 := hex_nibble(s[off])
	lo, ok2 := hex_nibble(s[off + 1])
	if !ok1 || !ok2 {
		return 0, false
	}
	return (hi << 4) | lo, true
}

// Parse color in Scrivano / Write / CSS dialect (#RGB, #RRGGBB, #AARRGGBB, named, rgb()).
@[direct_array_access]
fn parse_color_argb(raw string, fallback ColorRGBA) ColorRGBA {
	trimmed := raw.trim_space()
	if trimmed.len == 0 {
		return fallback
	}
	// Fast path for hex colors without allocating a lowercased copy
	if trimmed[0] == `#` {
		hlen := trimmed.len - 1
		if hlen == 6 {
			r, ok1 := hex_byte(trimmed, 1)
			g, ok2 := hex_byte(trimmed, 3)
			b, ok3 := hex_byte(trimmed, 5)
			if ok1 && ok2 && ok3 {
				return ColorRGBA{r, g, b, 255}
			}
		} else if hlen == 8 {
			a, ok0 := hex_byte(trimmed, 1)
			r, ok1 := hex_byte(trimmed, 3)
			g, ok2 := hex_byte(trimmed, 5)
			b, ok3 := hex_byte(trimmed, 7)
			if ok0 && ok1 && ok2 && ok3 {
				return ColorRGBA{r, g, b, a}
			}
		} else if hlen == 3 {
			r, ok1 := hex_nibble(trimmed[1])
			g, ok2 := hex_nibble(trimmed[2])
			b, ok3 := hex_nibble(trimmed[3])
			if ok1 && ok2 && ok3 {
				return ColorRGBA{r * 17, g * 17, b * 17, 255}
			}
		}
		return fallback
	}
	s := trimmed.to_lower()
	if s == 'currentcolor' || s == 'inherit' {
		return fallback
	}
	match s {
		'black' { return ColorRGBA{0, 0, 0, 255} }
		'white' { return ColorRGBA{255, 255, 255, 255} }
		'red' { return ColorRGBA{255, 0, 0, 255} }
		'green' { return ColorRGBA{0, 128, 0, 255} }
		'blue' { return ColorRGBA{0, 0, 255, 255} }
		'yellow' { return ColorRGBA{255, 255, 0, 255} }
		'gray', 'grey' { return ColorRGBA{128, 128, 128, 255} }
		'orange' { return ColorRGBA{255, 165, 0, 255} }
		'purple' { return ColorRGBA{128, 0, 128, 255} }
		'cyan' { return ColorRGBA{0, 255, 255, 255} }
		'magenta' { return ColorRGBA{255, 0, 255, 255} }
		'none', 'transparent' { return ColorRGBA{0, 0, 0, 0} }
		else {}
	}
	if s.starts_with('rgb(') && s.ends_with(')') {
		inner := s[4..s.len - 1]
		parts := inner.split(',')
		if parts.len == 3 {
			r := int(fast_parse_f64_str(parts[0], -1))
			g := int(fast_parse_f64_str(parts[1], -1))
			b := int(fast_parse_f64_str(parts[2], -1))
			if r >= 0 && g >= 0 && b >= 0 {
				return ColorRGBA{
					r: u8(clamp_int(r, 0, 255))
					g: u8(clamp_int(g, 0, 255))
					b: u8(clamp_int(b, 0, 255))
					a: 255
				}
			}
		}
	}
	return fallback
}

// Parse Xournal++ color (#rrggbbaa or named Xournal++ colors).
@[direct_array_access]
fn parse_color_xopp(raw string, fallback ColorRGBA) ColorRGBA {
	trimmed := raw.trim_space()
	if trimmed.len == 0 {
		return fallback
	}
	if trimmed[0] == `#` {
		hlen := trimmed.len - 1
		if hlen == 8 {
			r, ok1 := hex_byte(trimmed, 1)
			g, ok2 := hex_byte(trimmed, 3)
			b, ok3 := hex_byte(trimmed, 5)
			a, ok4 := hex_byte(trimmed, 7)
			if ok1 && ok2 && ok3 && ok4 {
				return ColorRGBA{r, g, b, a}
			}
		} else if hlen == 6 {
			return parse_color_argb(trimmed, fallback)
		}
		return fallback
	}
	s := trimmed.to_lower()
	match s {
		'black' { return ColorRGBA{0, 0, 0, 255} }
		'blue' { return ColorRGBA{51, 51, 204, 255} }
		'red' { return ColorRGBA{255, 0, 0, 255} }
		'green' { return ColorRGBA{0, 128, 0, 255} }
		'gray' { return ColorRGBA{128, 128, 128, 255} }
		'lightblue' { return ColorRGBA{0, 192, 255, 255} }
		'lightgreen' { return ColorRGBA{0, 255, 0, 255} }
		'magenta' { return ColorRGBA{255, 0, 255, 255} }
		'orange' { return ColorRGBA{255, 128, 0, 255} }
		'yellow' { return ColorRGBA{255, 255, 0, 255} }
		'white' { return ColorRGBA{255, 255, 255, 255} }
		else {}
	}
	return fallback
}

fn fmt_color_argb(c ColorRGBA) string {
	mut b := []u8{cap: 9}
	buf_push_color_argb(mut b, c)
	return b.bytestr()
}

fn fmt_color_rgb(c ColorRGBA) string {
	mut b := []u8{cap: 7}
	buf_push_color_rgb(mut b, c)
	return b.bytestr()
}

fn fmt_color_rgb_upper(c ColorRGBA) string {
	mut b := []u8{cap: 7}
	buf_push_color_rgb_upper(mut b, c)
	return b.bytestr()
}

@[inline]
fn color_luma(c ColorRGBA) f64 {
	return (0.2126 * f64(c.r) + 0.7152 * f64(c.g) + 0.0722 * f64(c.b)) / 255.0
}

@[inline]
fn clamp_int(v int, lo int, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

@[inline]
fn clamp_f64(v f64, lo f64, hi f64) f64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// Compute effective paper, rule, and margin colors matching Scrivano's PDF export.
fn resolve_paper_colors(st PaperStyle, dark_override bool, light_override bool) (ColorRGBA, ColorRGBA, ColorRGBA, bool) {
	p_raw := st.paper_color.trim_space().to_lower()
	r_raw := st.rule_color.trim_space().to_lower()

	mut paper := parse_color_argb(st.paper_color, color_white)
	mut rule := parse_color_argb(st.rule_color, color_rule_default)
	margin := parse_color_argb(st.margin_color, color_margin_default)

	if p_raw == 'black' && r_raw == 'black' {
		paper = ColorRGBA{0x1e, 0x1e, 0x1e, 255}
		rule = ColorRGBA{0x42, 0x42, 0x42, 255}
	}

	if light_override {
		if color_luma(paper) < 0.4 {
			paper = color_white
			rule = color_rule_default
		}
		return paper, rule, margin, false
	}

	if dark_override {
		if color_luma(paper) > 0.6 {
			paper = ColorRGBA{0x00, 0x00, 0x00, 255}
			rule = ColorRGBA{0x1f, 0x1f, 0x1f, 255}
		}
		return paper, rule, margin, true
	}

	return paper, rule, margin, color_luma(paper) < 0.35
}

@[inline]
fn adapt_ink_color(c ColorRGBA, is_dark_paper bool, light_override bool) ColorRGBA {
	if light_override {
		if color_luma(c) > 0.85 {
			return ColorRGBA{0, 0, 0, c.a}
		}
		return c
	}
	if is_dark_paper {
		if c.r <= 25 && c.g <= 25 && c.b <= 25 {
			return ColorRGBA{255, 255, 255, c.a}
		}
		if color_luma(c) < 0.22 {
			r := u8(clamp_int(int(math.round(f64(c.r) * 1.45 + 45.0)), 0, 255))
			g := u8(clamp_int(int(math.round(f64(c.g) * 1.45 + 45.0)), 0, 255))
			b := u8(clamp_int(int(math.round(f64(c.b) * 1.45 + 45.0)), 0, 255))
			return ColorRGBA{r, g, b, c.a}
		}
	}
	return c
}
