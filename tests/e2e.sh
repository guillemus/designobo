#!/usr/bin/env bash
# End to end: a hidden app on a fresh database seeded from the fixtures, driven through real input
# (DESIGNOBO_DO steps), then reopened to check what it saved. Shots land in build/test/e2e. The
# four parts run at once, each on its own database and control port (E2E_PORT and the three after).
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/test/e2e
rm -rf "$out" tmp/e2e.db* tmp/e2e-*.db*
mkdir -p "$out" tmp
export DESIGNOBO_DB=tmp/e2e.db DESIGNOBO_SIZE=1440x900 DESIGNOBO_FONTS=offline
app=${DESIGNOBO_BIN:-./build/designobo}
DESIGNOBO_DB=$DESIGNOBO_DB $app seed >/dev/null

port=${E2E_PORT:-47440}
export SESSION_VIDEO=0
s=tools/session

fails=0
expect() {
	if grep -qF -- "$2" "$1"; then
		echo "ok   $3"
	else
		echo "FAIL $3: no \"$2\" in $1"
		fails=$((fails + 1))
	fi
}

# Landing sits at world -720,-478 in "Fidelity loop"; at the fitted zoom its body is under
# 1100,450 and its headline under 1075,278. The add-page button is at 297,77.
editor() {
	DESIGNOBO_DO="idle;shot:$out/dashboard.png;state;
	open:Fidelity loop;focus:off;fit;idle;shot:$out/editor.png;
	click:1100,450;wait:200;state;
	dbl:1075,278;dbl:1075,278;dbl:1075,278;wait:200;key:cmd+a;type:Hello from the desktop;key:esc;wait:200;state;
	tool:rect;drag:1000,600,1060,640;wait:200;state;
	key:esc;key:esc;key:esc;click:1100,450;wait:200;
	drag:1100,450,950,350,600;wait:200;state;
	key:cmd+z;wait:200;state;
	key:shift+cmd+z;wait:200;
	key:esc;
	key:f;wait:200;state;key:f;
	pan:0,-200,500;zoom:-120,900,450;wait:300;
	shot:$out/edited.png;
	click:297,77;wait:200;state;
	tool:frame;drag:500,300,800,500;wait:200;state;shot:$out/page.png;
	home;wait:200;key:cmd+n;wait:200;state" $app >"$out/run.log" 2>&1

	log=$out/run.log
	expect "$log" 'at dashboard, 10 projects' "dashboard lists the seeded projects"
	expect "$log" 'selection: 103-0' "clicking a frame selects it"
	expect "$log" '103-0 at -1280,-846 size 1440x2092' "dragging moves it"
	expect "$log" 'redo 1' "undo takes the move back"
	expect "$log" 'selection: 103-21' "double clicks descend to the headline"
	expect "$log" 'selection: 103-90' "the rect tool draws a layer and selects it"
	expect "$log" 'page "Page 2" (2 pages), 0 frames' "a new page opens empty"
	expect "$log" 'page "Page 2" (2 pages), 1 frames' "the frame tool draws a frame"
	expect "$log" 'focus true' "F switches to Focus"
	expect "$log" 'at project "Untitled project", page "Page 1" (1 pages), 0 frames' "cmd+N starts an empty project"

	# Reopened: the app comes back to the last project, and the edits are in the file.
	DESIGNOBO_DO="idle;state;home;state;open:Fidelity loop;page:Main;idle;select:103-0;state;layers;
	open:Astryx;frame:Button=variant=destructive;idle;state;shot:$out/state.png" $app >"$out/reopen.log" 2>&1
	log=$out/reopen.log
	expect "$log" 'at project "Untitled project"' "the app reopens the last project"
	expect "$log" 'shows state "variant=destructive"' "a frame shows one of its states"
	expect "$log" 'at dashboard, 11 projects' "the new project was saved"
	expect "$log" '103-0 at -1280,-846' "the move was saved"
	expect "$log" '"Hello from the desktop" (text)' "the text edit was saved"
	expect "$log" '"Rectangle"' "the new layer was saved"

	# An agent's turn through the CLI: add a frame and draw it; the app then shows it.
	cli=$app
	log=$out/cli.log
	{
		$cli ls 3
		$cli html 103 -node 103-21
		$cli new-frame 6 "Agent card" -w 320 -h 120 -styles 'padding: 24px; background: #eef2ff'
	} >"$log" 2>&1
	fid=$(awk '/^frame [0-9]+ "Agent card"/ {print $2}' "$log")
	{
		echo '<p style="font-size:24px;font-weight:600;color:#312e81">Made by an agent</p>' | $cli write "$fid"
		$cli screenshot "$fid" -o "$out/agent.png"
	} >>"$log" 2>&1
	expect "$log" 'frame 103 "Landing"' "the CLI lists frames"
	expect "$log" '>Hello from the desktop</p>' "the edited text is stored as typed"
	expect "$log" 'wrote ' "the CLI writes HTML into a new frame"
	expect "$log" "$out/agent.png" "the CLI draws the frame"
	DESIGNOBO_DO="open:Fidelity loop;page:Main;idle;state;frame:Agent card;layers" $app >"$out/agent.log" 2>&1
	log=$out/agent.log
	expect "$log" '5 frames' "the app shows the agent's frame"
	expect "$log" '"Made by an agent" (text)' "with what the agent wrote"

	cp tests/fixtures/images/49f3dfde67c85afddf600b9f09713f7953d6d3738592c111bf4840ba8728f3e1 "$out/Reference.jpg"
	log=$out/image.log
	DESIGNOBO_DO="open:Untitled project;fit;idle;drop:900,450,$PWD/$out/Reference.jpg;idle;layers;shot:$out/image.png" $app >"$log" 2>&1
	{
		$cli add-image 6 "$PWD/$out/Reference.jpg" -w 400 -name "Agent reference"
		$cli ls 3
	} >>"$log" 2>&1
	expect "$log" '"Reference" at ' "a dropped image lands on the canvas as its own frame"
	expect "$log" '"Agent reference" 400x267' "the CLI adds an image beside the designs"
	expect "$log" '/> image' "ls marks image frames"
	return $fails
}

# A session aimed by name, as an agent drives one (tools/session): a step aiming at nothing fails
# the command.
session() {
	export DESIGNOBO_CONTROL=$((port + 1)) SESSION_ROOT=$out/session SESSION_DB=tmp/e2e-session.db
	log=$out/session-run.log
	{
		$s start e2e
		$s do snapshot "hover:@Fidelity loop" "click:@Star Fidelity" "click:@project:Fidelity loop#1" idle "click:@layer:Landing" state
		$s cli ls 3
		$s do "click:@nothing like this" && echo "missing target passed" || echo "missing target failed the command"
		$s do home idle "hover:@project:Lumen design" "click:@button:Star Lumen design" "hover:@project:Astryx" "click:@button:Star Astryx" idle state
		$s do "down:@project:Astryx" "glide:500,300" "glide:432,251" "up:432,251" wait:300 home idle state
		$s do key:cmd+k "type:astryx button" wait:100 key:enter idle state
		echo "-- back"
		$s do home idle back idle state
		echo "-- forward"
		$s do "key:cmd+]" idle state
		$s do "rclick:@project:Northwind" idle "click:@menuitem:Delete project" idle "click:@button:Delete project" idle state
		$s stop
	} >"$log" 2>&1
	expect "$log" 'project "Fidelity loop"' "a snapshot names what's on screen"
	expect "$log" 'selection: 103-0' "clicks aim at layers by name"
	expect "$log" 'missing target failed the command' "aiming at nothing fails"
	expect "$log" 'favorites: Fidelity loop, Lumen design, Astryx' "starring a project adds it to Favorites"
	expect "$log" 'favorites: Astryx, Fidelity loop, Lumen design' "a favorite dragged onto another takes its place"
	expect "$log" 'selection: 79-0' "⌘K jumps to a frame of another project by a few words of it"
	after() { sed -n "/^-- $1\$/,/^--/p" "$log"; }
	if after back | grep -q 'zoom 2.000' && after back | grep -q 'selection: 79-0'; then echo "ok   back returns to the frame, camera and selection left"; else
		echo "FAIL back"
		fails=$((fails + 1))
	fi
	expect "$log" 'toast "Project deleted"' "a dialog's buttons take clicks"
	if after forward | grep -q 'at dashboard'; then echo "ok   ⌘] goes forward again"; else
		echo "FAIL forward"
		fails=$((fails + 1))
	fi
	return $fails
}

live() {
	export DESIGNOBO_CONTROL=$((port + 2)) SESSION_ROOT=$out/live SESSION_DB=tmp/e2e-live.db
	log=$out/live.log
	{
		$s start live
		$s do "open:Notes v2 — components" page:Components fit idle select:157-0 key:right state
		$s cli text 160 160-3 "Live from an agent"
		$s do wait:150 "frame:Task card" layers state
		for a in A B C; do
			(for i in 1 2 3 4 5 6 7 8; do DESIGNOBO_DB=$SESSION_DB $app write 160 "<i>$a$i</i>" >/dev/null || echo "write $a$i failed"; done) &
		done
		wait
		echo "parallel writes: $(DESIGNOBO_DB=$SESSION_DB $app html 160 | grep -o '<i id=' | wc -l | tr -d ' ')"
		$s do key:cmd+z wait:100 state
		$s stop
	} >"$log" 2>&1
	expect "$log" '"Live from an agent" (text)' "the open app draws an agent's write right away"
	expect "$log" 'undo 1, redo 0' "and keeps the undo of frames the agent left alone"
	expect "$log" 'parallel writes: 24' "agents writing one frame at once lose nothing"
	expect "$log" 'undo 0, redo 1' "undo still works after the agent's writes"
	return $fails
}

pages() {
	export DESIGNOBO_CONTROL=$((port + 3)) SESSION_ROOT=$out/pages SESSION_DB=tmp/e2e-pages.db
	log=$out/pages.log
	{
		$s start pages
		$s do "open:Notes v2 — components" page:Screens fit idle state
		$s cli pages new 8 Flows -at 1
		$s cli pages rename 12 Parts
		$s do wait:100 state snapshot
		$s cli pages move 12 3
		$s do wait:100 snapshot
		$s cli move 161 -page 12
		$s cli move 156 -page 13 -x 0 -y 1200
		$s do wait:100 state layers
		$s do click:1136,454 wait:100 down:1136,454 glide:1000,400
		$s cli pages delete 13 -force
		$s do glide:900,350 wait:100 up:900,350
		$s do wait:100 state
		$s cli html 162 || true
		$s do click:160,113 press:160,149,2 up:160,149 wait:100 snapshot >"$out/pages-quick.log"
		$s do dbl:160,113 wait:100 snapshot >"$out/pages-dbl.log"
		$s do press:160,149,2 up:160,149 wait:100 snapshot >"$out/pages-away.log"
		$s stop
	} >"$log" 2>&1
	expect "$log" 'page "Screens" (3 pages)' "the open app lists a page the CLI adds"
	expect "$log" 'page "Parts" 160,149' "and its name, renamed"
	expect "$log" 'page "Parts" 160,185' "and its place, moved"
	expect "$log" 'page "Screens" (3 pages), 2 frames' "a frame moved away leaves the page and one moved in joins it"
	expect "$log" '156-0 "Nav item" at 0,1200' "where the CLI put it"
	expect "$log" 'page "Parts" (2 pages), 7 frames' "deleting the page on screen opens another"
	expect "$log" 'no frame 162' "and a drag under way doesn't bring its frame back"
	expect "$out/pages-quick.log" 'page "Parts" 160,149' "a quick click on the next page opens it without renaming it"
	expect "$out/pages-dbl.log" 'field "Flows" 160,113 (typing)' "a double click on a page renames it"
	expect "$out/pages-away.log" 'page "Flows" 160,113' "clicking another page ends the rename"
	expect "$out/pages-away.log" 'page "Parts" 160,149' "and doesn't start one there"
	return $fails
}

total=0
pids=()
for part in editor session live pages; do
	$part >"$out/$part.out" 2>&1 &
	pids+=($!)
done
for i in 0 1 2 3; do
	wait "${pids[$i]}" || total=$((total + $?))
done
cat "$out/editor.out" "$out/session.out" "$out/live.out" "$out/pages.out"

echo "shots in $out"
exit $total
