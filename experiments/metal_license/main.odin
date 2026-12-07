package metal_license

import "core:fmt"
import NS "core:sys/darwin/Foundation"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"
import MTL "vendor:darwin/Metal"

// The dashboard header's license button (Designobo frame 4260) in five metal finishes, each drawn
// by a Metal shader. The light hangs above the pointer.

SHADER :: #load("finishes.metal", string)
FUNNEL :: #load("../../assets/fonts/FunnelDisplay-Variable.ttf")

REFRESH :: `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M20 11a8 8 0 0 0-14.6-4.5L4 8"/><path d="M4 4v4h4"/><path d="M4 13a8 8 0 0 0 14.6 4.5L20 16"/><path d="M20 20v-4h-4"/></svg>`

PAGE :: dui.Color{14, 15, 17, 255}
BAR :: dui.Color{25, 26, 29, 255}
LINE :: dui.Color{54, 58, 66, 255}
TEXT :: dui.Color{244, 245, 247, 255}
MUTED :: dui.Color{133, 139, 150, 255}

LABEL :: "Get a work license"
LICENSE_W :: 142

Finish :: struct {
	name:  string,
	about: string,
	// The label is engraved: ink, with shine one point below it.
	ink:   dui.Color,
	shine: dui.Color,
	icon:  dui.Color,
}

FINISHES := [5]Finish {
	{
		"Brushed aluminium",
		"Fine horizontal grain; the highlight is a vertical streak under the pointer.",
		{30, 33, 38, 255},
		{255, 255, 255, 120},
		{200, 204, 211, 255},
	},
	{
		"Polished chrome",
		"A studio reflected in a domed face: sky, horizon, floor and two softboxes.",
		{18, 20, 24, 255},
		{255, 255, 255, 110},
		{210, 214, 222, 255},
	},
	{
		"Liquid mercury",
		"Chrome that keeps flowing. Hover to ripple it, press for a bigger wave.",
		{10, 12, 16, 255},
		{255, 255, 255, 90},
		{196, 204, 218, 255},
	},
	{
		"Anodised titanium",
		"Brushed titanium under a thin film whose colours turn with the light.",
		{22, 18, 34, 255},
		{255, 255, 255, 100},
		{206, 196, 230, 255},
	},
	{
		"Champagne perlage",
		"Engine-turned gold, like a watch movement: every disc catches the light.",
		{58, 40, 16, 255},
		{255, 240, 205, 130},
		{226, 200, 150, 255},
	},
}

// One shader-drawn plate: a finish's icon button or license button.
Plate :: struct {
	finish: i32,
	hero:   bool,
	hover:  f32,
	press:  f32,
	last:   f64,
}

// Matches U in finishes.metal.
Uniforms :: struct {
	size:   [2]f32,
	mouse:  [2]f32,
	time:   f32,
	unit:   f32,
	radius: f32,
	hover:  f32,
	press:  f32,
	hero:   f32,
	finish: i32,
	_:      f32,
}

State :: struct {
	zoom:       int,
	pipeline:   ^MTL.RenderPipelineState,
	generation: u32,
	// The pointer in window points, from SDL's events, so every plate sees it.
	mouse:      [2]f32,
	has_mouse:  bool,
	mouse_down: bool,
	plates:     [len(FINISHES) * 2]Plate,
	fonts:      [3]dui.Font,
}

state := State {
	zoom = 1,
}

ns :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

make_pipeline :: proc(device: ^MTL.Device, format: MTL.PixelFormat) -> ^MTL.RenderPipelineState {
	library, err := device->newLibraryWithSource(ns(SHADER), nil)
	if library == nil {
		fmt.eprintln("shader:", err->localizedDescription()->odinString())
		return nil
	}
	defer library->release()

	vertex := library->newFunctionWithName(ns("vs"))
	fragment := library->newFunctionWithName(ns("fs"))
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

approach :: proc(value, target, step: f32) -> f32 {
	if value < target do return min(value + step, target)
	return max(value - step, target)
}

prepare :: proc(gpu: ^dui.Gpu_Region, plate: ^Plate) -> bool {
	if state.generation != gpu.generation || state.pipeline == nil {
		state.generation = gpu.generation
		state.pipeline = make_pipeline((^MTL.Device)(gpu.device), MTL.PixelFormat(gpu.format))
	}
	if state.pipeline == nil do return false

	now := f64(sdl.GetTicksNS()) / 1e9
	dt := plate.last == 0 ? 0 : f32(min(now - plate.last, 0.1))
	plate.last = now

	size := [2]f32{f32(gpu.size.x), f32(gpu.size.y)}
	mouse := state.mouse * gpu.density - {gpu.rect_px.x, gpu.rect_px.y}
	if !state.has_mouse do mouse = {size.x * 0.3, -size.y}
	inside :=
		state.has_mouse && mouse.x >= 0 && mouse.y >= 0 && mouse.x < size.x && mouse.y < size.y
	plate.hover = approach(plate.hover, inside ? 1 : 0, dt * 6)
	plate.press = approach(plate.press, inside && state.mouse_down ? 1 : 0, dt * 14)

	uniforms := Uniforms {
		size   = size,
		mouse  = mouse,
		time   = f32(now),
		unit   = size.y / 36,
		radius = 8,
		hover  = plate.hover,
		press  = plate.press,
		hero   = plate.hero ? 1 : 0,
		finish = plate.finish,
	}

	pass := MTL.RenderPassDescriptor.alloc()->init()
	defer pass->release()
	attachment := pass->colorAttachments()->objectAtIndexedSubscript(0)
	attachment->setTexture((^MTL.Texture)(gpu.texture))
	attachment->setLoadAction(.DontCare)
	attachment->setStoreAction(.Store)

	encoder := (^MTL.CommandBuffer)(gpu.command_buffer)->renderCommandEncoderWithDescriptor(pass)
	encoder->setRenderPipelineState(state.pipeline)
	encoder->setFragmentBytes(&uniforms, size_of(uniforms), 0)
	encoder->drawPrimitives(.Triangle, 0, 3)
	encoder->endEncoding()
	return true
}

centred :: proc(offset: dui.Vec2, key: u64) -> dui.Box {
	return {
		position = .Absolute,
		anchor = {0.5, 0.5},
		pivot = {0.5, 0.5},
		offset = offset,
		key = key,
	}
}

plate :: proc(ui: ^dui.UI, index: int, finish: int, hero: bool, k: f32) {
	p := &state.plates[index]
	p.finish, p.hero = i32(finish), hero
	f := FINISHES[finish]
	w: f32 = hero ? LICENSE_W : 36
	key := u64(index)

	shadow :=
		hero ? dui.Shadow{color = {0, 0, 0, 160}, offset = {0, 2 * k}, blur = 8 * k} : dui.Shadow{color = {0, 0, 0, 120}, offset = {0, k}, blur = 3 * k}
	if dui.box(
		ui,
		{
			width = dui.fixed(w * k),
			height = dui.fixed(36 * k),
			radius = 8 * k,
			shadow = shadow,
			key = key,
		},
	) {
		dui.gpu_box(
			ui,
			{
				position = .Absolute,
				width = dui.fixed(w * k),
				height = dui.fixed(36 * k),
				key = key,
			},
			prepare,
			p,
		)

		dy := p.press * 0.6 * k
		if hero {
			text := dui.Text_Options {
				size   = 13 * k,
				weight = .Medium,
				nowrap = true,
				key    = key,
			}
			text.color = f.shine
			if dui.box(ui, centred({0, dy + k}, key * 4)) do dui.text(ui, LABEL, text)
			text.color = f.ink
			if dui.box(ui, centred({0, dy}, key * 4 + 1)) do dui.text(ui, LABEL, text)
		} else {
			icon := dui.Svg_Options {
				width  = dui.fixed(16 * k),
				height = dui.fixed(16 * k),
				key    = key,
			}
			icon.color = {0, 0, 0, 170}
			if dui.box(ui, centred({0, dy + k}, key * 4 + 2)) do dui.svg(ui, REFRESH, icon)
			icon.color = f.icon
			if dui.box(ui, centred({0, dy}, key * 4 + 3)) do dui.svg(ui, REFRESH, icon)
		}
	}
}

header :: proc(ui: ^dui.UI, finish: int, k: f32) {
	bar := dui.Box {
		width = dui.fixed(440 * k),
		height = dui.fixed(56 * k),
		padding = dui.pad(16 * k, 0),
		gap = 10 * k,
		align = .Center,
		justify = .End,
		fill = BAR,
		border = LINE,
		border_width = k,
		border_sides = {bottom = 1},
		key = u64(finish),
	}
	if dui.row(ui, bar) {
		plate(ui, finish * 2, finish, false, k)
		plate(ui, finish * 2 + 1, finish, true, k)
	}
}

app :: proc(ui: ^dui.UI, s: ^State) {
	dui.next_frame(ui)
	k := f32(s.zoom + 1)

	tabs := ui.styles.tabs
	tabs.list.fill = {30, 32, 36, 255}
	tabs.list.border = LINE
	tabs.text.color = MUTED
	tabs.hover_text = TEXT
	tabs.selected_text = TEXT
	tabs.selected_fill = {54, 58, 66, 255}
	tabs.selected_border = {0, 0, 0, 0}
	tabs.selected_shadow = {}

	if dui.column(ui, {width = dui.grow(), height = dui.grow(), fill = PAGE}) {
		if dui.row(
			ui,
			{width = dui.grow(), padding = dui.pad(32, 20), gap = 14, align = .Center},
		) {
			dui.text(
				ui,
				"Metal · Get a work license",
				{size = 15, weight = .Medium, color = TEXT},
			)
			dui.text(
				ui,
				"Move the pointer: the light follows it. Press a button.",
				{size = 13, color = MUTED},
			)
			if dui.row(ui, {width = dui.grow()}) {}
			dui.segmented(ui, &s.zoom, {"1×", "2×"}, {segment_width = 44, style = &tabs})
		}
		if dui.scroll(
			ui,
			{
				dir = .Column,
				width = dui.grow(),
				height = dui.grow(),
				padding = {32, 8, 32, 40},
				gap = 28,
			},
		) {
			for f, i in FINISHES {
				key := u64(i)
				if dui.column(ui, {gap = 12, key = key}) {
					if dui.row(ui, {gap = 10, align = .Center, key = key}) {
						dui.text(
							ui,
							fmt.tprintf("%02d", i + 1),
							{size = 12, color = MUTED, key = key},
						)
						dui.text(
							ui,
							f.name,
							{size = 14, weight = .Medium, color = TEXT, key = key},
						)
						dui.text(ui, f.about, {size = 13, color = MUTED, key = key})
					}
					header(ui, i, k)
				}
			}
		}
	}
}

setup :: proc(ui: ^dui.UI, renderer: ^dui.Renderer, _: rawptr) {
	state.fonts = {
		dui.font_load_bytes(renderer, "metal:funnel", FUNNEL, 400),
		dui.font_load_bytes(renderer, "metal:funnel", FUNNEL, 600),
		dui.font_load_bytes(renderer, "metal:funnel", FUNNEL, 700),
	}
	ui.fonts = {
		regular = state.fonts[0],
		medium  = state.fonts[1],
		bold    = state.fonts[2],
	}
}

on_event :: proc(ui: ^dui.UI, event: ^sdl.Event, _: rawptr) {
	#partial switch event.type {
	case .MOUSE_MOTION:
		state.mouse = {event.motion.x, event.motion.y}
		state.has_mouse = true
	case .MOUSE_BUTTON_DOWN:
		state.mouse_down = true
	case .MOUSE_BUTTON_UP:
		state.mouse_down = false
	case .WINDOW_MOUSE_LEAVE:
		state.has_mouse = false
		state.mouse_down = false
	}
}

main :: proc() {
	dui.run(
		{
			title = "Metal license button",
			size = {1040, 900},
			own_fonts = true,
			gpu_setup = setup,
			on_event = on_event,
			quit_on_close = true,
		},
		app,
		&state,
	)
}
