package renderer

import "core:strings"

// Where the runs of a text are drawn, for the links in them.

// A run of text id, by its span's index (0 for a text without spans), whose link goes nowhere.
Broken_Run :: struct {
	id:   string,
	span: int,
}

BROKEN_COLOR :: Color{229, 72, 77, 255}

// text_run_at is the index of the span of text id drawn at a point, in CSS px, or 0 for a text
// without spans.
text_run_at :: proc(id: string, css_x, css_y: f64) -> (int, bool) {
	layout_dirty_frames()
	ref, found := text_ref(id)
	if !found do return 0, false

	frame := &state.frames[ref.frame]
	node := &frame.nodes[ref.node]
	if node.kind != .Text do return 0, false

	x, y, on_plane := node_point(frame, node, css_x, css_y)
	if !on_plane do return 0, false

	text_info := text_of(frame, node)
	for line in frame.lines[text_info.line_first:][:text_info.line_count] {
		if y < line.y || y >= line.y + line.h do continue

		glyphs := frame.glyphs[line.glyph_first:][:line.glyph_count]
		if len(glyphs) == 0 || x < glyphs[0].x || x > line.x + line.w {
			return 0, false
		}

		span := 0
		for glyph in glyphs {
			if glyph.x > x do break
			span = int(glyph.span)
		}

		return span, true
	}

	return 0, false
}

// text_ref is node_ref for a text that may be in a lazy frame, one with only its root indexed until
// it's selected.
@(private = "file")
text_ref :: proc(id: string) -> (Node_Ref, bool) {
	if ref, ok := node_ref(id); ok do return ref, true

	head, _, _ := strings.partition(id, "-")
	slot := frame_slot(strings.concatenate({head, "-0"}, context.temp_allocator))
	if slot < 0 do return {}, false

	frame := &state.frames[slot]
	for node, node_idx in frame.nodes {
		if str_get(frame, node.id) == id do return {u32(slot), u32(node_idx)}, true
	}

	return {}, false
}

broken_runs_set :: proc(runs: []Broken_Run) {
	if len(runs) == 0 && len(state.broken_runs) == 0 do return

	for run in state.broken_runs {
		delete(run.id, state.allocator)
	}
	if state.broken_runs.allocator.procedure == nil {
		state.broken_runs = make([dynamic]Broken_Run, state.allocator)
	}
	clear(&state.broken_runs)

	for run in runs {
		append(&state.broken_runs, Broken_Run{strings.clone(run.id, state.allocator), run.span})
	}
	state.dirty = true
}

// draw_broken_runs strikes through the links that go nowhere.
draw_broken_runs :: proc() {
	for run in state.broken_runs {
		ref := text_ref(run.id) or_continue

		frame := &state.frames[ref.frame]
		node := &frame.nodes[ref.node]
		if node.kind != .Text do continue

		box, scale := node_overlay(frame, node)
		defer state.batch.space = DEVICE_SPACE

		text_info := text_of(frame, node)
		for line in frame.lines[text_info.line_first:][:text_info.line_count] {
			glyphs := frame.glyphs[line.glyph_first:][:line.glyph_count]
			for i := 0; i < len(glyphs); i += 1 {
				if int(glyphs[i].span) != run.span do continue

				from := glyphs[i].x
				for i < len(glyphs) && int(glyphs[i].span) == run.span {
					i += 1
				}
				to := line.x + line.w
				if i < len(glyphs) do to = glyphs[i].x

				// The space after a run has no glyph, but the run's underline ends before it.
				for underline in frame.decorations[text_info.decoration_first:][:text_info.decoration_count] {
					if underline.style == .Box do continue

					on_line := underline.y >= line.y && underline.y < line.y + line.h
					if on_line && underline.x >= from - 1 && underline.x < to {
						to = min(to, underline.x + underline.w)
					}
				}

				size := text_info.font_size
				if text_info.span_count > 0 {
					size = frame.spans[int(text_info.span_first) + run.span].size
				}
				strike := Rect {
					box.x + from * scale,
					box.y + (line.baseline - size * STRIKE_HEIGHT) * scale,
					(to - from) * scale,
					max(size * STRIKE_THICKNESS * scale, state.pixel_ratio),
				}
				fill_rect(strike, BROKEN_COLOR)
			}
		}
	}
}

@(private = "file")
STRIKE_HEIGHT :: 0.32

@(private = "file")
STRIKE_THICKNESS :: 0.08
