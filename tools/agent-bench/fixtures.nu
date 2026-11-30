use ../lib.nu [repo rm-db]

def --env fresh [out: string, name: string] {
    let db = $"($out)/($name).db"
    rm-db $db

    let migrations = open --raw $"($repo)/src/db/migrate.odin"
        | parse -r 'migrations := \[\?\]string\{(?<list>[^}]*)\}'
        | get list.0
    let version = $migrations | split row ',' | length
    let schema = open --raw $"($repo)/src/db/schema.sql"
    $"($schema)\nPRAGMA user_version = ($version);\n" | ^sqlite3 $db

    $env.DESIGNOBO_DB = $db
}

def --wrapped id-of [kind: string, ...args: string] {
    ^$env.BENCH_BIN ...$args
        | parse -r $"\(?m)^($kind) \(?<id>\\d+)"
        | get id.0?
        | default ""
}

def --wrapped frame [...args: string] { id-of frame new-frame ...$args }

export def --env main [bin: string, out: string] {
    $env.BENCH_BIN = $bin
    mkdir $out

    fresh $out empty
    ^$bin new-project Studio | ignore

    fresh $out acme
    ^$bin new-project Acme | ignore
    let nav = frame 1 "Nav row" -w 220 -h 40 -styles 'display: flex; flex-direction: row; align-items: center; gap: 10px; padding: 0 12px; border-radius: 8px; background: #ffffff'
    ^$bin write $nav '<div data-name="Active" data-prop="active" hidden style="position: absolute; left: 0; top: 8px; width: 3px; height: 24px; border-radius: 2px; background: #4f46e5"></div><div data-name="Icon" style="width: 16px; height: 16px; border-radius: 4px; background: #c7c9d1"></div><p data-prop="label" style="margin: 0; font: 500 14px/20px Inter, sans-serif; color: #1f2330">Home</p>' | ignore
    ^$bin styles $nav root 'position: relative' | ignore
    let button = frame 1 Button -right-of $nav -w 180 -h 40 -styles 'display: flex; flex-direction: row; align-items: center; justify-content: center; padding: 0 16px; border-radius: 8px; background: #4f46e5'
    ^$bin write $button '<p data-prop="label" style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #ffffff">Save</p>' | ignore
    let danger = frame 1 "Danger button" -right-of $button -w 180 -h 40 -styles 'display: flex; flex-direction: row; align-items: center; justify-content: center; padding: 0 16px; border-radius: 8px; background: #dc2626'
    ^$bin write $danger '<p data-prop="label" style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #ffffff">Delete</p>' | ignore
    let section = id-of section new-section 1 Components $"($nav),($button),($danger)"
    let settings = frame 1 Settings -right-of $section -w 1200 -h 800 -styles 'display: flex; flex-direction: row; background: #f6f7f9'
    r#'<div data-name="Sidebar" style="display: flex; flex-direction: column; gap: 4px; width: 240px; padding: 24px 10px; background: #ffffff; border-right: 1px solid #e4e6eb">
  <NavRow label="Home"/>
  <NavRow label="Projects"/>
  <NavRow label="Settings" active/>
  <NavRow label="Billing"/>
</div>
<div data-name="Content" style="display: flex; flex-direction: column; gap: 24px; flex: 1; padding: 40px">
  <p style="margin: 0; font: 700 28px/36px Inter, sans-serif; color: #111318">Settings</p>
  <div data-name="Card" style="display: flex; flex-direction: column; gap: 16px; padding: 24px; border-radius: 12px; background: #ffffff; border: 1px solid #e4e6eb">
    <p style="margin: 0; font: 600 16px/24px Inter, sans-serif; color: #111318">Workspace</p>
    <p style="margin: 0; font: 400 14px/20px Inter, sans-serif; color: #5b6070">Acme Inc. · 12 members</p>
    <div data-name="Actions" style="display: flex; gap: 12px"><Button label="Save changes"/><DangerButton label="Delete workspace"/></div>
  </div>
</div>
'# | ^$bin write $settings | ignore

    fresh $out notify
    ^$bin new-project Relay | ignore
    let toggle = frame 1 "Toggle row" -w 560 -h 56 -styles 'display: flex; flex-direction: row; align-items: center; justify-content: space-between; padding: 0 16px; background: #ffffff; border-bottom: 1px solid #eceef2'
    ^$bin write $toggle '<p data-prop="label" style="margin: 0; font: 500 14px/20px Inter, sans-serif; color: #1f2330">Email</p><div data-name="Switch" style="position: relative; width: 36px; height: 20px; border-radius: 10px; background: #d5d8de"><div data-name="On" data-prop="on" hidden style="position: absolute; left: 0; top: 0; width: 36px; height: 20px; border-radius: 10px; background: #16a34a"></div><div data-name="Knob" style="position: absolute; left: 2px; top: 2px; width: 16px; height: 16px; border-radius: 8px; background: #ffffff"></div></div>' | ignore
    let section = id-of section new-section 1 Components $toggle
    let notifications = frame 1 Notifications -right-of $section -w 640 -h 520 -styles 'display: flex; flex-direction: column; gap: 16px; padding: 40px; background: #f6f7f9'
    r#'<p style="margin: 0; font: 700 24px/32px Inter, sans-serif; color: #111318">Notifications</p>
<div data-name="List" style="display: flex; flex-direction: column; border-radius: 12px; overflow: hidden; border: 1px solid #eceef2">
  <ToggleRow label="Email" on/>
  <ToggleRow label="Push" on/>
  <ToggleRow label="SMS"/>
  <ToggleRow label="Weekly digest" on/>
  <ToggleRow label="Product news"/>
  <ToggleRow label="Mentions" on/>
</div>
'# | ^$bin write $notifications | ignore

    fresh $out messy
    ^$bin new-project Pulse | ignore
    let messy = frame 1 Notifications -w 1100 -h 720 -styles 'display: flex; flex-direction: row; background: #f6f7f9'
    r#'<div data-name="Sidebar" style="display: flex; flex-direction: column; gap: 4px; width: 220px; padding: 24px 10px; background: #ffffff; border-right: 1px solid #e4e6eb">
  <div style="display: flex; flex-direction: row; align-items: center; gap: 10px; height: 40px; padding: 0 12px; border-radius: 8px"><div style="width: 16px; height: 16px; border-radius: 4px; background: #c7c9d1"></div><p style="margin: 0; font: 500 14px/20px Inter, sans-serif; color: #1f2330">Home</p></div>
  <div style="display: flex; flex-direction: row; align-items: center; gap: 10px; height: 40px; padding: 0 12px; border-radius: 8px"><div style="width: 16px; height: 16px; border-radius: 4px; background: #c7c9d1"></div><p style="margin: 0; font: 500 14px/20px Inter, sans-serif; color: #1f2330">Inbox</p></div>
  <div style="display: flex; flex-direction: row; align-items: center; gap: 10px; height: 40px; padding: 0 12px; border-radius: 8px; background: #eef0ff"><div style="width: 16px; height: 16px; border-radius: 4px; background: #4f46e5"></div><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #1f2330">Notifications</p></div>
  <div style="display: flex; flex-direction: row; align-items: center; gap: 10px; height: 40px; padding: 0 12px; border-radius: 8px"><div style="width: 16px; height: 16px; border-radius: 4px; background: #c7c9d1"></div><p style="margin: 0; font: 500 14px/20px Inter, sans-serif; color: #1f2330">Account</p></div>
</div>
<div data-name="Content" style="display: flex; flex-direction: column; gap: 20px; flex: 1; padding: 40px">
  <p style="margin: 0; font: 700 26px/34px Inter, sans-serif; color: #111318">Notifications</p>
  <div data-name="List" style="display: flex; flex-direction: column; border-radius: 12px; background: #ffffff; border: 1px solid #e4e6eb">
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px; border-bottom: 1px solid #eceef2"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">Email</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">A summary of activity, once a day.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #16a34a"></div></div>
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px; border-bottom: 1px solid #eceef2"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">Push</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">Alerts on this device as they happen.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #16a34a"></div></div>
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px; border-bottom: 1px solid #eceef2"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">SMS</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">Texts for urgent things only.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #d5d8de"></div></div>
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px; border-bottom: 1px solid #eceef2"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">Mentions</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">When someone tags you.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #16a34a"></div></div>
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px; border-bottom: 1px solid #eceef2"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">Weekly digest</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">The week in one email, on Mondays.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #d5d8de"></div></div>
    <div style="display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 14px 20px"><div style="display: flex; flex-direction: column; gap: 2px; flex: 1"><p style="margin: 0; font: 600 14px/20px Inter, sans-serif; color: #111318">Product news</p><p style="margin: 0; font: 400 13px/18px Inter, sans-serif; color: #5b6070">New features, now and then.</p></div><div style="width: 36px; height: 20px; border-radius: 10px; background: #d5d8de"></div></div>
  </div>
</div>
'# | ^$bin write $messy | ignore

    for db in [empty acme notify messy] {
        ^sqlite3 $"($out)/($db).db" 'PRAGMA wal_checkpoint(TRUNCATE);' | ignore
        glob $"($out)/($db).db.views*" | each {|view| rm -rf $view } | ignore
    }
}
