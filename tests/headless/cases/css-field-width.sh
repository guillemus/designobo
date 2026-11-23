start
page=$(project Fz)
id=$(frame "$page" Frame 800 600)
cli write "$id" '<div data-name="Probe" style="width:200px;height:100px;background:#c33"></div>' >/dev/null
open_project Fz
steps 'click:@frame:Frame' idle 'click:@layer:Probe' idle >/dev/null
for field in Width Height Gap Padding Radius; do
	for v in 2000000 1e39; do
		said=$(steps "click:@$field" key:cmd+a "type:$v" key:enter idle)
		expect_not "$said" "error:" "no $field field in the inspector"
		html=$(cli html "$id")
		expect_not "$html" Inf "$field $v was stored as Inf"
		if grep -oE '[0-9.]+px' <<<"$html" | tr -d px | awk '$1 > 1000000 {bad = 1} END {exit !bad}'; then
			fail "$field $v was stored over 1000000px"
		fi
	done
done
