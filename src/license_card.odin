package designobo

import "app:look"
import "core:math"
import NS "core:sys/darwin/Foundation"
import "libs:dui"
import MTL "vendor:darwin/Metal"

// The License pane's card: a metal slab in 3D that turns toward the pointer. Its lettering is
// drawn into a texture once; the shader tilts and lights it. It only redraws while it moves.

@(private = "file")
CARD_SHADER :: #load("license_card.metal", string)

@(private = "file")
CARD_SIZE :: [2]f32{480, 290}

@(private = "file")
CARD_REGION_H :: 360

// From the card's top left.
@(private = "file")
CARD_BUTTON :: dui.Rect{320, 222, 132, 40}

@(private = "file")
CARD_CAMERA :: 1000

// Tilt in radians: how it sits on its own, and the most the pointer turns it.
@(private = "file")
CARD_REST :: [2]f32{-0.13, 0.09}

@(private = "file")
CARD_TURN :: 0.24

@(private = "file")
CARD_INK :: Color{30, 33, 38, 255}

@(private = "file")
CARD_SOFT :: Color{74, 79, 89, 255}

// Matches U in license_card.metal.
@(private = "file")
Card_Uniforms :: struct {
	right:  [4]f32,
	down:   [4]f32,
	normal: [4]f32,
	button: [4]f32,
	size:   [2]f32,
	card:   [2]f32,
	light:  [2]f32,
	unit:   f32,
	hover:  f32,
	press:  f32,
	_:      [3]f32,
}

@(private = "file")
License_Card :: struct {
	pipeline:   ^MTL.RenderPipelineState,
	generation: u32,
	failed:     bool,
	face:       dui.Texture,
	// The frame's time ran out before all of the lettering's glyphs were ready: draw it again.
	unfinished: bool,
	batch:      dui.Batch,
	// From the UI frame, in window points.
	pointer:    [2]f32,
	hovered:    bool,
	pressed:    bool,
	// Where the region was last painted, in window points.
	rect:       dui.Rect,
	// Yaw and pitch, eased toward where the pointer wants them.
	tilt:       [2]f32,
	last_time:  f64,
	drawn:      Card_Uniforms,
}

@(private = "file")
license_card_state := License_Card {
	tilt = CARD_REST,
}

license_card :: proc() {
	ui := dui_host.ui
	card := &license_card_state
	if card.failed {
		if dk_button("Buy license", .Inverse, width = dui.grow()) do open_url(BUY_URL)
		return
	}

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	card.pointer = dui.pointer_pos(ui)
	over := result.hovered && card_over_button(card)
	if result.clicked && (over || result.by_key) do open_url(BUY_URL)
	card.hovered = over
	card.pressed = over && result.pressed

	box := dui.Box {
		width     = dui.grow(),
		height    = dui.fixed(CARD_REGION_H),
		clickable = true,
		focusable = true,
		cursor    = over ? .Pointer : .Default,
		role      = .Button,
		label     = "Buy license",
	}
	dui.enter_node(ui, id, box)
	fill := dui.Box {
		position = .Absolute,
		width    = dui.grow(),
		height   = dui.grow(),
	}
	dui.gpu_box(ui, fill, card_prepare, card)
	dui.leave(ui)
}

// The card's right, down and normal axes at a yaw and pitch.
@(private = "file")
card_axes :: proc(tilt: [2]f32) -> (right, down, normal: [3]f32) {
	sy, cy := math.sin(tilt.x), math.cos(tilt.x)
	sp, cp := math.sin(tilt.y), math.cos(tilt.y)
	return {cy, 0, -sy}, {sy * sp, cp, cy * sp}, {sy * cp, -sp, cy * cp}
}

// Follows the pointer's ray onto the tilted face, as the shader does.
@(private = "file")
card_over_button :: proc(card: ^License_Card) -> bool {
	right, down, normal := card_axes(card.tilt)
	center := [2]f32{card.rect.x + card.rect.w / 2, card.rect.y + card.rect.h / 2}
	p := card.pointer - center
	camera := [3]f32{0, 0, CARD_CAMERA}
	ray := [3]f32{p.x, p.y, 0} - camera
	t := -dot(camera, normal) / dot(ray, normal)
	hit := camera + ray * t
	at := [2]f32{dot(hit, right), dot(hit, down)} + CARD_SIZE / 2
	button := CARD_BUTTON
	return(
		at.x >= button.x &&
		at.x < button.x + button.w &&
		at.y >= button.y &&
		at.y < button.y + button.h \
	)
}

@(private = "file")
dot :: proc(a, b: [3]f32) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

// Where the pointer wants the card: facing it when it is near, at rest otherwise.
@(private = "file")
card_target :: proc(card: ^License_Card) -> [2]f32 {
	if dui_host.ui.prefers_reduced_motion do return CARD_REST

	half := [2]f32{card.rect.w, card.rect.h} / 2
	center := [2]f32{card.rect.x, card.rect.y} + half
	from := card.pointer - center
	if abs(from.x) > half.x + 120 || abs(from.y) > half.y + 120 do return CARD_REST

	x := clamp(from.x / half.x, -1, 1)
	y := clamp(from.y / half.y, -1, 1)
	return {x * CARD_TURN, -y * CARD_TURN}
}

@(private = "file")
card_pipeline :: proc(device: ^MTL.Device, format: MTL.PixelFormat) -> ^MTL.RenderPipelineState {
	source := NS.String.alloc()->initWithOdinString(CARD_SHADER)->autorelease()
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

// The card's lettering, at `scale` pixels per point.
@(private = "file")
card_draw_face :: proc(renderer: ^dui.Renderer, card: ^License_Card, scale: f32) {
	size := CARD_SIZE * scale
	if card.face != 0 && dui.texture_size(renderer, card.face) != {int(size.x), int(size.y)} {
		dui.texture_destroy(renderer, card.face)
		card.face = 0
	}
	if card.face == 0 do card.face = dui.target_create(renderer, int(size.x), int(size.y))
	if card.batch.instances.allocator.procedure == nil {
		dui.batch_init(&card.batch, context.allocator)
	}

	Line :: struct {
		text:   string,
		weight: look.Weight,
		em:     f32,
		pen:    [2]f32,
		color:  Color,
	}
	line :: proc(renderer: ^dui.Renderer, l: Line, scale: f32) -> (end: f32) {
		shaped := dui.shape_plain(renderer, dui_font(l.weight), l.text)
		glyphs := dui.shaped_glyphs(renderer, shaped)
		return dui.push_glyphs(renderer, glyphs, l.pen * scale, l.em * scale, l.color).x / scale
	}
	right_aligned :: proc(renderer: ^dui.Renderer, l: Line, scale: f32) {
		shaped := dui.shape_plain(renderer, dui_font(l.weight), l.text)
		l := l
		l.pen.x -= dui.glyphs_width(dui.shaped_glyphs(renderer, shaped)) * l.em
		line(renderer, l, scale)
	}

	dui.batch_begin(&card.batch)
	dui.record_begin(renderer, &card.batch)
	line(renderer, {"Designobo work license", .Semibold, 16, {28, 44}, CARD_INK}, scale)
	right_aligned(renderer, {"per person", .Semibold, 13, {452, 44}, CARD_SOFT}, scale)
	price := line(renderer, {"$89", .Heading, 96, {26, 168}, CARD_INK}, scale)
	line(renderer, {"a year", .Semibold, 18, {price + 10, 168}, CARD_SOFT}, scale)
	for perk, i in ([]string{"Commercial use, for you", "Up to 3 Macs"}) {
		line(renderer, {perk, .Semibold, 13, {28, 241 + f32(i) * 20}, CARD_SOFT}, scale)
	}
	button := CARD_BUTTON
	label := "Buy license"
	shaped := dui.shape_plain(renderer, dui_font(.Semibold), label)
	width := dui.glyphs_width(dui.shaped_glyphs(renderer, shaped)) * 14
	pen := [2]f32{button.x + (button.w - width) / 2, button.y + button.h / 2 + 5}
	line(renderer, {label, .Semibold, 14, pen, {255, 255, 255, 255}}, scale)
	dui.record_end(renderer, &card.batch)
	dui.draw_batch(renderer, &card.batch, card.face, clear = Color{})
}

@(private = "file")
card_prepare :: proc(gpu: ^dui.Gpu_Region, card: ^License_Card) -> (again: bool) {
	if card.generation != gpu.generation || (card.pipeline == nil && !card.failed) {
		// A new device: the old pipeline and texture went with the old one.
		card.generation = gpu.generation
		card.face = 0
		card.pipeline = card_pipeline((^MTL.Device)(gpu.device), MTL.PixelFormat(gpu.format))
		card.failed = card.pipeline == nil
		gpu.fresh = true
	}
	if card.pipeline == nil do return false

	redraw := gpu.fresh || card.unfinished
	if redraw {
		partial := gpu.renderer.partial
		gpu.renderer.partial = false
		card_draw_face(gpu.renderer, card, gpu.density * 1.5)
		card.unfinished = gpu.renderer.partial
		gpu.renderer.partial ||= partial
	}
	if card.face == 0 do return false

	density := gpu.density
	card.rect = {
		gpu.rect_px.x / density,
		gpu.rect_px.y / density,
		gpu.rect_px.w / density,
		gpu.rect_px.h / density,
	}

	now := dui_host.ui.time
	dt := card.last_time == 0 ? 0 : f32(min(now - card.last_time, 1.0 / 30))
	// A script's virtual clock stands still until this settles.
	if now == card.last_time do dt = 1.0 / 60
	card.last_time = now
	target := card_target(card)
	card.tilt += (target - card.tilt) * (1 - math.exp(-dt * 10))
	settled := abs(target.x - card.tilt.x) < 0.0005 && abs(target.y - card.tilt.y) < 0.0005
	if settled do card.tilt = target

	right, down, normal := card_axes(card.tilt)
	button := CARD_BUTTON
	uniforms := Card_Uniforms {
		right  = {right.x, right.y, right.z, 0},
		down   = {down.x, down.y, down.z, 0},
		normal = {normal.x, normal.y, normal.z, CARD_CAMERA},
		button = {button.x, button.y, button.w, button.h},
		size   = {card.rect.w, card.rect.h},
		card   = CARD_SIZE,
		light  = card.pointer - {card.rect.x + card.rect.w / 2, card.rect.y + card.rect.h / 2},
		unit   = density,
		hover  = card.hovered ? 1 : 0,
		press  = card.pressed ? 1 : 0,
	}
	again = !settled || card.unfinished
	if !redraw && uniforms == card.drawn do return again
	card.drawn = uniforms

	pass := MTL.RenderPassDescriptor.alloc()->init()
	defer pass->release()
	attachment := pass->colorAttachments()->objectAtIndexedSubscript(0)
	attachment->setTexture((^MTL.Texture)(gpu.texture))
	attachment->setLoadAction(.DontCare)
	attachment->setStoreAction(.Store)

	encoder := (^MTL.CommandBuffer)(gpu.command_buffer)->renderCommandEncoderWithDescriptor(pass)
	encoder->setRenderPipelineState(card.pipeline)
	encoder->setFragmentBytes(&uniforms, size_of(uniforms), 0)
	encoder->setFragmentTexture((^MTL.Texture)(gpu.renderer.textures[card.face].texture), 0)
	encoder->drawPrimitives(.Triangle, 0, 3)
	encoder->endEncoding()
	return again
}
