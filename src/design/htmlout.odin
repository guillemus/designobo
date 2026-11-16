#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"

// get_html serialises a node and its subtree to the HTML subset agents write, with node ids as
// id and layer names as data-name. Parsing it back in place yields the same nodes. Instances
// are written by their component's tag, <Button label="Save"/>, which needs lib.
get_html :: proc(doc: Document, node_id: string, lib: ^Library) -> (string, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return "", err
	w := Html_Writer {
		s   = strings.builder_make(),
		lib = lib,
		doc = doc,
	}
	writer_node(&w, found.node, tree_parent_ctx(t, found), 0, "")
	return strings.to_string(w.s), ""
}

Html_Writer :: struct {
	s:   strings.Builder,
	lib: ^Library,
	doc: Document,
}

// tag_of is the element a node kind is written as; parsing that element gives the same kind.
tag_of :: proc(n: Node) -> string {
	switch _ in n {
	case ^Box:
		return "div"
	case ^Rect:
		return "hr"
	case ^Text:
		return "p"
	case ^Image:
		return "img"
	case ^SVG:
		return "svg"
	case ^Instance:
		return "div"
	}
	panic("design: unknown node")
}

// writer_node writes n; extra are attributes its parent gives it, such as the slot it fills.
writer_node :: proc(w: ^Html_Writer, n: Node, ctx: Parent_Ctx, indent: int, extra: string) {
	s := &w.s
	b := base_of(n)
	pad := repeat("  ", indent)
	strings.write_string(s, pad)

	if inst, ok := n.(^Instance); ok {
		writer_instance(w, inst, ctx, indent, extra)
		return
	}

	attrs := concat(` id="`, escape_attr(b.id), `" data-name="`, escape_attr(b.name), `"`, extra, mark_attrs(n))
	decls := css_of(n, ctx)
	if box, is_box := n.(^Box); is_box && box == w.doc.root do decls = hug_decls(decls[:], w.doc)
	if style := style_attr(decls[:]); style != "" do attrs = concat(attrs, ` style="`, escape_attr(style), `"`)

	switch v in n {
	case ^Box:
		if len(v.children) == 0 {
			strings.write_string(s, concat("<div", attrs, "></div>\n"))
			return
		}
		strings.write_string(s, concat("<div", attrs, ">\n"))
		child_ctx := box_ctx(v, ctx)
		for child in v.children do writer_node(w, child, child_ctx, indent + 1, "")
		strings.write_string(s, concat(pad, "</div>\n"))
	case ^Rect:
		strings.write_string(s, concat("<hr", attrs, ">\n"))
	case ^Text:
		strings.write_string(s, concat("<p", attrs, ">", rich_text(v), "</p>\n"))
	case ^Image:
		strings.write_string(s, concat(`<img src="`, escape_attr(v.src), `"`, attrs, ">\n"))
	case ^SVG:
		markup, ok := cut_prefix(v.markup, "<svg")
		if !ok do markup = concat(">", v.markup, "</svg>")
		strings.write_string(s, concat("<svg", attrs, markup, "\n"))
	case ^Instance:
	}
}

// hug_decls writes fit-content for the root sizes a frame's instances hug on.
hug_decls :: proc(decls: []Decl, doc: Document) -> [dynamic]Decl {
	out := make([dynamic]Decl, len(decls))
	copy(out[:], decls)
	for &d in out {
		if d.prop == "width" && doc.hug_w || d.prop == "height" && doc.hug_h do d.value = "fit-content"
	}
	return out
}

// mark_attrs are the component marks of a layer.
mark_attrs :: proc(n: Node) -> string {
	b := base_of(n)
	s := strings.builder_make()
	if b.prop != "" do strings.write_string(&s, concat(` data-prop="`, escape_attr(b.prop), `"`, control_attrs(b.control)))
	if box, ok := n.(^Box); ok {
		if name, has := box.slot.?; has && name == "" {
			strings.write_string(&s, " data-slot")
		} else if has {
			strings.write_string(&s, concat(` data-slot="`, escape_attr(name), `"`))
		}
	}
	if b.hidden do strings.write_string(&s, " hidden")
	if b.to != "" do strings.write_string(&s, concat(` data-to="`, escape_attr(b.to), `"`))
	return strings.to_string(s)
}

// writer_instance writes an instance compactly: its component's tag, state, props and slot
// content. Overrides of layers are kept by its id when the HTML is written back; those that
// set nested instances are its set attribute.
writer_instance :: proc(w: ^Html_Writer, inst: ^Instance, ctx: Parent_Ctx, indent: int, extra: string) {
	s := &w.s
	tag, of, named := "Component", root_id(inst.component), false
	if c, ok := lookup(w.lib, inst.component); ok {
		tag, named = component_tag(c.name), inst.name == c.name
		if len(lib_named(w.lib, component_key(c.name))) == 1 do of = ""
	}

	attrs := strings.builder_make()
	strings.write_string(&attrs, concat(` id="`, escape_attr(inst.id), `"`))
	if !named do strings.write_string(&attrs, concat(` data-name="`, escape_attr(inst.name), `"`))
	strings.write_string(&attrs, extra)
	if of != "" do strings.write_string(&attrs, concat(` of="`, of, `"`))
	for pick in fields(inst.state) {
		axis, value := state_axis(pick)
		strings.write_string(&attrs, concat(" ", axis, `="`, escape_attr(value), `"`))
	}
	for key in sorted_keys(inst.props) do strings.write_string(&attrs, concat(" ", key, `="`, escape_attr(inst.props[key]), `"`))
	if set := settings_attr(inst, w.lib); set != "" do strings.write_string(&attrs, concat(` set="`, escape_attr(set), `"`))
	strings.write_string(&attrs, mark_attrs(inst))
	if style := style_attr(css_of(inst, ctx)[:]); style != "" do strings.write_string(&attrs, concat(` style="`, escape_attr(style), `"`))

	Content :: struct {
		node: Node,
		ctx:  Parent_Ctx,
		slot: string,
	}
	content: [dynamic]Content
	for child in inst.children {
		holder, ok := child.(^Box)
		if !ok do continue
		name := holder.slot.? or_else ""
		slot := ""
		if name != "" do slot = concat(` slot="`, escape_attr(slot_attr(inst, name, w.lib)), `"`)
		holder_ctx := box_ctx(holder, ctx)
		for c in holder.children do append(&content, Content{c, holder_ctx, slot})
	}
	if len(content) == 0 {
		strings.write_string(s, concat("<", tag, strings.to_string(attrs), "/>\n"))
		return
	}
	strings.write_string(s, concat("<", tag, strings.to_string(attrs), ">\n"))
	for c in content do writer_node(w, c.node, c.ctx, indent + 1, c.slot)
	strings.write_string(s, concat(repeat("  ", indent), "</", tag, ">\n"))
}

// rich_text is a text's content as inline HTML.
rich_text :: proc(t: ^Text) -> string {
	if len(t.spans) == 0 do return escape_text(t.text)

	s := strings.builder_make()
	for span in t.spans {
		decls: [dynamic]Decl
		if v, ok := span.font_family.?; ok do append(&decls, Decl{"font-family", quote_family(v)})
		if v, ok := span.font_weight.?; ok do append(&decls, Decl{"font-weight", itoa(v)})
		if v, ok := span.italic.?; ok do append(&decls, Decl{"font-style", "italic" if v else "normal"})
		if v, ok := span.color.?; ok do append(&decls, Decl{"color", color_css(v)})
		if v, ok := span.decoration.?; ok do append(&decls, Decl{"text-decoration", decoration_css(v)})
		if v, ok := span.font_features.?; ok do for d in features_css(v, t.font_features) do append(&decls, d)
		if len(decls) == 0 {
			strings.write_string(&s, escape_text(span.text))
			continue
		}
		strings.write_string(&s, concat(`<span style="`, escape_attr(style_attr(decls[:])), `">`, escape_text(span.text), "</span>"))
	}
	return strings.to_string(s)
}

escape_attr :: proc(s: string) -> string {
	if !strings.contains_any(s, `&"`) do return s
	b := strings.builder_make()
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '"':
			strings.write_string(&b, "&quot;")
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

// escape_text is Go's html.EscapeString, with line breaks as <br>.
escape_text :: proc(text: string) -> string {
	b := strings.builder_make()
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '\'':
			strings.write_string(&b, "&#39;")
		case '<':
			strings.write_string(&b, "&lt;")
		case '>':
			strings.write_string(&b, "&gt;")
		case '"':
			strings.write_string(&b, "&#34;")
		case '\n':
			strings.write_string(&b, "<br>")
		case:
			strings.write_byte(&b, text[i])
		}
	}
	return strings.to_string(b)
}

style_attr :: proc(decls: []Decl) -> string {
	parts := make([]string, len(decls))
	for d, i in decls do parts[i] = concat(d.prop, ": ", d.value)
	return strings.join(parts, "; ")
}

// grow_of is a fill's weight against its siblings that fill.
grow_of :: proc(n: Node) -> f64 {
	if g := base_of(n).grow; g > 0 do return g
	return 1
}

// css_of is a node's inline style in the HTML subset, relative to its parent's context.
css_of :: proc(n: Node, ctx: Parent_Ctx) -> [dynamic]Decl {
	decls: [dynamic]Decl
	add :: proc(decls: ^[dynamic]Decl, prop, value: string) {append(decls, Decl{prop, value})}

	f, is_box := n.(^Box)
	switch {
	case is_box && f.layout == .Grid:
		add(&decls, "display", "grid")
	case is_box:
		add(&decls, "display", "flex")
		if f.layout != .Row do add(&decls, "flex-direction", "column")
		if f.wrap do add(&decls, "flex-wrap", "wrap")
	}
	for d in base_css(n, ctx) do append(&decls, d)

	switch v in n {
	case ^Box:
		if v.layout == .Grid {
			for d in grid_css(v) do append(&decls, d)
		} else if v.gap != 0 {
			add(&decls, "gap", px(v.gap))
		}
		border := inside_stroke(v.paint)
		padding: Sides
		for i in 0 ..< 4 do padding[i] = max(v.padding[i] - border[i], 0)
		if padding != {} do add(&decls, "padding", box_value(padding))
		switch {
		case v.align == .Stretch:
		case v.layout == .Grid:
			add(&decls, "align-items", grid_align_css(v.align))
		case:
			add(&decls, "align-items", align_css(v.align))
		}
		if v.justify != .Start do add(&decls, "justify-content", justify_css(v.justify))
		for d in paint_css(v.paint) do append(&decls, d)
		// Absolute children are placed against their box; in a browser that takes this.
		if !v.absolute {
			for c in v.children {
				if base_of(c).absolute {
					add(&decls, "position", "relative")
					break
				}
			}
		}
		layer, _ := split_state_id(v.id)
		root := layer == root_id_of(layer)
		switch {
		case v.clip && !root:
			add(&decls, "overflow", "hidden")
		case !v.clip && root:
			add(&decls, "overflow", "visible")
		}
		for d in text_style_css(v.text_style, ctx.inherit.typo.font_features) do append(&decls, d)
	case ^Rect:
		// An <hr> has browser margins and an inset border the rect does not.
		if v.margin == {} do add(&decls, "margin", "0")
		add(&decls, "border", "0")
		for d in paint_css(v.paint) do append(&decls, d)
	case ^Text:
		for d in typography_css(v.typography, v.own, ctx.inherit) do append(&decls, d)
		if v.transform != ctx.inherit.transform || .Transform in v.own do add(&decls, "text-transform", TRANSFORM_NAMES[v.transform])
		switch {
		case v.max_lines == 1:
			add(&decls, "white-space", "nowrap")
			add(&decls, "overflow", "hidden")
			add(&decls, "text-overflow", "ellipsis")
		case v.max_lines > 1:
			// Browsers clamp only a vertical -webkit-box.
			add(&decls, "display", "-webkit-box")
			add(&decls, "-webkit-box-orient", "vertical")
			add(&decls, "overflow", "hidden")
			add(&decls, "-webkit-line-clamp", itoa(v.max_lines))
		}
		if v.max_lines != 1 {
			if needs_pre_wrap(plain_text(v)) {
				add(&decls, "white-space", "pre-wrap")
			} else if v.no_wrap {
				add(&decls, "white-space", "nowrap")
			}
		}
	case ^Image:
		if v.fit != .Fill do add(&decls, "object-fit", FIT_NAMES[v.fit])
		if v.position != POSITION_CENTER do add(&decls, "object-position", position_css(v.position))
		for d in paint_css(v.paint) do append(&decls, d)
	case ^SVG:
		if v.color != ctx.inherit.typo.color || v.own_color do add(&decls, "color", color_css(v.color))
	case ^Instance:
		if v.sized_w && v.w.mode == .Hug do add(&decls, "width", "fit-content")
		if v.sized_h && v.h.mode == .Hug do add(&decls, "height", "fit-content")
		css := instance_root_css(v)
		for prop in sorted_keys(css) do if css[prop] != "" do add(&decls, prop, css[prop])
	}
	return with_vars(decls, base_of(n).vars)
}

// with_vars writes a node's var() references in place of the values they resolved to.
with_vars :: proc(decls: [dynamic]Decl, vars: map[string]string) -> [dynamic]Decl {
	if len(vars) == 0 do return decls
	kept: [dynamic]Decl
	for d in decls {
		longhands := expand({d}, discard_scope())
		all_bound := len(longhands) > 0
		for l in longhands do if l.prop not_in vars do all_bound = false
		if !all_bound do append(&kept, d)
	}

	done := make(map[string]bool)
	for short in ([]string{"padding", "margin", "border-color", "border-width", "border-style", "border-radius", "inset", "gap"}) {
		longhands := longhands_of(short)
		value, ok := vars[longhands[0]]
		for l in longhands {
			lv, has := vars[l]
			ok = ok && has && lv == value
		}
		if !ok do continue
		append(&kept, Decl{short, value})
		for l in longhands do done[l] = true
	}
	for prop in sorted_keys(vars) do if !done[prop] do append(&kept, Decl{prop, vars[prop]})
	return kept
}

root_id_of :: proc(id: string) -> string {
	file_id, _, err := parse_node_id(id)
	if err != "" do return ""
	return root_id(file_id)
}

needs_pre_wrap :: proc(text: string) -> bool {
	return has_prefix(text, " ") || has_suffix(text, " ") || contains(text, "  ") || contains(text, "\t") || contains(text, " \n") || contains(text, "\n ")
}

// base_css is placement and size.
base_css :: proc(n: Node, ctx: Parent_Ctx) -> [dynamic]Decl {
	b := base_of(n)
	decls: [dynamic]Decl
	add :: proc(decls: ^[dynamic]Decl, prop, value: string) {append(decls, Decl{prop, value})}

	if b.absolute {
		add(&decls, "position", "absolute")
		Offset :: struct {
			prop:   string,
			value:  Maybe(f64),
			border: f64,
		}
		for o in ([]Offset{{"left", b.x, ctx.border[3]}, {"top", b.y, ctx.border[0]}, {"right", b.right, ctx.border[1]}, {"bottom", b.bottom, ctx.border[2]}}) {
			if v, ok := o.value.?; ok do add(&decls, o.prop, px(v - o.border))
		}
	}

	main_is_w := ctx.layout != .Column
	in_flex := !b.absolute && ctx.layout != .None && ctx.layout != .Grid
	Side :: struct {
		prop: string,
		size: Size,
		main: bool,
	}
	for side in ([]Side{{"width", b.w, main_is_w}, {"height", b.h, !main_is_w}}) {
		switch side.size.mode {
		case .Fixed:
			add(&decls, side.prop, px(side.size.px))
		case .Fill:
			if side.main && in_flex {
				add(&decls, "flex", format_number(grow_of(n)))
			} else {
				add(&decls, side.prop, "100%")
			}
		case .Percent:
			add(&decls, side.prop, concat(format_number(side.size.percent), "%"))
		case .Hug:
		}
	}

	Limit :: struct {
		prop:  string,
		value: Maybe(f64),
	}
	for limit in ([]Limit{{"min-width", b.min_w}, {"max-width", b.max_w}, {"min-height", b.min_h}, {"max-height", b.max_h}}) {
		if v, ok := limit.value.?; ok do add(&decls, limit.prop, px(v))
	}

	if align, ok := b.align_self.?; ok {
		add(&decls, "align-self", grid_align_css(align) if ctx.layout == .Grid else align_css(align))
	}
	if opacity, ok := b.opacity.?; ok do add(&decls, "opacity", format_number(opacity))
	if b.margin != {} do add(&decls, "margin", margin_value(b.margin))
	if z, ok := b.z.?; ok do add(&decls, "z-index", itoa(z))
	// The frame's root is the page, a stacking context in the renderer: say so to browsers when
	// it matters, as it does under negative z-index children.
	if b.isolate || b.id == root_id_of(b.id) && under_content(n) do add(&decls, "isolation", "isolate")
	if len(b.transforms) > 0 do add(&decls, "transform", transform_css(b.transforms[:]))
	if origin, ok := b.origin.?; ok do add(&decls, "transform-origin", origin_css(origin))
	if ctx.layout == .Grid && !b.absolute {
		if v := grid_place_css(b.grid_column); v != "" do add(&decls, "grid-column", v)
		if v := grid_place_css(b.grid_row); v != "" do add(&decls, "grid-row", v)
		if align, ok := b.justify_self.?; ok do add(&decls, "justify-self", grid_align_css(align))
	}
	return decls
}

align_css :: proc(a: Align) -> string {
	switch a {
	case .Start:
		return "flex-start"
	case .Center:
		return "center"
	case .End:
		return "flex-end"
	case .Stretch:
		return "stretch"
	case .Baseline:
		return "baseline"
	}
	return "flex-start"
}

justify_css :: proc(j: Justify) -> string {
	#partial switch j {
	case .Start:
		return "flex-start"
	case .End:
		return "flex-end"
	}
	return JUSTIFY_NAMES[j]
}

// box_value writes 1 to 4 CSS box values, shortest first.
box_value :: proc(s: [4]f64) -> string {
	return short_box({px(s[0]), px(s[1]), px(s[2]), px(s[3])})
}

margin_value :: proc(m: Margin) -> string {
	values: [4]string
	for i in 0 ..< 4 do values[i] = "auto" if m.auto[i] else px(m.px[i])
	return short_box(values)
}

short_box :: proc(s: [4]string) -> string {
	switch {
	case s[0] == s[1] && s[1] == s[2] && s[2] == s[3]:
		return s[0]
	case s[0] == s[2] && s[1] == s[3]:
		return concat(s[0], " ", s[1])
	case s[1] == s[3]:
		return concat(s[0], " ", s[1], " ", s[2])
	}
	return concat(s[0], " ", s[1], " ", s[2], " ", s[3])
}

paint_css :: proc(paint: Paint) -> [dynamic]Decl {
	decls: [dynamic]Decl
	add :: proc(decls: ^[dynamic]Decl, prop, value: string) {append(decls, Decl{prop, value})}

	switch fill in paint.fill {
	case Solid:
		add(&decls, "background-color", color_css(fill.color))
	case Linear_Gradient:
		add(&decls, "background-image", gradient_css(fill))
	case Image_Fill:
		add(&decls, "background-image", concat("url(", quote_css(fill.src), ")"))
		switch fill.fit {
		case .Cover:
			add(&decls, "background-size", "cover")
		case .Contain:
			add(&decls, "background-size", "contain")
		case .Fill:
			add(&decls, "background-size", "100% 100%")
		}
		if fill.position != {} do add(&decls, "background-position", position_css(fill.position))
	}

	if stroke, ok := paint.stroke.?; ok {
		w := stroke.width
		uniform := w[0] == w[1] && w[1] == w[2] && w[2] == w[3]
		color := color_css(stroke.color)
		style := STROKE_STYLES[stroke.style]
		switch {
		case uniform && stroke.align != .Inside:
			add(&decls, "outline", concat(px(w[0]), " ", style, " ", color))
			if stroke.align == .Center do add(&decls, "outline-offset", px(-w[0] / 2))
		case uniform && stroke.side_colors == nil:
			add(&decls, "border", concat(px(w[0]), " ", style, " ", color))
		case:
			for side, i in SIDES {
				if w[i] > 0 do add(&decls, concat("border-", side), concat(px(w[i]), " ", style, " ", color_css(stroke_side_color(stroke, i))))
			}
		}
	}

	if paint.radius != {} do add(&decls, "border-radius", radius_value(paint.radius))
	if len(paint.shadows) > 0 do add(&decls, "box-shadow", shadows_css(paint.shadows[:]))
	return decls
}

// shadows_css writes shadows as a box-shadow value.
shadows_css :: proc(shadows: []Shadow) -> string {
	parts := make([]string, len(shadows))
	for s, i in shadows {
		parts[i] = concat(px(s.x), " ", px(s.y), " ", px(s.blur), " ", px(s.spread), " ", color_css(s.color))
		if s.inset do parts[i] = concat("inset ", parts[i])
	}
	return strings.join(parts, ", ")
}

radius_value :: proc(c: Corners) -> string {
	if c[0] == c[1] && c[1] == c[2] && c[2] == c[3] do return px(c[0])
	return concat(px(c[0]), " ", px(c[1]), " ", px(c[2]), " ", px(c[3]))
}

gradient_css :: proc(g: Linear_Gradient) -> string {
	parts: [dynamic]string
	append(&parts, concat(format_number(g.angle), "deg"))
	for stop in g.stops {
		part := color_css(stop.color)
		if pos, ok := stop.pos.?; ok do part = concat(part, " ", format_float(round2(pos * 100)), "%")
		append(&parts, part)
	}
	return concat("linear-gradient(", strings.join(parts[:], ", "), ")")
}

text_style_css :: proc(ts: Text_Style, parent_features: Font_Features) -> [dynamic]Decl {
	decls: [dynamic]Decl
	add :: proc(decls: ^[dynamic]Decl, prop, value: string) {append(decls, Decl{prop, value})}

	if v, ok := ts.color.?; ok do add(&decls, "color", color_css(v))
	if v, ok := ts.font_family.?; ok do add(&decls, "font-family", quote_family(v))
	if v, ok := ts.font_size.?; ok do add(&decls, "font-size", px(v))
	if v, ok := ts.font_weight.?; ok do add(&decls, "font-weight", itoa(v))
	if v, ok := ts.italic.?; ok do add(&decls, "font-style", "italic" if v else "normal")
	if v, ok := ts.line_height.?; ok {
		switch {
		case v == {}:
			add(&decls, "line-height", "normal")
		case v.px:
			add(&decls, "line-height", px(v.value))
		case:
			add(&decls, "line-height", format_float(round4(v.value)))
		}
	}
	if v, ok := ts.letter_spacing.?; ok do add(&decls, "letter-spacing", px(v))
	if v, ok := ts.text_align.?; ok do add(&decls, "text-align", TEXT_ALIGN_NAMES[v])
	if v, ok := ts.decoration.?; ok do add(&decls, "text-decoration", decoration_css(v))
	if v, ok := ts.text_transform.?; ok do add(&decls, "text-transform", TRANSFORM_NAMES[v])
	if v, ok := ts.font_features.?; ok {
		features := features_css(v, parent_features)
		if len(features) == 0 do features = features_css(v, "")
		for d in features do append(&decls, d)
	}
	return decls
}

// typography_css is what a text declares: what differs from what it inherits, and what it owns.
typography_css :: proc(t: Typography, own: Text_Props, in_: Inherited) -> [dynamic]Decl {
	decls: [dynamic]Decl
	add :: proc(decls: ^[dynamic]Decl, prop, value: string) {append(decls, Decl{prop, value})}

	parent := in_.typo
	if t.color != parent.color || .Color in own do add(&decls, "color", color_css(t.color))
	if t.font_family != parent.font_family || .Font_Family in own do add(&decls, "font-family", quote_family(t.font_family))
	if t.font_size != parent.font_size || .Font_Size in own do add(&decls, "font-size", px(t.font_size))
	if t.font_weight != parent.font_weight || .Font_Weight in own do add(&decls, "font-weight", itoa(t.font_weight))
	if t.italic != parent.italic || .Italic in own do add(&decls, "font-style", "italic" if t.italic else "normal")
	if round4(t.line_height) != round4(line_height_multiple(in_.line_height, t.font_size)) || .Line_Height in own {
		add(&decls, "line-height", line_height_css(t.line_height))
	}
	if t.letter_spacing != parent.letter_spacing || .Letter_Spacing in own do add(&decls, "letter-spacing", px(t.letter_spacing))
	if t.text_align != parent.text_align || .Text_Align in own do add(&decls, "text-align", TEXT_ALIGN_NAMES[t.text_align])
	if !decoration_equal(t.decoration, parent.decoration) || .Decoration in own do add(&decls, "text-decoration", decoration_css(t.decoration))
	features := features_css(t.font_features, parent.font_features)
	if len(features) == 0 && .Font_Features in own do features = features_css(t.font_features, "")
	for d in features do append(&decls, d)
	return decls
}

// spans_html is rich text runs as the inline HTML set_text takes.
spans_html :: proc(spans: [dynamic]Span) -> string {
	t := Text {
		spans = spans,
	}
	return rich_text(&t)
}

// under_content reports a descendant with negative z-index, which CSS paints under the box
// unless the box is a stacking context.
under_content :: proc(n: Node) -> bool {
	box, ok := n.(^Box)
	if !ok do return false
	for c in box.children {
		z, set := base_of(c).z.?
		if set && z < 0 || under_content(c) do return true
	}
	return false
}

line_height_css :: proc(multiple: f64) -> string {
	if multiple == 0 do return "normal"
	return format_float(round4(multiple))
}

_ :: fmt
