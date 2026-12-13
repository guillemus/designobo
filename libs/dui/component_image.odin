package dui

image_info :: proc(ui: ^UI, src: string) -> Image_Info {
	if len(src) == 0 || ui.host.image == nil {
		return {state = .Failed}
	}

	return ui.host.image(ui.host.user, src)
}

wake_from_thread :: proc(ui: ^UI) {
	if ui.host.wake != nil {
		ui.host.wake(ui.host.user)
	}
}

@(private)
fit_image :: proc(rect: Rect, size: Vec2, fit: Fit) -> (Rect, Rect) {
	full := Rect{0, 0, 1, 1}
	if rect.w <= 0 || rect.h <= 0 {
		return rect, full
	}

	rect_aspect := rect.w / rect.h
	image_aspect := size.x / size.y

	switch fit {
	case .Fill:
		return rect, full
	case .Cover:
		if image_aspect > rect_aspect {
			uv_w := rect_aspect / image_aspect
			return rect, {(1 - uv_w) / 2, 0, uv_w, 1}
		}

		uv_h := image_aspect / rect_aspect
		return rect, {0, (1 - uv_h) / 2, 1, uv_h}
	case .Contain:
		if image_aspect > rect_aspect {
			h := rect.w / image_aspect
			return {rect.x, rect.y + (rect.h - h) / 2, rect.w, h}, full
		}

		w := rect.h * image_aspect
		return {rect.x + (rect.w - w) / 2, rect.y, w, rect.h}, full
	}
	return rect, full
}

draw_image :: proc(ui: ^UI, rect: Rect, src: string, fit: Fit = .Cover, radius: f32 = 0) {
	info := image_info(ui, src)
	if info.state != .Ready || info.size.x <= 0 || info.size.y <= 0 {
		return
	}

	dest, uv := fit_image(rect, info.size, fit)
	command := Command {
		kind    = .Image,
		rect    = dest,
		uv      = uv,
		image   = src,
		radius  = radius,
		opacity = ui_alpha(ui),
	}
	append(&ui.commands, command)
}

Image_Options :: struct {
	width, height: Size,
	fit:           Fit,
	radius:        f32,
	alt:           string,
	description:   string,
	key:           u64,
}

image :: proc(
	ui: ^UI,
	src: string,
	options: Image_Options = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	box := Box {
		width  = options.width,
		height = options.height,
		image  = src,
		fit    = options.fit,
		radius = options.radius,
	}
	if options.alt != "" {
		box.role = .Image
		box.label = options.alt
	}

	new_node_idx := add_node(ui, id, .Box, box, {.Intrinsic})
	if options.description != "" {
		node_a11y_mut(ui, &ui.nodes[new_node_idx]).description = tclone(ui, options.description)
	}

	ui.last_id = id
	ui.last_node = new_node_idx
	return interact(ui, id)
}

@(private)
intrinsic_size :: proc(ui: ^UI, node: ^Node) -> (Vec2, bool) {
	if .Intrinsic not_in node.flags do return {}, false

	ex := node_extra(ui, node)
	if ex == nil do return {}, false

	if ex.svg != "" {
		size, ok := svg_size(ex.svg)
		if !ok do return {}, true

		return size, true
	}

	info := image_info(ui, ex.image)
	if info.state != .Ready || info.size.x <= 0 || info.size.y <= 0 {
		return {}, true
	}

	return info.size, true
}
