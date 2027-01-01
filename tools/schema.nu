#!/usr/bin/env nu
# The map of the database, drawn from db/schema.sql: a card per table, arrows for the links.
#   tools/schema.nu                       bring the page up to date
#       --project NAME --page NAME        where it goes: Database schema in Designobo
#       --db FILE                         in another database than the installed app's
#   tools/schema.nu check                 only see that the tables below match schema.sql
# SQLite reads the schema; here is only what SQL can't say. Frames keep their ids between runs.
use lib.nu [repo use-cli cli find-page]

const about = "The database, drawn by tools/schema.nu from db/schema.sql: cards for tables, arrows for links."
const rules = "Made by `mise run schema`, which puts back anything changed by hand. Tables and columns come from db/schema.sql; places, notes and links only the code knows from tools/schema.nu.
It shows what is on main, never planned tables; those go on their feature's page.
A solid arrow is a foreign key, a dashed one a link only the code knows. Its label is the column's exact name."

# Where each table's card goes, in px, and what it says under its columns.
const places = [
    [table x y area note];

    [theme_vars 0 0 THEMES "A theme's CSS variables."]
    [themes 700 0 THEMES "Shared by projects. Deleting one unsets projects.theme."]
    [theme_favorites 1600 0 THEMES "Starred themes, in dragged order."]

    [favorites 0 610 PROJECTS "Starred projects, in dragged order."]
    [projects 700 661 PROJECTS "page is the open page. cover_frame is the chosen thumbnail."]
    [pages 1600 440 PAGES ""]
    [frames 1600 980 FRAMES "Links into itself, not drawn: parent is a caption's frame or a frame's section; an instance in html says of=\"<frame id>-0\"."]
    [arrows 2750 640 ARROWS "Deleting a frame deletes its arrows, in code."]

    [fonts 0 1050 ASSETS "Font files, keyed by source, family, weight and italic. Picked by name in CSS (not drawn)."]
    [starred_fonts 0 1350 ASSETS "Starred in the font picker. A family need not be in fonts."]
    [frame_images 2750 1220 ASSETS "Which frame uses which image. An image is deleted with its last row here."]
    [frame_links 2750 1560 FRAMES "Which frames a frame's html links to. The target may be deleted: the link is then broken."]
    [images 3450 1220 ASSETS "html points here as image:<sha>."]
    [frame_videos 2750 1900 ASSETS "Which frame plays which video, by the path in its html."]
    [videos 3450 1900 ASSETS "A video's file stays where it is. still is its first frame, taken again when size or modified differ. Deleted with its last row in frame_videos."]

    [counters 3450 480 STANDALONE "One row, 'rev': the next number for frames.rev and themes.rev."]
    [prefs 3450 820 STANDALONE "Settings by key. The 'project' key holds the last open project's id (link not drawn)."]
]
const legend_at = {x: 2750, y: 0}

# Columns that hold something the schema doesn't declare. `to` draws a dashed arrow to that table.
const links = [
    [table column holds to];

    [themes rev "from counters" ""]
    [projects page pages.id pages]
    [projects cover_frame frames.id frames]
    [frames html "frames, images, videos" ""]
    [frames rev "from counters" ""]
    [frames parent frames.id ""]
    [frame_links target frames.id frames]
    [arrows from_frame frames.id frames]
    [arrows to_frame frames.id frames]
    [arrows to_node "layer in html" ""]
]

# Arrows that leave and enter by these sides; the others find their own.
const sides = [
    [from to sides];

    [projects themes top/bottom]
    [frames pages top/bottom]
    [frame_images images right/left]
    [frame_videos videos right/left]
]

const columns_query = "
SELECT
    t.name AS 'table',
    c.name AS 'column',
    c.type,
    c.pk > 0 AS pk,
    t.sql LIKE '%AUTOINCREMENT%' AS autoinc,
    coalesce(f.\"table\", '') AS fk
FROM sqlite_schema t
JOIN pragma_table_info(t.name) c
LEFT JOIN pragma_foreign_key_list(t.name) f ON f.\"from\" = c.name
WHERE t.type = 'table' AND t.name NOT LIKE 'sqlite_%'
ORDER BY t.rowid, c.cid"

const indexes_query = "
SELECT
    i.tbl_name AS 'table',
    i.sql LIKE 'CREATE UNIQUE%' AS is_unique,
    group_concat(c.name, ', ' ORDER BY c.seqno) AS columns
FROM sqlite_schema i
JOIN pragma_index_info(i.name) c
WHERE i.type = 'index' AND i.sql IS NOT NULL
GROUP BY i.name
ORDER BY i.rowid"

def ask-schema [query: string] {
    let sql = open --raw $"($repo)/db/schema.sql"
    let run = $"($sql)\n.mode json\n($query);\n" | ^sqlite3 -bail :memory: | complete
    if $run.exit_code != 0 { error make {msg: $"schema.sql: ($run.stderr)"} }

    $run.stdout | from json
}

# What the tables above say of tables and columns that aren't there, and the other way round.
def problems [columns: table] {
    let tables = $columns | get table | uniq
    let placed = $places | get table
    let known = $columns | each {|it| $"($it.table).($it.column)" }

    [
        ...($tables | where $it not-in $placed | each {|it| $"($it) has no place" })
        ...($placed | where $it not-in $tables | each {|it| $"($it) has a place, but isn't in the schema" })
        ...($placed | uniq --repeated | each {|it| $"($it) has two places" })
        ...($links | each {|it| $"($it.table).($it.column)" } | where $it not-in $known | each {|it| $"($it) is a link, but isn't in the schema" })
        ...($links | get to | append ($sides | get from) | append ($sides | get to)
            | where $it != "" and $it not-in $tables | uniq | each {|it| $"($it) is linked to, but isn't in the schema" })
    ]
}

def read-schema [] {
    let columns = ask-schema $columns_query
    let found = problems $columns
    if ($found | is-not-empty) {
        error make --unspanned {msg: $"tools/schema.nu doesn't match db/schema.sql:\n  ($found | str join "\n  ")"}
    }

    {columns: $columns, indexes: (ask-schema $indexes_query)}
}

def attr []: string -> string {
    str replace --all & "&amp;" | str replace --all '"' "&quot;" | str replace --all "<" "&lt;" | str replace --all ">" "&gt;"
}

def column-html [column: record] {
    let key = if $column.pk == 0 { "" } else if $column.autoinc != 0 { "PK autoinc" } else { "PK" }
    let reference = if $column.fk == "" { "" } else { $"FK ($column.fk)" }
    let keys = [$key $reference] | where $it != "" | str join " · "

    let holds = $links | where table == $column.table and column == $column.column | get holds.0? | default ""
    let implied = if $holds == "" { "" } else { " implied" }
    let type = $column.type | str replace INTEGER INT

    $'<SchemaColumn slot="rows" name="($column.column)" type="($type)" fk="($keys)"($implied) code="($holds | attr)"/>'
}

def table-html [place: record, schema: record] {
    let rows = $schema.columns | where table == $place.table | each {|column| column-html $column } | str join
    let indexes = $schema.indexes | where table == $place.table | each {|index|
        let kind = if $index.is_unique == 0 { "Index" } else { "Unique index" }
        $"($kind) \(($index.columns))."
    }
    let foot = [$place.note ...$indexes] | where $it != "" | str join " " | attr

    $'<SchemaTable area="($place.area)" name="($place.table)" foot="($foot)">($rows)</SchemaTable>'
}

def legend-html [] {
    let card = '<div style="width:44px; height:24px; flex-shrink:0; border-radius:6px; background:var(--surface-raised); border:3px solid var(--border)"></div>'
    let line = '<div style="width:44px; height:4px; flex-shrink:0; background:var(--foreground-secondary)"></div>'
    let dash = '<div style="width:12px; height:4px; background:var(--foreground-secondary)"></div>'
    let dashes = $'<div style="display:flex; flex-direction:row; gap:4px; width:44px; height:4px; flex-shrink:0">($dash)($dash)($dash)</div>'
    let fg = 'var(--foreground)'
    let rows = [
        [$card "Table in schema.sql"]
        [$line "Foreign key declared in the schema"]
        [$dashes "Link kept only in code"]
    ] | each {|row|
        $'<div style="display:flex; flex-direction:row; align-items:center; gap:14px">($row.0)<p style="margin:0; font:500 18px/24px Inter, sans-serif; color:($fg)">($row.1)</p></div>'
    }

    [
        '<div style="display:flex; flex-direction:column; gap:10px; padding:24px; background:var(--card); border:2px solid var(--border); border-radius:12px">'
        '<p style="margin:0 0 4px; font:700 24px/30px Inter, sans-serif; color:var(--foreground)">Legend</p>'
        ...$rows
        '<p style="margin:4px 0 0; font:400 16px/23px Inter, sans-serif; color:var(--muted-foreground)">Arrows point from the column to the table it names. In the cards, blue is a declared key and purple a link only code knows.</p>'
        '</div>'
    ] | str join
}

# Foreign keys, then the links only code knows. Columns to the same table share an arrow.
def arrows-of [schema: record] {
    let declared = $schema.columns | where fk != "" | each {|it| {from: $it.table, to: $it.fk, column: $it.column, look: "ink"} }
    let implied = $links | where to != "" | each {|it| {from: $it.table, to: $it.to, column: $it.column, look: "ink dashed"} }

    $declared | append $implied | group-by {|it| $"($it.from) ($it.to) ($it.look)" } | values | each {|group|
        let first = $group | first
        let way = $sides | where from == $first.from and to == $first.to | get sides.0? | default ""
        {from: $first.from, to: $first.to, label: ($group | get column | str join ", "), look: $first.look, sides: $way}
    }
}

def frames-on [page: string] {
    cli ls -page $page
        | parse -r '(?m)^  (?<kind>frame|section) (?<id>\d+) "(?<name>.*)" \d+x\d+ at (?<x>-?\d+),(?<y>-?\d+)'
        | update x { into int }
        | update y { into int }
}

# HTML without what Designobo adds to it.
def bare []: string -> string {
    str replace --all --regex ' (id|of)="[^"]*"' "" | str replace --all --regex '>\s+<' "><" | str trim
}

# Makes the frame or changes what's different in it, and says which of the two it did, if any.
def put [page: string, old: table, card: record] {
    let found = $old | where kind == frame and name == $card.name | get 0?
    if $found == null {
        let made = cli new-frame $page $card.name -x $"($card.x)" -y $"($card.y)" -w $"($card.w)" -styles "background: transparent"
        let id = $made | parse -r '^frame (?<id>\d+)' | get 0.id
        cli write $id $card.html | ignore
        cli fit $id | ignore
        return {id: $id, did: made}
    }

    let html = cli html $found.id
    let layers = $html | str replace --regex '(?s)^<div [^>]*>(.*)</div>\s*$' '$1'
    let drawn = ($layers | bare) == ($card.html | bare)
    if not $drawn {
        let layer = $layers | parse -r ' id="(?<id>[^"]+)"' | get id.0?
        if $layer == null { cli write $found.id $card.html } else { cli write $found.id $card.html -replace $layer } | ignore
        cli fit $found.id | ignore
    }

    let in_place = $found.x == $card.x and $found.y == $card.y
    if not $in_place { cli move $found.id -x $"($card.x)" -y $"($card.y)" | ignore }

    {id: $found.id, did: (if $drawn and $in_place { "" } else { "changed" })}
}

def put-arrows [page: string, ids: record, wanted: table] {
    let wanted = $wanted | each {|it|
        let way = if $it.sides == "" { "" } else { $" sides:($it.sides)" }
        $it | insert line $'($ids | get $it.from) -> ($ids | get $it.to) "($it.label)" ($it.look)($way)'
    }
    let old = cli arrows $page | parse -r '(?m)^arrow (?<id>\d+) (?<line>.*)$'

    let gone = $old | where line not-in ($wanted | get line) | get id
    if ($gone | is-not-empty) { cli delete-arrow ($gone | str join ,) | ignore }

    let missing = $wanted | where line not-in ($old | get line)
    for it in $missing {
        let dashed = if ($it.look | str contains dashed) { [-dashed] } else { [] }
        let way = if $it.sides == "" { [] } else {
            let ends = $it.sides | split row /
            [-from-side $ends.0 -to-side $ends.1]
        }
        cli arrow ($ids | get $it.from) ($ids | get $it.to) -label $it.label ...$dashed ...$way | ignore
    }

    ($gone | length) + ($missing | length)
}

def "main check" [] { read-schema | ignore }

def main [--project: string = "Designobo", --page: string = "Database schema", --db: path] {
    let schema = read-schema
    let db = if $db == null { null } else { $db | path expand }
    cd $repo
    use-cli $db

    let id = find-page $project $page $about
    cli describe -page $id $about | ignore
    cli rules set -page $id $rules | ignore

    let tables = $places | each {|it| {name: $"Table · ($it.table)", x: $it.x, y: $it.y, w: 400, html: (table-html $it $schema)} }
    let cards = $tables | append {name: "Schema legend", ...$legend_at, w: 640, html: (legend-html)}

    let old = frames-on $id
    # Only cards of tables that are gone, so a page of something else loses nothing.
    let gone = $old | where kind == frame and name starts-with "Table · " and name not-in ($cards | get name)
    if ($gone | is-not-empty) { cli delete ($gone | get id | str join ,) | ignore }

    let done = $cards | each {|card| {name: $card.name, ...(put $id $old $card)} }
    let ids = $places | get table | zip ($done | get id) | into record
    let arrows = put-arrows $id $ids (arrows-of $schema)

    let all = $done | get id | str join ,
    let section = $old | where kind == section | get id.0?
    if $section == null { cli new-section $id $page $all -as keep } else { cli section $section -add $all } | ignore

    for it in $gone { print $"deleted ($it.name)" }
    for it in ($done | where did != "") { print $"($it.did) ($it.name)" }
    if $arrows > 0 { print $"($arrows) arrows changed" }
    if ($gone | is-empty) and ($done | all { $in.did == "" }) and $arrows == 0 { print "already up to date" }
}
