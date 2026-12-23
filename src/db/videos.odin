package db

import "core:fmt"
import "core:strings"
import "libs:dsql"

// A frame names a video by the path of its file, which stays where it is. videos has a row per file:
// a macOS bookmark, which still finds the file once it's moved or renamed, and its first frame, the
// still drawn until it plays. The still is only a copy: size and modified say which version of the
// file it was taken from, so the app knows when to take it again. The html never names it.
//
// frame_videos says which frame uses which; only frame_write adds to it. A video goes with its last
// use, to loose_videos: this connection's videos no frame may be using, as loose_images.

// VIDEO_PREFIX starts the image url of a video's still, before the video's path.
VIDEO_PREFIX :: "video:"

// Video_File is what's known of a video's file. modified is in unix nanoseconds.
Video_File :: struct {
	bookmark:       []u8,
	size, modified: i64,
}

@(private)
videos_track :: proc() -> Error {
	table :: `
		CREATE TEMP TABLE loose_videos (
			path TEXT PRIMARY KEY,
			bookmark BLOB NOT NULL,
			size INTEGER NOT NULL,
			modified INTEGER NOT NULL,
			still BLOB NOT NULL
		)`

	return dsql.exec(conn, table)
}

// Video_Tag is where a <video> is in its html, as [start, end) spans: its opening tag, the file's
// path, and the poster's value, {} without one.
Video_Tag :: struct {
	tag, src, poster: [2]int,
}

// video_tags finds the <video>s in html, in order. The path may be on a <source> inside.
video_tags :: proc(html: string, allocator := context.temp_allocator) -> []Video_Tag {
	tags := make([dynamic]Video_Tag, allocator)
	for at := 0; true; {
		start := tag_find(html, "video", at)
		if start < 0 do break

		video: Video_Tag
		video.src, video.tag[1] = tag_attribute(html, start, "src")
		video.tag[0] = start
		video.poster, _ = tag_attribute(html, start, "poster")
		at = video.tag[1]

		if video.src == {} {
			source := tag_find(html, "source", at)
			closing := strings.index(html[at:], "</")
			if source >= 0 && closing >= 0 && source < at + closing {
				video.src, _ = tag_attribute(html, source, "src")
			}
		}
		append(&tags, video)
	}

	return tags[:]
}

@(private = "file")
tag_find :: proc(html, name: string, from: int) -> int {
	for at := from; true; {
		found := strings.index_byte(html[at:], '<')
		if found < 0 do break

		start := at + found
		at = start + 1
		end := at + len(name)
		if end >= len(html) || !strings.equal_fold(html[at:end], name) do continue
		if strings.index_byte(" \t\r\n/>", html[end]) >= 0 do return start
	}

	return -1
}

// tag_attribute is the span of an attribute's value in the tag that starts at start, and where the
// tag ends.
@(private = "file")
tag_attribute :: proc(html: string, start: int, name: string) -> (value: [2]int, end: int) {
	BLANK :: " \t\r\n/"

	at := start + 1
	for at < len(html) && strings.index_byte(BLANK + ">", html[at]) < 0 do at += 1

	for at < len(html) && html[at] != '>' {
		if strings.index_byte(BLANK, html[at]) >= 0 {
			at += 1
			continue
		}

		name_start := at
		for at < len(html) && strings.index_byte(BLANK + "=>", html[at]) < 0 do at += 1
		named := strings.equal_fold(html[name_start:at], name)
		for at < len(html) && strings.index_byte(" \t\r\n", html[at]) >= 0 do at += 1
		if at >= len(html) || html[at] != '=' {
			if at == name_start do at += 1
			continue
		}

		at += 1
		for at < len(html) && strings.index_byte(" \t\r\n", html[at]) >= 0 do at += 1
		if at >= len(html) do break

		span := [2]int{at, at}
		quote := html[at]
		if quote == '"' || quote == '\'' {
			length := strings.index_byte(html[at + 1:], quote)
			if length < 0 do return {}, len(html)

			span = {at + 1, at + 1 + length}
			at = span[1] + 1
		} else {
			for at < len(html) && strings.index_byte(" \t\r\n>", html[at]) < 0 do at += 1
			span[1] = at
		}
		if named && value == {} do value = span
	}

	return value, min(at + 1, len(html))
}

// video_paths lists the video files html names, each once.
video_paths :: proc(html: string, allocator := context.temp_allocator) -> []string {
	paths := make([dynamic]string, allocator)
	outer: for video in video_tags(html) {
		if video.src == {} do continue

		path := attribute_text(html[video.src[0]:video.src[1]], allocator)
		for listed in paths {
			if listed == path do continue outer
		}
		append(&paths, path)
	}

	return paths[:]
}

// attribute_text is the text an attribute's value stands for.
attribute_text :: proc(value: string, allocator := context.temp_allocator) -> string {
	text, _ := strings.replace_all(strings.trim_space(value), "&quot;", `"`, allocator)
	text, _ = strings.replace_all(text, "&#39;", "'", allocator)
	text, _ = strings.replace_all(text, "&lt;", "<", allocator)
	text, _ = strings.replace_all(text, "&gt;", ">", allocator)
	text, _ = strings.replace_all(text, "&amp;", "&", allocator)
	return text
}

// video_hold takes in what's known of the file at path: a new video, stored once a frame that names
// it is written, or a new version of one frames have.
video_hold :: proc(path: string, file: Video_File, still: []u8) -> Error {
	update :: `
		UPDATE videos
		SET bookmark = ?, size = ?, modified = ?, still = ?
		WHERE path = ?
		RETURNING path`
	hold :: `
		INSERT OR REPLACE INTO loose_videos (path, bookmark, size, modified, still)
		VALUES (?, ?, ?, ?, ?)`

	updated: string
	err := dsql.get(
		conn,
		&updated,
		update,
		file.bookmark,
		file.size,
		file.modified,
		still,
		path,
		allocator = context.temp_allocator,
	)
	if err != .No_Rows do return err

	return dsql.exec(conn, hold, path, file.bookmark, file.size, file.modified, still)
}

// videos_hold keeps the videos html names for this connection, whatever happens to their frames.
videos_hold :: proc(html: string) -> Error {
	query :: `
		INSERT OR REPLACE INTO loose_videos (path, bookmark, size, modified, still)
		SELECT path, bookmark, size, modified, still
		FROM videos
		WHERE path IN (SELECT value FROM json_each(?))`

	paths := video_paths(html)
	if len(paths) == 0 do return nil

	return dsql.exec(conn, query, json_list(paths))
}

// videos_loose_clear forgets the loose videos but the ones at the paths in kept.
videos_loose_clear :: proc(kept: []string) -> Error {
	query :: `
		DELETE FROM loose_videos
		WHERE path NOT IN (SELECT value FROM json_each(?))`

	if !images_tracked do return nil

	return dsql.exec(conn, query, json_list(kept))
}

// video_file is what's known of the file a design has at path, .No_Rows when nothing is.
video_file :: proc(path: string, allocator := context.allocator) -> (Video_File, Error) {
	stored :: `
		SELECT bookmark, size, modified
		FROM videos
		WHERE path = ?`
	loose :: `
		SELECT bookmark, size, modified
		FROM loose_videos
		WHERE path = ?`

	file: Video_File
	err := dsql.get(conn, &file, stored, path, allocator = allocator)
	if err == .No_Rows && images_tracked {
		err = dsql.get(conn, &file, loose, path, allocator = allocator)
	}

	return file, err
}

video_still :: proc(path: string, allocator := context.allocator) -> ([]u8, Error) {
	stored :: `
		SELECT still
		FROM videos
		WHERE path = ?`
	loose :: `
		SELECT still
		FROM loose_videos
		WHERE path = ?`

	still: []u8
	err := dsql.get(conn, &still, stored, path, allocator = allocator)
	if err == .No_Rows && images_tracked {
		err = dsql.get(conn, &still, loose, path, allocator = allocator)
	}

	return still, err
}

// frame_set_videos makes frame use the videos html names, and no others.
@(private)
frame_set_videos :: proc(frame: i64, html: string) -> Error {
	store :: `
		INSERT INTO videos (path, bookmark, size, modified, still)
		SELECT path, bookmark, size, modified, still
		FROM loose_videos
		WHERE path IN (SELECT value FROM json_each(?))
			AND path NOT IN (SELECT path FROM videos)`
	use :: `
		INSERT OR IGNORE INTO frame_videos (frame, path)
		SELECT ?, path
		FROM videos
		WHERE path IN (SELECT value FROM json_each(?))`

	paths := json_list(video_paths(html))
	videos_release(fmt.tprintf("[%d]", frame), paths) or_return

	if paths == "[]" do return nil

	dsql.exec(conn, store, paths) or_return
	return dsql.exec(conn, use, frame, paths)
}

@(private)
frame_drop_videos :: proc(frame: i64) -> Error {
	return videos_release(fmt.tprintf("[%d]", frame), "[]")
}

@(private)
page_drop_videos :: proc(page: i64) -> Error {
	query :: `
		SELECT json_group_array(id)
		FROM frames
		WHERE page = ?`

	frame_ids: string
	dsql.get(conn, &frame_ids, query, page, allocator = context.temp_allocator) or_return
	return videos_release(frame_ids, "[]")
}

// videos_release takes rows out of frame_videos, those of frames but for the paths in kept, and lets
// go the videos nothing uses then. Both are JSON lists.
@(private = "file")
videos_release :: proc(frames, kept: string) -> Error {
	release :: `
		DELETE FROM frame_videos
		WHERE frame IN (SELECT value FROM json_each(?))
			AND path NOT IN (SELECT value FROM json_each(?))
		RETURNING path`
	keep :: `
		INSERT OR REPLACE INTO loose_videos (path, bookmark, size, modified, still)
		SELECT path, bookmark, size, modified, still
		FROM videos
		WHERE path NOT IN (SELECT path FROM frame_videos)`
	unused :: `
		DELETE FROM videos
		WHERE path NOT IN (SELECT path FROM frame_videos)`

	released := make([dynamic]string, context.temp_allocator)
	dsql.select(conn, &released, release, frames, kept) or_return
	if len(released) == 0 do return nil

	dsql.exec(conn, keep) or_return
	return dsql.exec(conn, unused)
}
