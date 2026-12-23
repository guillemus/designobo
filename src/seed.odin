package designobo

import "app:db"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"

// Fills the database with the test designs in tests/fixtures: seed.sql, ten projects exported
// from the web app's dev database as the database stores them, and the images they show, in
// images/ named by their SHA-256.

FIXTURES :: "tests/fixtures"

seed :: proc() -> bool {
	fixtures_dir := FIXTURES

	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	sql_path := fmt.tprintf("%s/seed.sql", fixtures_dir)
	sql, err := os.read_entire_file(sql_path, context.allocator)
	if err != nil {
		fmt.eprintfln("designobo: no fixtures in %s", fixtures_dir)
		return false
	}

	if db_err := db.begin(); db_err != nil {
		fmt.eprintfln("designobo: %s", cli_db_error(db_err))
		return false
	}

	images_dir := fmt.tprintf("%s/images", fixtures_dir)
	images, _ := os.read_all_directory_by_path(images_dir, context.allocator)
	for image_file in images {
		bytes := os.read_entire_file(image_file.fullpath, context.allocator) or_continue
		if db_err := db.image_hold(image_file.name, bytes); db_err != nil do return seed_abort(db_err)
	}

	if db_err := db.exec_script(string(sql)); db_err != nil do return seed_abort(db_err)
	if db_err := db.images_index(); db_err != nil do return seed_abort(db_err)
	if db_err := db.links_index(); db_err != nil do return seed_abort(db_err)
	if db_err := db.pref_set("onboarded", "1"); db_err != nil do return seed_abort(db_err)
	if db_err := db.commit(); db_err != nil do return seed_abort(db_err)

	project_count := strings.count(string(sql), "INSERT INTO projects")
	fmt.printfln(
		"designobo: seeded %d projects with %d images from %s",
		project_count,
		len(images),
		fixtures_dir,
	)

	return true
}

seed_abort :: proc(err: db.Error) -> bool {
	message := cli_db_error(err)
	db.rollback()
	fmt.eprintfln("designobo: %s", message)
	return false
}
