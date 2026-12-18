package dui

import "base:intrinsics"
import "core:slice"
import "core:unicode/utf8"

Text_Dir :: enum u8 {
	Auto,
	LTR,
	RTL,
}

Bidi_Class :: enum u8 {
	L,
	R,
	AL,
	EN,
	ES,
	ET,
	AN,
	CS,
	NSM,
	BN,
	B,
	S,
	WS,
	ON,
}

Bidi_Run :: struct {
	start: int,
	end:   int,
	x:     f32,
	w:     f32,
	level: u8,
	shape: ^Shaped,
}

has_rtl :: proc(text: string) -> bool {
	text_len := len(text)
	ptr := raw_data(text)
	i := 0
	for ; i + 8 <= text_len; i += 8 {
		w := intrinsics.unaligned_load((^u64)(uintptr(ptr) + uintptr(i)))
		if w & 0x8080808080808080 != 0 do break
	}
	for ; i < text_len; i += 1 {
		lead := text[i]
		if lead < 0xD6 do continue

		switch lead {
		case 0xD6:
			if i + 1 < text_len && text[i + 1] >= 0x90 {
				return true
			}
		case 0xD7 ..= 0xDF:
			return true
		case 0xE0:
			if i + 1 < text_len && text[i + 1] >= 0xA0 && text[i + 1] <= 0xA3 {
				return true
			}
		case 0xE2:
			if i + 2 < text_len {
				b1 := text[i + 1]
				b2 := text[i + 2]
				if b1 == 0x80 && (b2 == 0x8F || b2 == 0xAB || b2 == 0xAE) {
					return true
				}
				if b1 == 0x81 && b2 == 0xA7 {
					return true
				}
			}
		case 0xEF:
			if i + 2 < text_len {
				b1 := text[i + 1]
				b2 := text[i + 2]
				switch {
				case b1 == 0xAC &&
				     b2 >= 0x9D,
				     b1 >= 0xAD &&
				     b1 <= 0xB7,
				     b1 == 0xB9 &&
				     b2 >= 0xB0,
				     b1 ==
				     0xBA:
					return true
				case b1 == 0xBB && b2 < 0xBF:
					return true
				}
			}
		case 0xF0:
			if i + 2 < text_len {
				b1 := text[i + 1]
				b2 := text[i + 2]
				if (b1 == 0x90 && b2 >= 0xA0) || (b1 == 0x9E && b2 >= 0xA0 && b2 <= 0xBB) {
					return true
				}
			}
		}
	}

	return false
}

bidi_class :: proc(r: rune) -> Bidi_Class {
	if r < 0x80 {
		switch r {
		case '0' ..= '9':
			return .EN
		case '+', '-':
			return .ES
		case '#', '$', '%':
			return .ET
		case ',', '.', '/', ':':
			return .CS
		case '\t', 0x0B, 0x1F:
			return .S
		case '\n', '\r', 0x1C ..= 0x1E:
			return .B
		case ' ', 0x0C:
			return .WS
		case 'A' ..= 'Z', 'a' ..= 'z':
			return .L
		case 0x00 ..= 0x08, 0x0E ..= 0x1B, 0x7F:
			return .BN
		}
		return .ON
	}

	for range in BIDI_RANGES {
		if r >= range.lo && r <= range.hi {
			return range.class
		}
	}

	return .L
}

@(private)
Bidi_Range :: struct {
	lo, hi: rune,
	class:  Bidi_Class,
}

@(private)
BIDI_RANGES := [?]Bidi_Range {
	{0x85, 0x85, .B},
	{0x80, 0x9F, .BN},
	{0xAD, 0xAD, .BN},
	{0xA0, 0xA0, .CS},
	{0xA2, 0xA5, .ET},
	{0xB0, 0xB1, .ET},
	{0xB2, 0xB3, .EN},
	{0xB9, 0xB9, .EN},
	{0xAA, 0xAA, .L},
	{0xB5, 0xB5, .L},
	{0xBA, 0xBA, .L},
	{0xA1, 0xBF, .ON},
	{0xD7, 0xD7, .ON},
	{0xF7, 0xF7, .ON},
	{0x0300, 0x036F, .NSM},
	{0x0483, 0x0489, .NSM},
	{0x0591, 0x05BD, .NSM},
	{0x05BF, 0x05BF, .NSM},
	{0x05C1, 0x05C2, .NSM},
	{0x05C4, 0x05C5, .NSM},
	{0x05C7, 0x05C7, .NSM},
	{0x0590, 0x05FF, .R},
	{0x0600, 0x0605, .AN},
	{0x0660, 0x0669, .AN},
	{0x066B, 0x066C, .AN},
	{0x06DD, 0x06DD, .AN},
	{0x0609, 0x060A, .ET},
	{0x066A, 0x066A, .ET},
	{0x060C, 0x060C, .CS},
	{0x060E, 0x060F, .ON},
	{0x06DE, 0x06DE, .ON},
	{0x06E9, 0x06E9, .ON},
	{0x0610, 0x061A, .NSM},
	{0x064B, 0x065F, .NSM},
	{0x0670, 0x0670, .NSM},
	{0x06D6, 0x06DC, .NSM},
	{0x06DF, 0x06E4, .NSM},
	{0x06E7, 0x06E8, .NSM},
	{0x06EA, 0x06ED, .NSM},
	{0x06F0, 0x06F9, .EN},
	{0x0711, 0x0711, .NSM},
	{0x0730, 0x074A, .NSM},
	{0x07A6, 0x07B0, .NSM},
	{0x07EB, 0x07F3, .NSM},
	{0x07FD, 0x07FD, .NSM},
	{0x07F6, 0x07F9, .ON},
	{0x0816, 0x082D, .NSM},
	{0x0859, 0x085B, .NSM},
	{0x0898, 0x089F, .NSM},
	{0x08CA, 0x08E1, .NSM},
	{0x08E2, 0x08E2, .AN},
	{0x08E3, 0x08FF, .NSM},
	{0x0600, 0x07BF, .AL},
	{0x07C0, 0x085F, .R},
	{0x0860, 0x08FF, .AL},
	{0x0900, 0x1FFF, .L},
	{0x2000, 0x200A, .WS},
	{0x2028, 0x2028, .WS},
	{0x205F, 0x205F, .WS},
	{0x3000, 0x3000, .WS},
	{0x200B, 0x200D, .BN},
	{0x202A, 0x202E, .BN},
	{0x2060, 0x2064, .BN},
	{0x206A, 0x206F, .BN},
	{0xFEFF, 0xFEFF, .BN},
	{0x200E, 0x200E, .L},
	{0x200F, 0x200F, .R},
	{0x2029, 0x2029, .B},
	{0x202F, 0x202F, .CS},
	{0x2030, 0x2034, .ET},
	{0x20A0, 0x20CF, .ET},
	{0x2213, 0x2213, .ET},
	{0x2070, 0x2070, .EN},
	{0x2074, 0x2079, .EN},
	{0x2080, 0x2089, .EN},
	{0x2488, 0x249B, .EN},
	{0x207A, 0x207B, .ES},
	{0x208A, 0x208B, .ES},
	{0x2212, 0x2212, .ES},
	{0x2160, 0x2188, .L},
	{0x249C, 0x24E9, .L},
	{0x2010, 0x2BFF, .ON},
	{0x2E00, 0x2E7F, .ON},
	{0x3001, 0x3004, .ON},
	{0x3008, 0x3020, .ON},
	{0xFB1E, 0xFB1E, .NSM},
	{0xFB29, 0xFB29, .ES},
	{0xFB1D, 0xFB4F, .R},
	{0xFD3E, 0xFD3F, .ON},
	{0xFB50, 0xFDFF, .AL},
	{0xFE00, 0xFE0F, .NSM},
	{0xFE20, 0xFE2F, .NSM},
	{0xFE50, 0xFE50, .CS},
	{0xFE52, 0xFE52, .CS},
	{0xFE55, 0xFE55, .CS},
	{0xFE30, 0xFE6F, .ON},
	{0xFE70, 0xFEFE, .AL},
	{0xFF0C, 0xFF0C, .CS},
	{0xFF0E, 0xFF0F, .CS},
	{0xFF1A, 0xFF1A, .CS},
	{0xFF0B, 0xFF0B, .ES},
	{0xFF0D, 0xFF0D, .ES},
	{0xFF03, 0xFF05, .ET},
	{0xFF10, 0xFF19, .EN},
	{0xFF01, 0xFF20, .ON},
	{0xFF3B, 0xFF40, .ON},
	{0xFF5B, 0xFF65, .ON},
	{0x10800, 0x10FFF, .R},
	{0x1D7CE, 0x1D7FF, .EN},
	{0x1E800, 0x1EDFF, .R},
	{0x1EE00, 0x1EEFF, .AL},
	{0x1EF00, 0x1EFFF, .R},
	{0x1F100, 0x1F10A, .EN},
	{0x1F000, 0x1FAFF, .ON},
	{0xE0001, 0xE007F, .BN},
	{0xE0100, 0xE01EF, .NSM},
}

@(private)
strong_of :: proc(class: Bidi_Class) -> Bidi_Class {
	#partial switch class {
	case .L:
		return .L
	case .R, .AL, .EN, .AN:
		return .R
	}
	return .ON
}

bidi_levels :: proc(
	text: string,
	dir: Text_Dir,
	levels: []u8,
	allocator := context.temp_allocator,
) -> u8 {
	invariant(len(levels) >= len(text), "dui: bidi levels buffer is shorter than the text")
	count := utf8.rune_count_in_string(text)
	classes := make([]Bidi_Class, count, allocator)
	defer delete(classes, allocator)

	rune_idx := 0
	for r in text {
		classes[rune_idx] = bidi_class(r)
		rune_idx += 1
	}

	base: u8 = 0
	switch dir {
	case .LTR:
	case .RTL:
		base = 1
	case .Auto:
		for class in classes {
			if class == .L do break

			if class == .R || class == .AL {
				base = 1
				break
			}
		}
	}

	sos := Bidi_Class.L
	if base == 1 do sos = .R

	previous := sos
	for &class in classes {
		if class == .NSM || class == .BN {
			class = previous
		}
		previous = class
	}

	last_strong := sos
	for &class in classes {
		switch class {
		case .L, .R, .AL:
			last_strong = class
		case .EN:
			if last_strong == .AL {
				class = .AN
			}
		case .ES, .ET, .AN, .CS, .NSM, .BN, .B, .S, .WS, .ON:
		}
	}

	for &class in classes {
		if class == .AL do class = .R
	}

	for i in 1 ..< max(count - 1, 1) {
		before := classes[i - 1]
		after := classes[i + 1]
		#partial switch classes[i] {
		case .ES:
			if before == .EN && after == .EN {
				classes[i] = .EN
			}
		case .CS:
			if before == after && (before == .EN || before == .AN) {
				classes[i] = before
			}
		}
	}

	for i := 0; i < count; {
		if classes[i] != .ET {
			i += 1
			continue
		}

		j := i
		for j < count && classes[j] == .ET {
			j += 1
		}

		touches_en := (i > 0 && classes[i - 1] == .EN) || (j < count && classes[j] == .EN)
		if touches_en {
			for k in i ..< j {
				classes[k] = .EN
			}
		}
		i = j
	}

	for &class in classes {
		if class == .ES || class == .ET || class == .CS {
			class = .ON
		}
	}

	last_strong = sos
	for &class in classes {
		#partial switch class {
		case .L, .R:
			last_strong = class
		case .EN:
			if last_strong == .L {
				class = .L
			}
		}
	}

	embedding := sos
	for i := 0; i < count; {
		if strong_of(classes[i]) != .ON {
			i += 1
			continue
		}

		j := i
		for j < count && strong_of(classes[j]) == .ON {
			j += 1
		}

		leading := sos
		if i > 0 {
			leading = strong_of(classes[i - 1])
		}
		trailing := sos
		if j < count {
			trailing = strong_of(classes[j])
		}
		resolved := embedding
		if leading == trailing do resolved = leading

		for k in i ..< j {
			classes[k] = resolved
		}
		i = j
	}

	rune_idx = 0
	for r, offset in text {
		level := base
		class := classes[rune_idx]
		if base == 0 {
			#partial switch class {
			case .R:
				level = 1
			case .AN, .EN:
				level = 2
			}
		} else if class == .L || class == .EN || class == .AN {
			level = 2
		}

		size := utf8.rune_size(r)
		for byte_idx in offset ..< min(offset + size, len(levels)) {
			levels[byte_idx] = level
		}
		rune_idx += 1
	}

	invariant(rune_idx == count, "dui: bidi rune count differs between passes")
	return base
}

@(private)
bidi_reorder :: proc(runs: []$T) {
	max_level: u8 = 0
	min_odd: u8 = 255
	for run in runs {
		max_level = max(max_level, run.level)
		if run.level & 1 == 1 {
			min_odd = min(min_odd, run.level)
		}
	}
	if min_odd == 255 do return

	for level := max_level; level >= min_odd; level -= 1 {
		i := 0
		for i < len(runs) {
			if runs[i].level < level {
				i += 1
				continue
			}

			j := i
			for j < len(runs) && runs[j].level >= level {
				j += 1
			}
			slice.reverse(runs[i:j])
			i = j
		}
	}
}

@(private)
shape_bidi :: proc(ui: ^UI, font: Font, size: f32, text: string, dir: Text_Dir) -> ^Shaped {
	font_size_hash := mix(u64(font) + 7, u64(transmute(u32)size))
	key := mix(mix(font_size_hash, hash_string(text)), 0xb1d1 + u64(dir)) ~ u64(len(text))
	if cached, ok := ui.shapes[key]; ok {
		cached.frame = ui.frame
		return &cached.shaped
	}

	entry := new(Shape_Entry, ui.allocator)
	shaped := &entry.shaped
	shaped.bidi = true
	shaped.clusters = make([dynamic]Cluster, 0, len(text), ui.allocator)
	shaped.levels = make([dynamic]u8, len(text), ui.allocator)
	shaped.level = bidi_levels(text, dir, shaped.levels[:], ui.temp)

	pen: f32
	run_start := 0
	for run_start < len(text) {
		level := shaped.levels[run_start]
		run_end := run_start + 1
		for run_end < len(text) && shaped.levels[run_end] == level {
			run_end += 1
		}

		run := shape(ui, font, size, text[run_start:run_end], level & 1 == 1)
		for cluster in run.clusters {
			append(
				&shaped.clusters,
				Cluster{offset = i32(run_start) + cluster.offset, x = pen, w = cluster.w},
			)
			pen += cluster.w
		}
		run_start = run_end
	}

	plain := shape(ui, font, size, text)
	shaped.width = pen
	shaped.ascent = plain.ascent
	shaped.descent = plain.descent

	entry.frame = ui.frame
	ui.shapes[key] = entry

	return shaped
}

@(private)
bidi_line :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	line: ^Line,
	para: string,
	bidi: ^Shaped,
	allocator := context.allocator,
) {
	base := bidi.level
	line.rtl = base & 1 == 1
	start := line.start - line.para_start
	end := line.end - line.para_start
	invariant(start >= 0 && start <= end && end <= len(para), "dui: bidi line is outside its paragraph")
	invariant(len(bidi.levels) == len(para), "dui: bidi levels do not cover the paragraph")

	trail := end
	for trail > start && is_break_space(para[trail - 1]) {
		trail -= 1
	}

	if !line.rtl {
		plain := true
		for level in bidi.levels[start:trail] {
			if level != 0 {
				plain = false
				break
			}
		}
		if plain do return
	}

	levels := make([]u8, end - start, ui.temp)
	copy(levels, bidi.levels[start:end])
	for i in trail - start ..< end - start {
		levels[i] = base
	}

	for i in 0 ..< trail - start {
		if para[start + i] != '\t' do continue

		levels[i] = base
		for j := i - 1; j >= 0 && is_break_space(para[start + j]); j -= 1 {
			levels[j] = base
		}
	}

	runs := make([dynamic]Bidi_Run, 0, 4, allocator)
	run_start := start
	for run_start < end {
		level := levels[run_start - start]
		run_end := run_start + 1
		for run_end < end && run_end != trail && levels[run_end - start] == level {
			run_end += 1
		}

		append(
			&runs,
			Bidi_Run {
				start = line.para_start + run_start,
				end = line.para_start + run_end,
				level = level,
			},
		)
		run_start = run_end
	}

	invariant((len(runs) > 0) == (end > start), "dui: bidi runs do not match the line being empty")
	invariant(len(runs) == 0 || runs[0].start == line.start, "dui: bidi line runs do not start at the line start")
	invariant(len(runs) == 0 || runs[len(runs) - 1].end == line.end, "dui: bidi line runs do not end at the line end")
	when DUI_ASSERTS {
		for run, run_idx in runs {
			if run_idx == 0 do continue
			invariant(run.start == runs[run_idx - 1].end, "dui: bidi line runs do not tile the line")
		}
	}

	bidi_reorder(runs[:])

	pen: f32
	trail_w: f32
	for &run in runs {
		run_text := text_layout.text[run.start:run.end]
		run.shape = shape(ui, text_layout.font, text_layout.size, run_text, run.level & 1 == 1)
		run.x = pen
		run.w = run.shape.width
		pen += run.w
		if run.start - line.para_start >= trail {
			trail_w += run.w
		}
	}

	if line.rtl {
		for &run in runs {
			run.x -= trail_w
		}
	}

	line.width = pen - trail_w
	line.runs = runs[:]
}
