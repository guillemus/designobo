# Domain

Designobo is a native design app. People and their own AI agents design screens on an infinite canvas.
Agents work through the `designobo` CLI, which writes to the same SQLite database the app watches.

## Language

**Project**:
One design effort: its pages, frames and arrows. Listed on the dashboard, can be a favorite.
_Avoid_: Workspace, file

**Page**:
A named, ordered part of a project. Each page is its own canvas, with its own camera. A project
remembers the page it was last open on.
_Avoid_: Board (for the page itself), sheet

**Frame**:
Anything placed on a page, stored as one row in `frames`. Its **kind** says what it is: a design or
one of the board kinds. A frame can have a **parent** frame it belongs to and moves with.
_Avoid_: Screen, artboard, card

**Design**:
A frame of kind `design`: one screen of UI, stored as HTML. The HTML is the truth; every edit
rewrites it and reparses it.
_Avoid_: Mockup, screen

**Layer**:
One element inside a design: a box, rect, text, image, SVG or instance. Addressed as
`FRAME-N`, like `412-5`. In code it's a `design.Node`.
_Avoid_: Element, node (outside code)

**Component**:
Every design is a component. Another design places it by its name in PascalCase, like
`<NavRow/>`. `data-prop` marks what an instance can change, `data-slot` where it takes children.
_Avoid_: Symbol, widget

**Instance**:
A layer that places a component. **Expanding** a design replaces each instance with the
component's layers, for drawing only; expanded designs are never stored. An instance never
points at nothing: deleting a component, or moving it to another project, **detaches** it
wherever it's placed.
_Avoid_: Copy, reference

**Detach**:
Writing an instance's component layers into the design in its place, with its props and slot
content, so it draws the same but no longer follows the component. Instances inside stay
instances.
_Avoid_: Inline, unlink, flatten

**Board**:
A page laid out to show screens to someone: designs plus notes, sections and arrows. The agent
builds it with the CLI; the app shows it in board mode.
_Avoid_: Presentation, deck

**Board kinds**:
Frames that aren't designs and only explain them:
- **note**: free text on the page.
- **caption**: a note whose parent is a frame.
- **section**: a titled panel behind a group of frames. Sections don't nest.
- **title**: the page's one big heading.
- **marker**: a small pill on a flow step, like START.
- **pointer**: a note pointing at one layer of a frame.
- **disc**: a numbered finding on a frame, redrawn on every review.

**Arrow**:
A connector between two frames on the same page, edge to edge. Has a label, a color (ink, red
for a failure, yellow for waiting), dash and heads. Deleting a frame deletes its arrows (undo
brings them back); they draw only while both ends exist.
_Avoid_: Link, connector

**Mirror**:
A design that shows part of another frame, cropped and scaled, and follows its changes. Made with
`new-view`.
_Avoid_: View

**Canvas**:
The infinite plane of the open page, between the panels. Pan, zoom, drag, select, draw.
_Avoid_: Board, workspace

**Camera**:
Where the canvas looks: `x`, `y` and `zoom`. Saved per page.
_Avoid_: Viewport

**Panels**:
The chrome around the canvas: the left panel (pages and layers) and the **inspector** on the right,
which edits the selected layers.
_Avoid_: Sidebar (for the left panel)

**Dashboard**:
The home screen: favorites and project tiles. Each tile shows the project's **cover**, a frame
the user picked, or the first frame.
_Avoid_: Home, board

**Agent**:
The user's own AI tool, driving Designobo through the CLI. Its writes aren't undoable in the app;
an in-app edit that clashes with one is rolled back.
_Avoid_: Bot, assistant

**Rev**:
A database-wide counter stamped on a frame each time it changes. The app redraws only frames whose
rev moved.
_Avoid_: Version

## Code words

**Tick**:
One pass of the app's main loop: read input, build the UI, draw. dui rebuilds its whole tree
every tick.
_Avoid_: Frame (that's a frame on the canvas)

**Index** and **id**:
An index (`_idx`) is a position in an array, valid only this tick. An id is stable across ticks.

**Drawn frame**:
A frame already laid out and encoded for the renderer, cached in `<database>.views`. A **card** is
its box and fill, enough to place a frame before it's loaded.
_Avoid_: View

**Headless test**:
A test that runs the real app with no visible window: it draws, takes screenshots and is driven
through `DESIGNOBO_DO` or `designobo ctl`, which only test builds have. `wait:` steps don't sleep: each frame moves
the app's own clock forward, so waits cost milliseconds. Only `idle` waits in real time, for
images and fonts. Many run at once, each on its own database and control port.
_Avoid_: Headful
