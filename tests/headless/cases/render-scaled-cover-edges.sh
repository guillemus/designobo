# A frame with no background, filled by a scaled instance of a dark screen, has no light outline at
# any zoom: the frame's default white fill must not show at the edges.
start
page=$(project Edges)
dark=$(cli new-frame "$page" Dark -w 1440 -h 900 -x -30000 -y 0 -styles 'background: #1e1f22' | grep -o 'frame [0-9]*' | cut -d' ' -f2)
id=$(cli new-frame "$page" Scaled -w 1080 -h 675 -x 0 -y 0 -styles 'overflow: hidden; position: relative' | grep -o 'frame [0-9]*' | cut -d' ' -f2)
cli write "$id" '<Dark style="position: absolute; left: 0px; top: 0px; transform: scale(0.75); transform-origin: 0 0"/>' >/dev/null
open_project Edges
index=$(steps layers | grep -E '^[0-9]+-0 ' | grep -n "^$id-0 " | cut -d: -f1)
if [[ -z $index || -z $dark ]]; then
	fail "the scaled frame isn't on the page"
	return
fi

light_edge() {
	local scale box w h x y
	scale=$(($(magick identify -format '%w' "$1") / 1440))
	local region=$((1120 * scale))x$((600 * scale))+$((320 * scale))+$((200 * scale))
	box=$(magick "$1" -crop "$region" +repage -fill black +opaque 'rgb(30,31,34)' -format '%@' info:)
	if ! [[ $box =~ ^([0-9]+)x([0-9]+)\+([0-9]+)\+([0-9]+)$ ]]; then
		echo none
		return
	fi
	w=$((BASH_REMATCH[1] + 6)) h=$((BASH_REMATCH[2] + 6)) x=$((BASH_REMATCH[3] - 3)) y=$((BASH_REMATCH[4] - 3))
	magick "$1" -crop "$region" +repage -crop "${w}x${h}+${x}+${y}" +repage \
		-fx 'max(r,max(g,b))>0.215?1:0' -format '%[fx:round(mean*w*h)]' info:
}

steps focus:off move:500,880 >/dev/null
for zoom in 0.11 0.17 0.2 0.25 0.34 0.5; do
	steps "camon:$((index - 1)),$zoom" wait:100 idle "shot:$out/$zoom.png" >/dev/null
	count=$(light_edge "$out/$zoom.png")
	if [[ $count != 0 ]]; then fail "at zoom $zoom the frame's edge has $count light pixels"; fi
done
