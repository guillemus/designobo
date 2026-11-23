n=2400

build_slots() {
	local page comp
	cli_timeout=120
	page=$(project Fuzz)
	comp=$(frame "$page" Slotty 300 300)
	cli write "$comp" "<div style=\"display:flex;flex-wrap:wrap\">$(seq 0 $((n - 1)) | sed 's|.*|<div data-slot="s&" style="padding:1px"></div>|' | tr -d '\n')</div>" >/dev/null
	frame "$page" SlotHost 1000 1000 >/dev/null
}

fixture slots build_slots
cli_timeout=5
start slots
host=$(cli ls Fuzz | sed -n 's/.*frame \([0-9]*\) "SlotHost".*/\1/p')
cli write "$host" "<div><Slotty>$(seq 0 $((n - 1)) | sed 's|.*|<p slot="s&" style="margin:0">k&</p>|' | tr -d '\n')</Slotty></div>" >/dev/null
open_project Fuzz
took=$(steps idle:5 | sed -n 's/^done in \([0-9]*\) ms.*/\1/p')
if ((took >= 4500)); then fail "the app never settled with the slot host (${took} ms)"; fi
