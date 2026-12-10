#+test
package design

import "core:strings"
import "core:testing"

// Form controls export as their elements with their state, without the defaults they were
// given, and reimport to the same HTML.
@(test)
test_controls_export_as_elements :: proc(t: ^testing.T) {
	src := `<div data-name="form" style="display: flex; flex-direction: column">
	  <input data-name="mail" type="email" value="a@b.c" placeholder="Email" style="padding: 8px">
	  <input data-name="agree" type="checkbox" checked>
	  <select data-name="pick"><option>One</option><option selected>Two</option></select>
	  <textarea data-name="note" rows="4">Hi</textarea>
	  <button data-name="go" style="background: #2563eb">Go</button>
	</div>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	form := base_of(node_named(t, doc, "form")).id
	out := must_html(t, doc, form)
	for want in ([]string{`<input`, `type="email"`, `value="a@b.c"`, `placeholder="Email"`, `type="checkbox" checked`, `<select`, `<option selected>Two</option>`, `<textarea`, `rows="4"`, `<button`}) {
		testing.expectf(t, strings.contains(out, want), "export lost %s:\n%s", want, out)
	}
	for unwanted in ([]string{`#efefef`, `#a8a8a8`, `#767676`, `padding: 2px`, `<div data-name="size"`}) {
		testing.expectf(
			t,
			!strings.contains(out, unwanted),
			"export kept a default %s:\n%s",
			unwanted,
			out,
		)
	}

	again, again_result := write_into(t, new_doc(t), "5-0", out)
	expect_warnings(t, again_result.warnings[:], {})
	testing.expect_value(t, must_html(t, again, form), out)
}
