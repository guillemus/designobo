#+test
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// What the tests share: building documents, finding layers by name, and a library of frames.

// S builds Styles from key, value pairs.
S :: proc(pairs: ..string) -> Styles {
	out := make(Styles)
	for i := 0; i + 1 < len(pairs); i += 2 do out[pairs[i]] = pairs[i + 1]
	return out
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

write_into :: proc(
	t: ^testing.T,
	doc: Document,
	parent_id, src: string,
	lib: ^Library = nil,
	loc := #caller_location,
) -> (
	Document,
	Write_Result,
) {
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
	for w in ws do append(&lines, strings.concatenate({"  ", warning_string(w)}))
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

// must_store is a document as the database keeps it; stored_again is it read back.
must_store :: proc(t: ^testing.T, doc: Document, lib: ^Library = nil, loc := #caller_location) -> string {
	s, err := store_frame(doc, lib)
	ok_or_fail(t, err, loc)
	return fmt.tprintf("%s\nnext %d", s.html, s.next_id)
}

stored_again :: proc(t: ^testing.T, doc: Document, lib: ^Library = nil, loc := #caller_location) -> Document {
	s, err := store_frame(doc, lib)
	ok_or_fail(t, err, loc)
	back, lerr := load_stored(s, lib)
	ok_or_fail(t, lerr, loc)
	return back
}

must_html :: proc(t: ^testing.T, doc: Document, id: string, lib: ^Library = nil, loc := #caller_location) -> string {
	h, err := write_html(doc, id, lib, false)
	ok_or_fail(t, err, loc)
	return h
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

// lib_frame adds a frame made of html to the library.
lib_frame :: proc(
	t: ^testing.T,
	l: ^Test_Lib,
	file: i64,
	name: string,
	root: Styles,
	src: string,
	loc := #caller_location,
) -> Document {
	styles := S("width", "400px", "height", "300px")
	for k, v in root do styles[k] = v

	doc, _, err := new_document(file, name, styles)
	ok_or_fail(t, err, loc)
	doc, _, err = insert_html(doc, Into{parent_id = doc.root.id}, src, &l.lib)
	ok_or_fail(t, err, loc)

	l.frames[file] = Component {
		file = file,
		name = name,
		doc  = doc,
	}

	return doc
}
