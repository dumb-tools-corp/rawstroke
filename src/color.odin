package scrvn2write

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

ColorRGBA :: struct {
	r, g, b, a: u8,
}

COLOR_BLACK :: ColorRGBA{0, 0, 0, 255}
COLOR_WHITE :: ColorRGBA{255, 255, 255, 255}
COLOR_RULE_DEFAULT :: ColorRGBA{224, 224, 224, 255}
COLOR_MARGIN_DEFAULT :: ColorRGBA{219, 84, 75, 255}

hex_nibble :: proc(ch: u8) -> (u8, bool) {
	switch ch {
	case '0'..='9': return ch - '0', true
	case 'a'..='f': return ch - 'a' + 10, true
	case 'A'..='F': return ch - 'A' + 10, true
	}
	return 0, false
}

hex_byte :: proc(s: string) -> (u8, bool) {
	if len(s) < 2 do return 0, false
	hi, ok1 := hex_nibble(s[0])
	lo, ok2 := hex_nibble(s[1])
	if !ok1 || !ok2 do return 0, false
	return (hi << 4) | lo, true
}

// Parse color in Scrivano / Write / CSS dialect (#RGB, #RRGGBB, #AARRGGBB, named, rgb()).
parse_color_argb :: proc(raw: string, fallback := COLOR_BLACK) -> ColorRGBA {
	s := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	if len(s) == 0 || s == "currentcolor" || s == "inherit" {
		return fallback
	}
	switch s {
	case "black":   return {0, 0, 0, 255}
	case "white":   return {255, 255, 255, 255}
	case "red":     return {255, 0, 0, 255}
	case "green":   return {0, 128, 0, 255}
	case "blue":    return {0, 0, 255, 255}
	case "yellow":  return {255, 255, 0, 255}
	case "gray", "grey": return {128, 128, 128, 255}
	case "orange":  return {255, 165, 0, 255}
	case "purple":  return {128, 0, 128, 255}
	case "cyan":    return {0, 255, 255, 255}
	case "magenta": return {255, 0, 255, 255}
	case "none", "transparent": return {0, 0, 0, 0}
	}
	if strings.has_prefix(s, "#") {
		h := s[1:]
		if len(h) == 3 {
			r, ok1 := hex_nibble(h[0])
			g, ok2 := hex_nibble(h[1])
			b, ok3 := hex_nibble(h[2])
			if ok1 && ok2 && ok3 do return {r * 17, g * 17, b * 17, 255}
		} else if len(h) == 6 {
			r, ok1 := hex_byte(h[0:2])
			g, ok2 := hex_byte(h[2:4])
			b, ok3 := hex_byte(h[4:6])
			if ok1 && ok2 && ok3 do return {r, g, b, 255}
		} else if len(h) == 8 {
			a, ok0 := hex_byte(h[0:2])
			r, ok1 := hex_byte(h[2:4])
			g, ok2 := hex_byte(h[4:6])
			b, ok3 := hex_byte(h[6:8])
			if ok0 && ok1 && ok2 && ok3 do return {r, g, b, a}
		}
	}
	if strings.has_prefix(s, "rgb(") && strings.has_suffix(s, ")") {
		inner := s[4:len(s) - 1]
		parts := strings.split(inner, ",", context.temp_allocator)
		if len(parts) == 3 {
			r, ok1 := strconv.parse_int(strings.trim_space(parts[0]))
			g, ok2 := strconv.parse_int(strings.trim_space(parts[1]))
			b, ok3 := strconv.parse_int(strings.trim_space(parts[2]))
			if ok1 && ok2 && ok3 {
				return {u8(clamp(r, 0, 255)), u8(clamp(g, 0, 255)), u8(clamp(b, 0, 255)), 255}
			}
		}
	}
	return fallback
}

// Parse Xournal++ color (#rrggbbaa or named Xournal++ colors).
parse_color_xopp :: proc(raw: string, fallback := COLOR_BLACK) -> ColorRGBA {
	s := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	if len(s) == 0 do return fallback
	switch s {
	case "black":      return {0, 0, 0, 255}
	case "blue":       return {51, 51, 204, 255}
	case "red":        return {255, 0, 0, 255}
	case "green":      return {0, 128, 0, 255}
	case "gray":       return {128, 128, 128, 255}
	case "lightblue":  return {0, 192, 255, 255}
	case "lightgreen": return {0, 255, 0, 255}
	case "magenta":    return {255, 0, 255, 255}
	case "orange":     return {255, 128, 0, 255}
	case "yellow":     return {255, 255, 0, 255}
	case "white":      return {255, 255, 255, 255}
	}
	if strings.has_prefix(s, "#") {
		h := s[1:]
		if len(h) == 8 {
			r, ok1 := hex_byte(h[0:2])
			g, ok2 := hex_byte(h[2:4])
			b, ok3 := hex_byte(h[4:6])
			a, ok4 := hex_byte(h[6:8])
			if ok1 && ok2 && ok3 && ok4 do return {r, g, b, a}
		} else if len(h) == 6 {
			return parse_color_argb(s, fallback)
		}
	}
	return fallback
}

fmt_color_argb :: proc(c: ColorRGBA, allocator := context.allocator) -> string {
	return fmt.aprintf("#%02x%02x%02x%02x", c.a, c.r, c.g, c.b, allocator = allocator)
}

fmt_color_rgb :: proc(c: ColorRGBA, allocator := context.allocator) -> string {
	return fmt.aprintf("#%02x%02x%02x", c.r, c.g, c.b, allocator = allocator)
}

fmt_color_xopp :: proc(c: ColorRGBA, allocator := context.allocator) -> string {
	return fmt.aprintf("#%02x%02x%02x%02x", c.r, c.g, c.b, c.a, allocator = allocator)
}

color_luma :: proc(c: ColorRGBA) -> f64 {
	return (0.2126 * f64(c.r) + 0.7152 * f64(c.g) + 0.0722 * f64(c.b)) / 255.0
}

// Compute effective paper, rule, and margin colors matching Scrivano's PDF export.
// Verified against MECE 311 Assignment 2.pdf (paper_color="black", rule_color="black"):
// Scrivano uses #1e1e1e paper, #424242 rule lines, and flips black ink (#000000) to white (#ffffff).
resolve_paper_colors :: proc(st: PaperStyle, dark_override: bool, light_override: bool) -> (paper, rule, margin: ColorRGBA, is_dark_paper: bool) {
	p_raw := strings.to_lower(strings.trim_space(st.paper_color), context.temp_allocator)
	r_raw := strings.to_lower(strings.trim_space(st.rule_color), context.temp_allocator)

	paper = parse_color_argb(st.paper_color, COLOR_WHITE)
	rule  = parse_color_argb(st.rule_color, COLOR_RULE_DEFAULT)
	margin = parse_color_argb(st.margin_color, COLOR_MARGIN_DEFAULT)

	// Scrivano dark-paper preset stores paper="black", rule="black".
	if p_raw == "black" && r_raw == "black" {
		paper = {0x1e, 0x1e, 0x1e, 255}
		rule  = {0x42, 0x42, 0x42, 255}
	}

	if light_override {
		if color_luma(paper) < 0.4 {
			paper = COLOR_WHITE
			rule  = COLOR_RULE_DEFAULT
		}
		is_dark_paper = false
		return
	}

	if dark_override {
		if color_luma(paper) > 0.6 {
			paper = {0x00, 0x00, 0x00, 255}
			rule  = {0x1f, 0x1f, 0x1f, 255}
		}
		is_dark_paper = true
		return
	}

	is_dark_paper = color_luma(paper) < 0.35
	return
}

// Adapt ink color when rendering onto dark or inverted-for-OCR light paper.
adapt_ink_color :: proc(c: ColorRGBA, is_dark_paper: bool, light_override: bool) -> ColorRGBA {
	if light_override {
		// Ensure near-white ink becomes crisp dark ink for OCR/light export.
		if color_luma(c) > 0.85 {
			return {0, 0, 0, c.a}
		}
		return c
	}
	if is_dark_paper {
		// Scrivano flips dark neutral ink (#000000) to white on dark paper and
		// gently lifts very dark colored strokes for legibility.
		if c.r <= 25 && c.g <= 25 && c.b <= 25 {
			return {255, 255, 255, c.a}
		}
		if color_luma(c) < 0.22 {
			r := u8(clamp(int(math.round(f64(c.r) * 1.45 + 45.0)), 0, 255))
			g := u8(clamp(int(math.round(f64(c.g) * 1.45 + 45.0)), 0, 255))
			b := u8(clamp(int(math.round(f64(c.b) * 1.45 + 45.0)), 0, 255))
			return {r, g, b, c.a}
		}
	}
	return c
}
