package designobo

import "app:config"
import "app:db"
import "app:design"
import "app:movie"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

// video_in is the video at path to add: its still, and what finds the file and tells its version.
video_in :: proc(path: string) -> (video: Image_In, err: movie.Error) {
	// Before the still: a file that changes meanwhile then has another version than the still's.
	file := video_version(path)
	still, still_err := movie.still_take(path, context.temp_allocator)
	if still_err != nil do return {}, still_err

	file.bookmark = movie.bookmark_make(path, context.temp_allocator)

	video = {
		name  = image_name(path),
		bytes = still.jpeg,
		video = path,
		file  = file,
		size  = {still.w, still.h},
	}
	return video, nil
}

// video_version is the size and date of the file at path, which change with what's in it.
video_version :: proc(path: string) -> db.Video_File {
	info, err := os.stat(path, context.temp_allocator)
	if err != nil do return {}

	return {size = i64(info.size), modified = time.to_unix_nanoseconds(info.modification_time)}
}

// video_store takes in a video for the frames that are to name it.
video_store :: proc(video: Image_In) -> string {
	if err := db.video_hold(video.video, video.file, video.bytes); err != nil {
		return fmt.tprintf("couldn't be saved: %s", cli_db_error(err))
	}

	video_files_forget()
	return ""
}

// video_problem is what the app says of a video it can't show.
video_problem :: proc(path: string, err: movie.Error) -> string {
	name := filepath.base(path)
	switch err {
	case .None:
	case .Missing:
		return tprintf("%s was moved or deleted", name)
	case .Wrong_Type:
		return tprintf("Can't play %s files. Use an mp4 or mov.", video_type(path))
	case .Unplayable:
		return tprintf("Can't play %s", name)
	}

	return ""
}

// video_problem_cli says it to an agent, with what to do.
video_problem_cli :: proc(path: string, err: movie.Error) -> string {
	name := filepath.base(path)
	switch err {
	case .None:
	case .Missing:
		return fmt.aprintf("no file at %s", path)
	case .Wrong_Type:
		type := video_type(path)
		return fmt.aprintf(
			"macOS can't play %s: convert it to a new mp4 file and keep the original, as with ffmpeg -i in.%s out.mp4",
			name,
			type,
		)
	case .Unplayable:
		return fmt.aprintf(
			"macOS can't play %s: it's broken, has no video, or uses a codec macOS lacks (H.264 and HEVC work)",
			name,
		)
	}

	return ""
}

@(private = "file")
video_type :: proc(path: string) -> string {
	extension := strings.trim_prefix(filepath.ext(path), ".")
	return strings.to_lower(extension, context.temp_allocator)
}

// import_videos makes the path of each <video> in HTML absolute and gives it the video's size, and
// takes in its still. The file stays where it is.
import_videos :: proc(source: string) -> (string, string) {
	tags := db.video_tags(source)
	if len(tags) == 0 do return source, ""

	builder := strings.builder_make(context.temp_allocator)
	last := 0
	for tag in tags {
		if tag.src == {} {
			return "", fmt.aprint(
				"<video> needs a src: the path of an mp4 or mov file on this Mac",
			)
		}

		path, path_err := video_path(db.attribute_text(source[tag.src[0]:tag.src[1]]))
		if path_err != "" do return "", path_err

		opening := source[tag.tag[0]:tag.tag[1]]
		opening = design.tag_set(opening, "src", design.escape_attr(path))
		if os.exists(path) || video_find(path) == "" {
			video, video_err := video_in(path)
			if video_err != nil do return "", video_problem_cli(path, video_err)

			store_err := video_store(video)
			if store_err != "" do return "", fmt.aprintf("%s %s", path, store_err)

			opening = video_tag_sized(opening, video.size)
		}

		strings.write_string(&builder, source[last:tag.tag[0]])
		strings.write_string(&builder, opening)
		last = tag.tag[1]

		// What's inside is for browsers without video: a <source> is in the src by now.
		inside := strings.index(source[last:], "</video")
		if inside >= 0 do last += inside
	}

	strings.write_string(&builder, source[last:])
	return strings.to_string(builder), ""
}

// video_tag_sized gives a <video> its video's own shape, and its width when it has no size, unless
// its style says otherwise.
@(private = "file")
video_tag_sized :: proc(opening: string, size: [2]int) -> string {
	_, width_attribute := design.tag_value(opening, "width")
	_, height_attribute := design.tag_value(opening, "height")
	has_width := width_attribute
	has_height := height_attribute

	style, _ := design.tag_value(opening, "style")
	for declaration in design.parse_style_attr(style) {
		switch declaration.prop {
		case "aspect-ratio":
			return opening
		case "width":
			has_width = true
		case "height":
			has_height = true
		}
	}
	if has_width && has_height do return opening

	sizes := fmt.tprintf("aspect-ratio: %d / %d", size.x, size.y)
	if !has_width && !has_height do sizes = fmt.tprintf("width: %dpx; %s", size.x, sizes)
	if strings.trim_space(style) != "" do sizes = fmt.tprintf("%s; %s", sizes, style)
	return design.tag_set(opening, "style", sizes)
}

// video_path is the absolute path of a <video>'s src, which may be relative to the folder the
// command runs in, start with ~, or be a file:// URL.
@(private = "file")
video_path :: proc(value: string) -> (path: string, err: string) {
	if remote_image_url(value) {
		return "", fmt.aprintf(
			"%s is on the web: a video plays from a file on this Mac, so download it first and use its path",
			value,
		)
	}
	if local, ok := local_image_path(value); ok do return local, ""
	if strings.has_prefix(value, "~/") {
		return strings.concatenate({config.env.home, value[1:]}), ""
	}

	absolute, path_err := os.get_absolute_path(value, context.allocator)
	if path_err != nil do return "", fmt.aprintf("no file at %s", value)

	return absolute, ""
}

video_frame_styles :: proc(w, h: f64) -> design.Styles {
	styles := make(design.Styles)
	styles["width"] = design.css_px(w)
	styles["height"] = design.css_px(h)

	return styles
}

video_tag :: proc(video: Stored_Image, style: string) -> string {
	return fmt.aprintf(
		`<video data-name="%s" src="%s" style="%s"></video>`,
		design.escape_attr(video.name),
		design.escape_attr(video.video),
		style,
	)
}

// video_fill_frame puts a video in an empty frame, filling it.
video_fill_frame :: proc(
	doc: design.Document,
	library: ^design.Library,
	video: Stored_Image,
) -> (
	design.Document,
	string,
) {
	into := design.Into {
		parent_id = doc.root.id,
	}
	filled, result, err := design.insert_html(
		doc,
		into,
		video_tag(video, "width: 100%; height: 100%"),
		library,
	)
	if err == "" do err = design.rejected(result.warnings[:])
	return filled, err
}
