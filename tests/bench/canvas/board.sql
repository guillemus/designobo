-- The project Bench, made of the seed's screens: the same 120 on two pages, alone and with arrows,
-- notes and sections, and 600 with them. Each page has a frame to drag and type in, "Edit target",
-- and beside it one that gets rewritten, "Rewritten".
CREATE TEMP TABLE boards (page, name, screens, columns, extras);
INSERT INTO boards VALUES
    (1, 'screens', 120, 15, 0),
    (2, 'board', 120, 15, 1),
    (3, 'big', 600, 30, 1);

CREATE TEMP TABLE sources AS
SELECT row_number() OVER (ORDER BY id) - 1 AS source, id, html, next_id
FROM frames
WHERE id IN (1, 4, 7, 104, 106, 109, 115, 289, 307, 308, 310, 311, 312, 316, 319, 326, 328, 330, 331, 333, 334, 335);

CREATE TEMP TABLE source_images AS
SELECT frame, image
FROM frame_images
WHERE frame IN (SELECT id FROM sources);

-- Screens stand in groups of 5 by 2, with room over each group for its heading.
CREATE TEMP TABLE cells AS
WITH RECURSIVE counted (n) AS (
    SELECT 0
    UNION ALL
    SELECT n + 1 FROM counted WHERE n < 599
), placed AS (
    SELECT page, columns, extras, n, n % columns AS col, n / columns AS row,
        columns * (screens / columns / 2) + columns / 2 AS target
    FROM boards JOIN counted ON n < screens
)
SELECT *, page * 10000 + 1000 + n AS id,
    page * 10000 + (row / 2) * (columns / 5) + col / 5 AS section,
    col * 1700 + (col / 5) * 500 AS x,
    row * 1400 + (row / 2) * 900 AS y,
    CASE n
        WHEN target + 1 THEN 1
        ELSE n * 7 % (SELECT count(*) FROM sources)
    END AS source
FROM placed;

DELETE FROM frame_images;
DELETE FROM arrows;
DELETE FROM favorites;
DELETE FROM frames;
DELETE FROM pages;
DELETE FROM projects;

INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'Bench', 0, 0, 9);
INSERT INTO pages (id, project, name, position) VALUES (9, 1, 'start', 0);
INSERT INTO pages (id, project, name, position) SELECT page, 1, name, page FROM boards;

INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev, kind)
SELECT section, page, 'Section ' || section, x - 160, y - 616, section,
    replace(CAST(readfile('section.html') AS TEXT), 'ID-', section || '-'), 3, 0, 1, 'section'
FROM cells
WHERE extras AND col % 5 = 0 AND row % 2 = 0;

INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev, parent)
SELECT cells.id, page,
    CASE n WHEN target THEN 'Edit target' WHEN target + 1 THEN 'Rewritten' ELSE 'Screen ' || n END,
    x, y, cells.id,
    CASE n
        WHEN target THEN replace(CAST(readfile('target.html') AS TEXT), 'ID-', cells.id || '-')
        ELSE replace(html, ' id="' || sources.id || '-', ' id="' || cells.id || '-')
    END,
    CASE n WHEN target THEN 2 ELSE next_id END, 0, 1, iif(extras, section, NULL)
FROM cells JOIN sources USING (source);

INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
SELECT section + 5000, page, 'Note ' || section, x + 5000, y - 500, section + 5000,
    replace(CAST(readfile('note.html') AS TEXT), 'ID-', (section + 5000) || '-'), 3, 0, 1, 'note', section
FROM cells
WHERE extras AND col % 5 = 0 AND row % 2 = 0;

INSERT INTO frame_images (frame, image)
SELECT cells.id, image
FROM cells JOIN sources USING (source) JOIN source_images ON frame = sources.id
WHERE cells.n <> target;

-- Along each row of a group, and down from every other screen of its first row.
INSERT INTO arrows (page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
SELECT page, id, '', id + 1, '', '', iif(n % 3 = 0, 'Continue', ''),
    CASE n % 9 WHEN 4 THEN 'red' WHEN 7 THEN 'yellow' ELSE 'ink' END, n % 9 = 7, 'end'
FROM cells
WHERE extras AND col % 5 < 4
UNION ALL
SELECT page, id, '', id + columns, '', '', '', 'ink', 0, 'end'
FROM cells
WHERE extras AND row % 2 = 0 AND col % 2 = 0;
