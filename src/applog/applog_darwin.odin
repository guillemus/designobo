package applog

import "core:fmt"
import "core:os"

@(private)
platform_path :: proc() -> string {
	home := os.get_env("HOME", context.temp_allocator)
	return fmt.tprintf("%s/Library/Logs/Designobo/designobo.log", home)
}
