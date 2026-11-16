package renderer

// Topmost painted node under a screen point: the last node in pre-order whose box contains the
// point, skipping subtrees of clipping boxes that do not. Writes the id to the io buffer.
hit_test_point :: proc(sx, sy: f64) -> int {
	layout_dirty_frames()
	wx := st.cam.x + sx / st.cam.zoom
	wy := st.cam.y + sy / st.cam.zoom
	#reverse for &fr in st.frames {
		if frame_hidden(&fr) {
			continue
		}
		if hit := leaf_at(&fr, f32(wx - fr.x), f32(wy - fr.y)); hit >= 0 {
			return copy(io_buffer_data[:], str_get(&fr, fr.nodes[hit].id))
		}
	}
	return -1
}
