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
	.Cover      = "cover",
	.Contain    = "contain",
	.Fill       = "fill",
	.None       = "none",
	.Scale_Down = "scale-down",
}

STROKE_STYLES := [Stroke_Style]string {
	.Solid  = "solid",
	.Dashed = "dashed",
	.Dotted = "dotted",
	.Double = "double",
	.Groove = "groove",
	.Ridge  = "ridge",
	.Inset  = "inset",
	.Outset = "outset",
}

TEXT_ALIGN_LAST_NAMES := [Text_Align_Last]string {
	.Auto    = "auto",
	.Left    = "left",
	.Center  = "center",
	.Right   = "right",
	.Justify = "justify",
}

INLINE_ALIGN_NAMES := [Inline_Align]string {
	.Middle      = "middle",
	.Text_Top    = "text-top",
	.Text_Bottom = "text-bottom",
	.Top         = "top",
	.Bottom      = "bottom",
}

TEXT_ALIGN_NAMES := [Text_Align]string {
	.Left    = "left",
	.Center  = "center",
	.Right   = "right",
	.Justify = "justify",
}

TRANSFORM_NAMES := [Text_Transform]string {
	.None       = "none",
	.Uppercase  = "uppercase",
	.Lowercase  = "lowercase",
	.Capitalize = "capitalize",
}

WORD_BREAK_NAMES := [Word_Break]string {
	.Normal    = "normal",
	.Break_All = "break-all",
	.Keep_All  = "keep-all",
}

OVERFLOW_WRAP_NAMES := [Overflow_Wrap]string {
	.Normal     = "normal",
	.Anywhere   = "anywhere",
	.Break_Word = "break-word",
}

WRAP_STYLE_NAMES := [Wrap_Style]string {
	.Auto    = "auto",
	.Balance = "balance",
	.Pretty  = "pretty",
}

TRACK_UNIT_NAMES := [Track_Unit]string {
	.Auto        = "auto",
	.Px          = "px",
	.Percent     = "%",
	.Fr          = "fr",
	.Min_Content = "min-content",
	.Max_Content = "max-content",
	.Fit_Content = "fit-content",
}

// validate checks the invariants every stored document keeps.
validate :: proc(doc: Document) -> string {
	if doc.root == nil {
		return fmt.aprintf("%s: document has no root", ERR_INVALID)
	}

	file_id, root_number, err := parse_node_id(doc.root.id)
	if err != "" || root_number != 0 {
		return fmt.aprintf("%s: the root id %q must be <file id>-0", ERR_INVALID, doc.root.id)
	}

	if doc.root.w.mode != .Fixed || doc.root.h.mode != .Fixed {
		return fmt.aprintf("%s: the frame needs a fixed width and height", ERR_INVALID)
	}

	Walk_State :: struct {
		file_id: i64,
		next_id: int,
		seen:    map[string]bool,
		problem: string,
	}
	state := Walk_State {
		file_id = file_id,
		next_id = doc.next_id,
		seen    = make(map[string]bool, allocator = runtime.heap_allocator()),
	}
	defer delete(state.seen)

	walk(doc.root, &state, proc(node: Node, depth: int, data: rawptr) -> bool {
		state := (^Walk_State)(data)
		if state.problem != "" do return false

		state.problem = validate_node(node, depth, state.file_id, state.next_id, &state.seen)
		return state.problem == ""
	})
	if state.problem != "" do return state.problem

	if len(state.seen) > MAX_NODES {
		return limit_error(
			"the frame would have %d nodes, over the limit of %d; split it into more frames",
			len(state.seen),
			MAX_NODES,
		)
	}

	return ""
}

validate_node :: proc(
	node: Node,
	depth: int,
	file_id: i64,
	next_id: int,
	seen: ^map[string]bool,
) -> string {
	base := base_of(node)
	node_file, node_number, err := parse_node_id(base.id)
	if err != "" {
		return fmt.aprintf("%s: %s", ERR_INVALID, err)
	}

	if node_file != file_id || node_number >= next_id {
		return fmt.aprintf(
			"%s: node id %s does not belong to frame %d with nextId %d",
			ERR_INVALID,
			base.id,
			file_id,
			next_id,
		)
	}

	if seen[base.id] {
		return fmt.aprintf("%s: node id %s is used twice", ERR_INVALID, base.id)
	}

	seen[base.id] = true

	if depth > MAX_DEPTH {
		return limit_error(
			"nodes would nest %d levels deep, over the limit of %d; flatten the structure",
			depth,
			MAX_DEPTH,
		)
	}

	#partial switch layer in node {
	case ^Text:
		if size := len(plain_text(layer)); size > MAX_TEXT_BYTES {
			return limit_error(
				"text node %s would hold %d bytes of text, over the limit of %d",
				base.id,
				size,
				MAX_TEXT_BYTES,
			)
		}

		if len(layer.spans) > MAX_SPANS {
			return limit_error(
				"text node %s would have %d spans, over the limit of %d",
				base.id,
				len(layer.spans),
				MAX_SPANS,
			)
		}

	case ^SVG:
		if len(layer.markup) > MAX_SVG_BYTES {
			return limit_error(
				"svg %s is %d KiB, over the limit of %d KiB; simplify its paths",
				base.id,
				len(layer.markup) >> 10,
				MAX_SVG_BYTES >> 10,
			)
		}

	case ^Instance:
		if instance_err := validate_instance(layer, file_id); instance_err != "" {
			return instance_err
		}
	}

	if base.prop != "" && !valid_name(base.prop) {
		return fmt.aprintf(
			"%s: node %s has prop %q; props are names like label or showIcon",
			ERR_INVALID,
			base.id,
			base.prop,
		)
	}

	return ""
}

plain_text :: proc(text: ^Text) -> string {
	if len(text.spans) == 0 do return text.text

	builder := strings.builder_make()
	for span in text.spans {
		strings.write_string(&builder, span.text)
	}

	return strings.to_string(builder)
}

limit_error :: proc(format: string, args: ..any) -> string {
	message := fmt.aprintf(format, ..args)
	return strings.concatenate({ERR_LIMIT, ": ", message})
}
