package design

import "base:runtime"
import "core:math/bits"
import "core:mem"
import "core:mem/virtual"

// Screens repeat the same few styles and icons thousands of times. A thread that reads frames only
// to draw them opens a memo, which keeps what each came to from one frame to the next. Such a
// thread gets no warnings, which are for whoever writes a frame.
//
// A memo's keys and values live in its arena, or are the theme's, so its owner calls memo_reset
// between frames when the theme or the fonts change. What the memo gives out is shared: nobody may
// write to it.

@(private = "file")
Memo :: struct {
	arena:     virtual.Arena,
	allocator: runtime.Allocator,
	strings:   map[string]string,
	decls:     map[string][]Decl,
	svg_decls: map[[^]Decl][]Decl,
	// svgs is the markup of what an svg holds, by how it's written.
	svgs:      map[string]string,
	contexts:  [dynamic]Memo_Context,
	by_hash:   map[u64]int,
	styles:    map[Style_Key]^Style,

	// Siblings share their context, so the last one is mostly the next one too.
	last:      int,
}

@(private = "file")
Memo_Context :: struct {
	parent: Parent_Context,
	// next is the context before with the same hash, or -1.
	next:   int,
}

@(private = "file")
Style_Key :: struct {
	tag:       string,
	decls:     [^]Decl,
	count:     int,
	parent_id: int,
}

@(private = "file")
MEMO_RESERVE :: 1 << 30

// A memo this full takes nothing more, and starts over with the next frame.
@(private = "file")
MEMO_FULL :: 64 << 20

@(private = "file", thread_local)
memo: ^Memo

memo_open :: proc() {
	opened := new(Memo, runtime.heap_allocator())
	if virtual.arena_init_static(&opened.arena, MEMO_RESERVE) != nil {
		free(opened, runtime.heap_allocator())
		return
	}

	memo = opened
	memo_clear()
}

memo_close :: proc() {
	if memo == nil do return

	virtual.arena_destroy(&memo.arena)
	free(memo, runtime.heap_allocator())
	memo = nil
}

// memo_reset forgets everything if the theme or the fonts changed, or it holds too much. Nothing
// read with the memo may be in use.
memo_reset :: proc(changed: bool) {
	if memo == nil do return
	if changed || memo_full() do memo_clear()
}

@(private = "file")
memo_clear :: proc() {
	virtual.arena_free_all(&memo.arena)
	memo.allocator = virtual.arena_allocator(&memo.arena)
	memo.strings = make(map[string]string, memo.allocator)
	memo.decls = make(map[string][]Decl, memo.allocator)
	memo.svg_decls = make(map[[^]Decl][]Decl, memo.allocator)
	memo.svgs = make(map[string]string, memo.allocator)
	memo.contexts = make([dynamic]Memo_Context, memo.allocator)
	memo.by_hash = make(map[u64]int, memo.allocator)
	memo.styles = make(map[Style_Key]^Style, memo.allocator)
	memo.last = -1
}

@(private = "file")
memo_full :: proc() -> bool {
	return memo.arena.total_used > MEMO_FULL
}

@(private = "file")
memo_owns :: proc(data: rawptr) -> bool {
	block := memo.arena.curr_block
	offset := uintptr(data) - uintptr(block.base)
	return data != nil && offset < uintptr(block.reserved)
}

// drawing_only reports that this thread reads frames only to draw them.
drawing_only :: proc() -> bool {
	return memo != nil
}

@(private = "file")
memo_string :: proc(text: string) -> string {
	if text == "" do return ""
	if memo_owns(raw_data(text)) do return text
	if kept, ok := memo.strings[text]; ok do return kept

	bytes := make([]u8, len(text), memo.allocator)
	copy(bytes, text)
	kept := string(bytes)
	memo.strings[kept] = kept
	return kept
}

// style_attr_decls are the declarations of a style attribute.
style_attr_decls :: proc(style: string) -> []Decl {
	if memo == nil do return parse_style_attr(style)[:]
	if style == "" do return nil
	if decls, ok := memo.decls[style]; ok do return decls
	if memo_full() do return parse_style_attr(style)[:]

	kept := memo_string(style)
	context.allocator = memo.allocator
	context.temp_allocator = memo.allocator
	decls := parse_style_attr(kept)[:]
	memo.decls[kept] = decls
	return decls
}

// svg_box_decls leaves out the properties that paint an svg's shapes, not its box.
svg_box_decls :: proc(decls: []Decl) -> []Decl {
	memoized := memo != nil && memo_owns(raw_data(decls)) && !memo_full()
	if memoized {
		if kept, ok := memo.svg_decls[raw_data(decls)]; ok do return kept
	}

	kept := make([dynamic]Decl, memo.allocator if memoized else context.allocator)
	for decl in decls {
		if !SVG_PAINT_PROPS[decl.prop] do append(&kept, decl)
	}
	if memoized do memo.svg_decls[raw_data(decls)] = kept[:]

	return kept[:]
}

// compute_style works out what decls make of an element under parent. set, if given, gets the
// properties that took effect.
compute_style :: proc(
	tag: string,
	decls: []Decl,
	parent: Parent_Context,
	scope: Scope,
	set: ^map[string]bool = nil,
) -> Style {
	keyed := len(decls) == 0 || (memo != nil && memo_owns(raw_data(decls)))
	if memo == nil || !keyed || set != nil || parent.areas != nil || memo_full() {
		return work_out_style(tag, decls, parent, scope, set)
	}

	parent := parent
	parent.inherit.typo.font_family = memo_string(parent.inherit.typo.font_family)
	features := string(parent.inherit.typo.font_features)
	parent.inherit.typo.font_features = Font_Features(memo_string(features))
	parent.inherit.white_space = memo_string(parent.inherit.white_space)

	key := Style_Key {
		tag       = tag,
		decls     = raw_data(decls) if len(decls) > 0 else nil,
		count     = len(decls),
		parent_id = memo_context(&parent),
	}
	if style, ok := memo.styles[key]; ok do return style^

	key.tag = memo_string(tag)
	context.allocator = memo.allocator
	context.temp_allocator = memo.allocator
	style := new_clone(work_out_style(key.tag, decls, parent, discard_scope()))
	memo.styles[key] = style
	return style^
}

// Two contexts that differ only in padding bytes count as two, which costs a miss.
@(private = "file")
memo_context :: proc(parent: ^Parent_Context) -> int {
	same :: proc(id: int, parent: ^Parent_Context) -> bool {
		return mem.compare_ptrs(parent, &memo.contexts[id].parent, size_of(Parent_Context)) == 0
	}

	if memo.last >= 0 && same(memo.last, parent) do return memo.last

	#assert(size_of(Parent_Context) % 8 == 0)
	hash: u64
	for word in (^[size_of(Parent_Context) / 8]u64)(parent) {
		hash = bits.rotate_left64(hash ~ word, 23) * 0x9E3779B97F4A7C15
	}

	newest := memo.by_hash[hash] or_else -1
	for id := newest; id >= 0; id = memo.contexts[id].next {
		if same(id, parent) {
			memo.last = id
			return id
		}
	}

	append(&memo.contexts, Memo_Context{next = newest})
	memo.last = len(memo.contexts) - 1
	mem.copy(&memo.contexts[memo.last].parent, parent, size_of(Parent_Context))
	memo.by_hash[hash] = memo.last
	return memo.last
}

@(private)
svg_drawn_known :: proc(inner: string) -> bool {
	return inner in memo.svgs
}

// svg_drawn is the markup of what an svg holds, if one that held the same was drawn before.
@(private)
svg_drawn :: proc(inner: string) -> (string, bool) {
	if memo == nil || inner == "" do return "", false

	return memo.svgs[inner]
}

@(private)
svg_drawn_keep :: proc(inner, drawn: string) {
	if memo_full() do return

	memo.svgs[memo_string(inner)] = memo_string(drawn)
}
