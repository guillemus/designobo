#+test
package design

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

CSS_FIXTURES :: #directory + "/../../tests/css"

// Every CSS property write_html takes must appear in some fixture of tests/css, which the
// renderer's CSS test draws through the app and in Chrome and compares (mise test:css). It says
// nothing of component instances: tests/instances has a case for each property on one.
@(test)
test_fixtures_cover_css :: proc(t: ^testing.T) {
	supported := make(map[string]bool)
	for prop in BOX_PROPS {
		supported[prop] = true
	}
	for prop in TEXT_PROPS {
		supported[prop] = true
	}
	for side in SIDES {
		for part in ([]string{"width", "style", "color"}) {
			border_longhand := strings.concatenate({"border-", side, "-", part})
			supported[border_longhand] = true
		}
	}
	for corner in CORNERS {
		radius_longhand := strings.concatenate({"border-", corner, "-radius"})
		supported[radius_longhand] = true
	}

	used := make(map[string]bool)
	for group in ([]string{"layout", "paint", "effects", "text", "elements"}) {
		group_dir := strings.concatenate({CSS_FIXTURES, "/", group})
		files, err := os.read_all_directory_by_path(group_dir, context.allocator)
		if err != nil {
			testing.fail_now(t, fmt.tprintf("reading tests/css/%s: %v", group, err))
		}

		for file in files {
			if !strings.has_suffix(file.name, ".html") do continue

			html, read_err := os.read_entire_file(file.fullpath, context.allocator)
			if read_err != nil {
				testing.fail_now(t, fmt.tprintf("reading %s: %v", file.fullpath, read_err))
			}

			rest := string(html)
			for {
				style_start := strings.index(rest, `style="`)
				if style_start < 0 do break

				rest = rest[style_start + len(`style="`):]
				style_end := strings.index_byte(rest, '"')
				if style_end < 0 do break

				value, _ := strings.replace_all(rest[:style_end], "&quot;", `"`)
				style_decls := parse_style_attr(value)
				for decl in expand(style_decls[:], discard_scope()) {
					used[decl.prop] = true
				}

				rest = rest[style_end:]
			}
		}
	}

	missing := make([dynamic]string)
	for prop in supported {
		if !used[prop] do append(&missing, prop)
	}
	slice.sort(missing[:])

	testing.expectf(
		t,
		len(missing) == 0,
		"no fixture in tests/css uses %s: add one for each",
		strings.join(missing[:], ", "),
	)
}
