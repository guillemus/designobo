start
page=$(project Fuzz)
cli pages new Fuzz Other >/dev/null
frame "$page" A 600 400 >/dev/null
b=$(frame "$page" B 600 400)
cli write "$b" '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="T1" style="margin:0;font:600 20px Inter,sans-serif">Hello</p></div>' >/dev/null
open_project Fuzz
steps "page:Page 1" fit "click:@layer:B" wait:100 key:cmd+c wait:100 >/dev/null
steps down:300,100 wait:100 >/dev/null
cli pages delete "$page" -force >/dev/null
steps wait:600 key:cmd+v wait:500 >/dev/null
held=$(steps state)
steps up:300,100 wait:300 idle >/dev/null
state=$(steps state)
pages=$(sqlite3 "$db" "SELECT count(*) FROM pages g JOIN projects p ON p.id = g.project WHERE p.name = 'Fuzz'")
for when in held state; do
	said=${!when}
	expect_not "$said" "invalid node id" "pasting after the page was deleted shows an internal error ($when)"
	expect_not "$said" 'page "Page 1"' "the app still shows the deleted page ($when)"
	expect "$said" "($pages pages)" "the app lists a different number of pages than the database has ($pages, $when)"
	for node in $(grep -o '^  [0-9]*-0' <<<"$said"); do
		if [[ $(sqlite3 "$db" "SELECT count(*) FROM frames WHERE id = ${node%-0}") == 0 ]]; then fail "the app still selects frame $node, which the database doesn't have ($when)"; fi
	done
done
