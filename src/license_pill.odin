package designobo

import NS "core:sys/darwin/Foundation"
import "libs:dui"
import MTL "vendor:darwin/Metal"

// The top bar's "Get a work license" button: a brushed aluminium plate drawn by a Metal shader,
// lit from above the pointer, with an engraved label. It only redraws when the pointer, hover
// or press changes, so it costs nothing while idle.

@(private = "file")
PILL_SHADER :: #load("license_pill.metal", string)

@(private = "file")
PILL_LABEL :: "Get a work license"

@(private = "file")
PILL_INK :: Color{30, 33, 38, 255}

@(private = "file")
PILL_SHINE :: Color{255, 255, 255, 120}

// Matches U in license_pill.metal.
@(private = "file")
Pill_Uniforms :: struct {
	size:   [2]f32,
	mouse:  [2]f32,
	unit:   f32,
	radius: f32,
	hover:  f32,
	press:  f32,
}

@(private = "file")
Pill_Plate :: struct {
	pipeline:   ^MTL.RenderPipelineState,
	generation: u32,
	failed:     bool,
	// The pointer in window points and what the pointer does to the pill, from the UI frame.
	pointer:    [2]f32,
	hovered:    bool,
	pressed:    bool,
	// Eased toward hovered and pressed as the plate draws.
	hover:      f32,
	press:      f32,
	last_time:  f64,
	drawn:      Pill_Uniforms,
}

@(private = "file")
pill_plate: Pill_Plate

license_pill :: proc() {
	if license_licensed() do return

	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if result.clicked {
		open_settings(.License)
	}
	pill_plate.pointer = dui.pointer_pos(ui)
	pill_plate.hovered = result.hovered
	pill_plate.pressed = result.pressed

	pill := dui.Box {
		dir = .Row,
		height = dui.fixed(36),
		align = .Center,
		radius = 8,
		shadow = {color = {0, 0, 0, 150}, offset = {0, 2}, blur = 8},
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = PILL_LABEL,
	}
	dui.enter_node(ui, id, pill)
	plate := dui.Box {
		position = .Absolute,
		width    = dui.grow(),
		height   = dui.grow(),
	}
	dui.gpu_box(ui, plate, pill_prepare, &pill_plate)

	// Engraved: the label, with a light copy one point below it.
	sink := pill_plate.press * 0.6
	shine := dui.Box {
		position = .Absolute,
		anchor   = {0.5, 0.5},
		pivot    = {0.5, 0.5},
		offset   = {0, 1 + sink},
	}
	if dui.box(ui, shine) {
		_ = dk_label(PILL_LABEL, {weight = .Semibold, color = PILL_SHINE})
	}
	if dui.row(ui, {padding = dui.pad(14, 0), translate = {0, sink}}) {
		_ = dk_label(PILL_LABEL, {weight = .Semibold, color = PILL_INK})
	}
	dui.leave(ui)
}

@(private = "file")
pill_pipeline :: proc(device: ^MTL.Device, format: MTL.PixelFormat) -> ^MTL.RenderPipelineState {
	source := NS.String.alloc()->initWithOdinString(PILL_SHADER)->autorelease()
	library, _ := device->newLibraryWithSource(source, nil)
	if library == nil do return nil
	defer library->release()

	vertex := library->newFunctionWithName(NS.AT("vs"))
	fragment := library->newFunctionWithName(NS.AT("fs"))
	defer vertex->release()
	defer fragment->release()

	descriptor := MTL.RenderPipelineDescriptor.alloc()->init()
	defer descriptor->release()
	descriptor->setVertexFunction(vertex)
	descriptor->setFragmentFunction(fragment)
	descriptor->colorAttachments()->objectAtIndexedSubscript(0)->setPixelFormat(format)
	pipeline, _ := device->newRenderPipelineStateWithDescriptor(descriptor)
	return pipeline
}

@(private = "file")
pill_ease :: proc(value, target, step: f32) -> f32 {
	if value < target do return min(value + step, target)
	return max(value - step, target)
}

// Draws the plate when something it shows changed, and asks for frames while hover or press eases.
@(private = "file")
pill_prepare :: proc(gpu: ^dui.Gpu_Region, plate: ^Pill_Plate) -> (again: bool) {
	if plate.generation != gpu.generation || (plate.pipeline == nil && !plate.failed) {
		// A new device: the old pipeline went with the old one.
		plate.generation = gpu.generation
		plate.pipeline = pill_pipeline((^MTL.Device)(gpu.device), MTL.PixelFormat(gpu.format))
		plate.failed = plate.pipeline == nil
		gpu.fresh = true
	}
	if plate.pipeline == nil do return false

	now := dui_host.ui.time
	dt := plate.last_time == 0 ? 0 : f32(min(now - plate.last_time, 0.1))
	plate.last_time = now
	plate.hover = pill_ease(plate.hover, plate.hovered ? 1 : 0, dt * 6)
	plate.press = pill_ease(plate.press, plate.pressed ? 1 : 0, dt * 14)

	size := [2]f32{f32(gpu.size.x), f32(gpu.size.y)}
	uniforms := Pill_Uniforms {
		size   = size,
		mouse  = plate.pointer * gpu.density - {gpu.rect_px.x, gpu.rect_px.y},
		unit   = size.y / 36,
		radius = 8,
		hover  = plate.hover,
		press  = plate.press,
	}
	easing := plate.hover != (plate.hovered ? 1 : 0) || plate.press != (plate.pressed ? 1 : 0)
	if !gpu.fresh && uniforms == plate.drawn do return easing
	plate.drawn = uniforms

	pass := MTL.RenderPassDescriptor.alloc()->init()
	defer pass->release()
	attachment := pass->colorAttachments()->objectAtIndexedSubscript(0)
	attachment->setTexture((^MTL.Texture)(gpu.texture))
	attachment->setLoadAction(.DontCare)
	attachment->setStoreAction(.Store)

	encoder := (^MTL.CommandBuffer)(gpu.command_buffer)->renderCommandEncoderWithDescriptor(pass)
	encoder->setRenderPipelineState(plate.pipeline)
	encoder->setFragmentBytes(&uniforms, size_of(uniforms), 0)
	encoder->drawPrimitives(.Triangle, 0, 3)
	encoder->endEncoding()
	return easing
}
