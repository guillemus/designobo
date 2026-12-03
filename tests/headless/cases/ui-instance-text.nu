use ../lib.nu *

start
let page = project Fz
let btn = frame $page Btn 300 100
let host = frame $page Host
cli write $btn '<div data-name="Btn" style="padding:20px;background:#fc0"><p data-name="Label" style="margin:0;font:20px Inter">Click me</p></div>'
cli write $host '<div data-name="Wrap" style="padding:20px"><Btn/></div>'
open-project Fz
steps frame:Host idle dbl:@node:Label dbl:@node:Label dbl:@node:Label wait:300 key:cmd+a type:Changed wait:300 key:escape deselect idle fit idle $"shot:(out)/edited.png"
expect (steps status) 'toast "This text is part of a component' "editing a text the instance can't change was not refused visibly"
expect-not ((cli html $host) + (cli html $btn)) Changed "an edit inside an instance changed a design"
steps home open:Fz fit idle $"shot:(out)/reopened.png"
let diff = differing-px $"(out)/edited.png" $"(out)/reopened.png" "[1020x770+1730+545]"
if $diff != "0" { fail $"the canvas changed on reopen \(($diff) pixels): the edit was shown but not saved" }
