const controls = {"\\": '\\', "'": "\\'", "\n": '\n', "\t": '\t', "\r": '\r'}

def octal [char: string] {
    let code = $char | into binary | into int
    $code | fmt | get octal | str substring 2.. | fill -a r -w 3 -c '0'
}

def escape-char [char: string] {
    if $char in $controls {
        $controls | get $char
    } else if $char =~ '[\x00-\x1f\x7f]' {
        $"\\(octal $char)"
    } else {
        $char
    }
}

def quote [arg: string] {
    if $arg == "" { return "''" }

    if $arg =~ '[\x00-\x1f\x7f]' {
        let escaped = $arg | split chars | each {|char| escape-char $char } | str join
        return $"$'($escaped)'"
    }

    $arg
        | str replace --all --regex '([ ''"\\|&;()<>!{}*\[\]?^$`])' '\$1'
        | str replace --regex '^([~#])' '\$1'
}

def error-lines [stderr: string] {
    $stderr
        | str replace --regex '\n$' ''
        | lines
        | each { $"\t! ($in)\n" }
        | str join
}

export def pass [bin: string, dir: string, args: list<string>] {
    let result = with-env {DESIGNOBO_DB: $"($dir)/canvas.db"} { ^$bin ...$args | complete }
    print --no-newline $result.stdout
    print --no-newline --stderr $result.stderr

    let errors = if $result.exit_code != 0 and $result.stderr != "" {
        error-lines $result.stderr
    } else {
        ""
    }
    let quoted = $args | each {|arg| quote $arg } | str join ' '
    $"($result.exit_code)\t($quoted) \n($errors)" | save --append $"($dir)/calls.log"
    exit $result.exit_code
}
