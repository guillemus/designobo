---
name: designobo
description: Design UI screens on the user's Designobo canvas with the designobo command line tool. Use when the user asks to design, mock up or change screens in Designobo, mentions a Designobo project, page or frame, or pastes a "designobo project" reference.
---

# Designobo

Designobo is a desktop design app. Each frame on its canvas is an HTML design. The `designobo` command edits the database the app has open, and the app updates live.

Run `designobo help` first: it lists every command. `designobo help COMMAND` shows one's options and an example. If `designobo` is not found, run `{{designobo}}` instead.

## Work

1. Find the project and page (`projects`, `ls PROJECT`), or use the ones the user gave you.
2. Add a frame with `new-frame`, or find the one to change with `tree`.
3. Write HTML into it with `write`, or change it with `styles`, `text` and `write -replace`.
4. Check it with `screenshot` and look at the PNG. Fix what's wrong.
5. End with a Markdown link to the frames you changed, which opens them in the app: `[Open in Designobo](https://designobo.com/app/open?project=PROJECT&frames=ID,ID)`.

## Compose from what exists

Every frame is a component, placed by name: `<NavRow label="Work"/>`. Build new UI from the project's existing frames rather than rewriting their HTML. When a piece repeats, make it a frame of its own first.

## Comments

The user pins comments on designs. Read them with `comments PROJECT`, make each change, then `resolve COMMENT 'What you changed'`.

Installed by Designobo. The app replaces this file when it updates.
