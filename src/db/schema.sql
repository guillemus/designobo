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
    page INTEGER NOT NULL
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
-- next_id, so ids are never reused.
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
    rev INTEGER NOT NULL
);

-- Covers the frame list, so listing frames never reads past html into its overflow pages.
CREATE INDEX frames_list
    ON frames (page, position, id, name, x, y, rev, next_id);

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

-- Starred projects, shown first on the projects page in the order dragged into.
CREATE TABLE favorites (
    project INTEGER PRIMARY KEY REFERENCES projects(id),
    position INTEGER NOT NULL
);

CREATE TABLE frame_views (
    frame INTEGER PRIMARY KEY REFERENCES frames(id),
    version INTEGER NOT NULL,
    fonts INTEGER NOT NULL,
    names INTEGER NOT NULL,
    deps BLOB NOT NULL,
    bytes BLOB NOT NULL
);
