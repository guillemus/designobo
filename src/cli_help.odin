package designobo

import "core:fmt"
import "core:strings"

Cli_Cmd :: struct {
	name, args, brief, help: string,
}

CLI_INTRO :: `designobo: an HTML design canvas. A command reads or edits the library the app has open, and
the open app updates live. With no command it opens the app.

Frames are HTML designs (inline CSS, flex layout, px sizes). Ids come from projects, ls and tree.

`

CLI_OUTRO :: `
designobo help COMMAND (or COMMAND --help) shows its options and an example.
The library is $DESIGNOBO_DB, else tmp/dev.db from a checkout's build/, else
~/Library/Application Support/Designobo/library.db. designobo app PATH opens the app on PATH.
`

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
	{"pages", "PROJECT", "a project's pages in order, with frame counts", ""},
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
		`A page with frames is only deleted with -force, and its frames go with it: move-frame first
keeps one. A project keeps at least one page.`,
	},
	{
		"new-frame",
		"PAGE NAME [-w W] [-h H] [-x X] [-y Y] [-styles CSS]",
		"add an empty frame to a page",
		`Prints the frame's id and its root layer's id. It goes right of the page's frames unless -x
and -y place it.

  -w W, -h H    size in px, 1440x900 by default
  -x X, -y Y    position on the page
  -styles CSS   styles for the root layer

example:
  designobo new-frame 4 "Sign in" -w 390 -h 844 -styles 'background: #ffffff'`,
	},
	{
		"tree",
		"FRAME [-node ID] [-depth N] [-state S]",
		"a frame's layer tree, with layer ids",
		`  -node ID      start at this layer instead of the frame's root
  -depth N      how many levels to show, 3 by default
  -state S      show state S`,
	},
	{"html", "FRAME [-node ID]", "a frame, or one of its layers, as HTML", ""},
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
	{"delete", "FRAME ID[,ID...] [-state S]", "delete layers", ""},
	{"delete-frame", "FRAME", "delete a frame", "Frames that place it as a component draw without it."},
	{
		"move-frame",
		"FRAME PAGE [-x X] [-y Y]",
		"move a frame to another page of its project",
		`It goes right of what's on the page unless -x and -y place it. With the frame's own page,
-x and -y move it on that page.`,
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
		"PAGE FILE [-x X] [-y Y] [-w W] [-name NAME]",
		"put a reference image on a page",
		`The image becomes its own frame beside the designs. Prints its id.

  -w W          width in px; the height keeps the image's ratio
  -name NAME    the frame's name, the file name by default`,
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
		for c in CLI_CMDS do width = max(width, len(cli_call(c)))

		for c in CLI_CMDS {
			call := cli_call(c)
			fmt.printf("  %s%s  %s\n", call, strings.repeat(" ", width - len(call)), c.brief)
		}

		fmt.print(CLI_OUTRO)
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
		fmt.eprintf("designobo: unknown command %q (designobo help lists them)\n", topic)
		return 1
	}
	return 0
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
