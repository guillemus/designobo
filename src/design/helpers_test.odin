#+test
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// What the tests share: building documents, finding layers by name, and a library of frames.

// styles_of builds Styles from key, value pairs.
styles_of :: proc(pairs: ..string) -> Styles {
	out := make(Styles)
	for i := 0; i + 1 < len(pairs); i += 2 {
		out[pairs[i]] = pairs[i + 1]
	}

	return out
}

has_err :: proc(err, sentinel: string) -> bool {
	return strings.contains(err, sentinel)
}

ok_or_fail :: proc(t: ^testing.T, err: string, loc := #caller_location) {
	if err != "" {
		testing.fail_now(t, err, loc)
	}
}

new_doc :: proc(t: ^testing.T) -> Document {
	styles := styles_of("width", "800px", "height", "600px")
	doc, _, err := new_document(5, "Test", styles)
	ok_or_fail(t, err)
	return doc
}

write_into :: proc(
	t: ^testing.T,
	doc: Document,
	parent_id, src: string,
	library: ^Library = nil,
	loc := #caller_location,
) -> (
	Document,
	Write_Result,
) {
	into := Into {
		parent_id = parent_id,
	}
	out, result, err := insert_html(doc, into, src, library)
	ok_or_fail(t, err, loc)
	return out, result
}

node_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> Node {
	if doc.root == nil {
		testing.fail_now(t, "no root", loc)
	}

	for visited in all_nodes(doc.root) {
		if base_of(visited.node).name == name {
			return visited.node
		}
	}

	testing.fail_now(t, fmt.tprintf("no node named %q", name), loc)
}

text_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> ^Text {
	node := node_named(t, doc, name, loc)
	text, ok := node.(^Text)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%q is not a text", name), loc)
	}

	return text
}

box_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> ^Box {
	node := node_named(t, doc, name, loc)
	box, ok := node.(^Box)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%q is not a box", name), loc)
	}

	return box
}

id_named :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> string {
	node := node_named(t, doc, name, loc)
	return base_of(node).id
}

text_with :: proc(
	t: ^testing.T,
	doc: Document,
	content: string,
	loc := #caller_location,
) -> ^Text {
	found: ^Text

	for visited in all_nodes(doc.root) {
		text, ok := visited.node.(^Text)
		if ok && strings.contains(text.text, content) {
			found = text
		}
	}

	if found == nil {
		testing.fail_now(t, fmt.tprintf("no text %q", content), loc)
	}

	return found
}

warning_lines :: proc(warnings: []Warning) -> string {
	lines := make([dynamic]string)
	for warning in warnings {
		append(&lines, strings.concatenate({"  ", warning_string(warning)}))
	}

	return strings.join(lines[:], "\n")
}

expect_warnings :: proc(t: ^testing.T, got: []Warning, want: []string, loc := #caller_location) {
	if len(got) != len(want) {
		testing.expectf(
			t,
			false,
			"got %d warnings, want %d:\n%s",
			len(got),
			len(want),
			warning_lines(got),
			loc = loc,
		)
		return
	}

	for wanted, i in want {
		got_string := warning_string(got[i])
		testing.expectf(
			t,
			strings.contains(got_string, wanted),
			"warning %d is %q, want it to contain %q",
			i,
			got_string,
			wanted,
			loc = loc,
		)
	}
}

// must_store is a document as the database keeps it; stored_again is it read back.
must_store :: proc(
	t: ^testing.T,
	doc: Document,
	library: ^Library = nil,
	loc := #caller_location,
) -> string {
	stored, err := store_frame(doc, library)
	ok_or_fail(t, err, loc)
	return fmt.tprintf("%s\nnext %d", stored.html, stored.next_id)
}

stored_again :: proc(
	t: ^testing.T,
	doc: Document,
	library: ^Library = nil,
	loc := #caller_location,
) -> Document {
	stored, err := store_frame(doc, library)
	ok_or_fail(t, err, loc)

	loaded, load_err := load_stored(stored, library)
	ok_or_fail(t, load_err, loc)
	return loaded
}

must_html :: proc(
	t: ^testing.T,
	doc: Document,
	id: string,
	library: ^Library = nil,
	loc := #caller_location,
) -> string {
	html, err := write_html(doc, id, library, false)
	ok_or_fail(t, err, loc)
	return html
}

// Test_Lib is a project's frames as components, by file id.
Test_Lib :: struct {
	using lib: Library,
	frames:    map[i64]Component,
}

new_lib :: proc() -> ^Test_Lib {
	library := new(Test_Lib)
	library.data = library

	library.component = proc(data: rawptr, file: i64) -> (Component, bool) {
		test_library := (^Test_Lib)(data)
		component, ok := test_library.frames[file]
		return component, ok
	}

	library.named = proc(data: rawptr, key: string) -> []i64 {
		test_library := (^Test_Lib)(data)
		files := make([dynamic]i64)
		for file, component in test_library.frames {
			if component_key(component.name) == key {
				append(&files, file)
			}
		}

		slice.sort(files[:])
		return files[:]
	}

	library.names = proc(data: rawptr) -> []string {
		test_library := (^Test_Lib)(data)
		names := make([dynamic]string)
		for _, component in test_library.frames {
			append(&names, component.name)
		}

		return names[:]
	}

	return library
}

// lib_frame adds a frame made of html to the library.
lib_frame :: proc(
	t: ^testing.T,
	library: ^Test_Lib,
	file: i64,
	name: string,
	root: Styles,
	src: string,
	loc := #caller_location,
) -> Document {
	styles := styles_of("width", "400px", "height", "300px")
	for key, value in root {
		styles[key] = value
	}

	doc, _, err := new_document(file, name, styles)
	ok_or_fail(t, err, loc)

	into := Into {
		parent_id = doc.root.id,
	}
	doc, _, err = insert_html(doc, into, src, &library.lib)
	ok_or_fail(t, err, loc)

	library.frames[file] = Component {
		file = file,
		name = name,
		doc  = doc,
	}

	return doc
}
