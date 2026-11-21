package design

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"

// Every frame of a design project is also a component: another frame's HTML places it by its
// name in PascalCase (frame "Project card" is <ProjectCard/>). Its signature comes from marks on
// its layers: data-prop on a text is a text parameter, data-prop on any other layer a show/hide
// one, and data-slot on a box takes the instance's children.

ERR_UNKNOWN_COMPONENT :: "unknown component"
ERR_UNKNOWN_PROP :: "unknown parameter"
ERR_UNKNOWN_SLOT :: "unknown slot"
ERR_CYCLE :: "component cycle"
ERR_INSTANCE_DEPTH :: "instances nest too deep"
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

// Signature is how a component is used: its params and slots.
Signature :: struct {
	params:      [dynamic]Param,
	// slots are named, the default one "".
	slots:       [dynamic]string,
	slot_layers: map[string]string,
}

sig_param :: proc(s: Signature, name: string) -> (Param, bool) {
	for p in s.params do if strings.equal_fold(p.name, name) do return p, true
	return {}, false
}

// signature_string is the signature as agents read it: Button(label, icon?, slot).
signature_string :: proc(s: Signature, name: string) -> string {
	parts: [dynamic]string
	for p in s.params {
		append(&parts, strings.concatenate({p.name, "?"}) if p.type == PARAM_BOOLEAN else p.name)
	}

	for slot in s.slots {
		append(&parts, "slot" if slot == "" else strings.concatenate({"slot ", slot}))
	}

	return strings.concatenate({component_tag(name), "(", strings.join(parts[:], ", "), ")"})
}

// signature_of reads a component's signature from the marks on its own layers;
// the layers of instances inside it belong to theirs.
signature_of :: proc(doc: Document) -> Signature {
	sig := Signature {
		slot_layers = make(map[string]string),
	}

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

// valid_name is a prop name: letters, digits, - and _, starting with a letter.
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

// describe is an instance as get_tree shows it: Button(label: "Saving…").
describe :: proc(inst: ^Instance, lib: ^Library) -> string {
	name := strings.concatenate({"missing component ", root_id(inst.component)})
	if c, ok := lookup(lib, inst.component); ok do name = component_tag(c.name)

	parts: [dynamic]string

	for key in sorted_keys(inst.props) do append(&parts, fmt.aprintf("%s: %q", key, preview(inst.props[key], 30)))

	return strings.concatenate({name, "(", strings.join(parts[:], ", "), ")"})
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
