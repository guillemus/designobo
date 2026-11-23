start
page=$(project Fuzz)
frame "$page" A >/dev/null
second=$(cli pages new Fuzz Second | grep -o '[0-9][0-9]*' | tail -1)
id=$(frame "$second" B)
cli pages delete "$second" -force=false >/dev/null
expect "$(sqlite3 "$db" "select count(*) from pages where id = $second")" 1 "pages delete -force=false deleted the page"
expect "$(sqlite3 "$db" "select count(*) from frames where id = $id")" 1 "pages delete -force=false deleted the page's frames"
