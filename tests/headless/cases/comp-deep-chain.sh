name_of() {
	local i=$1 s=
	while :; do
		s=$(printf "\\$(printf '%03o' $((97 + i % 26)))")$s
		i=$((i / 26))
		((i == 0)) && break
	done
	echo "Chain$s"
}

build_chain() {
	local n=500 i page
	local -a ids
	page=$(project Fuzz)
	for ((i = 0; i < n; i++)); do ids[i]=$(frame "$page" "$(name_of $i)" 100 40); done
	for ((i = 0; i < n; i++)); do
		if ((i == n - 1)); then
			cli write "${ids[i]}" '<div style="padding:1px"><p style="margin:0">leaf</p></div>' >/dev/null
		else
			cli write "${ids[i]}" "<div style=\"padding:1px\"><$(name_of $((i + 1)))/></div>" >/dev/null
		fi
	done
}

fixture deep-chain build_chain
start deep-chain
open_project Fuzz
