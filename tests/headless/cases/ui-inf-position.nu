use ../lib.nu *

start
let page = project Fz
frame $page A
let b = frame $page B
cli write $b '<div style="position: absolute; left: 10px; top: 20px; width: 60px; height: 40px; background: #ff0000"></div>' | ignore
open-project Fz
steps $"select:($b)-1" idle click:@X key:cmd+a type:inf key:enter idle fit idle
let state = steps status
let listed = [(cli ls Fz) (cli html $b)] | str join "\n"
for bad in ["NaN" "Inf"] {
    expect-not $state $bad $"the app shows ($bad) after typing inf in X"
    expect-not $listed $bad $"the database holds ($bad) after typing inf in X"
}
