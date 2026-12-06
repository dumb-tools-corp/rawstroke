package scrvn2write

import "core:c"
import "core:encoding/endian"
import "core:os"
import "core:strings"

// Raw deflate decompression (ZIP method 8, windowBits = -15) or gzip decompression (windowBits = 16 + 15).
zlib_inflate :: proc(src: []u8, window_bits: c.int, size_hint := 0, allocator := context.allocator) -> ([]u8, bool) {
	if len(src) == 0 {
		return make([]u8, 0, allocator), true
	}
	strm: z_stream
	rc := inflateInit2_(&strm, window_bits, zlibVersion(), size_of(z_stream))
	if rc != Z_OK do return nil, false
	defer inflateEnd(&strm)

	out_cap := max(size_hint, len(src) * 2, 1024)
	out := make([dynamic]u8, 0, out_cap, allocator)

	strm.next_in = raw_data(src)
	strm.avail_in = c.uint(len(src))

	chunk: [32768]u8
	for {
		strm.next_out = raw_data(chunk[:])
		strm.avail_out = c.uint(len(chunk))
		res := inflate(&strm, Z_NO_FLUSH)
		written := len(chunk) - int(strm.avail_out)
		if written > 0 {
			append(&out, ..chunk[:written])
		}
		if res == Z_STREAM_END {
			return out[:], true
		}
		if res != Z_OK && res != Z_BUF_ERROR {
			delete(out)
			return nil, false
		}
		if strm.avail_in == 0 && written == 0 {
			delete(out)
			return nil, false
		}
	}
}

// Raw deflate compression (ZIP method 8, windowBits = -15) or gzip compression (windowBits = 16 + 15).
zlib_deflate :: proc(src: []u8, window_bits: c.int, level: c.int = Z_DEFAULT_COMPRESSION, allocator := context.allocator) -> ([]u8, bool) {
	strm: z_stream
	rc := deflateInit2_(&strm, level, Z_DEFLATED, window_bits, 8, Z_DEFAULT_STRATEGY, zlibVersion(), size_of(z_stream))
	if rc != Z_OK do return nil, false
	defer deflateEnd(&strm)

	out := make([dynamic]u8, 0, max(len(src) / 2, 256), allocator)
	if len(src) > 0 {
		strm.next_in = raw_data(src)
		strm.avail_in = c.uint(len(src))
	}

	chunk: [32768]u8
	for {
		strm.next_out = raw_data(chunk[:])
		strm.avail_out = c.uint(len(chunk))
		res := deflate(&strm, Z_FINISH)
		written := len(chunk) - int(strm.avail_out)
		if written > 0 {
			append(&out, ..chunk[:written])
		}
		if res == Z_STREAM_END {
			return out[:], true
		}
		if res != Z_OK && res != Z_BUF_ERROR {
			delete(out)
			return nil, false
		}
	}
}

gzip_decompress :: proc(src: []u8, allocator := context.allocator) -> ([]u8, bool) {
	// If not gzipped, return a cloned slice transparently.
	if len(src) < 2 || src[0] != 0x1f || src[1] != 0x8b {
		cp := make([]u8, len(src), allocator)
		copy(cp, src)
		return cp, true
	}
	return zlib_inflate(src, 16 + 15, len(src) * 4, allocator)
}

gzip_compress :: proc(src: []u8, allocator := context.allocator) -> ([]u8, bool) {
	return zlib_deflate(src, 16 + 15, Z_DEFAULT_COMPRESSION, allocator)
}

zstd_decompress :: proc(src: []u8, uncompressed_hint: u64, allocator := context.allocator) -> ([]u8, bool) {
	if len(src) == 0 {
		return make([]u8, 0, allocator), true
	}
	frame_sz := ZSTD_getFrameContentSize(raw_data(src), c.size_t(len(src)))
	dst_cap: u64
	if frame_sz != ZSTD_CONTENTSIZE_UNKNOWN && frame_sz != ZSTD_CONTENTSIZE_ERROR && frame_sz > 0 {
		dst_cap = frame_sz
	} else if uncompressed_hint > 0 {
		dst_cap = uncompressed_hint
	} else {
		dst_cap = u64(len(src)) * 8
	}
	if dst_cap > 256 * 1024 * 1024 {
		return nil, false
	}
	dst := make([]u8, int(dst_cap), allocator)
	res := ZSTD_decompress(raw_data(dst), c.size_t(len(dst)), raw_data(src), c.size_t(len(src)))
	if ZSTD_isError(res) != 0 {
		delete(dst)
		return nil, false
	}
	return dst[:int(res)], true
}

calc_crc32 :: proc(data: []u8) -> u32 {
	if len(data) == 0 {
		return u32(crc32(0, nil, 0))
	}
	return u32(crc32(0, raw_data(data), c.uint(len(data))))
}

// Read all non-directory entries of a ZIP file supporting Store (0), Deflate (8), and Zstandard (93).
zip_read_file :: proc(path: string, allocator := context.allocator) -> (entries: map[string][]u8, ok: bool) {
	raw, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(raw) < 22 do return nil, false

	// Locate End of Central Directory signature PK\x05\x06 scanning backwards.
	eocd := -1
	min_scan := max(0, len(raw) - 65557)
	for i := len(raw) - 22; i >= min_scan; i -= 1 {
		if raw[i] == 0x50 && raw[i + 1] == 0x4b && raw[i + 2] == 0x05 && raw[i + 3] == 0x06 {
			eocd = i
			break
		}
	}
	if eocd < 0 do return nil, false

	num_entries, _ := endian.get_u16(raw[eocd + 10:eocd + 12], .Little)
	cd_offset, _   := endian.get_u32(raw[eocd + 16:eocd + 20], .Little)

	entries = make(map[string][]u8, int(num_entries), allocator)
	p := int(cd_offset)

	for _ in 0..<int(num_entries) {
		if p + 46 > len(raw) do break
		if raw[p] != 0x50 || raw[p + 1] != 0x4b || raw[p + 2] != 0x01 || raw[p + 3] != 0x02 {
			break
		}
		method, _   := endian.get_u16(raw[p + 10:p + 12], .Little)
		comp_sz, _  := endian.get_u32(raw[p + 20:p + 24], .Little)
		uncomp_sz, _ := endian.get_u32(raw[p + 24:p + 28], .Little)
		fname_len, _ := endian.get_u16(raw[p + 28:p + 30], .Little)
		extra_len, _ := endian.get_u16(raw[p + 30:p + 32], .Little)
		comm_len, _  := endian.get_u16(raw[p + 32:p + 34], .Little)
		local_off, _ := endian.get_u32(raw[p + 42:p + 46], .Little)

		if p + 46 + int(fname_len) > len(raw) do break
		name := strings.clone(string(raw[p + 46:p + 46 + int(fname_len)]), allocator)
		p += 46 + int(fname_len) + int(extra_len) + int(comm_len)

		if strings.has_suffix(name, "/") {
			continue
		}

		lo := int(local_off)
		if lo + 30 > len(raw) do continue
		l_fname_len, _ := endian.get_u16(raw[lo + 26:lo + 28], .Little)
		l_extra_len, _ := endian.get_u16(raw[lo + 28:lo + 30], .Little)
		data_start := lo + 30 + int(l_fname_len) + int(l_extra_len)
		data_end := data_start + int(comp_sz)
		if data_end > len(raw) do continue
		comp_slice := raw[data_start:data_end]

		switch method {
		case 0:
			cp := make([]u8, len(comp_slice), allocator)
			copy(cp, comp_slice)
			entries[name] = cp
		case 8:
			dec, dok := zlib_inflate(comp_slice, -15, int(uncomp_sz), allocator)
			if dok do entries[name] = dec
		case 93:
			dec, dok := zstd_decompress(comp_slice, u64(uncomp_sz), allocator)
			if dok do entries[name] = dec
		}
	}
	return entries, true
}

Zip_Entry_Input :: struct {
	name: string,
	data: []u8,
}

put_u16_le :: proc(buf: ^[dynamic]u8, v: u16) {
	raw: [2]u8
	endian.put_u16(raw[:], .Little, v)
	append(buf, ..raw[:])
}

put_u32_le :: proc(buf: ^[dynamic]u8, v: u32) {
	raw: [4]u8
	endian.put_u32(raw[:], .Little, v)
	append(buf, ..raw[:])
}

// Write a standard ZIP file using Deflate (method 8) for all entries.
zip_write_file :: proc(path: string, items: []Zip_Entry_Input) -> bool {
	out := make([dynamic]u8, 0, 16384, context.temp_allocator)
	cd  := make([dynamic]u8, 0, 4096, context.temp_allocator)

	for it in items {
		local_offset := u32(len(out))
		crc := calc_crc32(it.data)
		method: u16 = 8
		payload, comp_ok := zlib_deflate(it.data, -15, Z_DEFAULT_COMPRESSION, context.temp_allocator)
		if !comp_ok || len(payload) >= len(it.data) {
			method = 0
			payload = it.data
		}

		name_bytes := transmute([]u8)it.name
		// Local file header
		put_u32_le(&out, 0x04034b50)
		put_u16_le(&out, 20) // version needed
		put_u16_le(&out, 0x0800) // UTF-8 flag
		put_u16_le(&out, method)
		put_u16_le(&out, 0) // mod time
		put_u16_le(&out, 0) // mod date
		put_u32_le(&out, crc)
		put_u32_le(&out, u32(len(payload)))
		put_u32_le(&out, u32(len(it.data)))
		put_u16_le(&out, u16(len(name_bytes)))
		put_u16_le(&out, 0) // extra len
		append(&out, ..name_bytes)
		append(&out, ..payload)

		// Central directory header
		put_u32_le(&cd, 0x02014b50)
		put_u16_le(&cd, 20) // version made by
		put_u16_le(&cd, 20) // version needed
		put_u16_le(&cd, 0x0800) // UTF-8 flag
		put_u16_le(&cd, method)
		put_u16_le(&cd, 0)
		put_u16_le(&cd, 0)
		put_u32_le(&cd, crc)
		put_u32_le(&cd, u32(len(payload)))
		put_u32_le(&cd, u32(len(it.data)))
		put_u16_le(&cd, u16(len(name_bytes)))
		put_u16_le(&cd, 0) // extra len
		put_u16_le(&cd, 0) // comment len
		put_u16_le(&cd, 0) // disk number
		put_u16_le(&cd, 0) // internal attrs
		put_u32_le(&cd, 0) // external attrs
		put_u32_le(&cd, local_offset)
		append(&cd, ..name_bytes)
	}

	cd_offset := u32(len(out))
	cd_size := u32(len(cd))
	append(&out, ..cd[:])

	// End of Central Directory
	put_u32_le(&out, 0x06054b50)
	put_u16_le(&out, 0)
	put_u16_le(&out, 0)
	put_u16_le(&out, u16(len(items)))
	put_u16_le(&out, u16(len(items)))
	put_u32_le(&out, cd_size)
	put_u32_le(&out, cd_offset)
	put_u16_le(&out, 0)

	return os.write_entire_file(path, out[:]) == nil
}
