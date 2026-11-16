#+feature dynamic-literals
package design

import "core:fmt"
import "core:math"
import "core:strings"

// The stored form of a document: the renderer's scene JSON for one frame. Decoding rejects
// unknown fields: only this package writes documents, so an unknown field is corruption or a
// newer writer, and the next edit would silently drop it.

// DOCUMENT_VERSION is the format of documents that use components; documents without them are
// written as version 1 always was, without the field.
DOCUMENT_VERSION :: 2

LAYOUT_NAMES := [Layout]string {
	.None   = "none",
	.Row    = "row",
	.Column = "column",
	.Grid   = "grid",
}
ALIGN_NAMES := [Align]string {
	.Start    = "start",
	.Center   = "center",
	.End      = "end",
	.Stretch  = "stretch",
	.Baseline = "baseline",
}
JUSTIFY_NAMES := [Justify]string {
	.Start         = "start",
	.Center        = "center",
	.End           = "end",
	.Space_Between = "space-between",
	.Space_Around  = "space-around",
	.Space_Evenly  = "space-evenly",
}
FIT_NAMES := [Fit]string {
	.Cover   = "cover",
	.Contain = "contain",
	.Fill    = "fill",
}
STROKE_NAMES := [Stroke_Align]string {
	.Inside  = "inside",
	.Center  = "center",
	.Outside = "outside",
}
STROKE_STYLES := [Stroke_Style]string {
	.Solid  = "solid",
	.Dashed = "dashed",
	.Dotted = "dotted",
}
TEXT_ALIGN_NAMES := [Text_Align]string {
	.Left   = "left",
	.Center = "center",
	.Right  = "right",
}
TRANSFORM_NAMES := [Text_Transform]string {
	.None       = "none",
	.Uppercase  = "uppercase",
	.Lowercase  = "lowercase",
	.Capitalize = "capitalize",
}
TRANSFORM_KIND_NAMES := [Transform_Kind]string {
	.Translate = "translate",
	.Scale     = "scale",
	.Rotate    = "rotate",
	.Skew      = "skew",
}
TRACK_UNIT_NAMES := [Track_Unit]string {
	.Auto        = "auto",
	.Px          = "px",
	.Percent     = "%",
	.Fr          = "fr",
	.Min_Content = "min-content",
	.Max_Content = "max-content",
}

enum_names_list :: proc(names: [$E]string) -> string {
	list: [dynamic]string
	for name in names do append(&list, name)
	return strings.join(list[:], ", ")
}

// enum_value finds s among names, with Go's message when it is not one of them.
enum_value :: proc(names: [$E]string, s, field: string) -> (E, string) {
	for name, e in names do if name == s do return e, ""
	return {}, errf("%s %s is not one of %s", field, quote(s), enum_names_list(names))
}

opt_enum :: proc(names: [$E]string, s, field: string) -> (E, string) {
	if s == "" do return {}, ""
	return enum_value(names, s, field)
}

// Encoding.

// encode is the stored form of a document. It fails when the document is over a limit.
encode :: proc(d: Document) -> (string, string) {
	if err := validate(d); err != "" do return "", err
	data := marshal_document(d)
	if len(data) > MAX_DOCUMENT_BYTES {
		return "", err_limit("the frame would be %d KiB, over the %d KiB limit; split it into more frames", len(data) >> 10, MAX_DOCUMENT_BYTES >> 10)
	}
	return data, ""
}

marshal_document :: proc(d: Document) -> string {
	w := jw_make()
	write_document(&w, d, nil)
	return jw_string_of(&w)
}

Placement_XY :: struct {
	x, y: f64,
}

write_document :: proc(w: ^Json_Writer, d: Document, at: Maybe(Placement_XY)) {
	extra := Root_Extra {
		next_id    = d.next_id,
		states     = d.states[:],
		hug_w      = d.hug_w,
		hug_h      = d.hug_h,
		root_text  = d.root_text,
		components = uses_components(d),
		at         = at,
	}
	// A document worked on without its theme was resolved against no theme in places.
	if d.theme_key == d.theme.key do extra.theme_key = d.theme_key
	write_node(w, d.root, true, &extra)
}

// Root_Extra is what only a frame's root writes.
Root_Extra :: struct {
	next_id:    int,
	states:     []State,
	hug_w:      bool,
	hug_h:      bool,
	theme_key:  string,
	root_text:  Root_Text,
	components: bool,
	at:         Maybe(Placement_XY),
}

// uses_components reports a document that needs version 2 to be read.
uses_components :: proc(d: Document) -> bool {
	if len(d.states) > 0 do return true
	uses := false
	Ctx :: struct {
		uses: ^bool,
	}
	ctx := Ctx{&uses}
	walk(d.root, &ctx, proc(n: Node, _: int, data: rawptr) -> bool {
		c := (^Ctx)(data)
		b := base_of(n)
		_, instance := n.(^Instance)
		box, is_box := n.(^Box)
		c.uses^ = c.uses^ || instance || b.prop != "" || b.hidden || b.to != "" || is_box && box.slot != nil
		return !c.uses^
	})
	return uses
}

write_opt_num :: proc(w: ^Json_Writer, key: string, v: Maybe(f64)) {
	if x, ok := v.?; ok {
		jw_key(w, key)
		jw_num(w, x)
	}
}

write_size :: proc(w: ^Json_Writer, s: Size) {
	switch s.mode {
	case .Hug:
		jw_str(w, "hug")
	case .Fill:
		jw_str(w, "fill")
	case .Percent:
		jw_str(w, concat(format_number(s.percent), "%"))
	case .Fixed:
		jw_num(w, round2(s.px))
	}
}

write_sides :: proc(w: ^Json_Writer, s: Sides) {
	switch {
	case s[0] == s[1] && s[1] == s[2] && s[2] == s[3]:
		jw_num(w, round2(s[0]))
	case s[0] == s[2] && s[1] == s[3]:
		jw_open_array(w)
		jw_num(w, round2(s[0]))
		jw_num(w, round2(s[1]))
		jw_close_array(w)
	case:
		jw_open_array(w)
		for v in s do jw_num(w, round2(v))
		jw_close_array(w)
	}
}

write_corners :: proc(w: ^Json_Writer, c: Corners) {
	if c[0] == c[1] && c[1] == c[2] && c[2] == c[3] {
		jw_num(w, round2(c[0]))
		return
	}
	jw_open_array(w)
	for v in c do jw_num(w, round2(v))
	jw_close_array(w)
}

write_margin :: proc(w: ^Json_Writer, m: Margin) {
	Value :: struct {
		auto: bool,
		v:    f64,
	}
	values: [4]Value
	for i in 0 ..< 4 do values[i] = m.auto[i] ? Value{auto = true} : Value{v = round2(m.px[i])}
	one :: proc(w: ^Json_Writer, v: Value) {
		if v.auto do jw_str(w, "auto")
		else do jw_num(w, v.v)
	}
	switch {
	case values[0] == values[1] && values[1] == values[2] && values[2] == values[3]:
		one(w, values[0])
	case values[0] == values[2] && values[1] == values[3]:
		jw_open_array(w)
		one(w, values[0])
		one(w, values[1])
		jw_close_array(w)
	case:
		jw_open_array(w)
		for v in values do one(w, v)
		jw_close_array(w)
	}
}

write_line_height :: proc(w: ^Json_Writer, lh: Line_Height) {
	if lh == {} {
		jw_str(w, "normal")
		return
	}
	if lh.px {
		jw_str(w, concat(format_number(lh.value), "px"))
		return
	}
	jw_num(w, round4(lh.value))
}

write_length :: proc(w: ^Json_Writer, l: Length) {
	if l.percent {
		jw_str(w, concat(format_number(l.value), "%"))
		return
	}
	jw_num(w, round4(l.value))
}

write_track :: proc(w: ^Json_Writer, t: Track) {
	size :: proc(w: ^Json_Writer, s: Track_Size) {
		if s.unit == .Px do jw_num(w, round2(s.value))
		else do jw_str(w, track_size_css(s))
	}
	sizes :: proc(w: ^Json_Writer, t: Track) {
		if t.min != t.max {
			jw_open_array(w)
			size(w, t.min)
			size(w, t.max)
			jw_close_array(w)
		} else {
			size(w, t.max)
		}
	}
	switch t.repeat {
	case .Fill:
		jw_open(w)
		jw_key(w, "autoFill")
		sizes(w, t)
		jw_close(w)
	case .Fit:
		jw_open(w)
		jw_key(w, "autoFit")
		sizes(w, t)
		jw_close(w)
	case .None:
		sizes(w, t)
	}
}

write_grid_place :: proc(w: ^Json_Writer, p: Grid_Place) {
	p := p
	if p.span == 1 do p.span = 0
	jw_open(w)
	if p.start != 0 {
		jw_key(w, "start")
		jw_int(w, i64(p.start))
	}
	if p.end != 0 {
		jw_key(w, "end")
		jw_int(w, i64(p.end))
	}
	if p.span != 0 {
		jw_key(w, "span")
		jw_int(w, i64(p.span))
	}
	jw_close(w)
}

write_string_map :: proc(w: ^Json_Writer, m: map[string]string) {
	jw_open(w)
	for k in sorted_keys(m) {
		jw_key(w, k)
		jw_str(w, m[k])
	}
	jw_close(w)
}

write_change :: proc(w: ^Json_Writer, c: Change) {
	jw_open(w)
	if len(c.css) > 0 {
		jw_key(w, "css")
		write_string_map(w, c.css)
	}
	if v, ok := c.text.?; ok {
		jw_key(w, "text")
		jw_str_html(w, v)
	}
	if v, ok := c.markup.?; ok {
		jw_key(w, "markup")
		jw_str_html(w, v)
	}
	if v, ok := c.src.?; ok {
		jw_key(w, "src")
		jw_str_html(w, v)
	}
	if v, ok := c.hidden.?; ok {
		jw_key(w, "hidden")
		jw_bool(w, v)
	}
	if v, ok := c.state.?; ok {
		jw_key(w, "state")
		jw_str_html(w, v)
	}
	if len(c.props) > 0 {
		jw_key(w, "props")
		write_string_map(w, c.props)
	}
	if len(c.children) > 0 {
		jw_key(w, "children")
		jw_open_array(w)
		for id in c.children do jw_str(w, id)
		jw_close_array(w)
	}
	jw_close(w)
}

write_changes :: proc(w: ^Json_Writer, changes: map[string]Change) {
	jw_open(w)
	for k in sorted_keys(changes) {
		jw_key(w, k)
		write_change(w, changes[k])
	}
	jw_close(w)
}

// write_node writes n as the renderer's scene JSON, the fields in the order Go's wireNode has
// them, each left out when it is its zero value.
write_node :: proc(w: ^Json_Writer, n: Node, root: bool, extra: ^Root_Extra = nil) {
	b := base_of(n)
	type := type_of(n)
	box, is_box := n.(^Box)
	inst, is_instance := n.(^Instance)
	text, is_text := n.(^Text)
	rect, is_rect := n.(^Rect)
	img, is_image := n.(^Image)
	svg, is_svg := n.(^SVG)

	jw_open(w)
	jw_key(w, "id")
	jw_str(w, b.id)
	if type != "box" {
		jw_key(w, "type")
		jw_str(w, type)
	}
	if b.name != "" {
		jw_key(w, "name")
		jw_str(w, b.name)
	}
	if extra != nil && extra.at != nil {
		at := extra.at.?
		jw_key(w, "x")
		jw_num(w, round2(at.x))
		jw_key(w, "y")
		jw_num(w, round2(at.y))
	} else if b.absolute {
		write_opt_num(w, "x", round_opt(b.x))
		write_opt_num(w, "y", round_opt(b.y))
	}
	if b.absolute {
		write_opt_num(w, "right", round_opt(b.right))
		write_opt_num(w, "bottom", round_opt(b.bottom))
	}

	// Hug is the renderer's default for boxes and text; other kinds always carry a size. An
	// instance carries the sizes it sets.
	write_w, write_h: bool
	if is_instance {
		write_w, write_h = inst.sized_w, inst.sized_h
	} else {
		write_w = root || (!is_box && !is_text) || b.w.mode != .Hug
		write_h = root || (!is_box && !is_text) || b.h.mode != .Hug
	}
	if write_w {
		jw_key(w, "w")
		write_size(w, b.w)
	}
	if write_h {
		jw_key(w, "h")
		write_size(w, b.h)
	}
	write_opt_num(w, "minW", round_opt(b.min_w))
	write_opt_num(w, "maxW", round_opt(b.max_w))
	write_opt_num(w, "minH", round_opt(b.min_h))
	write_opt_num(w, "maxH", round_opt(b.max_h))
	if b.absolute {
		jw_key(w, "absolute")
		jw_bool(w, true)
	}
	if b.grow != 1 && round2(b.grow) != 0 {
		jw_key(w, "grow")
		jw_num(w, round2(b.grow))
	}
	if align, ok := b.align_self.?; ok {
		jw_key(w, "alignSelf")
		jw_str(w, ALIGN_NAMES[align])
	}
	write_opt_num(w, "opacity", b.opacity)
	if b.margin != {} {
		jw_key(w, "margin")
		write_margin(w, b.margin)
	}
	if z, ok := b.z.?; ok {
		jw_key(w, "z")
		jw_int(w, i64(z))
	}
	if b.isolate {
		jw_key(w, "isolate")
		jw_bool(w, true)
	}
	if len(b.transforms) > 0 {
		jw_key(w, "transform")
		jw_open_array(w)
		for fn in b.transforms {
			jw_open_array(w)
			jw_str(w, TRANSFORM_KIND_NAMES[fn.kind])
			write_length(w, fn.x)
			write_length(w, fn.y)
			jw_close_array(w)
		}
		jw_close_array(w)
	}
	if origin, ok := b.origin.?; ok {
		jw_key(w, "origin")
		jw_open_array(w)
		write_length(w, origin[0])
		write_length(w, origin[1])
		jw_close_array(w)
	}
	if b.grid_column != {} {
		jw_key(w, "gridColumn")
		write_grid_place(w, b.grid_column)
	}
	if b.grid_row != {} {
		jw_key(w, "gridRow")
		write_grid_place(w, b.grid_row)
	}
	if align, ok := b.justify_self.?; ok {
		jw_key(w, "justifySelf")
		jw_str(w, ALIGN_NAMES[align])
	}

	if is_box {
		if box.layout != .None {
			jw_key(w, "layout")
			jw_str(w, LAYOUT_NAMES[box.layout])
		}
		if round2(box.gap) != 0 {
			jw_key(w, "gap")
			jw_num(w, round2(box.gap))
		}
		if box.padding != {} {
			jw_key(w, "padding")
			write_sides(w, box.padding)
		}
		if box.align != .Start {
			jw_key(w, "align")
			jw_str(w, ALIGN_NAMES[box.align])
		}
		if box.justify != .Start {
			jw_key(w, "justify")
			jw_str(w, JUSTIFY_NAMES[box.justify])
		}
		if box.wrap {
			jw_key(w, "wrap")
			jw_bool(w, true)
		}
		switch {
		case root && !box.clip:
			jw_key(w, "clip")
			jw_bool(w, false)
		case box.clip && !root:
			jw_key(w, "clip")
			jw_bool(w, true)
		}
		if len(box.grid.columns) > 0 {
			jw_key(w, "columns")
			jw_open_array(w)
			for t in box.grid.columns do write_track(w, t)
			jw_close_array(w)
		}
		if len(box.grid.rows) > 0 {
			jw_key(w, "rows")
			jw_open_array(w)
			for t in box.grid.rows do write_track(w, t)
			jw_close_array(w)
		}
		if box.grid.auto_rows != {} {
			jw_key(w, "autoRows")
			write_track(w, box.grid.auto_rows)
		}
		write_opt_num(w, "rowGap", round_opt(box.grid.row_gap))
		if box.grid.justify_items != .Start {
			jw_key(w, "justifyItems")
			jw_str(w, ALIGN_NAMES[box.grid.justify_items])
		}
		if align, ok := box.grid.align_content.?; ok {
			jw_key(w, "alignContent")
			jw_str(w, JUSTIFY_NAMES[align])
		}
	}

	// fill, color, stroke, radius, shadows
	switch {
	case is_box:
		write_fill(w, box.fill, root)
	case is_rect:
		write_fill(w, rect.fill, false)
	}
	switch {
	case is_text:
		if text.color != BLACK {
			jw_key(w, "color")
			jw_str(w, color_hex(text.color))
		}
	case is_svg:
		if svg.color != BLACK {
			jw_key(w, "color")
			jw_str(w, color_hex(svg.color))
		}
	}
	switch {
	case is_box:
		write_paint_rest(w, box.paint)
	case is_rect:
		write_paint_rest(w, rect.paint)
	case is_image:
		write_paint_rest(w, img.paint)
	}

	if is_text {
		write_text_fields(w, text)
	}

	if is_image {
		if img.src != "" {
			jw_key(w, "src")
			jw_str(w, img.src)
		}
		if img.fit != .Cover {
			jw_key(w, "fit")
			jw_str(w, FIT_NAMES[img.fit])
		}
		write_position(w, img.position, POSITION_CENTER)
	}
	if is_svg && svg.own_color {
		jw_key(w, "own")
		jw_open_array(w)
		jw_str(w, "color")
		jw_close_array(w)
	}
	if is_svg && svg.markup != "" {
		jw_key(w, "svg")
		jw_str(w, svg.markup)
	}

	if is_box {
		write_text_style(w, box.text_style)
	}
	children: []Node
	if is_box do children = box.children[:]
	if is_instance do children = inst.children[:]
	if len(children) > 0 {
		jw_key(w, "children")
		jw_open_array(w)
		for child in children do write_node(w, child, false)
		jw_close_array(w)
	}
	if extra != nil && extra.next_id != 0 {
		jw_key(w, "nextId")
		jw_int(w, i64(extra.next_id))
	}

	if b.prop != "" {
		jw_key(w, "prop")
		jw_str(w, b.prop)
	}
	if b.control != {} {
		jw_key(w, "control")
		jw_open(w)
		if b.control.type != "" {
			jw_key(w, "type")
			jw_str(w, b.control.type)
		}
		jw_close(w)
	}
	if b.hidden {
		jw_key(w, "hidden")
		jw_bool(w, true)
	}
	if b.to != "" {
		jw_key(w, "to")
		jw_str(w, b.to)
	}
	if is_box {
		if slot, ok := box.slot.?; ok {
			jw_key(w, "slot")
			jw_str_html(w, slot)
		}
	}
	if is_instance {
		if inst.component != 0 {
			jw_key(w, "component")
			jw_int(w, inst.component)
		}
		if inst.state != "" {
			jw_key(w, "state")
			jw_str(w, inst.state)
		}
		if len(inst.props) > 0 {
			jw_key(w, "props")
			write_string_map(w, inst.props)
		}
		if len(inst.overrides) > 0 {
			jw_key(w, "overrides")
			write_changes(w, inst.overrides)
		}
	}
	if extra != nil {
		if len(extra.states) > 0 {
			jw_key(w, "states")
			jw_open_array(w)
			for state in extra.states {
				jw_open(w)
				jw_key(w, "name")
				jw_str(w, state.name)
				if len(state.changes) > 0 {
					jw_key(w, "changes")
					write_changes(w, state.changes)
				}
				jw_close(w)
			}
			jw_close_array(w)
		}
		if extra.hug_w {
			jw_key(w, "hugW")
			jw_bool(w, true)
		}
		if extra.hug_h {
			jw_key(w, "hugH")
			jw_bool(w, true)
		}
		if extra.components {
			jw_key(w, "version")
			jw_int(w, DOCUMENT_VERSION)
		}
	}
	if len(b.vars) > 0 {
		jw_key(w, "vars")
		write_string_map(w, b.vars)
	}
	if extra != nil {
		if extra.theme_key != "" {
			jw_key(w, "themeKey")
			jw_str(w, extra.theme_key)
		}
		if extra.root_text.font_family != "" {
			jw_key(w, "rootFont")
			jw_str(w, extra.root_text.font_family)
		}
		if c, ok := extra.root_text.color.?; ok {
			jw_key(w, "rootColor")
			jw_str(w, color_hex(c))
		}
	}
	jw_close(w)
}

round_opt :: proc(v: Maybe(f64)) -> Maybe(f64) {
	if x, ok := v.?; ok do return round2(x)
	return v
}

write_fill :: proc(w: ^Json_Writer, fill: Fill, root: bool) {
	if fill == nil {
		if root {
			jw_key(w, "fill")
			jw_null(w)
		}
		return
	}
	jw_key(w, "fill")
	write_fill_value(w, fill)
}

write_fill_value :: proc(w: ^Json_Writer, fill: Fill) {
	switch f in fill {
	case Solid:
		jw_str(w, color_hex(f.color))
	case Linear_Gradient:
		jw_open(w)
		jw_key(w, "type")
		jw_str(w, "linear")
		jw_key(w, "angle")
		jw_num(w, round2(f.angle))
		jw_key(w, "stops")
		if len(f.stops) == 0 {
			jw_null(w)
		} else {
			jw_open_array(w)
			for stop in f.stops do write_stop(w, stop)
			jw_close_array(w)
		}
		jw_close(w)
	case Image_Fill:
		jw_open(w)
		jw_key(w, "type")
		jw_str(w, "image")
		if f.src != "" {
			jw_key(w, "src")
			jw_str(w, f.src)
		}
		if f.fit != .Cover {
			jw_key(w, "fit")
			jw_str(w, FIT_NAMES[f.fit])
		}
		write_position(w, f.position, {})
		jw_close(w)
	}
}

write_stop :: proc(w: ^Json_Writer, stop: Stop) {
	jw_open(w)
	jw_key(w, "color")
	jw_str(w, color_hex(stop.color))
	if pos, ok := stop.pos.?; ok {
		jw_key(w, "pos")
		jw_num(w, pos)
	}
	jw_close(w)
}

// Positions are written only when they differ from the default of their kind of image.
write_position :: proc(w: ^Json_Writer, p, fallback: Position) {
	if p == fallback do return
	jw_key(w, "position")
	jw_open_array(w)
	jw_num(w, p[0])
	jw_num(w, p[1])
	jw_close_array(w)
}

// write_paint_rest writes stroke, radius and shadows; the fill goes before the colour.
write_paint_rest :: proc(w: ^Json_Writer, paint: Paint) {
	if stroke, ok := paint.stroke.?; ok {
		jw_key(w, "stroke")
		jw_open(w)
		jw_key(w, "color")
		jw_str(w, color_hex(stroke.color))
		if colors, has := stroke.side_colors.?; has {
			jw_key(w, "colors")
			jw_open_array(w)
			for c in colors do jw_str(w, color_hex(c))
			jw_close_array(w)
		}
		jw_key(w, "width")
		write_sides(w, stroke.width)
		if stroke.align != .Inside {
			jw_key(w, "align")
			jw_str(w, STROKE_NAMES[stroke.align])
		}
		if stroke.style != .Solid {
			jw_key(w, "style")
			jw_str(w, STROKE_STYLES[stroke.style])
		}
		jw_close(w)
	}
	if paint.radius != {} {
		jw_key(w, "radius")
		write_corners(w, paint.radius)
	}
	if len(paint.shadows) > 0 {
		jw_key(w, "shadows")
		jw_open_array(w)
		for s in paint.shadows {
			jw_open(w)
			jw_key(w, "x")
			jw_num(w, round2(s.x))
			jw_key(w, "y")
			jw_num(w, round2(s.y))
			if round2(s.blur) != 0 {
				jw_key(w, "blur")
				jw_num(w, round2(s.blur))
			}
			if round2(s.spread) != 0 {
				jw_key(w, "spread")
				jw_num(w, round2(s.spread))
			}
			jw_key(w, "color")
			jw_str(w, color_hex(s.color))
			if s.inset {
				jw_key(w, "inset")
				jw_bool(w, true)
			}
			jw_close(w)
		}
		jw_close_array(w)
	}
}

write_text_fields :: proc(w: ^Json_Writer, t: ^Text) {
	if len(t.spans) > 0 {
		jw_key(w, "spans")
		jw_open_array(w)
		for span in t.spans {
			shown := apply_transform(span.text, t.transform)
			source := shown != span.text ? span.text : ""
			write_span(w, span, shown, source)
		}
		jw_close_array(w)
	} else {
		shown := apply_transform(t.text, t.transform)
		if shown != "" {
			jw_key(w, "text")
			jw_str(w, shown)
		}
	}
	if t.max_lines != 0 {
		jw_key(w, "maxLines")
		jw_int(w, i64(t.max_lines))
	}
	if t.no_wrap {
		jw_key(w, "nowrap")
		jw_bool(w, true)
	}
	if t.own != {} {
		jw_key(w, "own")
		jw_open_array(w)
		for prop in Text_Prop do if prop in t.own do jw_str(w, TEXT_PROP_NAMES[prop])
		jw_close_array(w)
	}
	if t.transform != .None {
		jw_key(w, "textTransform")
		jw_str(w, TRANSFORM_NAMES[t.transform])
	}
	if len(t.spans) == 0 {
		if shown := apply_transform(t.text, t.transform); shown != t.text && t.text != "" {
			jw_key(w, "source")
			jw_str(w, t.text)
		}
	}
	ty := t.typography
	if ty.decoration.lines != {} {
		jw_key(w, "decoration")
		jw_str(w, decoration_wire(ty.decoration))
	}
	if ty.font_family != DEFAULT_TYPOGRAPHY.font_family && ty.font_family != "" {
		jw_key(w, "fontFamily")
		jw_str(w, ty.font_family)
	}
	if ty.font_weight != DEFAULT_TYPOGRAPHY.font_weight && ty.font_weight != 0 {
		jw_key(w, "fontWeight")
		jw_int(w, i64(ty.font_weight))
	}
	if ty.italic {
		jw_key(w, "italic")
		jw_bool(w, true)
	}
	if ty.font_size != DEFAULT_TYPOGRAPHY.font_size && round2(ty.font_size) != 0 {
		jw_key(w, "fontSize")
		jw_num(w, round2(ty.font_size))
	}
	if round4(ty.line_height) != 0 {
		jw_key(w, "lineHeight")
		jw_num(w, round4(ty.line_height))
	}
	if round2(ty.letter_spacing) != 0 {
		jw_key(w, "letterSpacing")
		jw_num(w, round2(ty.letter_spacing))
	}
	if ty.text_align != .Left {
		jw_key(w, "textAlign")
		jw_str(w, TEXT_ALIGN_NAMES[ty.text_align])
	}
	if ty.font_features != "" {
		jw_key(w, "fontFeatures")
		jw_str(w, string(ty.font_features))
	}
}

write_span :: proc(w: ^Json_Writer, s: Span, text, source: string) {
	jw_open(w)
	jw_key(w, "text")
	jw_str(w, text)
	if source != "" {
		jw_key(w, "source")
		jw_str(w, source)
	}
	if f, ok := s.font_family.?; ok && f != "" {
		jw_key(w, "fontFamily")
		jw_str(w, f)
	}
	if v, ok := s.font_weight.?; ok && v != 0 {
		jw_key(w, "fontWeight")
		jw_int(w, i64(v))
	}
	if v, ok := s.italic.?; ok {
		jw_key(w, "italic")
		jw_bool(w, v)
	}
	if c, ok := s.color.?; ok {
		jw_key(w, "color")
		jw_str(w, color_hex(c))
	}
	if d, ok := s.decoration.?; ok {
		jw_key(w, "decoration")
		jw_str(w, decoration_wire(d))
	}
	if f, ok := s.font_features.?; ok {
		jw_key(w, "fontFeatures")
		jw_str(w, string(f))
	}
	jw_close(w)
}

write_text_style :: proc(w: ^Json_Writer, ts: Text_Style) {
	if ts == {} do return
	// Written as a member only when some field is: Go's omitzero on the wire struct.
	has := false
	if _, ok := ts.color.?; ok do has = true
	if f, ok := ts.font_family.?; ok && f != "" do has = true
	if ts.font_size != nil || ts.font_weight != nil || ts.italic != nil || ts.line_height != nil || ts.letter_spacing != nil do has = true
	if ts.text_align != nil || ts.decoration != nil || ts.text_transform != nil || ts.font_features != nil do has = true
	if !has do return
	jw_key(w, "textStyle")
	jw_open(w)
	if c, ok := ts.color.?; ok {
		jw_key(w, "color")
		jw_str(w, color_hex(c))
	}
	if f, ok := ts.font_family.?; ok && f != "" {
		jw_key(w, "fontFamily")
		jw_str(w, f)
	}
	if v, ok := ts.font_size.?; ok {
		jw_key(w, "fontSize")
		jw_num(w, round2(v))
	}
	if v, ok := ts.font_weight.?; ok {
		jw_key(w, "fontWeight")
		jw_int(w, i64(v))
	}
	if v, ok := ts.italic.?; ok {
		jw_key(w, "italic")
		jw_bool(w, v)
	}
	if v, ok := ts.line_height.?; ok {
		jw_key(w, "lineHeight")
		write_line_height(w, v)
	}
	if v, ok := ts.letter_spacing.?; ok {
		jw_key(w, "letterSpacing")
		jw_num(w, round2(v))
	}
	if v, ok := ts.text_align.?; ok {
		jw_key(w, "textAlign")
		jw_str(w, TEXT_ALIGN_NAMES[v])
	}
	if v, ok := ts.decoration.?; ok {
		jw_key(w, "decoration")
		jw_str(w, decoration_wire(v))
	}
	if v, ok := ts.text_transform.?; ok {
		jw_key(w, "textTransform")
		jw_str(w, TRANSFORM_NAMES[v])
	}
	if v, ok := ts.font_features.?; ok {
		jw_key(w, "fontFeatures")
		jw_str(w, string(v))
	}
	jw_close(w)
}

// Decoding.

decode :: proc(data: string) -> (Document, string) {
	v, jerr := json_parse(data)
	if jerr != "" do return {}, errf("%s: %s", ERR_INVALID, jerr)
	o, is_object := v.(^Json_Object)
	if !is_object do return {}, errf("%s: json: cannot unmarshal into a frame", ERR_INVALID)
	if bad := unknown_field(o, NODE_FIELDS); bad != "" do return {}, errf("%s: json: unknown field %s", ERR_INVALID, quote(bad))

	node, err := node_from_wire(o, true, true)
	if err != "" do return {}, errf("%s: %s", ERR_INVALID, err)
	root, is_box := node.(^Box)
	if !is_box do return {}, errf("%s: the frame root must be a box", ERR_INVALID)

	version := wire_int(o, "version")
	if version > DOCUMENT_VERSION do return {}, errf("%s: version %d is newer than this server reads", ERR_INVALID, version)
	root_text, rerr := root_text_from_wire(o)
	if rerr != "" do return {}, errf("%s: %s", ERR_INVALID, rerr)
	doc := Document {
		root      = root,
		next_id   = wire_int(o, "nextId"),
		hug_w     = wire_bool(o, "hugW"),
		hug_h     = wire_bool(o, "hugH"),
		theme_key = wire_str(o, "themeKey"),
		root_text = root_text,
	}
	if sv, ok := json_get(o, "states"); ok {
		if arr, is_arr := sv.(^Json_Array); is_arr {
			for item in arr.items {
				so, _ := item.(^Json_Object)
				state := State {
					name = wire_str(so, "name"),
				}
				if cv, has := json_get(so, "changes"); has {
					changes, cerr := changes_from_wire(cv)
					if cerr != "" do return {}, errf("%s: %s", ERR_INVALID, cerr)
					state.changes = changes
				}
				append(&doc.states, state)
			}
		}
	}
	if err := validate(doc); err != "" do return {}, err
	return doc, ""
}

// decode_drawn reads a document as it is drawn (expanded), such as one copied from the canvas:
// its instances' layers get ids of their own, which ids maps from the drawn ones.
decode_drawn :: proc(data: string) -> (Document, map[string]string, string) {
	v, jerr := json_parse(data)
	if jerr != "" do return {}, nil, errf("%s: %s", ERR_INVALID, jerr)
	o, _ := v.(^Json_Object)
	if o == nil do return {}, nil, errf("%s: json: cannot unmarshal into a frame", ERR_INVALID)
	node, err := node_from_wire(o, true, false)
	if err != "" do return {}, nil, errf("%s: %s", ERR_INVALID, err)
	root, is_box := node.(^Box)
	if !is_box do return {}, nil, errf("%s: the frame root must be a box", ERR_INVALID)
	root_text, rerr := root_text_from_wire(o)
	if rerr != "" do return {}, nil, errf("%s: %s", ERR_INVALID, rerr)
	doc := Document {
		root      = root,
		next_id   = wire_int(o, "nextId"),
		root_text = root_text,
	}
	ids := make(map[string]string)
	Ctx :: struct {
		doc: ^Document,
		ids: ^map[string]string,
	}
	ctx := Ctx{&doc, &ids}
	walk(root, &ctx, proc(n: Node, _: int, data: rawptr) -> bool {
		c := (^Ctx)(data)
		b := base_of(n)
		if is_derived_id(b.id) {
			id := alloc_id(c.doc)
			c.ids[b.id] = id
			b.id, b.prop, b.control = id, "", {}
		}
		return true
	})
	if err := validate(doc); err != "" do return {}, nil, err
	return doc, ids, ""
}

root_text_from_wire :: proc(o: ^Json_Object) -> (Root_Text, string) {
	rt := Root_Text {
		font_family = wire_str(o, "rootFont"),
	}
	if c := wire_str(o, "rootColor"); c != "" {
		color, err := wire_color(c, "rootColor")
		if err != "" do return {}, err
		rt.color = color
	}
	return rt, ""
}

NODE_FIELDS :: []string {
	"id", "type", "name", "x", "y", "right", "bottom", "w", "h", "minW", "maxW", "minH", "maxH",
	"absolute", "grow", "alignSelf", "opacity", "margin", "z", "isolate", "transform", "origin",
	"gridColumn", "gridRow", "justifySelf", "layout", "gap", "padding", "align", "justify", "wrap",
	"clip", "columns", "rows", "autoRows", "rowGap", "justifyItems", "alignContent", "fill", "color",
	"stroke", "radius", "shadows", "text", "spans", "maxLines", "nowrap", "own", "textTransform",
	"source", "decoration", "fontFamily", "fontWeight", "italic", "fontSize", "lineHeight",
	"letterSpacing", "textAlign", "fontFeatures", "src", "fit", "position", "svg", "textStyle",
	"children", "nextId", "prop", "control", "hidden", "to", "slot", "component", "state", "props",
	"overrides", "states", "hugW", "hugH", "version", "vars", "themeKey", "rootFont", "rootColor",
}

unknown_field :: proc(o: ^Json_Object, known: []string) -> string {
	for k in o.keys {
		found := false
		for f in known {
			if equal_fold(f, k) {
				found = true
				break
			}
		}
		if !found do return k
	}
	return ""
}

wire_present :: proc(o: ^Json_Object, key: string) -> bool {
	v, ok := json_get(o, key)
	if !ok do return false
	_, is_null := v.(Json_Null)
	return !is_null
}

wire_str :: proc(o: ^Json_Object, key: string) -> string {
	v, _ := json_get(o, key)
	s, _ := v.(string)
	return s
}

wire_bool :: proc(o: ^Json_Object, key: string) -> bool {
	v, _ := json_get(o, key)
	b, _ := v.(bool)
	return b
}

wire_num :: proc(o: ^Json_Object, key: string) -> f64 {
	v, _ := json_get(o, key)
	n, _ := v.(Json_Number)
	return n.value
}

wire_int :: proc(o: ^Json_Object, key: string) -> int {
	return int(wire_num(o, key))
}

wire_opt_num :: proc(o: ^Json_Object, key: string) -> Maybe(f64) {
	v, _ := json_get(o, key)
	if n, ok := v.(Json_Number); ok do return n.value
	return nil
}

wire_string_map :: proc(v: Json) -> map[string]string {
	o, _ := v.(^Json_Object)
	if o == nil || len(o.keys) == 0 do return nil
	out := make(map[string]string)
	for k, i in o.keys {
		s, _ := o.vals[i].(string)
		out[k] = s
	}
	return out
}

wire_strings :: proc(v: Json) -> [dynamic]string {
	a, _ := v.(^Json_Array)
	if a == nil do return nil
	out: [dynamic]string
	for item in a.items {
		s, _ := item.(string)
		append(&out, s)
	}
	return out
}

change_from_wire :: proc(v: Json) -> (Change, string) {
	o, _ := v.(^Json_Object)
	c: Change
	if o == nil do return c, ""
	if cv, ok := json_get(o, "css"); ok do c.css = wire_string_map(cv)
	if wire_present(o, "text") do c.text = wire_str(o, "text")
	if wire_present(o, "markup") do c.markup = wire_str(o, "markup")
	if wire_present(o, "src") do c.src = wire_str(o, "src")
	if wire_present(o, "hidden") do c.hidden = wire_bool(o, "hidden")
	if wire_present(o, "state") do c.state = wire_str(o, "state")
	if pv, ok := json_get(o, "props"); ok do c.props = wire_string_map(pv)
	if cv, ok := json_get(o, "children"); ok {
		kids := wire_strings(cv)
		if len(kids) > 0 do c.children = kids
	}
	return c, ""
}

changes_from_wire :: proc(v: Json) -> (map[string]Change, string) {
	o, _ := v.(^Json_Object)
	if o == nil || len(o.keys) == 0 do return nil, ""
	out := make(map[string]Change)
	for k, i in o.keys {
		c, err := change_from_wire(o.vals[i])
		if err != "" do return nil, err
		out[k] = c
	}
	return out, ""
}

read_size :: proc(v: Json) -> (Size, string) {
	if name, ok := v.(string); ok {
		switch name {
		case "hug":
			return SIZE_HUG, ""
		case "fill":
			return SIZE_FILL, ""
		}
		if pct, is := is_percent(name); is && pct >= 0 do return Size{mode = .Percent, percent = pct}, ""
		return {}, errf("size %s must be a number, a percentage, hug or fill", quote(name))
	}
	n, ok := v.(Json_Number)
	if !ok do return {}, "size must be a number, hug or fill"
	if n.value < 0 do return {}, errf("size %v is negative", go_g(n.value))
	return fixed(n.value), ""
}

// go_g is how Go's %v writes a float64.
go_g :: proc(v: f64) -> string {
	return json_float(v)
}

read_quad :: proc(v: Json) -> ([4]f64, string) {
	if n, ok := v.(Json_Number); ok do return {n.value, n.value, n.value, n.value}, ""
	a, is_arr := v.(^Json_Array)
	if !is_arr do return {}, "expected a number or 1 to 4 numbers"
	parts: [dynamic]string
	for item in a.items {
		n, ok := item.(Json_Number)
		if !ok do return {}, "expected a number or 1 to 4 numbers"
		append(&parts, format_float(n.value))
	}
	quad, ok := boxes(parts[:])
	if !ok do return {}, "expected 1 to 4 numbers"
	out: [4]f64
	for part, i in quad do out[i], _ = parse_number(part)
	return out, ""
}

read_margin :: proc(v: Json) -> (Margin, string) {
	values: [dynamic]Json
	if a, ok := v.(^Json_Array); ok {
		for item in a.items do append(&values, item)
	} else {
		append(&values, v)
	}
	parts: [dynamic]string
	for item in values {
		switch x in item {
		case Json_Number:
			append(&parts, format_float(x.value))
		case string:
			if x != "auto" do return {}, errf("margin %s: expected a number or \"auto\"", quote(x))
			append(&parts, x)
		case Json_Null, bool, ^Json_Array, ^Json_Object:
			return {}, "margin: expected a number or \"auto\""
		}
	}
	quad, ok := boxes(parts[:])
	if !ok do return {}, "margin: expected 1 to 4 values"
	out: Margin
	for part, i in quad {
		if part == "auto" {
			out.auto[i] = true
			continue
		}
		out.px[i], _ = parse_number(part)
	}
	return out, ""
}

read_line_height :: proc(v: Json) -> (Line_Height, string) {
	if s, ok := v.(string); ok {
		if s == "normal" do return {}, ""
		number, has_px := cut_suffix(s, "px")
		x, is_number := parse_number(number)
		if !has_px || !is_number || x <= 0 do return {}, errf("lineHeight %s must be a multiple or px", quote(s))
		return Line_Height{x, true}, ""
	}
	n, ok := v.(Json_Number)
	if !ok || n.value <= 0 do return {}, "lineHeight must be a positive number"
	return Line_Height{value = n.value}, ""
}

read_length :: proc(v: Json) -> (Length, string) {
	if s, ok := v.(string); ok {
		pct, is := is_percent(s)
		if !is || !in_range(pct) do return {}, errf("length %s: expected a number or a percentage", quote(s))
		return Length{pct, true}, ""
	}
	n, ok := v.(Json_Number)
	if !ok do return {}, "length: expected a number or a percentage"
	if !in_range(n.value) do return {}, errf("length %s out of range", go_g(n.value))
	return Length{value = n.value}, ""
}

read_transform_fn :: proc(v: Json) -> (Transform_Fn, string) {
	a, ok := v.(^Json_Array)
	if !ok || len(a.items) != 3 do return {}, "transform: expected [name, x, y]"
	name, is_str := a.items[0].(string)
	if !is_str do return {}, "transform: expected a function name"
	kind, err := enum_value(TRANSFORM_KIND_NAMES, name, "transform")
	if err != "" do return {}, err
	out := Transform_Fn {
		kind = kind,
	}
	if out.x, err = read_length(a.items[1]); err != "" do return {}, err
	if out.y, err = read_length(a.items[2]); err != "" do return {}, err
	if kind == .Scale && (out.x.percent || out.y.percent || out.x.value < 0 || out.y.value < 0) {
		return {}, "transform: scale takes non-negative factors"
	}
	if (kind == .Rotate || kind == .Skew) && (out.x.percent || out.y.percent) do return {}, errf("transform: %s takes degrees", name)
	if kind == .Rotate && out.y.value != 0 do return {}, "transform: rotate takes [\"rotate\", degrees, 0]"
	if kind == .Skew && max(abs(math.remainder(out.x.value, 180)), abs(math.remainder(out.y.value, 180))) > 89 {
		return {}, "transform: skew angles must be within 89 degrees of 0"
	}
	return out, ""
}

read_track :: proc(v: Json) -> (Track, string) {
	if o, ok := v.(^Json_Object); ok {
		if len(o.keys) != 1 do return {}, "track: expected {\"autoFill\": track} or {\"autoFit\": track}"
		out: Track
		switch o.keys[0] {
		case "autoFill":
			out.repeat = .Fill
		case "autoFit":
			out.repeat = .Fit
		case:
			return {}, errf("track: unknown repeat %s", quote(o.keys[0]))
		}
		err := read_track_sizes(o.vals[0], &out)
		return out, err
	}
	out: Track
	err := read_track_sizes(v, &out)
	return out, err
}

read_track_sizes :: proc(v: Json, t: ^Track) -> string {
	if pair, ok := v.(^Json_Array); ok {
		if len(pair.items) != 2 do return "track: minmax takes 2 sizes"
		lo, err := read_track_size(pair.items[0])
		if err != "" do return err
		hi, herr := read_track_size(pair.items[1])
		if herr != "" do return herr
		t.min, t.max = lo, hi
		return ""
	}
	size, err := read_track_size(v)
	if err != "" do return err
	t.min, t.max = size, size
	return ""
}

read_track_size :: proc(v: Json) -> (Track_Size, string) {
	if n, ok := v.(Json_Number); ok do return Track_Size{.Px, n.value}, ""
	s, ok := v.(string)
	if !ok do return {}, "track size: expected a number or a string"
	switch s {
	case "auto":
		return Track_Size{unit = .Auto}, ""
	case "min-content":
		return Track_Size{unit = .Min_Content}, ""
	case "max-content":
		return Track_Size{unit = .Max_Content}, ""
	}
	for unit in ([]Track_Unit{.Fr, .Percent}) {
		if number, is := cut_suffix(s, TRACK_UNIT_NAMES[unit]); is {
			if x, nok := parse_number(number); nok && x >= 0 do return Track_Size{unit, x}, ""
		}
	}
	return {}, errf("track size %s is not px, %%, fr, auto, min-content or max-content", quote(s))
}

read_grid_place :: proc(v: Json) -> (Grid_Place, string) {
	o, _ := v.(^Json_Object)
	p := Grid_Place {
		start = wire_int(o, "start"),
		end   = wire_int(o, "end"),
		span  = wire_int(o, "span"),
	}
	if p.span < 0 do return {}, errf("grid span %d is negative", p.span)
	return p, ""
}

// misplaced_fields lists set fields that the node kind does not have.
misplaced_fields :: proc(o: ^Json_Object, kind: string, root: bool) -> [dynamic]string {
	box, text, image, svg := kind == "box", kind == "text", kind == "image", kind == "svg"
	instance := kind == "instance"
	painted := box || kind == "rect" || image
	set_str :: proc(o: ^Json_Object, k: string) -> bool {return wire_str(o, k) != ""}
	set_num :: proc(o: ^Json_Object, k: string) -> bool {return wire_num(o, k) != 0}
	set_bool :: proc(o: ^Json_Object, k: string) -> bool {return wire_bool(o, k)}
	set_any :: proc(o: ^Json_Object, k: string) -> bool {return wire_present(o, k)}
	set_list :: proc(o: ^Json_Object, k: string) -> bool {
		v, ok := json_get(o, k)
		if !ok do return false
		_, is_null := v.(Json_Null)
		return !is_null
	}
	set_nonempty_list :: proc(o: ^Json_Object, k: string) -> bool {
		v, _ := json_get(o, k)
		a, ok := v.(^Json_Array)
		return ok && len(a.items) > 0
	}
	set_obj :: proc(o: ^Json_Object, k: string) -> bool {
		v, _ := json_get(o, k)
		obj, ok := v.(^Json_Object)
		return ok && len(obj.keys) > 0
	}
	Check :: struct {
		name:    string,
		set:     bool,
		allowed: bool,
	}
	text_value := wire_str(o, "text")
	has_pos := wire_present(o, "x") || wire_present(o, "y") || wire_present(o, "right") || wire_present(o, "bottom")
	checks := [?]Check {
		{"layout", set_str(o, "layout"), box},
		{"gap", set_num(o, "gap"), box},
		{"padding", set_any(o, "padding"), box},
		{"align", set_str(o, "align"), box},
		{"justify", set_str(o, "justify"), box},
		{"wrap", set_bool(o, "wrap"), box},
		{"clip", set_any(o, "clip"), box},
		{"columns", set_list(o, "columns"), box},
		{"rows", set_list(o, "rows"), box},
		{"autoRows", set_any(o, "autoRows"), box},
		{"rowGap", set_any(o, "rowGap"), box},
		{"justifyItems", set_str(o, "justifyItems"), box},
		{"alignContent", set_str(o, "alignContent"), box},
		{"children", set_list(o, "children"), box || instance},
		{"textStyle", set_obj(o, "textStyle"), box},
		{"fill", set_list(o, "fill"), box || kind == "rect"},
		{"stroke", set_obj(o, "stroke"), painted},
		{"radius", set_any(o, "radius"), painted},
		{"shadows", set_list(o, "shadows"), painted},
		{"color", set_str(o, "color"), text || svg},
		{"text", text_value != "", text},
		{"spans", set_list(o, "spans"), text && text_value == ""},
		{"maxLines", set_num(o, "maxLines"), text},
		{"nowrap", set_bool(o, "nowrap"), text},
		{"own", set_list(o, "own"), text || svg},
		{"textTransform", set_str(o, "textTransform"), text},
		{"source", set_str(o, "source"), text},
		{"decoration", set_str(o, "decoration"), text},
		{"fontFamily", set_str(o, "fontFamily"), text},
		{"fontWeight", set_num(o, "fontWeight"), text},
		{"italic", set_bool(o, "italic"), text},
		{"fontSize", set_num(o, "fontSize"), text},
		{"lineHeight", set_num(o, "lineHeight"), text},
		{"letterSpacing", set_num(o, "letterSpacing"), text},
		{"textAlign", set_str(o, "textAlign"), text},
		{"fontFeatures", set_str(o, "fontFeatures"), text},
		{"src", set_str(o, "src"), image},
		{"fit", set_str(o, "fit"), image},
		{"svg", set_str(o, "svg"), svg},
		{"nextId", set_num(o, "nextId"), root},
		{"states", set_list(o, "states"), root},
		{"hugW", set_bool(o, "hugW"), root},
		{"hugH", set_bool(o, "hugH"), root},
		{"version", set_num(o, "version"), root},
		{"themeKey", set_str(o, "themeKey"), root},
		{"rootFont", set_str(o, "rootFont"), root},
		{"rootColor", set_str(o, "rootColor"), root},
		{"margin", set_any(o, "margin"), !root},
		{"z", set_any(o, "z"), !root},
		{"isolate", set_bool(o, "isolate"), true},
		{"transform", set_nonempty_list(o, "transform"), !root},
		{"origin", set_any(o, "origin"), !root && set_nonempty_list(o, "transform")},
		{"gridColumn", set_obj(o, "gridColumn"), !root},
		{"gridRow", set_obj(o, "gridRow"), !root},
		{"justifySelf", set_str(o, "justifySelf"), !root},
		{"prop", set_str(o, "prop"), !root},
		{"control", set_any(o, "control"), !root && set_str(o, "prop")},
		{"hidden", set_bool(o, "hidden"), !root},
		{"slot", set_any(o, "slot"), box && !root},
		{"component", set_num(o, "component"), instance},
		{"state", set_str(o, "state"), instance},
		{"props", set_list(o, "props"), instance},
		{"overrides", set_list(o, "overrides"), instance},
		{"x/y/right/bottom without absolute", !wire_bool(o, "absolute") && has_pos, false},
	}
	out: [dynamic]string
	for check in checks do if check.set && !check.allowed do append(&out, check.name)
	return out
}

// node_from_wire reads one node; strict rejects unknown fields, as stored documents do.
node_from_wire :: proc(o: ^Json_Object, root: bool, strict: bool) -> (Node, string) {
	id := wire_str(o, "id")
	where_ := id
	if where_ == "" do where_ = "a node without an id"
	fail :: proc(where_, err: string) -> (Node, string) {
		return nil, errf("node %s: %s", where_, err)
	}
	if strict && !root {
		if bad := unknown_field(o, NODE_FIELDS); bad != "" do return nil, errf("json: unknown field %s", quote(bad))
	}

	kind := wire_str(o, "type")
	if kind == "" do kind = "box"
	if f := misplaced_fields(o, kind, root); len(f) > 0 {
		return fail(where_, errf("a %s cannot have %s", kind, join(f[:], ", ")))
	}
	base, err := base_from_wire(o, kind)
	if err != "" do return fail(where_, err)

	children :: proc(o: ^Json_Object, out: ^[dynamic]Node, strict: bool) -> string {
		cv, _ := json_get(o, "children")
		a, _ := cv.(^Json_Array)
		if a == nil do return ""
		for item in a.items {
			co, _ := item.(^Json_Object)
			if co == nil do return "json: cannot unmarshal a child that is not an object"
			node, err := node_from_wire(co, false, strict)
			if err != "" do return err
			append(out, node)
		}
		return ""
	}

	switch kind {
	case "box":
		clip_v, clip_set := json_get(o, "clip")
		clip, _ := clip_v.(bool)
		if _, is_null := clip_v.(Json_Null); is_null do clip_set = false
		f := new(Box)
		f.base = base
		f.gap = wire_num(o, "gap")
		f.wrap = wire_bool(o, "wrap")
		f.clip = clip || (root && !clip_set)
		if pv, has := json_get(o, "padding"); has && wire_present(o, "padding") {
			q, perr := read_quad(pv)
			if perr != "" do return fail(where_, perr)
			f.padding = q
		}
		if f.layout, err = opt_enum(LAYOUT_NAMES, wire_str(o, "layout"), "layout"); err != "" do return fail(where_, err)
		if f.align, err = opt_enum(ALIGN_NAMES, wire_str(o, "align"), "align"); err != "" do return fail(where_, err)
		if f.justify, err = opt_enum(JUSTIFY_NAMES, wire_str(o, "justify"), "justify"); err != "" do return fail(where_, err)
		if cv, has := json_get(o, "columns"); has {
			if a, is_arr := cv.(^Json_Array); is_arr {
				for item in a.items {
					t, terr := read_track(item)
					if terr != "" do return fail(where_, terr)
					append(&f.grid.columns, t)
				}
				if f.grid.columns == nil do f.grid.columns = make([dynamic]Track)
			}
		}
		if rv, has := json_get(o, "rows"); has {
			if a, is_arr := rv.(^Json_Array); is_arr {
				for item in a.items {
					t, terr := read_track(item)
					if terr != "" do return fail(where_, terr)
					append(&f.grid.rows, t)
				}
				if f.grid.rows == nil do f.grid.rows = make([dynamic]Track)
			}
		}
		if av, has := json_get(o, "autoRows"); has && wire_present(o, "autoRows") {
			t, terr := read_track(av)
			if terr != "" do return fail(where_, terr)
			f.grid.auto_rows = t
		}
		f.grid.row_gap = wire_opt_num(o, "rowGap")
		if f.grid.justify_items, err = opt_enum(ALIGN_NAMES, wire_str(o, "justifyItems"), "justifyItems"); err != "" do return fail(where_, err)
		if ac := wire_str(o, "alignContent"); ac != "" {
			align, aerr := enum_value(JUSTIFY_NAMES, ac, "alignContent")
			if aerr != "" do return fail(where_, aerr)
			f.grid.align_content = align
		}
		if f.paint, err = paint_from_wire(o); err != "" do return fail(where_, err)
		if tv, has := json_get(o, "textStyle"); has {
			to, _ := tv.(^Json_Object)
			if f.text_style, err = text_style_from_wire(to); err != "" do return fail(where_, err)
		}
		if err = children(o, &f.children, strict); err != "" do return nil, err
		if wire_present(o, "slot") do f.slot = wire_str(o, "slot")
		return f, ""
	case "instance":
		inst := new(Instance)
		inst.base = base
		inst.component = i64(wire_num(o, "component"))
		inst.state = wire_str(o, "state")
		if pv, has := json_get(o, "props"); has do inst.props = wire_string_map(pv)
		inst.sized_w = wire_present(o, "w")
		inst.sized_h = wire_present(o, "h")
		if ov, has := json_get(o, "overrides"); has {
			if inst.overrides, err = changes_from_wire(ov); err != "" do return fail(where_, err)
		}
		if err = children(o, &inst.children, strict); err != "" do return nil, err
		return inst, ""
	case "rect":
		r := new(Rect)
		r.base = base
		if r.paint, err = paint_from_wire(o); err != "" do return fail(where_, err)
		return r, ""
	case "text":
		t := new(Text)
		t.base = base
		t.text = wire_str(o, "source")
		if t.text == "" do t.text = wire_str(o, "text")
		t.max_lines = wire_int(o, "maxLines")
		t.no_wrap = wire_bool(o, "nowrap")
		if ov, has := json_get(o, "own"); has {
			if t.own, err = own_from_wire(wire_strings(ov)[:]); err != "" do return fail(where_, err)
		}
		if t.typography, err = typography_from_wire(o); err != "" do return fail(where_, err)
		if t.transform, err = opt_enum(TRANSFORM_NAMES, wire_str(o, "textTransform"), "textTransform"); err != "" do return fail(where_, err)
		if sv, has := json_get(o, "spans"); has {
			if a, is_arr := sv.(^Json_Array); is_arr {
				for item in a.items {
					so, _ := item.(^Json_Object)
					span, serr := span_from_wire(so)
					if serr != "" do return fail(where_, serr)
					span.text = wire_str(so, "source")
					if span.text == "" do span.text = wire_str(so, "text")
					append(&t.spans, span)
				}
			}
		}
		return t, ""
	case "image":
		img := new(Image)
		img.base = base
		img.src = wire_str(o, "src")
		if img.paint, err = paint_from_wire(o); err != "" do return fail(where_, err)
		if img.fit, err = opt_enum(FIT_NAMES, wire_str(o, "fit"), "fit"); err != "" do return fail(where_, err)
		pv, _ := json_get(o, "position")
		if img.position, err = position_from_wire(pv, POSITION_CENTER); err != "" do return fail(where_, err)
		return img, ""
	case "svg":
		s := new(SVG)
		s.base = base
		s.markup = wire_str(o, "svg")
		s.color = BLACK
		if c := wire_str(o, "color"); c != "" {
			parsed, ok := parse_color(c)
			if !ok do return fail(where_, errf("color %s is not a colour", quote(c)))
			s.color = parsed
		}
		if ov, has := json_get(o, "own"); has && wire_present(o, "own") {
			own := wire_strings(ov)
			if len(own) == 1 && own[0] == "color" {
				s.own_color = true
			} else {
				return fail(where_, errf("own %v: an svg only owns its color", go_quoted_list(own[:])))
			}
		}
		return s, ""
	}
	return fail(where_, errf("type %s is not box, rect, text, image, svg or instance", quote(wire_str(o, "type"))))
}

// go_quoted_list is how Go's %q writes a []string.
go_quoted_list :: proc(list: []string) -> string {
	parts := make([]string, len(list))
	for s, i in list do parts[i] = quote(s)
	return concat("[", join(parts, " "), "]")
}

base_from_wire :: proc(o: ^Json_Object, kind: string) -> (Base, string) {
	b := Base {
		id       = wire_str(o, "id"),
		name     = wire_str(o, "name"),
		x        = wire_opt_num(o, "x"),
		y        = wire_opt_num(o, "y"),
		absolute = wire_bool(o, "absolute"),
		right    = wire_opt_num(o, "right"),
		bottom   = wire_opt_num(o, "bottom"),
		min_w    = wire_opt_num(o, "minW"),
		max_w    = wire_opt_num(o, "maxW"),
		min_h    = wire_opt_num(o, "minH"),
		max_h    = wire_opt_num(o, "maxH"),
		grow     = wire_num(o, "grow"),
		opacity  = wire_opt_num(o, "opacity"),
		prop     = wire_str(o, "prop"),
		hidden   = wire_bool(o, "hidden"),
		to       = wire_str(o, "to"),
		isolate  = wire_bool(o, "isolate"),
	}
	if cv, ok := json_get(o, "control"); ok {
		if co, is := cv.(^Json_Object); is do b.control = Prop_Control{wire_str(co, "type")}
	}
	if vv, ok := json_get(o, "vars"); ok do b.vars = wire_string_map(vv)
	if wire_present(o, "margin") {
		mv, _ := json_get(o, "margin")
		m, err := read_margin(mv)
		if err != "" do return {}, err
		b.margin = m
	}
	if wire_present(o, "z") do b.z = wire_int(o, "z")
	if tv, ok := json_get(o, "transform"); ok {
		if a, is := tv.(^Json_Array); is {
			for item in a.items {
				fn, err := read_transform_fn(item)
				if err != "" do return {}, err
				append(&b.transforms, fn)
			}
		}
	}
	if wire_present(o, "origin") {
		ov, _ := json_get(o, "origin")
		a, is := ov.(^Json_Array)
		if !is || len(a.items) != 2 do return {}, "json: origin is [x, y]"
		origin: Origin
		for item, i in a.items {
			l, err := read_length(item)
			if err != "" do return {}, err
			origin[i] = l
		}
		b.origin = origin
	}
	if wire_present(o, "gridColumn") {
		gv, _ := json_get(o, "gridColumn")
		p, err := read_grid_place(gv)
		if err != "" do return {}, err
		b.grid_column = p
	}
	if wire_present(o, "gridRow") {
		gv, _ := json_get(o, "gridRow")
		p, err := read_grid_place(gv)
		if err != "" do return {}, err
		b.grid_row = p
	}

	hug_by_default := kind == "box" || kind == "text" || kind == "instance"
	for side in ([]string{"w", "h"}) {
		dst := side == "w" ? &b.w : &b.h
		if !wire_present(o, side) {
			if !hug_by_default do return {}, errf("a %s needs %s", kind, side)
			dst^ = {}
			continue
		}
		v, _ := json_get(o, side)
		size, err := read_size(v)
		if err != "" do return {}, err
		dst^ = size
	}

	if a := wire_str(o, "alignSelf"); a != "" && a != "auto" {
		align, err := enum_value(ALIGN_NAMES, a, "alignSelf")
		if err != "" do return {}, err
		b.align_self = align
	}
	if a := wire_str(o, "justifySelf"); a != "" {
		align, err := enum_value(ALIGN_NAMES, a, "justifySelf")
		if err != "" do return {}, err
		b.justify_self = align
	}
	if opacity, ok := b.opacity.?; ok && (opacity < 0 || opacity > 1) {
		return {}, errf("opacity %s is not between 0 and 1", go_g(opacity))
	}
	return b, ""
}

wire_color :: proc(s, field: string) -> (Color, string) {
	c, ok := parse_color(s)
	if !ok do return {}, errf("%s %s is not a colour", field, quote(s))
	return c, ""
}

wire_features :: proc(s, field: string) -> (Font_Features, string) {
	if !features_valid(Font_Features(s)) do return "", errf("%s %s is not a sorted list of OpenType features", field, quote(s))
	return Font_Features(s), ""
}

paint_from_wire :: proc(o: ^Json_Object) -> (Paint, string) {
	paint: Paint
	err: string
	fv, _ := json_get(o, "fill")
	if paint.fill, err = fill_from_wire(fv); err != "" do return {}, err

	if sv, ok := json_get(o, "stroke"); ok {
		if so, is := sv.(^Json_Object); is && len(so.keys) > 0 {
			stroke: Stroke
			if wv, has := json_get(so, "width"); has && wire_present(so, "width") {
				q, qerr := read_quad(wv)
				if qerr != "" do return {}, qerr
				stroke.width = q
			}
			if stroke.color, err = wire_color(wire_str(so, "color"), "stroke color"); err != "" do return {}, err
			if cv, has := json_get(so, "colors"); has {
				names := wire_strings(cv)
				any_set := false
				for n in names do if n != "" do any_set = true
				if any_set {
					colors: [4]Color
					for i in 0 ..< 4 {
						name := i < len(names) ? names[i] : ""
						if colors[i], err = wire_color(name, "stroke color"); err != "" do return {}, err
					}
					stroke.side_colors = colors
				}
			}
			if stroke.align, err = opt_enum(STROKE_NAMES, wire_str(so, "align"), "stroke align"); err != "" do return {}, err
			if stroke.style, err = opt_enum(STROKE_STYLES, wire_str(so, "style"), "stroke style"); err != "" do return {}, err
			paint.stroke = stroke
		}
	}
	if rv, ok := json_get(o, "radius"); ok && wire_present(o, "radius") {
		q, qerr := read_quad(rv)
		if qerr != "" do return {}, qerr
		paint.radius = q
	}
	if sv, ok := json_get(o, "shadows"); ok {
		if a, is := sv.(^Json_Array); is {
			for item in a.items {
				so, _ := item.(^Json_Object)
				shadow := Shadow {
					x      = wire_num(so, "x"),
					y      = wire_num(so, "y"),
					blur   = wire_num(so, "blur"),
					spread = wire_num(so, "spread"),
					inset  = wire_bool(so, "inset"),
				}
				if shadow.color, err = wire_color(wire_str(so, "color"), "shadow color"); err != "" do return {}, err
				append(&paint.shadows, shadow)
			}
		}
	}
	return paint, ""
}

fill_from_wire :: proc(v: Json) -> (Fill, string) {
	switch x in v {
	case nil, Json_Null:
		return nil, ""
	case string:
		c, err := wire_color(x, "fill")
		if err != "" do return nil, err
		return Solid{c}, ""
	case ^Json_Object:
		if bad := unknown_field(x, []string{"type", "angle", "stops", "src", "fit", "position"}); bad != "" {
			return nil, errf("fill: json: unknown field %s", quote(bad))
		}
		switch wire_str(x, "type") {
		case "linear":
			gradient := Linear_Gradient {
				angle = wire_num(x, "angle"),
			}
			sv, _ := json_get(x, "stops")
			if a, is := sv.(^Json_Array); is {
				for item in a.items {
					so, _ := item.(^Json_Object)
					c, err := wire_color(wire_str(so, "color"), "gradient stop")
					if err != "" do return nil, err
					append(&gradient.stops, Stop{c, wire_opt_num(so, "pos")})
				}
			}
			if len(gradient.stops) == 0 || len(gradient.stops) > MAX_GRADIENT_STOPS {
				return nil, errf("a gradient needs 1 to %d stops", MAX_GRADIENT_STOPS)
			}
			return gradient, ""
		case "image":
			fit, err := opt_enum(FIT_NAMES, wire_str(x, "fit"), "fill fit")
			if err != "" do return nil, err
			src := wire_str(x, "src")
			if src == "" do return nil, "an image fill needs src"
			pv, _ := json_get(x, "position")
			position, perr := position_from_wire(pv, {})
			if perr != "" do return nil, perr
			return Image_Fill{src, fit, position}, ""
		}
		return nil, errf("fill type %s is not linear or image", quote(wire_str(x, "type")))
	case bool, Json_Number, ^Json_Array:
	}
	return nil, "fill: json: cannot unmarshal"
}

typography_from_wire :: proc(o: ^Json_Object) -> (Typography, string) {
	t := DEFAULT_TYPOGRAPHY
	err: string
	if c := wire_str(o, "color"); c != "" {
		if t.color, err = wire_color(c, "color"); err != "" do return {}, err
	}
	if f := wire_str(o, "fontFamily"); f != "" do t.font_family = f
	if v := wire_int(o, "fontWeight"); v != 0 do t.font_weight = v
	t.italic = wire_bool(o, "italic")
	if v := wire_num(o, "fontSize"); v != 0 do t.font_size = v
	t.line_height = wire_num(o, "lineHeight")
	t.letter_spacing = wire_num(o, "letterSpacing")
	if t.text_align, err = opt_enum(TEXT_ALIGN_NAMES, wire_str(o, "textAlign"), "textAlign"); err != "" do return {}, err
	if t.decoration, err = wire_decoration(wire_str(o, "decoration"), "decoration"); err != "" do return {}, err
	if t.font_features, err = wire_features(wire_str(o, "fontFeatures"), "fontFeatures"); err != "" do return {}, err
	if t.font_size <= 0 || t.line_height < 0 || t.font_weight < 1 || t.font_weight > 1000 {
		return {}, "fontSize and fontWeight must be positive, lineHeight not negative"
	}
	return t, ""
}

own_from_wire :: proc(names: []string) -> (Text_Props, string) {
	own: Text_Props
	for name in names {
		found := false
		for prop in Text_Prop {
			if TEXT_PROP_NAMES[prop] == name {
				own += {prop}
				found = true
			}
		}
		if !found {
			return {}, errf("own %s is not one of %s", quote(name), enum_names_list(TEXT_PROP_NAMES))
		}
	}
	return own, ""
}

span_from_wire :: proc(o: ^Json_Object) -> (Span, string) {
	s := Span {
		text = wire_str(o, "text"),
	}
	if wire_present(o, "italic") do s.italic = wire_bool(o, "italic")
	if f := wire_str(o, "fontFamily"); f != "" do s.font_family = f
	if v := wire_int(o, "fontWeight"); v != 0 do s.font_weight = v
	if c := wire_str(o, "color"); c != "" {
		color, err := wire_color(c, "span color")
		if err != "" do return {}, err
		s.color = color
	}
	if wire_present(o, "decoration") {
		d, err := wire_decoration(wire_str(o, "decoration"), "span decoration")
		if err != "" do return {}, err
		s.decoration = d
	}
	if wire_present(o, "fontFeatures") {
		f, err := wire_features(wire_str(o, "fontFeatures"), "span fontFeatures")
		if err != "" do return {}, err
		s.font_features = f
	}
	return s, ""
}

// decode_spans reads rich text runs as documents write a text's spans.
decode_spans :: proc(raw: string) -> ([dynamic]Span, string) {
	v, jerr := json_parse(raw)
	if jerr != "" do return nil, errf("%s: spans: %s", ERR_INVALID, jerr)
	a, _ := v.(^Json_Array)
	spans: [dynamic]Span
	if a == nil do return spans, ""
	for item in a.items {
		o, _ := item.(^Json_Object)
		span, err := span_from_wire(o)
		if err != "" do return nil, err
		append(&spans, span)
	}
	return spans, ""
}

text_style_from_wire :: proc(o: ^Json_Object) -> (Text_Style, string) {
	ts: Text_Style
	if o == nil do return ts, ""
	if wire_present(o, "fontSize") do ts.font_size = wire_num(o, "fontSize")
	if wire_present(o, "fontWeight") do ts.font_weight = wire_int(o, "fontWeight")
	if wire_present(o, "italic") do ts.italic = wire_bool(o, "italic")
	if wire_present(o, "lineHeight") {
		lv, _ := json_get(o, "lineHeight")
		lh, err := read_line_height(lv)
		if err != "" do return {}, err
		ts.line_height = lh
	}
	if wire_present(o, "letterSpacing") do ts.letter_spacing = wire_num(o, "letterSpacing")
	if c := wire_str(o, "color"); c != "" {
		color, err := wire_color(c, "textStyle color")
		if err != "" do return {}, err
		ts.color = color
	}
	if f := wire_str(o, "fontFamily"); f != "" do ts.font_family = f
	if d := wire_str(o, "decoration"); d != "" {
		dec, err := wire_decoration(d, "textStyle decoration")
		if err != "" do return {}, err
		ts.decoration = dec
	}
	if a := wire_str(o, "textAlign"); a != "" {
		v, err := enum_value(TEXT_ALIGN_NAMES, a, "textStyle")
		if err != "" do return {}, err
		ts.text_align = v
	}
	if t := wire_str(o, "textTransform"); t != "" {
		v, err := enum_value(TRANSFORM_NAMES, t, "textStyle")
		if err != "" do return {}, err
		ts.text_transform = v
	}
	if wire_present(o, "fontFeatures") {
		f, err := wire_features(wire_str(o, "fontFeatures"), "textStyle fontFeatures")
		if err != "" do return {}, err
		ts.font_features = f
	}
	return ts, ""
}

position_from_wire :: proc(v: Json, fallback: Position) -> (Position, string) {
	a, _ := v.(^Json_Array)
	if a == nil || len(a.items) == 0 do return fallback, ""
	if len(a.items) == 2 {
		x, _ := a.items[0].(Json_Number)
		y, _ := a.items[1].(Json_Number)
		return Position{x.value, y.value}, ""
	}
	return {}, "position is [x, y]"
}

// validate checks the invariants every stored document keeps.
validate :: proc(d: Document) -> string {
	if d.root == nil do return errf("%s: document has no root", ERR_INVALID)
	file_id, n, err := parse_node_id(d.root.id)
	if err != "" || n != 0 do return errf("%s: the root id %s must be <file id>-0", ERR_INVALID, quote(d.root.id))
	if d.root.w.mode != .Fixed || d.root.h.mode != .Fixed do return errf("%s: the frame needs a fixed width and height", ERR_INVALID)

	Ctx :: struct {
		file_id: i64,
		next_id: int,
		seen:    map[string]bool,
		problem: string,
	}
	ctx := Ctx {
		file_id = file_id,
		next_id = d.next_id,
		seen    = make(map[string]bool),
	}
	walk(d.root, &ctx, proc(node: Node, depth: int, data: rawptr) -> bool {
		c := (^Ctx)(data)
		if c.problem != "" do return false
		c.problem = validate_node(node, depth, c.file_id, c.next_id, &c.seen)
		return c.problem == ""
	})
	if ctx.problem != "" do return ctx.problem
	if len(ctx.seen) > MAX_NODES {
		return err_limit("the frame would have %d nodes, over the limit of %d; split it into more frames", len(ctx.seen), MAX_NODES)
	}
	return validate_states(d)
}

validate_node :: proc(node: Node, depth: int, file_id: i64, next_id: int, seen: ^map[string]bool) -> string {
	b := base_of(node)
	node_file, n, err := parse_node_id(b.id)
	if err != "" do return errf("%s: %s", ERR_INVALID, err)
	if node_file != file_id || n >= next_id {
		return errf("%s: node id %s does not belong to frame %d with nextId %d", ERR_INVALID, b.id, file_id, next_id)
	}
	if seen[b.id] do return errf("%s: node id %s is used twice", ERR_INVALID, b.id)
	seen[b.id] = true
	if depth > MAX_DEPTH do return err_limit("nodes would nest %d levels deep, over the limit of %d; flatten the structure", depth, MAX_DEPTH)

	#partial switch v in node {
	case ^Text:
		if size := len(plain_text(v)); size > MAX_TEXT_BYTES {
			return err_limit("text node %s would hold %d bytes of text, over the limit of %d", b.id, size, MAX_TEXT_BYTES)
		}
		if len(v.spans) > MAX_SPANS {
			return err_limit("text node %s would have %d spans, over the limit of %d", b.id, len(v.spans), MAX_SPANS)
		}
	case ^SVG:
		if len(v.markup) > MAX_SVG_BYTES {
			return err_limit("svg %s is %d KiB, over the limit of %d KiB; simplify its paths", b.id, len(v.markup) >> 10, MAX_SVG_BYTES >> 10)
		}
	case ^Instance:
		if err := validate_instance(v, file_id); err != "" do return err
	}
	if b.prop != "" && !valid_name(b.prop) {
		return errf("%s: node %s has prop %s; props are names like label or showIcon", ERR_INVALID, b.id, quote(b.prop))
	}
	if b.control.type != "" && b.control.type != PARAM_TEXT && b.control.type != PARAM_BOOLEAN {
		return errf("%s: node %s has prop type %s", ERR_INVALID, b.id, quote(b.control.type))
	}
	return ""
}

plain_text :: proc(t: ^Text) -> string {
	if len(t.spans) == 0 do return t.text
	b := strings.builder_make()
	for span in t.spans do strings.write_string(&b, span.text)
	return strings.to_string(b)
}

err_limit :: proc(format: string, args: ..any) -> string {
	return concat(ERR_LIMIT, ": ", fmt.aprintf(format, ..args))
}

