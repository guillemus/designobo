#+feature dynamic-literals
package design

import "base:runtime"
import "core:fmt"
import "core:strings"

// The checks every document passes before it is stored, and the CSS names of the model's enums.

ALIGN_NAMES := [Align]string {
	.Start    = "start",
	.Center   = "center",
	.End      = "end",
	.Stretch  = "stretch",
	.Baseline = "baseline",
}

JUSTIFY_NAMES := [Justify]string {
	.Start         = "start",
	.Center        = "center",
	.End           = "end",
	.Space_Between = "space-between",
	.Space_Around  = "space-around",
	.Space_Evenly  = "space-evenly",
}

FIT_NAMES := [Fit]string {
	.Cover   = "cover",
	.Contain = "contain",
	.Fill    = "fill",
}

STROKE_STYLES := [Stroke_Style]string {
	.Solid  = "solid",
	.Dashed = "dashed",
	.Dotted = "dotted",
}

TEXT_ALIGN_NAMES := [Text_Align]string {
	.Left   = "left",
	.Center = "center",
	.Right  = "right",
}

TRANSFORM_NAMES := [Text_Transform]string {
	.None       = "none",
	.Uppercase  = "uppercase",
	.Lowercase  = "lowercase",
	.Capitalize = "capitalize",
}

TRACK_UNIT_NAMES := [Track_Unit]string {
	.Auto        = "auto",
	.Px          = "px",
	.Percent     = "%",
	.Fr          = "fr",
	.Min_Content = "min-content",
	.Max_Content = "max-content",
}

// validate checks the invariants every stored document keeps.
validate :: proc(d: Document) -> string {
	if d.root == nil do return fmt.aprintf("%s: document has no root", ERR_INVALID)
	file_id, n, err := parse_node_id(d.root.id)
	if err != "" || n != 0 do return fmt.aprintf("%s: the root id %q must be <file id>-0", ERR_INVALID, d.root.id)
	if d.root.w.mode != .Fixed || d.root.h.mode != .Fixed do return fmt.aprintf("%s: the frame needs a fixed width and height", ERR_INVALID)

	Ctx :: struct {
		file_id: i64,
		next_id: int,
		seen:    map[string]bool,
		problem: string,
	}
	ctx := Ctx {
		file_id = file_id,
		next_id = d.next_id,
		seen    = make(map[string]bool, allocator = runtime.heap_allocator()),
	}
	defer delete(ctx.seen)

	walk(d.root, &ctx, proc(node: Node, depth: int, data: rawptr) -> bool {
		c := (^Ctx)(data)
		if c.problem != "" do return false
		c.problem = validate_node(node, depth, c.file_id, c.next_id, &c.seen)
		return c.problem == ""
	})
	if ctx.problem != "" do return ctx.problem

	if len(ctx.seen) > MAX_NODES {
		return err_limit(
			"the frame would have %d nodes, over the limit of %d; split it into more frames",
			len(ctx.seen),
			MAX_NODES,
		)
	}

	return validate_states(d)
}

validate_node :: proc(node: Node, depth: int, file_id: i64, next_id: int, seen: ^map[string]bool) -> string {
	b := base_of(node)
	node_file, n, err := parse_node_id(b.id)
	if err != "" do return fmt.aprintf("%s: %s", ERR_INVALID, err)

	if node_file != file_id || n >= next_id {
		return fmt.aprintf(
			"%s: node id %s does not belong to frame %d with nextId %d",
			ERR_INVALID,
			b.id,
			file_id,
			next_id,
		)
	}

	if seen[b.id] do return fmt.aprintf("%s: node id %s is used twice", ERR_INVALID, b.id)
	seen[b.id] = true
	if depth > MAX_DEPTH do return err_limit("nodes would nest %d levels deep, over the limit of %d; flatten the structure", depth, MAX_DEPTH)

	#partial switch v in node {
	case ^Text:
		if size := len(plain_text(v)); size > MAX_TEXT_BYTES {
			return err_limit(
				"text node %s would hold %d bytes of text, over the limit of %d",
				b.id,
				size,
				MAX_TEXT_BYTES,
			)
		}
		if len(v.spans) > MAX_SPANS {
			return err_limit("text node %s would have %d spans, over the limit of %d", b.id, len(v.spans), MAX_SPANS)
		}

	case ^SVG:
		if len(v.markup) > MAX_SVG_BYTES {
			return err_limit(
				"svg %s is %d KiB, over the limit of %d KiB; simplify its paths",
				b.id,
				len(v.markup) >> 10,
				MAX_SVG_BYTES >> 10,
			)
		}

	case ^Instance:
		if err := validate_instance(v, file_id); err != "" do return err
	}

	if b.prop != "" && !valid_name(b.prop) {
		return fmt.aprintf(
			"%s: node %s has prop %q; props are names like label or showIcon",
			ERR_INVALID,
			b.id,
			b.prop,
		)
	}

	return ""
}

plain_text :: proc(t: ^Text) -> string {
	if len(t.spans) == 0 do return t.text
	b := strings.builder_make()
	for span in t.spans do strings.write_string(&b, span.text)
	return strings.to_string(b)
}

err_limit :: proc(format: string, args: ..any) -> string {
	return strings.concatenate({ERR_LIMIT, ": ", fmt.aprintf(format, ..args)})
}
