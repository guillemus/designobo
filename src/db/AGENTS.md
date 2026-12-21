## db

All SQL lives here; the app calls typed procs. They run it with dsql (`libs/dsql`) on `conn`, this
thread's connection. Queries: one file per area, SQL as a local constant, uppercase keywords, one
clause per line, explicit columns, read into a typed struct whose fields match the column names
(`AS` where they don't). Name procs noun first, after the table they touch: `frame_delete`,
`project_set_theme`, `arrow_delete_by_frame`.

## Errors

Every proc that touches the database returns `Error` (dsql's) last, never a bool or a default in
its place: an enum with `None` as zero, so `or_return` works. A get with no row is `.No_Rows`; a
list with none is empty; prefs, rules and descriptions are `""` with no error. SQL the file
rejects is `.SQL`; a row that doesn't fit its struct is `.Scan`, as is NULL in a field that isn't
a `Maybe`, so `coalesce` nullable columns. Wrong arguments panic. `open` returns `Open_Error`,
which adds `.Too_New` for a database from a newer build. dsql logs every error from `.SQL` on with
the SQL and caller; `error_message()` is SQLite's message for the last one (not for `.Scan`).
Keep `Error` out of unions, or make the union `#shared_nil`: otherwise a passed-up `None` reads as
an error. Anything SQLite does goes through dsql: when it lacks a call, add it there
(`~/projects/dsql`), not here. Tests are in `errors_test.odin`.

## Schema

`schema.sql` is the current schema, only `CREATE TABLE`/`CREATE INDEX`. New databases are made
from it. `schema.odin` has a `*_Row` struct per table, column for column, a `Maybe` for each
nullable column; `schema_test.odin` fails when they drift apart, so change both together.

- When the schema changes, update the Database schema page of the Designobo project in Main in the
  same piece of work. It must always match `schema.sql`.
- No triggers or `ON DELETE CASCADE`. Delete children explicitly, before the parent; a new child
  table means updating its parent's `*_delete` proc.
- Keep foreign keys, `UNIQUE`, `NOT NULL`, primary keys.
- Transactions only when atomicity is needed.

## Images

A frame names an image as `image:<sha>` in its HTML; `frame_images` lists those uses, and only
`frame_write` adds them. Deleting a frame lets its images go, and `commit` deletes the ones no
frame uses, so nothing deleted stays in the file. New images wait in `loose_images`, a temp
table, until a frame names them; in the app it also keeps what undo and paste may put back.
`images_test.odin` fills every table and deletes everything: a new table fails it until its
deletes are covered.

## Migrations

To change the schema, edit `schema.sql` and append a step to `migrations` in `migrate.odin`.
Never edit a shipped step. `user_version` counts steps run. Each step is one transaction, with
foreign keys off and checked before commit. Newer databases are refused. `mise test` checks
that `testdata/schema_v0.sql` plus all steps equals `schema.sql`. A new `NOT NULL` column needs a
`DEFAULT` (in the step and in `schema.sql`); other changes SQLite can't `ALTER` rebuild the table
like step 1.

## Revisions and views

`frames.rev` comes from the database-wide `counters` row `rev`, so a reused frame id never gets an
old rev. `frame_write` bumps it when HTML, name, next id, kind or parent change.

`frame_views` caches each frame's drawn scene with the revs it was drawn from; it's used only
while they all match, else redrawn. Its root node holds the frame's box, so `view_get_head`
places a frame without loading the rest. It lives in its own file, `<database>.views`, so a
background thread can write it without taking the database's write lock or changing its
`data_version`, which is how the app notices writes from the CLI. Rows of deleted frames go the
first time a thread writes views.
