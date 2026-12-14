#!/usr/bin/env nu
# Screenshots of every UI screen, for comparing two builds: tools/ui-shots.nu BIN OUT [NAME...]

const scenes = {
    dashboard: "idle;shot:OUT/dashboard.png"
    menu: "idle;rclick:@Fidelity loop;wait:200;shot:OUT/menu.png"
    rename: "idle;rclick:@Fidelity loop;wait:100;click:@Rename project;wait:300;shot:OUT/rename.png"
    delete: "idle;rclick:@Fidelity loop;wait:100;click:@Delete project;wait:300;shot:OUT/delete.png"
    palette: "idle;key:cmd+k;wait:300;shot:OUT/palette.png;type:fid;wait:200;shot:OUT/palette-typed.png"
    license: "idle;click:@Get a work license;wait:300;idle;shot:OUT/license.png"
    settings: "idle;key:cmd+,;wait:300;idle;shot:OUT/settings.png"
    editor: "open:Fidelity loop;idle;shot:OUT/editor.png"
    tooltip: "open:Fidelity loop;idle;hover:@Hide sidebar;wait:800;shot:OUT/tooltip.png"
    inspector: "open:Fidelity loop;idle;click:@tab:Layers;click:@layer:Landing;wait:300;idle;shot:OUT/inspector.png"
    picker: "open:Fidelity loop;idle;click:@Pick background color;wait:300;shot:OUT/picker.png"
    fill-picker: "open:Fidelity loop;idle;click:@tab:Layers;click:@layer:Landing;wait:300;idle;click:@Pick fill color;wait:300;idle;shot:OUT/fill-picker.png"
    font-picker: "open:Fidelity loop;idle;select:103-69;wait:300;idle;click:@Font;wait:500;idle;shot:OUT/font-picker.png;click:@Montserrat;wait:200;key:down;key:down;wait:300;idle;shot:OUT/font-picker-keys.png;key:pagedown;wait:300;idle;shot:OUT/font-picker-page.png;key:end;wait:500;idle;shot:OUT/font-picker-end.png"
    images: "open:Fidelity loop;idle;select:103-62;key:shift+2;wait:500;idle;shot:OUT/images.png"
    theme-tab: "open:Fidelity loop;idle;click:@tab:Theme;wait:300;idle;click:@Choose theme;wait:300;click:@Neutral;wait:500;idle;shot:OUT/theme-tab.png"
    options: "open:Fidelity loop;idle;click:@Project options;wait:300;shot:OUT/options.png"
    pages: "open:Fidelity loop;idle;click:@tab:Pages;wait:300;idle;shot:OUT/pages.png"
    toast: "open:Fidelity loop;idle;click:@tab:Layers;click:@layer:Landing;wait:100;key:cmd+c;wait:200;shot:OUT/toast.png"
    onboarding: "idle;key:cmd+k;wait:100;type:welcome;wait:100;key:enter;wait:500;shot:OUT/onboarding.png;key:esc;wait:2500;idle;shot:OUT/onboarding-2.png"
    rise: "idle;key:cmd+k;wait:100;type:welcome;wait:100;key:enter;wait:500;key:enter;wait:8300;shot:OUT/rise.png;wait:400;shot:OUT/rise-2.png"
}

const run_env = {DESIGNOBO_HZ: "60", DESIGNOBO_SIZE: "1440x900", DESIGNOBO_FONTS: "offline"}

def shoot [bin: string, out: string, db_dir: string, name: string] {
    let db = $"($db_dir)/($name).db"
    rm -f $db $"($db)-wal" $"($db)-shm" $"($db).views"
    cp $"($db_dir)/base.db" $db

    let steps = $scenes | get $name | str replace --all OUT $out
    # A home of its own: setup writes into it.
    let home = $"($db_dir)/($name)-home"
    mkdir $home
    let vars = $run_env | merge {HOME: $home, DESIGNOBO_DB: $db, DESIGNOBO_DO: $steps}
    let log = $"($out)/($name).log"
    with-env $vars { ^$bin app o+e> $log } | ignore

    if ($"($out)/($name).png" | path exists) {
        $"ok   ($name)"
    } else {
        let last_words = open --raw $log | lines | last 2 | str join ' '
        $"FAIL ($name): ($last_words)"
    }
}

def main [bin: string, out: string, ...names: string] {
    let bin = $bin | path expand
    let out = $out | path expand
    let db_dir = $"($out)/db"
    mkdir $out
    mkdir $db_dir

    let base = $"($db_dir)/base.db"
    if not ($base | path exists) {
        with-env {DESIGNOBO_DB: $base} { ^$bin seed | ignore }
        ^sqlite3 $base 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore
    }

    let wanted = if ($names | is-empty) {
        $scenes | columns
    } else {
        $names
    }
    let results = $wanted | par-each --threads 6 {|name| shoot $bin $out $db_dir $name }
    $results | sort | each {|result| print $result } | ignore

    rm -rf $db_dir
}
