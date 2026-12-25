package design

import "core:math"
import "core:strconv"

// PATH_BREAK stands between the subpaths of a clip-path's points: no edge meets it.
PATH_BREAK :: 1e9

// PATH_STEP is about how many px of a curve each of its straight pieces covers.
PATH_STEP :: 2.0
PATH_MAX_PIECES :: 48

@(private = "file")
Path_Reader :: struct {
	data: string,
	at:   int,
}

@(private = "file")
path_skip :: proc(reader: ^Path_Reader) {
	for reader.at < len(reader.data) {
		switch reader.data[reader.at] {
		case ' ', ',', '\t', '\n', '\r', '\f':
			reader.at += 1
		case:
			return
		}
	}
}

// path_number reads the next number, which only a sign or a second dot may part from the last one.
@(private = "file")
path_number :: proc(reader: ^Path_Reader) -> (f64, bool) {
	path_skip(reader)
	start := reader.at
	end := start
	if end < len(reader.data) && (reader.data[end] == '-' || reader.data[end] == '+') do end += 1

	dotted := false
	digits := 0
	scan: for end < len(reader.data) {
		switch reader.data[end] {
		case '0' ..= '9':
			digits += 1
		case '.':
			if dotted do break scan
			dotted = true
		case 'e', 'E':
			if digits == 0 do break scan
			if end + 1 < len(reader.data) &&
			   (reader.data[end + 1] == '-' || reader.data[end + 1] == '+') {
				end += 1
			}
		case:
			break scan
		}
		end += 1
	}
	if digits == 0 do return 0, false

	value, ok := strconv.parse_f64(reader.data[start:end])
	if !ok do return 0, false

	reader.at = end
	return value, true
}

// path_flag reads an arc's flag, one digit that the next number can follow without a space.
@(private = "file")
path_flag :: proc(reader: ^Path_Reader) -> (bool, bool) {
	path_skip(reader)
	if reader.at >= len(reader.data) do return false, false

	char := reader.data[reader.at]
	if char != '0' && char != '1' do return false, false

	reader.at += 1
	return char == '1', true
}

@(private = "file")
path_cubic :: proc(points: ^[dynamic][2]f64, p0, p1, p2, p3: [2]f64) {
	length :=
		math.hypot(p1.x - p0.x, p1.y - p0.y) +
		math.hypot(p2.x - p1.x, p2.y - p1.y) +
		math.hypot(p3.x - p2.x, p3.y - p2.y)
	pieces := clamp(int(math.ceil(length / PATH_STEP)), 4, PATH_MAX_PIECES)
	for i in 1 ..= pieces {
		t := f64(i) / f64(pieces)
		u := 1 - t
		append(points, u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3)
	}
}

// path_arc adds an SVG arc from one point to another as short lines.
@(private = "file")
path_arc :: proc(
	points: ^[dynamic][2]f64,
	from, to, radii: [2]f64,
	degrees: f64,
	large, sweep: bool,
) {
	rx := abs(radii.x)
	ry := abs(radii.y)
	if rx == 0 || ry == 0 || from == to {
		append(points, to)
		return
	}

	// SVG's conversion from end points to a centre.
	turn := degrees * math.PI / 180
	c := math.cos(turn)
	s := math.sin(turn)
	half := (from - to) / 2
	x := c * half.x + s * half.y
	y := c * half.y - s * half.x
	reach := x * x / (rx * rx) + y * y / (ry * ry)
	if reach > 1 {
		rx *= math.sqrt(reach)
		ry *= math.sqrt(reach)
	}

	below := rx * rx * y * y + ry * ry * x * x
	root := math.sqrt(max(rx * rx * ry * ry - below, 0) / below)
	if large == sweep do root = -root
	middle := [2]f64{root * rx * y / ry, -root * ry * x / rx}
	center := (from + to) / 2 + [2]f64{c * middle.x - s * middle.y, s * middle.x + c * middle.y}

	start := math.atan2((y - middle.y) / ry, (x - middle.x) / rx)
	end := math.atan2((-y - middle.y) / ry, (-x - middle.x) / rx)
	span := end - start
	if sweep && span < 0 do span += 2 * math.PI
	if !sweep && span > 0 do span -= 2 * math.PI

	length := abs(span) * max(rx, ry)
	pieces := clamp(int(math.ceil(length / PATH_STEP)), 4, PATH_MAX_PIECES)
	for i in 1 ..< pieces {
		angle := start + span * f64(i) / f64(pieces)
		across := rx * math.cos(angle)
		down := ry * math.sin(angle)
		append(points, center + [2]f64{c * across - s * down, s * across + c * down})
	}
	append(points, to)
}

// path_points flattens SVG path data into the points of its subpaths, each closed and followed by
// PATH_BREAK when there is more than one.
path_points :: proc(data: string) -> ([dynamic][2]f64, bool) {
	reader := Path_Reader {
		data = data,
	}
	points: [dynamic][2]f64
	subpaths := 0
	first := 0
	command: u8
	at, start, control: [2]f64
	previous: u8

	subpath_end :: proc(points: ^[dynamic][2]f64, first: ^int, subpaths: ^int) {
		if len(points) - first^ < 3 {
			resize(points, first^)
			return
		}

		append(points, points[first^])
		append(points, [2]f64{PATH_BREAK, PATH_BREAK})
		first^ = len(points)
		subpaths^ += 1
	}

	for {
		path_skip(&reader)
		if reader.at >= len(data) do break

		char := data[reader.at]
		switch char {
		case 'a' ..= 'z', 'A' ..= 'Z':
			command = char
			reader.at += 1
		case:
			// Numbers alone repeat the last command, a move as lines.
			if command == 0 || command == 'z' || command == 'Z' do return nil, false
			if command == 'm' do command = 'l'
			if command == 'M' do command = 'L'
		}
		if previous == 0 && command != 'm' && command != 'M' do return nil, false

		relative := command >= 'a'
		kind := command
		if relative do kind -= 'a' - 'A'
		base: [2]f64
		if relative do base = at

		if len(points) == first && kind != 'M' && kind != 'Z' do append(&points, start)

		values: [6]f64
		count := 0
		switch kind {
		case 'M', 'L', 'T':
			count = 2
		case 'H', 'V':
			count = 1
		case 'S', 'Q':
			count = 4
		case 'C':
			count = 6
		case 'Z':
		case 'A':
			count = 3
		case:
			return nil, false
		}
		for i in 0 ..< count {
			value, ok := path_number(&reader)
			if !ok do return nil, false

			values[i] = value
		}
		a := base + [2]f64{values[0], values[1]}
		b := base + [2]f64{values[2], values[3]}
		c := base + [2]f64{values[4], values[5]}

		switch kind {
		case 'M':
			subpath_end(&points, &first, &subpaths)
			at = a
			start = a
			append(&points, at)

		case 'L':
			at = a
			append(&points, at)

		case 'H':
			at.x = base.x + values[0]
			append(&points, at)

		case 'V':
			at.y = base.y + values[0]
			append(&points, at)

		case 'C':
			path_cubic(&points, at, a, b, c)
			control = b
			at = c

		case 'S':
			first_control := at
			if previous == 'C' || previous == 'S' do first_control = 2 * at - control
			path_cubic(&points, at, first_control, a, b)
			control = a
			at = b

		case 'Q', 'T':
			end := b
			if kind == 'T' {
				end = a
				a = at
				if previous == 'Q' || previous == 'T' do a = 2 * at - control
			}
			path_cubic(&points, at, at + (a - at) * 2 / 3, end + (a - end) * 2 / 3, end)
			control = a
			at = end

		case 'A':
			large, large_ok := path_flag(&reader)
			sweep, sweep_ok := path_flag(&reader)
			x, x_ok := path_number(&reader)
			y, y_ok := path_number(&reader)
			if !large_ok || !sweep_ok || !x_ok || !y_ok do return nil, false

			end := base + [2]f64{x, y}
			path_arc(&points, at, end, {values[0], values[1]}, values[2], large, sweep)
			at = end

		case 'Z':
			subpath_end(&points, &first, &subpaths)
			at = start
		}
		previous = kind
	}

	subpath_end(&points, &first, &subpaths)
	if subpaths == 0 do return nil, false

	// One subpath needs no break: the shader closes it.
	if subpaths == 1 do resize(&points, len(points) - 2)
	return points, true
}
