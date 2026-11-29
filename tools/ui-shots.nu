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
    inspector: "open:Fidelity loop;idle;click:@layer:Landing;wait:300;idle;shot:OUT/inspector.png"
    picker: "open:Fidelity loop;idle;click:@Pick background color;wait:300;shot:OUT/picker.png"
    fill-picker: "open:Fidelity loop;idle;click:@layer:Landing;wait:300;idle;click:@Pick fill color;wait:300;idle;shot:OUT/fill-picker.png"
    font-picker: "open:Fidelity loop;idle;select:103-69;wait:300;idle;click:@Font;wait:500;idle;shot:OUT/font-picker.png;click:@Montserrat;wait:200;key:down;key:down;wait:300;idle;shot:OUT/font-picker-keys.png;key:pagedown;wait:300;idle;shot:OUT/font-picker-page.png;key:end;wait:500;idle;shot:OUT/font-picker-end.png"
    images: "open:Fidelity loop;idle;select:103-62;key:shift+2;wait:500;idle;shot:OUT/images.png"
    theme-tab: "open:Fidelity loop;idle;click:@tab:Theme;wait:300;idle;click:@Choose theme;wait:300;click:@Neutral;wait:500;idle;shot:OUT/theme-tab.png"
    options: "open:Fidelity loop;idle;click:@Project options;wait:300;shot:OUT/options.png"
    pages: "open:Fidelity loop;idle;click:@tab:Pages;wait:300;idle;shot:OUT/pages.png"
    toast: "open:Fidelity loop;idle;click:@layer:Landing;wait:100;key:cmd+c;wait:200;shot:OUT/toast.png"
    onboarding: "idle;key:cmd+k;wait:100;type:welcome;wait:100;key:enter;wait:500;shot:OUT/onboarding.png;key:esc;wait:2500;idle;shot:OUT/onboarding-2.png"
    rise: "idle;key:cmd+k;wait:100;type:welcome;wait:100;key:enter;wait:500;key:enter;wait:8300;shot:OUT/rise.png;wait:400;shot:OUT/rise-2.png"
}

def main [bin: string, out: string, ...names: string] {
    let bin = $bin | path expand
    let out = $out | path expand
    mkdir $out
    let db = $"($out)/db"
    mkdir $db
    let base = $"($db)/base.db"
    if not ($base | path exists) {
        with-env {DESIGNOBO_DB: $base} { ^$bin seed | ignore }
        ^sqlite3 $base 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore
    }
    let env_base = {DESIGNOBO_HZ: "60", DESIGNOBO_SIZE: "1440x900", DESIGNOBO_FONTS: "offline"}
    let wanted = if ($names | is-empty) { $scenes | columns } else { $names }

    $wanted | par-each --threads 6 {|name|
        let file = $"($db)/($name).db"
        rm -f $file $"($file)-wal" $"($file)-shm" $"($file).views"
        cp $base $file
        let steps = $scenes | get $name | str replace --all OUT $out
        with-env ($env_base | merge {DESIGNOBO_DB: $file, DESIGNOBO_DO: $steps}) { ^$bin o+e> $"($out)/($name).log" } | ignore
        let shot = $"($out)/($name).png"
        if ($shot | path exists) { $"ok   ($name)" } else { $"FAIL ($name): (open --raw $"($out)/($name).log" | lines | last 2 | str join ' ')" }
    } | sort | each { print $in } | ignore
    rm -rf $db
}
