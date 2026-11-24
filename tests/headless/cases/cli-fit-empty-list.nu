use ../lib.nu *

start
expect (cli fit ",") "designobo:" "fit with an empty id list should explain the mistake"
