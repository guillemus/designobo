// FreeType's default options minus what renderer.wasm never uses: compressed and Mac fonts, file
// streams, hinting (browsers on macOS draw unhinted), the Adobe glyph list, sfnt names, embedded
// SVG, BDF and incremental loading.
#include <freetype/config/ftoption.h>
#undef FT_CONFIG_OPTION_USE_LZW
#undef FT_CONFIG_OPTION_USE_ZLIB
#undef FT_CONFIG_OPTION_MAC_FONTS
#undef FT_CONFIG_OPTION_GUESSING_EMBEDDED_RFORK
#undef FT_CONFIG_OPTION_ADOBE_GLYPH_LIST
#undef FT_CONFIG_OPTION_SVG
#undef FT_CONFIG_OPTION_INCREMENTAL
#undef FT_CONFIG_OPTION_ENVIRONMENT_PROPERTIES
#undef TT_CONFIG_OPTION_BDF
#undef TT_CONFIG_OPTION_SFNT_NAMES
#define FT_CONFIG_OPTION_DISABLE_STREAM_SUPPORT
// ftoption.h derives these from the hinting options it defined.
#undef TT_CONFIG_OPTION_BYTECODE_INTERPRETER
#undef TT_CONFIG_OPTION_SUBPIXEL_HINTING
#undef TT_USE_BYTECODE_INTERPRETER
#undef TT_SUPPORT_SUBPIXEL_HINTING_MINIMAL
