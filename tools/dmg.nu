#!/usr/bin/env nu
use lib.nu repo

# Packs Designobo.app into a disk image whose window shows assets/dmg/background.png. The icon
# positions match the two boxes drawn on the background.
def main [app: path, dmg: path] {
  let spec = mktemp --tmpdir --suffix .json
  {
    title: "Designobo"
    background: $"($repo)/assets/dmg/background.png"
    icon-size: 112
    text-size: 13
    # The height includes the 32 px title bar above the 400 px background.
    window: {size: {width: 660, height: 432}}
    format: "UDZO"
    contents: [
      {type: "file", path: $app, x: 180, y: 180}
      {type: "link", path: "/Applications", x: 480, y: 180}
    ]
  } | to json | save -f $spec
  ^dmgbuild -s $spec Designobo $dmg
  rm $spec
}
