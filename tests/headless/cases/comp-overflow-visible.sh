# A component written overflow: hidden stops clipping where its instance writes overflow: visible.
start
page=$(project Overflow)
comp=$(cli new-frame "$page" Clipped -w 120 -h 40 -styles 'overflow: hidden; position: relative; background: #ffffff' | grep -o 'frame [0-9]*' | cut -d' ' -f2)
cli write "$comp" '<div style="position: absolute; left: 100px; top: 20px; width: 60px; height: 40px; background: #ff0000"></div>' >/dev/null
screen=$(frame "$page" Screen 400 200)
cli write "$screen" '<div style="display: flex; gap: 100px; padding: 20px"><Clipped style="overflow: visible"/><Clipped style="overflow-x: visible; overflow-y: visible"/></div>
<div style="padding: 20px"><Clipped/></div>' >/dev/null
cli screenshot "$screen" -o "$out/screen.png" >/dev/null
scale=$(($(magick identify -format '%w' "$out/screen.png") / 400))

red() {
	local s=$scale
	magick "$out/screen.png" -crop "$(($1 * s))x$(($2 * s))+$(($3 * s))+$(($4 * s))" +repage \
		-fx 'r>0.9 && g<0.1 && b<0.1 ? 1 : 0' -format "%[fx:round(mean*w*h/$((s * s)))]" info: 2>/dev/null
}
for x in 120 340; do
	count=$(red 60 40 "$x" 40)
	if [[ $count != 2400 ]]; then fail "an overflow: visible instance shows $count of 2400 red px at x $x"; fi
done
count=$(red 60 40 120 120)
if [[ $count != 400 ]]; then fail "a plain instance shows $count of 400 red px: it should still clip"; fi
