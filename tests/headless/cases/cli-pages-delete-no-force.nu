use ../lib.nu *

start
let page = project Fuzz
frame $page A
let second = cli pages new Fuzz Second -describe "Second." | parse -r '(?<n>\d+)' | last | get n
let id = frame $second B
cli pages delete $second -force=false
expect (sql "select count(*) from pages where id = ?" $second) 1 "pages delete -force=false deleted the page"
expect (sql "select count(*) from frames where id = ?" $id) 1 "pages delete -force=false deleted the page's frames"
