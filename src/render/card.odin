package renderer

import "core:mem"

Card_Geo :: struct {
	box, bounds: Rect,
	fill:        Color,
	solid:       bool,
	kids:        bool,
}

card_geo_ok :: proc(g: Card_Geo) -> bool {
	return g.bounds.w > 0 && g.bounds.h > 0
}

card_from_view :: proc(head: []u8) -> (Card_Geo, bool) {
	if len(head) < VIEW_HEAD do return {}, false
	h: View_Header
	n: Node
	mem.copy(&h, raw_data(head), size_of(h))
	if h.magic != VIEW_MAGIC || h.nodes == 0 do return {}, false
	mem.copy(&n, &head[size_of(h)], size_of(n))
	g := Card_Geo {
		box    = n.box,
		bounds = n.bounds,
		fill   = n.fill_kind == .Solid ? n.fill : {},
		solid  = n.fill_kind == .Solid,
		kids   = h.nodes > 1,
	}
	return g, card_geo_ok(g)
}

card_from_html :: proc(w, h: f32, fill: Color) -> Card_Geo {
	return {box = {0, 0, w, h}, bounds = {0, 0, w, h}, fill = fill, solid = true, kids = true}
}

card_of_frame :: proc(i: int) -> (g: Card_Geo, version: u64, ok: bool) {
	if i < 0 || i >= len(st.frames) do return
	fr := &st.frames[i]
	if len(fr.nodes) == 0 || fr.dirty do return
	n := &fr.nodes[0]
	g = {
		box    = n.box,
		bounds = n.bounds,
		fill   = n.fill_kind == .Solid ? n.fill : {},
		solid  = n.fill_kind == .Solid,
		kids   = fr.stub ? fr.stub_kids : len(fr.nodes) > 1,
	}
	return g, fr.version, card_geo_ok(g)
}

card_bytes :: proc(g: Card_Geo, allocator := context.allocator) -> []u8 {
	g := g
	out := make([]u8, size_of(Card_Geo), allocator)
	mem.copy(raw_data(out), &g, size_of(Card_Geo))
	return out
}

card_read :: proc(b: []u8) -> (Card_Geo, bool) {
	if len(b) != size_of(Card_Geo) do return {}, false
	g: Card_Geo
	mem.copy(&g, raw_data(b), size_of(Card_Geo))
	return g, card_geo_ok(g)
}

put_card_geo :: proc(g: Card_Geo, root: Frame_Root) -> bool {
	n: Node
	n.box = g.box
	n.bounds = g.bounds
	n.fill = g.fill
	n.fill_kind = g.solid ? .Solid : .None
	return put_stub(n, g.kids, root)
}
