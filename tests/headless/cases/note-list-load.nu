use ../lib.nu *

# A list wraps the same when its page loads, off the main thread, as when it's edited, on it, whatever
# was on screen before.
start --seeded
let text = '## Shopping list\n- Milk from the corner shop, the small bottle with the blue lid\n- Bread, but only if they still have the dark one from this morning\n10. Batteries for the remote control, the thin ones and not the thick ones'

for before in ["Fidelity loop" "Astryx"] {
    let name = $"List after ($before)"
    let page = project $name
    let note = cli note $page $text -w 900 | id note

    open-project $before
    open-project $name
    steps fit idle $"shot:(out)/loaded.png" | ignore
    steps $"select:($note)-0" idle key:enter idle key:escape deselect idle $"shot:(out)/edited.png" | ignore

    let differing = differing-px $"(out)/loaded.png" $"(out)/edited.png" "" | into float
    if $differing > 50 { fail $"a list loaded after ($before) differs from the same list edited in ($differing) px" }
}
