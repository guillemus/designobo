use ../lib.nu *

# The license at launch and in settings: personal use, trial, activating, the fake Polar answers,
# a saved license checked at launch, and removing it.
$env.HL_GPU = "null"
start --seeded

const day_s = 86400

let base = $"((out))/license-base.db"
^cp -c $"($env.HL_ROOT)/seeded.db" $base

let now = date now | into int | $in // 1_000_000_000
let days_ago = {|days| $now - $days * $day_s }
let saved = {|checked|
    $"INSERT OR REPLACE INTO prefs VALUES \('license_key', 'DESIGNOBO-FAKE'), \('license_activation', 'fake'),
        \('license_name', 'Jane Doe'), \('license_email', 'jane@example.com'), \('license_machine', 'Test Mac'),
        \('license_checked', '($checked)');"
}
let attempt = {|name, polar, sql, steps|
    let db = $"((out))/license-($name).db"
    rm -f $db $"($db)-wal" $"($db)-shm"
    ^cp -c $base $db
    if $sql != "" { ^sqlite3 -bail $db $sql }
    let flags = [
        ...(base-flags)
        --db $db
        ...(if $polar != "" { [--fake-polar $polar] } else { [] })
        --null-gpu
        --size 1440x900
        --offline-fonts
        --hz 60
        --virtual-clock
    ]
    let all_steps = $"wait:200;idle;($steps);status"
    let bin = app
    let app_result = ^$bin ...$flags --do $all_steps app o+e>| complete
    let cli_result = ^$bin ...$flags license o+e>| complete
    {
        name: $name
        app: $app_result.exit_code
        cli: $cli_result.exit_code
        said: $"($app_result.stdout)\n($cli_result.stdout)"
    }
}
let pref = {|db, key|
    ^sqlite3 $db $"SELECT value FROM prefs WHERE key = '($key)'" | into int
}
let open = "click:@Commercial trial;idle"
let activate = "click:@License key;type:DESIGNOBO-FAKE;click:@Activate;wait:300;idle"

let attempts = [
    [name, polar, sql, steps];
    [source-build, "", $"INSERT INTO prefs VALUES \('first_seen', '(do $days_ago 31)')", "see:!@Commercial trial;see:!@Trial expired;see:!@banner:Using Designobo at work?;key:cmd+,;idle;see:@Search shortcuts;see:!@License"]
    [personal, ok, "", $"see:!@banner:Using Designobo at work?;($open);see:@Free for personal use;see:@30 days left"]
    [trial-over, ok, $"INSERT INTO prefs VALUES \('first_seen', '(do $days_ago 31)')", "see:@Trial expired;see:@banner:Using Designobo at work?;click:@Not now;idle;see:!@banner:Using Designobo at work?"]
    [activate, ok, "", $"($open);($activate);see:@status:Active · licensed to Jane Doe;click:@Done;idle;see:!@Commercial trial"]
    [wrong-key, wrong-key, "", $"($open);($activate);see:@That key isn't valid"]
    [full, full, "", $"($open);($activate);see:@This key is already on 3 Macs"]
    [busy, busy, "", $"($open);($activate);see:@Polar is busy"]
    [no-network, offline, "", $"($open);($activate);see:@Couldn't reach Polar"]
    [still-active, ok, (do $saved (do $days_ago 2)), "see:!@Commercial trial;key:cmd+,;idle;see:@status:Active · licensed to Jane Doe"]
    [ended, ended, (do $saved (do $days_ago 2)), "see:@License expired;key:cmd+,;idle;see:@Renew to keep using it for work"]
    [offline-15, offline, (do $saved (do $days_ago 15)), "see:@License not checked;key:cmd+,;idle;see:@status:Not checked for 14 days"]
    [offline-3, offline, (do $saved (do $days_ago 3)), "see:!@Commercial trial"]
    [remove, ok, (do $saved $now), "key:cmd+,;idle;click:@Remove from this Mac;wait:300;idle;see:@Free for personal use;key:esc;idle;see:@Commercial trial"]
] | par-each --keep-order {|it| do $attempt $it.name $it.polar $it.sql $it.steps }
for ran in $attempts {
    if $ran.app != 0 {
        fail $"the app of license-($ran.name) exited with ($ran.app): ($ran.said | str substring 0..<300)"
    }
    if $ran.cli != 0 {
        fail $"designobo license, after license-($ran.name), exited with ($ran.cli): ($ran.said | str substring 0..<300)"
    }
}
let of = {|name| $attempts | where {|it| $it.name == $name } | get said.0 }

let log = do $of personal
expect $log 'license Personal' "a new install is personal use"
expect $log 'Commercial trial: 30 days left' "with a 30-day commercial trial"

let log = do $of trial-over
if ((do $pref $"((out))/license-trial-over.db" license_snoozed) < $now) {
    fail "Not now is remembered"
}

let log = do $of activate
expect $log 'license Active' "a key activates"
expect $log 'Licensed to Jane Doe' "and is saved with who it's for"

let log = do $of wrong-key
expect $log 'license Personal' "a wrong key stays personal use"

let log = do $of full
expect $log 'license Personal' "a key on 3 Macs stays personal use"

let log = do $of busy
expect $log 'license Personal' "a rate-limited activation stays personal use"

let log = do $of no-network
expect $log 'license Personal' "activating offline stays personal use"

let log = do $of still-active
expect $log 'license Active' "a license checked 2 days ago is checked again at launch"
if ((do $pref $"((out))/license-still-active.db" license_checked) < $now) {
    fail "and the check is saved"
}

let log = do $of ended
expect $log 'license Ended' "a subscription that ended is noticed at launch"
expect $log 'Ended: the subscription' "and saved"

let log = do $of offline-15
expect $log 'license Offline' "a license not checked for 15 days counts as personal use"

let log = do $of offline-3
expect $log 'license Active' "offline for 3 days stays licensed"

let log = do $of remove
expect $log 'license Personal' "Remove from this Mac takes the license off"
expect $log 'Personal use. Commercial trial' "and forgets it"
