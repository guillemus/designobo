package designobo

import "app:db"
import "app:design"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

cli_doctor :: proc(raw: []string) -> int {
	if err := cli_open(); err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}
	defer db.close()

	problems, frame_count, arrow_count: int
	problem :: proc(problems: ^int, format: string, args: ..any) {
		fmt.printfln(format, ..args)
		problems^ += 1
	}

	for project in db.project_list() or_else nil {
		designs := load_designs(project.id)
		pages, _ := db.page_list(project.id)

		for page in pages {
			for value in page.camera {
				if !finite(value) {
					problem(
						&problems,
						"page %d %q: camera %v isn't finite",
						page.id,
						page.name,
						page.camera,
					)
					break
				}
			}
		}

		for frame in designs.frames {
			frame_count += 1
			if !finite(frame.x) || !finite(frame.y) {
				problem(
					&problems,
					"frame %d %q: at %v,%v",
					frame.id,
					short_name(frame.name),
					frame.x,
					frame.y,
				)
			}

			if !read_design(designs, frame) {
				problem(
					&problems,
					"frame %d %q can't be read: %s",
					frame.id,
					short_name(frame.name),
					frame.err,
				)
				continue
			}

			for visited in design.all_nodes(frame.doc.root) {
				instance := visited.node.(^design.Instance) or_continue
				if instance.at == {} || find_design(designs, instance.component) != nil do continue

				problem(
					&problems,
					"frame %d %q: instance %s <%s> places frame %d, which isn't in the project; delete it, or write the layers it should draw",
					frame.id,
					short_name(frame.name),
					instance.id,
					instance.tag,
					instance.component,
				)
			}

			used, _ := db.frame_image_list(frame.id)
			html, _ := db.frame_html(frame.id)
			for sha in db.image_names(html) {
				if slice.contains(used[:], sha) do continue

				problem(
					&problems,
					"frame %d %q: names image:%s, which isn't in the database",
					frame.id,
					short_name(frame.name),
					sha,
				)
			}

			size := design.frame_size(frame.doc)
			if !finite(size.w) || !finite(size.h) || size.w < 0 || size.h < 0 {
				problem(
					&problems,
					"frame %d %q: size %vx%v",
					frame.id,
					short_name(frame.name),
					size.w,
					size.h,
				)
			}

			parent := find_design(designs, frame.parent)
			if parent != nil && is_section(frame) && is_section(parent) {
				problem(
					&problems,
					"section %d %q is inside section %d",
					frame.id,
					short_name(frame.name),
					parent.id,
				)
			}

			at := frame
			for _ in 0 ..= len(designs.frames) {
				at = find_design(designs, at.parent)
				if at == nil do break

				if at.id == frame.id {
					problem(
						&problems,
						"frame %d %q is its own ancestor",
						frame.id,
						short_name(frame.name),
					)
					break
				}
			}
		}

		for page in pages {
			for arrow in db.arrow_list(page.id) or_else nil {
				arrow_count += 1
				if arrow.from_frame == arrow.to_frame {
					problem(
						&problems,
						"arrow %d goes from frame %d to itself",
						arrow.id,
						arrow.from_frame,
					)
				}

				for end in ([2]i64{arrow.from_frame, arrow.to_frame}) {
					_, end_page, err := db.frame_place(end)
					if err == nil && end_page != arrow.page {
						problem(
							&problems,
							"arrow %d on page %d ends at frame %d on page %d",
							arrow.id,
							arrow.page,
							end,
							end_page,
						)
					}
				}
			}
		}
	}

	unused, _ := db.image_unused_count()
	if unused > 0 do problem(&problems, "%d images no frame uses", unused)

	if problems > 0 do return 1

	fmt.printfln("ok: %d frames, %d arrows", frame_count, arrow_count)
	return 0
}

@(private = "file")
finite :: proc(value: f64) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

short_name :: proc(name: string) -> string {
	if strings.rune_count(name) <= 60 do return name

	return strings.concatenate({strings.cut(name, 0, 60), "…"})
}
