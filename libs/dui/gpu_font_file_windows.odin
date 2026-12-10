#+private
package dui

import win "core:sys/windows"

@(private)
font_file_read :: proc(path: cstring) -> (data: []u8, mapped: bool) {
	file := win.CreateFileW(
		win.utf8_to_wstring(string(path)),
		win.GENERIC_READ,
		win.FILE_SHARE_READ,
		nil,
		win.OPEN_EXISTING,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if file == win.INVALID_HANDLE_VALUE do return nil, false
	defer win.CloseHandle(file)

	size: win.LARGE_INTEGER
	if !win.GetFileSizeEx(file, &size) || size <= 0 do return nil, false

	// The view keeps the file mapped once both handles are closed.
	mapping := win.CreateFileMappingW(file, nil, win.PAGE_READONLY, 0, 0, nil)
	if mapping == nil do return nil, false
	defer win.CloseHandle(mapping)

	address := win.MapViewOfFile(mapping, win.FILE_MAP_READ, 0, 0, 0)
	if address == nil do return nil, false

	return ([^]u8)(address)[:int(size)], true
}

@(private)
font_file_free :: proc(data: []u8, mapped: bool) {
	if mapped && len(data) > 0 {
		win.UnmapViewOfFile(raw_data(data))
	} else {
		delete(data)
	}
}
