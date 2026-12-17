@tool
extends RefCounted

## Which lines of a piece of GDScript begin inside a text ("""…""", or a quote
## that goes on in the next line). Code that is put into a function gets one tab
## more in every line, but a tab there would become part of the text.


## One value per line of code.split("\n"): true when it begins inside a text.
static func begin_in_text(code: String) -> Array[bool]:
	var out: Array[bool] = [false]
	var quote := ""  # what ends the text that is open
	var i := 0
	while i < code.length():
		var c := code[i]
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
			if end < 0:
				break
			i = end
			continue
		elif c == "\"" or c == "'":
			quote = c.repeat(3) if code.substr(i, 3) == c.repeat(3) else c
			i += quote.length() - 1
		i += 1
	return out
