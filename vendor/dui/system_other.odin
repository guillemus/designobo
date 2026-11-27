#+build !darwin
#+build !js
package dui

system_prefers_reduced_motion :: proc() -> bool {
	return false
}
