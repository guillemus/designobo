#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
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
component_key :: proc(name: string) -> string {
	s := strings.builder_make()
	for r in name {
		if unicode.is_letter(r) || unicode.is_digit(r) do strings.write_rune(&s, unicode.to_lower(r))
	}
	return strings.to_string(s)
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
	for p in s.params do if equal_fold(p.name, name) do return p, true
	return {}, false
}

sig_has_state :: proc(s: Signature, name: string) -> bool {
	return contains_string(s.states[:], name)
}

// signature_empty reports a frame with nothing to set: it is still a component, used as it is.
signature_empty :: proc(s: Signature) -> bool {
	return len(s.states) == 0 && len(s.params) == 0 && len(s.slots) == 0
}

// signature_string is the signature as agents read it: Button(variant: default|outline, state:
// default|loading, label, icon?, slot).
signature_string :: proc(s: Signature, name: string) -> string {
	parts: [dynamic]string
	for axis in signature_axes(s) do append(&parts, concat(axis.name, ": ", strings.join(axis.values[:], "|")))
	for p in s.params {
		append(&parts, concat(p.name, "?") if p.type == PARAM_BOOLEAN else p.name)
	}
	for slot in s.slots {
		append(&parts, "slot" if slot == "" else concat("slot ", slot))
	}
	return concat(component_tag(name), "(", strings.join(parts[:], ", "), ")")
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
			if name, has := box.slot.?; has && !contains_string(sig.slots[:], name) {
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
		type  = b.control.type,
	}
	text, is_text := text_of_layer(n)
	if p.type == "" || !is_text {
		p.type = PARAM_TEXT if is_text else PARAM_BOOLEAN
	}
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
	switch lower(trim_space(raw)) {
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
	if inst.component <= 0 do return errf("%s: instance %s has no component", ERR_INVALID, inst.id)
	if inst.component == file_id do return errf("%s: instance %s places its own frame", ERR_CYCLE, inst.id)
	for pick in fields(inst.state) {
		if !valid_state_name(pick) do return errf("%s: instance %s has state %s", ERR_INVALID, inst.id, quote(inst.state))
	}
	for name in inst.props {
		if !valid_name(name) do return errf("%s: instance %s has prop %s", ERR_INVALID, inst.id, quote(name))
	}
	for id, change in inst.overrides {
		if parse_layer_id(id) != "" do return errf("%s: instance %s overrides %s", ERR_INVALID, inst.id, quote(id))
		state := change.state.? or_else ""
		for pick in fields(state) {
			axis, value := state_axis(pick)
			if !valid_state_name(pick) && (value != "default" || !valid_name(axis)) {
				return errf("%s: instance %s sets %s's state to %s", ERR_INVALID, inst.id, id, quote(state))
			}
		}
		for name in change.props {
			if !valid_name(name) do return errf("%s: instance %s sets %s's prop %s", ERR_INVALID, inst.id, id, quote(name))
		}
	}

	slots: [dynamic]string
	for child in inst.children {
		box, ok := child.(^Box)
		if !ok || box.slot == nil {
			return errf("%s: instance %s holds %s, which is not a slot box", ERR_INVALID, inst.id, base_of(child).id)
		}
		name := box.slot.?
		if contains_string(slots[:], name) do return errf("%s: instance %s fills slot %s twice", ERR_INVALID, inst.id, quote(name))
		append(&slots, name)
	}
	return ""
}

validate_states :: proc(d: Document) -> string {
	names: [dynamic]string
	for state in d.states {
		if !valid_state_name(state.name) {
			return errf("%s: state %s needs a name like loading, error or variant=outline", ERR_INVALID, quote(state.name))
		}
		if contains_string(names[:], state.name) do return errf("%s: two states are named %s", ERR_INVALID, quote(state.name))
		append(&names, state.name)
		for id in state.changes {
			if parse_layer_id(id) != "" do return errf("%s: state %s changes %s", ERR_INVALID, state.name, quote(id))
		}
	}
	return ""
}

// resolve_component finds the component a tag names, or the one of names, a frame's root id or
// file id.
resolve_component :: proc(lib: ^Library, tag, of: string) -> (Component, string) {
	if lib == nil {
		return {}, errf("%s <%s>: components only work in a design project", ERR_UNKNOWN_COMPONENT, tag)
	}

	if of := trim_space(of); of != "" {
		file, ok := parse_i64(trim_suffix(of, "-0"))
		if !ok do return {}, errf("%s: of=%s is a frame's root id such as 12-0", ERR_UNKNOWN_COMPONENT, quote(of))
		c, found := lookup(lib, file)
		if !found do return {}, errf("%s: of=%s is not a frame of this project; ls lists them", ERR_UNKNOWN_COMPONENT, quote(of))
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
	return {}, errf("%s: %d frames are named like <%s>; add %s", ERR_UNKNOWN_COMPONENT, len(files), tag, strings.join(options, " or "))
}

unknown_component :: proc(lib: ^Library, tag: string) -> string {
	key := component_key(tag)
	close, all: [dynamic]string
	for name in lib_names(lib) {
		candidate := component_tag(name)
		append(&all, candidate)
		other := component_key(name)
		if contains(other, key) || contains(key, other) || edit_distance(key, other) <= 2 do append(&close, candidate)
	}
	switch {
	case len(close) > 0:
		return errf("%s <%s>: no frame has that name; did you mean %s? A component is a frame, placed by its name in PascalCase", ERR_UNKNOWN_COMPONENT, tag, strings.join(close[:], ", "))
	case len(all) > 0 && len(all) <= 30:
		return errf("%s <%s>: no frame has that name. Components are the project's frames: %s", ERR_UNKNOWN_COMPONENT, tag, strings.join(all[:], ", "))
	}
	return errf("%s <%s>: no frame has that name. Create the component as a frame first, then place it by its name in PascalCase", ERR_UNKNOWN_COMPONENT, tag)
}

// describe is an instance as get_tree shows it: Button(state: loading, label: "Saving…").
describe :: proc(inst: ^Instance, lib: ^Library) -> string {
	name := concat("missing component ", root_id(inst.component))
	if c, ok := lookup(lib, inst.component); ok do name = component_tag(c.name)
	parts: [dynamic]string
	for pick in fields(inst.state) {
		axis, value := state_axis(pick)
		append(&parts, concat(axis, ": ", value))
	}
	for key in sorted_keys(inst.props) do append(&parts, concat(key, ": ", quote(preview(inst.props[key], 30))))
	if set := settings_attr(inst, lib); set != "" do append(&parts, concat("set: ", set))
	overridden := 0
	for _, change in inst.overrides do if !change_empty(layer_part(change)) do overridden += 1
	if overridden > 0 do append(&parts, fmt.aprintf("%d overridden", overridden))
	return concat(name, "(", strings.join(parts[:], ", "), ")")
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
	return concat(axis, "=", value)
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
	out := fields(a)
	for pick in fields(b) {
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
	for p in fields(merge_picks(state, picks)) {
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
		if !sig_has_state(sig, pick) do return "", unknown_state(c.name, sig, pick)
	}
	chosen := fields(apply_picks(state, strings.join(picks, " ")))
	ordered: [dynamic]string
	for name in sig.states do if contains_string(chosen[:], name) do append(&ordered, name)
	return strings.join(ordered[:], " "), ""
}

// state_pick is how an instance's tag picks a state: state="hover" or variant="destructive".
state_pick :: proc(name: string) -> string {
	axis, value := state_axis(name)
	return concat(axis, "=", quote(value))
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
			append(&lines, fmt.aprintf("%s and %s both set %s on %s; an instance with both shows %s's.", state, other.name, strings.join(props[:], ", "), id, later))
		}
	}
	return lines
}

// Settings. An instance's set attribute sets the state and props of instances nested in its
// component: set="sidebar/billing.state=active; sidebar/billing.label=Plans". A path goes through
// nested instances by layer name or id, one component deeper at each /; after the . comes state
// or a prop of the last one. Settings are kept in the instance's overrides by id path, so
// renaming a layer doesn't lose them.

// own_instances are a frame's own instances, those in instances' slot content included.
own_instances :: proc(doc: Document) -> [dynamic]^Instance {
	out: [dynamic]^Instance
	for v in all_nodes(doc.root) do if inst, ok := v.node.(^Instance); ok do append(&out, inst)
	return out
}

// nested_instance finds the instance of c's frame that a path segment names, by id or name.
nested_instance :: proc(c: Component, segment: string, lib: ^Library) -> (^Instance, string) {
	insts := own_instances(c.doc)
	for inst in insts do if inst.id == segment do return inst, ""
	named: [dynamic]^Instance
	for inst in insts do if equal_fold(inst.name, segment) do append(&named, inst)
	switch len(named) {
	case 1:
		return named[0], ""
	case 0:
		if len(insts) == 0 {
			return nil, errf("%s: %s places no instances, so it has no %s to set", ERR_UNKNOWN_PROP, component_tag(c.name), quote(segment))
		}
		names := make([]string, len(insts))
		for inst, i in insts do names[i] = path_segment(c, inst)
		return nil, errf("%s: %s has no instance %s; its instances are %s", ERR_UNKNOWN_PROP, component_tag(c.name), quote(segment), strings.join(names, ", "))
	}
	ids := make([]string, len(named))
	for inst, i in named do ids[i] = inst.id
	return nil, errf("%s: %s has %d instances named %s; name them apart or use an id: %s", ERR_UNKNOWN_PROP, component_tag(c.name), len(named), quote(segment), strings.join(ids, ", "))
}

// path_segment is how a set path names a nested instance: its name when that is unique and
// readable, its id otherwise.
path_segment :: proc(c: Component, inst: ^Instance) -> string {
	name := inst.name
	if name == "" || trim_space(name) != name || strings.contains_any(name, "/.;=\"'") || parse_layer_id(name) == "" {
		return inst.id
	}
	for other in own_instances(c.doc) {
		if other != inst && equal_fold(other.name, name) do return inst.id
	}
	return name
}

// parse_settings reads a set attribute against component c.
parse_settings :: proc(raw: string, c: Component, lib: ^Library) -> (map[string]Change, string) {
	entries, err := split_settings(raw)
	if err != "" do return nil, err

	settings: map[string]Change
	for entry in entries {
		left, value, ok := cut(entry, "=")
		left = trim_space(left)
		dot := strings.last_index(left, ".")
		if !ok || dot <= 0 || dot == len(left) - 1 {
			return nil, errf("%s: set=%s: each setting is path.state=value or path.prop=value, such as sidebar/billing.state=active", ERR_UNKNOWN_PROP, quote(entry))
		}
		path, key := left[:dot], trim_space(left[dot + 1:])
		value = unquote_setting(trim_space(value))

		id, nested, perr := resolve_path(c, path, lib)
		if perr != "" do return nil, perr
		change, serr := setting(nested, key, value)
		if serr != "" do return nil, serr
		settings[id] = merge_change(settings[id], change)
	}
	if len(settings) == 0 do return nil, ""
	return settings, ""
}

// resolve_path follows a path of nested instances from c, by name or id, to their id path and
// the last one's component.
resolve_path :: proc(c: Component, path: string, lib: ^Library) -> (string, Component, string) {
	c := c
	ids: [dynamic]string
	for segment in split(path, "/") {
		found, err := nested_instance(c, trim_space(segment), lib)
		if err != "" do return "", {}, err
		append(&ids, found.id)
		next, ok := lookup(lib, found.component)
		if !ok do return "", {}, errf("%s: %s's component is gone", ERR_UNKNOWN_COMPONENT, strings.join(ids[:], "/"))
		c = next
	}
	return strings.join(ids[:], "/"), c, ""
}

// slot_layer resolves a slot an instance of c fills, its own or one of a nested instance's
// (sidebar/footer, sidebar/ for its default slot), to the name the instance keeps it by, with
// ids, and the slot's box.
slot_layer :: proc(c: Component, name: string, lib: ^Library) -> (string, ^Box, string) {
	c := c
	key, slot := "", name
	if i := strings.last_index(name, "/"); i >= 0 {
		id, nested, err := resolve_path(c, name[:i], lib)
		if err != "" do return "", nil, err
		c, key, slot = nested, concat(id, "/"), trim_space(name[i + 1:])
	}
	sig := signature_of(c.doc)
	layer, ok := sig.slot_layers[slot]
	if !ok do return "", nil, unknown_slot(c.name, sig, slot)
	box := new(Box)
	if found, err := tree_find(index_tree(&c.doc), layer); err == "" {
		if b, is_box := found.node.(^Box); is_box do box = b
	}
	return concat(key, slot), box, ""
}

// slot_attr is how a tag names a slot the instance keeps by name: nested instances by name.
slot_attr :: proc(inst: ^Instance, slot: string, lib: ^Library) -> string {
	i := strings.last_index(slot, "/")
	c, ok := lookup(lib, inst.component)
	if i < 0 || !ok do return slot
	if path, found := setting_path(c, slot[:i], lib); found do return concat(path, slot[i:])
	return slot
}

// setting is one key=value of a set attribute on an instance of c.
setting :: proc(c: Component, key, value: string) -> (Change, string) {
	sig := signature_of(c.doc)
	if key == IMPLICIT_AXIS || sig_has_axis(sig, key) {
		if _, clash := sig_param(sig, key); clash && key != IMPLICIT_AXIS {
			return {}, errf("%s: %s has a prop and a state axis named %s; rename one in its frame", ERR_UNKNOWN_PROP, component_tag(c.name), key)
		}
		pick := axis_pick(key, value if value != "" else "default")
		if _, err := choose_states(c, sig, "", {pick}); err != "" do return {}, err
		return Change{state = pick}, ""
	}

	param, ok := sig_param(sig, key)
	if !ok do return {}, unknown_param(c.name, sig, key)
	checked_value, vok := param_value(param, value)
	if !vok {
		return {}, errf("%s: %s=%s of %s %s", ERR_UNKNOWN_PROP, param.name, quote(value), component_tag(c.name), param_expects(param))
	}
	props := make(map[string]string)
	props[param.name] = checked_value
	return Change{props = props}, ""
}

// split_settings splits a set attribute at the semicolons outside quotes.
split_settings :: proc(raw: string) -> ([dynamic]string, string) {
	entries: [dynamic]string
	q: rune
	start := 0
	for r, i in raw {
		switch {
		case q != 0:
			if r == q do q = 0
		case r == '\'' || r == '"':
			q = r
		case r == ';':
			append(&entries, raw[start:i])
			start = i + 1
		}
	}
	if q != 0 do return nil, errf("%s: set=%s has an unclosed quote", ERR_UNKNOWN_PROP, quote(raw))
	append(&entries, raw[start:])
	kept: [dynamic]string
	for e in entries do if trim_space(e) != "" do append(&kept, e)
	return kept, ""
}

unquote_setting :: proc(value: string) -> string {
	if len(value) >= 2 && (value[0] == '\'' || value[0] == '"') && value[len(value) - 1] == value[0] {
		return value[1:len(value) - 1]
	}
	return value
}

quote_setting :: proc(value: string) -> string {
	if !strings.contains_any(value, ";'\"") && trim_space(value) == value do return value
	if contains(value, "'") do return concat(`"`, value, `"`)
	return concat("'", value, "'")
}

// settings_attr writes an instance's settings as its set attribute, nested instances by name
// where it is unique. Settings whose path no longer leads to an instance are left out.
settings_attr :: proc(inst: ^Instance, lib: ^Library) -> string {
	c, ok := lookup(lib, inst.component)
	if !ok do return ""
	Entry :: struct {
		path, text: string,
	}
	entries: [dynamic]Entry
	for id, change in inst.overrides {
		if !change_sets_instance(change) do continue
		path, found := setting_path(c, id, lib)
		if !found do continue
		state := change.state.? or_else ""
		for pick in fields(state) {
			axis, value := state_axis(pick)
			append(&entries, Entry{path, concat(path, ".", axis, "=", quote_setting(value))})
		}
		for key in sorted_keys(change.props) {
			append(&entries, Entry{path, concat(path, ".", key, "=", quote_setting(change.props[key]))})
		}
	}
	slice.stable_sort_by(entries[:], proc(a, b: Entry) -> bool {return a.path < b.path})
	texts := make([]string, len(entries))
	for e, i in entries do texts[i] = e.text
	return strings.join(texts, "; ")
}

// setting_path turns an id path into names, or fails when it no longer leads to an instance.
setting_path :: proc(c: Component, id: string, lib: ^Library) -> (string, bool) {
	c := c
	segments: [dynamic]string
	for part in split(id, "/") {
		found: ^Instance
		for inst in own_instances(c.doc) do if inst.id == part do found = inst
		if found == nil do return "", false
		append(&segments, path_segment(c, found))
		next, ok := lookup(lib, found.component)
		if !ok do return "", false
		c = next
	}
	return strings.join(segments[:], "/"), true
}

// with_settings is an instance's old overrides with their settings replaced by new ones, as
// written in its tag's set attribute; layer overrides are kept.
with_settings :: proc(old, settings: map[string]Change) -> map[string]Change {
	out := make(map[string]Change)
	for id, change in old {
		if layer := layer_part(change); !change_empty(layer) do out[id] = layer
	}
	for id, change in settings do out[id] = merge_change(out[id], change)
	if len(out) == 0 do return nil
	return clone_changes(out)
}

// layer_part is what a change does to the layer itself, without setting a nested instance.
layer_part :: proc(c: Change) -> Change {
	c := c
	c.state, c.props = nil, nil
	return c
}

// only_settings reports overrides that only set nested instances, as parsed from a tag.
only_settings :: proc(overrides: map[string]Change) -> bool {
	for _, change in overrides do if !change_empty(layer_part(change)) do return false
	return true
}

change_empty :: proc(c: Change) -> bool {
	return len(c.css) == 0 && c.text == nil && c.markup == nil && c.src == nil && c.hidden == nil && c.children == nil && !change_sets_instance(c)
}

// change_sets_instance reports a change that sets a nested instance's state or props.
change_sets_instance :: proc(c: Change) -> bool {
	return c.state != nil || len(c.props) > 0
}
