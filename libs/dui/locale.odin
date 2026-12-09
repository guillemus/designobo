package dui

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

Date_Order :: enum u8 {
	MDY,
	DMY,
	YMD,
}

Locale :: struct {
	tag:           string,
	first_weekday: int,
	date_order:    Date_Order,
	date_sep:      string,
	pad_date:      bool,
	decimal:       string,
	group:         string,
	metric:        bool,
	// Currency sign after the amount, as in "12,50 €".
	currency_last: bool,
	// en-XA: UI text grows by about 40% to find clipping and overlap.
	pseudo:        bool,
}

@(private = "file")
Locale_Entry :: struct {
	tag:    string,
	locale: Locale,
}

@(private = "file")
LOCALES := [?]Locale_Entry {
	{"en-US", {"en-US", 0, .MDY, "/", false, ".", ",", false, false, false}},
	{"en-GB", {"en-GB", 1, .DMY, "/", true, ".", ",", false, false, false}},
	{"de-DE", {"de-DE", 1, .DMY, ".", true, ",", ".", true, true, false}},
	{"fr-FR", {"fr-FR", 1, .DMY, "/", true, ",", "\u202f", true, true, false}},
	{"es-ES", {"es-ES", 1, .DMY, "/", true, ",", ".", true, true, false}},
	{"sv-SE", {"sv-SE", 1, .YMD, "-", true, ",", "\u00a0", true, true, false}},
	{"ja-JP", {"ja-JP", 0, .YMD, "/", false, ".", ",", true, false, false}},
	{"en-XA", {"en-XA", 0, .MDY, "/", false, ".", ",", false, false, true}},
}

@(private = "file")
WEEKDAYS := [?][7]string {
	{"Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"},
	{"So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"},
	{"di", "lu", "ma", "me", "je", "ve", "sa"},
	{"do", "lu", "ma", "mi", "ju", "vi", "sá"},
	{"sö", "må", "ti", "on", "to", "fr", "lö"},
	{"日", "月", "火", "水", "木", "金", "土"},
}

@(private = "file")
MONTHS := [?][12]string {
	{
		"January",
		"February",
		"March",
		"April",
		"May",
		"June",
		"July",
		"August",
		"September",
		"October",
		"November",
		"December",
	},
	{
		"Januar",
		"Februar",
		"März",
		"April",
		"Mai",
		"Juni",
		"Juli",
		"August",
		"September",
		"Oktober",
		"November",
		"Dezember",
	},
	{
		"janvier",
		"février",
		"mars",
		"avril",
		"mai",
		"juin",
		"juillet",
		"août",
		"septembre",
		"octobre",
		"novembre",
		"décembre",
	},
	{
		"enero",
		"febrero",
		"marzo",
		"abril",
		"mayo",
		"junio",
		"julio",
		"agosto",
		"septiembre",
		"octubre",
		"noviembre",
		"diciembre",
	},
	{
		"januari",
		"februari",
		"mars",
		"april",
		"maj",
		"juni",
		"juli",
		"augusti",
		"september",
		"oktober",
		"november",
		"december",
	},
	{
		"1月",
		"2月",
		"3月",
		"4月",
		"5月",
		"6月",
		"7月",
		"8月",
		"9月",
		"10月",
		"11月",
		"12月",
	},
}

@(private = "file")
LANGUAGES := [?]string{"en", "de", "fr", "es", "sv", "ja"}

// Finds a supported locale by BCP 47 tag; an unknown region falls back to the language's first entry.
locale :: proc(name: string) -> (Locale, bool) {
	tag := strings.trim_space(name)
	for entry in LOCALES {
		if strings.equal_fold(entry.tag, tag) do return entry.locale, true
	}

	language := tag
	if dash := strings.index_any(tag, "-_"); dash >= 0 {
		language = tag[:dash]
	}
	for entry in LOCALES {
		if strings.equal_fold(entry.tag[:2], language) do return entry.locale, true
	}
	return LOCALES[0].locale, false
}

@(private = "file")
language_index :: proc(loc: Locale) -> int {
	if len(loc.tag) < 2 do return 0

	for language, language_idx in LANGUAGES {
		if strings.equal_fold(loc.tag[:2], language) do return language_idx
	}
	return 0
}

// Weekday 0 is Sunday.
weekday_short :: proc(loc: Locale, weekday: int) -> string {
	language_idx := language_index(loc)
	return WEEKDAYS[language_idx][weekday %% 7]
}

month_name :: proc(loc: Locale, month: int) -> string {
	language_idx := language_index(loc)
	return MONTHS[language_idx][clamp(month, 1, 12) - 1]
}

format_date :: proc(loc: Locale, date: Date, allocator := context.temp_allocator) -> string {
	if !date_valid(date) do return ""

	sep := loc.date_sep
	if len(sep) == 0 do sep = "/"

	day_format := "%d"
	if loc.pad_date do day_format = "%02d"
	day := fmt.tprintf(day_format, date.day)
	month := fmt.tprintf(day_format, date.month)
	year := fmt.tprintf("%d", date.year)

	switch loc.date_order {
	case .DMY:
		return fmt.aprintf("%s%s%s%s%s", day, sep, month, sep, year, allocator = allocator)
	case .YMD:
		return fmt.aprintf("%s%s%s%s%s", year, sep, month, sep, day, allocator = allocator)
	case .MDY:
	}
	return fmt.aprintf("%s%s%s%s%s", month, sep, day, sep, year, allocator = allocator)
}

// A number with a fixed count of decimals in the locale's decimal and grouping signs.
format_fixed :: proc(
	ui: ^UI,
	value: f64,
	decimals: int,
	allocator := context.temp_allocator,
) -> string {
	number_settings := number_format(ui)
	digits := fmt.tprintf("%.*f", max(decimals, 0), abs(value))
	whole := digits
	fraction := ""
	if dot := strings.index_byte(digits, '.'); dot >= 0 {
		whole = digits[:dot]
		fraction = digits[dot + 1:]
	}

	builder := strings.builder_make(allocator)
	if value < 0 && strings.trim(digits, "0.") != "" {
		strings.write_byte(&builder, '-')
	}
	for digit, digit_idx in transmute([]u8)whole {
		if digit_idx > 0 && (len(whole) - digit_idx) % 3 == 0 {
			strings.write_string(&builder, number_settings.group)
		}
		strings.write_byte(&builder, digit)
	}
	if len(fraction) > 0 {
		strings.write_string(&builder, number_settings.decimal)
		strings.write_string(&builder, fraction)
	}
	return strings.to_string(builder)
}

KM_PER_MILE :: 1.609344

// A distance in the locale's measurement system: kilometres, or miles where those are used.
format_distance :: proc(ui: ^UI, km: f64, allocator := context.temp_allocator) -> string {
	if ui.locale.metric {
		return fmt.aprintf("%s km", format_fixed(ui, km, 1), allocator = allocator)
	}
	return fmt.aprintf("%s mi", format_fixed(ui, km / KM_PER_MILE, 1), allocator = allocator)
}

// An amount in the given currency sign, placed and separated the locale's way.
format_currency :: proc(
	ui: ^UI,
	amount: f64,
	sign: string,
	allocator := context.temp_allocator,
) -> string {
	number := format_fixed(ui, amount, 2)
	if ui.locale.currency_last {
		return fmt.aprintf("%s\u00a0%s", number, sign, allocator = allocator)
	}
	if strings.has_prefix(number, "-") {
		return fmt.aprintf("-%s%s", sign, number[1:], allocator = allocator)
	}
	return fmt.aprintf("%s%s", sign, number, allocator = allocator)
}

// A time of day, from 0:00 to 23:59.
Time_Of_Day :: struct {
	hour:   int,
	minute: int,
}

// "2:05 PM" on a 12 hour clock, "14:05" on a 24 hour one.
format_time :: proc(
	time_of_day: Time_Of_Day,
	hour_cycle: int,
	allocator := context.temp_allocator,
) -> string {
	hour := clamp(time_of_day.hour, 0, 23)
	minute := clamp(time_of_day.minute, 0, 59)
	if hour_cycle == 12 {
		shown := hour % 12
		if shown == 0 do shown = 12
		meridiem := "PM"
		if hour < 12 do meridiem = "AM"
		return fmt.aprintf("%d:%02d %s", shown, minute, meridiem, allocator = allocator)
	}
	return fmt.aprintf("%02d:%02d", hour, minute, allocator = allocator)
}

@(private = "file")
PSEUDO_FILLER :: "ŀōřēm ĩƥşūm đōŀōř şĩţ ąmēţ ćōńşēćţēţūř ąđĩƥĩşćĩńğ ēŀĩţ "

// en-XA text: the original followed by about 40% more accented letters. Text without letters,
// like numbers and separators, is data rather than a translated string and stays as is.
pseudo_text :: proc(text: string, allocator := context.temp_allocator) -> string {
	count := 0
	letters := false
	for r in text {
		count += 1
		letters ||= unicode.is_letter(r)
	}
	if !letters do return text

	extra := max(2, int(math.ceil(f32(count) * 0.4)))
	builder := strings.builder_make(allocator)
	strings.write_string(&builder, text)
	strings.write_byte(&builder, ' ')
	filler := PSEUDO_FILLER
	filler_offset := 0
	for _ in 0 ..< extra {
		r, size := utf8.decode_rune_in_string(filler[filler_offset:])
		strings.write_rune(&builder, r)
		filler_offset += size
		if filler_offset >= len(filler) do filler_offset = 0
	}
	return strings.to_string(builder)
}

@(private = "file")
Collation_Key :: struct {
	primary:   u32,
	secondary: u8,
	upper:     bool,
}

@(private = "file")
FOLDS := [?]struct {
	letters: string,
	base:    rune,
} {
	{"àáâãäåāăą", 'a'},
	{"çćĉċč", 'c'},
	{"ďđ", 'd'},
	{"èéêëēĕėęě", 'e'},
	{"ĝğġģ", 'g'},
	{"ĥħ", 'h'},
	{"ìíîïĩīĭįı", 'i'},
	{"ĵ", 'j'},
	{"ķ", 'k'},
	{"ĺļľŀł", 'l'},
	{"ñńņňŉ", 'n'},
	{"òóôõöøōŏő", 'o'},
	{"ŕŗř", 'r'},
	{"śŝşšß", 's'},
	{"ţťŧ", 't'},
	{"ùúûüũūŭůűų", 'u'},
	{"ŵ", 'w'},
	{"ýÿŷ", 'y'},
	{"źżž", 'z'},
	{"æ", 'a'},
}

// Letters a language sorts as their own, after a base letter: Swedish puts Å Ä Ö after Z,
// Spanish puts Ñ after N.
@(private = "file")
TAILORINGS := [?]struct {
	language: string,
	letter:   rune,
	after:    rune,
	position: u32,
} {
	{"sv", 'å', 'z', 1},
	{"sv", 'ä', 'z', 2},
	{"sv", 'æ', 'z', 2},
	{"sv", 'ö', 'z', 3},
	{"sv", 'ø', 'z', 3},
	{"es", 'ñ', 'n', 1},
}

@(private = "file")
collation_key :: proc(loc: Locale, codepoint: rune) -> Collation_Key {
	lower := unicode.to_lower(codepoint)
	key := Collation_Key {
		upper = lower != codepoint,
	}
	language := ""
	if len(loc.tag) >= 2 {
		language = loc.tag[:2]
	}
	for tailoring in TAILORINGS {
		if tailoring.letter == lower && strings.equal_fold(tailoring.language, language) {
			key.primary = u32(tailoring.after) * 8 + tailoring.position
			return key
		}
	}
	for fold in FOLDS {
		position := 0
		for letter in fold.letters {
			position += 1
			if letter != lower do continue

			key.primary = u32(fold.base) * 8
			key.secondary = u8(position)
			return key
		}
	}
	if lower >= 'a' && lower <= 'z' {
		key.primary = u32(lower) * 8
	} else {
		key.primary = u32(lower)
		if lower > 'z' {
			key.primary += u32('z') * 8
		}
	}
	return key
}

// Compares two strings the way the locale sorts them: letters before accents before case,
// with the language's own letters in place. Returns -1, 0 or 1.
collate :: proc(loc: Locale, left, right: string) -> int {
	keys :: proc(loc: Locale, text: string) -> []Collation_Key {
		out := make([dynamic]Collation_Key, 0, len(text), context.temp_allocator)
		for r in text {
			append(&out, collation_key(loc, r))
		}
		return out[:]
	}

	left_keys := keys(loc, left)
	right_keys := keys(loc, right)
	shared := min(len(left_keys), len(right_keys))
	for level in 0 ..< 3 {
		for key_idx in 0 ..< shared {
			x := left_keys[key_idx]
			y := right_keys[key_idx]
			switch level {
			case 0:
				if x.primary != y.primary {
					if x.primary < y.primary do return -1

					return 1
				}
			case 1:
				if x.secondary != y.secondary {
					if x.secondary < y.secondary do return -1

					return 1
				}
			case 2:
				if x.upper != y.upper {
					if x.upper do return 1

					return -1
				}
			}
		}
		if level == 0 && len(left_keys) != len(right_keys) {
			if len(left_keys) < len(right_keys) do return -1

			return 1
		}
	}
	return strings.compare(left, right)
}

// Sorts strings in the locale's collation order.
collate_sort :: proc(loc: Locale, items: []string) {
	loc := loc
	context.user_ptr = &loc
	slice.sort_by(items, proc(a, b: string) -> bool {
		return collate((^Locale)(context.user_ptr)^, a, b) < 0
	})
}
