//! resvg behind a C ABI for the renderer (src/render/svgr.odin): parse markup once, rasterise it at
//! any size into premultiplied RGBA.
use resvg::{tiny_skia, usvg};

pub struct Doc {
    tree: usvg::Tree,
}

/// Parses UTF-8 svg markup; `color` (0xRRGGBBAA) is currentColor. Null when it is not an svg.
#[no_mangle]
pub unsafe extern "C" fn svgr_parse(data: *const u8, len: usize, color: u32) -> *mut Doc {
    let bytes = std::slice::from_raw_parts(data, len);
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let opt = usvg::Options {
        style_sheet: Some(format!("svg {{ color: #{color:08x} }}")),
        ..usvg::Options::default()
    };
    match usvg::Tree::from_str(text, &opt) {
        Ok(tree) => Box::into_raw(Box::new(Doc { tree })),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Draws rows y0..y0+rows of the svg scaled to w*h into `out` (w*rows*4 bytes, overwritten), so
/// a large raster can be spread over several frames.
#[no_mangle]
pub unsafe extern "C" fn svgr_render(
    doc: *const Doc,
    w: u32,
    h: u32,
    y0: u32,
    rows: u32,
    out: *mut u8,
) -> bool {
    let doc = &*doc;
    let buf = std::slice::from_raw_parts_mut(out, w as usize * rows as usize * 4);
    buf.fill(0);
    let Some(mut pixmap) = tiny_skia::PixmapMut::from_bytes(buf, w, rows) else {
        return false;
    };
    let size = doc.tree.size();
    let ts = tiny_skia::Transform::from_scale(w as f32 / size.width(), h as f32 / size.height())
        .post_translate(0.0, -(y0 as f32));
    resvg::render(&doc.tree, ts, &mut pixmap);
    true
}

#[no_mangle]
pub unsafe extern "C" fn svgr_free(doc: *mut Doc) {
    if !doc.is_null() {
        drop(Box::from_raw(doc));
    }
}
