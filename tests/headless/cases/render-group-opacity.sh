# A translucent card fades as one layer at every zoom, live and as a picture: its child shows faded
# blue, never the purple of the child blended over the card's red.
start
page=$(project Fade)
id=$(frame "$page" Card 400 200)
cli write "$id" '<div style="margin: 20px; padding: 20px; background: #ef4444; opacity: 0.5"><div style="height: 120px; background: #2563eb"></div></div>' >/dev/null
open_project Fade
index=$(steps layers | grep -E '^[0-9]+-0 ' | grep -n "^$id-0 " | cut -d: -f1)
if [[ -z $index ]]; then
	fail "the card isn't on the page"
	return
fi

near() {
	magick "$1" -fx "abs(r*255-$2)<10 && abs(g*255-$3)<10 && abs(b*255-$4)<10 ? 1 : 0" -format '%[fx:round(mean*w*h)]' info:
}

steps focus:off >/dev/null
for zoom in 0.1 0.25 1; do
	steps "camon:$((index - 1)),$zoom" wait:100 idle "shot:$out/$zoom.png" >/dev/null
	faded=$(near "$out/$zoom.png" 146 177 245)
	purple=$(near "$out/$zoom.png" 142 130 198)
	if [[ $faded == 0 || $purple != 0 ]]; then fail "at zoom $zoom: $faded faded blue px, $purple purple px"; fi
done
