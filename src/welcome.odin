package designobo

import "app:db"
import "app:design"

// The Stereo tour exported as standalone frames. Each file uses frame 1's layer IDs.
// Only the frame prefix changes when SQLite assigns a real ID in the user's library.
@(private = "file", rodata)
welcome_screens := [?]struct {
	name:    string,
	next_id: int,
	html:    string,
} {
	{"Stereo 01 · Welcome", 26, #load("../assets/welcome/welcome.html", string)},
	{"Stereo 02 · Rename the record", 35, #load("../assets/welcome/title.html", string)},
	{"Stereo 03 · Change the color", 32, #load("../assets/welcome/color.html", string)},
	{"Stereo 04 · Design a B-side", 48, #load("../assets/welcome/agent.html", string)},
	{"Stereo 05 · New project", 47, #load("../assets/welcome/project.html", string)},
}

// Called inside the setup transaction. Leave the camera unset so open_page fits the
// whole section to the actual window.
create_welcome_project :: proc() -> (id: i64, err: db.Error) {
	project, page := db.project_create("Welcome") or_return
	db.page_rename(page, "Record sleeves") or_return
	db.project_set_description(
		project,
		"A hands-on tour of Designobo through five record sleeve designs.",
	) or_return

	section := db.frame_insert(page, "Stereo · Record sleeves", -160, -936, "section") or_return
	section.next_id = 36
	section_html :: #load("../assets/welcome/section.html", string)
	db.frame_write(section, design.move_ids(section_html, section.id)) or_return

	for screen, i in welcome_screens {
		frame := db.frame_insert(
			page,
			screen.name,
			f64(i * 1100),
			0,
			parent = section.id,
		) or_return
		frame.next_id = screen.next_id
		db.frame_write(frame, design.move_ids(screen.html, frame.id)) or_return
		if i == 0 do db.project_set_cover(project, frame.id) or_return
	}

	return project, nil
}
