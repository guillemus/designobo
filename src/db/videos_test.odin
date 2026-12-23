#+test
package db

import "core:testing"

@(private = "file")
clip :: `<div><video src="/a &amp; b/c.mp4" poster="image:x"></video></div>`

@(private = "file")
CLIP_PATH :: "/a & b/c.mp4"

@(test)
test_video_paths :: proc(t: ^testing.T) {
	html :=
		clip +
		`<video style="width: 10px" muted src='/two.mov' ></video><video src="/two.mov"></video>` +
		`<video poster="/p.png"><source type="video/mp4" src="/three.mp4"></video>` +
		`<video></video><img src="/no.png"><videos src="/no.mp4"><p>&lt;video src="/no.mp4"</p>`
	paths := video_paths(html)
	testing.expect_value(t, len(paths), 3)
	testing.expect_value(t, paths[0], CLIP_PATH)
	testing.expect_value(t, paths[1], "/two.mov")
	testing.expect_value(t, paths[2], "/three.mp4")

	tags := video_tags(html)
	testing.expect_value(t, len(tags), 5)
	testing.expect_value(t, html[tags[3].poster[0]:tags[3].poster[1]], "/p.png")
	testing.expect_value(t, tags[1].poster, [2]int{})
}

@(private = "file")
still_length :: proc(path: string) -> int {
	still, err := video_still(path, context.temp_allocator)
	if err != nil do return -1

	return len(still)
}

@(test)
test_video_goes_with_its_last_use :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	_, page, _ := project_create("p")
	one, _ := frame_insert(page, "F", 0, 0)
	two, _ := frame_insert(page, "G", 0, 0)
	file := Video_File {
		bookmark = {1, 2},
		size     = 10,
		modified = 20,
	}
	testing.expect_value(t, video_hold(CLIP_PATH, file, {1, 2, 3}), Error.None)
	frame_write(one, clip)
	frame_write(two, "<p>x</p>" + clip)
	videos_loose_clear(nil)

	known, err := video_file(CLIP_PATH, context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(known.bookmark), 2)
	testing.expect_value(t, known.modified, 20)

	// A new version of the file is one for all its frames.
	testing.expect_value(t, video_hold(CLIP_PATH, file, {1, 2, 3, 4}), Error.None)
	videos_loose_clear(nil)
	testing.expect_value(t, still_length(CLIP_PATH), 4)

	frame_delete(one.id)
	videos_loose_clear(nil)
	testing.expect_value(t, still_length(CLIP_PATH), 4)

	// Let go, undo may still bring it back, until its history goes.
	frame_write(two, "<p>x</p>")
	frame_write(two, clip)
	videos_loose_clear(nil)
	testing.expect_value(t, still_length(CLIP_PATH), 4)

	frame_write(two, "<p>x</p>")
	videos_loose_clear(nil)
	testing.expect_value(t, still_length(CLIP_PATH), -1)
}

@(test)
test_rollback_keeps_videos :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	_, page, _ := project_create("p")
	frame, _ := frame_insert(page, "F", 0, 0)
	video_hold(CLIP_PATH, {bookmark = {1}}, {1, 2, 3})
	frame_write(frame, clip)
	videos_loose_clear(nil)

	begin()
	frame_delete(frame.id)
	rollback()
	testing.expect_value(t, still_length(CLIP_PATH), 3)
}
