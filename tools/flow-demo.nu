#!/usr/bin/env nu
use lib.nu repo

const bar = '<div data-name="Bar" style="display: flex; align-items: center; gap: 12px; height: 56px; padding: 0 24px; background: #17171a; border-bottom: 1px solid #2a2a2f"><div style="width: 24px; height: 24px; border-radius: 6px; background: #f26b3a"></div><p style="margin: 0; font: 600 16px/1 Inter; color: #f2f2f3">Lumen</p></div>'

def app [] { $env.DESIGNOBO_BIN? | default ./build/designobo }

def --wrapped cli [...args: string] { ^(app) ...$args }

def id [] { lines | first | split row -r '\s+' | get 1 }

def card [body: string, width: int = 480, bg: string = "#26262b"] {
    $"<div data-name=\"Card\" style=\"display: flex; flex-direction: column; gap: 16px; width: ($width)px; padding: 32px; border-radius: 16px; background: ($bg); border: 1px solid #34343a\">($body)</div>"
}

def heading [text: string, color: string = "#f2f2f3"] {
    $"<p style=\"margin: 0; font: 600 24px/1.2 Inter; color: ($color)\">($text)</p>"
}

def paragraph [text: string, color: string = "#a3a3ab"] {
    $"<p style=\"margin: 0; font: 400 15px/1.5 Inter; color: ($color)\">($text)</p>"
}

def button [text: string, bg: string = "#f26b3a"] {
    $"<div style=\"display: flex; align-items: center; justify-content: center; height: 44px; border-radius: 10px; background: ($bg)\"><p style=\"margin: 0; font: 600 15px/1 Inter; color: #ffffff\">($text)</p></div>"
}

def row [label: string, value: string, color: string = "#8b8b93"] {
    $"<div style=\"display: flex; align-items: center; justify-content: space-between; height: 48px; padding: 0 16px; border-radius: 10px; background: #1f1f23\"><p style=\"margin: 0; font: 500 15px/1 Inter; color: #e4e4e8\">($label)</p><p style=\"margin: 0; font: 500 13px/1 Inter; color: ($color)\">($value)</p></div>"
}

def bar [percent: int, color: string = "#f26b3a"] {
    $"<div style=\"height: 10px; border-radius: 5px; background: #34343a\"><div style=\"width: ($percent)%; height: 10px; border-radius: 5px; background: ($color)\"></div></div>"
}

def tile [bg: string] {
    $"<div style=\"width: 200px; height: 130px; border-radius: 10px; background: ($bg)\"></div>"
}

def main [out: string = build/flow-demo.png] {
    cd $repo
    let project = cli new-project "Flow demo"
        | split row -r '\s+'
        | get 1
        | str replace ',' ''
    let page = cli pages $project | id
    cli pages rename $page Onboarding | ignore

    let screen = {|name: string, body: string, bg: string = "#1c1c1f"|
        let styles = $"background: ($bg); display: flex; flex-direction: column"
        let frame = cli new-frame $page $name -w 1200 -h 750 -styles $styles | id
        let html = $"($bar)\n<div data-name=\"Body\" style=\"display: flex; flex: 1; align-items: center; justify-content: center; padding: 48px\">($body)</div>\n"
        $html | cli write $frame | ignore
        $frame
    }

    let s1 = do $screen "1 · Sign in" (card $"(heading 'Welcome to Lumen')(paragraph 'Your app, as a design library.')(button 'Continue with email')(button 'Continue with Google' '#3a3a41')(button 'Continue with Microsoft' '#3a3a41')")
    let s1a = do $screen "1a · Join team" (card $"(heading 'Your team is already here')(paragraph 'Northwind uses Lumen. Join them to see their library.')(row 'Northwind' '12 people')(button 'Join Northwind')")
    let s2 = do $screen "2 · Link code" (card $"(heading 'Link your code')(paragraph 'Lumen reads your app to find its screens. Nothing leaves GitHub.')(button 'Continue with GitHub' '#2f2f35')" 520)
    let s2a = do $screen "2a · Before GitHub" (card $"(heading 'What GitHub will ask')(row '1. Pick an account' 'you or a team')(row '2. Pick repositories' 'one is enough')(row '3. Install' 'read only')(button 'Open GitHub')" 560)
    let s2b = do $screen "2b · Pending" (card $"(heading 'Waiting for an owner')(paragraph 'An owner of your GitHub team has to approve Lumen. We will email you when they do.')(row 'Request sent' 'just now' '#e0b040')" 560)
    let s2c = do $screen "2c · Approved" (card $"(heading 'Approved')(paragraph 'Ana approved Lumen for northwind. Pick up where you left off.')(button 'Continue')" 520 '#1f2a22')
    let s3 = do $screen "3 · Pick repo" (card $"(heading 'Pick a repository')(row 'northwind/web' 'Import' '#f26b3a')(row 'northwind/mobile' 'Import' '#f26b3a')(row 'northwind/admin' 'Import' '#f26b3a')(row 'northwind/docs' 'Import' '#f26b3a')" 620)
    let s3a = do $screen "3a · Rejected" (card $"(heading 'Not this one yet' '#ff8b7b')(paragraph 'We cannot build northwind/docs: it has no app in it. Nothing was created.')(button 'Choose another' '#3a3a41')" 560 '#2b2020')
    let s4 = do $screen "4 · Configure" (card $"(heading 'Configure')(row 'App' 'apps/web')(row 'Framework' 'Next.js')(row 'Project name' 'Northwind web')(button 'Create')" 620)
    let s4a = do $screen "4a · Pick app" (card $"(heading 'Which app?')(paragraph 'This is a monorepo. Pick the app your customers use.')(row 'apps/web' 'Next.js' '#f26b3a')(row 'apps/admin' 'Vite')(row 'apps/site' 'Astro')" 620)
    let s4b = do $screen "4b · Dependencies" (card $"(heading 'Private packages')(paragraph 'These come from a private registry Lumen cannot reach yet.')(row '@northwind/ui' 'npm.pkg.github.com' '#e0b040')(row '@northwind/icons' 'npm.pkg.github.com' '#e0b040')(button 'Add a token')" 620)
    let s5 = do $screen "5 · Compiling" (card $"(heading 'Setting up your app')(paragraph 'This takes 5 to 10 minutes. Keep the tab open, or come back later.')(bar 40)" 560)
    let s5a = do $screen "5a · Invite team" (card $"(heading 'Invite a developer')(paragraph 'Someone with access to the code finishes the setup.')(row 'dev@northwind.com' 'Invite' '#f26b3a')" 560)
    let s5b = do $screen "5b · Slow" (card $"(heading 'Taking longer than usual' '#1c1c1f')(paragraph 'Found 31 screens so far. We will email you when it is ready.' '#55555c')(bar 70 '#e0b040')" 560 '#ffffff') '#f4f4f5'
    let s5c = do $screen "5c · Paused" (card $"(heading 'Paused on our side' '#1c1c1f')(paragraph 'A problem on our side stopped the build. We are on it and will email you.' '#55555c')(button 'Contact us' '#1c1c1f')" 560 '#ffffff') '#f4f4f5'
    let s6 = do $screen "6 · Ready" (card $"(heading 'Your design library is ready')(paragraph '84 screens, grouped the way your app is.')(button 'Open design library')" 560 '#1f2a22')
    let s7 = do $screen "7 · Design library" $"<div style=\"display: flex; flex-wrap: wrap; gap: 20px; width: 680px\">(tile '#3a3a41')(tile '#f26b3a')(tile '#3a3a41')(tile '#2f4f3a')(tile '#3a3a41')(tile '#4a3a2f')</div>"

    let captions = [
        [$s1 '### 1 Sign in\nEmail, Google or Microsoft. Signing in creates the account.']
        [$s1a '### 1a Join team\nA work email whose team is already here joins them instead of starting again.']
        [$s2 '### 2 Link code\n"Continue with GitHub" leaves to install Lumen there, then comes back here.']
        [$s2a '### 2a Before GitHub\nWhat the GitHub window will ask, step by step, before it opens.']
        [$s2b '### 2b Pending\nAn owner has to approve Lumen on GitHub. They can leave; we email them.']
        [$s2c '### 2c Approved\nThe owner said yes: back to Configure.']
        [$s3 '### 3 Pick repo\nBack from GitHub, their repositories are listed. "Import" picks one.']
        [$s3a '### 3a Rejected\n"Not this one yet": nothing is created, and they can choose another.']
        [$s4 '### 4 Configure\nWhat Lumen found in the repo: the app and its name. "Create" starts the build.']
        [$s4a '### 4a Pick app\nA monorepo: which app their customers use.']
        [$s4b '### 4b Dependencies\nPrivate packages the build cannot reach yet.']
        [$s5 '### 5 Compiling\nSetting up takes 5 to 10 minutes. They can keep the tab open, or come back.']
        [$s5a '### 5a Invite team\nSomeone without access to the code invites a developer by email.']
        [$s5b '### 5b Slow\nTaking longer than usual: we say so, with what we found so far.']
        [$s5c '### 5c Paused\nA problem on our side: paused, and we email them.']
        [$s6 '### 6 Ready\n"Your design library is ready", with one button.']
        [$s7 '### 7 Design library\nEvery screen of their app, live, grouped the way the app is.']
    ]
    for caption in $captions {
        cli caption $caption.0 $caption.1 | ignore
    }

    let arrows = [
        [$s1 $s2 -label Connect]
        [$s2 $s3 -label GitHub]
        [$s3 $s4 -label Select]
        [$s4 $s5 -label Create]
        [$s5 $s6 -label Compiled -dashed]
        [$s6 $s7 -label Open]
        [$s1 $s1a -label "Work email"]
        [$s2 $s2a -label "First time"]
        [$s2 $s2b -label "Needs approval" -color yellow -dashed]
        [$s2b $s2c -label Approved]
        [$s3 $s3a -label Rejected -color red -dashed]
        [$s4 $s4a -label Monorepo]
        [$s4a $s4b -label "Private packages"]
        [$s5 $s5a -label "Invite team"]
        [$s5 $s5b -label Slow -dashed]
        [$s5b $s5c -label Failed -color red -dashed]
    ]
    for arrow in $arrows {
        cli arrow ...$arrow | ignore
    }

    cli arrange $page flow -root $s1 -above $"($s2a),($s5a)" | ignore
    cli board $page -o $out
}
