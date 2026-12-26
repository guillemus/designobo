package designobo

import "app:db"
import "app:design"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import "libs:dui"

// The inspector, a floating panel on the right in Full mode, as tall as what it shows: the page's
// color with nothing selected, else the selected layer's sections of fields.

Inspector :: struct {
	hidden_fills: map[string]Hidden_Fill,
	hidden_arena: virtual.Arena,
	panel:        Rect,
	color_bar:    dui.Id,
	// The selection the panel showed last, and its fields' scope.
	shown:        [dynamic]string,
	shown_arena:  virtual.Arena,
	shown_scope:  u64,
}

inspector_state: Inspector

// A fill hidden with the eye: what the layer's style said of its background, to say again, and
// what its row shows meanwhile.
Hidden_Fill :: struct {
	declared: string,
	shown:    design.Fill,
}

right_panel :: proc() {
	ui := dui_host.ui
	rect := inspector_rect()

	scope := u64(app.page)
	if len(app.selection) > 0 {
		scope = hash.fnv64a(transmute([]u8)app.selection[0])
	}

	// A field left by a click that changed the selection, on the canvas or the layers, still
	// commits to the layer it was typed for: the panel shows that layer until the field lets go.
	selected := app.selection
	shown_scope := inspector_state.shown_scope
	left_behind := shown_scope != 0 && scope != shown_scope && dk_field_editing(shown_scope)
	if left_behind {
		scope = shown_scope
		app.selection = make([dynamic]string, tick_alloc())
		append(&app.selection, ..inspector_state.shown[:])
	} else {
		inspector_shown_keep(scope)
	}
	dk_field_state.scope = scope
	defer dk_field_state.scope = 0

	change_count := 0
	body_h := rect.h
	if theme_tab_shown() {
		change_count = theme_change_count()
	} else {
		theme_editor.pop = .None
	}
	if change_count > 0 do body_h -= THEME_SAVE_BAR_H

	panel := floating_box(rect)
	panel.height = dui.fit(0, rect.h)
	if dui.column(ui, panel) {
		inspector_state.panel = dk_scroll_view(dui.current_node(ui).id)

		body := dui.Box {
			width  = dui.grow(),
			height = dui.fit(0, body_h),
		}
		if dui.scroll(ui, body, keys = .None) {
			_ = dui.enter(ui, {width = dui.grow()})
			inspector_tabs()
			if theme_panel.tab == .Theme {
				theme_tab()
			} else if len(app.selection) == 0 {
				page_section()
			} else {
				inspector()
			}
			dui.leave(ui)
		}
		if change_count > 0 do theme_save_bar(change_count)
	}

	if left_behind {
		// What the panel selected meanwhile, as Go to component does, is kept.
		picked := app.selection
		app.selection = selected
		if !slice.equal(picked[:], inspector_state.shown[:]) {
			kept := make([]string, len(picked), tick_alloc())
			for id, i in picked {
				kept[i] = strings.clone(id, tick_alloc())
			}
			select_only(..kept)
		}
	}

	if !platform.state.down do theme_editor.dragging = .None
	editor_popover()
	color_picker()
	font_picker_ui(font_picker.target)
}

@(private = "file")
inspector_shown_keep :: proc(scope: u64) {
	inspector_state.shown_scope = scope
	if slice.equal(inspector_state.shown[:], app.selection[:]) do return

	shown_allocator := virtual.arena_allocator(&inspector_state.shown_arena)
	free_all(shown_allocator)
	inspector_state.shown = make([dynamic]string, 0, len(app.selection), shown_allocator)
	for id in app.selection {
		append(&inspector_state.shown, strings.clone(id, shown_allocator))
	}
}

@(private = "file")
insp_end :: proc(ok: bool) {
	if ok do dui.leave(dui_host.ui)
}

@(private = "file")
page_section :: proc() {
	page_name := ""
	for listed_page in app.pages {
		if listed_page.id == app.page {
			page_name = listed_page.name
			break
		}
	}
	title_row(.Folder, theme.INK_SECONDARY, page_name, "Page")

	if section("Background") {
		background := render.state.background
		if color_bar(picker_targets(.Page, "", "")) {
			color_swatch(background, .Page, "", "", "Background")
			if typed, ok := hex_input("insp-page-color", background, "Background"); ok {
				set_canvas_color(typed, true)
			}
			dk_label("100%", {variant = .Compact})
		}
	}
}

@(private = "file", deferred_out = insp_end)
color_bar :: proc(open_picker := false, loc := #caller_location) -> bool {
	box := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(ROW_H),
		padding = {left = 6, right = 8},
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
	}
	if open_picker {
		box.border = theme.ACCENT
		box.border_width = 1
	}
	inspector_state.color_bar = dui.enter(dui_host.ui, box, loc)
	return true
}

@(private = "file")
title_row :: proc(icon: look.Icon, icon_color: Color, name, kind: string, editable_id := "") {
	row := dui.Box {
		width   = dui.grow(),
		height  = dui.fixed(48),
		padding = dui.pad(12, 0),
		gap     = 8,
		align   = .Center,
	}
	if dui.row(dui_host.ui, row) {
		dk_icon(icon, icon_color, 16)

		if editable_id == "" {
			dk_label(name, {variant = .Compact, weight = .Semibold, size = 14, width = dui.grow()})
		} else {
			name_field := Field {
				name    = "insp-name",
				variant = .Compact,
				weight  = .Semibold,
				size    = 14,
				pad     = 4,
				label   = "Name",
				height  = dui.fixed(ROW_H),
			}
			new_name, name_done := dk_field(name, name_field)
			if name_done && new_name != name && strings.trim_space(new_name) != "" {
				rename_node(editable_id, new_name)
			}
		}

		dk_label(kind, {variant = .Label, tone = .Muted})
	}
}

@(private = "file")
inspector :: proc() {
	if len(app.selection) > 1 {
		title_row(.Frame, theme.MUTED, tprintf("%d layers", len(app.selection)), "Mixed")
		return
	}

	id := app.selection[0]
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) {
		return
	}

	// A note of one text is that text to the user: selecting either shows both as one thing.
	note := is_note(frame)
	note_text := note_only_text(frame)
	if note_text != nil do id = design.base_of(frame.doc.root).id

	node := node_of(frame, id)
	if node == nil {
		drawn_layer(id)
		return
	}

	root := is_root(id)
	kind := "Frame"
	name := frame.name
	icon_name := "frame"
	if root && design_placed(app.designs, frame.id) {
		icon_name = "component"
		kind = "Component"
	}
	if root && note {
		icon_name = "text"
		kind = "Note"
	}
	if !root {
		kind = strings.to_pascal_case(design.type_of(node), tick_alloc())
		name = design.base_of(node).name
		icon_name = design.type_of(node)
	}
	icon, icon_color := layer_icon(Layer_Row{icon = icon_name})
	title_row(icon, icon_color, name, kind, id)

	if instance, is_instance := node.(^design.Instance); is_instance {
		component_link(instance.component, frame_key(instance.component), detach = id)
	}

	world_box, _ := render.node_world_rect(id)
	ref, _ := render.node_ref(id)
	drawn_frame := &render.state.frames[ref.frame]
	drawn_node := &drawn_frame.nodes[ref.node]
	parent_box := drawn_frame.nodes[drawn_node.parent].box

	// What sits on the canvas, frames and notes, is moved by dragging it.
	if !root && !note {
		// Read before the fields, as an edit draws the frame again.
		shown_x := f64(drawn_node.box.x - parent_box.x)
		shown_y := f64(drawn_node.box.y - parent_box.y)
		absolute := drawn_node.absolute
		if section("Position") {
			if !absolute {
				position_shown(shown_x, shown_y)
			} else if pair() {
				if new_x, ok := num_field("X", "insp-x", shown_x, "X"); ok {
					set_css(id, "left", design.css_px(new_x, tick_alloc()))
				}

				if new_y, ok := num_field("Y", "insp-y", shown_y, "Y"); ok {
					set_css(id, "top", design.css_px(new_y, tick_alloc()))
				}
			}
		}
	}

	if text, is_text := node.(^design.Text); is_text {
		typography_section(id, text)
	}
	if note_text != nil do typography_section(note_text.id, note_text)

	if section("Layout") {
		if group("Dimensions") {
			if pair() {
				// A note is as tall as its words, and its texts are as wide as it is.
				_, is_text := node.(^design.Text)
				is_note_text := is_text && is_top_layer(frame, id)
				has_shape := (root || is_note_text) && note_has_shape(frame)
				new_w, w_ok := num_field("W", "insp-w", world_box[2], "Width")
				if w_ok && new_w >= 1 {
					if has_shape {
						note_shape_set(frame.id, frame.x, frame.y, note_size(frame.doc), new_w)
					} else if root {
						commit_frame_box(frame.id, world_box[0], world_box[1], new_w, world_box[3])
					} else {
						set_css(id, "width", design.css_px(new_w, tick_alloc()))
					}
				}

				if has_shape {
					_ = dui.leaf(dui_host.ui, {width = dui.fixed(HALF_W)})
				} else {
					new_h, h_ok := num_field("H", "insp-h", world_box[3], "Height")
					if h_ok && new_h >= 1 {
						if root {
							commit_frame_box(
								frame.id,
								world_box[0],
								world_box[1],
								world_box[2],
								new_h,
							)
						} else {
							set_css(id, "height", design.css_px(new_h, tick_alloc()))
						}
					}
				}
			}
		}

		box, is_box := node.(^design.Box)
		if is_box && box.layout != .None && !(root && note) {
			if group(tprintf("Auto layout · %v", box.layout)) {
				if pair() {
					if new_gap, ok := num_field("Gap", "insp-gap", box.gap, "Gap"); ok {
						set_css(id, "gap", design.css_px(max(new_gap, 0), tick_alloc()))
					}

					// Layout counts the stroke as padding; the CSS padding doesn't.
					padding := box.padding[0]
					if stroke, has_stroke := box.paint.stroke.?; has_stroke {
						padding = max(padding - stroke.width[0], 0)
					}
					new_padding, padding_ok := num_field("Padding", "insp-pad", padding, "Padding")
					if padding_ok {
						set_css(id, "padding", design.css_px(max(new_padding, 0), tick_alloc()))
					}
				}
			}
		}
	}

	if root do frame_theme_section(frame)
	if root || note do linked_from_section(frame.id)

	paint: ^design.Paint
	#partial switch layer in node {
	case ^design.Box:
		paint = &layer.paint
	case ^design.Rect:
		paint = &layer.paint
	case ^design.Image:
		paint = &layer.paint
	}

	opacity := design.base_of(node).opacity.? or_else 1
	if section("Appearance") {
		if pair() {
			if group("Opacity", HALF_W) {
				typed, done := dk_field(
					tprintf("%d%%", int(math.round(opacity * 100))),
					{
						name = "insp-opacity",
						prefix_icon = .Opacity,
						style = .Filled,
						variant = .Compact,
						label = "Opacity",
						height = dui.fixed(ROW_H),
					},
				)
				if new_percent, ok := percent_of(typed, done); ok {
					new_opacity := clamp(new_percent, 0, 100) / 100

					opacity_css := ""
					if new_opacity < 1 {
						opacity_css = design.css_format_number(new_opacity)
					}
					set_css(id, "opacity", opacity_css)
				}
			}

			if paint != nil && !(root && note) {
				if group("Corner radius", HALF_W) {
					radius_field(frame, id, paint.radius[0])
				}
			} else {
				_ = dui.leaf(dui_host.ui, {width = dui.grow()})
			}
		}
	}

	if paint == nil do return

	// A note is its words: a fill or stroke shows only where there is one already.
	only_set := root && note
	fill_section(id, paint, only_set)
	stroke_section(id, paint, only_set)
}

// inspector_shows says whether the panel is about layer id: the selected one, or the other half of
// a note of one text.
inspector_shows :: proc(id: string) -> bool {
	if len(app.selection) != 1 do return false
	if app.selection[0] == id do return true

	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil ||
	   frame_of_node(app.selection[0]) != frame.id ||
	   !read_design(app.designs, frame) {
		return false
	}

	return note_only_text(frame) != nil
}

@(private = "file")
fill_section :: proc(id: string, paint: ^design.Paint, only_set: bool) {
	hidden_fill, hidden := inspector_state.hidden_fills[id]
	has_fill := paint.fill != nil
	if only_set && !has_fill && !hidden do return

	if app_theme() != nil {
		if section("Fill") do color_row(id, "background", paint.fill, "Fill")
		return
	}

	action := Section_Action.Remove
	if !has_fill && !hidden do action = .Add

	acted := false
	if section("Fill", action, &acted) {
		if has_fill {
			fill_row(id, paint.fill, false)
		} else if hidden {
			fill_row(id, hidden_fill.shown, true)
		}
	}
	if !acted do return

	if action == .Add {
		set_css(id, "background", "#ffffff")
		return
	}

	delete_key(&inspector_state.hidden_fills, id)
	if has_fill do set_css(id, "background", "")
}

@(private = "file")
stroke_section :: proc(id: string, paint: ^design.Paint, only_set: bool) {
	stroke, has_stroke := paint.stroke.?
	if only_set && !has_stroke do return

	if app_theme() != nil {
		if section("Stroke") {
			if !has_stroke {
				color_row(id, "border-color", nil, "Stroke")
			} else if pair() {
				color_row(id, "border-color", design.Solid{stroke.color}, "Stroke")
				stroke_width_field(id, stroke)
			}
		}
		return
	}

	action := Section_Action.Remove
	if !has_stroke do action = .Add

	acted := false
	if section("Stroke", action, &acted) {
		if has_stroke {
			if pair() {
				color_row(id, "border-color", design.Solid{stroke.color}, "Stroke")
				stroke_width_field(id, stroke)
			}
		}
	}
	if !acted do return

	// What the pickers set on their own goes too, or it would colour the next stroke.
	styles := make(design.Styles, allocator = tick_alloc())
	styles["border-color"] = ""
	styles["border-width"] = ""
	styles["border"] = ""
	if action == .Add do styles["border"] = "1px solid #000000"
	set_styles(id, styles)
}

@(private = "file")
fill_row :: proc(id: string, fill: design.Fill, hidden: bool) {
	if dui.row(dui_host.ui, {width = dui.grow(), gap = 8, align = .Center}) {
		color_row(id, "background", fill, "Fill", hidden)

		eye_icon := look.Icon.Eye
		eye_tip := "Hide fill"
		if hidden {
			eye_icon = .Eye_Off
			eye_tip = "Show fill"
		}
		if row_action(eye_icon, eye_tip) {
			if hidden {
				fill_show(id)
			} else {
				fill_hide(id, fill)
			}
		}
	}
}

@(private = "file")
fill_hide :: proc(id: string, fill: design.Fill) {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil do return

	declared_parts := make([dynamic]string, tick_alloc())
	{
		context.allocator = tick_alloc()
		for decl in design.style_decls(frame.doc, id, "background") {
			append(&declared_parts, tprintf("%s: %s", decl.prop, decl.value))
		}
	}

	// The row shows what kind of fill it was; a gradient's or image's parts go with the document.
	shown := fill
	switch paint_fill in fill {
	case design.Solid:
		if len(declared_parts) == 0 {
			append(&declared_parts, tprintf("background: %s", css_color(paint_fill.color)))
		}
	case design.Gradient:
		shown = design.Gradient{}
	case design.Image_Fill:
		shown = design.Image_Fill{}
	}
	if len(declared_parts) == 0 do return

	hidden_alloc := virtual.arena_allocator(&inspector_state.hidden_arena)
	owned_id := strings.clone(id, hidden_alloc)
	declared := strings.join(declared_parts[:], "; ", tick_alloc())
	inspector_state.hidden_fills[owned_id] = {
		declared = strings.clone(declared, hidden_alloc),
		shown    = shown,
	}
	set_css(id, "background", "")
}

@(private = "file")
fill_show :: proc(id: string) {
	hidden_fill := inspector_state.hidden_fills[id]
	delete_key(&inspector_state.hidden_fills, id)

	context.allocator = tick_alloc()
	styles := make(design.Styles)
	for decl in design.parse_style_attr(hidden_fill.declared) {
		styles[decl.prop] = decl.value
	}
	set_styles(id, styles)
}

@(private = "file")
stroke_width_field :: proc(id: string, stroke: design.Stroke) {
	typed, done := dk_field(
		format_num(stroke.width[0]),
		{
			name = "insp-stroke-w",
			prefix = "W",
			style = .Filled,
			variant = .Compact,
			label = "Stroke width",
			width = dui.fixed(64),
			height = dui.fixed(ROW_H),
		},
	)
	if new_width, ok := number_of(typed, done, stroke.width[0]); ok {
		set_css(id, "border-width", design.css_px(max(new_width, 0), tick_alloc()))
	}
}

@(private = "file")
row_action :: proc(
	icon: look.Icon,
	tip: string,
	height := ROW_H,
	loc := #caller_location,
) -> bool {
	ui := dui_host.ui
	id := dui.make_id(ui, loc)
	result := dui.interact(ui, id)
	box := dui.Box {
		dir       = .Row,
		width     = dui.fixed(20),
		height    = dui.fixed(height),
		align     = .Center,
		justify   = .End,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = tip,
	}
	dui.enter_node(ui, id, box)

	ink := theme.MUTED
	if result.hovered do ink = theme.INK

	dk_icon(icon, ink, 16)
	dui.leave(ui)
	dk_tooltip(tip, id)
	return result.clicked
}

FONT_WEIGHTS :: [9]string {
	"Thin",
	"Extra light",
	"Light",
	"Regular",
	"Medium",
	"Semibold",
	"Bold",
	"Extra bold",
	"Black",
}

weight_name :: proc(weight: int) -> string {
	names := FONT_WEIGHTS
	return names[clamp((weight + 50) / 100, 1, 9) - 1]
}

@(private = "file")
family_button :: proc(id: string, text: ^design.Text) {
	ui := dui_host.ui
	button_id := dui.make_id(ui, #location())
	result := dui.interact(ui, button_id)
	open := font_picker_targets(id)
	box := dui.Box {
		dir       = .Row,
		width     = dui.grow(),
		height    = dui.fixed(ROW_H),
		padding   = dui.pad(8, 0),
		gap       = 8,
		align     = .Center,
		radius    = theme.RADIUS_MD,
		fill      = theme.SURFACE_RAISED,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Font",
	}
	if open {
		box.border = theme.ACCENT
		box.border_width = 1
	} else if result.hovered {
		box.border = theme.LINE
		box.border_width = 1
	}

	dui.enter_node(ui, button_id, box)
	dk_label(text.font_family, {family = text.font_family, variant = .Compact, width = dui.grow()})
	dk_icon(.Chevron_Down, theme.MUTED, 14)
	dui.leave(ui)

	if dk_press(result) {
		font_picker_toggle(id, text.font_family, text.font_weight, dui_rect(result.rect))
	}
}

@(private = "file")
typography_section :: proc(id: string, text: ^design.Text) {
	ui := dui_host.ui
	if section("Typography") {
		family_button(id, text)

		if pair() {
			weight_id := dui.make_id(ui, #location())
			weight := dui.interact(ui, weight_id)
			weight_box := dui.Box {
				dir       = .Row,
				width     = dui.fixed(HALF_W),
				height    = dui.fixed(ROW_H),
				padding   = dui.pad(8, 0),
				gap       = 8,
				align     = .Center,
				radius    = theme.RADIUS_MD,
				fill      = theme.SURFACE_RAISED,
				clickable = true,
				cursor    = .Pointer,
				role      = .Button,
				label     = "Font weight",
			}
			weight_menu := dui.sub_id(weight_id, 1)
			if weight.hovered || dui.menu_open(ui, weight_menu) {
				weight_box.border = theme.LINE
				weight_box.border_width = 1
			}
			dui.enter_node(ui, weight_id, weight_box)
			dk_label(weight_name(text.font_weight), {variant = .Compact, width = dui.grow()})
			dk_icon(.Chevron_Down, theme.MUTED, 14)
			dui.leave(ui)

			if dk_press(weight) do dui.toggle_menu(ui, weight_menu)
			if dui.menu(ui, {}, {id = weight_menu, anchor = weight_id, width = 160}) {
				for name, i in FONT_WEIGHTS {
					if dui.menu_item(
						ui,
						name,
						{checked = weight_name(text.font_weight) == name, key = u64(i)},
					) {
						set_css(id, "font-weight", tprintf("%d", (i + 1) * 100))
					}
				}
			}

			new_size, size_ok := num_field("Size", "insp-size", text.font_size, "Font size")
			if size_ok && new_size > 0 {
				frame := find_design(app.designs, frame_of_node(id))
				if frame != nil && note_has_shape(frame) && note_only_text(frame) != nil {
					// Its headings follow.
					width := frame_width(frame_key(frame.id))
					note_shape_set(frame.id, frame.x, frame.y, new_size, width)
				} else {
					set_css(id, "font-size", design.css_px(new_size, tick_alloc()))
				}
			}
		}

		if pair() {
			if group("Line height", HALF_W) {
				shown := "Auto"
				if text.line_height > 0 {
					shown = format_num(math.round(text.line_height * 100) / 100)
				}
				typed, done := dk_field(
					shown,
					{
						name = "insp-lh",
						style = .Filled,
						variant = .Compact,
						label = "Line height",
						height = dui.fixed(ROW_H),
					},
				)
				if done {
					trimmed := strings.trim_space(typed)
					number, ok := design.css_number(trimmed)
					if strings.to_lower(trimmed, tick_alloc()) == "auto" {
						set_css(id, "line-height", "")
					} else if ok && number > 0 && number != text.line_height {
						set_css(id, "line-height", design.css_format_number(number))
					}
				}
			}

			if group("Letter spacing", HALF_W) {
				typed, done := dk_field(
					format_num(math.round(text.letter_spacing * 100) / 100),
					{
						name = "insp-ls",
						style = .Filled,
						variant = .Compact,
						label = "Letter spacing",
						height = dui.fixed(ROW_H),
					},
				)
				if new_spacing, ok := number_of(typed, done, text.letter_spacing); ok {
					set_css(id, "letter-spacing", design.css_px(new_spacing, tick_alloc()))
				}
			}
		}

		if group("Color") {
			color_row(id, "color", design.Solid{text.color}, "Text color")
		}
	}
}

@(private = "file")
drawn_layer :: proc(id: string) {
	ref, ok := render.node_ref(id)
	if !ok do return

	drawn_frame := &render.state.frames[ref.frame]
	icon_name := render.layer_icon(drawn_frame, int(ref.node))
	icon, icon_color := layer_icon(Layer_Row{icon = icon_name})
	layer_name := render.layer_name(drawn_frame, &drawn_frame.nodes[ref.node])
	title_row(icon, icon_color, layer_name, "")

	source := id
	if slash := strings.last_index_byte(id, '/'); slash >= 0 {
		source = id[slash + 1:]
	}
	component, _ := strconv.parse_i64(strings.truncate_to_byte(source, '-'))
	component_link(component, source, "This layer comes from a component.")
}

@(private = "file")
Linked_From :: struct {
	frame:     i64,
	scene_gen: u64,
	frames:    []db.Frame_Linking,
	mem:       Swap,
}

@(private = "file")
linked_from: Linked_From

@(private = "file")
LINKED_FROM_MAX :: 20

// linked_from_section lists the frames whose text links to frame.
@(private = "file")
linked_from_section :: proc(frame: i64) {
	scene_gen := render.state.scene_gen
	if linked_from.frame != frame || linked_from.scene_gen != scene_gen {
		linked_from.frame = frame
		linked_from.scene_gen = scene_gen
		linking, err := db.frame_list_linking(frame, swap(&linked_from.mem))
		linked_from.frames = linking[:]
		if err != nil do linked_from.frames = nil
	}
	if len(linked_from.frames) == 0 do return

	ui := dui_host.ui
	chosen := -1
	if section("Linked from") {
		if dui.column(ui, {width = dui.grow(), gap = 2}) {
			for linking, i in linked_from.frames {
				if i == LINKED_FROM_MAX {
					more := tprintf("%d more", len(linked_from.frames) - i)
					dk_label(more, {variant = .Label, tone = .Muted})
					break
				}

				row_id := dui.make_id(ui, #location(), u64(linking.frame))
				row := dui.interact(ui, row_id)
				if row.clicked do chosen = i

				row_box := dui.Box {
					dir       = .Row,
					width     = dui.grow(),
					height    = dui.fixed(ROW_H),
					padding   = dui.pad(8, 0),
					gap       = 8,
					align     = .Center,
					radius    = theme.RADIUS_MD,
					clickable = true,
					cursor    = .Pointer,
					role      = .Button,
					label     = linking.name,
				}
				if row.hovered do row_box.fill = theme.SURFACE_RAISED
				dui.enter_node(ui, row_id, row_box)
				dk_icon(.Link, theme.MUTED, 14)
				dk_label(linking.name, {variant = .Compact, width = dui.grow()})

				place := ""
				if linking.project != app.project.id {
					place = linking.project_name
				} else if linking.page != app.page {
					place = linking.page_name
				}
				if place != "" {
					dk_label(place, {variant = .Label, tone = .Muted, width = dui.fit(0, HALF_W)})
				}
				dui.leave(ui)
			}
		}
	}

	if chosen >= 0 {
		linking := linked_from.frames[chosen]
		open_frames(linking.project, linking.page, {linking.frame})
	}
}

// A button that opens the component on its page and selects node there, under note if any.
@(private = "file")
// component_link goes to a component; detach, an instance's id, adds a button that detaches it.
component_link :: proc(component: i64, node: string, note := "", detach := "") {
	box := dui.Box {
		width = dui.grow(),
		padding = {left = 12, right = 12, top = 12, bottom = 14},
		gap = 10,
		border = theme.LINE_SUBTLE,
		border_sides = {top = hairline()},
	}
	if dui.column(dui_host.ui, box) {
		if note != "" {
			dk_text(note, {variant = .Compact, tone = .Muted, width = dui.grow()})
		}
		if dui.row(dui_host.ui, {width = dui.grow(), gap = 8}) {
			if dk_button(
				"Go to component",
				icon = .Component,
				width = dui.grow(),
				height = ROW_H,
			) {
				go_to_component(component, node)
			}
			if detach != "" && dk_button("Detach", width = dui.fit(), height = ROW_H) {
				detach_instance(detach)
				// The button goes with the instance; ⌘Z and the other keys go back to the canvas.
				dui.focus(dui_host.ui, canvas.id, prevent_scroll = true)
			}
		}
	}
}

@(private = "file")
Section_Action :: enum u8 {
	None,
	Add,
	Remove,
}

// section is a titled part of the panel. With Add its whole title is the button; with Remove only
// the minus is, where the plus was. acted says it was clicked.
@(deferred_out = insp_end)
section :: proc(
	label: string,
	action := Section_Action.None,
	acted: ^bool = nil,
	loc := #caller_location,
) -> bool {
	ui := dui_host.ui
	box := dui.Box {
		width = dui.grow(),
		padding = {left = 12, right = 12, top = 12, bottom = 14},
		gap = 8,
		border = theme.LINE_SUBTLE,
		border_sides = {top = hairline()},
	}
	dui.enter(ui, box, loc)

	title := dui.Box {
		dir    = .Row,
		width  = dui.grow(),
		height = dui.fixed(20),
		align  = .Center,
	}
	if action == .Add {
		title_id := dui.make_id(ui, #location())
		result := dui.interact(ui, title_id)
		title.clickable = true
		title.cursor = .Pointer
		title.role = .Button
		title.label = tprintf("Add %s", strings.to_lower(label, tick_alloc()))
		dui.enter_node(ui, title_id, title)

		ink := theme.MUTED
		if result.hovered do ink = theme.INK

		section_label(label)
		dk_icon(.Plus, ink, 16)
		dui.leave(ui)
		if result.clicked do acted^ = true
	} else if dui.row(ui, title) {
		section_label(label)
		if action == .Remove {
			remove_label := tprintf("Remove %s", strings.to_lower(label, tick_alloc()))
			if row_action(.Minus, remove_label, 20) do acted^ = true
		}
	}

	return true
}

@(private = "file")
section_label :: proc(label: string) {
	dk_label(label, {variant = .Label, weight = .Semibold, tone = .Secondary, width = dui.grow()})
}

@(deferred_out = insp_end)
group :: proc(label: string, width: f32 = 0, loc := #caller_location) -> bool {
	box_width := dui.grow()
	if width > 0 do box_width = dui.fixed(width)

	box := dui.Box {
		width = box_width,
		gap   = 6,
	}
	dui.enter(dui_host.ui, box, loc)
	dk_label(label, {variant = .Meta, weight = .Medium, tone = .Muted})
	return true
}

@(deferred_out = insp_end)
pair :: proc(loc := #caller_location) -> bool {
	dui.enter(dui_host.ui, {dir = .Row, width = dui.grow(), gap = 8}, loc)
	return true
}

// position_shown is where layout put a layer: numbers to read, as only layout can change them.
@(private = "file")
position_shown :: proc(x, y: f64) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	dui.enter_node(ui, id, {dir = .Row, width = dui.grow(), gap = 8, block_pointer = true})

	number_shown :: proc(prefix: string, value: f64, key: u64) {
		box := dui.Box {
			dir = .Row,
			width = dui.grow(),
			height = dui.fixed(ROW_H),
			align = .Center,
			gap = 6,
			padding = {left = 8, right = 8},
			key = key,
		}
		if dui.box(dui_host.ui, box) {
			if dui.column(dui_host.ui, {width = dui.fit(12), align = .Center}) {
				dk_label(prefix, {variant = .Label, weight = .Medium, tone = .Muted})
			}
			dk_label(format_num(value), {variant = .Compact, tone = .Muted})
		}
	}
	number_shown("X", x, 0)
	number_shown("Y", y, 1)

	dui.leave(ui)
	dk_tooltip("Placed by the layout", id)
}

set_css :: proc(id, prop, value: string) {
	context.allocator = design_alloc()
	styles := make(design.Styles)
	styles[strings.clone(prop)] = strings.clone(value)
	set_styles(id, styles)
}

NUM_FIELD_MAX :: 1_000_000

HALF_W :: (PANEL_W - 24 - 8) / 2

// A filled number field with a one-letter prefix.
num_field :: proc(prefix, name: string, value: f64, label := "") -> (f64, bool) {
	typed, done := dk_field(
		format_num(value),
		{
			name = name,
			prefix = prefix,
			style = .Filled,
			variant = .Compact,
			label = label,
			height = dui.fixed(ROW_H),
		},
	)
	return number_of(typed, done, value)
}

number_of :: proc(typed: string, done: bool, value: f64) -> (f64, bool) {
	if !done do return 0, false

	number, ok := design.css_number(strings.trim_space(typed))
	if !ok do return 0, false

	number = clamp(number, -NUM_FIELD_MAX, NUM_FIELD_MAX)
	return number, number != value
}

percent_of :: proc(typed: string, done: bool) -> (f64, bool) {
	if !done do return 0, false

	trimmed := strings.trim_space(strings.trim_right(strings.trim_space(typed), "%"))
	number, ok := design.css_number(trimmed)
	return number, ok
}

format_num :: proc(value: f64) -> string {
	if value == f64(i64(value)) {
		return tprintf("%d", i64(value))
	}

	return tprintf("%.2f", value)
}

css_color :: proc(color: design.Color) -> string {
	if color.a == 255 {
		return tprintf("#%02x%02x%02x", color.r, color.g, color.b)
	}

	return tprintf("#%02x%02x%02x%02x", color.r, color.g, color.b, color.a)
}

hex_text :: proc(color: Color) -> string {
	return tprintf("%02X%02X%02X", color.r, color.g, color.b)
}

alpha_text :: proc(alpha: u8) -> string {
	return tprintf("%d%%", int(math.round(f32(alpha) / 255 * 100)))
}

hex_parse :: proc(typed: string, done: bool, color: Color) -> (Color, bool) {
	if !done do return {}, false

	text := strings.trim_space(typed)
	if text == "" do return {}, false
	if text[0] != '#' do text = tprintf("#%s", text)

	parsed, valid := design.parse_color(text)
	if !valid do return {}, false

	new_color := Color{parsed.r, parsed.g, parsed.b, parsed.a}
	if len(text) == 7 || len(text) == 4 {
		new_color.a = color.a
	}
	return new_color, new_color != color
}

alpha_parse :: proc(typed: string, done: bool, alpha: u8) -> (u8, bool) {
	percent, ok := percent_of(typed, done)
	if !ok do return 0, false

	new_alpha := u8(math.round(clamp(percent, 0, 100) / 100 * 255))
	return new_alpha, new_alpha != alpha
}

hex_input :: proc(name: string, color: Color, label := "Color") -> (Color, bool) {
	typed, done := dk_field(
		hex_text(color),
		{
			name = name,
			style = .Bare,
			variant = .Compact,
			pad = 0,
			label = label,
			height = dui.fixed(28),
		},
	)
	return hex_parse(typed, done, color)
}

alpha_input :: proc(name: string, alpha: u8) -> (u8, bool) {
	typed, done := dk_field(
		alpha_text(alpha),
		{
			name = name,
			style = .Bare,
			variant = .Compact,
			pad = 0,
			align_right = true,
			label = "Opacity",
			width = dui.fixed(44),
			height = dui.fixed(28),
		},
	)
	return alpha_parse(typed, done, alpha)
}

swatch_draw :: proc(rect: Rect, data: rawptr) {
	look.swatch_paint(rect, (^Color)(data))
}

@(private = "file")
color_swatch :: proc(
	color: Color,
	target: Picker_Target,
	id, prop, title: string,
	enabled := true,
) {
	ui := dui_host.ui

	cursor := dui.Cursor.Default
	if enabled do cursor = .Pointer

	box := dui.Box {
		width     = dui.fixed(16),
		height    = dui.fixed(16),
		radius    = theme.RADIUS_SM,
		clickable = enabled,
		cursor    = cursor,
		role      = .Button,
		label     = tprintf("Pick %s color", strings.to_lower(title, tick_alloc())),
	}
	result := dk_host(box, swatch_draw, new_clone(color, tick_alloc()))
	if enabled && dk_press(result) {
		anchor: Rect
		if previous, ok := dui.prev_get(ui, inspector_state.color_bar); ok {
			anchor = dui_rect(previous.rect)
		}
		color_picker_toggle(target, id, prop, title, color, anchor)
	}
}

@(private = "file")
color_row :: proc(id, prop: string, fill: design.Fill, title: string, hidden := false) {
	shown := "None"
	swatch: Color
	solid := false

	switch paint_fill in fill {
	case design.Solid:
		swatch = {paint_fill.color.r, paint_fill.color.g, paint_fill.color.b, paint_fill.color.a}
		solid = true
	case design.Gradient:
		shown = "Gradient"
	case design.Image_Fill:
		shown = "Image"
	}

	if app_theme() != nil && !hidden {
		token_color_bar(id, prop, title, token_shown(id, prop, shown, solid, swatch))
		return
	}

	if color_bar(picker_targets(.Css, id, prop)) {
		color_swatch(swatch, .Css, id, prop, title, solid && !hidden)
		if !solid || hidden {
			label := shown
			if hidden && solid do label = hex_text(swatch)
			dk_label(label, {variant = .Compact, tone = .Muted, width = dui.grow()})
			if hidden && solid {
				dk_label(alpha_text(swatch.a), {variant = .Compact, tone = .Muted})
			}
			return
		}

		if new_color, ok := hex_input(tprintf("insp-hex-%s", prop), swatch, title); ok {
			set_css(id, prop, css_color({new_color.r, new_color.g, new_color.b, new_color.a}))
		}

		if new_alpha, ok := alpha_input(tprintf("insp-alpha-%s", prop), swatch.a); ok {
			set_css(id, prop, css_color({swatch.r, swatch.g, swatch.b, new_alpha}))
		}
	}
}

@(private = "file")
Token_Shown :: struct {
	kind:  enum u8 {
		Empty,
		Token,
		Solid,
	},
	text:  string,
	color: Color,
}

@(private = "file")
token_shown :: proc(id, prop, shown: string, solid: bool, swatch: Color) -> Token_Shown {
	if token := current_token(id, prop); token != "" {
		return {.Token, token, swatch}
	}
	if solid {
		return {.Solid, hex_text(swatch), swatch}
	}

	return {.Empty, shown, {}}
}

@(private = "file")
token_color_bar :: proc(id, prop, title: string, shown: Token_Shown) {
	ui := dui_host.ui
	bar_id := dui.make_id(ui, #location(), hash.fnv64a(transmute([]u8)prop))
	result := dui.interact(ui, bar_id)
	box := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(ROW_H),
		padding = {left = 6, right = 8},
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = tprintf("Pick %s color", strings.to_lower(title, tick_alloc())),
	}
	if picker_targets(.Css, id, prop) {
		box.border = theme.ACCENT
		box.border_width = 1
	} else if result.hovered {
		box.border = theme.LINE
		box.border_width = 1
	}
	dui.enter_node(ui, bar_id, box)
	switch shown.kind {
	case .Token:
		token_swatch(shown.color, 16)
		dk_label(shown.text, {variant = .Compact, width = dui.grow()})
	case .Solid:
		token_swatch(shown.color, 16)
		dk_label(shown.text, {variant = .Compact, width = dui.grow()})
		dk_label(alpha_text(shown.color.a), {variant = .Compact})
	case .Empty:
		dk_icon(.Square_Dashed, theme.MUTED, 16)
		dk_label(shown.text, {variant = .Compact, tone = .Muted, width = dui.grow()})
	}
	dk_icon(.Chevron_Down, theme.MUTED, 12)
	dui.leave(ui)

	if dk_press(result) {
		anchor: Rect
		if previous, ok := dui.prev_get(ui, bar_id); ok {
			anchor = dui_rect(previous.rect)
		}

		color := shown.color
		if shown.kind == .Empty do color = {}

		color_picker_toggle(.Css, id, prop, title, color, anchor)
	}
}

RADIUS_TOKENS := [?][2]string {
	{"radius-sm", "var(--radius-sm)"},
	{"radius-md", "var(--radius-md)"},
	{"radius-lg", "var(--radius-lg)"},
	{"radius-xl", "var(--radius-xl)"},
}

radius_token_px :: proc(vars: ^design.Theme, index: int, dark: bool) -> f64 {
	base: f64 = 0
	if value, ok := design.theme_value(vars, "radius", dark); ok {
		resolved, _, _ := design.substitute_vars(value, vars, dark)
		base, _ = design.lengths_px({font_size = 16}, resolved)
	}
	offsets := [4]f64{-4, -2, 0, 4}
	return max(base + offsets[index], 0)
}

@(private = "file")
radius_field :: proc(frame: ^Design, id: string, radius: f64) {
	ui := dui_host.ui
	vars := app_theme()
	if vars == nil || "radius" not_in vars.vars {
		radius_number(id, radius)
		return
	}

	declared, _ := strings.replace_all(
		design.style_declared(frame.doc, id, "border-radius"),
		" ",
		"",
		tick_alloc(),
	)
	token := -1
	for entry, i in RADIUS_TOKENS {
		wanted, _ := strings.replace_all(entry[1], " ", "", tick_alloc())
		derived, _ := strings.replace_all(design.DERIVED_RADII[i][1], " ", "", tick_alloc())
		if declared == wanted || declared == derived {
			token = i
		}
	}

	anchor := dui.make_id(ui, #location())
	menu_id := dui.sub_id(anchor, 1)
	if token >= 0 {
		result := dui.interact(ui, anchor)
		box := dui.Box {
			dir       = .Row,
			width     = dui.grow(),
			height    = dui.fixed(ROW_H),
			padding   = dui.pad(8, 0),
			gap       = 8,
			align     = .Center,
			radius    = theme.RADIUS_MD,
			fill      = theme.SURFACE_RAISED,
			clickable = true,
			cursor    = .Pointer,
			role      = .Button,
			label     = "Corner radius",
		}
		if result.hovered || dui.menu_open(ui, menu_id) {
			box.border = theme.LINE
			box.border_width = 1
		}
		dui.enter_node(ui, anchor, box)
		dk_label(RADIUS_TOKENS[token][0], {variant = .Compact, width = dui.grow()})
		dk_icon(.Chevron_Down, theme.MUTED, 12)
		dui.leave(ui)
		if dk_press(result) do dui.toggle_menu(ui, menu_id)
	} else {
		dui.enter_node(ui, anchor, {dir = .Row, width = dui.grow(), gap = 4, align = .Center})
		radius_number(id, radius)
		if dk_icon_button(
			.Chevron_Down,
			"Theme corners",
			on = dui.menu_open(ui, menu_id),
			size = 20,
		) {
			dui.toggle_menu(ui, menu_id)
		}
		dui.leave(ui)
	}

	if dui.menu(ui, {}, {id = menu_id, anchor = anchor, width = 200}) {
		dark := frame.doc.dark
		for entry, i in RADIUS_TOKENS {
			shortcut := tprintf("%spx", format_num(radius_token_px(vars, i, dark)))
			if dui.menu_item(
				ui,
				entry[0],
				{checked = i == token, shortcut = shortcut, key = u64(i)},
			) {
				set_css(id, "border-radius", entry[1])
			}
		}
		if token >= 0 {
			dui.menu_separator(ui)
			if dui.menu_item(ui, "Custom") {
				set_css(id, "border-radius", design.css_px(radius, tick_alloc()))
			}
		}
	}
}

@(private = "file")
radius_number :: proc(id: string, radius: f64) {
	typed, done := dk_field(
		format_num(radius),
		{
			name = "insp-radius",
			prefix_icon = .Radius,
			style = .Filled,
			variant = .Compact,
			label = "Corner radius",
			height = dui.fixed(ROW_H),
		},
	)
	if new_radius, ok := number_of(typed, done, radius); ok {
		set_css(id, "border-radius", design.css_px(max(new_radius, 0), tick_alloc()))
	}
}

set_canvas_color :: proc(color: Color, save: bool) {
	opaque := Color{color.r, color.g, color.b, 255}
	render.state.background = opaque
	render.state.dirty = true
	if !save do return

	pref_value := ""
	hex := u32(opaque.r) << 16 | u32(opaque.g) << 8 | u32(opaque.b)
	if hex != DEFAULT_CANVAS do pref_value = fmt.tprintf("%06x", hex)
	db_saved(db.pref_set("canvas_color", pref_value), "Can't save the canvas color")
}
