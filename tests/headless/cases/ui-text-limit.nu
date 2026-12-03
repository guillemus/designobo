use ../lib.nu *

start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Card" style="padding:24px;background:#eef;width:352px"><p data-name="Title" style="margin:0;font:20px Inter">Hello</p></div>'
cli text $id $"($id)-2" ("Lorem ipsum " | repeat 1350)
open-project Fz
steps frame:Frame idle dbl:@node:Title^ dbl:@node:Title^ dbl:@node:Title^ wait:300 $"type:('x' | repeat 200)" wait:300 key:escape deselect idle fit idle $"shot:(out)/edited.png"
# 16384 bytes less the 16200 of Lorem ipsum.
expect (cli html $id) ("x" | repeat 184) "the typed text that fits in the text limit was not saved"
expect (steps status) 'toast "A text holds at most 16 KB"' "typing past the text limit was not refused visibly"
steps home open:Fz fit idle $"shot:(out)/reopened.png"
let diff = differing-px $"(out)/edited.png" $"(out)/reopened.png" "[1450x1450+800+240]"
if $diff != "0" { fail $"the canvas changed on reopen \(($diff) pixels): the typed text was shown but not saved" }
