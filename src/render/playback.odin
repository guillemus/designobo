package renderer

import "core:hash"
import "core:mem"
import "core:strings"
import "libs:dui"

// The video playing on the canvas: its frames are drawn in place of the still of one image node.
// Only the live recording of the node's screen draws them: pictures, bakes and exports keep the
// still. The recording draws a texture whose pixels change under it (playback_show), so it is made
// once when playing starts and again when it stops, not for every frame of the video.
Playback :: struct {
	node:    string, // owned; "" while nothing plays
	texture: dui.Texture,
	// The texture dui made, which it gets back to free: meanwhile its handle shows the video's.
	own:     dui.Native_Texture,
	w, h:    i32,
	// Changes when playing starts and stops: recordings made before are stale.
	id:      u32,
	shown:   u64, // frames of the video so far
}

playback: Playback

playback_start :: proc(node: string, w, h: i32) {
	playback_stop()

	playback.node = strings.clone(node, state.allocator)
	playback.texture = dui.texture_create(host.gpu, 1, 1)
	if playback.texture != 0 {
		slot := &host.gpu.textures[playback.texture]
		playback.own = slot.texture
		slot.w = u32(w)
		slot.h = u32(h)
	}
	playback.w = w
	playback.h = h
	playback.id += 1
	scene_moved()
}

playback_stop :: proc() {
	if playback.node == "" do return

	delete(playback.node, state.allocator)
	playback.node = ""
	if playback.texture != 0 do host.gpu.textures[playback.texture].texture = playback.own
	playback.own = nil
	gpu_delete_texture(playback.texture)
	playback.texture = 0
	scene_moved()
}

// The video's next frame, a Metal texture, which the caller keeps until playback_stop or a few frames
// after the next. dui has no textures from elsewhere, so the frame takes the place of the one behind
// a handle of its own: what was recorded with the handle draws it.
playback_show :: proc(frame: dui.Native_Texture) {
	if playback.node == "" || playback.texture == 0 do return

	host.gpu.textures[playback.texture].texture = frame
	playback.shown += 1
	// The scene's last pixels hold the frame before.
	state.layer.stale = true
}

playback_in :: proc(frame: ^Frame) -> bool {
	if playback.node == "" do return false

	ref, found := node_ref(playback.node)
	return found && &state.frames[ref.frame] == frame
}

// What a live recording of frame was made with: equal ids draw the same.
@(private)
playback_id :: proc(frame: ^Frame) -> u32 {
	if !playback_in(frame) do return 0

	return playback.id
}

// Whether the recording being made draws the video in place of node's still.
@(private)
playback_draws :: proc(frame: ^Frame, node: ^Node) -> bool {
	if playback.node == "" || !state.recording || state.picturing do return false

	return str_get(frame, node.id) == playback.node
}

@(private)
playback_mark :: proc(mark: u64) -> u64 {
	return hash.fnv64a(mem.ptr_to_bytes(&playback.shown), mark)
}

// A node drawn as the still of a video: an image whose document names the video's file.
Video_Node :: struct {
	id, path: string, // in the frame's memory: for this app frame only
	rect:     [4]f64, // in the world
}

video_of :: proc(id: string) -> (Video_Node, bool) {
	ref, found := node_ref(id)
	if !found do return {}, false

	return video_node(&state.frames[ref.frame], int(ref.node))
}

// The videos of the frames in view, but for those with another frame over their middle.
videos_on_page :: proc(allocator := context.temp_allocator) -> []Video_Node {
	videos := make([dynamic]Video_Node, allocator)
	frame_spans()
	seen := world_span({0, 0, state.css_w * state.pixel_ratio, state.css_h * state.pixel_ratio}, 0)
	for &frame, frame_idx in state.frames {
		if !frame.has_video do continue
		if !label_span_overlaps(state.frame_bounds[frame_idx], seen) do continue

		for i in 0 ..< len(frame.nodes) {
			video, is_video := video_node(&frame, i)
			if is_video && !video_covered(video, frame_idx) do append(&videos, video)
		}
	}

	return videos[:]
}

@(private = "file")
video_covered :: proc(video: Video_Node, frame_idx: int) -> bool {
	raised := state.frames[frame_idx].raised
	middle_x := video.rect[0] + video.rect[2] / 2
	middle_y := video.rect[1] + video.rect[3] / 2
	middle := Span4{middle_x, middle_y, middle_x, middle_y}
	for bounds, other_idx in state.frame_bounds {
		other := &state.frames[other_idx]
		above := other_idx > frame_idx && other.raised == raised
		if !above && !(other.raised && !raised) do continue
		if label_span_overlaps(bounds, middle) do return true
	}

	return false
}

@(private = "file")
video_node :: proc(frame: ^Frame, node_idx: int) -> (Video_Node, bool) {
	if node_idx >= len(frame.nodes) || frame.nodes[node_idx].video.len == 0 do return {}, false

	layout_dirty_frames()
	node := &frame.nodes[node_idx]
	box := paint_box(frame, node)
	video := Video_Node {
		id   = str_get(frame, node.id),
		path = str_get(frame, node.video),
		rect = {frame.x + f64(box.x), frame.y + f64(box.y), f64(box.w), f64(box.h)},
	}
	return video, box.w > 0 && box.h > 0
}
