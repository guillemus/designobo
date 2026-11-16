#+test
#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// What the tests share: building documents, finding layers by name, and a library of frames.

// S builds Styles from key, value pairs: strings, numbers, nil, or a []int list.
S :: proc(pairs: ..any) -> Styles {
	return styles_of(pairs)
}

styles_of :: proc(pairs: []any) -> Styles {
	out := make(Styles)
	for i := 0; i + 1 < len(pairs); i += 2 {
		out[strings.clone(pairs[i].(string))] = to_json(pairs[i + 1])
	}
	return out
}

to_json :: proc(v: any) -> Json {
	switch x in v {
	case string:
		return x
	case int:
		return Json_Number{fmt.aprintf("%d", x), f64(x)}
	case f64:
		return Json_Number{format_float(x), x}
	case []int:
		arr := new(Json_Array)
		for n in x do append(&arr.items, to_json(n))
		return arr
	case nil:
		return Json_Null{}
	}
	return Json_Null{}
}

has_err :: proc(err, sentinel: string) -> bool {
	return strings.contains(err, sentinel)
}

ok_or_fail :: proc(t: ^testing.T, err: string, loc := #caller_location) {
	if err != "" do testing.fail_now(t, err, loc)
}

new_doc :: proc(t: ^testing.T) -> Document {
	doc, _, err := new_document(5, "Test", S("width", "800px", "height", "600px"))
	ok_or_fail(t, err)
	return doc
}

write_into :: proc(t: ^testing.T, doc: Document, parent_id, src: string, lib: ^Library = nil, loc := #caller_location) -> (Document, Write_Result) {
	out, res, err := insert_html(doc, Into{parent_id = parent_id}, src, lib)
	ok_or_fail(t, err, loc)
	return out, res
}

node_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> Node {
	if doc.root == nil do testing.fail_now(t, "no root", loc)
	for v in all_nodes(doc.root) do if base_of(v.node).name == name do return v.node
	testing.fail_now(t, fmt.tprintf("no node named %q", name), loc)
}

text_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> ^Text {
	text, ok := node_named(t, doc, name, loc).(^Text)
	if !ok do testing.fail_now(t, fmt.tprintf("%q is not a text", name), loc)
	return text
}

box_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> ^Box {
	box, ok := node_named(t, doc, name, loc).(^Box)
	if !ok do testing.fail_now(t, fmt.tprintf("%q is not a box", name), loc)
	return box
}

id_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> string {
	return base_of(node_named(t, doc, name, loc)).id
}

text_with :: proc(t: ^testing.T, doc: Document, content: string, loc := #caller_location) -> ^Text {
	found: ^Text
	for v in all_nodes(doc.root) {
		if text, ok := v.node.(^Text); ok && strings.contains(text.text, content) do found = text
	}
	if found == nil do testing.fail_now(t, fmt.tprintf("no text %q", content), loc)
	return found
}

warning_lines :: proc(ws: []Warning) -> string {
	lines := make([dynamic]string)
	for w in ws do append(&lines, concat("  ", warning_string(w)))
	return strings.join(lines[:], "\n")
}

expect_warnings :: proc(t: ^testing.T, got: []Warning, want: []string, loc := #caller_location) {
	if len(got) != len(want) {
		testing.expectf(t, false, "got %d warnings, want %d:\n%s", len(got), len(want), warning_lines(got), loc = loc)
		return
	}
	for w, i in want {
		s := warning_string(got[i])
		testing.expectf(t, strings.contains(s, w), "warning %d is %q, want it to contain %q", i, s, w, loc = loc)
	}
}

must_html :: proc(t: ^testing.T, doc: Document, id: string, lib: ^Library = nil, loc := #caller_location) -> string {
	h, err := get_html(doc, id, lib)
	ok_or_fail(t, err, loc)
	return h
}

must_encode :: proc(t: ^testing.T, doc: Document, loc := #caller_location) -> string {
	s, err := encode(doc)
	ok_or_fail(t, err, loc)
	return s
}

must_decode :: proc(t: ^testing.T, s: string, loc := #caller_location) -> Document {
	doc, err := decode(s)
	ok_or_fail(t, err, loc)
	return doc
}

// An edit made in a state: styles on layers, then replacements, in order.
Edit_Op :: struct {
	id:      string,
	styles:  Styles,
	replace: string,
}

Edit_Ops :: struct {
	ops: []Edit_Op,
	lib: ^Library,
}

run_ops :: proc(doc: Document, data: rawptr) -> (Document, string) {
	e := (^Edit_Ops)(data)
	doc := doc
	for op in e.ops {
		err: string
		id := op.id == "" ? doc.root.id : op.id
		if op.replace != "" {
			doc, _, err = replace_html(doc, id, op.replace, e.lib)
		} else {
			doc, _, err = update_styles(doc, {id}, op.styles, true)
		}
		if err != "" do return doc, err
	}
	return doc, ""
}

edit_in_state :: proc(t: ^testing.T, doc: Document, state: string, lib: ^Library, ops: ..Edit_Op) -> Document {
	e := Edit_Ops{ops, lib}
	out, err := edit_state(doc, state, &e, run_ops)
	ok_or_fail(t, err)
	return out
}

// Test_Lib is a project's frames as components, by file id.
Test_Lib :: struct {
	using lib: Library,
	frames:    map[i64]Component,
}

new_lib :: proc() -> ^Test_Lib {
	l := new(Test_Lib)
	l.data = l
	l.component = proc(data: rawptr, file: i64) -> (Component, bool) {
		c, ok := (^Test_Lib)(data).frames[file]
		return c, ok
	}
	l.named = proc(data: rawptr, key: string) -> []i64 {
		files := make([dynamic]i64)
		for file, c in (^Test_Lib)(data).frames do if component_key(c.name) == key do append(&files, file)
		slice.sort(files[:])
		return files[:]
	}
	l.names = proc(data: rawptr) -> []string {
		names := make([dynamic]string)
		for _, c in (^Test_Lib)(data).frames do append(&names, c.name)
		return names[:]
	}
	return l
}

State_Styles :: map[string]map[string]Styles

// lib_frame adds a frame made of html to the library, its states styling layers by name.
lib_frame :: proc(t: ^testing.T, l: ^Test_Lib, file: i64, name: string, root: Styles, src: string, states: State_Styles = nil, loc := #caller_location) -> Document {
	styles := S("width", "400px", "height", "300px")
	for k, v in root do styles[k] = v
	doc, _, err := new_document(file, name, styles)
	ok_or_fail(t, err, loc)
	doc, _, err = insert_html(doc, Into{parent_id = doc.root.id}, src, &l.lib)
	ok_or_fail(t, err, loc)
	for state in sorted_keys(states) {
		layers := states[state]
		for layer in sorted_keys(layers) {
			doc = edit_in_state(t, doc, state, &l.lib, Edit_Op{id = id_named(t, doc, layer, loc), styles = layers[layer]})
		}
	}
	l.frames[file] = Component{file = file, name = name, doc = doc}
	return doc
}

// json_indent is Go's json.Indent with a two space indent.
json_indent :: proc(s: string) -> string {
	b := strings.builder_make()
	depth := 0
	in_string := false
	newline :: proc(b: ^strings.Builder, depth: int) {
		strings.write_byte(b, '\n')
		for _ in 0 ..< depth do strings.write_string(b, "  ")
	}
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if in_string {
			strings.write_byte(&b, c)
			if c == '\\' {
				i += 1
				strings.write_byte(&b, s[i])
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		switch c {
		case '"':
			in_string = true
			strings.write_byte(&b, c)
		case '{', '[':
			strings.write_byte(&b, c)
			if i + 1 < len(s) && (s[i + 1] == '}' || s[i + 1] == ']') {
				strings.write_byte(&b, s[i + 1])
				i += 1
				continue
			}
			depth += 1
			newline(&b, depth)
		case '}', ']':
			depth -= 1
			newline(&b, depth)
			strings.write_byte(&b, c)
		case ',':
			strings.write_byte(&b, c)
			newline(&b, depth)
		case ':':
			strings.write_string(&b, ": ")
		case:
			strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}
