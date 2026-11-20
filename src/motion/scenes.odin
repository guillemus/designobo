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
	{
		name = "welcome-c",
		group = "Welcome",
		title = "C · The mark assembles",
		w = 1440,
		h = 900,
		duration = WELCOME_LENGTH,
		draw = welcome_c,
	},
	{
		name = "welcome-d",
		group = "Welcome",
		title = "D · Tucks under",
		w = 1440,
		h = 900,
		duration = WELCOME_LENGTH,
		draw = welcome_d,
	},
	{
		name = "welcome-e",
		group = "Welcome",
		title = "E · Turns to light",
		w = 1440,
		h = 900,
		duration = WELCOME_LENGTH,
		draw = welcome_e,
	},
	{
		name = "welcome-f",
		group = "Welcome",
		title = "F · Beads and jelly",
		w = 1440,
		h = 900,
		duration = WELCOME_LENGTH,
		draw = welcome_f,
	},
	{
		name = "welcome-g",
		group = "Welcome",
		title = "G · Tap to start",
		w = 1440,
		h = 900,
		duration = TAP_AT + WELCOME_LENGTH,
		draw = welcome_g,
	},
}

find_scene :: proc(name: string) -> int {
	for s, i in scenes do if s.name == name do return i
	return -1
}

draw_scene :: proc(s: ^Scene, t: f32, x, y, scale, dpr: f32) {
	set_view(x, y, scale, dpr, s.w, s.h)
	s.draw(t)
}
