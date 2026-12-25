export def bin [] { $env.DESIGNOBO_BIN? | default ./build/designobo }

# What every test runs the app and the CLI with. slot, 0 to 255, is the test's own, so that its
# writes are told to its own app (src/testing.odin, src/notify.odin).
export def test-env [slot: int] {
    let gpu_slots = $env.TMPDIR? | default "/tmp" | path join designobo-gpu
    mkdir $gpu_slots
    {
        DESIGNOBO_SYNC: "off"
        DESIGNOBO_GPU_SLOTS: $gpu_slots
        DESIGNOBO_NOTIFY: (45000 + $slot * 16)
    }
}

def chomp [] { str replace -r '\n+$' '' }

export def --wrapped cli [...args: string] { $in | ^(bin) ...$args | complete | get stdout | chomp }
export def --wrapped cli-all [...args: string] { $in | ^(bin) ...$args o+e>| complete | get stdout | chomp }
export def --wrapped cli-err [...args: string] { $in | ^(bin) ...$args | complete | get stderr | chomp }

export def field [n: int = 2, line: int = 1]: string -> string {
    lines
        | get -o ($line - 1)
        | default ""
        | str trim
        | split row -r '\s+'
        | get -o ($n - 1)
        | default ""
}

export def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
}

def --env failed [text: string] {
    print $"FAIL ($text)"
    $env.FAILS = ($env.FAILS? | default 0) + 1
}

export def --env is [cond: bool, what: string] {
    if $cond {
        print $"ok   ($what)"
    } else {
        failed $what
    }
}

export def --env check [got, want, what: string] {
    if ($got | into string) == ($want | into string) {
        print $"ok   ($what)"
    } else {
        failed $"($what)\n  want: ($want)\n  got:  ($got)"
    }
}

export def --env has [text: string, needle: string, what: string] {
    if ($text | str contains $needle) {
        print $"ok   ($what)"
    } else {
        failed $"($what): no \"($needle)\" in\n($text)"
    }
}

export def --env lacks [text: string, needle: string, what: string] {
    if not ($text | str contains $needle) {
        print $"ok   ($what)"
    } else {
        failed $"($what): \"($needle)\" in\n($text)"
    }
}

export def fails [] { $env.FAILS? | default 0 }
