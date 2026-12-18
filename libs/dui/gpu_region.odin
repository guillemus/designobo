#+build !js
package dui

import "core:math"

// A region whose pixels come from the app's own GPU work: its own pipelines, shaders and
// textures on dui's device. Before dui draws the frame, `prepare` records passes into a texture
// the size of the region; dui then draws that texture in the region's place in paint order,
// clipped like the region, so UI drawn before it stays below and UI drawn after stays above.
Gpu_Region :: struct {
	renderer:       ^Renderer,
	// Metal's objects on macOS, SDL_GPU's elsewhere (Native_Device).
	device:         Native_Device,
	// The frame's command buffer: record passes, don't submit it.
	command_buffer: Native_Command_Buffer,
	// Premultiplied alpha, kept across frames while the size and device stay the same.
	texture:        Native_Texture,
	// The same texture for dui's renderer API (draw_batch, texture_read).
	handle:         Texture,
	format:         Native_Format,
	size:           [2]u32,
	// Where the texture lands, in device pixels of the window.
	rect_px:        Rect,
	density:        f32,
	// A new texture with undefined pixels: on first use, after a resize or a new device.
	fresh:          bool,
	// Goes up when dui recreates its device: rebuild what you made on the old one, without
	// releasing it.
	generation:     u32,
}

// Returns true to be called again next frame, e.g. while animating.
Gpu_Region_Proc :: proc(gpu: ^Gpu_Region, user: rawptr) -> (again: bool)

// Inside a region's draw: hands the region to `prepare` when the frame is painted. Redraw
// whenever `fresh` is set or your content changed; otherwise the texture still holds the last
// frame. When `gpu.generation` changes (a lost device was recreated), recreate your pipelines.
region_gpu :: proc(ui: ^UI, prepare: proc(gpu: ^Gpu_Region, data: ^$T) -> bool, data: ^T) {
	if ui.drawing_region == 0 do return

	gpu_command(ui, ui.drawing_region, ui.drawing_region_rect, rawptr(prepare), data)
}

// A box drawn by `prepare` like region_gpu, that takes no pointer input: the pointer reaches
// what is under it, e.g. a custom title bar's drag area.
gpu_box :: proc(
	ui: ^UI,
	box: Box,
	prepare: proc(gpu: ^Gpu_Region, data: ^$T) -> bool,
	data: ^T,
	loc := #caller_location,
) {
	id := make_id(ui, loc, box.key)
	node_idx := add_node(ui, id, .Box, box)

	slots := make([]rawptr, 2, ui.temp)
	slots[0], slots[1] = rawptr(prepare), data
	node_set_draw(ui, node_idx, gpu_box_draw, &slots[0])
	ui.last_id = id
	ui.last_node = node_idx
}

@(private)
gpu_box_draw :: proc(ui: ^UI, node: ^Node) {
	slots := ([^]rawptr)(ui.node_extras[node.extra_idx].draw_data)
	gpu_command(ui, node.id, {node.x, node.y, node.w, node.h}, slots[0], slots[1])
}

@(private)
gpu_command :: proc(ui: ^UI, id: Id, rect: Rect, prepare, data: rawptr) {
	command := Command {
		kind     = .Gpu,
		rect     = rect,
		user     = data,
		callback = prepare,
		id       = id,
		opacity  = ui_alpha(ui),
	}
	ui.has_gpu_region = true
	append(&ui.commands, command)
}

@(private)
Gpu_Region_Slot :: struct {
	id:      Id,
	texture: u32,
	frame:   u64,
}

// Device pixels the region covers, snapped to whole pixels so the texture maps 1:1.
@(private)
gpu_region_rect :: proc(renderer: ^Renderer, command: Command) -> Rect {
	density := renderer.density
	x0 := math.round(command.rect.x * density)
	y0 := math.round(command.rect.y * density)
	x1 := math.round((command.rect.x + command.rect.w) * density)
	y1 := math.round((command.rect.y + command.rect.h) * density)
	return {x0, y0, x1 - x0, y1 - y0}
}

@(private)
gpu_region_slot :: proc(renderer: ^Renderer, id: Id) -> ^Gpu_Region_Slot {
	for &slot in renderer.gpu_regions {
		if slot.id == id do return &slot
	}
	return nil
}

// Before any of the frame's passes: each region's prepare records into its texture.
@(private)
gpu_regions_prepare :: proc(renderer: ^Renderer, commands: []Command) {
	renderer.gpu_again = false
	if renderer.device == nil do return

	for &command in commands {
		if command.kind != .Gpu || command.callback == nil do continue

		rect := gpu_region_rect(renderer, command)
		if rect.w < 1 || rect.h < 1 do continue

		slot := gpu_region_slot(renderer, command.id)
		if slot != nil && slot.frame == renderer.frame do continue

		if slot == nil {
			append(&renderer.gpu_regions, Gpu_Region_Slot{id = command.id})
			slot = &renderer.gpu_regions[len(renderer.gpu_regions) - 1]
		}
		slot.frame = renderer.frame

		w, h := u32(rect.w), u32(rect.h)
		fresh := false
		if slot.texture != 0 && texture_size(renderer, slot.texture) != {int(w), int(h)} {
			gpu_delete_texture(renderer, slot.texture)
			slot.texture = 0
		}
		if slot.texture == 0 {
			slot.texture = gpu_create_target(renderer, w, h)
			fresh = true
		}
		if slot.texture == 0 do continue

		gpu := Gpu_Region {
			renderer       = renderer,
			device         = renderer.device,
			command_buffer = ensure_cmd(renderer),
			texture        = renderer.textures[slot.texture].texture,
			handle         = slot.texture,
			format         = renderer.format,
			size           = {w, h},
			rect_px        = rect,
			density        = renderer.density,
			fresh          = fresh,
			generation     = renderer.generation,
		}
		if gpu.command_buffer == nil do return

		prepare := Gpu_Region_Proc(command.callback)
		pool := gpu_app_begin()
		if prepare(&gpu, command.user) do renderer.gpu_again = true
		gpu_app_end(pool)
	}
}

// In paint order: the region's texture, clipped like the region.
@(private)
gpu_region_draw :: proc(renderer: ^Renderer, command: Command) {
	slot := gpu_region_slot(renderer, command.id)
	if slot == nil || slot.texture == 0 do return

	rect := gpu_region_rect(renderer, command)
	when DUI_ASSERTS {
		if slot.frame == renderer.frame && len(renderer.frames) == 0 {
			size_matches := texture_size(renderer, slot.texture) == {int(rect.w), int(rect.h)}
			invariant(size_matches, "dui: region texture size does not match its draw rect")
		}
	}
	// A region is often the size of the window: the instance shader would cost a lot more. A copy
	// knows no transforms or rounded clips, so only Metal outside them.
	rounded := clip_radii_near(renderer, {rect.x, rect.y, rect.w, rect.h}) != {}
	if ODIN_OS == .Darwin && len(renderer.frames) == 0 && !rounded {
		if command.opacity > 0 {
			at := [4]f32{rect.x, rect.y, rect.w, rect.h}
			batch_copy(&renderer.batch, slot.texture, at, renderer.clip, command.opacity)
		}
	} else {
		push_texture(renderer, slot.texture, rect, {0, 0, 1, 1}, 0, command.opacity, renderer.clip)
	}
}

// After the frame: textures of regions that were not painted go.
@(private)
gpu_regions_end_frame :: proc(renderer: ^Renderer) {
	for slot_idx := len(renderer.gpu_regions) - 1; slot_idx >= 0; slot_idx -= 1 {
		slot := renderer.gpu_regions[slot_idx]
		if slot.frame == renderer.frame do continue

		gpu_delete_texture(renderer, slot.texture)
		unordered_remove(&renderer.gpu_regions, slot_idx)
	}
}
