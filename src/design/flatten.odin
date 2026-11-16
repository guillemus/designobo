package design

// Agents write HTML the way a web page needs it, with bare wrappers that only hold one element.
// A designer never draws those, and every one is another level to click through on the canvas,
// so written HTML loses each box that:
//   - was written bare: no data-name or label, and no style but inherited text styles. Any
//     layout, size, paint or spacing is intent the agent will build on, so it stays;
//   - holds exactly one child, which is not absolutely positioned;
//   - leaves its child's box where it is on both axes, without changing the child's own size or
//     alignment.
//
// The child takes the wrapper's place, with the wrapper's text styles under its own and the
// wrapper's id when it reused one being replaced. What is written is never merged into the box
// it is written into. Documents already saved are left as they are.

parser_flatten :: proc(p: ^Doc_Parser, parent: ^Box, nodes: [dynamic]Node) -> [dynamic]Node {
	for n, i in nodes {
		f, ok := n.(^Box)
		if !ok do continue
		f.children = parser_flatten(p, f, f.children)
		nodes[i] = unwrap(p, parent, f)
	}
	return nodes
}

// unwrap replaces w by its only child for as long as w is a bare wrapper that changes nothing
// drawn.
unwrap :: proc(p: ^Doc_Parser, parent, w: ^Box) -> Node {
	n: Node = w
	for {
		f, ok := n.(^Box)
		if !ok || !p.bare[f] do return n
		axes, wraps := wrapper_axes(parent, f)
		if !wraps || !keeps_child(f, axes) do return n
		n = lift(p, f, axes)
	}
}

// How a wrapper's only child relates to it on one axis.
Wrap_Axis :: enum {
	// The child spans the wrapper.
	Child_Fills,
	// The wrapper is exactly the child's size.
	Wrapper_Hugs,
	// The parent stretches the wrapper past the child, which sits at its start: lifted, the child
	// keeps its size with align-self: start.
	Child_At_Start,
}

// wrapper_axes reports whether w is a wrapper of its only child, and how on each axis.
wrapper_axes :: proc(parent, w: ^Box) -> ([2]Wrap_Axis, bool) {
	axes: [2]Wrap_Axis
	if len(w.children) != 1 || w.fill != nil || w.stroke != nil || len(w.shadows) > 0 || w.radius != {} || w.padding != {} || w.clip || w.absolute || w.opacity != nil || w.margin != {} || w.z != nil || w.isolate || len(w.transforms) > 0 {
		return axes, false
	}
	child := base_of(w.children[0])
	if child.absolute || child.margin != {} || child.z != nil || parent.layout == .Grid do return axes, false

	for axis in 0 ..< 2 {
		if fills_axis(w, child, axis) {
			axes[axis] = .Child_Fills
			continue
		}
		how, ok := hugs_axis(parent, w, child, axis)
		if !ok do return axes, false
		axes[axis] = how
	}
	return axes, true
}

// keeps_child: lifting the child leaves its own size and alignment as they are. A bare wrapper
// hugs, so a child that fills it would lose its fill.
keeps_child :: proc(w: ^Box, axes: [2]Wrap_Axis) -> bool {
	child := base_of(w.children[0])
	if child.align_self != nil do return false
	// An instance has no text styles of its own to take w's.
	if _, ok := w.children[0].(^Instance); ok && own_props(w.text_style) != {} do return false
	for axis in 0 ..< 2 {
		if axes[axis] == .Child_Fills && size_on(child, axis) != size_on(&w.base, axis) do return false
	}
	return true
}

// fills_axis: the child spans w's box on the axis, as w has no padding.
fills_axis :: proc(w: ^Box, child: ^Base, axis: int) -> bool {
	if has_limits(child, axis) do return false
	mode := size_on(child, axis).mode
	if mode == .Fill do return true
	return axis == cross_axis(w) && mode != .Fixed && mode != .Percent && align_of(w, child) == .Stretch
}

// hugs_axis: w takes the child's size on the axis, or its parent stretches it with the child at
// its start.
hugs_axis :: proc(parent, w: ^Box, child: ^Base, axis: int) -> (Wrap_Axis, bool) {
	size, inner := size_on(&w.base, axis), size_on(child, axis)
	// A percentage is of the parent, which lifting changes.
	if has_limits(&w.base, axis) || inner.mode == .Fill || inner.mode == .Percent || size.mode == .Percent do return {}, false
	if size.mode == .Fixed do return .Wrapper_Hugs, inner.mode == .Fixed && inner.px == size.px

	cross := axis == cross_axis(parent)
	stretched := size.mode == .Fill || align_of(parent, &w.base) == .Stretch
	switch {
	case !cross && size.mode == .Fill:
		// It grows along its parent, taking space its siblings would get.
		return {}, false
	case cross && stretched:
		return .Child_At_Start, at_start(w, child, axis)
	}
	return .Wrapper_Hugs, true
}

// at_start: w places its only child at its start on the axis.
at_start :: proc(w: ^Box, child: ^Base, axis: int) -> bool {
	if axis != cross_axis(w) do return w.justify == .Start || w.justify == .Space_Between
	a := align_of(w, child)
	// A lone baseline-aligned item sits at the cross start.
	mode := size_on(child, axis).mode
	return a == .Start || a == .Baseline || a == .Stretch && mode != .Hug && mode != .Fill
}

// lift puts w's only child where w is.
lift :: proc(p: ^Doc_Parser, w: ^Box, axes: [2]Wrap_Axis) -> Node {
	child := w.children[0]
	b := base_of(child)
	if axes[0] == .Child_At_Start || axes[1] == .Child_At_Start do b.align_self = Align.Start
	if p.used[w.id] && !p.used[b.id] do b.id = w.id

	// The var() references of w's text styles go along with the values they resolved to.
	declared: Text_Props
	switch c in child {
	case ^Box:
		declared = own_props(c.text_style)
		c.text_style = merge_text_style(w.text_style, c.text_style)
	case ^Text:
		declared = c.own
		// What w declared reached the text by inheritance; it now has to be the text's own to
		// stay when its new parent's styles change.
		c.own |= own_props(w.text_style)
	case ^SVG:
		if c.own_color do declared = {.Color}
		c.own_color = c.own_color || w.text_style.color != nil
	case ^Rect, ^Image, ^Instance:
		declared = ~Text_Props{}
	}
	for prop, value in w.vars {
		bit := css_text_prop(prop)
		if _, has := b.vars[prop]; has || bit == {} || declared & bit != {} do continue
		if b.vars == nil do b.vars = make(map[string]string)
		b.vars[prop] = value
	}
	return child
}

// css_text_prop is the text style property a CSS longhand sets, if any.
css_text_prop :: proc(prop: string) -> Text_Props {
	switch prop {
	case "color":
		return {.Color}
	case "font-family":
		return {.Font_Family}
	case "font-size":
		return {.Font_Size}
	case "font-weight":
		return {.Font_Weight}
	case "font-style":
		return {.Italic}
	case "line-height":
		return {.Line_Height}
	case "letter-spacing":
		return {.Letter_Spacing}
	case "text-align":
		return {.Text_Align}
	case "text-decoration", "text-decoration-line", "text-decoration-style", "text-decoration-color", "text-decoration-thickness":
		return {.Decoration}
	case "text-transform":
		return {.Transform}
	case "font-variant-numeric", "font-feature-settings":
		return {.Font_Features}
	}
	return {}
}

cross_axis :: proc(f: ^Box) -> int {
	if f.layout == .Row do return 1
	return 0
}

align_of :: proc(parent: ^Box, child: ^Base) -> Align {
	return get2(child.align_self, parent.align)
}

size_on :: proc(b: ^Base, axis: int) -> Size {
	if axis == 0 do return b.w
	return b.h
}

has_limits :: proc(b: ^Base, axis: int) -> bool {
	if axis == 0 do return b.min_w != nil || b.max_w != nil
	return b.min_h != nil || b.max_h != nil
}

// merge_text_style is inner over outer, as CSS inheritance would resolve them.
merge_text_style :: proc(outer, inner: Text_Style) -> Text_Style {
	return Text_Style {
		color = inner.color if inner.color != nil else outer.color,
		font_family = inner.font_family if inner.font_family != nil else outer.font_family,
		font_size = inner.font_size if inner.font_size != nil else outer.font_size,
		font_weight = inner.font_weight if inner.font_weight != nil else outer.font_weight,
		italic = inner.italic if inner.italic != nil else outer.italic,
		line_height = inner.line_height if inner.line_height != nil else outer.line_height,
		letter_spacing = inner.letter_spacing if inner.letter_spacing != nil else outer.letter_spacing,
		text_align = inner.text_align if inner.text_align != nil else outer.text_align,
		decoration = inner.decoration if inner.decoration != nil else outer.decoration,
		text_transform = inner.text_transform if inner.text_transform != nil else outer.text_transform,
		font_features = inner.font_features if inner.font_features != nil else outer.font_features,
	}
}
