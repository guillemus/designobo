#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/test/pages
rm -rf "$out" tmp/test-pages.db*
mkdir -p "$out" tmp
export DESIGNOBO_DB=tmp/test-pages.db DESIGNOBO_FONTS=offline
cli=${DESIGNOBO_BIN:-./build/designobo}
$cli seed >/dev/null

fails=0
check() {
	if [ "$1" = "$2" ]; then echo "ok   $3"; else
		printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$3" "$2" "$1"
		fails=$((fails + 1))
	fi
}
has() { if grep -qF -- "$2" <<<"$1"; then echo "ok   $3"; else
	printf 'FAIL %s: no "%s" in\n%s\n' "$3" "$2" "$1"
	fails=$((fails + 1))
fi; }
names() { $cli pages "$1" | sed -E 's/^page [0-9]+ "([^"]*)".*/\1/' | paste -sd, -; }

check "$($cli pages 8)" 'page 12 "Components" 7 frames
page 13 "Screens" 2 frames' "pages lists a project's pages with their frames"
has "$($cli pages 999 2>&1 || true)" "no project 999" "pages of a missing project says so"

flows=$($cli pages new 8 Flows | awk '{print $2}')
check "$(names 8)" "Components,Screens,Flows" "a new page goes last"
drafts=$($cli pages new 8 Drafts -at 1 | awk '{print $2}')
check "$(names 8)" "Drafts,Components,Screens,Flows" "-at 1 puts it first"
has "$($cli pages new 8 X -at 0 2>&1 || true)" '-at "0" is not a place among the pages: 1 is first' "-at counts from 1"
has "$($cli pages new 8 '  ' 2>&1 || true)" "a page needs a name" "a page needs a name"

$cli pages rename "$drafts" "  Old drafts "
check "$(names 8)" "Old drafts,Components,Screens,Flows" "pages rename renames, trimmed"

has "$($cli pages move "$drafts" 3)" "\"Old drafts\"" "pages move prints the new order"
check "$(names 8)" "Components,Screens,Old drafts,Flows" "pages move puts a page Nth"
$cli pages move "$drafts" 99 >/dev/null
check "$(names 8)" "Components,Screens,Flows,Old drafts" "past the end means last"
has "$($cli pages move 999 1 2>&1 || true)" "no page 999 (pages PROJECT lists them)" "a missing page says how to list them"

check "$($cli move-frame 160 "$flows")" "frame 160 \"Task card\" on page $flows \"Flows\" at 0,0" "move-frame moves a frame to an empty page"
check "$($cli move-frame 159 "$flows" -y 40)" "frame 159 \"Top bar\" on page $flows \"Flows\" at 344,40" "next to what's there, unless -x, -y"
check "$($cli move-frame 159 "$flows" -x 10)" "frame 159 \"Top bar\" on page $flows \"Flows\" at 10,40" "on its own page -x moves it and keeps y"
has "$($cli move-frame 159 "$flows" 2>&1 || true)" "is on page $flows already" "moving to its own page says so"
has "$($cli move-frame 159 1 2>&1 || true)" "move-frame moves a frame between pages of its project" "another project's page is refused"
check "$($cli pages 8)" "page 12 \"Components\" 5 frames
page 13 \"Screens\" 2 frames
page $flows \"Flows\" 2 frames
page $drafts \"Old drafts\" 0 frames" "the frames counts follow"

echo '<TaskCard/>' | $cli write 161 >/dev/null
has "$($cli html 161)" '<TaskCard of="160-0"' "a frame on another page still places the moved one"

check "$($cli pages delete "$drafts")" "deleted page $drafts \"Old drafts\", which had no frames" "an empty page deletes at once"
has "$($cli pages delete "$flows" 2>&1 || true)" "page $flows \"Flows\" has 2 frames: 160 \"Task card\", 159 \"Top bar\". pages delete $flows -force" "a page with frames needs -force, and names them"
check "$(names 8)" "Components,Screens,Flows" "and stays until then"
check "$($cli pages delete "$flows" -force)" "deleted page $flows \"Flows\" and its 2 frames: 160 \"Task card\", 159 \"Top bar\"" "-force deletes it with its frames"
check "$(names 8)" "Components,Screens" "the page is gone"
has "$($cli html 160 2>&1 || true)" "no frame 160" "and its frames"
has "$($cli pages delete 6 -force 2>&1 || true)" "page 6 is the only page of project 3, and a project keeps at least one" "a project's last page stays"

has "$($cli pages bogus 2>&1 || true)" "unknown pages command \"bogus\"" "an unknown pages command says which there are"

exit $fails
