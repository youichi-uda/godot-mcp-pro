@tool
extends RefCounted

## Compares texts line by line: to show a change, and to take one change out of
## a text that was changed again since.

const SMALL := 250000  # cells of the exact comparison
const MAX_LINE := 1000  # characters that are shown of a line


## Lines with their line ends, so that putting them together gives the same text.
static func lines(text: String) -> PackedStringArray:
	var out := text.split("\n")
	for i in out.size() - 1:
		out[i] += "\n"
	if out[-1].is_empty():
		out.resize(out.size() - 1)
	return out


## Where b differs from a: [[from, to, from, to], ...], first in a, then in b.
static func changes(a: PackedStringArray, b: PackedStringArray) -> Array:
	var out: Array = []
	_compare(a, 0, a.size(), b, 0, b.size(), out)
	return out


static func _compare(a: PackedStringArray, a0: int, a1: int, b: PackedStringArray, b0: int, b1: int, out: Array) -> void:
	while a0 < a1 and b0 < b1 and a[a0] == b[b0]:
		a0 += 1
		b0 += 1
	while a0 < a1 and b0 < b1 and a[a1 - 1] == b[b1 - 1]:
		a1 -= 1
		b1 -= 1
	if a0 == a1 and b0 == b1:
		return
	var pairs: Array = []
	if a0 < a1 and b0 < b1:
		pairs = _common(a, a0, a1, b, b0, b1) if (a1 - a0) * (b1 - b0) <= SMALL else _anchors(a, a0, a1, b, b0, b1)
	if pairs.is_empty():
		out.append([a0, a1, b0, b1])
		return
	var exact := (a1 - a0) * (b1 - b0) <= SMALL
	for pair: Array in pairs + [[a1, b1]]:
		if exact:
			if a0 < pair[0] or b0 < pair[1]:
				out.append([a0, pair[0], b0, pair[1]])
		else:
			_compare(a, a0, pair[0], b, b0, pair[1], out)
		a0 = pair[0] + 1
		b0 = pair[1] + 1


## The longest common part of two short pieces.
static func _common(a: PackedStringArray, a0: int, a1: int, b: PackedStringArray, b0: int, b1: int) -> Array:
	var width := b1 - b0 + 1
	var table := PackedInt32Array()
	table.resize((a1 - a0 + 1) * width)
	for i in range(a1 - a0 - 1, -1, -1):
		for j in range(b1 - b0 - 1, -1, -1):
			table[i * width + j] = table[(i + 1) * width + j + 1] + 1 if a[a0 + i] == b[b0 + j] \
					else maxi(table[(i + 1) * width + j], table[i * width + j + 1])
	var out: Array = []
	var i := 0
	var j := 0
	while i < a1 - a0 and j < b1 - b0:
		if a[a0 + i] == b[b0 + j]:
			out.append([a0 + i, b0 + j])
			i += 1
			j += 1
		elif table[(i + 1) * width + j] >= table[i * width + j + 1]:
			i += 1
		else:
			j += 1
	return out


## For long pieces: lines that are there once in each, in the same order.
static func _anchors(a: PackedStringArray, a0: int, a1: int, b: PackedStringArray, b0: int, b1: int) -> Array:
	var count := {}
	for i in range(a0, a1):
		count[a[i]] = [count.get(a[i], [0])[0] + 1, i, 0, 0]
	for j in range(b0, b1):
		if count.has(b[j]):
			count[b[j]][2] += 1
			count[b[j]][3] = j
	var once: Array = []
	for i in range(a0, a1):
		var c: Array = count[a[i]]
		if c[0] == 1 and c[2] == 1:
			once.append([i, c[3]])
	# The longest rising row of positions in b.
	var ends: Array = []  # index into once
	var before := PackedInt32Array()
	before.resize(once.size())
	for k in once.size():
		var low := 0
		var high := ends.size()
		while low < high:
			var mid := (low + high) / 2
			if once[ends[mid]][1] < once[k][1]:
				low = mid + 1
			else:
				high = mid
		before[k] = ends[low - 1] if low > 0 else -1
		if low == ends.size():
			ends.append(k)
		else:
			ends[low] = k
	var out: Array = []
	var at: int = ends[-1] if not ends.is_empty() else -1
	while at >= 0:
		out.append(once[at])
		at = before[at]
	out.reverse()
	return out


## The differences as text, with a few lines around them. {text, added, removed, cut}
static func show(old_text: String, new_text: String, max_lines: int = 200, around: int = 2) -> Dictionary:
	var a := lines(old_text)
	var b := lines(new_text)
	var out := PackedStringArray()
	var added := 0
	var removed := 0
	var hunks := changes(a, b)
	for i in hunks.size():
		var h: Array = hunks[i]
		added += h[3] - h[2]
		removed += h[1] - h[0]
		if out.size() > max_lines or max_lines <= 0:
			continue
		var start: int = maxi(h[0] - around, hunks[i - 1][1] if i > 0 else 0)
		if i == 0 or start > hunks[i - 1][1] + around:
			out.append("@@ line %d @@" % (h[2] + 1))
		else:
			start = mini(h[0], hunks[i - 1][1] + around)
		for k in range(start, h[0]):
			out.append("  " + _plain(a[k]))
		for k in range(h[0], h[1]):
			out.append("- " + _plain(a[k]))
		for k in range(h[2], h[3]):
			out.append("+ " + _plain(b[k]))
		var until: int = mini(h[1] + around, hunks[i + 1][0] if i + 1 < hunks.size() else a.size())
		for k in range(h[1], until):
			out.append("  " + _plain(a[k]))
	var cut := out.size() > max_lines or (max_lines <= 0 and old_text != new_text)
	if cut:
		out.resize(maxi(max_lines, 0))
	elif hunks.is_empty() and old_text != new_text:
		out.append("(only line ends differ)")
	return {"text": "\n".join(out), "added": added, "removed": removed, "cut": cut}


## A file can be one line of a megabyte.
static func _plain(line: String) -> String:
	line = line.trim_suffix("\n").trim_suffix("\r")
	return line if line.length() <= MAX_LINE else line.left(MAX_LINE) + " … (%d characters)" % line.length()


## `theirs` with the change from `base` to `mine` made in it as well, or null when
## both changed the same or neighbouring lines.
static func merge(base: String, mine: String, theirs: String) -> Variant:
	var b := lines(base)
	var m := lines(mine)
	var t := lines(theirs)
	# Both lists are in order, and the changes of one list never touch each other.
	var ours := changes(b, m)
	var others := changes(b, t)
	var all: Array = []
	var i := 0
	var j := 0
	while i < ours.size() or j < others.size():
		var one: Array = [ours[i][0], ours[i][1], m.slice(ours[i][2], ours[i][3])] if i < ours.size() else []
		var other: Array = [others[j][0], others[j][1], t.slice(others[j][2], others[j][3])] if j < others.size() else []
		if not one.is_empty() and not other.is_empty() and one[0] <= other[1] and other[0] <= one[1]:
			if one != other:
				return null
			j += 1  # both changed the same
		if other.is_empty() or (not one.is_empty() and one[0] <= other[0]):
			all.append(one)
			i += 1
		else:
			all.append(other)
			j += 1
	var out := PackedStringArray()
	var at := 0
	for one: Array in all:
		out.append_array(b.slice(at, one[0]))
		out.append_array(one[2])
		at = one[1]
	out.append_array(b.slice(at))
	return "".join(out)
