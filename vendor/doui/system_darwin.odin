#+build !js
package doui

import AK "vendor:darwin/AppKit"

system_prefers_reduced_motion :: proc() -> bool {
	workspace := AK.Workspace.sharedWorkspace()
	if workspace == nil {
		return false
	}
	return workspace->accessibilityDisplayShouldReduceMotion()
}
