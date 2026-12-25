use ../lib.nu *

def name-of [i: int] {
    mut left = $i
    mut letters = ""
    loop {
        $letters = (char -i (97 + $left mod 26)) + $letters
        $left = $left // 26
        if $left == 0 { break }
    }
    $"Chain($letters)"
}

fixture deep-chain {
    let count = 500
    let page = project Fuzz
    let ids = cli-batch (0..<$count | each {|i| [new-frame $page (name-of $i) -w 100 -h 40] }) | each { id frame }
    let writes = 0..<$count | each {|i|
        let inside = if $i == $count - 1 {
            '<p style="margin:0">leaf</p>'
        } else {
            $"<(name-of ($i + 1))/>"
        }
        [write ($ids | get $i) $'<div style="padding:1px">($inside)</div>']
    }
    cli-batch $writes | ignore
}
start deep-chain
open-project Fuzz
