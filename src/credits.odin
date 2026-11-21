package designobo

Credit :: struct {
	name:    string,
	license: string,
	url:     string,
}

credit_libraries := [?]Credit {
	{"FreeType", "FTL", "https://freetype.org"},
	{"HarfBuzz", "MIT", "https://harfbuzz.github.io"},
	{"SheenBidi", "Apache-2.0", "https://github.com/Tehreer/SheenBidi"},
	{"libunibreak", "Zlib", "https://github.com/adah1972/libunibreak"},
	{"resvg and its Rust crates", "MIT / Apache-2.0", "https://github.com/linebender/resvg"},
	{"tiny-skia", "BSD-3-Clause", "https://github.com/linebender/tiny-skia"},
	{"SDL", "Zlib", "https://libsdl.org"},
	{"SQLite", "Public domain", "https://sqlite.org"},
	{"curl", "curl", "https://curl.se"},
	{"stb_image", "MIT / Public domain", "https://github.com/nothings/stb"},
	{"Odin core", "Zlib", "https://odin-lang.org"},
}

credit_fonts := [?]Credit {
	{"Inter", "OFL-1.1", "https://github.com/rsms/inter"},
	{"Funnel Display", "OFL-1.1", "https://github.com/Dicotype/Funnel"},
	{"Noto Color Emoji", "OFL-1.1", "https://github.com/googlefonts/noto-emoji"},
}
