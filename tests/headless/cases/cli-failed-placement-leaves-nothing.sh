start
page=$(project Fuzz)
a=$(frame "$page" A)
cli new-section "$page" S "$a" >/dev/null
count() { sqlite3 "$db" "select count(*) from frames"; }
unchanged() {
	local before=$(count)
	"$@" >/dev/null
	if [[ $(count) != "$before" ]]; then fail "failed ${*:1:4} left a frame or note behind"; fi
}
unchanged cli new-frame "$page" G1 -right-of 99999
unchanged cli new-frame "$page" G2 -below 99999
unchanged cli new-frame "$page" G3 -in 99999
unchanged cli note "$page" hi -right-of 99999
findings() { printf '%s | breaks | detail | fix\n' "$a" | cli new-findings "$page" - -right-of 99999; }
unchanged findings
open_project Fuzz
