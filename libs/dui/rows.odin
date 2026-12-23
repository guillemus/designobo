package dui

import "base:runtime"
import "core:math"

// A scroll area of count rows that builds only those in and near its view. Rows take the height
// of what the app builds in them: the list measures rows as they show and estimates the others,
// so a list of millions of rows costs about what one of a screenful does. Give it a height or
// let it grow (the default); a list as tall as its content would build every row.
Rows :: struct {
	width:    Size,
	height:   Size,
	// Scrolls with the rows.
	padding:  Pad,
	gap:      f32,
	fill:     Color,
	// The height of rows not measured yet, until some are; then their mean. 0 means 32.
	estimate: f32,
	role:     Role,
	label:    string,
	// AT reads each row as this, with its place in the count. .Group by default.
	row_role: Role,
	key:      u64,
	// A key for each row, its own among them, so that focus and other state stay with a row as
	// others come and go above it. Without them a row is known by its index.
	row_keys: []u64,
	keys:     Scroll_Keys,
	bars:     Scroll_Bars,
	gutter:   Maybe(Scrollbar_Gutter),
	smooth:   Maybe(f32),
	// At its end, it stays at its end as rows are added or the last grows, as a chat log does.
	follow:   bool,
}

// The rows a rows block builds: first ..< last are those in and near the view. rows_next hands
// them out, with any row kept built away from the view (focus, a press, a text selection).
Rows_List :: struct {
	id:    Id,
	first: int,
	last:  int,
	count: int,
	state: ^Rows_State,
}

Rows_Align :: enum u8 {
	// Scroll the least that shows the row whole.
	Nearest,
	Start,
	Center,
	End,
}

@(private)
ROWS_TAG :: 0x4045
@(private)
ROWS_ROW_TAG :: 0x4046
@(private)
ROWS_BLOCK :: 64
@(private)
ROWS_OVERSCAN :: 2
@(private)
ROWS_MAX_BUILT :: 4096
@(private)
ROWS_ESTIMATE :: 32
@(private)
ROWS_MAX_PINS :: 16
// How many rows on each side of the focused one it knows the keys of.
@(private)
ROWS_FOCUS_REACH :: 64
// Rows that build nothing a pass plans at most, so a list of them doesn't build ROWS_MAX_BUILT a frame.
@(private)
ROWS_MAX_EMPTY :: 64

@(private)
Rows_Mode :: enum u8 {
	Anchor,
	End,
	Reveal,
}

@(private)
Row_Built :: struct {
	index: int,
	key:   u64,
	id:    Id,
	node:  i32,
}

// The list's place is its anchor, the first row in view, and inset, how far the view's top is
// below that row's top: measuring rows elsewhere never moves the rows on screen. The offset the
// scroll bar shows comes from it, in f64, for millions of rows.
Rows_State :: struct {
	id:          Id,
	heights:     Row_Heights,
	count:       int,
	// The app's, for this build only.
	keys:        []u64,
	// The keys of the rows around the focused one in the last build, itself at focus_at, to know
	// what it was between when it goes away.
	focus_keys:  [dynamic]u64,
	focus_at:    int,
	// The row before the focused one that went away, while a search for the next focus waits.
	gone_before: int,
	anchor:      int,
	inset:       f64,
	pos:         f64,
	content:     f64,
	// The height of the rows not built that the last layout went by.
	unbuilt:     f64,
	at_end:      bool,
	view:        f32,
	wrote:       f32,
	mode:        Rows_Mode,
	row_role:    Role,
	reveal:      int,
	align:       Rows_Align,
	reveal_set:  bool,
	// This pass: the rows planned, those kept built away from them, and the ones built.
	first:       int,
	last:        int,
	capped:      bool,
	pins:        [ROWS_MAX_PINS]int,
	pin_count:   int,
	pins_before: int,
	at:          int,
	open:        i32,
	built:       [dynamic]Row_Built,
}

// Measured heights in a flat array (below 0: not measured), with sums per block of ROWS_BLOCK
// rows so a row's offset costs O(n/ROWS_BLOCK) at most, and nothing while no height changes.
@(private)
Row_Heights :: struct {
	of:       [dynamic]f32,
	blocks:   [dynamic]Row_Block,
	prefix:   [dynamic]Row_Block,
	stale:    bool,
	fallback: f64,
}

@(private)
Row_Block :: struct {
	sum:   f64,
	known: int,
}

@(private)
rows_state_destroy :: proc(ui: ^UI, data: rawptr) {
	state := (^Rows_State)(data)
	delete(state.heights.of)
	delete(state.heights.blocks)
	delete(state.heights.prefix)
	delete(state.built)
	delete(state.focus_keys)
}

@(private)
heights_resize :: proc(heights: ^Row_Heights, count: int) {
	old := len(heights.of)
	resize(&heights.of, count)
	for row in old ..< count do heights.of[row] = -1

	old_blocks := len(heights.blocks)
	resize(&heights.blocks, (count + ROWS_BLOCK - 1) / ROWS_BLOCK)
	for block in old_blocks ..< len(heights.blocks) do heights.blocks[block] = {}
	if count < old && count % ROWS_BLOCK != 0 do heights_sum_block(heights, count / ROWS_BLOCK)
	heights.stale = true
	invariant(
		len(heights.blocks) == (len(heights.of) + ROWS_BLOCK - 1) / ROWS_BLOCK,
		"dui: row height blocks are not sized to the rows",
	)
}

@(private)
heights_sum_block :: proc(heights: ^Row_Heights, block: int) {
	start := block * ROWS_BLOCK
	sum: Row_Block
	for height in heights.of[start:min(start + ROWS_BLOCK, len(heights.of))] {
		if height < 0 do continue
		sum.sum += f64(height)
		sum.known += 1
	}
	heights.blocks[block] = sum
	heights.stale = true
}

@(private)
heights_index :: proc(heights: ^Row_Heights) {
	if !heights.stale && len(heights.prefix) == len(heights.blocks) + 1 do return

	resize(&heights.prefix, len(heights.blocks) + 1)
	heights.prefix[0] = {}
	for block, block_idx in heights.blocks {
		before := heights.prefix[block_idx]
		heights.prefix[block_idx + 1] = {before.sum + block.sum, before.known + block.known}
	}
	heights.stale = false
	invariant(
		len(heights.prefix) == len(heights.blocks) + 1,
		"dui: row height prefix is not sized to the blocks",
	)
}

@(private)
heights_estimate :: proc(heights: ^Row_Heights) -> f64 {
	heights_index(heights)
	total := heights.prefix[len(heights.blocks)]
	if total.known > 0 do return total.sum / f64(total.known)
	return heights.fallback
}

@(private)
heights_of :: proc(heights: ^Row_Heights, row: int) -> f64 {
	if height := heights.of[row]; height >= 0 do return f64(height)
	return heights_estimate(heights)
}

// How far below row 0's top row starts.
@(private)
heights_top :: proc(heights: ^Row_Heights, row_at: int, gap: f64) -> f64 {
	row := clamp(row_at, 0, len(heights.of))
	estimate := heights_estimate(heights)
	invariant(!heights.stale, "dui: row height index is stale where row tops are measured")
	block := row / ROWS_BLOCK
	before := heights.prefix[block]
	top := before.sum
	guessed := block * ROWS_BLOCK - before.known
	for height in heights.of[block * ROWS_BLOCK:row] {
		if height < 0 {
			guessed += 1
		} else {
			top += f64(height)
		}
	}
	// A guess in whole pixels, so that one getting better doesn't move rows by a part of one.
	return top + math.round(f64(guessed) * estimate) + f64(row) * gap
}

// The row at y below row 0's top.
@(private)
heights_row_at :: proc(heights: ^Row_Heights, y: f64, gap: f64) -> int {
	count := len(heights.of)
	if count == 0 do return 0

	lo, hi := 0, (count - 1) / ROWS_BLOCK
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if heights_top(heights, mid * ROWS_BLOCK, gap) <= y {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	row := lo * ROWS_BLOCK
	end := min(count, row + ROWS_BLOCK)
	at := heights_top(heights, row, gap)
	for row < end - 1 {
		at += heights_of(heights, row) + gap
		if at > y do break
		row += 1
	}
	invariant(row >= 0 && row < count, "dui: row at y is outside the row count")
	return row
}

@(private)
rows_row_id :: proc(list_id: Id, key: u64) -> Id {
	return Id(mix(u64(sub_id(list_id, ROWS_ROW_TAG)), key))
}

// The row of list_id that held id last pass, or 0.
@(private)
rows_row_of :: proc(ui: ^UI, list_id: Id, id: Id) -> Id {
	at := id
	for _ in 0 ..< MAX_CHAIN_DEPTH {
		if at == 0 do return 0

		previous, seen := prev_get(ui, at)
		if !seen do return 0
		if previous.parent == list_id do return at
		at = previous.parent
	}
	return 0
}

@(private)
rows_place_from :: proc(state: ^Rows_State, pad: Pad, view, gap: f64) -> (anchor: int, y: f64) {
	heights := &state.heights
	last := state.count - 1
	switch state.mode {
	case .Anchor:
		return clamp(state.anchor, 0, last), f64(pad.top) - state.inset
	case .End:
		return last, view - f64(pad.bottom) - heights_of(heights, last)
	case .Reveal:
		anchor = clamp(state.reveal, 0, last)
		height := heights_of(heights, anchor)
		switch state.align {
		case .Start:
			y = f64(pad.top)
		case .Center:
			y = (view - height) / 2
		case .End:
			y = view - f64(pad.bottom) - height
		case .Nearest:
			y =
				f64(pad.top) -
				state.inset +
				heights_top(heights, anchor, gap) -
				heights_top(heights, state.anchor, gap)
			if y < 0 || height > view {
				y = f64(pad.top)
			} else if y + height > view {
				y = view - f64(pad.bottom) - height
			}
		}
	}
	return
}

// Follows what moved the scroll area since the list last wrote its offset. Relative moves (the
// wheel, glides, keys, a focus reveal) come exact in moved, as the f32 offset rounds far down a
// long list; an offset set outright (scroll_to, the thumb) is taken as it is.
@(private)
rows_follow_scroll :: proc(
	state: ^Rows_State,
	scroll_state: ^Scroll_State,
	pad_top, view, gap: f64,
) -> bool {
	offset := scroll_state.offset.y
	moved := f64(scroll_state.moved)
	jumped := scroll_state.jumped || (moved == 0 && offset != state.wrote)
	scroll_state.moved, scroll_state.jumped = 0, false
	if state.count == 0 || (!jumped && moved == 0) do return false

	max_y := max_offset(scroll_state).y
	pos := state.pos + moved
	// A move that the offset's clamp stopped reached the end it was heading for.
	top := pos <= 0 || (moved < 0 && offset <= 0)
	end := pos >= state.content - view || (moved > 0 && offset >= max_y)
	if jumped {
		pos = f64(offset)
		top = offset <= 0
		end = offset >= max_y
	}

	if top {
		state.anchor, state.inset, state.mode = 0, 0, .Anchor
	} else if max_y > 0 && end {
		state.mode = .End
	} else {
		heights := &state.heights
		state.anchor = heights_row_at(heights, max(0, pos - pad_top), gap)
		invariant(state.anchor >= 0 && state.anchor < state.count, "dui: rows anchor is outside the row count")
		state.inset = pos - heights_top(heights, state.anchor, gap)
		state.mode = .Anchor
	}
	return true
}

// The rows that hold the focus, a press, a drag or a text selection's ends stay built, as culling
// keeps them, and so do the rows beside the focus, which it goes to when its own goes away.
@(private)
rows_find_pins :: proc(ui: ^UI, state: ^Rows_State, list_id: Id) {
	state.pin_count = 0
	if len(state.built) == 0 do return

	pin_row :: proc(state: ^Rows_State, row: int) {
		if row < 0 || row >= state.count || state.pin_count == ROWS_MAX_PINS do return

		for pinned in state.pins[:state.pin_count] {
			if pinned == row do return
		}
		state.pins[state.pin_count] = row
		state.pin_count += 1
	}

	pin :: proc(ui: ^UI, state: ^Rows_State, list_id: Id, id: Id) {
		built, ok := rows_built_with(ui, state, list_id, id)
		if ok do pin_row(state, rows_find_key(state, built.key, built.index))
	}

	if built, ok := rows_built_with(ui, state, list_id, ui.focus); ok {
		focus_row := rows_find_key(state, built.key, built.index)
		if focus_row >= 0 {
			for row in focus_row - 1 ..= focus_row + 1 do pin_row(state, row)
			rows_note_focus(state, focus_row)
		} else {
			state.gone_before = rows_focus_gone(ui, state, built)
			ui.focus_search.list = list_id
		}
	}
	for id in ui.focus_sides do pin(ui, state, list_id, id)
	if ui.focus_search.list == list_id {
		pin_row(state, state.gone_before)
		pin_row(state, state.gone_before + 1)
	}
	pin(ui, state, list_id, ui.active)
	if ui.drag.active do pin(ui, state, list_id, ui.drag.source)
	for id in ui.sel_pins do pin(ui, state, list_id, id)
}

// The row that held id in the last build.
@(private)
rows_built_with :: proc(ui: ^UI, state: ^Rows_State, list_id: Id, id: Id) -> (Row_Built, bool) {
	row_id := rows_row_of(ui, list_id, id)
	if row_id == 0 do return {}, false

	for built in state.built {
		if built.id == row_id do return built, true
	}
	return {}, false
}

@(private)
rows_note_focus :: proc(state: ^Rows_State, focus_row: int) {
	clear(&state.focus_keys)
	if len(state.keys) == 0 do return

	first := max(focus_row - ROWS_FOCUS_REACH, 0)
	last := min(focus_row + ROWS_FOCUS_REACH + 1, state.count)
	append(&state.focus_keys, ..state.keys[first:last])
	state.focus_at = focus_row - first
}

// The focused row is gone: tells the search for the next focus what was before it, and gives the
// row that now is, or -1 when it was the first.
@(private)
rows_focus_gone :: proc(ui: ^UI, state: ^Rows_State, gone: Row_Built) -> int {
	search := &ui.focus_search
	search.row = gone.id
	clear(&search.rows)

	// Without keys a row is its index, and only the last ones go away.
	before := min(gone.index, state.count) - 1
	noted := state.focus_keys[:]
	if len(state.keys) > 0 && state.focus_at < len(noted) && noted[state.focus_at] == gone.key {
		row_of := make(map[u64]int, len(noted), ui.temp)
		for key in noted do row_of[key] = -1
		for key, row in state.keys {
			if key in row_of do row_of[key] = row
		}

		found := false
		#reverse for key in noted[:state.focus_at] {
			row := row_of[key]
			if row < 0 do continue

			before = row
			found = true
			break
		}
		if !found {
			for key in noted[state.focus_at + 1:] {
				row := row_of[key]
				if row < 0 do continue

				before = row - 1
				break
			}
		}
	}
	if before >= 0 {
		append(&search.rows, rows_row_id(state.id, rows_key(state, before)))
	}
	return before
}

@(private)
rows_key :: proc(state: ^Rows_State, row: int) -> u64 {
	if len(state.keys) == 0 do return u64(row)
	return state.keys[row]
}

// The row with key, which was at row in the last build, or -1.
@(private)
rows_find_key :: proc(state: ^Rows_State, key: u64, row: int) -> int {
	if row < state.count && rows_key(state, row) == key do return row

	for row_key, row_idx in state.keys {
		if row_key == key do return row_idx
	}
	return -1
}

@(private)
rows_plan :: proc(state: ^Rows_State, pad: Pad, view, gap: f64, all: bool) {
	count := state.count
	state.first, state.last, state.capped = 0, 0, false
	if count == 0 || (all && count <= ROWS_MAX_BUILT) {
		state.last = count
		state.pin_count, state.pins_before = 0, 0
		return
	}

	heights := &state.heights
	anchor, y := rows_place_from(state, pad, view, gap)
	empty := 0
	last := anchor + 1
	for below := y + heights_of(heights, anchor) + gap; last < count && below < view; last += 1 {
		if last - anchor >= ROWS_MAX_BUILT || empty >= ROWS_MAX_EMPTY {
			state.capped = true
			break
		}
		height := heights_of(heights, last)
		if height <= 0 do empty += 1
		below += height + gap
	}
	first := anchor
	for above := y; first > 0 && above > 0; {
		if anchor - first >= ROWS_MAX_BUILT || empty >= ROWS_MAX_EMPTY {
			state.capped = true
			break
		}
		first -= 1
		height := heights_of(heights, first)
		if height <= 0 do empty += 1
		above -= height + gap
	}
	state.first = max(0, first - ROWS_OVERSCAN)
	state.last = min(count, last + ROWS_OVERSCAN)
	invariant(
		state.first >= 0 &&
		state.first <= state.last &&
		state.last <= count,
		"dui: row plan range is outside the row count",
	)

	kept := 0
	for pinned in state.pins[:state.pin_count] {
		if pinned >= count || (pinned >= state.first && pinned < state.last) do continue
		state.pins[kept] = pinned
		kept += 1
	}
	state.pin_count = kept
	when DUI_ASSERTS {
		for pinned in state.pins[:kept] {
			invariant(pinned >= 0 && pinned < count, "dui: a kept row pin is outside the row count")
			invariant(
				pinned < state.first || pinned >= state.last,
				"dui: a kept row pin is inside the planned range",
			)
		}
	}
	for sorted in 1 ..< kept {
		for at := sorted; at > 0 && state.pins[at - 1] > state.pins[at]; at -= 1 {
			state.pins[at - 1], state.pins[at] = state.pins[at], state.pins[at - 1]
		}
	}
	when DUI_ASSERTS {
		for at in 1 ..< kept {
			invariant(state.pins[at - 1] < state.pins[at], "dui: row pins are not strictly sorted")
		}
	}
	state.pins_before = 0
	for pinned in state.pins[:kept] {
		if pinned < state.first do state.pins_before += 1
	}
	invariant(
		state.pins_before <= state.pin_count && state.pin_count <= ROWS_MAX_PINS,
		"dui: row pin counts are inconsistent",
	)
}

@(private)
rows_end :: proc(
	ui: ^UI,
	count: int,
	options: Rows,
	loc: runtime.Source_Code_Location,
	list: Rows_List,
	ok: bool,
) {
	if !ok do return

	state := list.state
	rows_close_row(ui, state)
	state.keys = nil
	scroll_finish(ui)
}

// A scroll area of count rows that builds only the rows near its view. Build each row inside
// rows_next, which hands out the rows to build:
//
//	if list, ok := dui.rows(ui, len(items), {estimate = 40}); ok {
//		for i in dui.rows_next(ui, &list) {
//			dui.text(ui, items[i].name)
//		}
//	}
//
// Rows may be any height and change height. Scroll it with scroll_to(list.id, ...) like any
// scroll area, or to a row with rows_reveal.
// Build only rows in it: anything else stacks over row 0 and doesn't scroll.
// When dui needs every row (copy all, Tab order), it builds them all up to 4096; above, only those near the view.
@(require_results, deferred_in_out = rows_end)
rows :: proc(
	ui: ^UI,
	count: int,
	options: Rows = {},
	loc := #caller_location,
) -> (
	list: Rows_List,
	ok: bool,
) {
	id := make_id(ui, loc, options.key)
	state, fresh := get_state(ui, sub_id(id, ROWS_TAG), Rows_State, rows_state_destroy)
	if fresh {
		state.heights.of = make([dynamic]f32, ui.allocator)
		state.heights.blocks = make([dynamic]Row_Block, ui.allocator)
		state.heights.prefix = make([dynamic]Row_Block, ui.allocator)
		state.built = make([dynamic]Row_Built, 0, 64, ui.allocator)
		state.focus_keys = make([dynamic]u64, 0, 0, ui.allocator)
	}

	box := Box {
		width   = options.width,
		height  = options.height,
		padding = options.padding,
		gap     = options.gap,
		fill    = options.fill,
		role    = options.role,
		label   = options.label,
	}
	if box.width == {} do box.width = grow()
	if box.height == {} do box.height = grow()

	node_idx := scroll_begin(
		ui,
		id,
		box,
		false,
		options.keys,
		options.smooth,
		false,
		false,
		options.bars,
		options.gutter,
	)
	ui.nodes[node_idx].flags += {.Rows}
	ui.cull_stack[len(ui.cull_stack) - 1].in_rows = true
	scroll_state := scroll_state(ui, id)
	state.id = id

	row_count := max(count, 0)
	assert(
		len(options.row_keys) == 0 || len(options.row_keys) == row_count,
		"dui: rows needs a key for each row, or none",
		loc,
	)
	state.keys = options.row_keys
	state.heights.fallback = f64(options.estimate if options.estimate > 0 else ROWS_ESTIMATE)
	if row_count != state.count {
		heights_resize(&state.heights, row_count)
		state.count = row_count
		if row_count == 0 {
			state.anchor, state.inset, state.mode = 0, 0, .Anchor
		} else if state.anchor >= row_count {
			state.mode = .End
		}
	}

	invariant(len(state.heights.of) == row_count, "dui: row heights are not sized to the row count")
	view := f64(state.view)
	if view <= 0 {
		view = f64(ui.size.y)
		if previous, seen := prev_get(ui, id); seen do view = f64(previous.rect.h)
	}
	moved := rows_follow_scroll(
		state,
		scroll_state,
		f64(options.padding.top),
		view,
		f64(options.gap),
	)
	if options.follow && state.at_end && !moved do state.mode = .End
	if ui.saved.on do rows_restore(ui, state, id)
	if state.reveal_set {
		state.reveal_set = false
		if row_count > 0 do state.mode = .Reveal
	}
	state.row_role = options.row_role if options.row_role != .None else .Group

	rows_find_pins(ui, state, id)
	clear(&state.built)
	rows_plan(state, options.padding, view, f64(options.gap), ui.no_cull)
	state.at = 0
	state.open = -1

	list = Rows_List {
		id    = id,
		first = state.first,
		last  = state.last,
		count = row_count,
		state = state,
	}
	return list, true
}

@(private)
rows_close_row :: proc(ui: ^UI, state: ^Rows_State) {
	if state.open < 0 do return

	assert(
		ui.stack[len(ui.stack) - 1] == state.open,
		"dui: a row of rows was left with a node open",
	)
	leave(ui)
	state.open = -1
}

// The next row to build, opened as a box the row's content goes in: use it as a for loop's
// iterator. Rows come in order: those in and near the view, and rows kept built away from it.
rows_next :: proc(ui: ^UI, list: ^Rows_List) -> (row: int, ok: bool) {
	state := list.state
	if state == nil do return 0, false

	rows_close_row(ui, state)
	span := list.last - list.first
	if state.at >= span + state.pin_count do return 0, false

	at := state.at
	state.at += 1
	switch {
	case at < state.pins_before:
		row = state.pins[at]
	case at < state.pins_before + span:
		row = list.first + at - state.pins_before
	case:
		row = state.pins[at - span]
	}

	invariant(row >= 0 && row < list.count, "dui: rows_next handed out a row outside the count")
	invariant(
		len(state.built) == 0 || state.built[len(state.built) - 1].index < row,
		"dui: rows_next built rows out of order",
	)
	row_key := rows_key(state, row)
	row_id := rows_row_id(list.id, row_key)
	row_idx := enter_node(ui, row_id, {width = grow(), role = state.row_role})
	a11y_place := &node_a11y_mut(ui, &ui.nodes[row_idx]).place
	a11y_place.pos = i32(row + 1)
	a11y_place.set_size = i32(list.count)
	append(&state.built, Row_Built{row, row_key, row_id, row_idx})
	state.open = row_idx
	return row, true
}

// Scrolls the rows list id to show row, stopping a glide on its way. Called before rows, it
// takes effect in that build; after, in the build it asks for at once, still in this frame. It
// does nothing before the list's first frame.
rows_reveal :: proc(ui: ^UI, id: Id, row: int, align := Rows_Align.Nearest) {
	state := peek_state(ui, sub_id(id, ROWS_TAG), Rows_State)
	if state == nil do return

	state.reveal = row
	state.align = align
	state.reveal_set = true
	if scroll_state := scroll_state(ui, id); scroll_state != nil {
		scroll_state.pending = {}
		scroll_state.vel = {}
	}
	ui.dirty = true
}

// The height of the rows a list didn't build, so that one as tall as its content asks for all of it.
// By only those built it would grow by the few past its view in each build.
@(private)
rows_unbuilt_height :: proc(ui: ^UI, node: ^Node) -> f32 {
	state := peek_state(ui, sub_id(node.id, ROWS_TAG), Rows_State)
	if state == nil do return 0

	state.unbuilt = rows_unbuilt(state, f64(node.gap))
	return f32(state.unbuilt)
}

@(private)
rows_unbuilt :: proc(state: ^Rows_State, gap: f64) -> f64 {
	if len(state.built) == 0 || len(state.built) >= state.count do return 0

	height := heights_top(&state.heights, state.count, gap)
	for built in state.built {
		height -= heights_of(&state.heights, built.index) + gap
	}
	return max(0, height)
}

// Lays out a rows list: measures the rows built, places them from the list's place, keeps the
// content's ends at the view's, and builds again when the rows built leave part of the view empty.
@(private)
rows_place :: proc(ui: ^UI, node_idx: i32) -> bool {
	node := &ui.nodes[node_idx]
	state := peek_state(ui, sub_id(node.id, ROWS_TAG), Rows_State)
	if state == nil do return false

	pad := node.pad
	view := f64(node.h)
	gap := f64(node.gap)
	heights := &state.heights
	content_x := node.x + pad.left

	// After a width change a row keeps its old height until it is built again, so content and
	// the thumb hold still through a live resize.
	block := -1
	for built in state.built {
		row := built.index
		height := ui.nodes[built.node].h
		if row < 0 || row >= len(heights.of) || heights.of[row] == height do continue

		if block >= 0 && block != row / ROWS_BLOCK do heights_sum_block(heights, block)
		block = row / ROWS_BLOCK
		heights.of[row] = height
	}
	if block >= 0 do heights_sum_block(heights, block)

	// As tall as its content, it is laid out again once that is known better.
	fits := node.height_kind != .Fixed && node.h == node.pref_s
	if fits && abs(rows_unbuilt(state, gap) - state.unbuilt) > 0.5 do ui.dirty = true

	count := state.count
	content := f64(pad.top + pad.bottom)
	if count > 0 do content += heights_top(heights, count, gap) - gap

	ys := make([]f64, len(state.built), ui.temp)
	anchor_at := -1
	anchor, anchor_y := 0, f64(0)
	if count > 0 && len(state.built) > 0 {
		anchor, anchor_y = rows_place_from(state, pad, view, gap)
		for built, at in state.built {
			if built.index == anchor do anchor_at = at
		}
	}

	if anchor_at >= 0 {
		built := state.built[:]
		ys[anchor_at] = anchor_y
		for at in anchor_at + 1 ..< len(built) {
			step := heights_of(heights, built[at - 1].index) + gap
			if built[at].index != built[at - 1].index + 1 {
				step =
					heights_top(heights, built[at].index, gap) -
					heights_top(heights, built[at - 1].index, gap)
			}
			ys[at] = ys[at - 1] + step
		}
		for at := anchor_at - 1; at >= 0; at -= 1 {
			step := heights_of(heights, built[at].index) + gap
			if built[at].index != built[at + 1].index - 1 {
				step =
					heights_top(heights, built[at + 1].index, gap) -
					heights_top(heights, built[at].index, gap)
			}
			ys[at] = ys[at + 1] - step
		}

		lo_at, hi_at := anchor_at, anchor_at
		for lo_at > 0 && built[lo_at - 1].index == built[lo_at].index - 1 do lo_at -= 1
		for hi_at < len(built) - 1 && built[hi_at + 1].index == built[hi_at].index + 1 do hi_at += 1
		lo, hi := built[lo_at].index, built[hi_at].index
		top := ys[lo_at]
		end := ys[hi_at] + heights_of(heights, hi)

		shift: f64
		start, finish := f64(pad.top), view - f64(pad.bottom)
		if lo == 0 && hi == count - 1 {
			if end - top <= finish - start || top > start {
				shift = start - top
			} else if end < finish {
				shift = finish - end
			}
		} else if lo == 0 && top > start {
			shift = start - top
		} else if hi == count - 1 && end < finish {
			shift = finish - end
		}
		if shift != 0 {
			for &y in ys do y += shift
			top += shift
			end += shift
		}

		// Building again can't help when the app built fewer rows than handed (a break).
		short := len(built) < state.last - state.first + state.pin_count
		hole := (lo > 0 && top > 0) || (hi < count - 1 && end < view)
		if hole && !state.capped && !short do ui.dirty = true

		first_at := lo_at
		for at in lo_at ..= hi_at {
			if ys[at] + heights_of(heights, built[at].index) > 0 {
				first_at = at
				break
			}
		}
		state.anchor = built[first_at].index
		invariant(state.anchor >= 0 && state.anchor < count, "dui: rows anchor is outside the row count")
		state.inset = f64(pad.top) - ys[first_at]

		max_pos := max(0, content - view)
		pos := clamp(heights_top(heights, state.anchor, gap) + state.inset, 0, max_pos)
		if lo == 0 && abs(top - start) < 1e-3 && state.anchor == 0 do pos = 0
		if hi == count - 1 && abs(end - finish) < 1e-3 do pos = max_pos
		state.pos = pos
		state.at_end = pos >= max_pos
		state.mode = .Anchor
	} else if count > 0 {
		// The app built fewer rows than handed (an early return, a break): the list keeps its place.
		anchor_top := heights_top(heights, anchor, gap)
		for built, at in state.built do ys[at] = anchor_y + heights_top(heights, built.index, gap) - anchor_top
	} else {
		state.anchor, state.inset, state.pos, state.mode = 0, 0, 0, .Anchor
		state.at_end = true
	}

	// Drawn at a whole pixel, as other scroll areas are.
	density := f64(ui.density) if ui.density > 0 else 1
	drawn_pos := math.floor(state.pos * density + 0.5) / density
	to_pixel := state.pos - drawn_pos

	extra_y := node.y + pad.top
	built_at := 0
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		if built_at < len(state.built) && state.built[built_at].node == child_idx {
			child.x = content_x
			child.y = node.y + f32(ys[built_at] + to_pixel)
			built_at += 1
		} else if child.position == .Absolute {
			cex := node_extra(ui, child)
			if cex != nil {
				child.x = node.x + cex.anchor.x * node.w - cex.pivot.x * child.w + cex.offset.x
				child.y = node.y + cex.anchor.y * node.h - cex.pivot.y * child.h + cex.offset.y
			} else {
				child.x = node.x
				child.y = node.y
			}
		} else {
			// What else the app built in the list, as a note that it is empty, stacks at its top.
			child.x = content_x
			child.y = extra_y
			extra_y += child.h + node.gap
			content = max(content, f64(extra_y - node.y - node.gap + pad.bottom))
		}
		move_child(ui, node, child)
		place(ui, child_idx)
	}
	invariant(built_at == len(state.built), "dui: a built row was not placed as a child of its list")

	scroll_state := scroll_state(ui, node.id)
	state.content = content
	state.view = node.h
	nex := node_extra_mut(ui, node)
	nex.content_w = node.w
	nex.content_h = f32(content)
	if scroll_state != nil {
		old := scroll_state^
		scroll_state.content = {node.w, f32(content)}
		scroll_state.view = {node.w, node.h}
		scroll_state.laid_at = {node.x, node.y}
		// Rounded down, and short of the end unless there: a step toward the end then still moves.
		offset := f32(state.pos)
		if f64(offset) > state.pos && offset > 0 do offset = f32_below(offset)
		max_y := max_offset(scroll_state).y
		if state.pos >= max(0, content - view) {
			offset = max_y
		} else if offset >= max_y && max_y > 0 {
			offset = f32_below(max_y)
		}
		scroll_state.offset = {0, offset}
		scroll_state.moved, scroll_state.jumped = 0, false
		clamp_pending(scroll_state)
		state.wrote = scroll_state.offset.y
		if bars_stale(ui, node, &old, scroll_state) do ui.dirty = true
	}
	nex.scroll = {0, f32(drawn_pos)}
	node.bits += {.Has_Scroll}
	return true
}

@(private)
f32_below :: proc(value: f32) -> f32 {
	return transmute(f32)(transmute(u32)value - 1)
}

// A saved place applies once the list has its row: the row and how far into it, as an offset
// would land on another row when heights differ from last time.
@(private)
rows_restore :: proc(ui: ^UI, state: ^Rows_State, id: Id) {
	key := sub_id(id, SCROLL_TAG)
	saved, ok := ui.saved.rows[key]
	if !ok || saved.row >= state.count do return

	state.anchor, state.inset, state.mode = saved.row, saved.inset, .Anchor
	delete_key(&ui.saved.rows, key)
	delete_key(&ui.saved.scrolls, key)
}

// After layout: a saved offset with no saved row (an older state file) applies as the app setting
// it would, once the content is long enough for it.
@(private)
rows_after_layout :: proc(ui: ^UI, node: ^Node, scroll_state: ^Scroll_State) {
	if !ui.saved.on do return

	key := sub_id(node.id, SCROLL_TAG)
	offset, ok := ui.saved.scrolls[key]
	if !ok || key in ui.saved.rows || offset.y > max_offset(scroll_state).y do return

	delete_key(&ui.saved.scrolls, key)
	scroll_state.offset.y = offset.y
	scroll_state.jumped = true
	ui.dirty = true
}
