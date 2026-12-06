package scrvn2write

import "core:encoding/endian"
import "core:mem"

Pb_Wire_Type :: enum u8 {
	Varint = 0,
	Fixed64 = 1,
	Bytes = 2,
	Fixed32 = 5,
}

Pb_Field :: struct {
	num:   u32,
	wtype: Pb_Wire_Type,
	v_u64: u64,
	v_f32: f32,
	v_f64: f64,
	v_bytes: []u8,
}

Pb_Reader :: struct {
	data: []u8,
	off:  int,
}

pb_reader :: proc(data: []u8) -> Pb_Reader {
	return Pb_Reader{data = data, off = 0}
}

pb_read_varint :: proc(r: ^Pb_Reader) -> (u64, bool) {
	val: u64 = 0
	shift: u64 = 0
	for r.off < len(r.data) && shift < 64 {
		b := r.data[r.off]
		r.off += 1
		val |= u64(b & 0x7f) << shift
		if (b & 0x80) == 0 {
			return val, true
		}
		shift += 7
	}
	return 0, false
}

pb_next :: proc(r: ^Pb_Reader) -> (f: Pb_Field, ok: bool) {
	if r.off >= len(r.data) do return {}, false
	tag, tag_ok := pb_read_varint(r)
	if !tag_ok do return {}, false
	f.num = u32(tag >> 3)
	wt := u8(tag & 7)
	switch wt {
	case 0:
		f.wtype = .Varint
		v, vok := pb_read_varint(r)
		if !vok do return {}, false
		f.v_u64 = v
		return f, true
	case 1:
		f.wtype = .Fixed64
		if r.off + 8 > len(r.data) do return {}, false
		bits, _ := endian.get_u64(r.data[r.off:r.off + 8], .Little)
		f.v_u64 = bits
		f.v_f64 = transmute(f64)bits
		r.off += 8
		return f, true
	case 2:
		f.wtype = .Bytes
		ln, lok := pb_read_varint(r)
		if !lok || r.off + int(ln) > len(r.data) do return {}, false
		f.v_bytes = r.data[r.off:r.off + int(ln)]
		r.off += int(ln)
		return f, true
	case 5:
		f.wtype = .Fixed32
		if r.off + 4 > len(r.data) do return {}, false
		bits, _ := endian.get_u32(r.data[r.off:r.off + 4], .Little)
		f.v_f32 = transmute(f32)bits
		r.off += 4
		return f, true
	}
	return {}, false
}

// ---- Writer ----
Pb_Writer :: struct {
	buf: [dynamic]u8,
}

pb_writer_make :: proc(cap_hint := 128, allocator := context.allocator) -> Pb_Writer {
	return Pb_Writer{buf = make([dynamic]u8, 0, cap_hint, allocator)}
}

pb_writer_destroy :: proc(w: ^Pb_Writer) {
	delete(w.buf)
}

pb_write_varint_raw :: proc(w: ^Pb_Writer, val: u64) {
	v := val
	for v > 0x7f {
		append(&w.buf, u8((v & 0x7f) | 0x80))
		v >>= 7
	}
	append(&w.buf, u8(v & 0x7f))
}

pb_write_tag :: proc(w: ^Pb_Writer, fnum: u32, wt: Pb_Wire_Type) {
	pb_write_varint_raw(w, (u64(fnum) << 3) | u64(wt))
}

pb_write_varint :: proc(w: ^Pb_Writer, fnum: u32, val: u64) {
	pb_write_tag(w, fnum, .Varint)
	pb_write_varint_raw(w, val)
}

pb_write_f32 :: proc(w: ^Pb_Writer, fnum: u32, val: f32) {
	pb_write_tag(w, fnum, .Fixed32)
	bits := transmute(u32)val
	raw: [4]u8
	endian.put_u32(raw[:], .Little, bits)
	append(&w.buf, ..raw[:])
}

pb_write_bytes :: proc(w: ^Pb_Writer, fnum: u32, val: []u8) {
	pb_write_tag(w, fnum, .Bytes)
	pb_write_varint_raw(w, u64(len(val)))
	append(&w.buf, ..val)
}

pb_write_string :: proc(w: ^Pb_Writer, fnum: u32, val: string) {
	pb_write_bytes(w, fnum, transmute([]u8)val)
}

pb_bytes :: proc(w: ^Pb_Writer) -> []u8 {
	return w.buf[:]
}
