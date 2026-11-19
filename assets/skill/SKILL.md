---
name: designobo
description: Design UI screens on the user's Designobo canvas with the designobo command line tool. Use when the user asks to design, mock up or change screens in Designobo, mentions a Designobo project, page or frame, or pastes a "designobo project" reference.
---

# Designobo

Designobo is a desktop design app. Its canvas holds frames, and each frame is an HTML design. The `designobo` command reads and edits the same library the app has open, and the open app updates live.

Run `designobo`. If the command is not found, run `{{designobo}}` instead.

## Make a design

1. Find where to work. Use the project and page the user gave you, or list them:

   ```sh
   designobo projects
   designobo ls PROJECT
   ```

2. Add a frame. It prints the new frame's id:

   ```sh
   designobo new-frame PAGE "Sign in" -w 1440 -h 900 -styles 'background: #ffffff'
   ```

3. Write the design into it from stdin:

   ```sh
   designobo write FRAME <<'HTML'
   <div data-name="Card" style="display: flex; flex-direction: column; gap: 12px; padding: 24px">
     <p style="margin: 0; font: 600 20px/1.2 Inter, sans-serif; color: #111111">Welcome back</p>
   </div>
   HTML
   ```

4. Look at the result, then fix what is wrong:

   ```sh
   designobo screenshot FRAME -o /tmp/frame.png
   ```

## Change a design

```sh
designobo tree FRAME
designobo html FRAME -node ID
designobo styles FRAME ID 'padding: 24px; background: #ffffff'
designobo text FRAME ID 'New label'
designobo write FRAME -replace ID <<'HTML'
<div style="padding: 8px">Replacement</div>
HTML
```

## Organise pages

A project's frames sit on pages. Give each flow or area its own page:

```sh
designobo pages PROJECT
designobo pages new PROJECT "Onboarding" -at 2
designobo pages rename PAGE "Sign up"
designobo pages move PAGE 1
designobo move-frame FRAME PAGE -x 0 -y 0
designobo pages delete PAGE
```

`pages new` prints the new page's id. Places count from 1. `move-frame` moves a frame to another page of the same project, and frames that place it as a component still find it. `pages delete` deletes an empty page at once. A page with frames is only deleted with `-force`, and its frames are deleted too, so first move the frames you want to keep. A project's last page can't be deleted.

## Writing HTML

- Use inline CSS, flex layout and px sizes.
- Name layers with `data-name`.
- Put text in its own element, not beside other elements.
- CSS variables and floats are not supported.
- A rejected write says what to fix, and nothing is written until it is fixed.
- Every frame is also a component. Other frames place it by name, such as `<TaskRow done="true"/>`.

## Comments

The user pins comments on designs. Read them, make the change, then resolve each one:

```sh
designobo comments PROJECT
designobo resolve COMMENT 'What you changed'
```

Run `designobo help` for every command.

Installed by Designobo. The app replaces this file when it updates.
