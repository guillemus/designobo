//! resvg behind a C ABI for the renderer (src/render/svgr.odin): parse markup once, rasterise it at
//! any size into premultiplied RGBA.
use std::panic::{catch_unwind, AssertUnwindSafe};

use resvg::{tiny_skia, usvg};
use tiny_skia::{Rect, Transform};

const REACH: f32 = (1 << 22) as f32;
const OCTAVES: u32 = 32;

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
    match catch_unwind(AssertUnwindSafe(|| usvg::Tree::from_str(text, &opt))) {
        Ok(Ok(tree)) => Box::into_raw(Box::new(Doc { tree })),
        _ => std::ptr::null_mut(),
    }
}

/// Draws rows y0..y0+rows of the svg scaled to w*h into `out` (w*rows*4 bytes, overwritten), so
/// a large raster can be spread over several frames. False, with `out` cleared, when the svg can't
/// be drawn: geometry too large for tiny-skia, or a panic.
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
    let size = doc.tree.size();
    let ts = Transform::from_scale(w as f32 / size.width(), h as f32 / size.height())
        .post_translate(0.0, -(y0 as f32));
    let drawn = catch_unwind(AssertUnwindSafe(|| {
        if !group_fits(doc.tree.root(), ts) {
            return false;
        }
        let Some(mut pixmap) = tiny_skia::PixmapMut::from_bytes(buf, w, rows) else {
            return false;
        };
        resvg::render(&doc.tree, ts, &mut pixmap);
        true
    }));
    if !matches!(drawn, Ok(true)) {
        std::slice::from_raw_parts_mut(out, w as usize * rows as usize * 4).fill(0);
        return false;
    }
    true
}

#[no_mangle]
pub unsafe extern "C" fn svgr_free(doc: *mut Doc) {
    if !doc.is_null() {
        drop(Box::from_raw(doc));
    }
}

fn rect_fits(rect: Rect, ts: Transform) -> bool {
    rect.transform(ts).is_some_and(|r| {
        r.left() >= -REACH && r.top() >= -REACH && r.right() <= REACH && r.bottom() <= REACH
    })
}

fn group_fits(group: &usvg::Group, ts: Transform) -> bool {
    let ts = ts.pre_concat(group.transform());
    group.clip_path().is_none_or(|clip| clip_fits(clip, ts))
        && group.mask().is_none_or(|mask| mask_fits(mask, ts))
        && group.filters().iter().all(|filter| filter_fits(filter, ts))
        && group.children().iter().all(|node| match node {
            usvg::Node::Group(g) => group_fits(g, ts),
            usvg::Node::Path(path) => path_fits(path, ts),
            usvg::Node::Image(image) => match image.kind() {
                usvg::ImageKind::SVG(tree) => group_fits(tree.root(), ts),
                _ => rect_fits(image.bounding_box(), ts),
            },
            usvg::Node::Text(_) => true,
        })
}

fn filter_fits(filter: &usvg::filter::Filter, ts: Transform) -> bool {
    use usvg::filter::Kind;
    rect_fits(filter.rect().to_rect(), ts)
        && filter
            .primitives()
            .iter()
            .all(|primitive| match primitive.kind() {
                Kind::Image(image) => group_fits(image.root(), ts),
                Kind::Turbulence(turbulence) => turbulence.num_octaves() <= OCTAVES,
                _ => true,
            })
}

fn clip_fits(clip: &usvg::ClipPath, ts: Transform) -> bool {
    let ts = ts.pre_concat(clip.transform());
    group_fits(clip.root(), ts) && clip.clip_path().is_none_or(|c| clip_fits(c, ts))
}

fn mask_fits(mask: &usvg::Mask, ts: Transform) -> bool {
    rect_fits(mask.rect().to_rect(), ts)
        && group_fits(mask.root(), ts)
        && mask.mask().is_none_or(|m| mask_fits(m, ts))
}

fn path_fits(path: &usvg::Path, ts: Transform) -> bool {
    let fill = path.fill().map(|fill| fill.paint());
    let stroke = path.stroke().map(|stroke| stroke.paint());
    path.stroke_bounding_box()
        .is_none_or(|bounds| rect_fits(bounds, ts))
        && fill.into_iter().chain(stroke).all(|paint| match paint {
            usvg::Paint::Pattern(pattern) => {
                let ts = ts.pre_concat(pattern.transform());
                rect_fits(pattern.rect().to_rect(), ts) && group_fits(pattern.root(), ts)
            }
            _ => true,
        })
}
