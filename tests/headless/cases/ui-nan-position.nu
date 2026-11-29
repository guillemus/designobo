use ../lib.nu *

start
let page = project Fz
frame $page A
let b = frame $page B
open-project Fz
steps $"select:($b)-0" idle click:@X key:cmd+a type:nan key:enter idle fit idle
let state = steps status
let listed = cli ls Fz
for bad in ["NaN" "Inf"] {
    expect-not $state $bad $"the app shows ($bad) after typing nan in X"
    expect-not $listed $bad $"the database holds ($bad) after typing nan in X"
}
