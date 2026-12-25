#!/usr/bin/env nu
# Runs a command that draws once a GPU slot is free, for what isn't Nu: tools/gpu-slot.nu COMMAND ARGS...
use lib.nu with-gpu-slot

def --wrapped main [...cmd: string] {
    let ran = with-gpu-slot ...$cmd
    print --no-newline $ran.stdout
    print --no-newline --stderr $ran.stderr
    exit $ran.exit_code
}
