#+private
package dui

import "base:runtime"
import "core:strings"
import win "core:sys/windows"

// Puts the Fonts folder in front of the default font names sdl_host.odin lists.
@(init)
windows_font_paths :: proc "contextless" () {
	context = runtime.default_context()
	dir := fonts_folder()
	lists := [?][]cstring{default_fonts[:], default_mono_fonts[:], default_fallbacks[:]}
	for list in lists {
		for &name in list do name = font_path(dir, name)
	}
	default_emoji_font = font_path(dir, default_emoji_font)
}

@(private = "file")
fonts_folder :: proc() -> string {
	id := win.FOLDERID_Fonts
	path: win.LPWSTR
	if win.SUCCEEDED(win.SHGetKnownFolderPath(&id, 0, nil, &path)) {
		defer win.CoTaskMemFree(path)
		if dir, err := win.wstring_to_utf8(win.wstring(path), -1, context.allocator); err == nil do return dir
	}
	return `C:\Windows\Fonts`
}

@(private = "file")
font_path :: proc(dir: string, name: cstring) -> cstring {
	return strings.clone_to_cstring(
		strings.concatenate({dir, `\`, string(name)}, context.temp_allocator),
	)
}
