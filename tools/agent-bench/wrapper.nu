const controls = {"\\": '\\', "'": "\\'", "\n": '\n', "\t": '\t', "\r": '\r'}

def quote [a: string] {
    if $a == "" { return "''" }
    if $a =~ '[\x00-\x1f\x7f]' {
        let escaped = $a | split chars | each {|c|
            if $c in $controls { $controls | get $c } else if $c =~ '[\x00-\x1f\x7f]' {
                $"\\(($c | into binary | into int) | fmt | get octal | str substring 2.. | fill -a r -w 3 -c '0')"
            } else { $c }
        } | str join
        return $"$'($escaped)'"
    }
    $a | str replace --all --regex '([ ''"\\|&;()<>!{}*\[\]?^$`])' '\$1' | str replace --regex '^([~#])' '\$1'
}

export def pass [bin: string, dir: string, args: list<string>] {
    let r = with-env {DESIGNOBO_DB: $"($dir)/canvas.db"} { ^$bin ...$args | complete }
    print --no-newline $r.stdout
    print --no-newline --stderr $r.stderr
    let errors = if $r.exit_code != 0 and $r.stderr != "" {
        $r.stderr | str replace --regex '\n$' '' | lines | each { $"\t! ($in)\n" } | str join
    } else { "" }
    $"($r.exit_code)\t($args | each { quote $in } | str join ' ') \n($errors)" | save --append $"($dir)/calls.log"
    exit $r.exit_code
}
