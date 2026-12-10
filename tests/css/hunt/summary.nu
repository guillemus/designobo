# Runs the CSS test on hunt fixtures and sums up what differs from Chrome.
#   nu tests/css/hunt/summary.nu [prefix]   (prefix defaults to hunt/)
# Writes the full log to build/css/hunt.log and prints one row per fixture with boxes off.

const ROOT = path self ../../..

def main [prefix: string = "hunt/"] {
	cd $ROOT
	^node tests/css/chrome.mjs $prefix o+e> /dev/null
	let log = do -i { ^./build/css-test $prefix } | complete | get stdout
	mkdir build/css
	$log | save -f build/css/hunt.log

	mut rows: list<any> = []
	mut current: any = null
	for line in ($log | lines) {
		let head = $line | parse --regex '^\[\s*\d+/\d+\s+[\d.]+s\]\s+\S+\s+(?<name>\S+)\s+(?<rest>.*)$'
		if ($head | is-not-empty) {
			if $current != null { $rows = $rows | append $current }
			$current = {name: ($head.0.name | str replace 'hunt/' ''), boxes: 0, worst: 0.0, warnings: 0, error: ''}
			continue
		}
		if $current == null { continue }
		let box = $line | parse --regex '\. box (?<b>\S+): chrome x (?<cx>\S+) y (?<cy>\S+) w (?<cw>\S+) h (?<ch>\S+), canvas x (?<gx>\S+) y (?<gy>\S+) w (?<gw>\S+) h (?<gh>\S+)'
		if ($box | is-not-empty) {
			let b = $box.0
			let d = [([$b.cx $b.gx] | into float | $in.0 - $in.1 | math abs) ([$b.cy $b.gy] | into float | $in.0 - $in.1 | math abs) ([$b.cw $b.gw] | into float | $in.0 - $in.1 | math abs) ([$b.ch $b.gh] | into float | $in.0 - $in.1 | math abs)] | math max
			$current = $current | update boxes ($current.boxes + 1) | update worst ([$current.worst $d] | math max)
		} else if ($line | str contains '. box ') {
			$current = $current | update boxes ($current.boxes + 1) | update worst 999.0
		} else if ($line | str contains 'write_html:') {
			$current = $current | update warnings ($current.warnings + 1)
		} else if ($line =~ '^      [a-z]' and not ($line | str contains 'not in baseline') and not ($line | str contains 'images:')) {
			$current = $current | update error ($line | str trim)
		}
	}
	if $current != null { $rows = $rows | append $current }

	let off = $rows | where {|r| $r.boxes > 0 or $r.error != '' }
	print $"($rows | length) fixtures, ($off | length) differ from Chrome, ($rows | where warnings > 0 | length) with warnings"
	$rows | to json | save -f build/css/hunt.json
	print "boxes\tworst\twarns\tfixture"
	$off | sort-by worst -r | each {|r| $"($r.boxes)\t($r.worst)\t($r.warnings)\t($r.name) ($r.error | str substring 0..100)" } | str join "\n" | print
}
