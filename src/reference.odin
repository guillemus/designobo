package designobo

import "app:db"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// A reference is the text "Copy reference" copies: designobo:PROJECT:PAGE:FRAME, where any part can
// be left out. FRAME is a frame (412) or a layer (412-5), or several split by commas.

REFERENCE_PREFIX :: "designobo:"

Reference :: struct {
	project, page: i64,
	items:         []string,
}

reference_text :: proc(reference: Reference) -> string {
	builder := strings.builder_make(tick_alloc())
	fmt.sbprintf(&builder, "%s%d:%d", REFERENCE_PREFIX, reference.project, reference.page)
	for item, i in reference.items {
		separator := ","
		if i == 0 do separator = ":"

		strings.write_string(&builder, separator)
		strings.write_string(&builder, item)
	}

	return strings.to_string(builder)
}

reference_parse :: proc(text: string, allocator := context.allocator) -> (Reference, bool) {
	reference: Reference
	trimmed := strings.trim_space(text)
	if !strings.has_prefix(trimmed, REFERENCE_PREFIX) do return reference, false

	parts := strings.split(trimmed[len(REFERENCE_PREFIX):], ":", allocator)
	if len(parts) > 3 do return reference, false

	for part, i in parts {
		if part == "" do continue

		if i == 2 {
			reference.items = strings.split(part, ",", allocator)
			for item in reference.items {
				if _, ok := reference_item_frame(item); !ok do return {}, false
			}
			continue
		}

		id, ok := strconv.parse_i64_of_base(part, 10)
		if !ok do return {}, false

		if i == 0 {
			reference.project = id
		} else {
			reference.page = id
		}
	}

	names_something := reference.project != 0 || reference.page != 0 || len(reference.items) > 0
	return reference, names_something
}

// reference_item_frame is the frame a reference's item is, or is a layer of.
reference_item_frame :: proc(item: string) -> (i64, bool) {
	for letter in item {
		switch letter {
		case '0' ..= '9', '-', '/':
		case:
			return 0, false
		}
	}

	head, _, _ := strings.partition(item, "-")
	return strconv.parse_i64_of_base(head, 10)
}

reference_is_layer :: proc(item: string) -> bool {
	return strings.contains_rune(item, '-')
}

// reference_resolve fills in the project and page a reference leaves out, and says what's wrong if
// it isn't in the project it names, as when it was copied from another database. A frame's page is
// the one it's on now: it may have moved since the reference was copied.
reference_resolve :: proc(reference: ^Reference) -> string {
	for item, i in reference.items {
		frame, _ := reference_item_frame(item)
		project, page, err := db.frame_place(frame)
		if err != nil do return cli_missing(err, "no frame %d (ls PROJECT lists them)", frame)

		if reference.project == 0 do reference.project = project
		if project != reference.project {
			return fmt.aprintf(
				"frame %d is in project %d, not %d: the reference may be from another database",
				frame,
				project,
				reference.project,
			)
		}

		if i == 0 do reference.page = page
	}

	if len(reference.items) > 0 || reference.page == 0 do return ""

	project, err := cli_page_project(reference.page)
	if err != "" do return err

	if reference.project == 0 do reference.project = project
	if project != reference.project {
		return fmt.aprintf(
			"page %d is in project %d, not %d: the reference may be from another database",
			reference.page,
			project,
			reference.project,
		)
	}

	return ""
}

// cli_reference is `designobo REFERENCE`: a project's pages, a page's frames or a frame's layers.
cli_reference :: proc(reference: Reference) -> string {
	reference := reference
	if err := reference_resolve(&reference); err != "" do return err

	if len(reference.items) == 0 {
		if reference.page == 0 do return cli_project_view(reference.project)

		return cli_ls(reference.project, reference.page)
	}

	for item in reference.items {
		frame_id, _ := reference_item_frame(item)
		designs, frame, err := designs_of_frame(frame_id)
		if err != "" do return err

		args: Cli_Args
		if reference_is_layer(item) do args.flags["node"] = item
		if err = cli_frame_cmd("tree", designs, frame, args); err != "" do return err
	}

	return ""
}

@(private = "file")
Reference_Want :: enum {
	None,
	Project,
	Page,
	Items,
}

@(private = "file", rodata)
REFERENCE_FLAGS := [?]string {
	"right-of",
	"left-of",
	"below",
	"above",
	"in",
	"add",
	"remove",
	"only",
	"root",
	"from",
	"to",
	"node",
	"into",
	"before",
	"after",
	"replace",
	"frame",
}

// cli_take_references puts ids in place of the references among a command's arguments. What each
// argument takes comes from the command's usage in CLI_CMDS.
cli_take_references :: proc(command: string, args: ^Cli_Args) -> string {
	page_text, on_page := args.flags["page"]
	if on_page {
		page_id, err := reference_ids(page_text, .Page)
		if err != "" do return err

		args.flags["page"] = page_id
	}

	for flag in REFERENCE_FLAGS {
		value := args.flags[flag] or_continue
		ids, err := reference_ids(value, .Items)
		if err != "" do return err

		args.flags[flag] = ids
	}

	listed, is_listed := cli_cmd(command)
	if !is_listed || len(args.positional) == 0 do return ""

	takes_page_instead := strings.contains(listed.args, "| -page PAGE")
	if takes_page_instead {
		// With -page, the words are the text.
		if on_page do return ""

		// designobo describe designobo:7:28 TEXT is about the page, not its project.
		reference, is_reference := reference_parse(args.positional[0])
		if is_reference && (reference.page != 0 || len(reference.items) > 0) {
			page_id, err := reference_ids(args.positional[0], .Page)
			if err != "" do return err

			args.flags["page"] = page_id
			ordered_remove(&args.positional, 0)
			return ""
		}
	}

	// designobo open designobo:7:28 opens the page too, and designobo:7:28:412 the frame.
	if command == "open" && len(args.positional) == 1 {
		reference, is_reference := reference_parse(args.positional[0])
		names_page := reference.page != 0
		if is_reference && len(reference.items) > 0 {
			ids, err := reference_ids(args.positional[0], .Items)
			if err != "" do return err

			args.flags["frame"] = ids
			clear(&args.positional)
			return ""
		} else if is_reference && names_page {
			append(&args.positional, args.positional[0])
		}
	}

	wants := make([dynamic]Reference_Want)
	last_repeats := false
	for word in strings.fields(listed.args) {
		if word == "|" || strings.has_prefix(word, "[-") do break

		append(&wants, reference_want(word))
		last_repeats = strings.contains(word, "...")
	}

	for word, i in args.positional {
		want := Reference_Want.None
		if i < len(wants) {
			want = wants[i]
		} else if last_repeats {
			want = wants[len(wants) - 1]
		}

		ids, err := reference_ids(word, want)
		if err != "" do return err
		if ids == word do continue

		args.positional[i] = ids
		if i > 0 || !reference_is_layer(ids) do continue

		// These take the frame, and the layer on its own.
		frame, _, _ := strings.partition(ids, "-")
		switch command {
		case "tree", "html":
			if strings.contains_rune(ids, ',') do continue
			if "node" not_in args.flags do args.flags["node"] = ids
			args.positional[i] = frame
		case "styles", "text", "rename":
			args.positional[i] = frame
		}
	}

	return ""
}

@(private = "file")
reference_want :: proc(usage_word: string) -> Reference_Want {
	word := strings.trim(usage_word, "[]")
	if word == "PROJECT" do return .Project
	if word == "PAGE" do return .Page

	name := word
	if end := strings.index_any(word, "[,-"); end >= 0 {
		name = word[:end]
	}
	if slice.contains([]string{"FRAME", "ID", "FROM", "TO", "NOTE", "SECTION"}, name) {
		return .Items
	}

	return .None
}

// reference_ids is text with the ids its references name in their place; other text stays as it is.
@(private = "file")
reference_ids :: proc(text: string, want: Reference_Want) -> (string, string) {
	if want == .None || !strings.contains(text, REFERENCE_PREFIX) do return text, ""

	if want == .Items {
		ids := make([dynamic]string)
		for part in strings.split(text, ",") {
			reference, ok := reference_parse(part)
			if !ok {
				append(&ids, part)
				continue
			}
			if len(reference.items) == 0 {
				return "", fmt.aprintf("%s names no frame (designobo:PROJECT:PAGE:FRAME)", part)
			}

			if err := reference_resolve(&reference); err != "" do return "", err

			append(&ids, ..reference.items)
		}

		return strings.join(ids[:], ","), ""
	}

	reference, ok := reference_parse(text)
	if !ok do return text, ""

	if err := reference_resolve(&reference); err != "" do return "", err

	if want == .Project do return fmt.aprintf("%d", reference.project), ""

	if reference.page == 0 {
		return "", fmt.aprintf("%s names no page (designobo:PROJECT:PAGE)", text)
	}

	return fmt.aprintf("%d", reference.page), ""
}
