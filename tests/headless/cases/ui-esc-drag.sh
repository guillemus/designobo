start
page=$(project Fz)
id=$(frame "$page" Frame)
cli write "$id" '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="Title" style="margin:0;font:20px Inter">Hello world</p></div>' >/dev/null
open_project Fz
before=$(cli ls Fz | grep "frame $id")
steps down:880,650 wait:300 glide:900,670 wait:300 glide:960,710 wait:500 key:esc wait:500 up:960,710 idle >/dev/null
after=$(cli ls Fz | grep "frame $id")
expect "$after" "$(grep -o 'at [-0-9.]*,[-0-9.]*' <<<"$before")" "Esc during a drag should put the frame back: $before -> $after"
