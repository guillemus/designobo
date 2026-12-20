package dui

import "core:fmt"

// A calendar date. A zero part is an empty segment in a date field.
Date :: struct {
	year:  int,
	month: int,
	day:   int,
}

CALENDAR_SVG :: `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2v4"/><path d="M16 2v4"/><rect width="18" height="18" x="3" y="4" rx="2"/><path d="M3 10h18"/></svg>`

@(private = "file")
CALENDAR_CELL :: 32
@(private = "file")
CALENDAR_LAYER_TAG :: 0xca1e
@(private = "file")
CALENDAR_CELL_TAG :: 0x100000
// The span a calendar moves in, the years a date field takes.
@(private = "file")
CALENDAR_FIRST :: Date{1, 1, 1}
@(private = "file")
CALENDAR_LAST :: Date{9999, 12, 31}

days_in_month :: proc(year, month: int) -> int {
	switch month {
	case 2:
		leap := (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
		month_days := 28
		if leap do month_days = 29

		return month_days
	case 4, 6, 9, 11:
		return 30
	}

	return 31
}

date_valid :: proc(date: Date) -> bool {
	return(
		date.year > 0 &&
		date.month >= 1 &&
		date.month <= 12 &&
		date.day >= 1 &&
		date.day <= days_in_month(date.year, date.month) \
	)
}

// Days since 1970-01-01, after Howard Hinnant's days_from_civil.
date_days :: proc(date: Date) -> int {
	year := date.year
	if date.month <= 2 do year -= 1

	era_source := year
	if year < 0 do era_source = year - 399

	era := era_source / 400
	year_of_era := year - era * 400

	shifted_month := date.month + 9
	if date.month > 2 do shifted_month = date.month - 3

	day_of_year := (153 * shifted_month + 2) / 5 + date.day - 1
	day_of_era := year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year

	return era * 146097 + day_of_era - 719468
}

date_from_days :: proc(days: int) -> Date {
	era_days := days + 719468
	era_source := era_days
	if era_days < 0 do era_source = era_days - 146096

	era := era_source / 146097
	day_of_era := era_days - era * 146097
	year_of_era :=
		(day_of_era - day_of_era / 1460 + day_of_era / 36524 - day_of_era / 146096) / 365
	day_of_year := day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100)
	shifted_month := (5 * day_of_year + 2) / 153
	day := day_of_year - (153 * shifted_month + 2) / 5 + 1
	month := shifted_month - 9
	if shifted_month < 10 do month = shifted_month + 3

	year := year_of_era + era * 400
	if month <= 2 do year += 1

	return {year, month, day}
}

// 0 is Sunday.
weekday :: proc(date: Date) -> int {
	return (date_days(date) + 4) %% 7
}

date_add_days :: proc(date: Date, days: int) -> Date {
	return date_from_days(date_days(date) + days)
}

date_add_months :: proc(date: Date, months: int) -> Date {
	total := date.year * 12 + date.month - 1 + months
	month := total %% 12 + 1
	year := (total - month + 1) / 12

	return {year, month, min(date.day, days_in_month(year, month))}
}

date_iso :: proc(date: Date, allocator := context.temp_allocator) -> string {
	if !date_valid(date) do return ""

	return fmt.aprintf("%04d-%02d-%02d", date.year, date.month, date.day, allocator = allocator)
}

Calendar :: struct {
	unavailable: proc(date: Date) -> bool,
	today:       Date,
	label:       string,
	key:         u64,
}

Date_Range :: struct {
	start: Date,
	end:   Date,
}

@(private)
Calendar_State :: struct {
	focus:   Date,
	anchor:  Date,
	hover:   Date,
	pending: bool,
}

@(private = "file")
date_before :: proc(a, b: Date) -> bool {
	return date_days(a) < date_days(b)
}

@(private = "file")
date_between :: proc(date, a, b: Date) -> bool {
	earlier := a
	later := b
	if date_before(later, earlier) {
		earlier, later = later, earlier
	}

	return !date_before(date, earlier) && !date_before(later, date)
}

// The first pick anchors a range and the second completes it, in either order.
@(private = "file")
calendar_range_pick :: proc(
	ui: ^UI,
	cal_state: ^Calendar_State,
	range: ^Date_Range,
	date: Date,
) -> bool {
	ui.dirty = true
	if !cal_state.pending {
		cal_state.anchor = date
		cal_state.pending = true
		return false
	}

	cal_state.pending = false
	range^ = {cal_state.anchor, date}
	if date_before(date, cal_state.anchor) {
		range^ = {date, cal_state.anchor}
	}

	return true
}

@(private = "file")
calendar_cell_id :: proc(id: Id, date: Date) -> Id {
	return sub_id(id, u64(i64(date_days(date))) + CALENDAR_CELL_TAG)
}

@(private = "file")
calendar_clamp :: proc(date: Date) -> Date {
	if date_before(date, CALENDAR_FIRST) do return CALENDAR_FIRST
	if date_before(CALENDAR_LAST, date) do return CALENDAR_LAST

	return date
}

@(private = "file")
date_unavailable :: proc(options: Calendar, date: Date) -> bool {
	return options.unavailable != nil && options.unavailable(date)
}

// The first day that can be picked from date on, a day at a time in step's direction: within a
// year, and within date's month if asked.
@(private = "file")
calendar_available :: proc(options: Calendar, date: Date, step: int, month_only := false) -> (Date, bool) {
	CALENDAR_SEARCH_DAYS :: 366
	day := date
	for _ in 0 ..< CALENDAR_SEARCH_DAYS {
		if !date_unavailable(options, day) do return day, true

		next := calendar_clamp(date_add_days(day, step))
		if next == day || (month_only && next.month != date.month) do break
		day = next
	}

	return date, false
}

// The day nearest date in its month that can be picked, or date if none can.
@(private = "file")
calendar_settle :: proc(options: Calendar, date: Date) -> Date {
	day, ok := calendar_available(options, date, 1, true)
	if !ok do day, _ = calendar_available(options, date, -1, true)

	return day
}

// A month grid. Arrows move by day and week, Home and End to the week's ends, Page keys by month (Shift by year).
calendar :: proc(
	ui: ^UI,
	value: ^Date,
	options: Calendar = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	return calendar_id(ui, id, value, options)
}

// A month grid that selects a span of days. Escape drops a pending start.
range_calendar :: proc(
	ui: ^UI,
	value: ^Date_Range,
	options: Calendar = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	return calendar_id(ui, id, &value.start, options, value)
}

@(private)
calendar_id :: proc(
	ui: ^UI,
	id: Id,
	value: ^Date,
	options: Calendar,
	range: ^Date_Range = nil,
) -> Result {
	result := Result {
		id = id,
	}

	cal_state, fresh := get_state(ui, id, Calendar_State)
	if fresh || !date_valid(cal_state.focus) {
		cal_state.focus = value^
		if !date_valid(cal_state.focus) do cal_state.focus = options.today
		if !date_valid(cal_state.focus) do cal_state.focus = {2000, 1, 1}
		cal_state.focus = calendar_settle(options, calendar_clamp(cal_state.focus))
	}

	if range != nil && cal_state.pending && key_pressed(ui, .Escape) {
		cal_state.pending = false
		ui.dirty = true
	}

	locale := ui.locale
	focus_date := cal_state.focus
	if ui.focus == calendar_cell_id(id, focus_date) {
		result.focused = true
		start_offset := (weekday(focus_date) - locale.first_weekday + 7) % 7
		// Toward: where to look for a day that can be picked if the one moved to can't.
		moves := [?]struct {
			key:    Key,
			mods:   Mods,
			days:   int,
			toward: int,
		} {
			{key_mirrored(ui, .Right), {}, 1, 1},
			{key_mirrored(ui, .Left), {}, -1, -1},
			{.Down, {}, 7, 1},
			{.Up, {}, -7, -1},
			{.Home, {}, -start_offset, 1},
			{.End, {}, 6 - start_offset, -1},
		}
		step := 0
		for move in moves {
			if key_pressed(ui, move.key, move.mods) {
				focus_date = date_add_days(focus_date, move.days)
				step = move.toward
			}
		}

		if key_pressed(ui, .Page_Down) {
			focus_date = date_add_months(focus_date, 1)
			step = 1
		}
		if key_pressed(ui, .Page_Up) {
			focus_date = date_add_months(focus_date, -1)
			step = -1
		}
		if key_pressed(ui, .Page_Down, {.Shift}) {
			focus_date = date_add_months(focus_date, 12)
			step = 1
		}
		if key_pressed(ui, .Page_Up, {.Shift}) {
			focus_date = date_add_months(focus_date, -12)
			step = -1
		}
		// A day that can't be picked is passed over.
		if step != 0 {
			available, ok := calendar_available(options, calendar_clamp(focus_date), step)
			focus_date = cal_state.focus
			if ok do focus_date = available
		}

		if key_pressed(ui, .Enter) || key_pressed(ui, .Space) {
			if date_unavailable(options, focus_date) {
			} else if range != nil {
				if calendar_range_pick(ui, cal_state, range, focus_date) {
					result.changed = true
					result.submitted = true
					result.by_key = true
				}
			} else {
				value^ = focus_date
				result.changed = true
				result.submitted = true
				result.by_key = true
				ui.dirty = true
			}
		}

		focus_date = calendar_clamp(focus_date)
		invariant(date_valid(focus_date), "dui: calendar keys moved the focus to a date that doesn't exist")
		if focus_date != cal_state.focus {
			cal_state.focus = focus_date
			set_focus(ui, calendar_cell_id(id, focus_date), true)
		}
	}

	month_title := fmt.tprintf("%s %d", month_name(locale, focus_date.month), focus_date.year)
	button_style := &ui.styles.button
	option_style := &ui.styles.listbox.option

	enter_node(ui, id, {gap = 8, role = .Group, label = options.label})

	enter_node(ui, sub_id(id, 1), {dir = .Row, align = .Center, width = grow()})
	first_month := focus_date.year == CALENDAR_FIRST.year && focus_date.month == CALENDAR_FIRST.month
	last_month := focus_date.year == CALENDAR_LAST.year && focus_date.month == CALENDAR_LAST.month
	if button(ui, "", {variant = .Ghost, size = .Icon, icon = .Chevron_Left, label = "Previous month", disabled = first_month, key = u64(id) ~ 1}).clicked {
		cal_state.focus = calendar_settle(options, date_add_months(cal_state.focus, -1))
		ui.dirty = true
	}

	title_idx := add_node(ui, sub_id(id, 2), .Text, {width = grow(), text = {weight = .Bold}})
	set_text(ui, title_idx, month_title)
	ui.nodes[title_idx].text_align = .Center
	title_a11y := node_a11y_mut(ui, &ui.nodes[title_idx])
	title_a11y.role = .Heading
	title_a11y.place.level = 2

	if button(ui, "", {variant = .Ghost, size = .Icon, icon = .Chevron_Right, label = "Next month", disabled = last_month, key = u64(id) ~ 2}).clicked {
		cal_state.focus = calendar_settle(options, date_add_months(cal_state.focus, 1))
		ui.dirty = true
	}
	leave(ui)

	invariant(
		date_valid(cal_state.focus) && cal_state.focus == calendar_clamp(cal_state.focus),
		"dui: calendar shows a month outside its years",
	)
	focus_date = cal_state.focus
	month_title = fmt.tprintf("%s %d", month_name(locale, focus_date.month), focus_date.year)

	columns := make([]Size, 7, ui.temp)
	for &column in columns {
		column = fixed(CALENDAR_CELL)
	}
	enter_node(
		ui,
		sub_id(id, 3),
		{columns = columns, gap = 2, row_gap = 2, role = .Grid, label = month_title},
	)

	for column_idx in 0 ..< 7 {
		name := weekday_short(locale, locale.first_weekday + column_idx)
		header_id := sub_id(id, 0x400 + u64(column_idx))
		enter_node(
			ui,
			header_id,
			{
				height = fixed(24),
				align = .Center,
				justify = .Center,
				role = .Column_Header,
				label = name,
				text = {color = ui.styles.muted.color, size = ui.styles.muted.size},
			},
		)
		text_idx := add_node(ui, sub_id(header_id, 1), .Text, {})
		set_text(ui, text_idx, name)
		leave(ui)
	}

	first_day := Date{focus_date.year, focus_date.month, 1}
	lead_days := (weekday(first_day) - locale.first_weekday + 7) % 7
	for i in 0 ..< lead_days {
		add_node(ui, sub_id(id, 0x500 + u64(i)), .Box, {height = fixed(CALENDAR_CELL)})
	}

	primary := button_style.variants[.Primary]
	hovered: Date
	for day in 1 ..= days_in_month(focus_date.year, focus_date.month) {
		date := Date{focus_date.year, focus_date.month, day}
		cell_id := calendar_cell_id(id, date)
		cell := interact(ui, cell_id)
		unavailable := date_unavailable(options, date)
		selected := date == value^
		is_focus := date == focus_date
		if cell.hovered do hovered = date

		if cell.clicked && !cell.by_key && !unavailable && range != nil {
			cal_state.focus = date
			if calendar_range_pick(ui, cal_state, range, date) {
				result.changed = true
				result.submitted = true
			}
		} else if cell.clicked && !cell.by_key && !unavailable {
			value^ = date
			cal_state.focus = date
			result.changed = true
			result.submitted = true
			ui.dirty = true
			selected = true
		}

		if cell.focused && !is_focus do cal_state.focus = date

		edge := selected
		span := false
		if range != nil && cal_state.pending {
			edge = date == cal_state.anchor
			selected = edge
			preview := cal_state.hover
			if !date_valid(preview) do preview = cal_state.anchor

			span = date_between(date, cal_state.anchor, preview)
		} else if range != nil {
			edge = date == range.start || date == range.end
			selected =
				date_valid(range.start) &&
				date_valid(range.end) &&
				date_between(date, range.start, range.end)
			span = selected
		}

		cell_cursor: Cursor = .Pointer
		if unavailable do cell_cursor = .Not_Allowed

		cell_box := Box {
			width = fixed(CALENDAR_CELL),
			height = fixed(CALENDAR_CELL),
			radius = button_style.radius,
			align = .Center,
			justify = .Center,
			clickable = true,
			focusable = !unavailable,
			cursor = cell_cursor,
			role = .Grid_Cell,
			hover = {fill = option_style.hover},
		}
		if edge {
			cell_box.fill = primary.fill
			cell_box.text.color = primary.text
			cell_box.hover = {}
		} else if span {
			cell_box.fill = ui.styles.field.selection
		} else if date == options.today {
			cell_box.border = ui.styles.field.border
			cell_box.border_width = 1
		}

		if unavailable {
			cell_box.text.color = ui.styles.muted.color
			cell_box.opacity = 0.5
			cell_box.hover = {}
		}

		extra: Node_Flags = {.No_Tab}
		if is_focus do extra = {.Autofocus}

		cell_idx := enter_node(ui, cell_id, cell_box, extra)
		if selected {
			node_a11y_mut(ui, &ui.nodes[cell_idx]).states += {.Selected}
		}
		if unavailable {
			node_a11y_mut(ui, &ui.nodes[cell_idx]).states += {.Disabled}
		}

		text_idx := add_node(ui, sub_id(cell_id, 1), .Text, {})
		set_text(ui, text_idx, fmt.tprintf("%d", day))
		leave(ui)
	}

	if range != nil && cal_state.pending && hovered != cal_state.hover {
		cal_state.hover = hovered
		ui.dirty = true
	}

	leave(ui)
	leave(ui)

	return result
}

@(private)
Calendar_Popup :: struct {
	value:       ^Date,
	open:        ^bool,
	anchor:      Id,
	keep_focus:  bool,
	label:       string,
	unavailable: proc(date: Date) -> bool,
	today:       Date,
	range:       ^Date_Range,
}

// The calendar in a non-modal dialog under its anchor. Picking a day or Escape closes it.
@(private)
calendar_popup :: proc(ui: ^UI, id: Id, popup: Calendar_Popup) -> Result {
	result: Result
	layer_id := sub_id(id, CALENDAR_LAYER_TAG)
	if popup.open^ && layer_dismissed(ui, layer_id) {
		popup.open^ = false
		ui.dirty = true
	}
	if !popup.open^ do return result

	style := &ui.styles.popover
	label := popup.label
	if len(label) == 0 do label = "Choose a date"

	box := surface_layer_box(style.surface, fit(), .Dialog, label)
	layer_begin(
		ui,
		layer_id,
		{
			anchor = {
				to = popup.anchor,
				side = .Bottom,
				align = .Start,
				offset = style.offset,
				placement = style.placement,
			},
			dismissable = true,
			autofocus = !popup.keep_focus,
			keep_focus = popup.keep_focus,
			box = box,
		},
	)

	result = calendar_id(
		ui,
		sub_id(id, CALENDAR_LAYER_TAG + 1),
		popup.value,
		{unavailable = popup.unavailable, today = popup.today},
		popup.range,
	)
	if (result.changed && popup.range == nil) || key_pressed(ui, .Escape) {
		popup.open^ = false
		ui.dirty = true
	}
	layer_end(ui)

	return result
}

Date_Field :: struct {
	label:         string,
	disabled:      bool,
	// Adds a calendar button with this label that opens a calendar dialog.
	picker_label:  string,
	// A click on the field opens the calendar; keys stay in the segments.
	open_on_click: bool,
	unavailable:   proc(date: Date) -> bool,
	today:         Date,
	key:           u64,
	style:         ^Field_Style,
}

@(private)
Date_Field_State :: struct {
	typed:         [4]u8,
	typed_len:     int,
	typed_segment: int,
	open:          bool,
	picker_open:   bool,
}

@(private = "file")
Segment :: enum u8 {
	Day,
	Month,
	Year,
}

@(private = "file")
SEGMENT_NAMES := [Segment]string {
	.Day   = "Day",
	.Month = "Month",
	.Year  = "Year",
}

@(private = "file")
SEGMENT_HINTS := [Segment]string {
	.Day   = "dd",
	.Month = "mm",
	.Year  = "yyyy",
}

@(private = "file")
segment_order :: proc(order: Date_Order) -> [3]Segment {
	switch order {
	case .DMY:
		return {.Day, .Month, .Year}
	case .YMD:
		return {.Year, .Month, .Day}
	case .MDY:
	}
	return {.Month, .Day, .Year}
}

@(private = "file")
segment_get :: proc(date: Date, segment: Segment) -> int {
	switch segment {
	case .Day:
		return date.day
	case .Month:
		return date.month
	case .Year:
		return date.year
	}

	return 0
}

@(private = "file")
segment_set :: proc(date: ^Date, segment: Segment, value: int) {
	switch segment {
	case .Day:
		date.day = value
	case .Month:
		date.month = value
	case .Year:
		date.year = value
	}

	if date.day > 0 && date.month > 0 {
		year := 2000
		if date.year > 0 do year = date.year

		date.day = min(date.day, days_in_month(year, date.month))
	}
}

@(private = "file")
segment_range :: proc(date: Date, segment: Segment) -> (int, int) {
	switch segment {
	case .Day:
		if date.month > 0 {
			year := 2000
			if date.year > 0 do year = date.year

			return 1, days_in_month(year, date.month)
		}
		return 1, 31
	case .Month:
		return 1, 12
	case .Year:
		return 1, 9999
	}

	return 0, 0
}

// Day, month and year segments in locale order. Left and Right move between them,
// Up and Down step with wrap, digits fill a segment and move on once it is complete.
date_field :: proc(
	ui: ^UI,
	value: ^Date,
	options: Date_Field = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil do style = &ui.styles.field

	id := make_id(ui, loc, options.key)
	result := interact(ui, id)
	field_state, _ := get_state(ui, id, Date_Field_State)
	order := segment_order(ui.locale.date_order)

	segment_ids: [3]Id
	focused_at := -1
	for segment, slot in order {
		segment_ids[slot] = sub_id(id, 0x5e9 + u64(segment))
		if ui.focus == segment_ids[slot] do focused_at = slot
	}

	if focused_at != field_state.typed_segment {
		field_state.typed_len = 0
		field_state.typed_segment = focused_at
	}

	if options.disabled {
		field_state.open = false
		field_state.picker_open = false
	}

	old_value := value^
	if focused_at >= 0 && !options.disabled {
		segment := order[focused_at]
		segment_min, segment_max := segment_range(value^, segment)
		current := segment_get(value^, segment)
		next_slot := focused_at

		if key_pressed(ui, key_mirrored(ui, .Left)) {
			next_slot = max(focused_at - 1, 0)
		}
		if key_pressed(ui, key_mirrored(ui, .Right)) {
			next_slot = min(focused_at + 1, 2)
		}
		if key_pressed(ui, .Up) {
			start := current
			if current == 0 {
				start = segment_get(options.today, segment) - 1
				if start < segment_min - 1 do start = segment_min - 1
			}

			next_value := start + 1
			if start >= segment_max do next_value = segment_min

			segment_set(value, segment, next_value)
			field_state.typed_len = 0
		}
		if key_pressed(ui, .Down) {
			start := current
			if current == 0 {
				start = segment_get(options.today, segment) + 1
				if start <= segment_min do start = segment_max + 1
			}

			prev_value := start - 1
			if start <= segment_min do prev_value = segment_max

			segment_set(value, segment, prev_value)
			field_state.typed_len = 0
		}
		if key_pressed(ui, .Backspace) || key_pressed(ui, .Delete) {
			segment_set(value, segment, 0)
			field_state.typed_len = 0
		}
		if field_state.open && key_pressed(ui, .Escape) {
			field_state.open = false
			ui.dirty = true
		}

		max_digits := 2
		if segment == .Year do max_digits = 4

		for &event in ui.events {
			if event.handled || event.kind != .Text do continue

			event.handled = true
			for digit in transmute([]u8)event.text {
				if digit < '0' || digit > '9' do continue

				if field_state.typed_len >= max_digits {
					field_state.typed_len = 0
				}
				field_state.typed[field_state.typed_len] = digit
				field_state.typed_len += 1

				typed := 0
				for typed_idx in 0 ..< field_state.typed_len {
					typed = typed * 10 + int(field_state.typed[typed_idx] - '0')
				}

				type_max := segment_max
				if segment == .Day do type_max = 31

				if typed > type_max {
					field_state.typed[0] = digit
					field_state.typed_len = 1
					typed = int(digit - '0')
				}
				if typed > 0 || segment == .Year {
					segment_set(value, segment, typed)
				}

				complete := field_state.typed_len >= max_digits || typed * 10 > type_max
				if complete {
					field_state.typed_len = 0
					next_slot = min(focused_at + 1, 2)
				}
			}
		}

		if next_slot != focused_at {
			set_focus(ui, segment_ids[next_slot], true)
			field_state.typed_len = 0
			field_state.typed_segment = next_slot
		}
	}

	if value^ != old_value {
		result.changed = true
		ui.dirty = true
	}

	focus_within := focused_at >= 0
	frame := Box {
		dir = .Row,
		align = .Center,
		gap = 2,
		height = fixed(style.height),
		padding = {style.padding.left, 0, style.padding.right, 0},
		radius = style.radius,
		fill = style.fill,
		border = style.border,
		border_width = style.border_width,
		clickable = options.open_on_click && !options.disabled,
		role = .Group,
		label = options.label,
		text = style.text,
		disabled = options.disabled,
		cursor = .Text,
		hover = {border = style.hover_border},
	}
	if focus_within {
		frame.fill = style.focus_fill
		frame.border = style.focus_border
		frame.shadow = {
			color  = style.ring,
			spread = style.ring_spread,
		}
	}
	frame_idx := enter_node(ui, id, frame)
	frame_a11y := node_a11y_mut(ui, &ui.nodes[frame_idx])
	frame_a11y.value = date_iso(value^, ui.temp)
	// A click opens a calendar. A group can't have a popup, so assistive technology is told it
	// expands, which also lets it open and close the calendar.
	if options.open_on_click && field_state.open {
		frame_a11y.states += {.Expanded}
	} else if options.open_on_click {
		frame_a11y.states += {.Collapsed}
	}

	clicked := result.clicked
	separator := ui.locale.date_sep
	if len(separator) == 0 do separator = "/"

	for segment, slot in order {
		if slot > 0 {
			separator_idx := add_node(
				ui,
				sub_id(id, 0x5e0 + u64(slot)),
				.Text,
				{text = {color = style.placeholder}},
				{.Hidden_A11y},
			)
			node_text_mut(ui, &ui.nodes[separator_idx]).text = tclone(ui, separator)
		}

		segment_id := segment_ids[slot]
		segment_result := interact(ui, segment_id)
		clicked ||= segment_result.clicked && !segment_result.by_key
		part := segment_get(value^, segment)
		segment_min, segment_max := segment_range(value^, segment)
		focused := ui.focus == segment_id

		shown := SEGMENT_HINTS[segment]
		if part > 0 {
			width := 1
			if ui.locale.pad_date do width = 2
			if segment == .Year do width = 4

			shown = fmt.tprintf("%0*d", width, part)
		}

		segment_box := Box {
			width = fit(24),
			height = fit(24),
			align = .Center,
			justify = .Center,
			padding = {2, 1, 2, 1},
			radius = 3,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Spin_Button,
			label = SEGMENT_NAMES[segment],
			focus = {border = {1, 1, 1, 0}},
			cursor = .Text,
		}
		if part == 0 do segment_box.text.color = style.placeholder
		if focused do segment_box.fill = style.selection

		segment_idx := enter_node(ui, segment_id, segment_box)
		segment_a11y := node_a11y_mut(ui, &ui.nodes[segment_idx])
		segment_a11y.num = f64(part)
		segment_a11y.min = f64(segment_min)
		segment_a11y.max = f64(segment_max)
		if part > 0 {
			segment_a11y.value = fmt.aprint(part, allocator = ui.temp)
		}

		add_label_text(ui, sub_id(segment_id, 1), shown)
		leave(ui)

		if ui.a11y_step_id == segment_id && !options.disabled {
			step := ui.a11y_step
			ui.a11y_step_id = 0
			stepped := part + step
			if part == 0 {
				stepped = segment_max
				if step > 0 do stepped = segment_min
			}
			if stepped > segment_max do stepped = segment_min
			if stepped < segment_min do stepped = segment_max

			segment_set(value, segment, stepped)
			result.changed = true
			ui.dirty = true
		}
	}

	if options.open_on_click && clicked && !options.disabled {
		field_state.open = !field_state.open
		ui.dirty = true
	}

	if len(options.picker_label) > 0 {
		add_node(ui, sub_id(id, 0x5ace), .Box, {width = grow()})
		picker := button(
			ui,
			"",
			{
				variant = .Ghost,
				size = .Small,
				icon_svg = CALENDAR_SVG,
				label = options.picker_label,
				disabled = options.disabled,
				key = u64(id) ~ 0xca1,
			},
		)
		picker_a11y := node_a11y_mut(ui, &ui.nodes[ui.last_node])
		picker_a11y.states += {.Has_Popup}
		if field_state.picker_open {
			picker_a11y.states += {.Expanded}
		}

		if picker.clicked {
			field_state.picker_open = !field_state.picker_open
			ui.dirty = true
		}

		calendar_popup(
			ui,
			sub_id(id, 0xd1a),
			{
				value = value,
				open = &field_state.picker_open,
				anchor = picker.id,
				unavailable = options.unavailable,
				today = options.today,
			},
		)
	}

	leave(ui)

	if options.open_on_click {
		picked := calendar_popup(
			ui,
			sub_id(id, 0xd1b),
			{
				value = value,
				open = &field_state.open,
				anchor = id,
				keep_focus = true,
				unavailable = options.unavailable,
				today = options.today,
			},
		)
		if picked.changed {
			set_focus(ui, segment_ids[0], false)
		}
	}
	if value^ != old_value do result.changed = true

	ui.last_id = id
	ui.last_node = frame_idx

	return result
}

Date_Picker :: struct {
	label:       string,
	placeholder: string,
	disabled:    bool,
	unavailable: proc(date: Date) -> bool,
	today:       Date,
	width:       Size,
	key:         u64,
}

@(private)
Date_Picker_State :: struct {
	open: bool,
}

// A button showing the date in the locale's format; it opens a calendar dialog.
date_picker :: proc(
	ui: ^UI,
	value: ^Date,
	options: Date_Picker = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	picker_state, _ := get_state(ui, sub_id(id, 0xda7e), Date_Picker_State)

	shown := format_date(ui.locale, value^)
	text := shown
	if len(text) == 0 {
		text = options.placeholder
		if len(text) == 0 do text = "Pick a date"
	}

	result := interact(ui, id)
	box := button_box(
		ui,
		{
			variant = .Outline,
			width = options.width,
			disabled = options.disabled,
			label = options.label,
		},
	)
	box.justify = .Start

	trigger_idx := enter_node(ui, id, box)
	trigger_a11y := node_a11y_mut(ui, &ui.nodes[trigger_idx])
	trigger_a11y.value = tclone(ui, shown)
	trigger_a11y.states += {.Has_Popup}
	if picker_state.open {
		trigger_a11y.states += {.Expanded}
	}

	icon_source(ui, id, 1, .None, CALENDAR_SVG, "", ui.styles.button.icon_size)
	add_label_text(ui, sub_id(id, 2), text)
	leave(ui)

	if result.clicked && !options.disabled {
		picker_state.open = !picker_state.open
		ui.dirty = true
	}
	if options.disabled do picker_state.open = false

	picked := calendar_popup(
		ui,
		id,
		{
			value = value,
			open = &picker_state.open,
			anchor = id,
			unavailable = options.unavailable,
			today = options.today,
		},
	)
	result.changed = picked.changed
	result.open = picker_state.open

	ui.last_id = id
	ui.last_node = trigger_idx

	return result
}

// A button showing a span of dates; its calendar dialog picks the start, then the end.
date_range_picker :: proc(
	ui: ^UI,
	value: ^Date_Range,
	options: Date_Picker = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	picker_state, _ := get_state(ui, sub_id(id, 0xda7e), Date_Picker_State)

	shown := ""
	if date_valid(value.start) && date_valid(value.end) {
		shown = fmt.tprintf(
			"%s – %s",
			format_date(ui.locale, value.start),
			format_date(ui.locale, value.end),
		)
	}
	text := shown
	if len(text) == 0 {
		text = options.placeholder
		if len(text) == 0 do text = "Pick a range"
	}

	result := interact(ui, id)
	box := button_box(
		ui,
		{
			variant = .Outline,
			width = options.width,
			disabled = options.disabled,
			label = options.label,
		},
	)
	box.justify = .Start

	trigger_idx := enter_node(ui, id, box)
	trigger_a11y := node_a11y_mut(ui, &ui.nodes[trigger_idx])
	trigger_a11y.value = tclone(ui, shown)
	trigger_a11y.states += {.Has_Popup}
	if picker_state.open {
		trigger_a11y.states += {.Expanded}
	}

	icon_source(ui, id, 1, .None, CALENDAR_SVG, "", ui.styles.button.icon_size)
	add_label_text(ui, sub_id(id, 2), text)
	leave(ui)

	if result.clicked && !options.disabled {
		picker_state.open = !picker_state.open
		ui.dirty = true
	}
	if options.disabled do picker_state.open = false

	picked := calendar_popup(
		ui,
		id,
		{
			value = &value.start,
			open = &picker_state.open,
			anchor = id,
			label = "Choose a range",
			unavailable = options.unavailable,
			today = options.today,
			range = value,
		},
	)
	result.changed = picked.changed
	result.open = picker_state.open

	ui.last_id = id
	ui.last_node = trigger_idx

	return result
}
