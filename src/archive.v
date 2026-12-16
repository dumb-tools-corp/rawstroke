module main

import os

// Raw deflate decompression (ZIP method 8, window_bits = -15) or gzip decompression (window_bits = 16 + 15).
// Inflates directly into the output buffer to avoid 32KB bounce-buffer copies.
fn zlib_inflate(src []u8, window_bits int, size_hint int) ([]u8, bool) {
	if src.len == 0 {
		return []u8{}, true
	}
	mut strm := C.z_stream{}
	rc := C.inflateInit2_(&strm, window_bits, C.zlibVersion(), int(sizeof(C.z_stream)))
	if rc != z_ok {
		return []u8{}, false
	}
	defer {
		C.inflateEnd(&strm)
	}

	mut cap := size_hint
	if cap < src.len * 3 {
		cap = src.len * 3
	}
	if cap < 4096 {
		cap = 4096
	}
	mut out := []u8{len: cap}
	mut total := 0

	strm.next_in = src.data
	strm.avail_in = u32(src.len)

	for {
		if total == out.len {
			new_len := out.len * 2
			unsafe { out.grow_len(new_len - out.len) }
		}
		avail := out.len - total
		strm.next_out = unsafe { &u8(out.data) + total }
		strm.avail_out = u32(avail)
		res := C.inflate(&strm, z_no_flush)
		written := avail - int(strm.avail_out)
		total += written
		if res == z_stream_end {
			unsafe { out.trim(total) }
			return out, true
		}
		if res != z_ok && res != z_buf_error {
			return []u8{}, false
		}
		if strm.avail_in == 0 && written == 0 {
			return []u8{}, false
		}
	}
	return []u8{}, false
}

// Fast single-shot deflate/gzip compression directly into a deflateBound-sized buffer.
// Uses level = 1 (Z_BEST_SPEED) by default for ~3.5x faster compression while remaining 100% standard.
fn zlib_deflate(src []u8, window_bits int, level int) ([]u8, bool) {
	mut strm := C.z_stream{}
	rc := C.deflateInit2_(&strm, level, z_deflated, window_bits, 8, z_default_strategy, C.zlibVersion(),
		int(sizeof(C.z_stream)))
	if rc != z_ok {
		return []u8{}, false
	}
	defer {
		C.deflateEnd(&strm)
	}

	bound := int(C.deflateBound(&strm, u64(src.len))) + 64
	mut out := []u8{len: bound}
	if src.len > 0 {
		strm.next_in = src.data
		strm.avail_in = u32(src.len)
	}
	strm.next_out = out.data
	strm.avail_out = u32(out.len)

	res := C.deflate(&strm, z_finish)
	if res != z_stream_end {
		return []u8{}, false
	}
	written := out.len - int(strm.avail_out)
	unsafe { out.trim(written) }
	return out, true
}

fn gzip_decompress(src []u8) ([]u8, bool) {
	if src.len < 2 || src[0] != 0x1f || src[1] != 0x8b {
		return src.clone(), true
	}
	// Read ISIZE (uncompressed size mod 2^32) from last 4 bytes of gzip trailer as hint
	mut hint := src.len * 4
	if src.len >= 18 {
		gz_isize := read_u32_le(src, src.len - 4)
		if gz_isize > 0 && gz_isize < 128 * 1024 * 1024 {
			hint = int(gz_isize) + 64
		}
	}
	return zlib_inflate(src, 16 + 15, hint)
}

fn gzip_compress(src []u8) ([]u8, bool) {
	return zlib_deflate(src, 16 + 15, z_best_speed)
}

fn zstd_decompress(src []u8, uncompressed_hint u64) ([]u8, bool) {
	if src.len == 0 {
		return []u8{}, true
	}
	frame_sz := C.ZSTD_getFrameContentSize(src.data, u64(src.len))
	mut dst_cap := u64(0)
	if frame_sz != zstd_contentsize_unknown && frame_sz != zstd_contentsize_error && frame_sz > 0 {
		dst_cap = frame_sz
	} else if uncompressed_hint > 0 {
		dst_cap = uncompressed_hint
	} else {
		dst_cap = u64(src.len) * 8
	}
	if dst_cap > 256 * 1024 * 1024 {
		return []u8{}, false
	}
	mut dst := []u8{len: int(dst_cap)}
	res := C.ZSTD_decompress(dst.data, u64(dst.len), src.data, u64(src.len))
	if C.ZSTD_isError(res) != 0 {
		return []u8{}, false
	}
	unsafe { dst.trim(int(res)) }
	return dst, true
}

@[inline]
fn calc_crc32(data []u8) u32 {
	if data.len == 0 {
		return u32(C.crc32(0, unsafe { nil }, 0))
	}
	return u32(C.crc32(0, data.data, u32(data.len)))
}

@[direct_array_access; inline]
fn read_u16_le(b []u8, off int) u16 {
	return u16(b[off]) | (u16(b[off + 1]) << 8)
}

@[direct_array_access; inline]
fn read_u32_le(b []u8, off int) u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) | (u32(b[off + 2]) << 16) | (u32(b[off + 3]) << 24)
}

@[inline]
fn put_u16_le(mut buf []u8, v u16) {
	buf << u8(v & 0xff)
	buf << u8((v >> 8) & 0xff)
}

@[inline]
fn put_u32_le(mut buf []u8, v u32) {
	buf << u8(v & 0xff)
	buf << u8((v >> 8) & 0xff)
	buf << u8((v >> 16) & 0xff)
	buf << u8((v >> 24) & 0xff)
}

struct ZipEntryMeta {
	name       string
	method     u16
	comp_sz    u32
	uncomp_sz  u32
	data_start int
	data_end   int
}

struct ZipArchive {
mut:
	raw     []u8
	entries map[string]ZipEntryMeta
}

// Parse ZIP central directory lazily without decompressing any entries.
// Allows callers (like `render -p 1`, `info`, `text`, or `read_scrvn` skipping thumbnails)
// to decompress ONLY the entries they actually need!
@[direct_array_access]
fn zip_open_file(path string) (ZipArchive, bool) {
	raw := os.read_bytes(path) or { return ZipArchive{}, false }
	if raw.len < 22 {
		return ZipArchive{}, false
	}

	mut eocd := -1
	min_scan := if raw.len > 65557 { raw.len - 65557 } else { 0 }
	for i := raw.len - 22; i >= min_scan; i-- {
		if raw[i] == 0x50 && raw[i + 1] == 0x4b && raw[i + 2] == 0x05 && raw[i + 3] == 0x06 {
			eocd = i
			break
		}
	}
	if eocd < 0 {
		return ZipArchive{}, false
	}

	num_entries := int(read_u16_le(raw, eocd + 10))
	cd_offset := int(read_u32_le(raw, eocd + 16))

	mut entries := map[string]ZipEntryMeta{}
	mut p := cd_offset

	for _ in 0 .. num_entries {
		if p + 46 > raw.len {
			break
		}
		if raw[p] != 0x50 || raw[p + 1] != 0x4b || raw[p + 2] != 0x01 || raw[p + 3] != 0x02 {
			break
		}
		method := read_u16_le(raw, p + 10)
		comp_sz := read_u32_le(raw, p + 20)
		uncomp_sz := read_u32_le(raw, p + 24)
		fname_len := int(read_u16_le(raw, p + 28))
		extra_len := int(read_u16_le(raw, p + 30))
		comm_len := int(read_u16_le(raw, p + 32))
		local_off := int(read_u32_le(raw, p + 42))

		if p + 46 + fname_len > raw.len {
			break
		}
		name := raw[p + 46..p + 46 + fname_len].bytestr()
		p += 46 + fname_len + extra_len + comm_len

		if name.ends_with('/') {
			continue
		}

		if local_off + 30 > raw.len {
			continue
		}
		l_fname_len := int(read_u16_le(raw, local_off + 26))
		l_extra_len := int(read_u16_le(raw, local_off + 28))
		data_start := local_off + 30 + l_fname_len + l_extra_len
		data_end := data_start + int(comp_sz)
		if data_end > raw.len {
			continue
		}
		entries[name] = ZipEntryMeta{
			name:       name
			method:     method
			comp_sz:    comp_sz
			uncomp_sz:  uncomp_sz
			data_start: data_start
			data_end:   data_end
		}
	}
	return ZipArchive{
		raw:     raw
		entries: entries
	}, true
}

fn (za &ZipArchive) read_entry(name string) ([]u8, bool) {
	meta := za.entries[name] or { return []u8{}, false }
	comp_slice := za.raw[meta.data_start..meta.data_end]
	match meta.method {
		0 {
			return comp_slice.clone(), true
		}
		8 {
			return zlib_inflate(comp_slice, -15, int(meta.uncomp_sz))
		}
		93 {
			return zstd_decompress(comp_slice, u64(meta.uncomp_sz))
		}
		else {
			return []u8{}, false
		}
	}
}

struct ZipEntryInput {
	name string
	data []u8
}

// Write a standard ZIP file using fast Deflate (method 8) for compressible entries, Store (0) for PNGs/already-compressed data.
fn zip_write_file(path string, items []ZipEntryInput) bool {
	mut total_est := 4096
	for it in items {
		total_est += it.data.len / 2 + 128
	}
	mut out := []u8{cap: total_est}
	mut cd := []u8{cap: items.len * 96}

	for it in items {
		local_offset := u32(out.len)
		crc := calc_crc32(it.data)
		mut method := u16(8)
		mut payload_ptr := it.data.data
		mut payload_len := it.data.len
		mut comp_buf := []u8{}

		// Skip re-compressing PNG files (already zlib-compressed) -> huge speed win!
		if it.name.ends_with('.png') || it.data.len < 64 {
			method = 0
		} else {
			comp, comp_ok := zlib_deflate(it.data, -15, z_best_speed)
			if !comp_ok || comp.len >= it.data.len {
				method = 0
			} else {
				unsafe {
					comp_buf = comp
				}
				payload_ptr = comp_buf.data
				payload_len = comp_buf.len
			}
		}

		// Local file header
		put_u32_le(mut out, 0x04034b50)
		put_u16_le(mut out, 20)
		put_u16_le(mut out, 0x0800) // UTF-8 flag
		put_u16_le(mut out, method)
		put_u16_le(mut out, 0)
		put_u16_le(mut out, 0)
		put_u32_le(mut out, crc)
		put_u32_le(mut out, u32(payload_len))
		put_u32_le(mut out, u32(it.data.len))
		put_u16_le(mut out, u16(it.name.len))
		put_u16_le(mut out, 0)
		buf_push_str(mut out, it.name)
		if payload_len > 0 {
			unsafe { out.push_many(payload_ptr, payload_len) }
		}

		// Central directory header
		put_u32_le(mut cd, 0x02014b50)
		put_u16_le(mut cd, 20)
		put_u16_le(mut cd, 20)
		put_u16_le(mut cd, 0x0800)
		put_u16_le(mut cd, method)
		put_u16_le(mut cd, 0)
		put_u16_le(mut cd, 0)
		put_u32_le(mut cd, crc)
		put_u32_le(mut cd, u32(payload_len))
		put_u32_le(mut cd, u32(it.data.len))
		put_u16_le(mut cd, u16(it.name.len))
		put_u16_le(mut cd, 0)
		put_u16_le(mut cd, 0)
		put_u16_le(mut cd, 0)
		put_u16_le(mut cd, 0)
		put_u32_le(mut cd, 0)
		put_u32_le(mut cd, local_offset)
		buf_push_str(mut cd, it.name)
	}

	cd_offset := u32(out.len)
	cd_size := u32(cd.len)
	if cd.len > 0 {
		unsafe { out.push_many(cd.data, cd.len) }
	}

	// End of Central Directory
	put_u32_le(mut out, 0x06054b50)
	put_u16_le(mut out, 0)
	put_u16_le(mut out, 0)
	put_u16_le(mut out, u16(items.len))
	put_u16_le(mut out, u16(items.len))
	put_u32_le(mut out, cd_size)
	put_u32_le(mut out, cd_offset)
	put_u16_le(mut out, 0)

	os.write_file_array(path, out) or { return false }
	return true
}
