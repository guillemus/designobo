use ../lib.nu *

# Two instances of a component with a form control each take the letter spacing of where they are.
start
let page = project Fz
let field = frame $page Pick 300 60
cli write $field '<textarea cols="10" rows="1" style="border:0;padding:0;background:#fff;font:700 40px Inter">HHH</textarea>' | ignore
let host = frame $page Host 400 300
cli write $host '<div style="letter-spacing:0px"><Pick/></div><div style="letter-spacing:20px"><Pick/></div>' | ignore
let alone = frame $page Alone 400 300
cli write $alone '<div style="letter-spacing:0px"><Pick/></div>' | ignore

for id in [$host $alone] { cli screenshot $id -o $"(out)/($id).png" | ignore }
let diff = differing-px $"(out)/($host).png" $"(out)/($alone).png" "[600x100+0+0]"
if $diff != "0" { fail $"the first field draws ($diff) px differently once another is under it" }
