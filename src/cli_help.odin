package designobo

import "core:fmt"
import "core:strings"

Cli_Cmd :: struct {
	name, args, brief, help: string,
}

Cli_Topic :: struct {
	name, brief, body: string,
	commands:          []string,
}

CLI_INTRO :: `designobo edits the Designobo canvas the user has open; they see changes live.
Projects hold pages, pages hold frames: HTML designs. Commands take ids; only projects and themes can be named instead.
The user may paste a reference, designobo:PROJECT:PAGE:FRAME, with any part left out: designobo REFERENCE shows
what it names, and commands take one wherever they take an id. FRAME can be a layer (412-5) or several (412,415).
Screens are built from components, frames other frames place by name.
designobo on its own lists the projects, with what goes in each.

`

CLI_OUTRO :: `
Read the one topic your task needs. help COMMAND shows a command's options.
`

// In both the design and present topics, as an agent reads only one of them.
FLOWS_HELP :: `Flows: one frame per step, named "1 · Sign in", and "2a · Wrong code" for what branches off
it. Each step shows the whole screen, all at one size, with the change in its place, even when
it's small: the name and the arrow say what changed. Join them with arrow, frame to frame,
labelled in a word with what the user does: draw every way from one screen to another, as an
arrow says more than a caption. Arrows are ink; red for a failure, yellow for waiting, -dashed
when the system moves on by itself. Then arrange PAGE flow -root FIRST, or flow ID,ID... when the
page holds more: the path runs left to right, and each step's branches stack in a column under it
(-above IDS puts some over it). That's a starting point: on a big flow, move screens by hand and
give arrows sides (edit-arrow) where they cross.
`

@(rodata)
CLI_TOPICS := [?]Cli_Topic {
	{
		"design",
		"make or change screens",
		`Make or change screens

Design new screens as a screen flow: every screen and state, finished, joined by what the user
does to get from one to the next. It shows how the app works, not only how it looks.

Build screens from components. Every frame is one: another frame places it by name, as in
<NavRow label="Billing" active/>, and changing the component changes every screen using it.

1. Pick the project and page from what designobo lists, or use the ones the user gave you.
   designobo PROJECT lists its pages and rules, and ls -page PAGE a page's frames with their
   tags. The rules say where things go and how they're done: follow them. html FRAME shows
   what a component takes (its data-prop layers).
2. Work out the flow before you draw: each screen, each state of it that looks different (empty,
   loading, wrong input, done), and what leads from one to another, with the ways back.
3. List the pieces the screens need. Use the project's components for what they cover. Make
   anything that shows up more than once (rows, list items, cards, buttons, tabs) a
   component first, before the screens.
4. Make each screen and state with new-frame and write it from tags, adding plain HTML only for
   what appears once. Never write the same HTML twice: make it a component instead.
   Give a screen only the words its user needs. A title is usually enough: no subtitles, helper
   text or thank-yous that repeat what the screen already shows.
5. Check each one: screenshot FRAME -o FILE.png, look at the PNG and fix what's wrong.
6. Join them with arrows and arrange them, as Flows says below, then new-section PAGE NAME IDS
   to group them. board PAGE -only SECTION -o FILE.png pictures the flow: look at the PNG and fix
   every issue until it says no issues.
7. Keep the rules and descriptions true. When the user says where something goes or how it's
   always done, add a rule (rules add). When what's on a page changes, update its description
   (describe) and any rule that no longer holds (rules set).
8. Close your reply with a Markdown link to the frames you changed, which opens them in the
   app. It goes last, after any summary or next steps:
   [Open in Designobo](https://designobo.com/open/projects/PROJECT_ID?frames=ID,ID)
   Use numeric ids (e.g. https://designobo.com/open/projects/7?frames=12,13).

` +
		FLOWS_HELP +
		`
Make a component as a frame of its own, sized to one copy, and mark what changes between
copies with data-prop. On a text it's text (label="Pay rent"); on any other layer it's a
switch: the layer is hidden until a copy turns it on (<TaskRow done/>). A variant is a switch, or its
own component ("Danger button"). data-slot marks a box that takes children; a named one
(data-slot="actions") takes the children marked slot="actions".

  designobo new-frame PAGE "Task row" -w 360 -h 48 -styles 'flex-direction: row; align-items: center'
  designobo write FRAME '<div data-prop="done" hidden>...</div><p data-prop="label">Pay rent</p>'
  designobo write SCREEN '<TaskRow label="Pay rent" done/><TaskRow label="Call mum"/>'

A project has a theme: shadcn CSS variables, each with a light and a dark value. Write
var(--primary), var(--border), var(--radius-md) and the like instead of hex, so the screen
follows the theme; theme show THEME lists them, and radius-sm, -md, -lg and -xl come from
radius. write and styles warn about fixed colours. mode FRAME dark draws a frame's dark values.`,
		{
			"projects",
			"new-project",
			"ls",
			"pages",
			"rules",
			"rules add",
			"rules set",
			"describe",
			"new-frame",
			"tree",
			"html",
			"write",
			"styles",
			"text",
			"rename",
			"add-image",
			"fit",
			"arrow",
			"arrows",
			"edit-arrow",
			"delete-arrow",
			"arrange",
			"new-section",
			"section",
			"move",
			"delete",
			"detach",
			"screenshot",
			"board",
			"theme",
			"mode",
		},
	},
	{
		"present",
		"show the user existing screens on a board: compare, walk through or review them",
		`Present work on a board

When the user asks to see, compare, walk through or review screens, build a board: a page they
read zoomed out. Answer in chat too; the board is the deliverable. Screens, their names and
arrows carry it: write words only for what those can't show.
Find the screens with designobo PROJECT, which lists the pages and the rules to follow, and
ls -page PAGE; look at one with screenshot FRAME -o FILE.png.

1. Build it where the project's and page's rules say. A page of its own is pages new PROJECT
   "Sign-in review" -describe TEXT.
2. A page of your own gets a short title and no subtitle: title PAGE 'Sign-in'. Only when they
   asked a question, add the answer: title PAGE 'Sign-in\n= Use the second one.' On the user's
   page, keep their title and put the answer in a note.
3. new-view PAGE FRAME,... shows screens from any page and follows them as they change:
   14,12 -name "Before|After" for a before and after. Show whole screens, so the reader sees
   where in the app they are; -crop is for a close-up, next to the whole screen it's from.
   Show every screen on a board at one -scale, so their text reads the same size.
4. Don't caption screens. caption VIEW, or point VIEW-N for one layer, only for what a reader
   can't see, such as an open question: never to restate the screen, its name or an arrow. N is
   the number after the dash in the ids tree prints for the frame the view shows.
5. arrange for rows, grids and flows, then new-section PAGE NAME IDS to group them.
6. board PAGE -o FILE.png: look at the PNG and fix every issue until it says no issues. Close
   your reply with the link it prints, after any summary or next steps.

The commands space things for you: place with -right-of and -below, not x and y. move and delete
take anything on a page, and what's attached to it comes along.

` +
		FLOWS_HELP +
		`
Recordings: add-image PAGE demo.mp4 puts one on the board, and it plays there from its file. In a
report, write a <video> (help write).

Reviews: new-findings PAGE - marks each problem with a numbered disc and lists them, worst first:
lines of VIEW[-N] | what breaks | detail | fix, with -answer and -fix-first. For numbers:
note PAGE '$ 5/8 | pasted the code\n$ 3/8 | came back to an expired code'.`,
		{
			"ls",
			"tree",
			"screenshot",
			"pages new",
			"title",
			"new-view",
			"caption",
			"point",
			"note",
			"edit-note",
			"arrange",
			"new-section",
			"section",
			"arrow",
			"arrows",
			"edit-arrow",
			"delete-arrow",
			"new-findings",
			"board",
			"move",
			"delete",
		},
	},
	{
		"app",
		"for people: install, open the app, add fonts",
		`designobo app opens the app; designobo app PATH opens it on the database at PATH. In a
terminal, designobo with no command lists the projects instead.
Changes land in the database the app has open. For development, $DESIGNOBO_DB, or tmp/dev.db
next to a checkout's build/, points it elsewhere.`,
		{"setup", "open", "add-font", "logs", "license"},
	},
}

PLACE_HELP :: `
  -right-of ID, -left-of ID, -below ID, -above ID
                beside frame ID, past anything in the way; beside a frame in a section, it
                joins the section
  -align A      start, center or end, along ID's side
  -in SECTION   put it in a section`

@(rodata)
CLI_CMDS := [?]Cli_Cmd {
	{
		"setup",
		"[-agents A,B]",
		"install the designobo command and the agent skill",
		`Links designobo into ~/.local/bin, puts that folder on your PATH and installs the agent skill in
~/.agents/skills.

  -agents A,B   also install the skill for claude-code, windsurf, antigravity, amp, goose or kiro`,
	},
	{
		"logs",
		"[-n N]",
		"the app's latest warnings and errors",
		`Prints the last N lines of the log, 40 by default, then where it is. The log starts over past
5 MB; the one before is kept as designobo.old.log beside it.`,
	},
	{
		"license",
		"[KEY | check | remove]",
		"activate a work license on this Mac",
		`With a key, activates it on this Mac. With no argument, shows the license. check asks Polar
again now; remove takes the license off this Mac so another Mac can use it.`,
	},
	{
		"projects",
		"",
		"list projects",
		"Prints each project's id, name, frame count and last edit.",
	},
	{
		"new-project",
		"NAME",
		"create a project",
		"Creates a project with one page and prints both ids.",
	},
	{
		"ls",
		"PROJECT | -page PAGE",
		"a project's frames, page by page, or one page's",
		`Each frame line has its id, name, size, position and the tag other frames place it with.
-page PAGE lists only that page, under its project's rules.`,
	},
	{
		"pages",
		"PROJECT",
		"a project's pages in order; pages new, rename, move and delete change them",
		"",
	},
	{
		"pages new",
		"PROJECT NAME -describe TEXT [-at N]",
		"add a page",
		`TEXT says in one line what goes on it. Adds the page last, or Nth with -at (1 is first),
and prints its id.

  designobo pages new 3 'Sign-in review' -describe 'Review of the sign-in screens.'`,
	},
	{"pages rename", "PAGE NAME", "rename a page", ""},
	{
		"rules",
		"PROJECT",
		"the rules agents follow in a project and on each of its pages",
		"ls shows them too, above what they apply to.",
	},
	{
		"rules add",
		"PROJECT RULE | -page PAGE RULE",
		"add a rule to a project, or to one page",
		`Use it when the user tells you where something goes or how it's always done. A rule for
every page goes on the project; one about a single page's layout goes on that page. When a
rule stops being true, rewrite the rules with rules set.

  designobo rules add 3 'Components go on the Components page.'
  designobo rules add -page 67 'Empty states go last in each row.'`,
	},
	{
		"rules set",
		"PROJECT [RULES|-] | -page PAGE [RULES|-]",
		"replace a project's or page's rules",
		"One rule per line; with - or no RULES it reads stdin. An empty stdin clears them.",
	},
	{
		"describe",
		"PROJECT [TEXT] | -page PAGE [TEXT]",
		"say in one line what goes in a project or on a page",
		`designobo lists it beside the name, so the next agent knows what's there. Write it when you
make a page, and again when what's on it changes. No TEXT clears it. Where things go and how
they're done are rules.

  designobo describe 3 'The Designobo app and its marketing site.'
  designobo describe -page 28 'The app screens, one row per flow.'`,
	},
	{"theme", "", "list themes and presets; theme show, new, set and use change them", ""},
	{
		"theme show",
		"THEME",
		"print a theme as CSS",
		`THEME is a theme's id or name, or a preset. Prints :root { } with the light values,
.dark { } with the dark ones, and the theme's guidelines for agents. Follow them.`,
	},
	{"theme new", "NAME", "make a theme, starting from Neutral", "Prints its id."},
	{"theme duplicate", "THEME NAME", "copy a theme or preset", "Prints its id."},
	{
		"theme import",
		"NAME",
		"make a theme from shadcn CSS on stdin",
		`Reads --variables from :root { } and .dark { }, inside @layer too. Prints its id.

example:
  designobo theme import Acme < globals.css`,
	},
	{
		"theme set",
		"THEME NAME VALUE [-dark VALUE]",
		"set a variable",
		`NAME is without --. Without -dark the dark value stays; a variable with none uses its light
value in dark frames.

example:
  designobo theme set Acme primary '#7c3aed' -dark '#a78bfa'`,
	},
	{"theme remove", "THEME NAME", "remove a variable", ""},
	{"theme rename", "THEME NAME", "rename a theme", ""},
	{
		"theme guidelines",
		"THEME [TEXT]",
		"set the guidelines agents follow",
		`One per line, from TEXT or stdin. theme show prints them.

example:
  designobo theme guidelines Acme 'One primary button per screen.'`,
	},
	{"theme delete", "THEME", "delete a theme; projects using it have none", ""},
	{
		"theme use",
		"PROJECT THEME|none",
		"give a project a theme",
		"A preset is copied into a theme of that name first. Every frame of the project draws with it.",
	},
	{"mode", "FRAME light|dark", "draw a frame with the theme's light or dark values", ""},
	{
		"pages move",
		"PAGE N",
		"put a page Nth in its project",
		"1 is first. Prints the pages in their new order.",
	},
	{
		"pages delete",
		"PAGE [-force]",
		"delete a page",
		`A page with frames is only deleted with -force, and its frames go with it: move FRAME -page
PAGE first keeps one. Frames on other pages that place them get their layers instead
(detach). A project keeps at least one page.`,
	},
	{
		"new-frame",
		"PAGE NAME [-w W] [-h H] [-x X] [-y Y] [-right-of ID ...] [-styles CSS]",
		"add an empty frame to a page",
		`Prints the frame's id and its root layer's id. It goes right of the page's frames unless -x
and -y, or -right-of and the like, place it.

  -w W, -h H    size in px, 1440x900 by default
  -x X, -y Y    position on the page
  -styles CSS   styles for the root layer` +
		PLACE_HELP +
		`

example:
  designobo new-frame 4 "Sign in B" -right-of 12 -styles 'background: var(--background)'`,
	},
	{
		"tree",
		"FRAME [-node ID] [-depth N]",
		"a frame's layer tree, with layer ids",
		`  -node ID      start at this layer instead of the frame's root
  -depth N      how many levels to show, 3 by default`,
	},
	{"html", "FRAME [-node ID]", "a frame, or one of its layers, as HTML", ""},
	{
		"write",
		"FRAME [HTML|-] [-into ID [-index N] | -before ID | -after ID | -replace ID]",
		"add HTML to a frame, or replace a layer with it",
		`Adds the HTML at the end of the frame unless an option places it, and prints the new layers'
ids. With - or no HTML it reads stdin.

  -into ID      at the end of layer ID (root is the frame's root)
  -index N      with -into, as its Nth child (0 is first)
  -before ID    before layer ID
  -after ID     after layer ID
  -replace ID   in place of layer ID

Use inline CSS, flex layout and px sizes. Name layers with data-name. Put text in its own
element. Floats are not supported. Use the project's theme for colours, radius, shadows and
fonts: var(--primary), var(--radius-md). Other frames are components: place one by
name, such as <TaskRow label="Pay rent" done/>; help design explains making them. HTML the canvas can't draw as written is rejected with
what to fix, and nothing is written until it is.

Icons: <i data-lucide="search"></i> draws a Lucide icon in the text colour (size and
stroke-width attributes, or a width and height). Images take a file path or https URL, copied in
as image:<sha>; the copy goes with the last frame that uses it.

Videos: <video src="demo.mp4" style="width: 640px"></video> plays on the canvas, so a report can
show a recording. The file must be an mp4 or mov on this Mac and stay there: only its path is
stored. Its first frame is the still shown until it plays, and in exports and screenshots, and
follows the file when it changes; give poster= another image if that one says little. It keeps its
own shape when you set one side.

Also drawn:
gradients (linear, radial, conic, layered), color-mix() and oklch(), filter, backdrop-filter,
mix-blend-mode, clip-path, mask-image with a gradient, background-clip: text, text-shadow,
text-wrap: balance, word-break, font-size and vertical-align on spans (sup, sub), and <text>
inside an svg.

example:
  designobo write 12 <<'HTML'
  <div data-name="Card" style="display: flex; flex-direction: column; gap: 12px; padding: 24px">
    <p style="margin: 0; font: 600 20px/1.2 var(--font-sans); color: var(--foreground)">Welcome back</p>
  </div>
  HTML`,
	},
	{
		"styles",
		"FRAME ID[,ID...] CSS",
		"set CSS on layers",
		`An empty value removes a property, as in 'padding:'. root stands for the frame's root layer.

example:
  designobo styles 12 12-3,12-4 'padding: 24px; background: var(--card)'`,
	},
	{"text", "FRAME ID TEXT", "set a text layer's text", ""},
	{"rename", "FRAME ID NAME", "rename a layer", "Renaming the root layer renames the frame."},
	{
		"delete",
		"ID[,ID...]",
		"delete anything: a frame, view, note, section, finding, or a layer",
		`A plain id (412) deletes that thing from the page; a layer id (412-5) deletes the layer from
its frame. Frames that place a deleted frame get its layers instead (detach), and it prints
each one. Its caption, markers and arrows go with it; a section's frames stay.
Arrows have their own numbers: delete them with delete-arrow.

example:
  designobo delete 412,415,388-7`,
	},
	{
		"detach",
		"ID[,ID...]",
		"turn instances into the layers they draw",
		`An instance id (412-5) puts its component's layers in its place, with its props and slot
content, drawing as before; the root keeps the id. A frame id (412) does it to every instance
of that frame in the project. Instances inside stay instances.

example:
  designobo detach 412-5`,
	},
	{
		"move",
		"ID [-right-of ID ...] [-x X] [-y Y] [-page PAGE]",
		"move anything on a page: a frame, view, note or section",
		`Its caption, markers, pointers and discs move with it, and a section's frames with the section.
-page PAGE takes it to another page of its project, right of what's there unless -x and -y
place it. The title isn't moved: it stays above everything by itself.` +
		PLACE_HELP +
		`

example:
  designobo move 412 -below 380`,
	},
	{
		"add-image",
		"PAGE FILE [-x X] [-y Y] [-right-of ID ...] [-w W] [-name NAME]",
		"put a reference image or a video on a page",
		`The image becomes its own frame beside the designs. Prints its id. A video (mp4 or mov) plays
from its file, which must stay on this Mac.

  -w W          width in px; the height keeps the image's ratio
  -name NAME    the frame's name, the file name by default` +
		PLACE_HELP,
	},
	{
		"note",
		"PAGE TEXT|- [-w W] [-right-of ID ...]",
		"put words on the board: a title, an idea, a point",
		`A note is text on the canvas, sized to read when the page is zoomed out, without a frame
name or outline. It's what the user gets by typing it, and they edit it the same way: one text,
whose lines and blank lines stay as you write them. A line's start gives it a role:

  # Title       a big title (a page's own title is the title command)
  ## Heading    a heading
  ### Small     a smaller heading
  - Point       a bullet point; 1. makes a numbered one
  ^ Eyebrow     a small colored label over a heading
  ! Claim       one big sentence: what the board shows
  = Answer      in bold, the plain answer to the question the board asks
  > Quiet       a small line, for asides and sources

These stand as layers of their own between the texts:

  $ 41% | yardstick
                a big number over what it measures; $ lines in a row sit side by side
  | A | B |     table rows; the first is the head
  @ Start       a marker pill
  ---           a rule

A heading that starts with a step number (## 2a Wrong code) shows the number in a lighter weight.

Links work in any line but ^, @ and a table's head; the user opens one with a click:
  [[412]]                    frame 412, by its name
  [the plan](designobo:3:14:412)
                             a frame, as "Copy reference" gives it
  [docs](https://x.dev/a)    a web page, or mailto:
In HTML, write one as <a href="designobo:3:14:412" style="...">; only links in notes open. The
frames linked to list the note under "Linked from".

\n in TEXT starts a line. With - it reads stdin. Prints the note's id.

  -w W          width in px, 1440 by default; the text wraps in it and sets the height` +
		PLACE_HELP +
		`

example:
  designobo note 4 '## Open question\nDoes search stay on mobile? See [[12]].' -below 12`,
	},
	{
		"title",
		"PAGE TEXT|-",
		"give a page its title",
		`The title sits above the top left of everything on the page and stays there as the board
changes. A page has one: title again rewrites it. The first line is the title; later lines take
the roles note gives them, so '= ' adds the answer.

example:
  designobo title 30 'Sign-in review'`,
	},
	{
		"edit-note",
		"NOTE TEXT|- [-w W]",
		"rewrite a note or caption",
		"Takes TEXT as note does. The note keeps its text size.",
	},
	{
		"caption",
		"FRAME TEXT|-",
		"put a caption under a frame",
		`The caption is a note as wide as the frame, under it, that moves with it. A frame has one:
caption again rewrites it. Takes TEXT as note does.

example:
  designobo caption 12 'Undecided: do filters stay on mobile?'`,
	},
	{
		"new-section",
		"PAGE NAME ID[,ID...] [-text T] [-as row|column|grid|keep] [-per-row N]",
		"group frames under a heading",
		`Keeps the frames where they are, or lays them in a row if they overlap (-as says otherwise),
and draws a section round them: a panel with NAME as its heading and -text under it. The section
moves with its frames and its frames with it; frames placed beside one in it join it. Prints
its id.

example:
  designobo new-section 4 "Checkout" 12,13,14`,
	},
	{
		"section",
		"SECTION [-name N] [-text T] [-add IDS] [-remove IDS] [-as row|column|grid]",
		"change a section: its words, its frames, their layout",
		"It refits round its frames. delete SECTION removes the section and keeps its frames.",
	},
	{
		"arrange",
		"PAGE row|column|grid ID,ID... [-per-row N] [-x X] [-y Y], or PAGE flow [ID,ID...] [-root ID] [-above IDS]",
		"lay frames out",
		`Frames move with their captions and markers, sections with their frames. They start where
the first is unless -x and -y say. The spacing is set for you. The title isn't arranged: it stays
above the frames by itself.

  row, column   one after another
  grid          rows of -per-row, a square by default
  flow          follows the arrows from the first frame (or -root ID, with no ids). A step's
                first ink arrow leads to the next column on the right; its other arrows, and
                red or yellow ones, branch into the column under it, and a branch's own
                arrows carry on down that column. A frame that leads into a step sits
                under it too, and one that leads into a branch left of it. Gaps widen where
                labels need room. It sets the arrows' sides: a way back up a column runs on
                the left.

  -above IDS    with flow, put these over their step instead of under it`,
	},
	{
		"arrow",
		"FROM TO [-label L] [-color C] [-dashed] [-heads H] [-from-side S] [-to-side S]",
		"draw an arrow from one frame to another",
		`FROM and TO are frame ids. An arrow leaves one frame's edge and enters the other's; say which
button leads on in its label. Arrows follow frames when they move. Prints the
arrow's id.

  -label L      a word or two, in a gap in the line
  -color C      ink (the default), red for a failure, or yellow for waiting
  -dashed       a dashed line: the system moves on by itself
  -heads H      end (default), start, both, none, or dot (a dot at the end)
  -from-side S, -to-side S
                left, right, top or bottom, auto by default

example:
  designobo arrow 12 14 -label "Pay"`,
	},
	{"arrows", "PAGE", "a page's arrows", ""},
	{
		"edit-arrow",
		"ARROW [-from F] [-to T] [-label L] [-color C] [-dashed | -solid] [-heads H] [-from-side S] [-to-side S]",
		"change an arrow",
		"",
	},
	{"delete-arrow", "ARROW[,ARROW...]", "delete arrows; a pointer's note goes with its line", ""},
	{
		"new-view",
		"PAGE FRAME[,FRAME...] [-crop X,Y,W,H] [-scale N] [-name N] [-caption T] [-right-of ID ...]",
		"show frames on a board page",
		`Makes a frame on PAGE per FRAME that shows it and follows it as it changes. Several
go in a row with the same crop. Prints each view's id. Views go right of what's on PAGE unless
placed.

  -crop X,Y,W,H a close-up of one part, in FRAME's px; the whole screen by default
  -scale N      enlarge it, so a small part reads on the board
  -name N       its name, FRAME's name by default; with several, "A|B"
  -caption T    a caption under the whole row` +
		PLACE_HELP +
		`

examples:
  designobo new-view 30 12@wrong,12@expired -below 31
  designobo new-view 30 14,12 -name "Before|After"
  designobo new-view 30 14 -crop 0,600,800,300 -name "Total, close up" -right-of 31`,
	},
	{
		"point",
		"FRAME-LAYER TEXT|- [-side right|left] [-w W]",
		"point a note at a layer",
		`Puts a note beside FRAME, level with the layer, joined to it by a line ending in a dot.
It moves with FRAME. On a view, VIEW-N names layer N of the frame it shows. Takes TEXT as note
does.

  -side S       right (default) or left of the frame
  -w W          width, 720 by default

example:
  designobo point 12-9 'The total moves above the button.'`,
	},
	{
		"fit",
		"FRAME[,FRAME...]",
		"make frames as tall as their content",
		"Sets each frame's height to its content's, so nothing is cut off and nothing is empty below.",
	},
	{
		"new-findings",
		"PAGE FILE|- [-answer T] [-fix-first T] [-right-of ID ...]",
		"mark where a design breaks, with numbered discs and a list",
		`Each line of FILE (- reads stdin) is one finding, worst first:

  FRAME[-LAYER] | what breaks | detail | fix

Each gets a red numbered disc on its frame or layer (on a view, VIEW-N names layer N of the
frame it shows), and a "Where it breaks" note lists them with -answer over them and -fix-first
under. Running it again replaces them. The note goes right of the board unless placed.` +
		PLACE_HELP +
		`

example:
  printf '12-9 | The total hides under the fold | People scroll to find it | Move it up\n' |
    designobo new-findings 4 - -answer "Most people pay; the total confuses some"`,
	},
	{
		"board",
		"PAGE [-only ID,ID] [-o FILE] [-size WxH]",
		"picture a whole page and list what's wrong with it",
		`Draws the page zoomed to fit, as a reader first sees it, saves a PNG and prints its path, then
what a reader would trip on, each with how to fix it. Run it again until it prints no issues.
Last it prints the Markdown link that opens the board in the app: close your reply with it.

  -only ID,ID   picture these frames (a section, say) up close, and list their issues`,
	},
	{
		"open",
		"PROJECT [PAGE] | -frame FRAME[,FRAME]",
		"show a project, page or frame in the app",
		`Goes there in the app already open on this database and brings it to the front, or starts this
build of the app there, past onboarding. A frame is selected and zoomed to. It moves the user's
view: run it when they ask to see something.

examples:
  designobo open 7
  designobo open 7 28
  designobo open -frame 412
  designobo open designobo:7:28:412`,
	},
	{
		"add-font",
		"FILE...",
		"install TTF or OTF fonts",
		"Installs them for every project and prints the font-family name to use for each.",
	},
	{
		"screenshot",
		"FRAME[-LAYER] [-crop X,Y,W,H] [-scale N] [-o FILE]",
		"render a frame, or one of its layers, to PNG",
		`Prints the PNG's path, in the temp folder unless -o. Look at it to check your work.
Shots bigger than a screen are scaled down to fit; crop a tall frame to read it up close.

  -crop X,Y,W,H the part to render, in FRAME's px; all of it by default
  -scale N      enlarge it, so a small part reads

examples:
  designobo screenshot 12 -crop 0,900,1440,900
  designobo screenshot 12 -crop 0,0,400,300 -scale 2
  designobo screenshot 12-5`,
	},
}

cli_help :: proc(topic: string) -> int {
	if topic == "" {
		fmt.print(CLI_INTRO)

		name_width := 0
		for listed_topic in CLI_TOPICS {
			name_width = max(name_width, len(listed_topic.name))
		}

		for listed_topic in CLI_TOPICS {
			padding := strings.repeat(" ", name_width - len(listed_topic.name))
			fmt.printf("  help %s%s  %s\n", listed_topic.name, padding, listed_topic.brief)
		}

		fmt.print(CLI_OUTRO)
		return 0
	}

	for listed_topic in CLI_TOPICS {
		if listed_topic.name != topic do continue

		fmt.printf("%s\n\nCommands (help COMMAND shows its options):\n", listed_topic.body)

		name_width := 0
		for name in listed_topic.commands {
			name_width = max(name_width, len(name))
		}

		for name in listed_topic.commands {
			command := cli_cmd(name) or_continue
			padding := strings.repeat(" ", name_width - len(name))
			fmt.printf("  %s%s  %s\n", name, padding, command.brief)
		}

		return 0
	}

	shown_count := 0
	for command in CLI_CMDS {
		is_subcommand := strings.has_prefix(command.name, strings.concatenate({topic, " "}))
		if command.name != topic && !is_subcommand {
			continue
		}

		if shown_count > 0 do fmt.println()
		shown_count += 1

		fmt.printf("designobo %s %s\n", command.name, command.args)
		fmt.printf("  %s\n", command.brief)
		if command.help != "" do fmt.printf("\n%s\n", command.help)
	}

	if shown_count == 0 {
		fmt.eprintf("designobo: no command or topic %q (designobo help lists the topics)\n", topic)
		return 1
	}

	return 0
}

cli_cmd :: proc(name: string) -> (Cli_Cmd, bool) {
	for command in CLI_CMDS {
		if command.name == name do return command, true
	}

	return {}, false
}

cli_call :: proc(command: Cli_Cmd) -> string {
	args := command.args
	if option_start := strings.index(args, "[-"); option_start >= 0 {
		args = args[:option_start]
	}

	return strings.trim_space(strings.join({command.name, args}, " "))
}

cli_help_topic :: proc(command: string, rest: []string) -> (string, bool) {
	for word, i in rest {
		is_last := i == len(rest) - 1
		asks_help := word == "--help" || word == "-help" || (word == "-h" && is_last)
		if !asks_help do continue

		if len(rest) > 1 {
			subcommand := strings.join({command, rest[0]}, " ")
			for listed in CLI_CMDS {
				if listed.name == subcommand {
					return subcommand, true
				}
			}
		}

		return command, true
	}

	return "", false
}

cli_need :: proc(args: Cli_Args, count: int, name: string) -> string {
	if len(args.positional) >= count {
		return ""
	}

	for command in CLI_CMDS {
		if command.name == name {
			return fmt.aprintf(
				"usage: designobo %s %s (designobo help %s explains it)",
				command.name,
				command.args,
				command.name,
			)
		}
	}

	return fmt.aprintf("usage: designobo %s", name)
}
