package motion

Scene :: struct {
	name:     string,
	group:    string,
	title:    string,
	w, h:     f32,
	duration: f32,
	draw:     proc(t: f32),
}

scenes := [?]Scene {
	{name = "welcome-c", group = "Welcome", title = "C · The mark assembles", w = 960, h = 600, duration = 5.6, draw = welcome_c},
}

find_scene :: proc(name: string) -> int {
	for s, i in scenes do if s.name == name do return i
	return -1
}

draw_scene :: proc(s: ^Scene, t: f32, x, y, scale, dpr: f32) {
	set_view(x, y, scale, dpr, s.w, s.h)
	s.draw(t)
}
