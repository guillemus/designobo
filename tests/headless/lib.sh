export LC_ALL=en_US.UTF-8
app=${DESIGNOBO_BIN:-$PWD/build/designobo}
step_timeout=${HEADLESS_STEP_TIMEOUT:-20}
cli_timeout=${HEADLESS_CLI_TIMEOUT:-10}
app_pid=

fail() {
	printf '%s\n' "$*" >>"$out/failures"
}

log() {
	printf '%s\n' "$*" >>"$out/steps.log"
}

launch() {
	DESIGNOBO_DB=$db DESIGNOBO_CONTROL=$port DESIGNOBO_SIZE=1440x900 DESIGNOBO_FONTS=offline DESIGNOBO_HZ=60 \
		"$app" >>"$out/app.log" 2>&1 &
	app_pid=$!
	disown "$app_pid"
	local first=idle
	if [[ ${HEADLESS_RECORD:-0} == 1 && ! -f $out/video.mp4 ]]; then first="record:$out/video.mp4"; fi
	if ! do_steps idle "$first" >/dev/null; then
		fail "the app didn't start"
		return 1
	fi
}

start() {
	local from=$base
	if [[ -n ${1:-} ]]; then from=$fixtures/$1.db; fi
	rm -f "$db" "$db"-wal "$db"-shm "$db".views*
	cp -c "$from" "$db" 2>/dev/null || cp "$from" "$db"
	launch
}

fixture() {
	local name=$1 build=$2 key
	key=$(shasum "$case_file" | cut -c1-12)
	local path=$fixtures/$name.db
	if [[ -f $path && $(cat "$path.key" 2>/dev/null) == "$key" ]]; then return; fi
	local keep_db=$db
	db=$path.building
	rm -f "$db"*
	cp -c "$base" "$db" 2>/dev/null || cp "$base" "$db"
	"$build"
	sqlite3 "$db" 'PRAGMA wal_checkpoint(TRUNCATE)' >/dev/null
	mv "$db" "$path"
	rm -f "$db"-wal "$db"-shm "$db".views*
	echo "$key" >"$path.key"
	db=$keep_db
}

do_steps() {
	local reply=$out/reply.$$.$RANDOM status=0 waited=0
	if ! alive; then
		log "\$ steps $* (the app is gone)"
		return 1
	fi
	DESIGNOBO_CONTROL=$port "$app" ctl "$@" >"$reply" 2>&1 &
	local ctl_pid=$!
	while kill -0 "$ctl_pid" 2>/dev/null; do
		if ! alive; then
			kill "$ctl_pid" 2>/dev/null
			status=1
			break
		fi
		if ((waited >= step_timeout * 20)); then
			kill "$ctl_pid" 2>/dev/null
			fail "steps took over ${step_timeout}s: $*"
			status=124
			break
		fi
		sleep 0.05
		waited=$((waited + 1))
	done
	if [[ $status == 0 ]]; then
		wait "$ctl_pid"
		status=$?
	fi
	log "\$ steps $*"
	log "$(cat "$reply")"
	if grep -q "^error: " "$reply"; then
		fail "a step failed: $(grep -m1 "^error: " "$reply" | cut -c1-200)"
	fi
	cat "$reply"
	rm -f "$reply"
	return $status
}

steps() {
	do_steps "$@"
}

cli() {
	local said status said_file=$out/cli.$$.$RANDOM
	env -u DESIGNOBO_CONTROL DESIGNOBO_DB="$db" timeout "$cli_timeout" "$app" "$@" >"$said_file" 2>&1
	status=$?
	said=$(cat "$said_file")
	rm -f "$said_file"
	if [[ $status == 124 ]]; then strays; fi
	log "\$ designobo $(printf '%q ' "$@" | cut -c1-300)"
	log "$(printf '%s' "$said" | cut -c1-2000)"
	if [[ ${HEADLESS_RECORD:-0} == 1 ]] && alive; then
		steps "note:\$ designobo $(printf '%s ' "$@" | cut -c1-120)" >/dev/null
		steps "caption:designobo $(printf '%s ' "$@" | cut -c1-80) → $(head -1 <<<"$said" | cut -c1-120)" wait:900 caption: >/dev/null
	fi
	printf '%s\n' "$said"
	case $status in
	124) fail "designobo $1 took over ${cli_timeout}s" ;;
	13[0-9] | 14[0-9]) fail "designobo $1 crashed ($status): $(printf '%s' "$said" | grep -m1 -E 'Bounds|panic|Invalid|unwrap' | cut -c1-200)" ;;
	esac
	return $status
}

project() {
	cli new-project "$1" | grep -o 'page [0-9]*' | head -1 | cut -d' ' -f2
}

frame() {
	cli new-frame "$1" "$2" -w "${3:-400}" -h "${4:-300}" | grep -o 'frame [0-9]*' | head -1 | cut -d' ' -f2
}

open_project() {
	local tries said
	for tries in 1 2 3 4 5 6 7 8 9 10; do
		said=$(steps "open:$1" fit idle)
		if ! grep -q "^no project" <<<"$said"; then return 0; fi
		steps wait:100 >/dev/null
	done
	fail "the app never listed project \"$1\""
	return 1
}

expect() {
	if ! grep -qF -- "$2" <<<"$1"; then fail "${3:-expected \"$2\"}"; fi
}

expect_not() {
	if grep -qF -- "$2" <<<"$1"; then fail "${3:-unexpected \"$2\"}"; fi
}

alive() {
	local stat
	stat=$(ps -o stat= -p "${app_pid:-0}" 2>/dev/null)
	[[ -n $stat && $stat != Z* ]]
}

magenta() {
	magick "$1" -fx 'r>0.98 && g<0.02 && b>0.98 ? 1 : 0' -format '%[fx:round(mean*w*h)]' info: 2>/dev/null
}

strays() {
	local pid
	for pid in $(pgrep -f designobo); do
		if [[ $pid != "${app_pid:-}" ]] && ps eww -p "$pid" 2>/dev/null | grep -qF "DESIGNOBO_DB=$db "; then
			kill -9 "$pid" 2>/dev/null
		fi
	done
}

gone() {
	local tries=0
	while alive && ((tries < 100)); do
		sleep 0.05
		tries=$((tries + 1))
	done
	if alive; then kill "$app_pid" 2>/dev/null; fi
}

finish() {
	if ! alive; then
		fail "the app died: $(grep -m1 -E 'panicked|Bounds|Invalid|fault|unwrap' "$out/app.log" | cut -c1-200)"
	else
		local settled ms
		settled=$(steps idle:5)
		ms=$(grep -o 'done in [0-9]* ms' <<<"$settled" | grep -o '[0-9]*' | tail -1)
		if [[ -z $ms || $ms -ge 4500 ]]; then fail "the app didn't settle within 5s"; fi

		local state counted
		state=$(steps state)
		if [[ $state =~ at\ project\ \"([^\"]*)\",\ page\ \"([^\"]*)\"\ \([0-9]+\ pages\),\ ([0-9]+)\ frames ]]; then
			counted=$(sqlite3 "$db" "SELECT count(*) FROM frames f JOIN pages g ON g.id = f.page JOIN projects p ON p.id = g.project
				WHERE p.name = '${BASH_REMATCH[1]//\'/\'\'}' AND g.name = '${BASH_REMATCH[2]//\'/\'\'}'")
			if [[ $counted != "${BASH_REMATCH[3]}" ]]; then
				fail "the app shows ${BASH_REMATCH[3]} frames on page \"${BASH_REMATCH[2]}\", the database has $counted"
			fi
		fi
		if [[ ${HEADLESS_RECORD:-0} == 1 ]]; then steps stop >/dev/null 2>&1; fi
		steps quit >/dev/null 2>&1
		gone
	fi

	local doctor
	doctor=$(env -u DESIGNOBO_CONTROL DESIGNOBO_DB="$db" timeout "$cli_timeout" "$app" doctor 2>&1)
	log "\$ designobo doctor"
	log "$doctor"
	if [[ $doctor != ok:* ]]; then fail "doctor: $(head -3 <<<"$doctor" | cut -c1-200 | tr '\n' ';')"; fi

	launch >/dev/null 2>&1
	if alive; then
		steps idle:5 >/dev/null
		if ! alive; then fail "the app crashes when reopened"; fi
	else
		fail "the app crashes when reopened"
	fi
	if alive; then
		steps quit >/dev/null 2>&1
		gone
	fi
	if [[ -n $app_pid ]] && kill -0 "$app_pid" 2>/dev/null; then kill "$app_pid" 2>/dev/null; fi
	strays
}
