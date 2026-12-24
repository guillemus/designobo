#+build !js
#+private
package dui

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"

@(private = "file")
send :: intrinsics.objc_send

// Opens the Substitutions panel (smart quotes, dashes and text replacements).
system_substitutions_panel :: proc() {
	if windowless do return

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	checker := send(
		^NS.Object,
		(^NS.Object)(objc.objc_lookUpClass("NSSpellChecker")),
		"sharedSpellChecker",
	)
	panel := send(^NS.Object, checker, "substitutionsPanel")
	send(nil, panel, "orderFront:", rawptr(nil))
}
