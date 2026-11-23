start
page=$(project Fz)
id=$(frame "$page" Frame)
cli write "$id" '<div data-name="Card" style="display:flex;flex-direction:column;gap:12px;padding:24px;background:#eef"><p data-name="Title" style="margin:0;font:20px Inter">Hello world</p><div data-name="Row" style="display:flex;gap:8px"><div data-name="Box1" style="width:60px;height:60px;background:#f00"></div></div></div>' >/dev/null
open_project Fz
steps "select:$id-3" wait:500 key:cmd+x idle >/dev/null
expect_not "$(cli tree "$id")" Row "cut should remove the layer"
