CREATE TABLE counters (
    name TEXT PRIMARY KEY,
    value INTEGER NOT NULL
);

INSERT INTO counters (name, value) VALUES ('rev', 1);

CREATE TABLE projects (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    page INTEGER NOT NULL,
    cover_frame INTEGER,
    theme INTEGER REFERENCES themes(id),
    rules TEXT NOT NULL DEFAULT '',
    description TEXT NOT NULL DEFAULT ''
);

CREATE TABLE pages (
    id INTEGER PRIMARY KEY,
    project INTEGER NOT NULL REFERENCES projects(id),
    name TEXT NOT NULL,
    position INTEGER NOT NULL,
    cam_x REAL,
    cam_y REAL,
    zoom REAL,
    rules TEXT NOT NULL DEFAULT '',
    description TEXT NOT NULL DEFAULT '',
    opened_at INTEGER
);

CREATE INDEX pages_project
    ON pages (project, position);

-- html is the frame's design, its layer ids "<frame id>-<n>"; new layers are numbered from
-- next_id, so ids are never reused, nor frame ids, which instances (of="<frame id>-0"), arrows
-- and undo name. kind is design, note (text on the board, not a component) or section (a
-- heading over a group, drawn behind it); parent is the frame it moves with: a caption's frame,
-- or a frame's section.
CREATE TABLE frames (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    page INTEGER NOT NULL REFERENCES pages(id),
    name TEXT NOT NULL,
    x REAL NOT NULL,
    y REAL NOT NULL,
    position INTEGER NOT NULL,
    html TEXT NOT NULL,
    next_id INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    rev INTEGER NOT NULL,
    kind TEXT NOT NULL DEFAULT 'design',
    parent INTEGER
);

-- Covers the frame list, so listing frames never reads past html into its overflow pages.
CREATE INDEX frames_list
    ON frames (page, position, id, name, x, y, rev, next_id, kind, parent);

CREATE TABLE images (
    sha TEXT PRIMARY KEY,
    bytes BLOB NOT NULL
);

-- Which frame uses which image, as image:<sha> in its html. frame_write keeps it, and an image is
-- deleted with its last row here.
CREATE TABLE frame_images (
    frame INTEGER NOT NULL REFERENCES frames(id),
    image TEXT NOT NULL REFERENCES images(sha),
    PRIMARY KEY (frame, image)
) WITHOUT ROWID;

CREATE INDEX frame_images_image
    ON frame_images (image);

-- Which frame links to which, as href="designobo:PROJECT:PAGE:FRAME" in its html. frame_write
-- keeps it. target may be gone: the link is broken, and works again if undo brings it back.
CREATE TABLE frame_links (
    frame INTEGER NOT NULL REFERENCES frames(id),
    target INTEGER NOT NULL,
    PRIMARY KEY (frame, target)
) WITHOUT ROWID;

CREATE INDEX frame_links_target
    ON frame_links (target);

-- The video files frames play, which stay where they are: a macOS bookmark that finds the file once
-- it's moved or renamed, and its first frame as a JPEG. size and modified (unix nanoseconds) are
-- those of the file when the still was taken: when they differ, it's taken again.
CREATE TABLE videos (
    path TEXT PRIMARY KEY,
    bookmark BLOB NOT NULL,
    size INTEGER NOT NULL,
    modified INTEGER NOT NULL,
    still BLOB NOT NULL
);

-- Which frame uses which video, by the path in its html. frame_write keeps it.
CREATE TABLE frame_videos (
    frame INTEGER NOT NULL REFERENCES frames(id),
    path TEXT NOT NULL REFERENCES videos(path),
    PRIMARY KEY (frame, path)
) WITHOUT ROWID;

CREATE INDEX frame_videos_path
    ON frame_videos (path);

CREATE TABLE fonts (
    key TEXT PRIMARY KEY,
    bytes BLOB NOT NULL
);

CREATE TABLE prefs (
    key TEXT PRIMARY KEY,
    value TEXT
);

-- Arrows between frames on a page, edge to edge. to_node is '' but for a pointer, which ends on
-- that layer. A side is '' to route on its own. color is ink, red (a failure) or yellow
-- (waiting); heads end, start, both, none or dot. Deleting a frame deletes its arrows; they
-- draw only while both ends exist. Ids are never reused: undo puts arrows back by id.
CREATE TABLE arrows (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    page INTEGER NOT NULL REFERENCES pages(id),
    from_frame INTEGER NOT NULL,
    from_side TEXT NOT NULL,
    to_frame INTEGER NOT NULL,
    to_node TEXT NOT NULL,
    to_side TEXT NOT NULL,
    label TEXT NOT NULL,
    color TEXT NOT NULL,
    dashed INTEGER NOT NULL,
    heads TEXT NOT NULL
);

CREATE INDEX arrows_page
    ON arrows (page);

-- Starred projects, shown first on the projects page in the order dragged into.
CREATE TABLE favorites (
    project INTEGER PRIMARY KEY REFERENCES projects(id),
    position INTEGER NOT NULL
);

CREATE TABLE themes (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    rev INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    guidelines TEXT NOT NULL DEFAULT ''
);

CREATE TABLE theme_vars (
    theme INTEGER NOT NULL REFERENCES themes(id),
    name TEXT NOT NULL,
    light TEXT NOT NULL,
    dark TEXT NOT NULL,
    PRIMARY KEY (theme, name)
);

-- Starred fonts, shown first in the font picker in the order starred.
CREATE TABLE starred_fonts (
    family TEXT PRIMARY KEY,
    position INTEGER NOT NULL
);

CREATE TABLE theme_favorites (
    theme INTEGER PRIMARY KEY REFERENCES themes(id),
    position INTEGER NOT NULL
);
