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
    cover_frame INTEGER
);

CREATE TABLE pages (
    id INTEGER PRIMARY KEY,
    project INTEGER NOT NULL REFERENCES projects(id),
    name TEXT NOT NULL,
    position INTEGER NOT NULL,
    cam_x REAL,
    cam_y REAL,
    zoom REAL
);

CREATE INDEX pages_project
    ON pages (project, position);

-- html is the frame's design, its layer ids "<frame id>-<n>"; new layers are numbered from
-- next_id, so ids are never reused. kind is design, note (text on the board, not a component)
-- or section (a heading over a group, drawn behind it); parent is the frame it moves with: a
-- caption's frame, or a frame's section.
CREATE TABLE frames (
    id INTEGER PRIMARY KEY,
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

-- A frame's other looks, named like hover or variant=destructive: what each changes on which
-- layer is its state_changes.
CREATE TABLE states (
    frame INTEGER NOT NULL REFERENCES frames(id),
    name TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (frame, name)
);

-- One thing a state changes on a layer: kind is css (key the property), text, markup, src,
-- hidden, state, prop (key the prop) or child (key its index).
CREATE TABLE state_changes (
    frame INTEGER NOT NULL,
    state TEXT NOT NULL,
    layer TEXT NOT NULL,
    kind TEXT NOT NULL,
    key TEXT NOT NULL,
    value TEXT NOT NULL,
    PRIMARY KEY (frame, state, layer, kind, key),
    FOREIGN KEY (frame, state) REFERENCES states(frame, name)
);

CREATE TABLE images (
    sha TEXT PRIMARY KEY,
    bytes BLOB NOT NULL
);

CREATE TABLE image_urls (
    url TEXT PRIMARY KEY,
    sha TEXT NOT NULL REFERENCES images(sha)
);

CREATE TABLE fonts (
    key TEXT PRIMARY KEY,
    bytes BLOB NOT NULL
);

CREATE TABLE prefs (
    key TEXT PRIMARY KEY,
    value TEXT
);

-- Comments pinned to frames for the agent: x, y from the frame's top left, node the layer under
-- the pin. They outlive a deleted frame, for undo.
CREATE TABLE comments (
    id INTEGER PRIMARY KEY,
    project INTEGER NOT NULL REFERENCES projects(id),
    frame INTEGER NOT NULL,
    node TEXT NOT NULL,
    x REAL NOT NULL,
    y REAL NOT NULL,
    body TEXT NOT NULL,
    author TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    resolved_at INTEGER,
    resolution TEXT NOT NULL
);

CREATE INDEX comments_project
    ON comments (project, created_at);

-- Arrows between frames on a page, or from a layer in one: an end's node is '' for the frame
-- itself, its side '' to route on its own. color is ink, blue, gray, red or green; heads end,
-- start, both or none. They outlive a deleted frame, for undo, and draw only while both ends do.
CREATE TABLE arrows (
    id INTEGER PRIMARY KEY,
    page INTEGER NOT NULL REFERENCES pages(id),
    from_frame INTEGER NOT NULL,
    from_node TEXT NOT NULL,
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
