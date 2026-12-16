module main

import math

// Ultra-fast zero-allocation formatting & parsing helpers for hot loops.

const hex_lower = '0123456789abcdef'
const hex_upper = '0123456789ABCDEF'
const b64_enc_table = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

@[inline]
fn buf_push_str(mut buf []u8, s string) {
	if s.len == 0 {
		return
	}
	unsafe {
		buf.push_many(s.str, s.len)
	}
}

@[direct_array_access; inline]
fn buf_push_int(mut buf []u8, v i64) {
	mut n := v
	if n < 0 {
		buf << `-`
		n = -n
	}
	if n < 10 {
		buf << u8(`0` + n)
		return
	}
	mut tmp := [24]u8{}
	mut idx := 24
	for n > 0 {
		idx--
		tmp[idx] = u8(`0` + (n % 10))
		n /= 10
	}
	unsafe {
		buf.push_many(&tmp[idx], 24 - idx)
	}
}

// Fast fixed-point float formatter directly into byte buffer (up to 6 decimals).
@[direct_array_access; inline]
fn buf_push_f64_fixed(mut buf []u8, val f64, decimals int) {
	mut v := val
	if v < 0.0 {
		buf << `-`
		v = -v
	}
	mut scale := f64(100.0)
	match decimals {
		1 { scale = 10.0 }
		2 { scale = 100.0 }
		3 { scale = 1000.0 }
		4 { scale = 10000.0 }
		6 { scale = 1000000.0 }
		else { scale = math.pow10(decimals) }
	}
	scaled := i64(v * scale + 0.5)
	div := i64(scale)
	whole := scaled / div
	frac := scaled % div

	// Write integer part
	if whole < 10 {
		buf << u8(`0` + whole)
	} else {
		mut tmp := [24]u8{}
		mut idx := 24
		mut w := whole
		for w > 0 {
			idx--
			tmp[idx] = u8(`0` + (w % 10))
			w /= 10
		}
		unsafe {
			buf.push_many(&tmp[idx], 24 - idx)
		}
	}

	buf << `.`

	// Write fractional digits
	mut ftmp := [8]u8{}
	mut f := frac
	for i := decimals - 1; i >= 0; i-- {
		ftmp[i] = u8(`0` + (f % 10))
		f /= 10
	}
	unsafe {
		buf.push_many(&ftmp[0], decimals)
	}
}

@[inline]
fn buf_push_f64_1(mut buf []u8, val f64) {
	buf_push_f64_fixed(mut buf, val, 1)
}

@[inline]
fn buf_push_f64_2(mut buf []u8, val f64) {
	buf_push_f64_fixed(mut buf, val, 2)
}

@[inline]
fn buf_push_f64_3(mut buf []u8, val f64) {
	buf_push_f64_fixed(mut buf, val, 3)
}

@[inline]
fn buf_push_f64_4(mut buf []u8, val f64) {
	buf_push_f64_fixed(mut buf, val, 4)
}

@[inline]
fn buf_push_f64_6(mut buf []u8, val f64) {
	buf_push_f64_fixed(mut buf, val, 6)
}

@[direct_array_access; inline]
fn buf_push_hex_byte_lower(mut buf []u8, b u8) {
	buf << hex_lower[b >> 4]
	buf << hex_lower[b & 0x0f]
}

@[direct_array_access; inline]
fn buf_push_hex_byte_upper(mut buf []u8, b u8) {
	buf << hex_upper[b >> 4]
	buf << hex_upper[b & 0x0f]
}

@[inline]
fn buf_push_color_argb(mut buf []u8, c ColorRGBA) {
	buf << `#`
	buf_push_hex_byte_lower(mut buf, c.a)
	buf_push_hex_byte_lower(mut buf, c.r)
	buf_push_hex_byte_lower(mut buf, c.g)
	buf_push_hex_byte_lower(mut buf, c.b)
}

@[inline]
fn buf_push_color_rgb(mut buf []u8, c ColorRGBA) {
	buf << `#`
	buf_push_hex_byte_lower(mut buf, c.r)
	buf_push_hex_byte_lower(mut buf, c.g)
	buf_push_hex_byte_lower(mut buf, c.b)
}

@[inline]
fn buf_push_color_rgb_upper(mut buf []u8, c ColorRGBA) {
	buf << `#`
	buf_push_hex_byte_upper(mut buf, c.r)
	buf_push_hex_byte_upper(mut buf, c.g)
	buf_push_hex_byte_upper(mut buf, c.b)
}

@[inline]
fn buf_push_color_xopp(mut buf []u8, c ColorRGBA) {
	buf << `#`
	buf_push_hex_byte_lower(mut buf, c.r)
	buf_push_hex_byte_lower(mut buf, c.g)
	buf_push_hex_byte_lower(mut buf, c.b)
	buf_push_hex_byte_lower(mut buf, c.a)
}

@[direct_array_access]
fn buf_push_xml_escaped(mut buf []u8, s string) {
	for i := 0; i < s.len; i++ {
		ch := s[i]
		match ch {
			`&` { buf_push_str(mut buf, '&amp;') }
			`<` { buf_push_str(mut buf, '&lt;') }
			`>` { buf_push_str(mut buf, '&gt;') }
			`"` { buf_push_str(mut buf, '&quot;') }
			`'` { buf_push_str(mut buf, '&apos;') }
			else { buf << ch }
		}
	}
}

@[direct_array_access]
fn buf_push_json_escaped(mut buf []u8, s string) {
	buf << `"`
	for i := 0; i < s.len; i++ {
		ch := s[i]
		match ch {
			`"` {
				buf << `\\`
				buf << `"`
			}
			`\\` {
				buf << `\\`
				buf << `\\`
			}
			`\n` {
				buf << `\\`
				buf << `n`
			}
			`\r` {
				buf << `\\`
				buf << `r`
			}
			`\t` {
				buf << `\\`
				buf << `t`
			}
			else {
				if ch < 0x20 {
					buf_push_str(mut buf, '\\u00')
					buf_push_hex_byte_lower(mut buf, ch)
				} else {
					buf << ch
				}
			}
		}
	}
	buf << `"`
}

// Fast XML entity unescape (handles &amp; &lt; &gt; &quot; &apos; &#NNN; &#xHHH;)
@[direct_array_access]
fn xml_unescape(s string) string {
	if !s.contains('&') {
		return s
	}
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `&` {
			mut semi := i + 1
			for semi < s.len && semi - i <= 10 && s[semi] != `;` {
				semi++
			}
			if semi < s.len && s[semi] == `;` {
				ent := s[i + 1..semi]
				if ent == 'amp' {
					out << `&`
					i = semi + 1
					continue
				} else if ent == 'lt' {
					out << `<`
					i = semi + 1
					continue
				} else if ent == 'gt' {
					out << `>`
					i = semi + 1
					continue
				} else if ent == 'quot' {
					out << `"`
					i = semi + 1
					continue
				} else if ent == 'apos' {
					out << `'`
					i = semi + 1
					continue
				} else if ent.len >= 2 && ent[0] == `#` {
					mut cp := u32(0)
					if ent[1] == `x` || ent[1] == `X` {
						for k := 2; k < ent.len; k++ {
							nib, ok := hex_nibble(ent[k])
							if ok {
								cp = (cp << 4) | u32(nib)
							}
						}
					} else {
						for k := 1; k < ent.len; k++ {
							if ent[k] >= `0` && ent[k] <= `9` {
								cp = cp * 10 + u32(ent[k] - `0`)
							}
						}
					}
					if cp > 0 && cp < 128 {
						out << u8(cp)
					} else if cp > 0 {
						buf_push_str(mut out, rune(cp).str())
					}
					i = semi + 1
					continue
				}
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// Fast zero-allocation float parser directly from a byte pointer/slice starting at `pos`.
// Returns (value, new_pos, ok).
@[direct_array_access; inline]
fn fast_parse_f64_at(data &u8, n int, start_pos int) (f64, int, bool) {
	mut i := start_pos
	if i >= n {
		return 0.0, i, false
	}
	mut neg := false
	unsafe {
		ch := data[i]
		if ch == `-` {
			neg = true
			i++
		} else if ch == `+` {
			i++
		}
		mut int_part := u64(0)
		mut digits := 0
		for i < n {
			c := data[i]
			if c >= `0` && c <= `9` {
				if digits < 18 {
					int_part = int_part * 10 + u64(c - `0`)
				}
				digits++
				i++
			} else {
				break
			}
		}
		mut frac_part := u64(0)
		mut frac_digits := 0
		if i < n && data[i] == `.` {
			i++
			for i < n {
				c := data[i]
				if c >= `0` && c <= `9` {
					if frac_digits < 15 {
						frac_part = frac_part * 10 + u64(c - `0`)
						frac_digits++
					}
					digits++
					i++
				} else {
					break
				}
			}
		}
		if digits == 0 {
			return 0.0, start_pos, false
		}
		mut val := f64(int_part)
		if frac_digits > 0 {
			mut div := 1.0
			match frac_digits {
				1 { div = 10.0 }
				2 { div = 100.0 }
				3 { div = 1000.0 }
				4 { div = 10000.0 }
				5 { div = 100000.0 }
				6 { div = 1000000.0 }
				else { div = math.pow10(frac_digits) }
			}
			val += f64(frac_part) / div
		}
		if i < n && (data[i] == `e` || data[i] == `E`) {
			save_i := i
			i++
			mut exp_neg := false
			if i < n && data[i] == `-` {
				exp_neg = true
				i++
			} else if i < n && data[i] == `+` {
				i++
			}
			mut exp_val := 0
			mut exp_digits := 0
			for i < n && data[i] >= `0` && data[i] <= `9` {
				if exp_val < 1000 {
					exp_val = exp_val * 10 + int(data[i] - `0`)
				}
				exp_digits++
				i++
			}
			if exp_digits == 0 {
				i = save_i
			} else {
				if exp_neg {
					exp_val = -exp_val
				}
				val *= math.pow10(exp_val)
			}
		}
		if neg {
			val = -val
		}
		return val, i, true
	}
}

@[inline]
fn fast_parse_f64_str(s string, fallback f64) f64 {
	mut i := 0
	for i < s.len && (s[i] == ` ` || s[i] == `\t` || s[i] == `\n` || s[i] == `\r`) {
		i++
	}
	v, _, ok := fast_parse_f64_at(s.str, s.len, i)
	return if ok { v } else { fallback }
}

// Fast base64 encoder directly into output byte buffer
@[direct_array_access]
fn buf_push_base64(mut buf []u8, src []u8) {
	n := src.len
	if n == 0 {
		return
	}
	out_len := ((n + 2) / 3) * 4
	old_len := buf.len
	unsafe {
		buf.grow_len(out_len)
	}
	mut oi := old_len
	mut i := 0
	for i + 2 < n {
		v := (u32(src[i]) << 16) | (u32(src[i + 1]) << 8) | u32(src[i + 2])
		buf[oi] = b64_enc_table[(v >> 18) & 0x3f]
		buf[oi + 1] = b64_enc_table[(v >> 12) & 0x3f]
		buf[oi + 2] = b64_enc_table[(v >> 6) & 0x3f]
		buf[oi + 3] = b64_enc_table[v & 0x3f]
		oi += 4
		i += 3
	}
	rem := n - i
	if rem == 1 {
		v := u32(src[i]) << 16
		buf[oi] = b64_enc_table[(v >> 18) & 0x3f]
		buf[oi + 1] = b64_enc_table[(v >> 12) & 0x3f]
		buf[oi + 2] = `=`
		buf[oi + 3] = `=`
	} else if rem == 2 {
		v := (u32(src[i]) << 16) | (u32(src[i + 1]) << 8)
		buf[oi] = b64_enc_table[(v >> 18) & 0x3f]
		buf[oi + 1] = b64_enc_table[(v >> 12) & 0x3f]
		buf[oi + 2] = b64_enc_table[(v >> 6) & 0x3f]
		buf[oi + 3] = `=`
	}
}

// Fast base64 decoder that transparently ignores whitespace (newlines/spaces)
@[direct_array_access]
fn fast_base64_decode(data &u8, n int) []u8 {
	mut out := []u8{cap: (n * 3) / 4 + 4}
	mut acc := u32(0)
	mut bits := 0
	unsafe {
		for i := 0; i < n; i++ {
			c := data[i]
			mut val := u32(0)
			if c >= `A` && c <= `Z` {
				val = u32(c - `A`)
			} else if c >= `a` && c <= `z` {
				val = u32(c - `a` + 26)
			} else if c >= `0` && c <= `9` {
				val = u32(c - `0` + 52)
			} else if c == `+` {
				val = 62
			} else if c == `/` {
				val = 63
			} else if c == `=` {
				break
			} else {
				continue
			}
			acc = (acc << 6) | val
			bits += 6
			if bits >= 8 {
				bits -= 8
				out << u8((acc >> u32(bits)) & 0xff)
			}
		}
	}
	return out
}
