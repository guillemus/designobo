package designobo

import "core:fmt"
import "core:strings"

Cli_Cmd :: struct {
	name, args, brief, help: string,
}

Cli_Topic :: struct {
	name, brief, body: string,
	cmds:              []string,
}

CLI_INTRO :: `designobo edits the Designobo canvas the user has open; they see changes live.
Projects hold pages, pages hold frames: HTML designs. A project can be named instead of its id.

`

CLI_OUTRO :: `
Read the one topic your task needs. help COMMAND shows a command's options.
`

@(rodata)
CLI_TOPICS := [?]Cli_Topic {
	{
		"design",
		"make or change screens, or act on comments the user pinned on them",
		`Make or change screens

1. Find the project and page (projects, ls PROJECT), or use the ones the user gave you.
2. Add a frame with new-frame, or find the one to change with tree.
3. Write HTML into it with write, or change it with styles, text and write -replace.
4. Check it: screenshot FRAME -o FILE.png, look at the PNG and fix what's wrong.
5. End with a Markdown link to the frames you changed, which opens them in the app:
   [Open in Designobo](https://designobo.com/app/open?project=PROJECT&frames=ID,ID)

Every frame is a component, placed by name: <NavRow label="Work"/>. Build new UI from the
project's frames rather than rewriting their HTML; when a piece repeats, make it a frame first.
FRAME@STATE works wherever a command takes -state.

Comments: comments PROJECT lists what the user pinned for you. Make each change, then
resolve COMMENT 'What you changed'.`,
		{
			"projects",
			"new-project",
			"ls",
			"pages",
			"new-frame",
			"tree",
			"html",
			"write",
			"styles",
			"text",
			"rename",
			"add-state",
			"add-image",
			"fit",
			"move",
			"delete",
			"screenshot",
			"comments",
			"resolve",
		},
	},
	{
		"present",
		"show the user existing screens on a board: compare, walk through or review them",
		`Present work on a board

When the user asks to see, compare, walk through or review screens, build a board: a page they
read zoomed out, without you explaining it. Answer in chat too; the board is the deliverable.
Find the screens with ls PROJECT, and look at one with screenshot FRAME -o FILE.png.

1. pages new PROJECT "Sign-in review". Leave the user's pages as they are.
2. title PAGE 'Sign-in\n= The answer in one line.' Lead with the answer when they asked a
   question; when they ask which to pick, say which you recommend and why.
3. new-view PAGE FRAME[@STATE],... shows screens from any page and follows them as they change:
   12@wrong for a state, 14,12 -crop X,Y,W,H -name "Before|After" for a before and after.
   Show every screen on a board at one -scale, so their text reads the same size.
4. caption VIEW 'Its idea in one line', or point VIEW-N 'Why it matters' for one layer. N is
   the number after the dash in the ids tree prints for the frame the view shows.
5. arrange for rows, grids and flows, then new-section PAGE NAME IDS with a line of context.
6. board PAGE -o FILE.png: look at the PNG and fix every issue until it says no issues. Give
   the user the link it prints.

The commands space things for you: place with -right-of and -below, not x and y. move and delete
take anything on a page, and what's attached to it comes along.

Flows: name steps "1 · Sign in", and states that branch off "2a · Wrong code". Join them with
arrow, labelled in a word or two with what the user does: -color green the happy path, ink (the
default) the user acts, ink -dashed the system moves on, red -dashed a failure, gray -dashed
waiting, gray a way back. Then arrange PAGE flow -root FIRST -lanes "Main path|When it fails" -ends.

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
		`designobo with no command opens the app; designobo app PATH opens the app on PATH.
Changes land in the database the app has open. For development, $DESIGNOBO_DB, or tmp/dev.db
next to a checkout's build/, points it elsewhere.`,
		{"setup", "open", "add-font"},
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
		`Links designobo into ~/.local/bin and installs the agent skill in ~/.agents/skills.

  -agents A,B   also install the skill for claude-code, windsurf, antigravity, amp, goose or kiro`,
	},
	{"projects", "", "list projects", "Prints each project's id, name, frame count and last edit."},
	{"new-project", "NAME", "create a project", "Creates a project with one page and prints both ids."},
	{
		"ls",
		"PROJECT",
		"a project's pages and frames, with states and open comments",
		`Each frame line has its id, name, size, position, the tag other frames place it with, its
states and how many open comments it has.`,
	},
	{"pages", "PROJECT", "a project's pages in order; pages new, rename, move and delete change them", ""},
	{
		"pages new",
		"PROJECT NAME [-at N]",
		"add a page",
		"Adds the page last, or Nth with -at (1 is first), and prints its id.",
	},
	{"pages rename", "PAGE NAME", "rename a page", ""},
	{"pages move", "PAGE N", "put a page Nth in its project", "1 is first. Prints the pages in their new order."},
	{
		"pages delete",
		"PAGE [-force]",
		"delete a page",
		`A page with frames is only deleted with -force, and its frames go with it: move FRAME -page
PAGE first keeps one. A project keeps at least one page.`,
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
  designobo new-frame 4 "Sign in B" -right-of 12 -styles 'background: #ffffff'`,
	},
	{
		"tree",
		"FRAME [-node ID] [-depth N] [-state S]",
		"a frame's layer tree, with layer ids",
		`  -node ID      start at this layer instead of the frame's root
  -depth N      how many levels to show, 3 by default
  -state S      show state S`,
	},
	{"html", "FRAME [-node ID] [-state S]", "a frame, or one of its layers, as HTML", ""},
	{
		"write",
		"FRAME [HTML|-] [-into ID [-index N] | -before ID | -after ID | -replace ID] [-state S]",
		"add HTML to a frame, or replace a layer with it",
		`Adds the HTML at the end of the frame unless an option places it, and prints the new layers'
ids. With - or no HTML it reads stdin.

  -into ID      at the end of layer ID (root is the frame's root)
  -index N      with -into, as its Nth child (0 is first)
  -before ID    before layer ID
  -after ID     after layer ID
  -replace ID   in place of layer ID
  -state S      write into state S

Use inline CSS, flex layout and px sizes. Name layers with data-name. Put text in its own
element. CSS variables and floats are not supported. Other frames are components: place one by
name, such as <TaskRow done="true"/>. HTML the canvas can't draw as written is rejected with
what to fix, and nothing is written until it is.

example:
  designobo write 12 <<'HTML'
  <div data-name="Card" style="display: flex; flex-direction: column; gap: 12px; padding: 24px">
    <p style="margin: 0; font: 600 20px/1.2 Inter, sans-serif; color: #111111">Welcome back</p>
  </div>
  HTML`,
	},
	{
		"styles",
		"FRAME ID[,ID...] CSS [-state S]",
		"set CSS on layers",
		`An empty value removes a property, as in 'padding:'. root stands for the frame's root layer.

example:
  designobo styles 12 12-3,12-4 'padding: 24px; background: #ffffff'`,
	},
	{"text", "FRAME ID TEXT [-state S]", "set a text layer's text", ""},
	{"rename", "FRAME ID NAME", "rename a layer", "Renaming the root layer renames the frame."},
	{
		"delete",
		"ID[,ID...] [-state S]",
		"delete anything: a frame, view, note, section, finding, or a layer",
		`A plain id (412) deletes that thing from the page; a layer id (412-5) deletes the layer from
its frame, or from state S. Frames that place a deleted frame as a component draw without it.
Its caption, markers and arrows go with it; a section's frames stay.

example:
  designobo delete 412,415,388-7`,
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
		"add-state",
		"FRAME NAME [-from S]",
		"add a state, such as hover, loading or variant=danger",
		`The state starts as a copy of the frame, or of state S with -from. Edit it with -state NAME
on write, styles, text and delete, and look at it with tree or screenshot -state NAME.`,
	},
	{
		"add-image",
		"PAGE FILE [-x X] [-y Y] [-right-of ID ...] [-w W] [-name NAME]",
		"put a reference image on a page",
		`The image becomes its own frame beside the designs. Prints its id.

  -w W          width in px; the height keeps the image's ratio
  -name NAME    the frame's name, the file name by default` +
		PLACE_HELP,
	},
	{
		"note",
		"PAGE TEXT|- [-w W] [-right-of ID ...]",
		"put words on the board: a title, an idea, a point",
		`A note is text on the canvas, sized to read when the page is zoomed out, without a frame
name or outline. Each line is a paragraph, and a line's start gives it a role:

  # Title       a big title (a page's own title is the title command)
  ## Heading    a heading
  ### Small     a smaller heading
  ^ Eyebrow     a small colored label over a heading
  + Lede        the line under a title that sets the board up
  ! Claim       one big sentence: what the board shows
  = Answer      the plain answer to the question the board asks
  - Point       a bullet point
  > Quiet       a quiet line, for asides and sources
  $ 41% | yardstick
                a big number over what it measures; $ lines in a row sit side by side
  | A | B |     table rows; the first is the head
  @ Start       a marker pill
  ---           a rule

A heading that starts with a step number (## 2a Wrong code) shows the number in grey.

\n in TEXT starts a line. With - it reads stdin. Prints the note's id.

  -w W          width in px, 1440 by default` +
		PLACE_HELP +
		`

example:
  designobo note 4 '^ Variation B\n## Search first\nThe list leads with search.' -below 12`,
	},
	{
		"title",
		"PAGE TEXT|-",
		"give a page its title",
		`The title sits above the top left of everything on the page and stays there as the board
changes. A page has one: title again rewrites it. The first line is the title; later lines take
the roles note gives them, so '= ' adds the answer.

example:
  designobo title 30 'Sign-in review\n= Two of eight people got stuck at the code.'`,
	},
	{"edit-note", "NOTE TEXT|- [-w W]", "rewrite a note or caption", "Takes TEXT as note does."},
	{
		"caption",
		"FRAME TEXT|-",
		"put a caption under a frame",
		`The caption is a note as wide as the frame, under it, that moves with it. A frame has one:
caption again rewrites it. Takes TEXT as note does.

example:
  designobo caption 12 'Variation B: search leads, filters fold into a sheet.'`,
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
  designobo new-section 4 "Checkout" 12,13,14 -text "Three ways to shorten the form."`,
	},
	{
		"section",
		"SECTION [-name N] [-text T] [-add IDS] [-remove IDS] [-as row|column|grid]",
		"change a section: its words, its frames, their layout",
		"It refits round its frames. delete SECTION removes the section and keeps its frames.",
	},
	{
		"arrange",
		"PAGE row|column|grid|flow [ID,ID...] [-per-row N] [-x X] [-y Y] [-root ID]",
		"lay frames out",
		`Frames move with their captions and markers, sections with their frames. They start where
the first is unless -x and -y say. The spacing is set for you.

  row, column   one after another
  grid          rows of -per-row, a square by default
  flow          follows the arrows from the first frame (or -root ID, with no ids): each step
                a column right of the one before, a red or gray dashed arrow's end under the
                step it leaves from, as an error or an aside. Gaps widen where arrows'
                labels need room.

  -lanes "A|B"  with flow, a heading left of each row: the main path, then what fails
  -ends         with flow, a START marker before the first step and END after the last

Lane headings and markers belong to the step beside them: they move with it and into its
section.`,
	},
	{
		"arrow",
		"FROM TO [-label L] [-color C] [-dashed] [-heads H] [-from-side S] [-to-side S]",
		"draw an arrow from one frame, or layer, to another",
		`FROM and TO are frame ids or layer ids (12-7): an arrow from a layer starts at a dot on it,
as a link from a button. Arrows route round frames and follow them when they move. Prints the
arrow's id.

  -label L      words on the line
  -color C      ink (the default), blue, green, red or gray; amber is for pointers
  -dashed       a dashed line
  -heads H      end (default), start, both, none, or dot (a dot at the end)
  -from-side S, -to-side S
                left, right, top or bottom, auto by default

example:
  designobo arrow 12-9 14 -label "Pay" -color green`,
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
		"PAGE FRAME[@STATE][,FRAME[@STATE]...] [-crop X,Y,W,H] [-scale N] [-name N] [-caption T] [-right-of ID ...]",
		"show frames, or their states, on a board page",
		`Makes a frame on PAGE per FRAME that shows it (in STATE) and follows it as it changes. Several
go in a row with the same crop. Prints each view's id. Views go right of what's on PAGE unless
placed.

  -crop X,Y,W,H the part to show, in FRAME's px; all of it by default
  -scale N      enlarge it, so a small part reads on the board
  -name N       its name, FRAME's name and state by default; with several, "A|B"
  -caption T    a caption under the whole row` +
		PLACE_HELP +
		`

examples:
  designobo new-view 30 12@wrong,12@expired -below 31 -caption "2a and 2b: when the code fails"
  designobo new-view 30 14,12 -crop 0,600,800,300 -name "Before|After"`,
	},
	{
		"point",
		"FRAME-LAYER TEXT|- [-side right|left] [-w W]",
		"point a note at a layer",
		`Puts a note beside FRAME, level with the layer, joined to it by an amber line ending in a
dot. It moves with FRAME. On a view, VIEW-N names layer N of the frame it shows. Takes TEXT as
note does.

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
Last it prints the Markdown link that opens the board in the app: give the user that one.

  -only ID,ID   picture these frames (a section, say) up close; the issues are the page's`,
	},
	{
		"open",
		"PROJECT [PAGE]",
		"open the app on a project",
		"Starts this build of the app on the same database, at the project (and page), past onboarding.",
	},
	{
		"add-font",
		"FILE...",
		"install TTF or OTF fonts",
		"Installs them for every project and prints the font-family name to use for each.",
	},
	{
		"comments",
		"PROJECT [-all]",
		"comments the user pinned for you",
		"Lists open comments, or all of them with -all. Make each change, then resolve the comment.",
	},
	{"resolve", "COMMENT NOTE", "resolve a comment, saying what you changed", ""},
	{
		"screenshot",
		"FRAME [-state S] [-o FILE]",
		"render a frame to PNG",
		"Prints the PNG's path, in the temp folder unless -o. Look at it to check your work.",
	},
}

cli_help :: proc(topic: string) -> int {
	if topic == "" {
		fmt.print(CLI_INTRO)
		width := 0
		for t in CLI_TOPICS do width = max(width, len(t.name))
		for t in CLI_TOPICS do fmt.printf("  help %s%s  %s\n", t.name, strings.repeat(" ", width - len(t.name)), t.brief)
		fmt.print(CLI_OUTRO)
		return 0
	}

	for t in CLI_TOPICS {
		if t.name != topic do continue
		fmt.printf("%s\n\nCommands (help COMMAND shows its options):\n", t.body)
		width := 0
		for name in t.cmds do width = max(width, len(name))
		for name in t.cmds {
			c := cli_cmd(name) or_continue
			fmt.printf("  %s%s  %s\n", name, strings.repeat(" ", width - len(name)), c.brief)
		}
		return 0
	}

	n := 0
	for c in CLI_CMDS {
		if c.name != topic && !strings.has_prefix(c.name, strings.concatenate({topic, " "})) do continue

		if n > 0 do fmt.println()
		n += 1

		fmt.printf("designobo %s %s\n", c.name, c.args)
		fmt.printf("  %s\n", c.brief)
		if c.help != "" do fmt.printf("\n%s\n", c.help)
	}

	if n == 0 {
		fmt.eprintf("designobo: no command or topic %q (designobo help lists the topics)\n", topic)
		return 1
	}
	return 0
}

cli_cmd :: proc(name: string) -> (Cli_Cmd, bool) {
	for c in CLI_CMDS do if c.name == name do return c, true
	return {}, false
}

cli_call :: proc(c: Cli_Cmd) -> string {
	args := c.args
	if i := strings.index(args, "[-"); i >= 0 do args = args[:i]
	return strings.trim_space(strings.join({c.name, args}, " "))
}

cli_help_topic :: proc(cmd: string, rest: []string) -> (topic: string, ok: bool) {
	for s, i in rest {
		if s != "--help" && s != "-help" && !(s == "-h" && i == len(rest) - 1) do continue

		if len(rest) > 1 {
			sub := strings.join({cmd, rest[0]}, " ")
			for c in CLI_CMDS do if c.name == sub do return sub, true
		}
		return cmd, true
	}
	return "", false
}

cli_need :: proc(a: Cli_Args, n: int, name: string) -> string {
	if len(a.pos) >= n do return ""

	for c in CLI_CMDS {
		if c.name == name do return fmt.aprintf("usage: designobo %s %s (designobo help %s explains it)", c.name, c.args, c.name)
	}
	return fmt.aprintf("usage: designobo %s", name)
}
