package sheenbidi

SB_Codepoint_Sequence :: struct {
	encoding: u32,
	buffer:   rawptr,
	length:   uint,
}

SB_Script_Agent :: struct {
	offset: uint,
	length: uint,
	script: u8,
}

SB_LEVEL_DEFAULT_LTR :: 0xFE

@(default_calling_convention = "c")
foreign _ {
	SBAlgorithmCreate :: proc(seq: ^SB_Codepoint_Sequence) -> rawptr ---
	SBAlgorithmRelease :: proc(algorithm: rawptr) ---
	SBAlgorithmCreateParagraph :: proc(algorithm: rawptr, offset, length: uint, base_level: u8) -> rawptr ---
	SBParagraphGetLength :: proc(paragraph: rawptr) -> uint ---
	SBParagraphGetBaseLevel :: proc(paragraph: rawptr) -> u8 ---
	SBParagraphGetLevelsPtr :: proc(paragraph: rawptr) -> [^]u8 ---
	SBParagraphRelease :: proc(paragraph: rawptr) ---
	SBScriptLocatorCreate :: proc() -> rawptr ---
	SBScriptLocatorRelease :: proc(locator: rawptr) ---
	SBScriptLocatorLoadCodepoints :: proc(locator: rawptr, seq: ^SB_Codepoint_Sequence) ---
	SBScriptLocatorMoveNext :: proc(locator: rawptr) -> b8 ---
	SBScriptLocatorGetAgent :: proc(locator: rawptr) -> ^SB_Script_Agent ---
	SBScriptGetUnicodeTag :: proc(script: u8) -> u32 ---
}
