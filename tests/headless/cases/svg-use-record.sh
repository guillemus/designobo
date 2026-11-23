start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="100" height="100"><defs><rect id="l0" width="10" height="10" fill="red"/><g id="l1"><use href="#l0" x="0" y="0"/><use href="#l0" x="10" y="0"/><use href="#l0" x="20" y="0"/><use href="#l0" x="30" y="0"/><use href="#l0" x="40" y="0"/><use href="#l0" x="50" y="0"/><use href="#l0" x="60" y="0"/><use href="#l0" x="70" y="0"/><use href="#l0" x="80" y="0"/><use href="#l0" x="90" y="0"/></g><g id="l2"><use href="#l1" x="0" y="0"/><use href="#l1" x="0" y="10"/><use href="#l1" x="0" y="20"/><use href="#l1" x="0" y="30"/><use href="#l1" x="0" y="40"/><use href="#l1" x="0" y="50"/><use href="#l1" x="0" y="60"/><use href="#l1" x="0" y="70"/><use href="#l1" x="0" y="80"/><use href="#l1" x="0" y="90"/></g><g id="l3"><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/><use href="#l2" x="0" y="0"/></g><g id="l4"><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/><use href="#l3" x="0" y="0"/></g></defs><use href="#l4"/></svg>' >/dev/null
if [[ ${HEADLESS_RECORD:-0} != 1 ]]; then steps "record:$out/use.mp4" >/dev/null; fi
open_project Fuzz
steps "shot:$out/x.png" >/dev/null
if [[ ${HEADLESS_RECORD:-0} != 1 ]]; then steps stop >/dev/null; fi
red=$(magick "$out/x.png" -fx 'r>0.95 && g<0.05 && b<0.05 ? 1 : 0' -format '%[fx:round(mean*w*h)]' info:)
if ((red < 100000)); then fail "the svg of 10,000 <use> clones wasn't drawn while recording ($red red pixels)"; fi
