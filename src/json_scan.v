module main

// Zero-copy streaming JSON scanner (no DOM tree, no per-element maps).
struct JsonScanner {
mut:
	data &u8
	len  int
	pos  int
}

@[direct_array_access; inline]
fn (mut js JsonScanner) skip_ws() {
	unsafe {
		for js.pos < js.len {
			c := js.data[js.pos]
			if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
				js.pos++
			} else {
				break
			}
		}
	}
}

@[inline]
fn (mut js JsonScanner) peek() u8 {
	js.skip_ws()
	if js.pos >= js.len {
		return 0
	}
	return unsafe { js.data[js.pos] }
}

@[inline]
fn (mut js JsonScanner) consume(ch u8) bool {
	js.skip_ws()
	if js.pos < js.len && unsafe { js.data[js.pos] == ch } {
		js.pos++
		return true
	}
	return false
}

// Read a JSON string. Fast path returns zero-copy view if no escapes; decodes escapes if present.
@[direct_array_access]
fn (mut js JsonScanner) read_string() (string, bool) {
	js.skip_ws()
	if js.pos >= js.len || unsafe { js.data[js.pos] != `"` } {
		return '', false
	}
	js.pos++
	start := js.pos
	mut has_esc := false
	unsafe {
		for js.pos < js.len {
			c := js.data[js.pos]
			if c == `\\` {
				has_esc = true
				js.pos += 2
				continue
			}
			if c == `"` {
				end := js.pos
				js.pos++
				if !has_esc {
					return tos(js.data + start, end - start), true
				}
				mut out := []u8{cap: end - start}
				mut k := start
				for k < end {
					ch := js.data[k]
					if ch == `\\` && k + 1 < end {
						k++
						esc := js.data[k]
						match esc {
							`"` { out << `"` }
							`\\` { out << `\\` }
							`/` { out << `/` }
							`n` { out << `\n` }
							`r` { out << `\r` }
							`t` { out << `\t` }
							`b` { out << `\b` }
							`f` { out << `\f` }
							`u` {
								if k + 4 < end {
									mut cp := u32(0)
									for j in 1 .. 5 {
										nib, ok := hex_nibble(js.data[k + j])
										if ok {
											cp = (cp << 4) | u32(nib)
										}
									}
									k += 4
									if cp < 128 {
										out << u8(cp)
									} else {
										buf_push_str(mut out, rune(cp).str())
									}
								}
							}
							else {
								out << esc
							}
						}
						k++
					} else {
						out << ch
						k++
					}
				}
				return out.bytestr(), true
			}
			js.pos++
		}
	}
	return '', false
}

// Read raw slice bounds of a JSON string (great for base64 without copying).
@[direct_array_access]
fn (mut js JsonScanner) read_string_bounds() (int, int, bool) {
	js.skip_ws()
	if js.pos >= js.len || unsafe { js.data[js.pos] != `"` } {
		return 0, 0, false
	}
	js.pos++
	start := js.pos
	unsafe {
		for js.pos < js.len {
			c := js.data[js.pos]
			if c == `\\` {
				js.pos += 2
				continue
			}
			if c == `"` {
				end := js.pos
				js.pos++
				return start, end, true
			}
			js.pos++
		}
	}
	return 0, 0, false
}

@[inline]
fn (mut js JsonScanner) read_f64(fallback f64) f64 {
	js.skip_ws()
	v, next_pos, ok := fast_parse_f64_at(js.data, js.len, js.pos)
	if ok {
		js.pos = next_pos
		return v
	}
	js.skip_value()
	return fallback
}

@[inline]
fn (mut js JsonScanner) read_bool(fallback bool) bool {
	js.skip_ws()
	if js.pos + 4 <= js.len && unsafe {
		js.data[js.pos] == `t` && js.data[js.pos + 1] == `r` && js.data[js.pos + 2] == `u`
			&& js.data[js.pos + 3] == `e`
	} {
		js.pos += 4
		return true
	}
	if js.pos + 5 <= js.len && unsafe {
		js.data[js.pos] == `f` && js.data[js.pos + 1] == `a` && js.data[js.pos + 2] == `l`
			&& js.data[js.pos + 3] == `s` && js.data[js.pos + 4] == `e`
	} {
		js.pos += 5
		return false
	}
	js.skip_value()
	return fallback
}

// Skip any arbitrary JSON value in O(bytes) with zero allocations.
@[direct_array_access]
fn (mut js JsonScanner) skip_value() {
	js.skip_ws()
	if js.pos >= js.len {
		return
	}
	unsafe {
		c := js.data[js.pos]
		if c == `"` {
			js.pos++
			for js.pos < js.len {
				ch := js.data[js.pos]
				if ch == `\\` {
					js.pos += 2
				} else if ch == `"` {
					js.pos++
					return
				} else {
					js.pos++
				}
			}
			return
		}
		if c == `{` || c == `[` {
			mut depth := 1
			js.pos++
			for js.pos < js.len && depth > 0 {
				ch := js.data[js.pos]
				if ch == `"` {
					js.pos++
					for js.pos < js.len {
						s := js.data[js.pos]
						if s == `\\` {
							js.pos += 2
						} else if s == `"` {
							js.pos++
							break
						} else {
							js.pos++
						}
					}
					continue
				}
				if ch == `{` || ch == `[` {
					depth++
				} else if ch == `}` || ch == `]` {
					depth--
				}
				js.pos++
			}
			return
		}
		for js.pos < js.len {
			ch := js.data[js.pos]
			if ch == `,` || ch == `}` || ch == `]` || ch == ` ` || ch == `\t` || ch == `\n`
				|| ch == `\r` {
				break
			}
			js.pos++
		}
	}
}
