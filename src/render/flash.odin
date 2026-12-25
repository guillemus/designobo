package renderer

import "app:arena"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

// Watching someone else work: when a live update replaces a frame (an agent's or another
// tab's write), the nodes whose own content changed glow for a moment. The host arms it before
// handing over such a document (flash_next); the user's own edits never flash.

FLASH_MS :: 200
// Past this many changed nodes the frame itself flashes instead, as when it is rewritten whole.
FLASH_MAX_NODES :: 200

Flash :: struct {
	id:    string,
	start: f64,
}

flash_armed: bool
flashes: [dynamic]Flash
flash_arena: virtual.Arena

// The content hash of each node by id, in the temp allocator, for flash_changed once the
// frame has changed.
node_hashes :: proc(frame: ^Frame) -> map[string]u64 {
	hashes := make(map[string]u64, len(frame.nodes), context.temp_allocator)
	for &node in frame.nodes {
		node_id := strings.clone(str_get(frame, node.id), context.temp_allocator)
		hashes[node_id] = node_hash(frame, &node)
	}

	return hashes
}

// Flashes the nodes of next that are new or differ from before.
flash_changed :: proc(before: map[string]u64, next: ^Frame) {
	context.allocator = state.allocator
	if cap(flashes) == 0 {
		flashes = make([dynamic]Flash, 0, 64, state.allocator)
	}

	changed := make([dynamic]string, 0, 16, context.temp_allocator)
	for &node, i in next.nodes {
		node_id := str_get(next, node.id)
		before_hash, found := before[node_id]
		if i > 0 && (!found || before_hash != node_hash(next, &node)) {
			append(&changed, node_id)
		}
	}

	if len(changed) == 0 do return

	if len(changed) > FLASH_MAX_NODES {
		clear(&changed)
		root_id := str_get(next, next.nodes[0].id)
		append(&changed, root_id)
	}

	now := host_now()
	flash_allocator := virtual.arena_allocator(&flash_arena)
	for node_id in changed {
		flash := Flash {
			id    = strings.clone(node_id, flash_allocator),
			start = now,
		}
		append(&flashes, flash)
	}

	scene_moved()
}

// A hash of what a node draws by itself: not its children, ids, pool offsets or layout output,
// which differ between two parses of the same content.
node_hash :: proc(frame: ^Frame, node: ^Node) -> u64 {
	FNV_OFFSET_BASIS :: 14695981039346656037
	FNV_PRIME :: 1099511628211

	hash := u64(FNV_OFFSET_BASIS)
	mix :: proc(hash: ^u64, data: []byte) {
		for byte_value in data {
			hash^ = (hash^ ~ u64(byte_value)) * FNV_PRIME
		}
	}

	own := node^
	own.id = {}
	own.name = {}
	own.end = 0
	own.parent = 0
	own.gradient = 0
	own.layer_first = 0
	own.shadow_first = 0
	own.text_index = 0
	own.grid_index = 0
	own.frozen = false
	own.late_stroke = false
	own.box = {}
	own.bounds = {}
	own.xform = {}
	own.warp_index = 0
	own.projection_index = 0
	own.paint_span = 0
	own.transform_first = 0
	own.content_w = 0
	own.min_content = 0
	own.content_h = 0
	mix(&hash, mem.ptr_to_bytes(&own))

	text_info := text_of(frame, node)
	own_text := text_info^
	own_text.text = {}
	own_text.family = {}
	own_text.source = {}
	own_text.span_first = 0
	own_text.glyph_first = 0
	own_text.glyph_count = 0
	own_text.line_first = 0
	own_text.line_count = 0
	own_text.decoration_first = 0
	own_text.decoration_count = 0
	mix(&hash, mem.ptr_to_bytes(&own_text))
	mix(&hash, transmute([]byte)str_get(frame, text_info.text))
	mix(&hash, transmute([]byte)str_get(frame, text_info.family))
	mix(&hash, transmute([]byte)str_get(frame, text_info.source))

	grid_info := grid_of(frame, node)
	own_grid := grid_info^
	own_grid.columns.first = 0
	own_grid.rows.first = 0
	own_grid.auto_rows.first = 0
	own_grid.auto_columns.first = 0
	own_grid.cell = {}
	own_grid.grid_first = 0
	own_grid.grid_columns = 0
	own_grid.grid_rows = 0
	own_grid.repeats = {}
	own_grid.dropped = {}
	mix(&hash, mem.ptr_to_bytes(&own_grid))

	if node.fill_kind == .Gradient {
		gradient := frame.fills[node.gradient]
		mix(&hash, mem.ptr_to_bytes(&gradient))
	}

	for k in 0 ..< int(node.layer_count) {
		layer := frame.fills[int(node.layer_first) + k]
		mix(&hash, mem.ptr_to_bytes(&layer))
	}

	for k in 0 ..< int(node.shadow_count) {
		shadow := frame.shadows[int(node.shadow_first) + k]
		mix(&hash, mem.ptr_to_bytes(&shadow))
	}

	for k in 0 ..< int(node.transform_count) {
		transform := frame.transforms[int(node.transform_first) + k]
		mix(&hash, mem.ptr_to_bytes(&transform))
	}

	for k in 0 ..< int(text_info.span_count) {
		span := frame.spans[int(text_info.span_first) + k]
		mix(&hash, mem.ptr_to_bytes(&span))
	}

	track_ranges := [4]Track_Range {
		grid_info.columns,
		grid_info.rows,
		grid_info.auto_rows,
		grid_info.auto_columns,
	}
	for track_range in track_ranges {
		for track in frame.tracks[track_range.first:][:track_range.count] {
			track := track
			mix(&hash, mem.ptr_to_bytes(&track))
		}
	}

	return hash
}

// A fading tint and ring on each changed node; asks for frames until they are gone.
draw_flashes :: proc() {
	if len(flashes) == 0 do return

	now := host_now()
	pixel_ratio := state.pixel_ratio
	kept := 0

	for flash in flashes {
		progress := (now - flash.start) / FLASH_MS
		if progress >= 1 do continue

		flashes[kept] = flash
		kept += 1

		ref := node_ref(flash.id) or_continue

		frame := &state.frames[ref.frame]
		node := &frame.nodes[ref.node]
		box, scale := node_overlay(frame, node)

		fade := f32(1 - progress * progress)
		instance := Instance {
			rect   = {box.x, box.y, box.w, box.h},
			radii  = node.radius * scale,
			clip   = NO_CLIP,
			color0 = with_alpha(PRESENCE_COLOR, 0.14 * fade),
			color1 = with_alpha(PRESENCE_COLOR, fade),
			params = {2 * pixel_ratio + 1, 2 * pixel_ratio, 0, 1},
			meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, u8(Stroke_Align.Center)},
		}
		batch_push(&state.batch, instance)
	}

	state.batch.space = DEVICE_SPACE
	resize(&flashes, kept)

	if kept == 0 do arena.reset(&flash_arena)

	state.more_frames = true
}
