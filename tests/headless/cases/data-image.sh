start
page=$(project Fuzz)
id=$(frame "$page" Img 400 300)
png=$(magick -size 1x1 xc:'#ff0000' png:- | base64 | tr -d '\n')
if cli write "$id" "<img src=\"data:image/png;base64,$png\" width=\"200\" height=\"200\" style=\"display:block\">" >/dev/null; then
	open_project Fuzz
	steps idle:10 "shot:$out/x.png" >/dev/null
	red=$(magick "$out/x.png" -fx 'r>0.95 && g<0.05 && b<0.05 ? 1 : 0' -format '%[fx:round(mean*w*h)]' info:)
	if ((red < 10000)); then fail "the data: image wasn't drawn ($red red pixels)"; fi
fi
