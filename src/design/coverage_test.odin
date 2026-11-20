#+test
package design

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

CSS_FIXTURES :: #directory + "/../../tests/css"

// Every CSS property write_html takes must appear in some fixture of tests/css, which the
// renderer's CSS test draws through the app and in Chrome and compares (mise test:css).
@(test)
test_fixtures_cover_css :: proc(t: ^testing.T) {
	supported := make(map[string]bool)
	for p in BOX_PROPS do supported[p] = true
	for p in TEXT_PROPS do supported[p] = true
	for side in SIDES do for part in ([]string{"width", "style", "color"}) do supported[strings.concatenate({"border-", side, "-", part})] = true
	for corner in CORNERS do supported[strings.concatenate({"border-", corner, "-radius"})] = true

	used := make(map[string]bool)
	for group in ([]string{"layout", "paint", "text", "elements"}) {
		files, err := os.read_all_directory_by_path(strings.concatenate({CSS_FIXTURES, "/", group}), context.allocator)
		if err != nil do testing.fail_now(t, fmt.tprintf("reading tests/css/%s: %v", group, err))
		for f in files {
			if !strings.has_suffix(f.name, ".html") do continue
			src, rerr := os.read_entire_file(f.fullpath, context.allocator)
			if rerr != nil do testing.fail_now(t, fmt.tprintf("reading %s: %v", f.fullpath, rerr))
			rest := string(src)
			for {
				i := strings.index(rest, `style="`)
				if i < 0 do break
				rest = rest[i + len(`style="`):]
				end := strings.index_byte(rest, '"')
				if end < 0 do break
				value, _ := strings.replace_all(rest[:end], "&quot;", `"`)
				for decl in expand(parse_style_attr(value)[:], discard_scope()) do used[decl.prop] = true
				rest = rest[end:]
			}
		}
	}

	missing := make([dynamic]string)
	for p in supported do if !used[p] do append(&missing, p)
	slice.sort(missing[:])

	testing.expectf(
		t,
		len(missing) == 0,
		"no fixture in tests/css uses %s: add one for each",
		strings.join(missing[:], ", "),
	)
}
