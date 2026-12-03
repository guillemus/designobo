package renderer

import "libs:dui"

// Instances and batches are dui's: one quad each, in device pixels of the drawing buffer, or for
// a rotated node in its draw space (xform_split), which xform maps to device pixels.

Instance_Kind :: dui.Instance_Kind
Instance_Fill :: dui.Instance_Fill
Instance :: dui.Instance
Space :: dui.Space
Draw_Command :: dui.Draw_Command
Batch :: dui.Batch

DEVICE_SPACE :: dui.DEVICE_SPACE
NO_CLIP :: dui.NO_CLIP

batch_init :: dui.batch_init
batch_begin :: dui.batch_begin
batch_rotated :: dui.batch_rotated
batch_slot :: dui.batch_slot
batch_push :: dui.batch_push
batch_close :: dui.batch_close
batch_layer :: dui.batch_layer

// Draws the batch into the target of draw_begin.
batch_flush :: proc(batch: ^Batch) {
	if host.target == 0 do return

	dui.draw_batch(host.gpu, batch, host.target, host_camera(), host_clear_take(), host_own())
}
