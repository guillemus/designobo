use ../lib.nu *

# Components whose table has its rows straight in it, or with an icon, detached or deleted.
start
let page = project Fz
for part in [
    [name html];
    [Prices '<table><tr><td>x</td></tr></table>']
    [Next '<div><i data-lucide="arrow-right"></i></div><p>after</p>']
] {
    let component = frame $page $part.name
    cli write $component $part.html | ignore
    let host = frame $page $"Host of ($part.name)"
    cli write $host $"<($part.name)/>" | ignore
    expect (cli detach $"($host)-1") detached $"($part.name) can't be detached"

    let other = frame $page $"Second host of ($part.name)"
    cli write $other $"<($part.name)/>" | ignore
    if not (cli-ok delete $component) { fail $"($part.name) can't be deleted while it's placed" }
}
