@tool
extends RefCounted

## Which lines of a piece of GDScript begin inside a text ("""…""", or a quote
## that goes on in the next line). Code that is put into a function gets one tab
## more in every line, but a tab there would become part of the text.


## Functions at the first column of `code` cannot stand inside the function that
## the rest of the code is put into. {"functions": …, "body": …}: both are texts.
## `nothing_to_run`: only functions, and nobody calls one. `function_lines` and
## `body_lines`: which line of `code`, from 1, each line of them was.
static func split_functions(code: String) -> Dictionary:
	var lines := code.split("\n")
	var in_text := begin_in_text(code)
	var functions: PackedStringArray = []
	var body: PackedStringArray = []
	var function_lines: Array[int] = []
	var body_lines: Array[int] = []
	var starts: Array[int] = []  # lines of `code` with the head of a function
	var ends: Array[int] = []
	var only_functions := true
	var inside := false
	for i in lines.size():
		var line := lines[i]
		if not in_text[i] and not line.strip_edges().is_empty():
			if line.begins_with("func ") or line.begins_with("static func "):
				inside = true
				starts.append(i)
				ends.append(i)
			elif not line[0] in ["\t", " ", ")", "]", "}", "#"]:
				inside = false
			elif line[0] == "#" and inside:
				# A comment between two lines of a function, or after it.
				var next := i + 1
				while next < lines.size() and (lines[next].strip_edges().is_empty() or lines[next][0] == "#"):
					next += 1
				inside = next < lines.size() and lines[next][0] in ["\t", " "]
		if inside:
			ends[-1] = i
		elif not line.strip_edges().is_empty() and not line.begins_with("#"):
			only_functions = false
		(functions if inside else body).append(line)
		(function_lines if inside else body_lines).append(i + 1)
	var out := {"functions": "\n".join(functions), "body": "\n".join(body), "nothing_to_run": only_functions and not starts.is_empty(), "function_lines": function_lines, "body_lines": body_lines}
	if not out["nothing_to_run"]:
		return out

	# Everything in a function run() that nobody calls: its lines are the code. The
	# function stays where it is as well, so that its return type is checked.
	var head := RegEx.create_from_string("^func (run|_run|main)\\(\\s*\\)\\s*(?:->[^:]+)?:(.*)$")
	var entry := -1
	for n in starts.size():
		if head.search(lines[starts[n]]) != null:
			if entry >= 0:
				return out
			entry = n
	if entry < 0:
		return out
	var m := head.search(lines[starts[entry]])
	var named := RegEx.create_from_string("(?<![\\w.$%%/])%s\\b|\\bself\\.%s\\b" % [m.get_string(1), m.get_string(1)])
	var plain := without_texts(code).split("\n")
	var own: PackedStringArray = [m.get_string(2).strip_edges(true, false)]
	var own_lines: Array[int] = [starts[entry] + 1]
	for i in lines.size():
		if i == starts[entry]:
			continue
		if named.search(plain[i]) != null:
			return out  # it calls itself, or another function does
		if i > starts[entry] and i <= ends[entry]:
			own.append(lines[i] if in_text[i] else lines[i].trim_prefix("\t"))
			own_lines.append(i + 1)
	return {"functions": out["functions"], "body": "\n".join(own), "nothing_to_run": false, "function_lines": function_lines, "body_lines": own_lines}


## `source` with `var name = ` instead of `var name := ` in this line (from 1), or
## in one of the two before it, where a long statement began. "" when it is not there.
static func without_inferred_type(source: String, line: int, variable: String) -> String:
	var lines := source.split("\n")
	var plain := without_texts(source).split("\n")
	var declared := RegEx.create_from_string("\\bvar\\s+%s\\s*(:)\\s*=" % variable)
	for at in range(mini(line, lines.size()) - 1, maxi(line - 4, -1), -1):
		var m := declared.search(plain[at])
		if m != null:
			lines[at] = lines[at].left(m.get_start(1)) + lines[at].substr(m.get_start(1) + 1)
			return "\n".join(lines)
	return ""


## For the person or AI that sent the code.
const NOTHING_TO_RUN := "Nothing was run: the code only defines functions, and nobody calls them. Add a line that calls one, for example at the end, without indentation."


## Leading spaces as tabs, the smallest indentation being one step.
static func with_tabs(code: String) -> String:
	var lines := code.split("\n")
	var in_text := begin_in_text(code)
	var step := 0
	for i in lines.size():
		var spaces := lines[i].length() - lines[i].lstrip(" ").length()
		if not in_text[i] and spaces > 0 and (step == 0 or spaces < step):
			step = spaces
	if step == 0:
		return code
	var unit := " ".repeat(step)
	for i in lines.size():
		if in_text[i]:
			continue
		var rest := lines[i]
		var tabs := ""
		while rest.begins_with(unit):
			tabs += "\t"
			rest = rest.substr(step)
		lines[i] = tabs + rest
	return "\n".join(lines)


static func one_tab_more(code: String) -> String:
	var lines := code.split("\n")
	var in_text := begin_in_text(code)
	for i in lines.size():
		if not in_text[i]:
			lines[i] = "\t" + lines[i]
	return "\n".join(lines)


## The same lines, with a space for every character of a text or a comment.
static func without_texts(code: String) -> String:
	var marks := PackedByteArray()
	begin_in_text(code, marks)
	var out := PackedStringArray()
	for i in code.length():
		out.append(code[i] if marks[i] == 0 or code[i] == "\n" else " ")
	return "".join(out)


## One value per line of code.split("\n"): true when it begins inside a text.
## `marks` gets 1 for every character of a text or a comment.
static func begin_in_text(code: String, marks := PackedByteArray()) -> Array[bool]:
	marks.resize(code.length())
	marks.fill(0)
	var out: Array[bool] = [false]
	var quote := ""  # what ends the text that is open
	var i := 0
	while i < code.length():
		var c := code[i]
		var from := i
		var was_text := not quote.is_empty()
		if c == "\n":
			out.append(not quote.is_empty())
		elif not quote.is_empty():
			if c == "\\":  # the next character does not end it, in r"…" neither
				i += 1
				if i < code.length() and code[i] == "\n":
					out.append(true)
			elif code.substr(i, quote.length()) == quote:
				i += quote.length() - 1
				quote = ""
		elif c == "#":
			var end := code.find("\n", i)
			for at in range(i, end if end >= 0 else code.length()):
				marks[at] = 1
			if end < 0:
				break
			i = end
			continue
		elif c == "\"" or c == "'":
			quote = c.repeat(3) if code.substr(i, 3) == c.repeat(3) else c
			i += quote.length() - 1
		i += 1
		if was_text or not quote.is_empty():
			for at in range(from, mini(i, code.length())):
				marks[at] = 1
	return out
