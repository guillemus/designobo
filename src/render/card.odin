package renderer

import "core:mem"

Card_Geometry :: struct {
	box, bounds: Rect,
	fill:        Color,
	tint:        Color,
	solid:       bool,
	kids:        bool,
}

card_geometry_ok :: proc(geometry: Card_Geometry) -> bool {
	return geometry.bounds.w > 0 && geometry.bounds.h > 0
}

card_from_view :: proc(head: []u8) -> (Card_Geometry, bool) {
	if len(head) < VIEW_HEAD {
		return {}, false
	}

	header: View_Header
	root_node: Node
	mem.copy(&header, raw_data(head), size_of(header))
	if header.magic != VIEW_MAGIC || header.nodes == 0 {
		return {}, false
	}

	mem.copy(&root_node, &head[size_of(header)], size_of(root_node))

	is_solid := root_node.fill_kind == .Solid
	fill: Color
	if is_solid {
		fill = root_node.fill
	}
	if is_solid && header.nodes > 1 && len(head) >= VIEW_CARD {
		first_child: Node
		mem.copy(&first_child, &head[VIEW_HEAD], size_of(first_child))
		if covers(&root_node, &first_child) {
			fill = first_child.fill
		}
	}

	geometry := Card_Geometry {
		box    = root_node.box,
		bounds = root_node.bounds,
		fill   = fill,
		solid  = is_solid,
		kids   = header.nodes > 1,
	}
	return geometry, card_geometry_ok(geometry)
}

card_from_html :: proc(w, h: f32, fill: Color) -> Card_Geometry {
	geometry := Card_Geometry {
		box    = {0, 0, w, h},
		bounds = {0, 0, w, h},
		fill   = fill,
		solid  = true,
		kids   = true,
	}
	return geometry
}

card_of_frame :: proc(frame_idx: int) -> (Card_Geometry, u64, bool) {
	if frame_idx < 0 || frame_idx >= len(state.frames) {
		return {}, 0, false
	}

	frame := &state.frames[frame_idx]
	if len(frame.nodes) == 0 || frame.dirty {
		return {}, 0, false
	}

	root_node := &frame.nodes[0]

	is_solid := root_node.fill_kind == .Solid
	fill: Color
	if is_solid {
		fill = shown_fill(frame)
	}

	has_kids := len(frame.nodes) > 1
	if frame.stub {
		has_kids = frame.stub_kids
	}

	geometry := Card_Geometry {
		box    = root_node.box,
		bounds = root_node.bounds,
		fill   = fill,
		solid  = is_solid,
		kids   = has_kids,
	}
	if tint_known(frame) {
		geometry.tint = frame.tint
	}
	return geometry, frame.version, card_geometry_ok(geometry)
}

card_bytes :: proc(geometry: Card_Geometry, allocator := context.allocator) -> []u8 {
	geometry := geometry
	out := make([]u8, size_of(Card_Geometry), allocator)
	mem.copy(raw_data(out), &geometry, size_of(Card_Geometry))
	return out
}

card_read :: proc(bytes: []u8) -> (Card_Geometry, bool) {
	if len(bytes) != size_of(Card_Geometry) {
		return {}, false
	}

	geometry: Card_Geometry
	mem.copy(&geometry, raw_data(bytes), size_of(Card_Geometry))
	return geometry, card_geometry_ok(geometry)
}

put_card_geometry :: proc(geometry: Card_Geometry, root: Frame_Root) -> bool {
	stub_node: Node
	stub_node.box = geometry.box
	stub_node.bounds = geometry.bounds
	stub_node.fill = geometry.fill
	stub_node.fill_kind = .None
	if geometry.solid {
		stub_node.fill_kind = .Solid
	}

	if !put_stub(stub_node, geometry.kids, root) {
		return false
	}

	if geometry.tint.a > 0 {
		frame := &state.frames[frame_slot(root.id)]
		frame.tint = geometry.tint
		frame.tint_version = frame.version
	}

	return true
}
