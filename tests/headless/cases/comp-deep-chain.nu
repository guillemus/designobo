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
    let ids = 0..<$count | each {|i| frame $page (name-of $i) 100 40 }
    for i in 0..<$count {
        let inside = if $i == $count - 1 {
            '<p style="margin:0">leaf</p>'
        } else {
            $"<(name-of ($i + 1))/>"
        }
        cli write ($ids | get $i) $'<div style="padding:1px">($inside)</div>'
    }
}
start deep-chain
open-project Fuzz
