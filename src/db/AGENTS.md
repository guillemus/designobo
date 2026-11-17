## db

All SQL lives in this package. The rest of the app calls typed procs (`db.list_pages`,
`db.write_frame`) and never sees a statement; `prepare`, `exec` and the `col_*` readers are private
to the package.

`schema.sql` is the schema, applied with `CREATE TABLE IF NOT EXISTS` on open. There are no
migrations: a change to an existing table is made by hand on the libraries that need it.

When adding or changing tables:
- no triggers, no defaults, no `ON DELETE CASCADE`: set every value in the command that writes the
  row, and delete dependent rows explicitly in the owning command (`delete_frame` deletes its
  `frame_views` row first);
- keep foreign keys, `UNIQUE`, `NOT NULL` and primary keys for structural integrity;
- use a transaction only when the use case needs atomicity.

## Queries

One file per area. Each proc keeps its SQL as a local constant, uppercase keywords, one clause per
line, explicit columns, and reads the row into a typed struct:

```odin
list_pages :: proc(project: i64, allocator := context.allocator) -> [dynamic]Page {
	query :: `
		SELECT id, name, coalesce(cam_x, 0), coalesce(cam_y, 0), coalesce(zoom, 0)
		FROM pages
		WHERE project = ?
		ORDER BY position, id`
	...
}
```

## Revisions and views

`frames.rev` comes from the `counters` row `rev`, one counter for the whole library, so a frame
that reuses a deleted frame's id never gets a rev seen before. `write_frame` takes a new rev when
the frame's HTML, name, next id or states may have changed; moving a frame keeps it.

`frame_views` holds each frame's renderer scene as last drawn (`render/view.odin`) with the revs
of every frame it was drawn from. The app uses a view only while all of them still match, and
otherwise draws from the HTML and replaces it, so nothing has to keep views in sync.

A view's root node holds the box it was laid out at, so the app places a frame from the first
bytes of its view (`get_view_head`) and loads the rest only when the frame is seen.
