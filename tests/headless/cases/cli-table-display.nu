use ../lib.nu *

# A table shown as a block still has its cells, as in Chrome.
start
let page = project Fz
let written = frame $page Written
cli write $written '<table style="display:block"><tr><td>x</td></tr></table>' | ignore
expect (sql 'SELECT html FROM frames WHERE id = ?' ($written | into int)) '>x<' 'a table shown as a block lost its cell'
