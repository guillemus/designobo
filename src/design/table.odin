package design

import "core:slice"
import "core:strconv"
import "core:strings"

// Tables: a table is a box whose children are rows (its row groups are dropped, their rows kept
// in order), and a row's children are cells. Rows and cells are boxes, so they paint their own
// backgrounds and borders; the renderer lays them out as a table.

style_is_table :: proc(style: ^Style) -> bool {
	return style.display == "table" || style.display == "inline-table"
}

style_is_table_part :: proc(style: ^Style) -> bool {
	switch style.display {
	case "table-row",
	     "table-cell",
	     "table-row-group",
	     "table-header-group",
	     "table-footer-group",
	     "table-caption",
	     "table-column",
	     "table-column-group":
		return true
	}

	return false
}

// element_display is the display an element's own CSS or tag gives it.
element_display :: proc(parser: ^Document_Parser, el: ^Html_Node) -> string {
	if el.data == INSTANCE_TAG do return instance_display(parser, el)
	if display := display_of(decls_of(parser, el)); display != "" do return display

	return default_display(el.data)
}

// anonymous_box is the box CSS puts around content that a table, a row or a block can't hold as
// it is, with a copy of each of its nodes.
anonymous_box :: proc(display: string, content: []^Html_Node) -> ^Html_Node {
	box := new(Html_Node)
	box.type = .Element
	box.data = "div"
	style := strings.concatenate({"display: ", display})
	append(&box.attrs, Html_Attr{key = "style", value = style})

	for node in content {
		copied := new_clone(node^)
		copied.next_sibling = nil
		html_append_child(box, copied)
	}

	return box
}

// table_wrapped puts the content of a table that is not a row, or that of a row that is not a
// cell, in an anonymous one, as CSS does.
table_wrapped :: proc(
	parser: ^Document_Parser,
	nodes: []^Html_Node,
	display: string,
) -> [dynamic]^Html_Node {
	fits :: proc(display, child_display: string) -> bool {
		if child_display == "none" do return true
		if display == "table-cell" do return child_display == "table-cell"

		return child_display != "table-cell" && strings.has_prefix(child_display, "table-")
	}

	out: [dynamic]^Html_Node
	run: [dynamic]^Html_Node
	for node in nodes {
		blank := node.type == .Text && strings.trim_space(node.data) == ""
		if blank && len(run) == 0 do continue
		if node.type != .Text && node.type != .Element do continue

		if node.type == .Element {
			skipped := node.data in SKIPPED_TAGS || META_TAGS[node.data]
			if skipped || fits(display, element_display(parser, node)) {
				if len(run) > 0 do append(&out, anonymous_box(display, run[:]))
				clear(&run)
				append(&out, node)
				continue
			}
		}
		append(&run, node)
	}
	if len(run) > 0 do append(&out, anonymous_box(display, run[:]))

	return out
}

// orphan_parts puts the table rows and cells right in a block, next to each other, in an
// anonymous table, as CSS does.
orphan_parts :: proc(parser: ^Document_Parser, nodes: []^Html_Node) -> []^Html_Node {
	is_part :: proc(parser: ^Document_Parser, node: ^Html_Node) -> bool {
		if node.type != .Element || node == parser.component_root do return false
		if node.data == INSTANCE_TAG || MARKERLESS_TAGS[node.data] do return false

		style, _ := html_attr(node, "style")
		if !strings.contains(style, "table-") do return false

		decls := decls_of(parser, node)
		if out_of_flow(position_of(decls)) do return false

		display := display_of(decls)
		is_column := strings.has_prefix(display, "table-column")
		return strings.has_prefix(display, "table-") && !is_column
	}

	found := false
	for node in nodes do found ||= is_part(parser, node)
	if !found do return nodes

	out: [dynamic]^Html_Node
	run: [dynamic]^Html_Node
	for node in nodes {
		blank := node.type == .Text && strings.trim_space(node.data) == ""
		if is_part(parser, node) || (blank && len(run) > 0) {
			append(&run, node)
			continue
		}
		if len(run) > 0 do append(&out, anonymous_box("table", run[:]))
		clear(&run)
		append(&out, node)
	}
	if len(run) > 0 do append(&out, anonymous_box("table", run[:]))

	return out[:]
}

table_box :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	depth: int,
	scope: Scope,
) -> ^Box {
	box := new(Box)
	box.base = parser_base(parser, el, box_name(el.data))
	apply_box(style, box, parent, scope)
	box.layout = .Table
	box.table = .Table
	// A table is as wide as its cells even as a block.
	if parent.flow && style.width == nil && box.align_self == nil && !out_of_flow(style.position) {
		box.align_self = .Start
	}
	box.gap = 0
	box.spacing = style.spacing.? or_else {}
	if style.collapse {
		box.spacing = {}
	}
	box.collapse = style.collapse
	box.fixed_layout = style.fixed_layout

	child_context := parser_child_context(box, style, parent)
	outer_holder := parser.holder
	parser.holder = box.id
	box.children = table_children(parser, el, child_context, nil, depth + 1, scope)
	box.cols = table_cols(parser, el, parent, scope)
	parser.holder = outer_holder
	return box
}

// table_children parses the rows of a table or of a row group, in the order they show: a group's
// rows are the table's own, so a thead comes first and a tfoot last, as the browser lays them out.
table_children :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	group_valign: Maybe(Valign),
	depth: int,
	scope: Scope,
) -> [dynamic]Node {
	out: [dynamic]Node

	for child in table_wrapped(parser, child_nodes(el), "table-row") {
		if parser.err != "" do return nil
		if child.type != .Element do continue

		hoisted := len(parser.hoisted)
		defer mark_hoisted(parser, child, hoisted)

		if child.data == INSTANCE_TAG {
			part := Placed_Part.None
			switch element_display(parser, child) {
			case "table-row", "none":
				part = .Row
			case "table-row-group", "table-header-group", "table-footer-group":
				part = .Row_Group
			case "table-caption":
				if el.data == "table" do part = .Caption
			}
			if part != .None {
				placed := table_instance(parser, child, parent, part, group_valign, depth)
				if part == .Caption {
					inject_at(&out, 0, ..placed)
				} else {
					append(&out, ..placed)
				}
				continue
			}
		}

		child_scope := scope_for(parser, child)
		style := computed(parser, child, parent, child_scope)
		switch style.display {
		case "none":
		case "table-row":
			append(
				&out,
				table_row(parser, child, &style, parent, group_valign, depth, child_scope),
			)
		case "table-row-group", "table-header-group", "table-footer-group":
			group_rows := table_group(
				parser,
				child,
				&style,
				parent,
				group_valign,
				depth,
				child_scope,
			)
			append(&out, ..group_rows[:])
		case "table-caption":
			if el.data != "table" {
				warn(
					child_scope,
					"display",
					"table-caption",
					"a caption must go directly in the table, so this was ignored",
					"move the caption out of the row group",
				)
				continue
			}
			inject_at(&out, 0, table_caption(parser, child, &style, parent, depth, child_scope))
		case "table-column", "table-column-group":
			if el.data != "table" {
				warn(
					child_scope,
					"display",
					style.display,
					"columns go directly in the table, so this was ignored",
					"move the column out of the row group",
				)
			}
		case:
			ignored_table_child(
				child,
				child_scope,
				"a table holds rows, so this was ignored",
				"put it in a <tr>",
			)
		}
	}

	return out
}

// table_group is the rows of a row group, which has no layer of its own.
table_group :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	outer_valign: Maybe(Valign),
	depth: int,
	scope: Scope,
) -> [dynamic]Node {
	group := parent
	group.inherit = style.inherit
	group_valign := outer_valign
	if style.valign != nil do group_valign = style.valign
	rows := table_children(parser, el, group, group_valign, depth, scope)

	group_paint: Box
	apply_paint(style, &group_paint.paint, nil, scope)
	if _, ok := group_paint.stroke.?; ok {
		warn(
			scope,
			"border",
			"",
			"row group borders are not supported yet, so they were ignored",
			"put the border on its rows",
		)
	}
	for row in rows {
		#partial switch layer in row {
		case ^Box:
			if layer.fill == nil do layer.fill = group_paint.fill
		case ^Instance:
			layer.placed.row_fill = group_paint.fill
		}
	}

	return rows
}

// table_instance is a component placed as a part of a table, which component_part reads there.
table_instance :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	part: Placed_Part,
	valign: Maybe(Valign),
	depth: int,
) -> []Node {
	if parser.depth + depth > MAX_DEPTH {
		too_deep(parser)
		return nil
	}

	instance, is_instance := parse_instance(parser, el, parent, depth).(^Instance)
	if !is_instance || parser.err != "" do return nil

	instance.placed.part = part
	instance.placed.valign = valign
	return slice.clone([]Node{instance})
}

// component_part is a component's root el read as the part of a table it is placed as: one
// layer, or the rows of a row group.
component_part :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	placed: ^Placement,
	parent: Parent_Context,
) -> []Node {
	scope := scope_for(parser, el)
	style := computed(parser, el, parent, scope)

	node: Node
	switch placed.part {
	case .None:
		return nil
	case .Row_Group:
		return table_group(parser, el, &style, parent, placed.valign, 0, scope)[:]
	case .Row:
		node = table_row(parser, el, &style, parent, placed.valign, 0, scope)
	case .Cell:
		node = table_cell(parser, el, &style, parent, placed.valign, 0, scope)
	case .Caption:
		node = table_caption(parser, el, &style, parent, 0, scope)
	}

	return slice.clone([]Node{node})
}

// table_cols reads a table's column elements, directly or in a colgroup. A column takes its own
// width, or else its group's.
table_cols :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	scope: Scope,
) -> [dynamic]Col {
	out: [dynamic]Col

	for child in child_nodes(el) {
		if child.type != .Element do continue

		child_scope := scope_for(parser, child)
		style := computed(parser, child, parent, child_scope)
		switch style.display {
		case "table-column":
			col := col_width(parent, &style, child_scope)
			col.span = span_attr(child, "span", 1000, child_scope)
			append(&out, col)
		case "table-column-group":
			group_col := col_width(parent, &style, child_scope)
			has_columns := false
			for grandchild in child_nodes(child) {
				if grandchild.type != .Element do continue

				grand_scope := scope_for(parser, grandchild)
				grand_style := computed(parser, grandchild, parent, grand_scope)
				if grand_style.display != "table-column" do continue

				has_columns = true
				col := col_width(parent, &grand_style, grand_scope)
				if col == {} do col = group_col
				col.span = span_attr(grandchild, "span", 1000, grand_scope)
				append(&out, col)
			}
			if !has_columns {
				group_col.span = span_attr(child, "span", 1000, child_scope)
				append(&out, group_col)
			}
		}
	}

	return out
}

// col_width is a column with the width its element sets, if any.
col_width :: proc(parent: Parent_Context, style: ^Style, scope: Scope) -> Col {
	box: Box
	apply_box(style, &box, parent, scope)
	#partial switch box.w.mode {
	case .Fixed:
		return {width = box.w.px}
	case .Percent:
		return {percent = box.w.percent}
	}
	return {}
}

// table_caption is a table's caption, a block drawn above the table's grid.
table_caption :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	depth: int,
	scope: Scope,
) -> ^Box {
	box := new(Box)
	box.base = parser_base(parser, el, box_name(el.data))
	apply_box(style, box, parent, scope)
	box.table = .Caption

	child_context := parser_child_context(box, style, parent)
	if el == parser.component_root do child_context.positioned = true
	outer_holder := parser.holder
	parser.holder = box.id
	box.children = parse_content(parser, child_nodes(el), child_context, depth + 1, scope)
	parser.holder = outer_holder
	if child_context.flow {
		contained := child_context
		contained.flow = false
		collapse_margins(box, contained, style)
	}
	return box
}

table_row :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	group_valign: Maybe(Valign),
	depth: int,
	scope: Scope,
) -> ^Box {
	box := new(Box)
	box.base = parser_base(parser, el, box_name(el.data))
	apply_box(style, box, parent, scope)
	box.layout = .None
	box.table = .Row
	box.gap = 0

	row_valign := group_valign
	if style.valign != nil do row_valign = style.valign
	child_context := parser_child_context(box, style, parent)
	outer_holder := parser.holder
	parser.holder = box.id
	box.children = table_cells(parser, el, child_context, row_valign, depth + 1, scope)
	parser.holder = outer_holder
	return box
}

table_cells :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	row_valign: Maybe(Valign),
	depth: int,
	scope: Scope,
) -> [dynamic]Node {
	out: [dynamic]Node

	for child in table_wrapped(parser, child_nodes(el), "table-cell") {
		if parser.err != "" do return nil
		if child.type != .Element do continue

		hoisted := len(parser.hoisted)
		defer mark_hoisted(parser, child, hoisted)

		if child.data == INSTANCE_TAG {
			append(&out, ..table_instance(parser, child, parent, .Cell, row_valign, depth))
			continue
		}

		child_scope := scope_for(parser, child)
		style := computed(parser, child, parent, child_scope)
		switch style.display {
		case "none":
		case "table-cell":
			append(&out, table_cell(parser, child, &style, parent, row_valign, depth, child_scope))
		case:
			ignored_table_child(
				child,
				child_scope,
				"a table row holds cells, so this was ignored",
				"put it in a <td>",
			)
		}
	}

	return out
}

table_cell :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	row_valign: Maybe(Valign),
	depth: int,
	scope: Scope,
) -> ^Box {
	box := new(Box)
	box.base = parser_base(parser, el, box_name(el.data))
	apply_box(style, box, parent, scope)
	box.table = .Cell

	valign := Valign.Baseline
	if el.data == "td" || el.data == "th" do valign = .Middle
	if v, ok := row_valign.?; ok do valign = v
	if v, ok := style.valign.?; ok do valign = v
	box.cell = Cell {
		col_span = span_attr(el, "colspan", 1000, scope),
		row_span = span_attr(el, "rowspan", 65534, scope),
		valign   = valign,
		header   = el.data == "th",
	}
	child_context := parser_child_context(box, style, parent)
	if el == parser.component_root do child_context.positioned = true
	outer_holder := parser.holder
	parser.holder = box.id
	box.children = parse_content(parser, child_nodes(el), child_context, depth + 1, scope)
	parser.holder = outer_holder
	if child_context.flow {
		// A cell is its own block formatting context: its children's margins stay in it.
		contained := child_context
		contained.flow = false
		collapse_margins(box, contained, style)
	}
	return box
}

// span_attr reads a cell's colspan or rowspan: a whole number from 1 up to limit.
span_attr :: proc(el: ^Html_Node, name: string, limit: int, scope: Scope) -> int {
	value, ok := html_attr(el, name)
	if !ok do return 1

	span, parsed := strconv.parse_int(strings.trim_space(value))
	if !parsed || span < 1 {
		warn(
			scope,
			name,
			value,
			strings.concatenate({name, " must be a number from 1 up, so it was ignored"}),
			"",
		)
		return 1
	}

	return min(span, limit)
}

ignored_table_child :: proc(el: ^Html_Node, scope: Scope, problem, suggestion: string) {
	if META_TAGS[el.data] do return
	if skipped, ok := SKIPPED_TAGS[el.data]; ok {
		warn(scope, "", "", skipped[0], skipped[1])
		return
	}

	warn(scope, "display", "", problem, suggestion)
}
