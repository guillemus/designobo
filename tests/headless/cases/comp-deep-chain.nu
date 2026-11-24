use ../lib.nu *

def name-of [i: int] {
    mut n = $i
    mut s = ""
    loop {
        $s = (char -i (97 + $n mod 26)) + $s
        $n = $n // 26
        if $n == 0 { break }
    }
    $"Chain($s)"
}

fixture deep-chain {
    let n = 500
    let page = project Fuzz
    let ids = 0..<$n | each {|i| frame $page (name-of $i) 100 40 }
    for i in 0..<$n {
        let inside = if $i == $n - 1 { '<p style="margin:0">leaf</p>' } else { $"<(name-of ($i + 1))/>" }
        cli write ($ids | get $i) $'<div style="padding:1px">($inside)</div>'
    }
}
start deep-chain
open-project Fuzz
