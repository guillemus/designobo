package db

// Every table of schema.sql as a struct, column for column and in the same order, so the shape of
// the data reads in one place. A nullable column is a Maybe. schema_test.odin fails when the two
// drift apart: change both together. The structs the app uses (Project, Page, Frame…) are shaped
// for their screens and live with their queries.

Counter_Row :: struct {
	name:  string,
	value: i64,
}

Project_Row :: struct {
	id:          i64,
	name:        string,
	created_at:  i64,
	updated_at:  i64,
	page:        i64,
	cover_frame: Maybe(i64),
	theme:       Maybe(i64),
	rules:       string,
	description: string,
}

Page_Row :: struct {
	id:          i64,
	project:     i64,
	name:        string,
	position:    i64,
	cam_x:       Maybe(f64),
	cam_y:       Maybe(f64),
	zoom:        Maybe(f64),
	rules:       string,
	description: string,
	opened_at:   Maybe(i64),
}

Frame_Row :: struct {
	id:         i64,
	page:       i64,
	name:       string,
	x:          f64,
	y:          f64,
	position:   i64,
	html:       string,
	next_id:    i64,
	updated_at: i64,
	rev:        i64,
	kind:       string,
	parent:     Maybe(i64),
}

Image_Row :: struct {
	sha:   string,
	bytes: []u8,
}

Frame_Image_Row :: struct {
	frame: i64,
	image: string,
}

Frame_Link_Row :: struct {
	frame:  i64,
	target: i64,
}

Video_Row :: struct {
	path:     string,
	bookmark: []u8,
	size:     i64,
	modified: i64,
	still:    []u8,
}

Frame_Video_Row :: struct {
	frame: i64,
	path:  string,
}

Font_Row :: struct {
	key:   string,
	bytes: []u8,
}

Pref_Row :: struct {
	key:   string,
	value: Maybe(string),
}

Arrow_Row :: struct {
	id:         i64,
	page:       i64,
	from_frame: i64,
	from_side:  string,
	to_frame:   i64,
	to_node:    string,
	to_side:    string,
	label:      string,
	color:      string,
	dashed:     bool,
	heads:      string,
}

Favorite_Row :: struct {
	project:  i64,
	position: i64,
}

Theme_Row :: struct {
	id:         i64,
	name:       string,
	rev:        i64,
	updated_at: i64,
	guidelines: string,
}

Theme_Var_Row :: struct {
	theme: i64,
	name:  string,
	light: string,
	dark:  string,
}

Starred_Font_Row :: struct {
	family:   string,
	position: i64,
}

Theme_Favorite_Row :: struct {
	theme:    i64,
	position: i64,
}

// Each table and its struct, for schema_test.odin.
@(private, rodata)
schema_rows := [?]struct {
	table: string,
	row:   typeid,
} {
	{"counters", Counter_Row},
	{"projects", Project_Row},
	{"pages", Page_Row},
	{"frames", Frame_Row},
	{"images", Image_Row},
	{"frame_images", Frame_Image_Row},
	{"frame_links", Frame_Link_Row},
	{"videos", Video_Row},
	{"frame_videos", Frame_Video_Row},
	{"fonts", Font_Row},
	{"prefs", Pref_Row},
	{"arrows", Arrow_Row},
	{"favorites", Favorite_Row},
	{"themes", Theme_Row},
	{"theme_vars", Theme_Var_Row},
	{"starred_fonts", Starred_Font_Row},
	{"theme_favorites", Theme_Favorite_Row},
}
