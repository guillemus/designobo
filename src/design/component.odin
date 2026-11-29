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
MAX_READ_DEPTH :: 2 * MAX_INSTANCE_DEPTH
MAX_PROP_NAME_LENGTH :: 40
SUGGESTION_MAX_EDITS :: 2
MAX_LISTED_COMPONENTS :: 30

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
	theme:     ^Theme,
}

lookup :: proc(library: ^Library, file: i64) -> (Component, bool) {
	if library == nil {
		return {}, false
	}

	return library.component(library.data, file)
}

instance_component :: proc(library: ^Library, instance: ^Instance) -> (Component, bool) {
	component, ok := lookup(library, instance.component)
	if !ok {
		return {}, false
	}
	if instance.tag != "" && component_key(instance.tag) != component_key(component.name) {
		return {}, false
	}

	return component, true
}

lib_named :: proc(library: ^Library, key: string) -> []i64 {
	if library == nil {
		return nil
	}

	return library.named(library.data, key)
}

lib_names :: proc(library: ^Library) -> []string {
	if library == nil {
		return nil
	}

	return library.names(library.data)
}

// component_key is what a tag and a frame name match on: letters and digits, lowercased.
component_key :: proc(name: string, allocator := context.allocator) -> string {
	key_builder := strings.builder_make(allocator)
	for char in name {
		if unicode.is_letter(char) || unicode.is_digit(char) {
			strings.write_rune(&key_builder, unicode.to_lower(char))
		}
	}

	key := strings.to_string(key_builder)
	if len(key) > 1 {
		second := key[1]
		starts_with_n_digit := key[0] == 'n' && second >= '0' && second <= '9'
		if starts_with_n_digit {
			return key[1:]
		}
	}

	return key
}

// component_tag is the tag that places a frame: its name in PascalCase.
component_tag :: proc(name: string) -> string {
	tag_builder := strings.builder_make()
	next_upper := true
	for name_char in name {
		char := name_char
		if !unicode.is_letter(char) && !unicode.is_digit(char) {
			next_upper = true
			continue
		}

		if next_upper {
			char = unicode.to_upper(char)
		}
		if strings.builder_len(tag_builder) == 0 && unicode.is_digit(char) {
			strings.write_rune(&tag_builder, 'N')
		}

		strings.write_rune(&tag_builder, char)
		next_upper = false
	}

	return strings.to_string(tag_builder)
}

// retag_instances writes doc's instances of file with the tag of name, file's new name; changed
// is false when doc places none under another tag.
retag_instances :: proc(
	doc: Document,
	file: i64,
	name: string,
) -> (
	out: Document,
	changed: bool,
	err: string,
) {
	tag := component_tag(name)
	if doc.root == nil || doc.source == "" || tag == "" {
		return doc, false, ""
	}

	Cut :: struct {
		start, end: int,
	}
	cuts := make([dynamic]Cut, context.temp_allocator)
	source := doc.source
	for visited in all_nodes(doc.root) {
		instance, is_instance := visited.node.(^Instance)
		if !is_instance || instance.component != file || instance.tag == tag {
			continue
		}

		at := instance.at
		open := at.start + 1
		if open + len(instance.tag) > len(source) ||
		   !strings.equal_fold(source[open:][:len(instance.tag)], instance.tag) {
			continue
		}

		append(&cuts, Cut{open, open + len(instance.tag)})
		close := at.close_start + 2
		if at.close_start >= at.open_end &&
		   at.close_start < at.end &&
		   strings.has_prefix(source[at.close_start:], "</") {
			append(&cuts, Cut{close, close + len(instance.tag)})
		}
	}

	if len(cuts) == 0 {
		return doc, false, ""
	}

	slice.sort_by(cuts[:], proc(a, b: Cut) -> bool {return a.start > b.start})
	for cut in cuts {
		source = splice(source, cut.start, cut.end, tag)
	}

	out, err = reloaded(doc, source, doc.next_id)
	return out, err == "", err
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

signature_param :: proc(signature: Signature, name: string) -> (Param, bool) {
	for param in signature.params {
		if strings.equal_fold(param.name, name) {
			return param, true
		}
	}

	return {}, false
}

// signature_string is the signature as agents read it: Button(label, icon?, slot).
signature_string :: proc(signature: Signature, name: string) -> string {
	parts: [dynamic]string
	for param in signature.params {
		part := param.name
		if param.type == PARAM_BOOLEAN {
			part = strings.concatenate({param.name, "?"})
		}
		append(&parts, part)
	}

	for slot in signature.slots {
		part := "slot"
		if slot != "" {
			part = strings.concatenate({"slot ", slot})
		}
		append(&parts, part)
	}

	tag := component_tag(name)
	joined_parts := strings.join(parts[:], ", ")
	return strings.concatenate({tag, "(", joined_parts, ")"})
}

// signature_of reads a component's signature from the marks on its own layers;
// the layers of instances inside it belong to theirs.
signature_of :: proc(doc: Document) -> Signature {
	signature := Signature {
		slot_layers = make(map[string]string),
	}

	walk(doc.root, &signature, proc(node: Node, _: int, data: rawptr) -> bool {
		signature := (^Signature)(data)
		base := base_of(node)

		if base.prop != "" {
			if _, seen := signature_param(signature^, base.prop); !seen {
				append(&signature.params, param_of(node))
			}
		}

		if box, ok := node.(^Box); ok {
			slot_name, has_slot := box.slot.?
			if has_slot && slot_name not_in signature.slot_layers {
				append(&signature.slots, slot_name)
				signature.slot_layers[slot_name] = box.id
			}
		}

		_, is_instance := node.(^Instance)
		return !is_instance
	})

	return signature
}

// text_of_layer is the text a layer is: a text, or a box around one text such as a padded button.
text_of_layer :: proc(node: Node) -> (^Text, bool) {
	#partial switch layer in node {
	case ^Text:
		return layer, true
	case ^Box:
		if len(layer.children) == 1 {
			text, ok := layer.children[0].(^Text)
			return text, ok
		}
	}

	return nil, false
}

// param_of is the parameter a marked layer makes.
param_of :: proc(node: Node) -> Param {
	base := base_of(node)
	param := Param {
		name  = base.prop,
		layer = base.id,
	}

	text, is_text := text_of_layer(node)
	param.type = PARAM_BOOLEAN
	if is_text {
		param.type = PARAM_TEXT
	}

	if param.type == PARAM_BOOLEAN {
		param.default = "true"
		if base.hidden {
			param.default = "false"
		}
	} else {
		param.default = plain_text(text)
	}

	return param
}

// param_expects says what a param takes, after its name.
param_expects :: proc(param: Param) -> string {
	if param.type == PARAM_BOOLEAN {
		return "shows or hides a layer, so it is true or false"
	}

	return "is a text"
}

// param_value checks a value given for the param and writes it as instances keep it: true or
// false, or the text itself.
param_value :: proc(param: Param, raw: string) -> (string, bool) {
	if param.type != PARAM_BOOLEAN {
		return raw, true
	}

	trimmed := strings.trim_space(raw)
	switch lower(trimmed) {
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
	if doc.root == nil {
		return nil
	}

	walk(doc.root, &files, proc(node: Node, _: int, data: rawptr) -> bool {
		files := (^[dynamic]i64)(data)
		instance, is_instance := node.(^Instance)
		if is_instance && !slice.contains(files[:], instance.component) {
			append(files, instance.component)
		}

		return true
	})

	return files
}

// instances lists the ids of a document's instances of component file.
instances :: proc(doc: Document, file: i64) -> [dynamic]string {
	if doc.root == nil {
		return nil
	}

	out: [dynamic]string

	for visited in all_nodes(doc.root) {
		instance, is_instance := visited.node.(^Instance)
		if is_instance && instance.component == file {
			append(&out, instance.id)
		}
	}

	return out
}

// uses_file reports whether component file places target, directly or through others.
uses_file :: proc(library: ^Library, file, target: i64, depth: int) -> bool {
	seen := make(map[[2]i64]bool, allocator = context.temp_allocator)
	return uses_file_seen(library, file, target, depth, &seen)
}

uses_file_seen :: proc(
	library: ^Library,
	file, target: i64,
	depth: int,
	seen: ^map[[2]i64]bool,
) -> bool {
	if file == target {
		return true
	}
	if depth > MAX_INSTANCE_DEPTH {
		return false
	}

	key := [2]i64{file, i64(depth)}
	if key in seen {
		return false
	}
	seen[key] = true

	component := lookup(library, file) or_return

	for used in uses(component.doc) {
		if uses_file_seen(library, used, target, depth + 1, seen) {
			return true
		}
	}

	return false
}

// nesting_depth is how deep instances nest inside a component, itself counting as one.
nesting_depth :: proc(library: ^Library, file: i64, depth: int) -> int {
	depths := make(map[[2]i64]int, allocator = context.temp_allocator)
	return nesting_depth_of(library, file, depth, &depths)
}

nesting_depth_of :: proc(
	library: ^Library,
	file: i64,
	depth: int,
	depths: ^map[[2]i64]int,
) -> int {
	key := [2]i64{file, i64(depth)}
	if known, ok := depths[key]; ok {
		return known
	}

	component, ok := lookup(library, file)
	if !ok || depth > MAX_INSTANCE_DEPTH {
		return depth
	}

	deepest := depth
	for used in uses(component.doc) {
		deepest = max(deepest, nesting_depth_of(library, used, depth + 1, depths))
	}
	depths[key] = deepest

	return deepest
}

// valid_name is a prop name: letters, digits, - and _, starting with a letter.
valid_name :: proc(name: string) -> bool {
	if name == "" || len(name) > MAX_PROP_NAME_LENGTH {
		return false
	}

	rune_index := 0
	for char in name {
		is_letter := unicode.is_letter(char)
		is_name_char := unicode.is_digit(char) || char == '-' || char == '_'
		allowed := is_letter || (rune_index > 0 && is_name_char)
		if !allowed {
			return false
		}

		rune_index += 1
	}

	return true
}

validate_instance :: proc(instance: ^Instance, file_id: i64) -> string {
	if instance.component <= 0 {
		return fmt.aprintf("%s: instance %s has no component", ERR_INVALID, instance.id)
	}
	if instance.component == file_id {
		return fmt.aprintf("%s: instance %s places its own frame", ERR_CYCLE, instance.id)
	}

	for name in instance.props {
		if !valid_name(name) {
			return fmt.aprintf("%s: instance %s has prop %q", ERR_INVALID, instance.id, name)
		}
	}

	filled_slots: map[string]bool
	for child in instance.children {
		box, ok := child.(^Box)
		if !ok || box.slot == nil {
			return fmt.aprintf(
				"%s: instance %s holds %s, which is not a slot box",
				ERR_INVALID,
				instance.id,
				base_of(child).id,
			)
		}

		slot_name := box.slot.?
		if slot_name in filled_slots {
			return fmt.aprintf(
				"%s: instance %s fills slot %q twice",
				ERR_INVALID,
				instance.id,
				slot_name,
			)
		}

		filled_slots[slot_name] = true
	}

	return ""
}

// resolve_component finds the component a tag names, or the one of names, a frame's root id or
// file id.
resolve_component :: proc(library: ^Library, tag, of: string) -> (Component, string) {
	if library == nil {
		return {}, fmt.aprintf("%s <%s>: components only work in a design project", ERR_UNKNOWN_COMPONENT, tag)
	}

	of_id := strings.trim_space(of)
	if of_id != "" {
		file_text := strings.trim_suffix(of_id, "-0")
		file, ok := strconv.parse_i64_of_base(file_text, 10)
		if !ok {
			return {}, fmt.aprintf("%s: of=%q is a frame's root id such as 12-0", ERR_UNKNOWN_COMPONENT, of_id)
		}

		component, found := lookup(library, file)
		if !found {
			return {}, fmt.aprintf("%s: of=%q is not a frame of this project; ls lists them", ERR_UNKNOWN_COMPONENT, of_id)
		}
		if component_key(component.name) == component_key(tag) {
			return component, ""
		}
	}

	key := component_key(tag)
	files := lib_named(library, key)
	switch len(files) {
	case 0:
		return {}, unknown_component(library, tag)
	case 1:
		component, ok := lookup(library, files[0])
		if !ok {
			return {}, unknown_component(library, tag)
		}

		return component, ""
	}

	options := make([]string, len(files))
	for file, i in files {
		options[i] = fmt.aprintf(`of="%s"`, root_id(file))
	}

	joined_options := strings.join(options, " or ")
	return {}, fmt.aprintf("%s: %d frames are named like <%s>; add %s", ERR_UNKNOWN_COMPONENT, len(files), tag, joined_options)
}

unknown_component :: proc(library: ^Library, tag: string) -> string {
	key := component_key(tag)

	close_tags, all_tags: [dynamic]string
	for name in lib_names(library) {
		candidate_tag := component_tag(name)
		append(&all_tags, candidate_tag)

		other_key := component_key(name)
		keys_overlap := strings.contains(other_key, key) || strings.contains(key, other_key)
		if keys_overlap || edit_distance(key, other_key) <= SUGGESTION_MAX_EDITS {
			append(&close_tags, candidate_tag)
		}
	}

	switch {
	case len(close_tags) > 0:
		return fmt.aprintf(
			"%s <%s>: no frame has that name; did you mean %s? A component is a frame, placed by its name in PascalCase",
			ERR_UNKNOWN_COMPONENT,
			tag,
			strings.join(close_tags[:], ", "),
		)

	case len(all_tags) > 0 && len(all_tags) <= MAX_LISTED_COMPONENTS:
		return fmt.aprintf(
			"%s <%s>: no frame has that name. Components are the project's frames: %s",
			ERR_UNKNOWN_COMPONENT,
			tag,
			strings.join(all_tags[:], ", "),
		)
	}

	return fmt.aprintf(
		"%s <%s>: no frame has that name. Create the component as a frame first, then place it by its name in PascalCase",
		ERR_UNKNOWN_COMPONENT,
		tag,
	)
}

// describe is an instance as get_tree shows it: Button(label: "Saving…").
describe :: proc(instance: ^Instance, library: ^Library) -> string {
	name := strings.concatenate({"missing component ", root_id(instance.component)})
	if component, ok := instance_component(library, instance); ok {
		name = component_tag(component.name)
	}

	parts: [dynamic]string

	for key in sorted_keys(instance.props) {
		value_preview := preview(instance.props[key], 30)
		append(&parts, fmt.aprintf("%s: %q", key, value_preview))
	}

	joined_parts := strings.join(parts[:], ", ")
	return strings.concatenate({name, "(", joined_parts, ")"})
}

// slot_layer finds a slot an instance of component fills, and its box in tree, the component's.
slot_layer :: proc(
	component: Component,
	signature: Signature,
	tree: ^Tree,
	name: string,
) -> (
	^Box,
	string,
) {
	layer, ok := signature.slot_layers[name]
	if !ok {
		return nil, unknown_slot(component.name, signature, name)
	}

	box := new(Box)
	if found, err := tree_find(tree, layer); err == "" {
		if slot_box, is_box := found.node.(^Box); is_box {
			box = slot_box
		}
	}

	return box, ""
}
