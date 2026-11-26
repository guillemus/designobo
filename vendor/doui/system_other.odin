#+build !darwin
#+build !js
package doui

system_prefers_reduced_motion :: proc() -> bool {
	return false
}
