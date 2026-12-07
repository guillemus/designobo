use ../lib.nu *

# A frame reference on the pasteboard pastes a copy of the frame, though nothing was copied in the app.
start
let page = project Ref
let source = frame $page Source 200 100
cli write $source '<p style="margin:0;font:14px Inter">SRC</p>'
let project_id = sql "SELECT id FROM projects WHERE name = ?" Ref
open-project Ref
let before = sql "SELECT count(*) FROM frames WHERE page = ?" $page
steps $"clip:designobo project: ($project_id)\\npage: Page 1\\nframe: Source\\nframe id: ($source)" wait:200 key:cmd+v wait:300 idle
let after = sql "SELECT count(*) FROM frames WHERE page = ?" $page
if $after != ($before + 1) {
    fail $"pasting a copied frame reference from the pasteboard left ($after) frames, not ($before + 1)"
} else {
    let copy = sql "SELECT id FROM frames WHERE page = ? AND name = 'Source' AND id != ?" $page $source
    expect (cli html ($copy | into string)) "SRC" "the pasted frame lost what the copied frame drew"
}

# A frame that's gone pastes nothing.
steps $"clip:designobo project: ($project_id)\\nframe: Gone\\nframe id: 999999" wait:200 key:cmd+v wait:300 idle
let gone = sql "SELECT count(*) FROM frames WHERE page = ?" $page
if $gone != $after {
    fail "pasting a reference to a frame that's gone made a frame"
}

# An image copied after the reference replaces it on the pasteboard, so the image pastes.
let png = $"(out)/red.png"
^magick -size 2x2 "xc:#ff0000" $png
steps deselect $"clip:designobo project: ($project_id)\\nframe: Source\\nframe id: ($source)" $"clip-image:($png)" wait:200 key:cmd+v wait:300 idle
if (sql "SELECT count(*) FROM frames WHERE page = ? AND name = 'Image'" $page) != 1 {
    fail "a newer image on the pasteboard didn't paste over the frame reference"
}
