package dui

Breadcrumb :: struct {
	label: string,
	key:   u64,
}

// Draws a navigation trail whose last item is the current page. Returns the index of the link used, or -1.
breadcrumb :: proc(
	ui: ^UI,
	items: []string,
	options: Breadcrumb = {},
	loc := #caller_location,
) -> int {
	id := make_id(ui, loc, options.key)
	used := -1
	if len(items) == 0 do return used

	gap: f32 = 6
	slash_width := measure_text(ui, "/", ui.styles.muted)
	needed: f32 = 0
	for item, i in items {
		needed += measure_text(ui, item, ui.styles.text)
		if i > 0 {
			needed += slash_width + gap * 2
		}
	}

	collapse := false
	previous, ok := prev_get(ui, id)
	if len(items) > 2 do append(&ui.rect_reads, Rect_Read{id, previous.rect})
	if ok && len(items) > 2 {
		rect := previous.rect
		visible := min(rect.x + rect.w, previous.clip.x + previous.clip.w) - rect.x
		// Its box is snapped to whole pixels, so up to one may be missing.
		collapse = needed > visible + 1

		// The button that hides short levels can take more room than they do.
		collapsed := measure_text(ui, items[0], ui.styles.text) + small_button_width(ui, "…")
		collapsed += measure_text(ui, items[len(items) - 1], ui.styles.text) + (slash_width + gap * 2) * 2
		collapse &&= collapsed < needed
	}

	label := "Breadcrumb"
	if options.label != "" do label = options.label
	enter_node(
		ui,
		id,
		{
			dir = .Row,
			align = .Center,
			gap = gap,
			width = grow(),
			role = .Navigation,
			label = label,
		},
	)

	slash :: proc(ui: ^UI, id: Id, item_idx: int) {
		slash_idx := add_node(
			ui,
			sub_id(id, u64(item_idx) + 0x5000),
			.Text,
			{text = ui.styles.muted},
			{.Hidden_A11y},
		)
		set_text(ui, slash_idx, "/")
	}

	last_idx := len(items) - 1
	for item, item_idx in items {
		if collapse && item_idx > 0 && item_idx < last_idx {
			if item_idx == 1 {
				slash(ui, id, item_idx)
				more := button(
					ui,
					"…",
					{variant = .Ghost, size = .Small, label = "Show hidden levels", key = u64(id)},
				)
				if menu(ui, more, {key = u64(id)}) {
					for hidden, i in items[1:last_idx] {
						if menu_item(ui, hidden, {key = u64(i)}) {
							used = i + 1
						}
					}
				}
			}
			continue
		}

		if item_idx > 0 do slash(ui, id, item_idx)

		if item_idx == last_idx {
			current_idx := add_label_text(ui, sub_id(id, u64(item_idx) + 0x6000), item)
			node_a11y_mut(ui, &ui.nodes[current_idx]).current = .Page
		} else if link(ui, item, u64(id) ~ u64(item_idx)).clicked {
			used = item_idx
		}
	}
	leave(ui)
	ui.last_id = id
	if used >= 0 do ui.dirty = true

	return used
}
