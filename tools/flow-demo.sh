#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

cli=${DESIGNOBO_BIN:-./build/designobo}
id() { awk '{print $2; exit}'; }

proj=$($cli new-project "Flow demo" | awk '{print $2}' | tr -d ,)
page=$($cli pages "$proj" | id)
$cli pages rename "$page" "Onboarding" >/dev/null

BAR='<div data-name="Bar" style="display: flex; align-items: center; gap: 12px; height: 56px; padding: 0 24px; background: #17171a; border-bottom: 1px solid #2a2a2f"><div style="width: 24px; height: 24px; border-radius: 6px; background: #f26b3a"></div><p style="margin: 0; font: 600 16px/1 Inter; color: #f2f2f3">Lumen</p></div>'

screen() {
	local name=$1 body=$2 bg=${3:-#1c1c1f} frame
	frame=$($cli new-frame "$page" "$name" -w 1200 -h 750 -styles "background: $bg; display: flex; flex-direction: column" | id)
	$cli write "$frame" >/dev/null <<HTML
$BAR
<div data-name="Body" style="display: flex; flex: 1; align-items: center; justify-content: center; padding: 48px">$body</div>
HTML
	echo "$frame"
}

card() {
	echo "<div data-name=\"Card\" style=\"display: flex; flex-direction: column; gap: 16px; width: ${2:-480}px; padding: 32px; border-radius: 16px; background: ${3:-#26262b}; border: 1px solid #34343a\">$1</div>"
}
h() { echo "<p style=\"margin: 0; font: 600 24px/1.2 Inter; color: ${2:-#f2f2f3}\">$1</p>"; }
t() { echo "<p style=\"margin: 0; font: 400 15px/1.5 Inter; color: ${2:-#a3a3ab}\">$1</p>"; }
button() { echo "<div style=\"display: flex; align-items: center; justify-content: center; height: 44px; border-radius: 10px; background: ${2:-#f26b3a}\"><p style=\"margin: 0; font: 600 15px/1 Inter; color: #ffffff\">$1</p></div>"; }
row() { echo "<div style=\"display: flex; align-items: center; justify-content: space-between; height: 48px; padding: 0 16px; border-radius: 10px; background: #1f1f23\"><p style=\"margin: 0; font: 500 15px/1 Inter; color: #e4e4e8\">$1</p><p style=\"margin: 0; font: 500 13px/1 Inter; color: ${3:-#8b8b93}\">$2</p></div>"; }
bar() { echo "<div style=\"height: 10px; border-radius: 5px; background: #34343a\"><div style=\"width: $1%; height: 10px; border-radius: 5px; background: ${2:-#f26b3a}\"></div></div>"; }
tile() { echo "<div style=\"width: 200px; height: 130px; border-radius: 10px; background: $1\"></div>"; }

s1=$(screen "1 · Sign in" "$(card "$(h 'Welcome to Lumen')$(t 'Your app, as a design library.')$(button 'Continue with email')$(button 'Continue with Google' '#3a3a41')$(button 'Continue with Microsoft' '#3a3a41')")")
s1a=$(screen "1a · Join team" "$(card "$(h 'Your team is already here')$(t 'Northwind uses Lumen. Join them to see their library.')$(row 'Northwind' '12 people')$(button 'Join Northwind')")")
s2=$(screen "2 · Link code" "$(card "$(h 'Link your code')$(t 'Lumen reads your app to find its screens. Nothing leaves GitHub.')$(button 'Continue with GitHub' '#2f2f35')" 520)")
s2a=$(screen "2a · Before GitHub" "$(card "$(h 'What GitHub will ask')$(row '1. Pick an account' 'you or a team')$(row '2. Pick repositories' 'one is enough')$(row '3. Install' 'read only')$(button 'Open GitHub')" 560)")
s2b=$(screen "2b · Pending" "$(card "$(h 'Waiting for an owner')$(t 'An owner of your GitHub team has to approve Lumen. We will email you when they do.')$(row 'Request sent' 'just now' '#e0b040')" 560)")
s2c=$(screen "2c · Approved" "$(card "$(h 'Approved')$(t 'Ana approved Lumen for northwind. Pick up where you left off.')$(button 'Continue')" 520 '#1f2a22')")
s3=$(screen "3 · Pick repo" "$(card "$(h 'Pick a repository')$(row 'northwind/web' 'Import' '#f26b3a')$(row 'northwind/mobile' 'Import' '#f26b3a')$(row 'northwind/admin' 'Import' '#f26b3a')$(row 'northwind/docs' 'Import' '#f26b3a')" 620)")
s3a=$(screen "3a · Rejected" "$(card "$(h 'Not this one yet' '#ff8b7b')$(t 'We cannot build northwind/docs: it has no app in it. Nothing was created.')$(button 'Choose another' '#3a3a41')" 560 '#2b2020')")
s4=$(screen "4 · Configure" "$(card "$(h 'Configure')$(row 'App' 'apps/web')$(row 'Framework' 'Next.js')$(row 'Project name' 'Northwind web')$(button 'Create')" 620)")
s4a=$(screen "4a · Pick app" "$(card "$(h 'Which app?')$(t 'This is a monorepo. Pick the app your customers use.')$(row 'apps/web' 'Next.js' '#f26b3a')$(row 'apps/admin' 'Vite')$(row 'apps/site' 'Astro')" 620)")
s4b=$(screen "4b · Dependencies" "$(card "$(h 'Private packages')$(t 'These come from a private registry Lumen cannot reach yet.')$(row '@northwind/ui' 'npm.pkg.github.com' '#e0b040')$(row '@northwind/icons' 'npm.pkg.github.com' '#e0b040')$(button 'Add a token')" 620)")
s5=$(screen "5 · Compiling" "$(card "$(h 'Setting up your app')$(t 'This takes 5 to 10 minutes. Keep the tab open, or come back later.')$(bar 40)" 560)")
s5a=$(screen "5a · Invite team" "$(card "$(h 'Invite a developer')$(t 'Someone with access to the code finishes the setup.')$(row 'dev@northwind.com' 'Invite' '#f26b3a')" 560)")
s5b=$(screen "5b · Slow" "$(card "$(h 'Taking longer than usual' '#1c1c1f')$(t 'Found 31 screens so far. We will email you when it is ready.' '#55555c')$(bar 70 '#e0b040')" 560 '#ffffff')" '#f4f4f5')
s5c=$(screen "5c · Paused" "$(card "$(h 'Paused on our side' '#1c1c1f')$(t 'A problem on our side stopped the build. We are on it and will email you.' '#55555c')$(button 'Contact us' '#1c1c1f')" 560 '#ffffff')" '#f4f4f5')
s6=$(screen "6 · Ready" "$(card "$(h 'Your design library is ready')$(t '84 screens, grouped the way your app is.')$(button 'Open design library')" 560 '#1f2a22')")
s7=$(screen "7 · Design library" "<div style=\"display: flex; flex-wrap: wrap; gap: 20px; width: 680px\">$(tile '#3a3a41')$(tile '#f26b3a')$(tile '#3a3a41')$(tile '#2f4f3a')$(tile '#3a3a41')$(tile '#4a3a2f')</div>")

$cli caption "$s1" '### 1 Sign in\nEmail, Google or Microsoft. Signing in creates the account.' >/dev/null
$cli caption "$s1a" '### 1a Join team\nA work email whose team is already here joins them instead of starting again.' >/dev/null
$cli caption "$s2" '### 2 Link code\n"Continue with GitHub" leaves to install Lumen there, then comes back here.' >/dev/null
$cli caption "$s2a" '### 2a Before GitHub\nWhat the GitHub window will ask, step by step, before it opens.' >/dev/null
$cli caption "$s2b" '### 2b Pending\nAn owner has to approve Lumen on GitHub. They can leave; we email them.' >/dev/null
$cli caption "$s2c" '### 2c Approved\nThe owner said yes: back to Configure.' >/dev/null
$cli caption "$s3" '### 3 Pick repo\nBack from GitHub, their repositories are listed. "Import" picks one.' >/dev/null
$cli caption "$s3a" '### 3a Rejected\n"Not this one yet": nothing is created, and they can choose another.' >/dev/null
$cli caption "$s4" '### 4 Configure\nWhat Lumen found in the repo: the app and its name. "Create" starts the build.' >/dev/null
$cli caption "$s4a" '### 4a Pick app\nA monorepo: which app their customers use.' >/dev/null
$cli caption "$s4b" '### 4b Dependencies\nPrivate packages the build cannot reach yet.' >/dev/null
$cli caption "$s5" '### 5 Compiling\nSetting up takes 5 to 10 minutes. They can keep the tab open, or come back.' >/dev/null
$cli caption "$s5a" '### 5a Invite team\nSomeone without access to the code invites a developer by email.' >/dev/null
$cli caption "$s5b" '### 5b Slow\nTaking longer than usual: we say so, with what we found so far.' >/dev/null
$cli caption "$s5c" '### 5c Paused\nA problem on our side: paused, and we email them.' >/dev/null
$cli caption "$s6" '### 6 Ready\n"Your design library is ready", with one button.' >/dev/null
$cli caption "$s7" '### 7 Design library\nEvery screen of their app, live, grouped the way the app is.' >/dev/null

arrow() { $cli arrow "$@" >/dev/null; }
arrow "$s1" "$s2" -label "Connect"
arrow "$s2" "$s3" -label "GitHub"
arrow "$s3" "$s4" -label "Select"
arrow "$s4" "$s5" -label "Create"
arrow "$s5" "$s6" -label "Compiled" -dashed
arrow "$s6" "$s7" -label "Open"
arrow "$s1" "$s1a" -label "Work email"
arrow "$s2" "$s2a" -label "First time"
arrow "$s2" "$s2b" -label "Needs approval" -color yellow -dashed
arrow "$s2b" "$s2c" -label "Approved"
arrow "$s3" "$s3a" -label "Rejected" -color red -dashed
arrow "$s4" "$s4a" -label "Monorepo"
arrow "$s4a" "$s4b" -label "Private packages"
arrow "$s5" "$s5a" -label "Invite team"
arrow "$s5" "$s5b" -label "Slow" -dashed
arrow "$s5b" "$s5c" -label "Failed" -color red -dashed

$cli arrange "$page" flow -root "$s1" -above "$s2a,$s5a" >/dev/null
$cli board "$page" -o "${1:-build/flow-demo.png}"
