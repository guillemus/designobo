#+test
package design

import "core:strings"
import "core:testing"

@(test)
test_table_round_trip :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column">
	  <table data-name="Prices" style="width: 300px; border-spacing: 0 4px; table-layout: fixed">
	    <thead><tr data-name="Head"><th data-name="Item" colspan="2" style="vertical-align: top">Item</th></tr></thead>
	    <tbody>
	      <tr data-name="Row"><td data-name="A" rowspan="2">A</td><td data-name="B" style="text-align: right">1</td></tr>
	      <tr><td>2</td></tr>
	    </tbody>
	  </table>
	</div>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	table := box_named(t, doc, "Prices")
	testing.expect_value(t, table.layout, Layout.Table)
	testing.expect_value(t, table.table, Table_Part.Table)
	testing.expect_value(t, table.fixed_layout, true)
	testing.expect_value(t, table.spacing, [2]f64{0, 4})
	testing.expect_value(t, len(table.children), 3)

	item := box_named(t, doc, "Item")
	testing.expect_value(t, item.table, Table_Part.Cell)
	testing.expect_value(t, item.cell.col_span, 2)
	testing.expect_value(t, item.cell.valign, Valign.Top)
	testing.expect(t, item.cell.header)

	a := box_named(t, doc, "A")
	testing.expect_value(t, a.cell.row_span, 2)
	testing.expect_value(t, a.cell.valign, Valign.Middle)

	exported := doc
	exported.source = ""
	html := must_html(t, exported, table.id)
	for want in ([]string{"<table", "<tbody>", "<th", `colspan="2"`, `rowspan="2"`, "vertical-align: top", "table-layout: fixed", "border-spacing: 0 4px"}) {
		testing.expectf(
			t,
			strings.contains(html, want),
			"exported table lacks %q:\n%s",
			want,
			html,
		)
	}

	again := write_back(t, doc, "Page")
	reparsed := box_named(t, again, "Prices")
	testing.expect_value(t, reparsed.spacing, table.spacing)
	testing.expect_value(t, reparsed.fixed_layout, true)
	testing.expect_value(t, len(reparsed.children), 3)
	testing.expect_value(t, box_named(t, again, "Item").cell.col_span, 2)
	testing.expect_value(t, box_named(t, again, "A").cell.row_span, 2)
	testing.expect_value(t, box_named(t, again, "Item").cell.valign, Valign.Top)
}

@(test)
test_table_parts_outside_table :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column">
	  <div data-name="Loose" style="display: table-cell">x</div>
	</div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})
	text_with(t, doc, "x")
}

@(test)
test_table_rows_written_directly :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column"><table data-name="Direct"><tr data-name="R"><td>1</td></tr><tr><td>2</td></tr></table></div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})
	testing.expect_value(t, len(box_named(t, doc, "Direct").children), 2)
}

@(test)
test_table_row_group_fill :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column"><table data-name="Groups"><tbody data-name="Group" style="background: #fde68a; border: 1px solid red"><tr data-name="Own" style="background: #bbf7d0"><td>1</td></tr><tr data-name="Plain"><td>2</td></tr></tbody></table></div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(
		t,
		result.warnings[:],
		{"row group borders are not supported yet, so they were ignored"},
	)

	own, own_ok := box_named(t, doc, "Own").fill.(Solid)
	testing.expect(t, own_ok && own.color == Color{0xbb, 0xf7, 0xd0, 255})
	plain, plain_ok := box_named(t, doc, "Plain").fill.(Solid)
	testing.expect(t, plain_ok && plain.color == Color{0xfd, 0xe6, 0x8a, 255})
}

@(test)
test_table_cell_unsupported_sizes_warn :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column"><table data-name="Sizes"><tr><td data-name="Wide" style="width: 50%">1</td><td data-name="Min" style="min-width: 40px; vertical-align: baseline">2</td></tr></table></div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(
		t,
		result.warnings[:],
		{
			"percentage widths on cells are not supported yet, so the cell sizes to its content",
			"min-width and max-width on cells are not supported yet, so they were ignored",
		},
	)
	testing.expect_value(t, box_named(t, doc, "Min").cell.valign, Valign.Baseline)
}

@(test)
test_table_columns_round_trip :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column"><table data-name="Cols"><colgroup style="width: 40px"><col span="2"><col style="width: 90px"></colgroup><tr><td data-name="A">1</td></tr></table><table data-name="Pct"><col style="width: 50%"><tr><td>2</td></tr></table></div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(
		t,
		result.warnings[:],
		{"percentage widths on columns are not supported yet, so the column sizes to its content"},
	)

	cols := box_named(t, doc, "Cols").cols
	testing.expect_value(t, len(cols), 2)
	testing.expect_value(t, cols[0], Col{span = 2, width = 40})
	testing.expect_value(t, cols[1], Col{span = 1, width = 90})

	exported := doc
	exported.source = ""
	html := must_html(t, exported, box_named(t, doc, "Cols").id)
	for want in ([]string{`<col span="2" style="width: 40px">`, `<col span="1" style="width: 90px">`}) {
		testing.expectf(
			t,
			strings.contains(html, want),
			"exported table lacks %q:\n%s",
			want,
			html,
		)
	}

	again := write_back(t, doc, "Page")
	testing.expect_value(t, box_named(t, again, "Cols").cols[1], Col{span = 1, width = 90})
}

@(test)
test_table_caption_round_trip :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column"><table data-name="Captioned"><tbody><tr><td>1</td></tr></tbody><caption data-name="Title">Prices</caption></table></div>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	table := box_named(t, doc, "Captioned")
	testing.expect_value(t, len(table.children), 2)
	caption, is_box := table.children[0].(^Box)
	testing.expect(t, is_box && caption.table == .Caption)
	testing.expect_value(t, box_named(t, doc, "Title").table, Table_Part.Caption)

	exported := doc
	exported.source = ""
	html := must_html(t, exported, table.id)
	caption_at := strings.index(html, "<caption")
	testing.expectf(t, caption_at >= 0, "exported table lacks a caption:\n%s", html)
	testing.expectf(
		t,
		caption_at < strings.index(html, "<tbody>"),
		"caption must come before the rows:\n%s",
		html,
	)

	again := write_back(t, doc, "Page")
	reparsed := box_named(t, again, "Captioned")
	testing.expect_value(t, len(reparsed.children), 2)
}
