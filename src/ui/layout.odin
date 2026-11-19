package ui

import "../platform"
import "core:math"
import "core:strings"

@(private)
INF :: f32(1e9)

@(private)
pad_l :: #force_inline proc(p: Pad) -> f32 {return p.x + p.left}
@(private)
pad_r :: #force_inline proc(p: Pad) -> f32 {return p.x + p.right}
@(private)
pad_t :: #force_inline proc(p: Pad) -> f32 {return p.y + p.top}
@(private)
pad_b :: #force_inline proc(p: Pad) -> f32 {return p.y + p.bottom}

@(private)
size_axis :: proc(s: Size, v, mn: f32) -> (f32, f32) {
	hi := s.max > 0 ? s.max : INF
	switch s.kind {
	case .Fixed:
		return s.value, s.value
	case .Percent:
		return 0, 0
	case .Fit, .Grow:
		return clamp(v, s.min, hi), clamp(mn, s.min, hi)
	}
	return v, mn
}

@(private)
floating :: #force_inline proc(n: ^Node) -> bool {
	return n.e.float.to != .None
}

@(private)
fit_box :: proc(i: i32) {
	n := &frame.nodes[i]
	is_row := n.e.dir == .Row
	cw, ch, mw, mh: f32
	k: i32
	for c := n.first; c >= 0; c = frame.nodes[c].next {
		ch_ := &frame.nodes[c]
		if floating(ch_) do continue
		if is_row {
			cw += ch_.w
			mw = n.e.wrap ? max(mw, ch_.min_w) : mw + ch_.min_w
			ch = max(ch, ch_.h)
			mh = max(mh, ch_.min_h)
		} else {
			ch += ch_.h
			mh += ch_.min_h
			cw = max(cw, ch_.w)
			mw = max(mw, ch_.min_w)
		}
		k += 1
	}
	gaps := f32(max(k - 1, 0)) * n.e.gap
	if is_row {
		cw += gaps
		if !n.e.wrap do mw += gaps
	} else {
		ch += gaps
		mh += gaps
	}
	n.count = k
	px := pad_l(n.e.padding) + pad_r(n.e.padding)
	py := pad_t(n.e.padding) + pad_b(n.e.padding)
	n.w = cw + px
	n.h = ch + py
	n.min_w = mw + px
	n.min_h = (n.e.scroll ? 0 : mh) + py
	n.w, n.min_w = size_axis(n.e.width, n.w, n.min_w)
	n.h, n.min_h = size_axis(n.e.height, n.h, n.min_h)
}

@(private)
dim :: #force_inline proc(n: ^Node, axis: int) -> ^f32 {
	return axis == 0 ? &n.w : &n.h
}

@(private)
min_dim :: #force_inline proc(n: ^Node, axis: int) -> f32 {
	return axis == 0 ? n.min_w : n.min_h
}

@(private)
sizing :: #force_inline proc(n: ^Node, axis: int) -> Size {
	return axis == 0 ? n.e.width : n.e.height
}

@(private)
size_children :: proc(p: i32, axis: int) {
	P := &frame.nodes[p]
	if P.kind != .Box || P.first < 0 do return
	is_row := P.e.dir == .Row
	main := (axis == 0) == is_row
	pad := axis == 0 ? pad_l(P.e.padding) + pad_r(P.e.padding) : pad_t(P.e.padding) + pad_b(P.e.padding)
	inner := dim(P, axis)^ - pad
	noshrink := axis == 1 && P.e.scroll

	if P.e.wrap && is_row && axis == 0 {
		for c := P.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			if floating(C) do continue
			s := C.e.width
			if s.kind == .Percent do C.w = inner * s.value
			C.w = max(min(C.w, inner), C.min_w if s.kind == .Fixed else s.min)
		}
		return
	}

	if !main {
		for c := P.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			if floating(C) do continue
			s := sizing(C, axis)
			d := dim(C, axis)
			if s.kind == .Percent do d^ = inner * s.value
			hi := inner
			if noshrink do hi = max(hi, d^)
			if s.kind == .Grow do d^ = min(hi, s.max > 0 ? s.max : INF)
			d^ = max(s.min, min(d^, hi))
		}
		return
	}

	gaps := f32(max(P.count - 1, 0)) * P.e.gap
	content := gaps
	for c := P.first; c >= 0; c = frame.nodes[c].next {
		C := &frame.nodes[c]
		if floating(C) do continue
		s := sizing(C, axis)
		if s.kind == .Percent do dim(C, axis)^ = (inner - gaps) * s.value
		content += dim(C, axis)^
	}
	remaining := inner - content

	if remaining < -0.01 && !noshrink {
		list := make([dynamic]i32, 0, P.count, context.temp_allocator)
		for c := P.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			k := sizing(C, axis).kind
			if floating(C) || k == .Fixed || k == .Percent do continue
			if dim(C, axis)^ > min_dim(C, axis) + 0.01 do append(&list, c)
		}
		for remaining < -0.01 && len(list) > 0 {
			largest, second: f32
			add := remaining
			for c in list {
				s := dim(&frame.nodes[c], axis)^
				if abs(s - largest) < 0.01 do continue
				if s > largest {
					second = largest
					largest = s
				}
				if s < largest {
					second = max(second, s)
					add = second - largest
				}
			}
			n := 0
			for c in list do if abs(dim(&frame.nodes[c], axis)^ - largest) < 0.01 do n += 1
			add = max(add, remaining / f32(n))
			for j := len(list) - 1; j >= 0; j -= 1 {
				C := &frame.nodes[list[j]]
				d := dim(C, axis)
				if abs(d^ - largest) >= 0.01 do continue
				prev := d^
				d^ += add
				if d^ <= min_dim(C, axis) {
					d^ = min_dim(C, axis)
					unordered_remove(&list, j)
				}
				remaining -= d^ - prev
			}
		}
	} else if remaining > 0.01 {
		list := make([dynamic]i32, 0, P.count, context.temp_allocator)
		for c := P.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			if floating(C) || sizing(C, axis).kind != .Grow do continue
			append(&list, c)
		}
		for remaining > 0.01 && len(list) > 0 {
			smallest, second := INF, INF
			add := remaining
			for c in list {
				s := dim(&frame.nodes[c], axis)^
				if abs(s - smallest) < 0.01 do continue
				if s < smallest {
					second = smallest
					smallest = s
				}
				if s > smallest {
					second = min(second, s)
					add = second - smallest
				}
			}
			n := 0
			for c in list do if abs(dim(&frame.nodes[c], axis)^ - smallest) < 0.01 do n += 1
			add = min(add, remaining / f32(n))
			for j := len(list) - 1; j >= 0; j -= 1 {
				C := &frame.nodes[list[j]]
				d := dim(C, axis)
				if abs(d^ - smallest) >= 0.01 do continue
				prev := d^
				hi := sizing(C, axis).max
				d^ += add
				if hi > 0 && d^ >= hi {
					d^ = hi
					unordered_remove(&list, j)
				}
				remaining -= d^ - prev
			}
		}
	}
}

@(private)
size_pass :: proc(i: i32, axis: int) {
	size_children(i, axis)
	for c := frame.nodes[i].first; c >= 0; c = frame.nodes[c].next {
		if !floating(&frame.nodes[c]) do size_pass(c, axis)
	}
}

@(private)
wrap_lines_of :: proc(i: i32) -> (h: f32) {
	n := &frame.nodes[i]
	inner := n.w - pad_l(n.e.padding) - pad_r(n.e.padding)
	x, lh: f32
	lines := 0
	for c := n.first; c >= 0; c = frame.nodes[c].next {
		C := &frame.nodes[c]
		if floating(C) do continue
		if x > 0 && x + C.w > inner + 0.01 {
			h += lh + n.e.line_gap
			x, lh = 0, 0
		}
		if lines == 0 do lines = 1
		x += C.w + n.e.gap
		lh = max(lh, C.h)
	}
	return h + lh
}

@(private)
heights :: proc(i: i32) {
	n := &frame.nodes[i]
	if n.kind == .Text {
		text_wrap(n)
		n.h, n.min_h = size_axis(n.e.height, n.h, n.h)
		return
	}
	if n.kind != .Box || n.first < 0 do return
	for c := n.first; c >= 0; c = frame.nodes[c].next {
		if !floating(&frame.nodes[c]) do heights(c)
	}
	n = &frame.nodes[i]
	ch, mh: f32
	if n.e.wrap && n.e.dir == .Row {
		ch = wrap_lines_of(i)
		mh = ch
	} else {
		k := 0
		for c := n.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			if floating(C) do continue
			if n.e.dir == .Row {
				ch = max(ch, C.h)
				mh = max(mh, C.min_h)
			} else {
				ch += C.h
				mh += C.min_h
			}
			k += 1
		}
		if n.e.dir == .Column {
			ch += f32(max(k - 1, 0)) * n.e.gap
			mh += f32(max(k - 1, 0)) * n.e.gap
		}
	}
	py := pad_t(n.e.padding) + pad_b(n.e.padding)
	n.content_h = ch + py
	if n.e.scroll do mh = 0
	n.h, n.min_h = size_axis(n.e.height, ch + py, mh + py)
}

@(private)
anchor_at :: proc(a: Rect, k: Anchor) -> [2]f32 {
	fx, fy: f32
	switch k {
	case .Top_Left:
	case .Top:
		fx = 0.5
	case .Top_Right:
		fx = 1
	case .Left:
		fy = 0.5
	case .Center:
		fx, fy = 0.5, 0.5
	case .Right:
		fx, fy = 1, 0.5
	case .Bottom_Left:
		fy = 1
	case .Bottom:
		fx, fy = 0.5, 1
	case .Bottom_Right:
		fx, fy = 1, 1
	}
	return {a.x + a.w * fx, a.y + a.h * fy}
}

@(private)
window :: #force_inline proc() -> Rect {
	return {0, 0, plat.w, plat.h}
}

@(private)
root_size :: proc(i: i32, avail: Rect) {
	n := &frame.nodes[i]
	if n.e.width.kind == .Grow do n.w = clamp(avail.w, n.e.width.min, n.e.width.max > 0 ? n.e.width.max : INF)
	if n.e.width.kind == .Percent do n.w = avail.w * n.e.width.value
	if n.e.height.kind == .Grow do n.h = clamp(avail.h, n.e.height.min, n.e.height.max > 0 ? n.e.height.max : INF)
	if n.e.height.kind == .Percent do n.h = avail.h * n.e.height.value
	if n.kind == .Text && n.w > avail.w && n.e.width.kind != .Fixed do n.w = max(avail.w, n.min_w)
}

@(private)
layout_tree :: proc(i: i32, avail: Rect) {
	root_size(i, avail)
	size_pass(i, 0)
	heights(i)
	if frame.nodes[i].e.height.kind == .Grow || frame.nodes[i].e.height.kind == .Percent do root_size(i, avail)
	size_pass(i, 1)
}

@(private)
process_root :: proc(i: i32) {
	n := &frame.nodes[i]
	win := window()
	lo := 0
	if floating(n) {
		layout_tree(i, win)
		place_float(i)
	} else {
		layout_tree(i, win)
		place(i, n.x + n.e.offset.x, n.y + n.e.offset.y)
	}

	for k := lo; k < len(frame.floats); k += 1 {
		f := frame.floats[k]
		layout_tree(f, win)
		place_float(f)
	}

	queue_draw(i)
	for k := lo; k < len(frame.floats); k += 1 do queue_draw(frame.floats[k])
	clear(&frame.floats)
}

@(private)
queue_draw :: proc(i: i32) {
	n := &frame.nodes[i]
	if floating(n) && n.e.float.z > 0 {
		append(&frame.deferred, Deferred{i, n.e.float.z})
		return
	}
	clip := NO_CLIP
	if floating(n) && n.e.float.clip && n.parent >= 0 do clip = clip_of(n.parent)
	draw_tree(i, clip, -1)
}

@(private)
clip_of :: proc(i: i32) -> Rect {
	c := NO_CLIP
	for p := i; p >= 0; p = frame.nodes[p].parent {
		P := &frame.nodes[p]
		if P.e.clip || P.e.scroll do c = intersect(c, {P.x, P.y, P.w, P.h})
		if floating(P) do break
	}
	return c
}

@(private)
place_float :: proc(i: i32) {
	n := &frame.nodes[i]
	fl := n.e.float
	target := window()
	switch fl.to {
	case .None, .Window:
	case .Rect:
		target = fl.rect
	case .Parent:
		if n.parent >= 0 {
			P := &frame.nodes[n.parent]
			target = {P.x, P.y, P.w, P.h}
		}
	case .Element:
		if a, ok := rect_of(fl.id); ok do target = a
	}
	at := anchor_at(target, fl.on)
	self := anchor_at({0, 0, n.w, n.h}, fl.self)
	x := at.x - self.x + fl.offset.x
	y := at.y - self.y + fl.offset.y
	if fl.clamp {
		x = clamp(x, 8, max(plat.w - n.w - 8, 8))
		y = clamp(y, 8, max(plat.h - n.h - 8, 8))
	}
	place(i, x + n.e.offset.x, y + n.e.offset.y)
}

@(private)
place :: proc(i: i32, x, y: f32) {
	n := &frame.nodes[i]
	n.x, n.y = x, y
	frame.rects[n.id] = {x, y, n.w, n.h}
	if n.kind != .Box || n.first < 0 do return

	cx := x + pad_l(n.e.padding)
	cy := y + pad_t(n.e.padding)
	iw := n.w - pad_l(n.e.padding) - pad_r(n.e.padding)
	ih := n.h - pad_t(n.e.padding) - pad_b(n.e.padding)
	sy: f32
	if n.e.scroll {
		s := scroll_state(n.id)
		s.content = n.content_h
		s.view = {x, y, n.w, n.h}
		top := max(s.content - n.h, 0)
		s.y = clamp(s.y, 0, top)
		s.to = clamp(s.to, 0, top)
		d := dpr()
		sy = math.round(s.y * d) / d
	}

	if n.e.wrap && n.e.dir == .Row {
		lx, ly, lh: f32
		start := n.first
		for start >= 0 {
			for start >= 0 && floating(&frame.nodes[start]) do start = frame.nodes[start].next
			if start < 0 do break
			lw: f32
			lh = 0
			end := start
			k := 0
			for c := start; c >= 0; c = frame.nodes[c].next {
				C := &frame.nodes[c]
				if floating(C) do continue
				if k > 0 && lw + n.e.gap + C.w > iw + 0.01 do break
				lw += (k > 0 ? n.e.gap : 0) + C.w
				lh = max(lh, C.h)
				k += 1
				end = frame.nodes[c].next
			}
			extra := max(iw - lw, 0)
			lx = 0
			switch n.e.justify {
			case .Start, .Between:
			case .Center:
				lx = extra / 2
			case .End:
				lx = extra
			}
			for c := start; c != end; c = frame.nodes[c].next {
				C := &frame.nodes[c]
				if floating(C) do continue
				off: f32
				switch n.e.align {
				case .Start:
				case .Center:
					off = (lh - C.h) / 2
				case .End:
					off = lh - C.h
				}
				place(c, cx + lx + C.e.offset.x, cy + ly + off - sy + C.e.offset.y)
				lx += C.w + n.e.gap
			}
			ly += lh + n.e.line_gap
			start = end
		}
		return
	}

	is_row := n.e.dir == .Row
	content := f32(max(n.count - 1, 0)) * n.e.gap
	for c := n.first; c >= 0; c = frame.nodes[c].next {
		C := &frame.nodes[c]
		if !floating(C) do content += is_row ? C.w : C.h
	}
	extra := max((is_row ? iw : ih) - content, 0)
	gap := n.e.gap
	pos: f32
	switch n.e.justify {
	case .Start:
	case .Center:
		pos = extra / 2
	case .End:
		pos = extra
	case .Between:
		if n.count > 1 do gap += extra / f32(n.count - 1)
	}

	for c := n.first; c >= 0; c = frame.nodes[c].next {
		C := &frame.nodes[c]
		if floating(C) do continue
		cross := is_row ? ih - C.h : iw - C.w
		off: f32
		switch n.e.align {
		case .Start:
		case .Center:
			off = cross / 2
		case .End:
			off = cross
		}
		if is_row {
			place(c, cx + pos + C.e.offset.x, cy + off - sy + C.e.offset.y)
			pos += C.w + gap
		} else {
			place(c, cx + off + C.e.offset.x, cy + pos - sy + C.e.offset.y)
			pos += C.h + gap
		}
	}
}

@(private)
style_of :: proc(n: ^Node) -> Surface_Style {
	s := surface_style(n.e.surface)
	if n.e.fill.a > 0 do s.fill = n.e.fill
	if n.e.line.a > 0 do s.line = n.e.line
	if n.e.radius > 0 do s.radius = n.e.radius
	if n.e.shadow.color.a > 0 do s.shadow = n.e.shadow
	return s
}

@(private)
draw_tree :: proc(i: i32, clip: Rect, hp: i32) {
	n := &frame.nodes[i]
	a := Rect{n.x, n.y, n.w, n.h}
	vis := intersect(a, clip)
	st := style_of(n)

	if !n.e.passive {
		if st.fill.a > 0 || st.line.a > 0 || n.e.block do n.flags += {.Capture}
		if n.e.scroll do n.flags += {.Scroll, .Capture}
		if floating(n) do n.flags += {.Float}
	}

	hit := hp
	if !n.e.passive && (n.flags != {} || n.e.cursor != .Default) {
		hit = i32(len(frame.hits))
		append(&frame.hits, Hit{n.id, hp, vis, n.flags, n.e.cursor})
	}
	if n.e.role != "" && vis.w >= 1 && vis.h >= 1 {
		append(
			&frame.targets,
			Target{n.id, vis, n.e.role, strings.clone(n.e.label, platform.swap_alloc(&frame.labels)), len(frame.hits)},
		)
	}
	if n.e.drag_window {
		for &d in plat.drag {
			if d.w == 0 {
				d = a
				break
			}
		}
	}

	if vis.w <= 0 || vis.h <= 0 {
		if n.kind != .Box || n.e.clip || n.e.scroll do return
	}

	paint_clip = clip
	if st.shadow.color.a > 0 do paint_shadow(a, st.shadow, st.radius)
	if st.fill.a > 0 do paint_rect(a, st.fill, st.radius)
	if n.e.bg != nil {
		n.e.bg(a, n.e.bg_data)
		n = &frame.nodes[i]
		paint_clip = clip
	}

	switch n.kind {
	case .Box:
	case .Text:
		text_draw(n)
		if .Selectable in n.flags do text_info(n)
	case .Icon:
		paint_icon(n.icon, a, n.color)
	case .Custom:
		if n.draw != nil do n.draw(a, n.data)
	}

	if n.first >= 0 {
		cc := clip
		if n.e.clip || n.e.scroll do cc = intersect(clip, a)
		for c := n.first; c >= 0; c = frame.nodes[c].next {
			if !floating(&frame.nodes[c]) do draw_tree(c, cc, hit)
		}
		n = &frame.nodes[i]
	}

	paint_clip = clip
	if st.line.a > 0 {
		lw := n.e.line_w > 0 ? n.e.line_w : 1
		if n.e.edges == {} {
			if n.e.dashed do paint_dashed(a, st.line, st.radius, lw)
			else do paint_stroke(a, st.line, st.radius, lw)
		} else {
			px := 1 / dpr()
			if .Top in n.e.edges do paint_rect({a.x, a.y, a.w, px}, st.line)
			if .Bottom in n.e.edges do paint_rect({a.x, a.y + a.h - px, a.w, px}, st.line)
			if .Left in n.e.edges do paint_rect({a.x, a.y, px, a.h}, st.line)
			if .Right in n.e.edges do paint_rect({a.x + a.w - px, a.y, px, a.h}, st.line)
		}
	}

	if n.e.dividers.a > 0 && n.first >= 0 {
		cc := clip
		if n.e.clip || n.e.scroll do cc = intersect(clip, a)
		paint_clip = cc
		prev: ^Node
		for c := n.first; c >= 0; c = frame.nodes[c].next {
			C := &frame.nodes[c]
			if floating(C) do continue
			if prev != nil {
				if n.e.dir == .Row {
					x := (prev.x + prev.w + C.x) / 2
					paint_vline(x, a.y, a.y + a.h, n.e.dividers)
				} else {
					y := (prev.y + prev.h + C.y) / 2
					paint_hline(a.x, a.x + a.w, y, n.e.dividers)
				}
			}
			prev = C
		}
		paint_clip = clip
	}

	if n.e.scroll do scroll_bar_draw(n.id, a)
}
