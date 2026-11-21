package design

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"

// Every frame of a design project is also a component: another frame's HTML places it by its
// name in PascalCase (frame "Project card" is <ProjectCard/>). Its signature comes from marks on
// its layers: data-prop on a text is a text parameter, data-prop on any other layer a show/hide
// one, data-slot on a box takes the instance's children, and its states are the looks an instance
// picks with state.

ERR_UNKNOWN_COMPONENT :: "unknown component"
ERR_UNKNOWN_PROP :: "unknown parameter"
ERR_UNKNOWN_STATE :: "unknown state"
ERR_UNKNOWN_SLOT :: "unknown slot"
ERR_CYCLE :: "component cycle"
ERR_INSTANCE_DEPTH :: "instances nest too deep"
ERR_STATE_EDIT :: "not possible in a state"
ERR_NOT_INSTANCE :: "not an instance"

MAX_INSTANCE_DEPTH :: 8

Component :: struct {
	file: i64,
	name: string,
	doc:  Document,
}

// Library is what writing and expanding instances needs of the project's frames.
Library :: struct {
	data:      rawptr,
	component: proc(data: rawptr, file: i64) -> (Component, bool),
	// named lists the frames whose component_key is key, oldest first.
	named:     proc(data: rawptr, key: string) -> []i64,
	// names lists every frame's name, for suggestions.
	names:     proc(data: rawptr) -> []string,
}

lookup :: proc(lib: ^Library, file: i64) -> (Component, bool) {
	if lib == nil do return {}, false
	return lib.component(lib.data, file)
}

lib_named :: proc(lib: ^Library, key: string) -> []i64 {
	if lib == nil do return nil
	return lib.named(lib.data, key)
}

lib_names :: proc(lib: ^Library) -> []string {
	if lib == nil do return nil
	return lib.names(lib.data)
}

// component_key is what a tag and a frame name match on: letters and digits, lowercased.
component_key :: proc(name: string, allocator := context.allocator) -> string {
	s := strings.builder_make(allocator)
	for r in name {
		if unicode.is_letter(r) || unicode.is_digit(r) do strings.write_rune(&s, unicode.to_lower(r))
	}
	key := strings.to_string(s)
	if len(key) > 1 && key[0] == 'n' && key[1] >= '0' && key[1] <= '9' do return key[1:]
	return key
}

// component_tag is the tag that places a frame: its name in PascalCase.
component_tag :: proc(name: string) -> string {
	s := strings.builder_make()
	up := true
	for r in name {
		r := r
		if !unicode.is_letter(r) && !unicode.is_digit(r) {
			up = true
			continue
		}
		if up do r = unicode.to_upper(r)
		if strings.builder_len(s) == 0 && unicode.is_digit(r) do strings.write_rune(&s, 'N')
		strings.write_rune(&s, r)
		up = false
	}

	return strings.to_string(s)
}

Param :: struct {
	name:    string,
	// type is PARAM_TEXT, which sets a text's content, or PARAM_BOOLEAN, which shows or hides a layer.
	type:    string,
	default: string,
	layer:   string,
}

// Signature is how a component is used: its states, params and slots.
Signature :: struct {
	states:      [dynamic]string,
	params:      [dynamic]Param,
	// slots are named, the default one "".
	slots:       [dynamic]string,
	slot_layers: map[string]string,
}

sig_param :: proc(s: Signature, name: string) -> (Param, bool) {
	for p in s.params do if strings.equal_fold(p.name, name) do return p, true
	return {}, false
}

// signature_string is the signature as agents read it: Button(variant: default|outline, state:
// default|loading, label, icon?, slot).
signature_string :: proc(s: Signature, name: string) -> string {
	parts: [dynamic]string
	for axis in signature_axes(s) do append(&parts, strings.concatenate({axis.name, ": ", strings.join(axis.values[:], "|")}))
	for p in s.params {
		append(&parts, strings.concatenate({p.name, "?"}) if p.type == PARAM_BOOLEAN else p.name)
	}

	for slot in s.slots {
		append(&parts, "slot" if slot == "" else strings.concatenate({"slot ", slot}))
	}

	return strings.concatenate({component_tag(name), "(", strings.join(parts[:], ", "), ")"})
}

// signature_of reads a component's signature from its states and the marks on its own layers;
// the layers of instances inside it belong to theirs.
signature_of :: proc(doc: Document) -> Signature {
	sig := Signature {
		slot_layers = make(map[string]string),
	}

	for state in doc.states do append(&sig.states, state.name)

	walk(doc.root, &sig, proc(n: Node, _: int, data: rawptr) -> bool {
		sig := (^Signature)(data)
		b := base_of(n)

		if b.prop != "" {
			if _, seen := sig_param(sig^, b.prop); !seen do append(&sig.params, param_of(n))
		}

		if box, ok := n.(^Box); ok {
			if name, has := box.slot.?; has && !slice.contains(sig.slots[:], name) {
				append(&sig.slots, name)
				sig.slot_layers[name] = box.id
			}
		}

		_, instance := n.(^Instance)
		return !instance
	})

	return sig
}

// text_of_layer is the text a layer is: a text, or a box around one text such as a padded button.
text_of_layer :: proc(n: Node) -> (^Text, bool) {
	#partial switch v in n {
	case ^Text:
		return v, true
	case ^Box:
		if len(v.children) == 1 {
			text, ok := v.children[0].(^Text)
			return text, ok
		}
	}
	return nil, false
}

// param_of is the parameter a marked layer makes.
param_of :: proc(n: Node) -> Param {
	b := base_of(n)
	p := Param {
		name  = b.prop,
		layer = b.id,
	}

	text, is_text := text_of_layer(n)
	p.type = PARAM_TEXT if is_text else PARAM_BOOLEAN

	if p.type == PARAM_BOOLEAN {
		p.default = "true" if !b.hidden else "false"
	} else {
		p.default = plain_text(text)
	}

	return p
}

// param_expects says what a param takes, after its name.
param_expects :: proc(p: Param) -> string {
	if p.type == PARAM_BOOLEAN do return "shows or hides a layer, so it is true or false"
	return "is a text"
}

// param_value checks a value given for the param and writes it as instances keep it: true or
// false, or the text itself.
param_value :: proc(p: Param, raw: string) -> (string, bool) {
	if p.type != PARAM_BOOLEAN do return raw, true

	switch lower(strings.trim_space(raw)) {
	case "", "true":
		return "true", true
	case "false":
		return "false", true
	}

	return "", false
}

// uses lists the components a document places directly, in order, without repeats.
uses :: proc(doc: Document) -> [dynamic]i64 {
	files: [dynamic]i64
	if doc.root == nil do return nil
	walk(doc.root, &files, proc(n: Node, _: int, data: rawptr) -> bool {
		files := (^[dynamic]i64)(data)
		if inst, ok := n.(^Instance); ok && !slice.contains(files[:], inst.component) do append(files, inst.component)
		return true
	})
	return files
}

// instances lists the ids of a document's instances of component file.
instances :: proc(doc: Document, file: i64) -> [dynamic]string {
	if doc.root == nil do return nil

	out: [dynamic]string

	for v in all_nodes(doc.root) {
		if inst, ok := v.node.(^Instance); ok && inst.component == file do append(&out, inst.id)
	}

	return out
}

// uses_file reports whether component file places target, directly or through others.
uses_file :: proc(lib: ^Library, file, target: i64, depth: int) -> bool {
	if file == target do return true
	if depth > MAX_INSTANCE_DEPTH do return false

	c, ok := lookup(lib, file)
	if !ok do return false
	for used in uses(c.doc) do if uses_file(lib, used, target, depth + 1) do return true

	return false
}

// nesting_depth is how deep instances nest inside a component, itself counting as one.
nesting_depth :: proc(lib: ^Library, file: i64, depth: int) -> int {
	c, ok := lookup(lib, file)
	if !ok || depth > MAX_INSTANCE_DEPTH do return depth

	deepest := depth
	for used in uses(c.doc) do deepest = max(deepest, nesting_depth(lib, used, depth + 1))

	return deepest
}

// valid_name is a state or prop name: letters, digits, - and _, starting with a letter.
valid_name :: proc(name: string) -> bool {
	if name == "" || len(name) > 40 do return false
	i := 0

	for r in name {
		ok := unicode.is_letter(r) || i > 0 && (unicode.is_digit(r) || r == '-' || r == '_')
		if !ok do return false
		i += 1
	}

	return true
}

validate_instance :: proc(inst: ^Instance, file_id: i64) -> string {
	if inst.component <= 0 do return fmt.aprintf("%s: instance %s has no component", ERR_INVALID, inst.id)
	if inst.component == file_id do return fmt.aprintf("%s: instance %s places its own frame", ERR_CYCLE, inst.id)

	for pick in strings.fields(inst.state) {
		if !valid_state_name(pick) do return fmt.aprintf("%s: instance %s has state %q", ERR_INVALID, inst.id, inst.state)
	}

	for name in inst.props {
		if !valid_name(name) do return fmt.aprintf("%s: instance %s has prop %q", ERR_INVALID, inst.id, name)
	}

	slots: [dynamic]string
	for child in inst.children {
		box, ok := child.(^Box)
		if !ok || box.slot == nil {
			return fmt.aprintf(
				"%s: instance %s holds %s, which is not a slot box",
				ERR_INVALID,
				inst.id,
				base_of(child).id,
			)
		}

		name := box.slot.?
		if slice.contains(slots[:], name) do return fmt.aprintf("%s: instance %s fills slot %q twice", ERR_INVALID, inst.id, name)
		append(&slots, name)
	}

	return ""
}

validate_states :: proc(d: Document) -> string {
	names: [dynamic]string

	for state in d.states {
		if !valid_state_name(state.name) {
			return fmt.aprintf(
				"%s: state %q needs a name like loading, error or variant=outline",
				ERR_INVALID,
				state.name,
			)
		}

		if slice.contains(names[:], state.name) do return fmt.aprintf("%s: two states are named %q", ERR_INVALID, state.name)
		append(&names, state.name)

		for id in state.changes {
			if parse_layer_id(id) != "" do return fmt.aprintf("%s: state %s changes %q", ERR_INVALID, state.name, id)
		}
	}

	return ""
}

// resolve_component finds the component a tag names, or the one of names, a frame's root id or
// file id.
resolve_component :: proc(lib: ^Library, tag, of: string) -> (Component, string) {
	if lib == nil {
		return {}, fmt.aprintf("%s <%s>: components only work in a design project", ERR_UNKNOWN_COMPONENT, tag)
	}

	if of := strings.trim_space(of); of != "" {
		file, ok := strconv.parse_i64_of_base(strings.trim_suffix(of, "-0"), 10)
		if !ok do return {}, fmt.aprintf("%s: of=%q is a frame's root id such as 12-0", ERR_UNKNOWN_COMPONENT, of)
		c, found := lookup(lib, file)
		if !found do return {}, fmt.aprintf("%s: of=%q is not a frame of this project; ls lists them", ERR_UNKNOWN_COMPONENT, of)
		return c, ""
	}

	files := lib_named(lib, component_key(tag))
	switch len(files) {
	case 0:
		return {}, unknown_component(lib, tag)
	case 1:
		c, ok := lookup(lib, files[0])
		if !ok do return {}, unknown_component(lib, tag)
		return c, ""
	}

	options := make([]string, len(files))
	for file, i in files do options[i] = fmt.aprintf(`of="%s"`, root_id(file))
	return {}, fmt.aprintf("%s: %d frames are named like <%s>; add %s", ERR_UNKNOWN_COMPONENT, len(files), tag, strings.join(options, " or "))
}

unknown_component :: proc(lib: ^Library, tag: string) -> string {
	key := component_key(tag)

	close, all: [dynamic]string
	for name in lib_names(lib) {
		candidate := component_tag(name)
		append(&all, candidate)
		other := component_key(name)
		if strings.contains(other, key) || strings.contains(key, other) || edit_distance(key, other) <= 2 do append(&close, candidate)
	}

	switch {
	case len(close) > 0:
		return fmt.aprintf(
			"%s <%s>: no frame has that name; did you mean %s? A component is a frame, placed by its name in PascalCase",
			ERR_UNKNOWN_COMPONENT,
			tag,
			strings.join(close[:], ", "),
		)

	case len(all) > 0 && len(all) <= 30:
		return fmt.aprintf(
			"%s <%s>: no frame has that name. Components are the project's frames: %s",
			ERR_UNKNOWN_COMPONENT,
			tag,
			strings.join(all[:], ", "),
		)
	}

	return fmt.aprintf(
		"%s <%s>: no frame has that name. Create the component as a frame first, then place it by its name in PascalCase",
		ERR_UNKNOWN_COMPONENT,
		tag,
	)
}

// describe is an instance as get_tree shows it: Button(state: loading, label: "Saving…").
describe :: proc(inst: ^Instance, lib: ^Library) -> string {
	name := strings.concatenate({"missing component ", root_id(inst.component)})
	if c, ok := lookup(lib, inst.component); ok do name = component_tag(c.name)

	parts: [dynamic]string

	for pick in strings.fields(inst.state) {
		axis, value := state_axis(pick)
		append(&parts, strings.concatenate({axis, ": ", value}))
	}
	for key in sorted_keys(inst.props) do append(&parts, fmt.aprintf("%s: %q", key, preview(inst.props[key], 30)))

	return strings.concatenate({name, "(", strings.join(parts[:], ", "), ")"})
}

// Axes. A state named axis=value (variant=destructive, size=sm) is one value of an axis; a plain
// name (hover, loading) is a value of the implicit axis state. An instance picks at most one
// value per axis, and Instance.state holds the picks joined by a space in the component's state
// order, such as "variant=destructive size=sm hover". A pick of default (state default,
// variant=default) in a setting clears that axis.

IMPLICIT_AXIS :: "state"

state_axis :: proc(name: string) -> (axis, value: string) {
	if a, v, ok := cut(name, "="); ok do return a, v
	return IMPLICIT_AXIS, name
}

axis_pick :: proc(axis, value: string) -> string {
	if axis == IMPLICIT_AXIS do return value
	return strings.concatenate({axis, "=", value})
}

// valid_state_name is a state name: a name, or axis=value with a name and a value, which may
// also be a number, as design systems size things (size=24).
valid_state_name :: proc(name: string) -> bool {
	axis, value, ok := cut(name, "=")
	if !ok do return valid_name(name) && name != "default"
	return valid_name(axis) && valid_value(value) && !INSTANCE_ATTRS[axis] && value != "default"
}

valid_value :: proc(value: string) -> bool {
	if value == "" || len(value) > 40 do return false
	for r in value do if !unicode.is_letter(r) && !unicode.is_digit(r) && r != '-' && r != '_' do return false
	return true
}

Axis :: struct {
	name:   string,
	values: [dynamic]string,
}

// signature_axes are a component's state axes, in the order its states first name them.
signature_axes :: proc(s: Signature) -> [dynamic]Axis {
	axes: [dynamic]Axis

	for name in s.states {
		axis, value := state_axis(name)
		i := -1
		for a, j in axes do if a.name == axis do i = j

		if i < 0 {
			append(&axes, Axis{name = axis})
			append(&axes[len(axes) - 1].values, "default")
			i = len(axes) - 1
		}

		append(&axes[i].values, value)
	}

	return axes
}

sig_has_axis :: proc(s: Signature, name: string) -> bool {
	for a in signature_axes(s) do if a.name == name do return true
	return false
}

// merge_picks is picks a with the axes b picks replaced, default picks included.
merge_picks :: proc(a, b: string) -> string {
	out := slice.clone_to_dynamic(strings.fields(a, context.temp_allocator))

	for pick in strings.fields(b) {
		axis, _ := state_axis(pick)
		kept: [dynamic]string
		for p in out {
			other, _ := state_axis(p)
			if other != axis do append(&kept, p)
		}

		out = kept
		append(&out, pick)
	}

	return strings.join(out[:], " ")
}

// apply_picks is an instance's state with the axes picks sets replaced; default picks clear theirs.
apply_picks :: proc(state, picks: string) -> string {
	kept: [dynamic]string
	for p in strings.fields(merge_picks(state, picks)) {
		_, value := state_axis(p)
		if value != "default" do append(&kept, p)
	}
	return strings.join(kept[:], " ")
}

// choose_states checks picks against a component's states and applies them to state, in the
// component's order.
choose_states :: proc(c: Component, sig: Signature, state: string, picks: []string) -> (string, string) {
	for pick in picks {
		axis, value := state_axis(pick)
		if value == "default" {
			if axis != IMPLICIT_AXIS && !sig_has_axis(sig, axis) do return "", unknown_state(c.name, sig, pick)
			continue
		}
		if !slice.contains(sig.states[:], pick) do return "", unknown_state(c.name, sig, pick)
	}

	chosen := strings.fields(apply_picks(state, strings.join(picks, " ")))
	ordered: [dynamic]string
	for name in sig.states do if slice.contains(chosen[:], name) do append(&ordered, name)
	return strings.join(ordered[:], " "), ""
}

// state_collisions warns about states on other axes than state that change the same CSS
// property of the same layer: an instance picking both shows the later one's.
state_collisions :: proc(doc: Document, state: string) -> [dynamic]string {
	s, ok := state_named(doc, state)
	if !ok do return nil

	axis, _ := state_axis(state)
	lines: [dynamic]string

	for other, i in doc.states {
		if other_axis, _ := state_axis(other.name); other_axis == axis do continue

		for id in sorted_keys(s.changes) {
			theirs, has := other.changes[id]
			if !has do continue

			props: [dynamic]string
			for prop in sorted_keys(s.changes[id].css) {
				if prop in theirs.css do append(&props, prop)
			}

			if len(props) == 0 do continue
			later := other.name
			mine := -1
			for x, j in doc.states do if x.name == state {mine = j; break}
			if mine > i do later = state

			append(
				&lines,
				fmt.aprintf(
					"%s and %s both set %s on %s; an instance with both shows %s's.",
					state,
					other.name,
					strings.join(props[:], ", "),
					id,
					later,
				),
			)
		}
	}

	return lines
}

// slot_layer finds a slot an instance of c fills, and its box.
slot_layer :: proc(c: Component, name: string) -> (^Box, string) {
	sig := signature_of(c.doc)
	layer, ok := sig.slot_layers[name]
	if !ok do return nil, unknown_slot(c.name, sig, name)

	box := new(Box)
	c := c

	if found, err := tree_find(index_tree(&c.doc), layer); err == "" {
		if b, is_box := found.node.(^Box); is_box do box = b
	}

	return box, ""
}

change_empty :: proc(c: Change) -> bool {
	return(
		len(c.css) == 0 &&
		c.text == nil &&
		c.markup == nil &&
		c.src == nil &&
		c.hidden == nil &&
		c.children == nil &&
		!change_sets_instance(c) \
	)
}

// change_sets_instance reports a change that sets a nested instance's state or props.
change_sets_instance :: proc(c: Change) -> bool {
	return c.state != nil || len(c.props) > 0
}
