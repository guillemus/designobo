package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "base:runtime"
import "core:c"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "db"
import "design"
import "look"
import "platform"
import "render"
import "theme"

FP_W :: f32(780)
FP_H :: f32(560)
FP_HEAD_H :: f32(52)
FP_SIDE_W :: f32(172)
FP_LIST_W :: f32(300)
FP_ROW_H :: f32(56)
FP_ROW_GAP :: f32(4)
FP_SECTION_H :: f32(28)
FP_CONFIRM_H :: f32(116)
FP_THEME_INDENT :: f32(200)
FP_SAMPLE :: "Grow a garden that grows with you"
FP_UPPER :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
FP_LOWER :: "abcdefghijklmnopqrstuvwxyz 0123456789 & ?!"
FP_SPECIMEN_FILL :: Color{0x1f, 0x21, 0x26, 255}
FP_STAR :: Color{0xf0, 0xb3, 0x5a, 255}
FP_ERROR :: Color{0xf2, 0x72, 0x6b, 255}
FP_ERROR_FILL :: Color{0xf2, 0x72, 0x6b, 20}
FP_ERROR_LINE :: Color{0xf2, 0x72, 0x6b, 90}
FP_PICKED :: Color{0x20, 0x3a, 0x52, 255}
FP_META :: theme.TYPE_META
FP_UI :: theme.TYPE_BODY
FP_NAME :: theme.TYPE_EMPHASIS
FP_SAMPLE_TYPE :: theme.TYPE_HEADING

when ODIN_OS == .Darwin {
	FP_THIS_COMPUTER :: "this Mac"
	FP_ON_THIS_COMPUTER :: "on this Mac"
	FP_INSTALLED_TITLE :: "Installed on this Mac"
} else {
	FP_THIS_COMPUTER :: "this computer"
	FP_ON_THIS_COMPUTER :: "on this computer"
	FP_INSTALLED_TITLE :: "Installed on this computer"
}

Font_Pick_Category :: enum u8 {
	All,
	Starred,
	Yours,
	Installed,
	Sans,
	Serif,
	Display,
	Handwriting,
	Mono,
}

Font_Pick_Target :: enum u8 {
	Layer,
	Theme_Var,
}

Font_Pick_Status :: enum u8 {
	Ready,
	Loading,
	Failed,
}

Font_Picker :: struct {
	open:        bool,
	target:      Font_Pick_Target,
	id:          string,
	page:        i64,
	anchor:      Rect,
	opened_tick: u64,
	category:    Font_Pick_Category,
	query:       strings.Builder,
	family:      string,
	weight:      int,
	used_family: string,
	used_weight: int,
	starred:     [dynamic]string,
	starred_gen: int,
	error:       string,
	removing:    string,
	uses:        int,
	reveal:      bool,
	preview_top: bool,
}

font_picker: Font_Picker

@(private = "file")
Fp_List :: struct {
	items:     [dynamic]Fp_Item,
	key:       string,
	elsewhere: int,
}

@(private = "file")
fp_list_cache: Fp_List

Fp_Item_Kind :: enum u8 {
	Section,
	Font,
	Confirm,
}

Fp_Item :: struct {
	kind:  Fp_Item_Kind,
	title: string,
	font:  design.Font,
	yours: bool,
}

Fp_Files_In :: struct {
	mutex: sync.Mutex,
	paths: [dynamic]string,
}

@(private = "file")
fp_files_in: Fp_Files_In

@(private = "file")
fp_filters := [?]sdl.DialogFileFilter{{"Fonts", "ttf;otf;woff;woff2"}}

FP_CATEGORIES := [Font_Pick_Category]string {
	.All         = "All",
	.Starred     = "Starred",
	.Yours       = "Yours",
	.Installed   = "Installed",
	.Sans        = "Sans serif",
	.Serif       = "Serif",
	.Display     = "Display",
	.Handwriting = "Handwriting",
	.Mono        = "Mono",
}

FP_CATEGORY_KEYS := [Font_Pick_Category]string {
	.All         = "",
	.Starred     = "",
	.Yours       = "",
	.Installed   = "",
	.Sans        = "sans",
	.Serif       = "serif",
	.Display     = "display",
	.Handwriting = "handwriting",
	.Mono        = "mono",
}

FP_WEIGHT_NAMES := [9]string {
	"Thin",
	"ExtraLight",
	"Light",
	"Regular",
	"Medium",
	"SemiBold",
	"Bold",
	"ExtraBold",
	"Black",
}

font_picker_toggle :: proc(id, family: string, weight: int, anchor: Rect, target := Font_Pick_Target.Layer) {
	if font_picker_targets(id, target) {
		font_picker_close()
		return
	}

	color_picker_close()
	font_picker.open = true
	font_picker.target = target
	fp_set(&font_picker.id, id)
	font_picker.page = app.page
	font_picker.anchor = anchor
	font_picker.opened_tick = clock.ticks
	font_picker.category = .All
	fp_set(&font_picker.family, family)
	font_picker.weight = weight
	fp_set(&font_picker.used_family, family)
	font_picker.used_weight = weight
	fp_set(&font_picker.error, "")
	fp_set(&font_picker.removing, "")
	font_picker.reveal = true
	strings.builder_reset(&font_picker.query)
	fp_load_starred()
}

font_picker_close :: proc() {
	font_picker.open = false
	fp_set(&font_picker.removing, "")
}

@(private = "file")
fp_set :: proc(field: ^string, value: string) {
	if field^ == value {
		return
	}
	old := field^
	field^ = strings.clone(value, runtime.heap_allocator())
	delete(old, runtime.heap_allocator())
}

font_picker_targets :: proc(id: string, target := Font_Pick_Target.Layer) -> bool {
	return font_picker_targets_any(target) && font_picker.id == id
}

font_picker_targets_any :: proc(target: Font_Pick_Target) -> bool {
	return font_picker.open && font_picker.target == target
}

@(private = "file")
fp_load_starred :: proc() {
	for family in font_picker.starred {
		delete(family, runtime.heap_allocator())
	}
	delete(font_picker.starred)
	font_picker.starred = db.starred_fonts(runtime.heap_allocator())
	font_picker.starred_gen += 1
}

@(private = "file")
fp_is_starred :: proc(family: string) -> bool {
	for starred in font_picker.starred {
		if strings.equal_fold(starred, family) {
			return true
		}
	}
	return false
}

@(private = "file")
fp_toggle_star :: proc(family: string) {
	db.set_font_starred(family, !fp_is_starred(family))
	fp_load_starred()
}

@(private = "file")
fp_preview :: proc(family: string, weight := 0) {
	fp_set(&font_picker.family, family)
	if weight > 0 {
		font_picker.weight = weight
	}
	fp_set(&font_picker.removing, "")
}

@(private = "file")
fp_nearest :: proc(font: design.Font, weight: int) -> int {
	if len(font.weights) == 0 {
		return weight
	}
	return nearest_weight(font.weights, weight)
}

@(private = "file")
fp_still_valid :: proc() -> bool {
	if font_picker.target == .Theme_Var {
		return theme_editor.open
	}
	if font_picker.page != app.page || app.focus || theme_editor.open {
		return false
	}
	return len(app.selection) == 1 && app.selection[0] == font_picker.id
}

@(private = "file")
fp_escape :: proc() -> bool {
	for &event in platform.state.events {
		if event.kind == .Key && !event.used && event.key == sdl.K_ESCAPE && event.mods == {} {
			event.used = true
			return true
		}
	}
	return false
}

@(private = "file")
fp_category_label :: proc(category: string) -> string {
	switch category {
	case "sans":
		return "Sans serif"
	case "serif":
		return "Serif"
	case "display":
		return "Display"
	case "handwriting":
		return "Handwriting"
	case "mono":
		return "Mono"
	}
	return ""
}

@(private = "file")
fp_font_label :: proc(font: design.Font) -> string {
	if font.symbols {
		return "Symbols"
	}
	return fp_category_label(font.category)
}

@(private = "file")
fp_custom :: proc(family: string) -> bool {
	return strings.to_lower(family, context.temp_allocator) in fonts.custom
}

FP_PREVIEWS_AT_ONCE :: 24

@(private = "file")
fp_previews_pending: int

@(private = "file")
fp_preview_family :: proc(family: string) -> string {
	preview := strings.concatenate({FONT_PREVIEW, family}, tick_alloc())
	if font_cached(preview) {
		return preview
	}
	if fonts.offline || fp_previews_pending >= FP_PREVIEWS_AT_ONCE || strings.contains(family, "Emoji") {
		return ""
	}
	if !(preview in fonts.queued) {
		fp_previews_pending += 1
	}
	return preview
}

@(private = "file")
fp_cached :: proc(font: design.Font) -> bool {
	if fp_custom(font.family) || installed_family(font.family) {
		return true
	}
	return font_cached(google_face_key(font, 400))
}

@(private = "file")
fp_status :: proc(family: string, weight: int) -> (Font_Pick_Status, string) {
	if fp_custom(family) {
		return .Ready, ""
	}

	font, found := design.lookup_google_font(family)
	if !found || font_cached(google_face_key(font, weight)) {
		return .Ready, ""
	}

	key := sample_key(font, weight)
	if font_cached(key) {
		return .Ready, ""
	}
	if fonts.offline {
		return .Failed, "Downloads are turned off for this run."
	}
	if key in fonts.failed {
		return .Failed, "Couldn't reach Google Fonts. Check your connection and try again."
	}

	sample_source(font.family, i32(weight))
	return .Loading, ""
}

// The family the specimen draws in at a weight: the whole font when it's here, else its sample.
@(private = "file")
fp_shown_family :: proc(family: string, weight: int) -> string {
	font, is_google := design.lookup_google_font(family)
	if !is_google || fp_custom(family) || font_cached(google_face_key(font, weight)) {
		return family
	}
	return strings.concatenate({FONT_SAMPLE, font.family}, tick_alloc())
}

@(private = "file")
fp_retry :: proc(family: string, weight: int) {
	font, found := design.lookup_google_font(family)
	if !found {
		return
	}

	key := sample_key(font, weight)
	if failed_key, _ := delete_key(&fonts.failed, key); failed_key != "" {
		delete(failed_key, runtime.heap_allocator())
	}
	sample_source(font.family, i32(weight))
}

@(private = "file")
fp_rank :: proc(family, query: string) -> int {
	if query == "" {
		return 0
	}

	name := strings.to_lower(family, context.temp_allocator)
	at := strings.index(name, query)
	if at < 0 {
		return -1
	}
	if at == 0 {
		return 0
	}
	if name[at - 1] == ' ' {
		return 1
	}
	return 2
}

@(private = "file")
Fp_Ranked :: struct {
	font: design.Font,
	rank: int,
}

@(private = "file")
fp_section :: proc(items: ^[dynamic]Fp_Item, title: string, fonts_in: []Fp_Ranked, yours: bool) {
	if len(fonts_in) == 0 {
		return
	}

	slice.stable_sort_by(fonts_in, proc(a, b: Fp_Ranked) -> bool {
		return a.rank < b.rank
	})
	append(items, Fp_Item{kind = .Section, title = title})
	for ranked in fonts_in {
		item := Fp_Item {
			kind  = .Font,
			font  = ranked.font,
			yours = yours,
		}
		if yours && strings.equal_fold(font_picker.removing, ranked.font.family) {
			item.kind = .Confirm
		}
		append(items, item)
	}
}

@(private = "file")
fp_items :: proc(query: string) -> []Fp_Item {
	key := tprintf(
		"%d/%d/%d/%s/%s",
		int(font_picker.category),
		fonts.hash,
		font_picker.starred_gen,
		font_picker.removing,
		query,
	)
	if key != fp_list_cache.key {
		fp_set(&fp_list_cache.key, key)
		if fp_list_cache.items.allocator.procedure == nil {
			fp_list_cache.items = make([dynamic]Fp_Item, runtime.heap_allocator())
		}
		clear(&fp_list_cache.items)
		fp_build_items(query, &fp_list_cache.items)
		fp_list_cache.elsewhere = 0
		if len(fp_list_cache.items) == 0 && query != "" && font_picker.category != .All {
			fp_list_cache.elsewhere = fp_count_matches(query)
		}
	}
	return fp_list_cache.items[:]
}

@(private = "file")
fp_count_matches :: proc(query: string) -> int {
	count := 0
	for font in design.google_font_list() {
		count += fp_rank(font.family, query) >= 0 ? 1 : 0
	}
	for font in design.custom_font_list(tick_alloc()) {
		count += fp_rank(font.family, query) >= 0 ? 1 : 0
	}
	for font in design.installed_font_list(tick_alloc()) {
		if _, is_google := design.lookup_google_font(font.family); !is_google {
			count += fp_rank(font.family, query) >= 0 ? 1 : 0
		}
	}
	return count
}

@(private = "file")
fp_build_items :: proc(query: string, items: ^[dynamic]Fp_Item) {
	allocator := tick_alloc()
	category := font_picker.category
	wanted := FP_CATEGORY_KEYS[category]

	starred := make([dynamic]Fp_Ranked, allocator)
	if category != .Yours && category != .Installed {
		for family in font_picker.starred {
			font, found := design.lookup_font(family)
			if !found || (wanted != "" && font.category != wanted) {
				continue
			}
			if rank := fp_rank(font.family, query); rank >= 0 {
				append(&starred, Fp_Ranked{font, rank})
			}
		}
	}

	yours := make([dynamic]Fp_Ranked, allocator)
	if category == .All || category == .Yours {
		for font in design.custom_font_list(allocator) {
			if rank := fp_rank(font.family, query); rank >= 0 {
				append(&yours, Fp_Ranked{font, rank})
			}
		}
	}

	google := make([dynamic]Fp_Ranked, allocator)
	if category != .Starred && category != .Yours && category != .Installed {
		for font in design.google_font_list() {
			if wanted != "" && font.category != wanted {
				continue
			}
			rank := fp_rank(font.family, query)
			if rank < 0 {
				continue
			}
			append(&google, Fp_Ranked{font, rank})
		}
	}

	installed := make([dynamic]Fp_Ranked, allocator)
	if category == .All || category == .Installed {
		for font in design.installed_font_list(allocator) {
			if _, is_google := design.lookup_google_font(font.family); is_google {
				continue
			}
			if rank := fp_rank(font.family, query); rank >= 0 {
				append(&installed, Fp_Ranked{font, rank})
			}
		}
	}

	fp_section(items, "Starred", starred[:], false)
	fp_section(items, "Yours", yours[:], true)
	fp_section(items, "Google Fonts", google[:], false)
	fp_section(items, FP_INSTALLED_TITLE, installed[:], false)
}

@(private = "file")
fp_item_h :: proc(item: Fp_Item) -> f32 {
	switch item.kind {
	case .Section:
		return FP_SECTION_H
	case .Font:
		return FP_ROW_H
	case .Confirm:
		return FP_CONFIRM_H
	}
	return 0
}

font_picker_add :: proc(paths: []string) {
	installed := ""
	for path in paths {
		name := filepath.base(path)
		if !is_font_path(path) {
			fp_set(&font_picker.error, tprintf("%s isn't a font. Add a .ttf, .otf, .woff or .woff2 file.", name))
			continue
		}

		bytes, err := os.read_entire_file(path, tick_alloc())
		if err != nil {
			fp_set(&font_picker.error, tprintf("Can't read %s.", name))
			continue
		}

		family, install_err := install_font(bytes)
		if install_err != "" {
			fp_set(&font_picker.error, tprintf("%s %s.", name, install_err))
			continue
		}

		render.font_family_arrived(family)
		installed = family
	}

	if installed == "" {
		return
	}

	fp_set(&font_picker.error, "")
	font_picker.category = .Yours
	strings.builder_reset(&font_picker.query)
	if font, found := design.lookup_font(installed); found {
		fp_preview(installed, fp_nearest(font, 400))
	} else {
		fp_preview(installed, 400)
	}
	font_picker.reveal = true
	if app.screen == .Editor {
		reload_page()
	}
}

@(private = "file")
fp_dialog_done :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	if filelist == nil {
		return
	}

	sync.mutex_lock(&fp_files_in.mutex)
	for i := 0; filelist[i] != nil; i += 1 {
		append(&fp_files_in.paths, strings.clone_from_cstring(filelist[i]))
	}
	sync.mutex_unlock(&fp_files_in.mutex)

	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

@(private = "file")
fp_open_dialog :: proc() {
	sdl.ShowOpenFileDialog(
		fp_dialog_done,
		nil,
		platform.state.window,
		&fp_filters[0],
		c.int(len(fp_filters)),
		nil,
		true,
	)
}

@(private = "file")
fp_take_files :: proc() {
	sync.mutex_lock(&fp_files_in.mutex)
	paths := slice.clone(fp_files_in.paths[:], tick_alloc())
	for &path in paths {
		owned := path
		path = strings.clone(owned, tick_alloc())
		delete(owned, runtime.heap_allocator())
	}
	clear(&fp_files_in.paths)
	sync.mutex_unlock(&fp_files_in.mutex)

	if len(paths) > 0 && font_picker.open {
		font_picker_add(paths)
	}
}

@(private = "file")
fp_use :: proc(family: string, weight: int) {
	if font_picker.target == .Theme_Var {
		theme_font_use(font_picker.id, family)
		font_picker_close()
		return
	}
	styles := make(design.Styles, allocator = tick_alloc())
	styles["font-family"] = family
	styles["font-weight"] = tprintf("%d", weight)
	set_styles(font_picker.id, styles)
	font_picker_close()
}

@(private = "file")
fp_font :: proc(family: string, weight: int) -> doui.Font {
	if family == "" {
		return doui_font(.Regular)
	}
	return doui.Font(render.font_intern(family, i32(weight), false) + 1)
}

@(private = "file")
fp_text :: proc(
	content: string,
	type: theme.Type,
	color: Color,
	family := "",
	weight := 400,
	wrap := false,
	width := doui.Size{},
	key := 0,
	loc := #caller_location,
) {
	options := doui.Text_Options {
		font        = fp_font(family, weight),
		size        = type.size,
		line_height = type.line_height,
		color       = color,
		nowrap      = !wrap,
		ellipsis    = !wrap,
		width       = width,
		key         = u64(key),
	}
	if family == "" {
		ui_weight := look.Weight.Regular
		if weight >= 600 {
			ui_weight = .Semibold
		} else if weight >= 500 {
			ui_weight = .Medium
		}
		options.font = doui_font(ui_weight)
	}
	_ = doui.text(&doui_host.ctx, content, options, loc)
}

font_picker_ui :: proc(target := Font_Pick_Target.Layer) {
	fp_take_files()
	if !font_picker.open do return

	if !fp_still_valid() {
		font_picker_close()
		return
	}
	if font_picker.target != target do return

	if fp_escape() {
		if font_picker.removing != "" {
			fp_set(&font_picker.removing, "")
		} else {
			font_picker_close()
			return
		}
	}

	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), 0)
	previous, has_rect := ctx.previous[id]
	mouse := ctx.pointer.pos
	pressed_outside :=
		ctx.pointer.pressed[.Left] &&
		has_rect &&
		!doui.rect_contains(previous.rect, mouse) &&
		!(target == .Layer && contains(inspector_state.panel, mouse)) &&
		clock.ticks != font_picker.opened_tick
	if pressed_outside {
		font_picker_close()
		return
	}

	panel_x := max(inspector_rect().x - INSET - FP_W, INSET)
	panel_y := clamp(font_picker.anchor.y - 80, TITLE_H, max(platform.state.h - FP_H - INSET, TITLE_H))
	if target == .Theme_Var {
		max_x := max(platform.state.w - FP_W - INSET, INSET)
		panel_x = clamp(font_picker.anchor.x + FP_THEME_INDENT, INSET, max_x)
		below := font_picker.anchor.y + font_picker.anchor.h + 8
		panel_y = clamp(below, TITLE_H, max(platform.state.h - FP_H - INSET, TITLE_H))
	}

	panel := doui.Box {
		dir = .Column,
		width = doui.fixed(FP_W),
		height = doui.fixed(FP_H),
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		clip = true,
		block_pointer = true,
	}
	anchor := doui.Anchor {
		mode = .Rect,
		rect = {panel_x + FP_W, panel_y, 0, 0},
		side = .Left,
	}
	doui.layer_begin(ctx, id, {anchor = anchor, keep_focus = true, box = panel})
	fp_head()
	body := doui.Box {
		dir    = .Row,
		width  = doui.grow(),
		height = doui.grow(),
	}
	if doui.row(ctx, body) {
		fp_sidebar()

		query := strings.trim_space(strings.to_string(font_picker.query))
		lower_query := strings.to_lower(query, tick_alloc())
		items := fp_items(lower_query)
		if font_picker.preview_top {
			font_picker.preview_top = false
			for item in items {
				if item.kind == .Font && lower_query != "" {
					fp_preview(item.font.family, fp_nearest(item.font, font_picker.weight))
					break
				}
			}
		}
		fp_list(items, query)
		fp_specimen()
	}
	doui.layer_end(ctx)
}

@(private = "file")
fp_head :: proc() {
	ctx := &doui_host.ctx
	head := doui.Box {
		width = doui.grow(),
		height = doui.fixed(FP_HEAD_H),
		padding = doui.all(10),
		gap = 10,
		align = .Center,
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {bottom = 1},
	}
	if doui.row(ctx, head) {
		field_style := new_clone(ctx.styles.field, tick_alloc())
		field_style.height = 32
		field_style.padding = {
			left  = 10,
			right = 10,
		}
		field_style.gap = 8
		field_style.fill = theme.SURFACE_RAISED
		field_style.border = {}
		field_style.border_width = 1
		field_style.focus_border = theme.ACCENT
		field_style.text = doui_text_style({variant = .Body})
		field := doui.Field {
			width            = doui.grow(),
			label            = "Search fonts",
			placeholder      = "Search fonts",
			autofocus        = true,
			style            = field_style,
			revert_on_escape = true,
		}
		result := doui.field_begin(ctx, &font_picker.query, field)
		dk_icon(.Search, theme.MUTED, 14)
		doui.field_text(ctx)
		doui.field_end(ctx)
		if result.changed {
			font_picker.reveal = true
			font_picker.preview_top = true
		}
		if result.cancelled {
			font_picker_close()
		}
		if result.submitted {
			if font_picker.family != "" {
				fp_use(font_picker.family, font_picker.weight)
			}
		}

		if dk_button("Add font file…", icon = .Plus, pad = 12, height = 32) {
			fp_open_dialog()
		}
		if dk_icon_button(.Close, "Close", size = 28) {
			font_picker_close()
		}
	}
}

@(private = "file")
fp_sidebar :: proc() {
	ctx := &doui_host.ctx
	side := doui.Box {
		dir = .Column,
		width = doui.fixed(FP_SIDE_W),
		height = doui.grow(),
		padding = doui.all(8),
		gap = 1,
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {right = 1},
	}
	if doui.column(ctx, side) {
		fp_category(.Starred, .Star)
		fp_category(.Yours, .Upload)
		fp_category(.Installed, .Laptop)
		if doui.row(ctx, {width = doui.grow(), height = doui.fixed(36), padding = {left = 8, top = 14}}) {
			fp_text("Google Fonts", FP_META, theme.MUTED, weight = 500)
		}
		fp_category(.All, .Grid)
		fp_category(.Sans, .None, "sans-serif", 400)
		fp_category(.Serif, .None, "serif", 400)
		fp_category(.Display, .None, "sans-serif", 800)
		fp_category(.Handwriting, .None, "cursive", 400)
		fp_category(.Mono, .Braces)
	}
}

@(private = "file")
fp_category :: proc(
	category: Font_Pick_Category,
	icon: look.Icon,
	glyph_family := "",
	glyph_weight := 400,
	loc := #caller_location,
) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, loc)
	result := doui.interact(ctx, id)
	picked := font_picker.category == category
	box := doui.Box {
		dir       = .Row,
		width     = doui.grow(),
		height    = doui.fixed(30),
		padding   = doui.pad(8, 0),
		gap       = 8,
		align     = .Center,
		radius    = theme.RADIUS_MD,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = FP_CATEGORIES[category],
	}
	if picked {
		box.fill = theme.SURFACE_RAISED
	} else if result.hovered {
		box.fill = theme.FILL
	}
	doui.enter_node(ctx, id, box)
	ink := picked ? theme.INK : theme.INK_SECONDARY
	if doui.row(ctx, {width = doui.fixed(22), justify = .Center, align = .Center}) {
		if icon != .None {
			dk_icon(icon, picked ? theme.INK : theme.MUTED, 14)
		} else {
			fp_text("Ag", FP_UI, picked ? theme.INK : theme.MUTED, glyph_family, glyph_weight)
		}
	}
	fp_text(FP_CATEGORIES[category], FP_UI, ink, weight = picked ? 500 : 400)
	doui.leave(ctx)

	if result.clicked {
		font_picker.category = category
		fp_set(&font_picker.removing, "")
		font_picker.reveal = true
	}
}

@(private = "file")
fp_list :: proc(items: []Fp_Item, query: string) {
	ctx := &doui_host.ctx
	column := doui.Box {
		dir = .Column,
		width = doui.fixed(FP_LIST_W),
		height = doui.grow(),
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {right = 1},
	}
	doui.enter(ctx, column)
	defer doui.leave(ctx)

	if font_picker.error != "" {
		fp_error_banner()
	}

	if len(items) == 0 {
		fp_empty(query)
		return
	}

	scroll_box := doui.Box {
		width   = doui.grow(),
		height  = doui.grow(),
		padding = doui.pad(7, 4),
	}
	if doui.scroll(ctx, scroll_box, keys = .None, smooth = doui_host.smooth) {
		scroll_id, offset, view := dk_scroll_at()
		view_h := view.h > 0 ? view.h : FP_H - FP_HEAD_H

		if font_picker.reveal && view.h > 0 {
			font_picker.reveal = false
			target := f32(-1)
			y := f32(0)
			for item in items {
				if item.kind == .Font && strings.equal_fold(item.font.family, font_picker.family) {
					target = y
					break
				}
				y += fp_item_h(item)
			}
			if state := doui.scroll_state(ctx, scroll_id); state != nil {
				if target < 0 || target < view_h - FP_ROW_H * 2 {
					state.offset.y = 0
				} else {
					state.offset.y = target - view_h / 3
				}
				state.pending = {}
				offset = state.offset.y
			}
		}

		fp_previews_pending = previews_pending()
		doui.enter(ctx, {dir = .Column, width = doui.grow()})
		top := f32(0)
		first := len(items)
		for item, i in items {
			h := fp_item_h(item)
			if top + h >= offset - FP_ROW_H {
				first = i
				break
			}
			top += h
		}
		if top > 0 {
			_ = doui.leaf(ctx, {width = doui.grow(), height = doui.fixed(top)})
		}

		y := top
		last := first
		for i := first; i < len(items); i += 1 {
			if y > offset + view_h + FP_ROW_H {
				break
			}
			item := items[i]
			switch item.kind {
			case .Section:
				fp_section_row(item.title, i)
			case .Font:
				fp_row(item, i)
			case .Confirm:
				fp_confirm(item, i)
			}
			y += fp_item_h(item)
			last = i + 1
		}

		ahead := y
		for i := last; i < len(items) && ahead < offset + view_h * 3; i += 1 {
			fp_preload(items[i])
			ahead += fp_item_h(items[i])
		}
		behind := top
		for i := first - 1; i >= 0 && behind > offset - view_h * 2; i -= 1 {
			behind -= fp_item_h(items[i])
			fp_preload(items[i])
		}

		rest := f32(0)
		for i := last; i < len(items); i += 1 {
			rest += fp_item_h(items[i])
		}
		if rest > 0 {
			_ = doui.leaf(ctx, {width = doui.grow(), height = doui.fixed(rest)})
		}
		doui.leave(ctx)
	}
}

// Asks for a row's font before it scrolls into view, so it's there when it does.
@(private = "file")
fp_preload :: proc(item: Fp_Item) {
	if item.kind != .Font {
		return
	}
	if family := fp_row_family(item.font); family != "" {
		_ = render.font_intern(family, 400, false)
	}
}

@(private = "file")
fp_section_row :: proc(title: string, key: int) {
	ctx := &doui_host.ctx
	box := doui.Box {
		width = doui.grow(),
		height = doui.fixed(FP_SECTION_H),
		padding = {left = 10, top = 10},
		key = u64(key),
	}
	if doui.row(ctx, box) {
		fp_text(title, FP_META, theme.MUTED, weight = 500, key = key)
	}
}

@(private = "file")
fp_row :: proc(item: Fp_Item, key: int) {
	ctx := &doui_host.ctx
	font := item.font
	id := doui.make_id(ctx, #location(), u64(key))
	result := doui.interact(ctx, id)
	picked := strings.equal_fold(font_picker.family, font.family)
	starred := fp_is_starred(font.family)
	cached := fp_cached(font)

	box := doui.Box {
		dir       = .Row,
		width     = doui.grow(),
		height    = doui.fixed(FP_ROW_H - FP_ROW_GAP),
		padding   = doui.pad(10, 0),
		gap       = 8,
		align     = .Center,
		radius    = theme.RADIUS_MD,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = font.family,
	}
	if picked {
		box.fill = FP_PICKED
	} else if result.hovered {
		box.fill = theme.SURFACE_RAISED
	}
	doui.enter_node(ctx, id, box)
	if doui.column(ctx, {width = doui.grow(), gap = 0, key = u64(key)}) {
		family := fp_row_family(font)
		ink := theme.INK
		if family != "" && !render.font_drawable(render.font_intern(family, 400, false)) {
			family = ""
			ink = theme.INK_SECONDARY
		}
		fp_text(font.family, FP_NAME, ink, family, 400, width = doui.grow(), key = key)
		if label := fp_font_label(font); label != "" {
			fp_text(label, FP_META, theme.INK_SECONDARY, key = key)
		}
	}

	if item.yours && result.hovered {
		if dk_icon_button(.Trash, "Remove font", size = 24, key = key) {
			fp_set(&font_picker.removing, font.family)
			font_picker.uses = font_uses(app.project.id, font.family)
		}
	}
	if starred || result.hovered {
		color := starred ? FP_STAR : theme.MUTED
		if fp_star_button(starred ? .Star_Filled : .Star, color, key) {
			fp_toggle_star(font.family)
		}
	}

	status := Font_Pick_Status.Ready
	if picked && !cached {
		status, _ = fp_status(font.family, font_picker.weight)
	}
	switch {
	case status == .Failed:
		fp_icon_slot(.Alert, FP_ERROR, key)
	case status == .Loading:
		if doui.row(ctx, {width = doui.fixed(16), justify = .Center, align = .Center, key = u64(key)}) {
			fp_spinner(14, theme.ACCENT, key)
		}
	}
	doui.leave(ctx)
	_ = doui.leaf(ctx, {width = doui.grow(), height = doui.fixed(FP_ROW_GAP), key = u64(key)})

	if result.clicked {
		fp_preview(font.family, fp_nearest(font, font_picker.weight))
	}
	if result.double_clicked {
		fp_use(font.family, font_picker.weight)
	}
}

@(private = "file")
fp_icon_slot :: proc(icon: look.Icon, color: Color, key: int) {
	if doui.row(&doui_host.ctx, {width = doui.fixed(16), justify = .Center, align = .Center, key = u64(key)}) {
		dk_icon(icon, color, 14)
	}
}

// The family a row draws its name in: its own, a few-glyph preview of it, or "" for the UI font.
@(private = "file")
fp_row_family :: proc(font: design.Font) -> string {
	if font.symbols {
		return ""
	}
	if fp_cached(font) {
		return font.family
	}
	return fp_preview_family(font.family)
}

// A ring of strokes that fade behind a turning head.
@(private = "file")
fp_spinner :: proc(size: f32, color: Color, key := 0, loc := #caller_location) {
	draw :: proc(ui: ^doui.Context, rect: doui.Rect, data: rawptr) {
		STROKES :: 12
		TURNS_PER_SECOND :: 1.0
		color := (^Color)(data)^
		center := doui.Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
		radius := min(rect.w, rect.h) / 2
		head := f32(math.mod(ui.time * TURNS_PER_SECOND, 1))
		for stroke in 0 ..< STROKES {
			along := f32(stroke) / STROKES
			angle := along * 2 * math.PI - math.PI / 2
			direction := doui.Vec2{math.cos(angle), math.sin(angle)}
			behind := head - along
			if behind < 0 {
				behind += 1
			}
			faded := color
			faded.a = u8(f32(color.a) * (1 - behind * 0.8))
			doui.draw_line(ui, center + direction * radius * 0.5, center + direction * radius, radius * 0.2, faded)
		}
	}

	data := new_clone(color, tick_alloc())
	box := doui.Box {
		width  = doui.fixed(size),
		height = doui.fixed(size),
		key    = u64(key),
	}
	_ = doui.custom_raw(&doui_host.ctx, box, draw, data, loc)
	clock.busy = true
}

@(private = "file")
fp_star_button :: proc(icon: look.Icon, color: Color, key: int, loc := #caller_location) -> bool {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, loc, u64(key))
	result := doui.interact(ctx, id)
	box := doui.Box {
		width     = doui.fixed(24),
		height    = doui.fixed(24),
		align     = .Center,
		justify   = .Center,
		radius    = theme.RADIUS_SM,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = icon == .Star_Filled ? "Unstar" : "Star",
	}
	if result.hovered {
		box.fill = theme.FILL
	}
	doui.enter_node(ctx, id, box)
	dk_icon(icon, result.hovered && icon == .Star ? theme.INK : color, 15)
	doui.leave(ctx)
	return result.clicked
}

@(private = "file")
fp_confirm :: proc(item: Fp_Item, key: int) {
	ctx := &doui_host.ctx
	box := doui.Box {
		dir     = .Column,
		width   = doui.grow(),
		height  = doui.fixed(FP_CONFIRM_H - 6),
		padding = doui.all(10),
		gap     = 4,
		radius  = theme.RADIUS_MD,
		fill    = theme.SURFACE_RAISED,
		key     = u64(key),
	}
	doui.enter(ctx, box)
	defer doui.leave(ctx)

	family := item.font.family
	fp_text(tprintf("Remove %s?", family), FP_UI, theme.INK, weight = 600, width = doui.grow())
	message := "No layers in this project use it."
	switch font_picker.uses {
	case 0:
	case 1:
		message = "1 layer in this project uses it. It'll show a fallback until you add it again."
	case:
		message = tprintf(
			"%d layers in this project use it. They'll show a fallback until you add it again.",
			font_picker.uses,
		)
	}
	fp_text(message, FP_UI, theme.INK_SECONDARY, wrap = true, width = doui.grow())
	doui.spacer(ctx)
	if doui.row(ctx, {width = doui.grow(), gap = 8, justify = .End}) {
		if dk_button("Cancel", pad = 12, height = 30) {
			fp_set(&font_picker.removing, "")
		}
		if dk_button("Remove", .Danger, pad = 12, height = 30) {
			fp_set(&font_picker.removing, "")
			remove_custom_font(family)
			fp_load_starred()
			if strings.equal_fold(font_picker.family, family) {
				fp_preview(font_picker.used_family, font_picker.used_weight)
			}
			if app.screen == .Editor {
				reload_page()
			}
		}
	}
}

@(private = "file")
fp_error_banner :: proc() {
	ctx := &doui_host.ctx
	box := doui.Box {
		dir          = .Row,
		width        = doui.grow(),
		padding      = doui.all(10),
		gap          = 10,
		align        = .Start,
		radius       = theme.RADIUS_LG,
		fill         = FP_ERROR_FILL,
		border       = FP_ERROR_LINE,
		border_width = 1,
	}
	if doui.row(ctx, {width = doui.grow(), padding = {left = 10, right = 10, top = 10}}) {
		if doui.row(ctx, box) {
			dk_icon(.Alert, FP_ERROR, 16)
			fp_text(font_picker.error, FP_UI, theme.INK, wrap = true, width = doui.grow())
			if dk_icon_button(.Close, "Dismiss", size = 20) {
				fp_set(&font_picker.error, "")
			}
		}
	}
}

@(private = "file")
fp_empty :: proc(query: string) {
	icon := look.Icon.Search
	title := tprintf("No fonts match “%s”", query)
	text := tprintf("It isn't on Google Fonts or %s. If you have the file, add it.", FP_THIS_COMPUTER)
	action := true
	show_all := false
	if query != "" && fp_list_cache.elsewhere > 0 {
		title = tprintf("No matches in %s", FP_CATEGORIES[font_picker.category])
		matches := fp_list_cache.elsewhere == 1 ? "1 font" : tprintf("%d fonts", fp_list_cache.elsewhere)
		text = tprintf("“%s” matches %s in All.", query, matches)
		action = false
		show_all = true
	}
	if query == "" {
		#partial switch font_picker.category {
		case .Starred:
			icon = .Star
			title = "No starred fonts yet"
			text = "Star a font to keep it at the top of every list."
			action = false
		case .Yours:
			icon = .Upload
			title = "No fonts of your own yet"
			text = "Add a .ttf, .otf, .woff or .woff2 file."
		case .Installed:
			icon = .Laptop
			action = false
			if installed_scan.done || len(fonts.installed) > 0 {
				title = tprintf("No fonts installed %s", FP_ON_THIS_COMPUTER)
				text = ""
			} else {
				title = tprintf("Looking for fonts %s…", FP_ON_THIS_COMPUTER)
				text = ""
				clock.busy = true
			}
		case:
			title = "No fonts here"
			text = ""
			action = false
		}
	}

	ctx := &doui_host.ctx
	box := doui.Box {
		dir     = .Column,
		width   = doui.grow(),
		padding = doui.all(20),
		gap     = 8,
	}
	if doui.column(ctx, box) {
		dk_icon(icon, theme.MUTED, 20)
		fp_text(title, FP_UI, theme.INK, weight = 600, wrap = true, width = doui.grow())
		if text != "" {
			fp_text(text, FP_UI, theme.INK_SECONDARY, wrap = true, width = doui.grow())
		}
		if action {
			if doui.row(ctx, {padding = {top = 6}}) {
				if dk_button("Add font file…", .Primary, pad = 12, height = 30) {
					fp_open_dialog()
				}
			}
		}
		if show_all {
			if doui.row(ctx, {padding = {top = 6}}) {
				if dk_button("Show in All", .Primary, pad = 12, height = 30) {
					font_picker.category = .All
					font_picker.reveal = true
					font_picker.preview_top = true
				}
			}
		}
	}
}

@(private = "file")
fp_specimen :: proc() {
	ctx := &doui_host.ctx
	pane := doui.Box {
		dir    = .Column,
		width  = doui.grow(),
		height = doui.grow(),
		fill   = FP_SPECIMEN_FILL,
	}
	doui.enter(ctx, pane)
	defer doui.leave(ctx)

	family := font_picker.family
	font, known := design.lookup_font(family)
	status, reason := fp_status(family, font_picker.weight)

	body := doui.Box {
		dir     = .Column,
		width   = doui.grow(),
		height  = doui.grow(),
		padding = doui.all(16),
		gap     = 0,
	}
	if doui.column(ctx, body) {
		fp_text(family, FP_NAME, theme.INK, weight = 600, width = doui.grow())
		category := known ? fp_font_label(font) : ""
		if known && font.category == "installed" {
			category = tprintf("Only %s", FP_ON_THIS_COMPUTER)
		}
		fp_text(category, FP_META, theme.MUTED)

		switch status {
		case .Ready:
			fp_ready(family, font, known)
		case .Loading:
			fp_loading()
		case .Failed:
			fp_failed(family, reason)
		}
	}

	foot := doui.Box {
		width = doui.grow(),
		height = doui.fixed(52),
		padding = doui.pad(12, 0),
		gap = 8,
		align = .Center,
		justify = .End,
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {top = 1},
	}
	if doui.row(ctx, foot) {
		starred := fp_is_starred(family)
		star_icon := starred ? look.Icon.Star_Filled : look.Icon.Star
		if fp_foot_star(star_icon, starred) {
			fp_toggle_star(family)
		}
		if fp_use_button(status == .Ready && family != "") {
			fp_use(family, font_picker.weight)
		}
	}
}

@(private = "file")
fp_foot_star :: proc(icon: look.Icon, starred: bool, loc := #caller_location) -> bool {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, loc)
	result := doui.interact(ctx, id)
	box := doui.Box {
		width     = doui.fixed(30),
		height    = doui.fixed(30),
		align     = .Center,
		justify   = .Center,
		radius    = theme.RADIUS_MD,
		fill      = result.hovered ? theme.SURFACE_PRESSED : theme.SURFACE_RAISED,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = starred ? "Unstar" : "Star",
	}
	doui.enter_node(ctx, id, box)
	dk_icon(icon, starred ? FP_STAR : theme.INK_SECONDARY, 15)
	doui.leave(ctx)
	dk_tooltip(starred ? "Unstar" : "Star", id, true)
	return result.clicked
}

@(private = "file")
fp_use_button :: proc(enabled: bool, loc := #caller_location) -> bool {
	if enabled {
		return dk_button("Use font", .Primary, pad = 12, height = 30, loc = loc)
	}

	ctx := &doui_host.ctx
	box := doui.Box {
		width   = doui.fit(),
		height  = doui.fixed(30),
		padding = doui.pad(12, 0),
		align   = .Center,
		radius  = theme.RADIUS_MD,
		fill    = doui.with_alpha(theme.ACCENT, 50),
		role    = .Button,
		label   = "Use font",
	}
	if doui.row(ctx, box, loc) {
		fp_text("Use font", FP_UI, doui.with_alpha(theme.WHITE, 90), weight = 600)
	}
	return false
}

@(private = "file")
fp_ready :: proc(family: string, font: design.Font, known: bool) {
	ctx := &doui_host.ctx
	weight := font_picker.weight
	shown := fp_shown_family(family, weight)
	if doui.column(ctx, {width = doui.grow(), padding = {top = 16}, gap = 12}) {
		fp_text(FP_SAMPLE, FP_SAMPLE_TYPE, theme.INK, shown, weight, wrap = true, width = doui.grow())
		if doui.column(ctx, {width = doui.grow(), gap = 0}) {
			fp_text(FP_UPPER, FP_UI, theme.INK_SECONDARY, shown, weight, wrap = true, width = doui.grow())
			fp_text(FP_LOWER, FP_UI, theme.INK_SECONDARY, shown, weight, wrap = true, width = doui.grow())
		}
	}

	weights := known ? font.weights : nil
	if len(weights) == 0 {
		return
	}

	grid := doui.Box {
		width = doui.grow(),
		padding = {top = 16},
		gap = 6,
		wrap = true,
		row_gap = 6,
	}
	if doui.row(ctx, grid) {
		for tile_weight in weights {
			fp_weight_tile(family, tile_weight)
		}
	}
}

@(private = "file")
fp_weight_tile :: proc(family: string, weight: int) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), u64(weight))
	result := doui.interact(ctx, id)
	picked := font_picker.weight == weight
	name := FP_WEIGHT_NAMES[clamp(weight / 100, 1, 9) - 1]
	box := doui.Box {
		dir       = .Column,
		width     = doui.fixed(80),
		height    = doui.fixed(56),
		padding   = doui.pad(10, 6),
		gap       = 0,
		radius    = theme.RADIUS_MD,
		fill      = theme.SURFACE_RAISED,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = name,
	}
	if picked {
		box.fill = FP_PICKED
		box.border = theme.ACCENT
		box.border_width = 1
	} else if result.hovered {
		box.fill = theme.SURFACE_PRESSED
	}
	doui.enter_node(ctx, id, box)
	fp_text("Aa", FP_NAME, theme.INK, fp_shown_family(family, weight), weight, key = weight)
	fp_text(name, FP_META, theme.MUTED, key = weight)
	doui.leave(ctx)

	if result.clicked {
		font_picker.weight = weight
	}
	if result.double_clicked {
		fp_use(family, weight)
	}
}

@(private = "file")
fp_loading :: proc() {
	ctx := &doui_host.ctx
	if doui.column(ctx, {width = doui.grow(), padding = {top = 16}, gap = 8}) {
		_ = doui.leaf(
			ctx,
			{width = doui.fixed(250), height = doui.fixed(26), radius = theme.RADIUS_MD, fill = theme.SURFACE_RAISED},
		)
		_ = doui.leaf(
			ctx,
			{width = doui.fixed(180), height = doui.fixed(26), radius = theme.RADIUS_MD, fill = theme.SURFACE_RAISED},
		)
		_ = doui.leaf(
			ctx,
			{width = doui.grow(), height = doui.fixed(10), radius = theme.RADIUS_SM, fill = theme.SURFACE_RAISED},
		)
		_ = doui.leaf(
			ctx,
			{width = doui.fixed(220), height = doui.fixed(10), radius = theme.RADIUS_SM, fill = theme.SURFACE_RAISED},
		)
		if doui.row(ctx, {padding = {top = 12}, gap = 8, align = .Center}) {
			fp_spinner(14, theme.ACCENT)
			fp_text("Loading…", FP_UI, theme.INK_SECONDARY)
		}
	}
	clock.busy = true
}

@(private = "file")
fp_failed :: proc(family, reason: string) {
	ctx := &doui_host.ctx
	box := doui.Box {
		dir          = .Column,
		width        = doui.grow(),
		padding      = doui.all(14),
		gap          = 8,
		radius       = theme.RADIUS_LG,
		fill         = FP_ERROR_FILL,
		border       = FP_ERROR_LINE,
		border_width = 1,
	}
	if doui.column(ctx, {width = doui.grow(), padding = {top = 24}}) {
		if doui.column(ctx, box) {
			dk_icon(.Alert, FP_ERROR, 18)
			fp_text("Couldn't download it", FP_UI, theme.INK, weight = 600)
			fp_text(reason, FP_UI, theme.INK_SECONDARY, wrap = true, width = doui.grow())
			if !fonts.offline {
				if doui.row(ctx, {padding = {top = 4}}) {
					if dk_button("Try again", pad = 12, height = 30) {
						fp_retry(family, font_picker.weight)
					}
				}
			}
		}
	}
}
