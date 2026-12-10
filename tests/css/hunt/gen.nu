# Writes the edge-matrix fixtures (gen-*.html): every justify × align pair under one condition
# (direction, free space, gap, padding) per fixture, each pair in its own named box.
#   nu tests/css/hunt/gen.nu

const HERE = path self .
const JUSTIFY = [flex-start center flex-end space-between space-around space-evenly]
const ALIGN = [stretch flex-start center flex-end]
const CONTENT = [start center end space-between space-around space-evenly]
const ACONTENT = [start center end space-between]
const COLORS = ["#3b82f6" "#10b981" "#f59e0b"]

def short [v: string] { $v | str replace 'flex-' '' | str replace 'space-' 's' }

def items [prefix: string, sizes: list, shrink: string, cross_size: bool, row: bool] {
	$sizes | enumerate | each {|s|
		let main = if $row { 'width' } else { 'height' }
		let cross = if $row { 'height' } else { 'width' }
		let cross_css = if $cross_size { $'($cross): ($s.item.1)px; ' } else { '' }
		$'<div data-name="($prefix)-($s.index)" style="($main): ($s.item.0)px; ($cross_css)flex-shrink: ($shrink); background: ($COLORS | get $s.index)"></div>'
	} | str join
}

def flex_fixture [dir: string, free: string, gap: int, pad: bool] {
	let row = $dir == 'row'
	# Items: main size, cross size.
	let sizes = [[20 16] [30 24] [25 20]]
	let main = match $free { 'fits' => 120, _ => 50 }
	let cross = match $free { 'fits' => 40, _ => 18 }
	let shrink = match $free { 'shrinks' => '1', _ => '0' }
	let box_css = if $pad { 'padding: 4px 6px 8px 2px; border: 3px solid #0f172a; ' } else { '' }
	let cell = $main + 50
	let rows = $ALIGN | each {|a|
		let boxes = $JUSTIFY | each {|j|
			let name = $'c-(short $j)-(short $a)'
			let size = if $row { $'width: ($main)px; height: ($cross)px' } else { $'width: ($cross)px; height: ($main)px' }
			let kids = items $'i-(short $j)-(short $a)' $sizes $shrink ($a != 'stretch') $row
			$'<div style="display: flex; width: ($cell)px; height: ($cell)px; flex-shrink: 0; padding: 20px"><div data-name="($name)" style="display: flex; flex-direction: ($dir); justify-content: ($j); align-items: ($a); gap: ($gap)px; ($box_css)($size); flex-shrink: 0; background: #e2e8f0">($kids)</div></div>'
		} | str join
		$'<div style="display: flex; flex-shrink: 0">($boxes)</div>'
	} | str join
	let w = $cell * 6
	let h = $cell * 4
	let pad_name = if $pad { 'pad' } else { 'nopad' }
	let file = $HERE | path join $'gen-flex-($dir)-($free)-gap($gap)-($pad_name).html'
	$'<!-- ($w)x($h) -->(char nl)($rows)(char nl)' | save -f $file
}

def grid_fixture [free: string, gap: int] {
	let tracks = match $free { 'fits' => [120 60], _ => [50 30] }
	let cell = $tracks.0 + 50
	let rows = $ACONTENT | each {|a|
		let boxes = $CONTENT | each {|j|
			let tag = $'(short $j)-(short $a)'
			let kids = 0..3 | each {|k| $'<div data-name="g-($tag)-($k)" style="background: ($COLORS | get ($k mod 3))"></div>' } | str join
			$'<div style="display: flex; width: ($cell)px; height: ($cell)px; flex-shrink: 0; padding: 20px"><div data-name="c-($tag)" style="display: grid; grid-template-columns: 30px 40px; grid-template-rows: 20px 14px; justify-content: ($j); align-content: ($a); gap: ($gap)px; width: ($tracks.0)px; height: ($tracks.1)px; flex-shrink: 0; background: #e2e8f0">($kids)</div></div>'
		} | str join
		$'<div style="display: flex; flex-shrink: 0">($boxes)</div>'
	} | str join
	let file = $HERE | path join $'gen-grid-($free)-gap($gap).html'
	$'<!-- ($cell * 6)x($cell * 4) -->(char nl)($rows)(char nl)' | save -f $file
}

def main [] {
	for dir in [row column] {
		for free in [fits overflows shrinks] {
			for gap in [0 10] {
				for pad in [false true] { flex_fixture $dir $free $gap $pad }
			}
		}
	}
	for free in [fits overflows] {
		for gap in [0 10] { grid_fixture $free $gap }
	}
	print $"wrote (glob ($HERE | path join 'gen-*.html') | length) fixtures"
}
