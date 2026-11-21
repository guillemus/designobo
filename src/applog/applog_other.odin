#+build !darwin
package applog

import "core:fmt"
import "core:os"

@(private)
platform_path :: proc() -> string {
	if state_home := os.get_env("XDG_STATE_HOME", context.temp_allocator); state_home != "" {
		return fmt.tprintf("%s/designobo/designobo.log", state_home)
	}

	home := os.get_env("HOME", context.temp_allocator)
	return fmt.tprintf("%s/.local/state/designobo/designobo.log", home)
}
