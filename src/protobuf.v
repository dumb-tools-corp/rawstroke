module main

import math

enum PbWireType as u8 {
	varint  = 0
	fixed64 = 1
	bytes   = 2
	fixed32 = 5
}

struct PbField {
mut:
	num     u32
	wtype   PbWireType
	v_u64   u64
	v_f32   f32
	v_f64   f64
	v_start int
	v_len   int
}

struct PbReader {
mut:
	data &u8
	len  int
	off  int
}

@[inline]
fn pb_reader(data []u8) PbReader {
	return PbReader{
		data: if data.len > 0 { data.data } else { unsafe { nil } }
		len:  data.len
		off:  0
	}
}

@[inline]
fn pb_reader_sub(parent &PbReader, f PbField) PbReader {
	return PbReader{
		data: unsafe { parent.data + f.v_start }
		len:  f.v_len
		off:  0
	}
}

@[inline]
fn pb_field_str(r &PbReader, f PbField) string {
	if f.v_len <= 0 {
		return ''
	}
	unsafe {
		return tos(r.data + f.v_start, f.v_len).clone()
	}
}

@[inline]
fn pb_field_str_view(r &PbReader, f PbField) string {
	if f.v_len <= 0 {
		return ''
	}
	unsafe {
		return tos(r.data + f.v_start, f.v_len)
	}
}

@[direct_array_access; inline]
fn (mut r PbReader) read_varint() (u64, bool) {
	if r.off >= r.len {
		return 0, false
	}
	unsafe {
		// Fast path for single-byte varints (tags, small lengths, small ints)
		b0 := r.data[r.off]
		if b0 < 0x80 {
			r.off++
			return u64(b0), true
		}
		mut val := u64(b0 & 0x7f)
		r.off++
		mut shift := u64(7)
		for r.off < r.len && shift < 64 {
			b := r.data[r.off]
			r.off++
			val |= u64(b & 0x7f) << shift
			if (b & 0x80) == 0 {
				return val, true
			}
			shift += 7
		}
	}
	return 0, false
}

@[direct_array_access; inline]
fn (mut r PbReader) next() (PbField, bool) {
	if r.off >= r.len {
		return PbField{}, false
	}
	tag, tag_ok := r.read_varint()
	if !tag_ok {
		return PbField{}, false
	}
	mut f := PbField{
		num: u32(tag >> 3)
	}
	wt := u8(tag & 7)
	unsafe {
		match wt {
			0 {
				f.wtype = .varint
				v, vok := r.read_varint()
				if !vok {
					return PbField{}, false
				}
				f.v_u64 = v
				return f, true
			}
			1 {
				f.wtype = .fixed64
				if r.off + 8 > r.len {
					return PbField{}, false
				}
				bits := *(&u64(r.data + r.off))
				f.v_u64 = bits
				f.v_f64 = math.f64_from_bits(bits)
				r.off += 8
				return f, true
			}
			2 {
				f.wtype = .bytes
				ln, lok := r.read_varint()
				iln := int(ln)
				if !lok || iln < 0 || r.off + iln > r.len {
					return PbField{}, false
				}
				f.v_start = r.off
				f.v_len = iln
				r.off += iln
				return f, true
			}
			5 {
				f.wtype = .fixed32
				if r.off + 4 > r.len {
					return PbField{}, false
				}
				bits := *(&u32(r.data + r.off))
				f.v_f32 = math.f32_from_bits(bits)
				r.off += 4
				return f, true
			}
			else {
				return PbField{}, false
			}
		}
	}
}

// ---- Writer ----
struct PbWriter {
mut:
	buf []u8
}

@[inline]
fn pb_writer_make(cap_hint int) PbWriter {
	return PbWriter{
		buf: []u8{cap: cap_hint}
	}
}

@[inline]
fn (mut w PbWriter) write_varint_raw(val u64) {
	mut v := val
	for v > 0x7f {
		w.buf << u8((v & 0x7f) | 0x80)
		v >>= 7
	}
	w.buf << u8(v & 0x7f)
}

@[inline]
fn (mut w PbWriter) write_tag(fnum u32, wt PbWireType) {
	w.write_varint_raw((u64(fnum) << 3) | u64(wt))
}

@[inline]
fn (mut w PbWriter) write_varint(fnum u32, val u64) {
	w.write_tag(fnum, .varint)
	w.write_varint_raw(val)
}

@[inline]
fn (mut w PbWriter) write_f32(fnum u32, val f32) {
	w.write_tag(fnum, .fixed32)
	bits := math.f32_bits(val)
	w.buf << u8(bits & 0xff)
	w.buf << u8((bits >> 8) & 0xff)
	w.buf << u8((bits >> 16) & 0xff)
	w.buf << u8((bits >> 24) & 0xff)
}

@[inline]
fn (mut w PbWriter) write_bytes(fnum u32, val []u8) {
	w.write_tag(fnum, .bytes)
	w.write_varint_raw(u64(val.len))
	if val.len > 0 {
		unsafe {
			w.buf.push_many(val.data, val.len)
		}
	}
}

@[inline]
fn (mut w PbWriter) write_string(fnum u32, val string) {
	w.write_tag(fnum, .bytes)
	w.write_varint_raw(u64(val.len))
	if val.len > 0 {
		unsafe {
			w.buf.push_many(val.str, val.len)
		}
	}
}

// Ultra-fast direct point message encoding: field `fnum` -> { 1: f32 x, 2: f32 y } (always 10 bytes payload, 12 bytes total for fnum=1)
@[direct_array_access; inline]
fn (mut w PbWriter) write_point_field(fnum u32, pt Point) {
	w.write_tag(fnum, .bytes)
	w.buf << u8(10) // payload len = (1+4) + (1+4) = 10
	bx := math.f32_bits(pt.x)
	by := math.f32_bits(pt.y)
	mut raw := [10]u8{}
	raw[0] = 0x0d // field 1, fixed32
	raw[1] = u8(bx & 0xff)
	raw[2] = u8((bx >> 8) & 0xff)
	raw[3] = u8((bx >> 16) & 0xff)
	raw[4] = u8((bx >> 24) & 0xff)
	raw[5] = 0x15 // field 2, fixed32
	raw[6] = u8(by & 0xff)
	raw[7] = u8((by >> 8) & 0xff)
	raw[8] = u8((by >> 16) & 0xff)
	raw[9] = u8((by >> 24) & 0xff)
	unsafe {
		w.buf.push_many(&raw[0], 10)
	}
}

// Direct rect message encoding: field `fnum` -> { 1: x, 2: y, 3: rw, 4: rh } (always 20 bytes payload)
@[direct_array_access; inline]
fn (mut w PbWriter) write_rect_field(fnum u32, x f32, y f32, rw f32, rh f32) {
	w.write_tag(fnum, .bytes)
	w.buf << u8(20)
	w.write_f32(1, x)
	w.write_f32(2, y)
	w.write_f32(3, rw)
	w.write_f32(4, rh)
}
