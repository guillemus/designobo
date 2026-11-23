letters=abcdefghij

build_layers() {
	local l k page inner id
	local -a prev cur
	cli_timeout=60
	page=$(project Fuzz)
	for l in 0 1 2 3 4 5 6 7; do
		cur=()
		for k in 0 1 2 3 4 5 6 7 8 9; do
			cur+=("Layer${letters:l:1}${letters:k:1}")
			id=$(frame "$page" "${cur[k]}" 100 40)
			inner=
			for name in "${prev[@]+"${prev[@]}"}"; do inner+="<$name/>"; done
			cli write "$id" "<div style=\"display:flex;padding:1px;background:#ccc\"><p style=\"margin:0\">x</p>$inner</div>" >/dev/null
		done
		prev=("${cur[@]}")
	done
}

fixture layered build_layers
cli_timeout=5
start layered
took=$(steps open:Fuzz fit idle:5 | sed -n 's/^done in \([0-9]*\) ms.*/\1/p')
if ((took >= 4500)); then fail "the app never settled after opening (${took} ms)"; fi
cli ls Fuzz >/dev/null
