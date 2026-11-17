package designobo

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "db"

// Fills the library with the test designs in tests/fixtures: library.sql, ten projects exported
// from the web app's dev database as the library stores them, and the images they show, in
// images/ named by their SHA-256.

fixtures_dir :: proc() -> string {
	if d := os.get_env("DESIGNOBO_FIXTURES", context.temp_allocator); d != "" do return d
	return "tests/fixtures"
}

seed :: proc() -> bool {
	dir := fixtures_dir()
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	sql, err := os.read_entire_file(fmt.tprintf("%s/library.sql", dir), context.allocator)
	if err != nil {
		fmt.eprintfln("designobo: no fixtures in %s", dir)
		return false
	}

	db.begin()
	images, _ := os.read_all_directory_by_path(fmt.tprintf("%s/images", dir), context.allocator)
	for f in images {
		bytes, rerr := os.read_entire_file(f.fullpath, context.allocator)
		if rerr == nil do db.put_image(f.name, bytes)
	}

	db.seed(string(sql))
	db.commit()

	fmt.printfln(
		"designobo: seeded %d projects with %d images from %s",
		strings.count(string(sql), "INSERT INTO projects"),
		len(images),
		dir,
	)

	return true
}
