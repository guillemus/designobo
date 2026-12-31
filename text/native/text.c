// What the text engine does with FreeType, HarfBuzz, SheenBidi and libunibreak, all built from deps/
// (deps/build.nu). Their headers aren't in the repo, so what is used of them is declared here, as dui's
// bindings do. Handles are pointers as u64, 0 for none.

#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

// FreeType.

typedef struct { long x, y; } FT_Vector;
typedef struct { long xx, xy, yx, yy; } FT_Matrix;

typedef struct {
    uint16_t n_contours, n_points;
    FT_Vector *points;
    uint8_t *tags;
    uint16_t *contours;
    int flags;
} FT_Outline;

typedef struct {
    void *library, *face, *next;
    unsigned glyph_index;
    void *generic[2];
    long metrics[8];
    long linear_hori_advance, linear_vert_advance;
    FT_Vector advance;
    uint32_t format;
    uint8_t bitmap[40];
    int bitmap_left, bitmap_top;
    FT_Outline outline;
} FT_GlyphSlot;

typedef struct {
    long num_faces, face_index, face_flags, style_flags, num_glyphs;
    const char *family_name, *style_name;
    int num_fixed_sizes;
    void *available_sizes;
    int num_charmaps;
    void *charmaps;
    void *generic[2];
    long bbox[4];
    uint16_t units_per_em;
    int16_t ascender, descender, height;
    int16_t max_advance_width, max_advance_height;
    int16_t underline_position, underline_thickness;
    FT_GlyphSlot *glyph;
} FT_FaceRec;
typedef FT_FaceRec *FT_Face;

typedef struct {
    const char *name;
    long minimum, def, maximum;
    unsigned long tag;
    unsigned strid;
} FT_Var_Axis;

typedef struct {
    unsigned num_axis, num_designs, num_namedstyles;
    FT_Var_Axis *axis;
    void *namedstyle;
} FT_MM_Var;

typedef struct {
    int (*move_to)(const FT_Vector *, void *);
    int (*line_to)(const FT_Vector *, void *);
    int (*conic_to)(const FT_Vector *, const FT_Vector *, void *);
    int (*cubic_to)(const FT_Vector *, const FT_Vector *, const FT_Vector *, void *);
    int shift;
    long delta;
} FT_Outline_Funcs;

typedef struct {
    unsigned rows, width;
    int pitch;
    uint8_t *buffer;
    uint16_t num_grays;
    uint8_t pixel_mode, palette_mode;
    void *palette;
} FT_Bitmap;

typedef struct {
    const FT_Bitmap *target;
    const void *source;
    int flags;
    void *spans[4], *user;
    long clip_box[4];
} FT_Raster_Params;

typedef struct { uint8_t b, g, r, a; } FT_Color;

typedef struct {
    uint16_t num_palettes;
    void *palette_name_ids, *palette_flags;
    uint16_t num_palette_entries;
    void *palette_entry_name_ids;
} FT_Palette_Data;

typedef struct { void *p; uint8_t insert_root_transform; } FT_OpaquePaint;
typedef struct { unsigned num_layers, layer; void *p; } FT_LayerIterator;
typedef struct { unsigned num_color_stops, current_color_stop; void *p; uint8_t read_variable; } FT_ColorStopIterator;
typedef struct { uint16_t palette_index; int16_t alpha; } FT_ColorIndex;
typedef struct { long stop_offset; FT_ColorIndex color; } FT_ColorStop;
typedef struct { int extend; FT_ColorStopIterator stops; } FT_ColorLine;

typedef struct {
    int format;
    union {
        FT_LayerIterator layers;
        struct { FT_OpaquePaint paint; unsigned id; } glyph;
        FT_ColorIndex solid;
        // A gradient's numbers: linear p0, p1, p2; radial c0, r0, c1, r1; sweep center, start, end.
        struct { FT_ColorLine line; long v[6]; } gradient;
        // A transform's: affine xx, xy, dx, yx, yy, dy; the others' as FreeType has them.
        struct { FT_OpaquePaint paint; long v[6]; } transform;
        struct { FT_OpaquePaint source; int mode; FT_OpaquePaint backdrop; } composite;
        unsigned colr_glyph;
    } u;
} FT_COLR_Paint;

_Static_assert(offsetof(FT_FaceRec, glyph) == 152, "FT_FaceRec");
_Static_assert(offsetof(FT_GlyphSlot, format) == 144 && offsetof(FT_GlyphSlot, outline) == 200, "FT_GlyphSlot");
_Static_assert(sizeof(FT_Palette_Data) == 40 && sizeof(FT_COLR_Paint) == 88 && sizeof(FT_ColorStop) == 16, "COLR");

enum {
    LOAD_FLAGS = 1 << 0 | 1 << 1 | 1 << 3 | 1 << 11,  // NO_SCALE, NO_HINTING, NO_BITMAP, IGNORE_TRANSFORM
    FACE_FLAG_MULTIPLE_MASTERS = 1 << 8,
    PAINT_COLR_LAYERS = 1,
    PAINT_SOLID = 2,
    PAINT_LINEAR = 4,
    PAINT_RADIAL = 6,
    PAINT_SWEEP = 8,
    PAINT_GLYPH = 10,
    PAINT_COLR_GLYPH = 11,
    PAINT_COMPOSITE = 32,
    NO_ROOT_TRANSFORM = 1,
    PIXEL_MODE_GRAY = 2,
    RASTER_FLAG_AA = 1,
};

int FT_Init_FreeType(void **library);
int FT_Done_FreeType(void *library);
int FT_New_Memory_Face(void *library, const uint8_t *base, long size, long index, FT_Face *face);
int FT_Done_Face(FT_Face face);
int FT_Get_MM_Var(FT_Face face, FT_MM_Var **master);
int FT_Done_MM_Var(void *library, FT_MM_Var *master);
int FT_Set_Var_Design_Coordinates(FT_Face face, unsigned count, long *coords);
int FT_Load_Glyph(FT_Face face, unsigned glyph, int32_t flags);
void FT_Outline_Transform(FT_Outline *outline, const FT_Matrix *matrix);
int FT_Outline_Decompose(FT_Outline *outline, const FT_Outline_Funcs *funcs, void *user);
int FT_Load_Sfnt_Table(FT_Face face, unsigned long tag, long offset, uint8_t *buffer, unsigned long *length);
int FT_Set_Pixel_Sizes(FT_Face face, unsigned width, unsigned height);
int FT_Palette_Data_Get(FT_Face face, FT_Palette_Data *data);
int FT_Palette_Select(FT_Face face, uint16_t index, FT_Color **palette);
int FT_Outline_Render(void *library, FT_Outline *outline, FT_Raster_Params *params);
uint8_t FT_Get_Color_Glyph_Paint(FT_Face face, unsigned glyph, int root_transform, FT_OpaquePaint *paint);
uint8_t FT_Get_Color_Glyph_ClipBox(FT_Face face, unsigned glyph, FT_Vector *corners);
uint8_t FT_Get_Paint_Layers(FT_Face face, FT_LayerIterator *iterator, FT_OpaquePaint *paint);
uint8_t FT_Get_Colorline_Stops(FT_Face face, FT_ColorStop *stop, FT_ColorStopIterator *iterator);
uint8_t FT_Get_Paint(FT_Face face, FT_OpaquePaint opaque, FT_COLR_Paint *paint);

// HarfBuzz.

typedef struct { uint32_t codepoint, mask, cluster, var1, var2; } hb_glyph_info;
typedef struct { int32_t x_advance, y_advance, x_offset, y_offset; uint32_t var; } hb_glyph_position;
typedef struct { uint32_t tag, value, start, end; } hb_feature;
typedef struct { uint32_t tag; float value; } hb_variation;

enum { HB_READONLY = 1, HB_LTR = 4, HB_RTL = 5, HB_BOT = 1, HB_EOT = 2 };

void *hb_blob_create(const uint8_t *data, unsigned length, int mode, void *user, void *destroy);
void hb_blob_destroy(void *blob);
void *hb_face_create(void *blob, unsigned index);
void hb_face_destroy(void *face);
void *hb_font_create(void *face);
void hb_font_destroy(void *font);
void hb_font_set_variations(void *font, const hb_variation *variations, unsigned count);
int hb_font_get_nominal_glyph(void *font, uint32_t codepoint, uint32_t *glyph);
int32_t hb_font_get_glyph_h_advance(void *font, uint32_t glyph);
void *hb_buffer_create(void);
void hb_buffer_destroy(void *buffer);
void hb_buffer_clear_contents(void *buffer);
void hb_buffer_add_utf8(void *buffer, const uint8_t *text, int length, unsigned offset, int count);
void hb_buffer_set_direction(void *buffer, int direction);
void hb_buffer_set_script(void *buffer, uint32_t script);
void hb_buffer_set_flags(void *buffer, uint32_t flags);
hb_glyph_info *hb_buffer_get_glyph_infos(void *buffer, unsigned *count);
hb_glyph_position *hb_buffer_get_glyph_positions(void *buffer, unsigned *count);
uint32_t hb_script_from_iso15924_tag(uint32_t tag);
void hb_shape(void *font, void *buffer, const hb_feature *features, unsigned count);

// SheenBidi and libunibreak.

typedef struct { uint32_t encoding; const void *buffer; uintptr_t length; } SBCodepointSequence;
typedef struct { uintptr_t offset, length; uint8_t script; } SBScriptAgent;

enum { SB_LEVEL_DEFAULT_LTR = 0xFE };

void *SBAlgorithmCreate(const SBCodepointSequence *sequence);
void SBAlgorithmRelease(void *algorithm);
void *SBAlgorithmCreateParagraph(void *algorithm, uintptr_t offset, uintptr_t length, uint8_t base_level);
uintptr_t SBParagraphGetLength(void *paragraph);
uint8_t SBParagraphGetBaseLevel(void *paragraph);
const uint8_t *SBParagraphGetLevelsPtr(void *paragraph);
void SBParagraphRelease(void *paragraph);
void *SBScriptLocatorCreate(void);
void SBScriptLocatorRelease(void *locator);
void SBScriptLocatorLoadCodepoints(void *locator, const SBCodepointSequence *sequence);
uint8_t SBScriptLocatorMoveNext(void *locator);
const SBScriptAgent *SBScriptLocatorGetAgent(void *locator);
uint32_t SBScriptGetUnicodeTag(uint8_t script);

void set_linebreaks_utf8(const uint8_t *text, size_t length, const char *lang, uint8_t *breaks);
void set_graphemebreaks_utf8(const uint8_t *text, size_t length, const char *lang, uint8_t *breaks);
void set_wordbreaks_utf8(const uint8_t *text, size_t length, const char *lang, uint8_t *breaks);

#define TAG(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))

// HarfBuzz and SheenBidi from deps/ are built without threads: two calls at once crash, even with nothing
// shared between them. Everything below that calls them holds this; shape.blood holds it for a whole
// paragraph, so that threads don't pass it on at every character.
static pthread_mutex_t shaping = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;

static atomic_int shaping_wanted;

void dz_text_shaping_begin(void) {
    atomic_fetch_add(&shaping_wanted, 1);
    pthread_mutex_lock(&shaping);
    atomic_fetch_sub(&shaping_wanted, 1);
}
void dz_text_shaping_end(void) { pthread_mutex_unlock(&shaping); }

// Makers come one at a time and let the main thread through first: macOS's mutexes aren't fair, and with several
// makers taking turns it waited for many paragraphs.
static pthread_mutex_t maker_turn = PTHREAD_MUTEX_INITIALIZER;

void dz_text_maker_shaping_begin(void) {
    pthread_mutex_lock(&maker_turn);
    while (atomic_load(&shaping_wanted) > 0) sched_yield();
    pthread_mutex_lock(&shaping);
}
void dz_text_maker_shaping_end(void) {
    pthread_mutex_unlock(&shaping);
    pthread_mutex_unlock(&maker_turn);
}

// Files and faces.

typedef struct { size_t size; uint8_t bytes[]; } File;

typedef struct { uint32_t kind; float points[6]; } Segment;

typedef struct {
    FT_Face face;
    void *shaping;
    uint32_t synth_italic;
    FT_Color *palette;
    // The last outline read, until the next.
    Segment *segments;
    size_t segment_count, segment_cap;
} Face;

// native.blood's FaceMetrics.
typedef struct {
    uint32_t units_per_em, colr;
    int32_t ascender, descender, height, space_advance;
    int32_t x_top, cap_top;  // -1 without an outline
} FaceMetrics;

uint64_t dz_text_library_new(void) {
    void *library = NULL;
    if (FT_Init_FreeType(&library) != 0) return 0;
    return (uint64_t)library;
}

void dz_text_library_free(uint64_t library) {
    if (library) FT_Done_FreeType((void *)library);
}

// FreeType and HarfBuzz read a face's file as long as it lives, so it is kept here.
uint64_t dz_text_file_new(const uint8_t *bytes, size_t size) {
    File *file = malloc(sizeof(File) + size);
    if (!file) return 0;
    file->size = size;
    if (size) memcpy(file->bytes, bytes, size);
    return (uint64_t)file;
}

void dz_text_file_free(uint64_t file) { free((void *)file); }

uint64_t dz_text_file_size(uint64_t file) { return file ? ((File *)file)->size : 0; }

void dz_text_file_read(uint64_t handle, uint8_t *out, size_t size) {
    const File *file = (File *)handle;
    if (file && size <= file->size) memcpy(out, file->bytes, size);
}

// Sets a variable font's weight axis, as Chrome does with a face whose font-weight is a range: the
// other axes keep their defaults.
static void set_weight(void *library, FT_Face face, void *shaping, float wght) {
    if (!(face->face_flags & FACE_FLAG_MULTIPLE_MASTERS)) return;

    FT_MM_Var *var;
    if (FT_Get_MM_Var(face, &var) != 0) return;

    long coords[16] = {0};
    unsigned count = var->num_axis < 16 ? var->num_axis : 16;
    int found = 0;
    for (unsigned i = 0; i < count; i++) {
        const FT_Var_Axis *axis = &var->axis[i];
        coords[i] = axis->def;
        if (axis->tag != TAG('w', 'g', 'h', 't')) continue;

        long at = (long)(wght * 65536);
        if (at < axis->minimum) at = axis->minimum;
        if (at > axis->maximum) at = axis->maximum;
        coords[i] = at;
        found = 1;
    }
    FT_Done_MM_Var(library, var);
    if (!found) return;

    FT_Set_Var_Design_Coordinates(face, count, coords);
    hb_variation variation = {TAG('w', 'g', 'h', 't'), wght};
    hb_font_set_variations(shaping, &variation, 1);
}

static FT_Outline *load_outline(Face *face, uint32_t glyph) {
    if (FT_Load_Glyph(face->face, glyph, LOAD_FLAGS) != 0) return NULL;

    FT_GlyphSlot *slot = face->face->glyph;
    if (slot->format != TAG('o', 'u', 't', 'l')) return NULL;
    if (slot->outline.n_points == 0 || slot->outline.n_contours == 0) return NULL;

    if (face->synth_italic) {
        // Browsers shear upright faces by a quarter for italic when the family has none.
        FT_Matrix skew = {1 << 16, 1 << 14, 0, 1 << 16};
        FT_Outline_Transform(&slot->outline, &skew);
    }
    return &slot->outline;
}

// How high a letter's glyph reaches, in font units.
static int32_t glyph_top(Face *face, uint32_t letter) {
    uint32_t glyph = 0;
    hb_font_get_nominal_glyph(face->shaping, letter, &glyph);
    const FT_Outline *outline = load_outline(face, glyph);
    if (!outline) return -1;

    long top = 0;
    for (int i = 0; i < outline->n_points; i++) {
        if (outline->points[i].y > top) top = outline->points[i].y;
    }
    return (int32_t)top;
}

// Has the font COLR v1 paints? Version 0 (flat layers) is left monochrome.
static int has_colr(FT_Face face) {
    uint8_t head[4] = {0};
    unsigned long size = 4;
    if (FT_Load_Sfnt_Table(face, TAG('C', 'O', 'L', 'R'), 0, head, &size) != 0 || head[1] < 1) return 0;

    // FreeType returns clip boxes at the face's size: one pixel per font unit (in 26.6).
    FT_Set_Pixel_Sizes(face, face->units_per_em, face->units_per_em);
    return 1;
}

uint64_t dz_text_face_new(uint64_t library, uint64_t file_handle, float wght, uint32_t synth_italic, FaceMetrics *metrics) {
    const File *file = (File *)file_handle;
    if (!library || !file) return 0;

    FT_Face ft_face = NULL;
    if (FT_New_Memory_Face((void *)library, file->bytes, (long)file->size, 0, &ft_face) != 0) return 0;
    if (ft_face->units_per_em == 0) {
        FT_Done_Face(ft_face);
        return 0;
    }

    dz_text_shaping_begin();
    void *blob = hb_blob_create(file->bytes, (unsigned)file->size, HB_READONLY, NULL, NULL);
    void *hb_face = hb_face_create(blob, 0);
    Face *face = calloc(1, sizeof(Face));
    face->face = ft_face;
    face->shaping = hb_font_create(hb_face);
    face->synth_italic = synth_italic;
    hb_face_destroy(hb_face);
    hb_blob_destroy(blob);
    if (wght != 0) set_weight((void *)library, ft_face, face->shaping, wght);

    uint32_t space = 0;
    hb_font_get_nominal_glyph(face->shaping, ' ', &space);
    *metrics = (FaceMetrics){
        .units_per_em = ft_face->units_per_em,
        .ascender = ft_face->ascender,
        .descender = ft_face->descender,
        .height = ft_face->height,
        .space_advance = hb_font_get_glyph_h_advance(face->shaping, space),
        .x_top = glyph_top(face, 'x'),
        .cap_top = glyph_top(face, 'H'),
        .colr = (uint32_t)has_colr(ft_face),
    };
    dz_text_shaping_end();
    return (uint64_t)face;
}

void dz_text_face_free(uint64_t handle) {
    Face *face = (Face *)handle;
    if (!face) return;
    dz_text_shaping_begin();
    hb_font_destroy(face->shaping);
    dz_text_shaping_end();
    FT_Done_Face(face->face);
    free(face->segments);
    free(face);
}

uint32_t dz_text_face_has(uint64_t face, uint32_t codepoint) {
    uint32_t glyph;
    dz_text_shaping_begin();
    int found = hb_font_get_nominal_glyph(((Face *)face)->shaping, codepoint, &glyph);
    dz_text_shaping_end();
    return found != 0;
}

// Outlines.

static Segment *segment_add(Face *face, uint32_t kind) {
    if (face->segment_count == face->segment_cap) {
        size_t cap = face->segment_cap ? face->segment_cap * 2 : 64;
        Segment *grown = realloc(face->segments, cap * sizeof(Segment));
        if (!grown) return NULL;
        face->segments = grown;
        face->segment_cap = cap;
    }
    Segment *segment = &face->segments[face->segment_count++];
    *segment = (Segment){.kind = kind};
    return segment;
}

static int segment_put(void *user, uint32_t kind, const FT_Vector *a, const FT_Vector *b, const FT_Vector *c) {
    Segment *segment = segment_add(user, kind);
    if (!segment) return 1;
    const FT_Vector *points[3] = {a, b, c};
    for (int i = 0; i < 3 && points[i]; i++) {
        segment->points[2 * i] = (float)points[i]->x;
        segment->points[2 * i + 1] = (float)points[i]->y;
    }
    return 0;
}

static int move_to(const FT_Vector *to, void *user) { return segment_put(user, 0, to, NULL, NULL); }
static int line_to(const FT_Vector *to, void *user) { return segment_put(user, 1, to, NULL, NULL); }
static int conic_to(const FT_Vector *c, const FT_Vector *to, void *user) { return segment_put(user, 2, c, to, NULL); }
static int cubic_to(const FT_Vector *c, const FT_Vector *d, const FT_Vector *to, void *user) { return segment_put(user, 3, c, d, to); }

// Reads a glyph's outline, closed contours of lines and curves, in font units: how many segments
// dz_text_outline_read copies. 0 without one.
uint64_t dz_text_outline(uint64_t handle, uint32_t glyph) {
    static const FT_Outline_Funcs funcs = {move_to, line_to, conic_to, cubic_to, 0, 0};
    Face *face = (Face *)handle;
    face->segment_count = 0;
    FT_Outline *outline = load_outline(face, glyph);
    if (!outline || FT_Outline_Decompose(outline, &funcs, face) != 0) return 0;
    return face->segment_count;
}

void dz_text_outline_read(uint64_t handle, Segment *out, size_t count) {
    const Face *face = (Face *)handle;
    if (count <= face->segment_count && count) memcpy(out, face->segments, count * sizeof(Segment));
}

// The same outline as FreeType's rasteriser takes it: how many points, and contours << 32.
uint64_t dz_text_points(uint64_t face, uint32_t glyph) {
    const FT_Outline *outline = load_outline((Face *)face, glyph);
    if (!outline) return 0;
    return (uint64_t)outline->n_contours << 32 | outline->n_points;
}

// Those of the glyph dz_text_points loaded.
void dz_text_points_read(uint64_t face, int32_t *xy, uint8_t *tags, uint16_t *contours) {
    const FT_Outline *outline = &((Face *)face)->face->glyph->outline;
    for (int i = 0; i < outline->n_points; i++) {
        xy[2 * i] = (int32_t)outline->points[i].x;
        xy[2 * i + 1] = (int32_t)outline->points[i].y;
        tags[i] = outline->tags[i];
    }
    memcpy(contours, outline->contours, outline->n_contours * sizeof(uint16_t));
}

// Draws the glyph dz_text_points loaded, at `scale` px per font unit, into the w*h cell that starts at
// `at` in pixels `pitch` wide; (x0, y0) is the cell's top left from the pen, y down.
void dz_text_raster(uint64_t library, uint64_t face, float scale, float shift_x, const int32_t *cell, uint64_t at, uint32_t pitch, uint8_t *pixels, size_t size) {
#pragma STDC FP_CONTRACT OFF
    const FT_Outline *from = &((Face *)face)->face->glyph->outline;
    int32_t x0 = cell[0], y0 = cell[1], w = cell[2], h = cell[3];
    if (at + (uint64_t)(h - 1) * pitch + w > size) return;

    FT_Vector *points = malloc(from->n_points * sizeof(FT_Vector));
    if (!points) return;

    // 26.6 px with the cell's bottom left at the origin: FreeType's bitmaps are y up from there.
    float offset_x = (shift_x - (float)x0) * 64, offset_y = (float)(y0 + h) * 64, scale_26_6 = scale * 64;
    for (int i = 0; i < from->n_points; i++) {
        points[i].x = (long)roundf((float)from->points[i].x * scale_26_6 + offset_x);
        points[i].y = (long)roundf((float)from->points[i].y * scale_26_6 + offset_y);
    }

    // The rasteriser only writes covered spans.
    for (int32_t row = 0; row < h; row++) memset(pixels + at + (size_t)row * pitch, 0, w);

    FT_Outline outline = *from;
    outline.points = points;
    outline.flags = 0;
    FT_Bitmap target = {.rows = h, .width = w, .pitch = (int)pitch, .buffer = pixels + at, .num_grays = 256, .pixel_mode = PIXEL_MODE_GRAY};
    FT_Raster_Params params = {.target = &target, .source = &outline, .flags = RASTER_FLAG_AA};
    FT_Outline_Render((void *)library, &outline, &params);
    free(points);
}

// Shaping.

typedef struct { void *buffer, *scripts; } Shaper;

// shape.blood's ShapedGlyph.
typedef struct {
    uint32_t id, cluster;
    float advance, offset_x, offset_y;
    uint16_t font;
    uint8_t level, flags;
} ShapedGlyph;
_Static_assert(sizeof(ShapedGlyph) == 24, "ShapedGlyph");

uint64_t dz_text_shaper_new(void) {
    Shaper *shaper = malloc(sizeof(Shaper));
    dz_text_shaping_begin();
    if (shaper) *shaper = (Shaper){hb_buffer_create(), SBScriptLocatorCreate()};
    dz_text_shaping_end();
    return (uint64_t)shaper;
}

void dz_text_shaper_free(uint64_t handle) {
    Shaper *shaper = (Shaper *)handle;
    if (!shaper) return;
    dz_text_shaping_begin();
    hb_buffer_destroy(shaper->buffer);
    SBScriptLocatorRelease(shaper->scripts);
    dz_text_shaping_end();
    free(shaper);
}

// libunibreak marks the opportunity after each character's last byte.
void dz_text_linebreaks(const uint8_t *text, size_t size, uint8_t *breaks, size_t count) {
    if (count >= size) set_linebreaks_utf8(text, size, NULL, breaks);
}

void dz_text_graphemebreaks(const uint8_t *text, size_t size, uint8_t *breaks, size_t count) {
    if (count >= size) set_graphemebreaks_utf8(text, size, NULL, breaks);
}

void dz_text_wordbreaks(const uint8_t *text, size_t size, uint8_t *breaks, size_t count) {
    if (count >= size) set_wordbreaks_utf8(text, size, NULL, breaks);
}

// Bidi levels per byte; returns the paragraph's base level. SheenBidi stops a paragraph at a
// separator other than '\n' (CR, U+2029): the rest continues with the first paragraph's direction.
uint32_t dz_text_bidi(const uint8_t *text, size_t size, uint32_t base_level, uint8_t *levels, size_t count) {
    if (count < size) return 0;

    SBCodepointSequence sequence = {0, text, size};
    dz_text_shaping_begin();
    void *algorithm = SBAlgorithmCreate(&sequence);
    uint8_t level = (uint8_t)base_level;
    uint32_t first_level = 0;
    for (size_t offset = 0; offset < size;) {
        void *paragraph = SBAlgorithmCreateParagraph(algorithm, offset, size - offset, level);
        if (!paragraph) {
            memset(levels + offset, level == SB_LEVEL_DEFAULT_LTR ? 0 : level, size - offset);
            break;
        }

        if (offset == 0) {
            level = SBParagraphGetBaseLevel(paragraph);
            first_level = level;
        }
        size_t length = SBParagraphGetLength(paragraph);
        memcpy(levels + offset, SBParagraphGetLevelsPtr(paragraph), length);
        SBParagraphRelease(paragraph);
        offset += length ? length : 1;
    }
    SBAlgorithmRelease(algorithm);
    dz_text_shaping_end();
    return first_level;
}

// Script runs, with common and inherited characters resolved to their neighbours', as HarfBuzz's
// script per byte.
void dz_text_scripts(uint64_t shaper, const uint8_t *text, size_t size, uint32_t *scripts, size_t count) {
    if (count < size) return;

    SBCodepointSequence sequence = {0, text, size};
    void *locator = ((Shaper *)shaper)->scripts;
    dz_text_shaping_begin();
    SBScriptLocatorLoadCodepoints(locator, &sequence);
    while (SBScriptLocatorMoveNext(locator)) {
        const SBScriptAgent *agent = SBScriptLocatorGetAgent(locator);
        uint32_t script = hb_script_from_iso15924_tag(SBScriptGetUnicodeTag(agent->script));
        for (size_t i = 0; i < agent->length; i++) scripts[agent->offset + i] = script;
    }
    dz_text_shaping_end();
}

// Shapes text[from:to], the whole text as context; how many glyphs dz_text_shaped copies.
uint64_t dz_text_shape(uint64_t shaper, uint64_t face, const uint8_t *text, size_t size, uint64_t from, uint64_t to,
                       uint32_t rtl, uint32_t script, const hb_feature *features, size_t feature_count) {
    void *buffer = ((Shaper *)shaper)->buffer;
    dz_text_shaping_begin();
    hb_buffer_clear_contents(buffer);
    hb_buffer_add_utf8(buffer, text, (int)size, (unsigned)from, (int)(to - from));
    hb_buffer_set_direction(buffer, rtl ? HB_RTL : HB_LTR);
    hb_buffer_set_script(buffer, script);
    hb_buffer_set_flags(buffer, (from == 0 ? HB_BOT : 0) | (to == size ? HB_EOT : 0));
    hb_shape(((Face *)face)->shaping, buffer, features, (unsigned)feature_count);
    dz_text_shaping_end();

    unsigned count;
    hb_buffer_get_glyph_infos(buffer, &count);
    return count;
}

// The glyphs dz_text_shape made, in logical order: HarfBuzz returns right-to-left runs in visual
// order.
void dz_text_shaped(uint64_t shaper, uint32_t rtl, float em_per_unit, uint32_t font, uint32_t level, ShapedGlyph *out, size_t out_count) {
    unsigned count;
    const hb_glyph_info *infos = hb_buffer_get_glyph_infos(((Shaper *)shaper)->buffer, &count);
    const hb_glyph_position *positions = hb_buffer_get_glyph_positions(((Shaper *)shaper)->buffer, &count);
    if (count > out_count) count = (unsigned)out_count;
    for (unsigned i = 0; i < count; i++) {
        unsigned at = rtl ? count - 1 - i : i;
        out[i] = (ShapedGlyph){
            .id = infos[at].codepoint,
            .cluster = infos[at].cluster,
            .advance = (float)positions[at].x_advance * em_per_unit,
            .offset_x = (float)positions[at].x_offset * em_per_unit,
            .offset_y = (float)positions[at].y_offset * em_per_unit,
            .font = (uint16_t)font,
            .level = (uint8_t)level,
        };
    }
}

// Color glyphs. A paint is where FreeType's table has it, and whether to insert the root transform.

typedef struct { uint64_t at, root; } PaintRef;

// native.blood's PaintNode.
typedef struct {
    int32_t format, extend;
    uint32_t mode, glyph, palette_index;
    int32_t alpha;
    PaintRef child, backdrop;
    uint64_t iterator[4];
    int64_t values[6];
} PaintNode;

// native.blood's PaintStop.
typedef struct { int64_t offset; uint32_t palette_index; int32_t alpha; } PaintStop;

static PaintRef ref_of(FT_OpaquePaint paint) { return (PaintRef){(uint64_t)paint.p, paint.insert_root_transform}; }

uint32_t dz_text_paint_root(uint64_t face, uint32_t glyph, PaintRef *out) {
    FT_OpaquePaint paint = {0};
    if (!FT_Get_Color_Glyph_Paint(((Face *)face)->face, glyph, NO_ROOT_TRANSFORM, &paint)) return 0;
    *out = ref_of(paint);
    return 1;
}

// Takes the font's first palette: 1 + how many colors it has, 0 without one.
uint32_t dz_text_palette_select(uint64_t handle) {
    Face *face = (Face *)handle;
    FT_Palette_Data data;
    if (FT_Palette_Data_Get(face->face, &data) != 0) return 0;
    if (FT_Palette_Select(face->face, 0, &face->palette) != 0 || !face->palette) return 0;
    return 1 + (uint32_t)data.num_palette_entries;
}

// RGBA, red in the low byte.
uint32_t dz_text_palette_color(uint64_t face, uint32_t index) {
    FT_Color color = ((Face *)face)->palette[index];
    return color.r | (uint32_t)color.g << 8 | (uint32_t)color.b << 16 | (uint32_t)color.a << 24;
}

// The corners of the glyph's clip box, x and y of each, in 26.6 font units.
uint32_t dz_text_clip_box(uint64_t face, uint32_t glyph, int64_t *out, size_t count) {
    FT_Vector corners[4];
    if (count < 8 || !FT_Get_Color_Glyph_ClipBox(((Face *)face)->face, glyph, corners)) return 0;
    for (int i = 0; i < 4; i++) {
        out[2 * i] = corners[i].x;
        out[2 * i + 1] = corners[i].y;
    }
    return 1;
}

uint32_t dz_text_paint(uint64_t face, const PaintRef *ref, PaintNode *out) {
    FT_COLR_Paint paint;
    FT_OpaquePaint opaque = {(void *)ref->at, (uint8_t)ref->root};
    if (!FT_Get_Paint(((Face *)face)->face, opaque, &paint)) return 0;

    *out = (PaintNode){.format = paint.format};
    switch (paint.format) {
    case PAINT_COLR_LAYERS:
        out->iterator[0] = paint.u.layers.num_layers;
        out->iterator[1] = paint.u.layers.layer;
        out->iterator[2] = (uint64_t)paint.u.layers.p;
        break;
    case PAINT_SOLID:
        out->palette_index = paint.u.solid.palette_index;
        out->alpha = paint.u.solid.alpha;
        break;
    case PAINT_LINEAR:
    case PAINT_RADIAL:
    case PAINT_SWEEP: {
        const FT_ColorStopIterator *stops = &paint.u.gradient.line.stops;
        out->extend = paint.u.gradient.line.extend;
        out->iterator[0] = stops->num_color_stops;
        out->iterator[1] = stops->current_color_stop;
        out->iterator[2] = (uint64_t)stops->p;
        out->iterator[3] = stops->read_variable;
        int count = paint.format == PAINT_SWEEP ? 4 : 6;
        for (int i = 0; i < count; i++) out->values[i] = paint.u.gradient.v[i];
        break;
    }
    case PAINT_GLYPH:
        out->child = ref_of(paint.u.glyph.paint);
        out->glyph = paint.u.glyph.id;
        break;
    case PAINT_COLR_GLYPH:
        out->glyph = paint.u.colr_glyph;
        break;
    case PAINT_COMPOSITE:
        out->child = ref_of(paint.u.composite.source);
        out->mode = (uint32_t)paint.u.composite.mode;
        out->backdrop = ref_of(paint.u.composite.backdrop);
        break;
    default:
        out->child = ref_of(paint.u.transform.paint);
        for (int i = 0; i < 6; i++) out->values[i] = paint.u.transform.v[i];
    }
    return 1;
}

uint32_t dz_text_paint_layer(uint64_t face, uint64_t *iterator, PaintRef *out) {
    FT_LayerIterator layers = {(unsigned)iterator[0], (unsigned)iterator[1], (void *)iterator[2]};
    FT_OpaquePaint paint = {0};
    uint8_t found = FT_Get_Paint_Layers(((Face *)face)->face, &layers, &paint);
    iterator[1] = layers.layer;
    iterator[2] = (uint64_t)layers.p;
    *out = ref_of(paint);
    return found;
}

uint32_t dz_text_paint_stop(uint64_t face, uint64_t *iterator, PaintStop *out) {
    FT_ColorStopIterator stops = {(unsigned)iterator[0], (unsigned)iterator[1], (void *)iterator[2], (uint8_t)iterator[3]};
    FT_ColorStop stop = {0};
    uint8_t found = FT_Get_Colorline_Stops(((Face *)face)->face, &stop, &stops);
    iterator[1] = stops.current_color_stop;
    iterator[2] = (uint64_t)stops.p;
    *out = (PaintStop){stop.stop_offset, stop.color.palette_index, stop.color.alpha};
    return found;
}

// Font files.

// native.blood's FaceInfo.
typedef struct {
    uint32_t faces, units_per_em, style_flags;
    uint32_t os2_size;  // how much of os2 was read
    uint8_t os2[8];
    uint32_t variable;
    float wght_min, wght_default, wght_max;
    uint32_t name_size;
} FaceInfo;

// What face `index` of a font file says of itself; 0 when it isn't one.
uint32_t dz_text_face_info(const uint8_t *bytes, size_t size, uint32_t index, FaceInfo *info, uint8_t *name, size_t name_cap) {
    *info = (FaceInfo){0};
    void *library = NULL;
    if (FT_Init_FreeType(&library) != 0) return 0;

    FT_Face face = NULL;
    uint32_t opened = FT_New_Memory_Face(library, bytes, (long)size, (long)index, &face) == 0;
    if (opened) {
        info->faces = (uint32_t)face->num_faces;
        info->units_per_em = face->units_per_em;
        info->style_flags = (uint32_t)face->style_flags;
        if (face->family_name) {
            size_t length = strlen(face->family_name);
            info->name_size = (uint32_t)(length < name_cap ? length : name_cap);
            memcpy(name, face->family_name, info->name_size);
        }

        unsigned long os2_size = sizeof(info->os2);
        if (FT_Load_Sfnt_Table(face, TAG('O', 'S', '/', '2'), 0, info->os2, &os2_size) == 0) info->os2_size = (uint32_t)os2_size;

        FT_MM_Var *var;
        if ((face->face_flags & FACE_FLAG_MULTIPLE_MASTERS) && FT_Get_MM_Var(face, &var) == 0) {
            for (unsigned i = 0; i < var->num_axis; i++) {
                const FT_Var_Axis *axis = &var->axis[i];
                if (axis->tag != TAG('w', 'g', 'h', 't')) continue;
                info->variable = 1;
                info->wght_min = (float)axis->minimum / 65536;
                info->wght_default = (float)axis->def / 65536;
                info->wght_max = (float)axis->maximum / 65536;
            }
            FT_Done_MM_Var(library, var);
        }
        FT_Done_Face(face);
    }
    FT_Done_FreeType(library);
    return opened;
}

// The same of a file on disk, mapped: a collection of emoji is hundreds of MB, of which this reads little.
uint32_t dz_text_file_face_info(const uint8_t *path, size_t path_size, uint32_t index, FaceInfo *info, uint8_t *name, size_t name_cap) {
    *info = (FaceInfo){0};
    char file[PATH_MAX];
    if (path_size >= sizeof(file)) return 0;
    memcpy(file, path, path_size);
    file[path_size] = 0;

    int fd = open(file, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat stat;
    void *bytes = MAP_FAILED;
    if (fstat(fd, &stat) == 0 && stat.st_size > 0) bytes = mmap(NULL, (size_t)stat.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (bytes == MAP_FAILED) return 0;

    uint32_t opened = dz_text_face_info(bytes, (size_t)stat.st_size, index, info, name, name_cap);
    munmap(bytes, (size_t)stat.st_size);
    return opened;
}
