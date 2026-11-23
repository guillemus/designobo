start
page=$(project Fz)
frame "$page" Frame >/dev/null
open_project Fz
steps 'click:@New page' idle >/dev/null
before=$(steps state | grep '^camera')
steps key:shift+1 wait:300 key:shift+1 wait:300 key:shift+1 wait:300 idle >/dev/null
after=$(steps state | grep '^camera')
state=$(steps state)
expect "$state" "2 pages" "the new page wasn't added"
if [[ $before != "$after" ]]; then fail "fit on an empty page moved the camera: $before -> $after"; fi
