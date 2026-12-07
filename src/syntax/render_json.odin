// The JSON form of a diagnostic (docs/diagnostics.md, The JSON form): one
// object a line, its keys in the order given there, then one summary line.
package syntax

import "core:fmt"
import "core:io"
import "core:strings"

// The most notes and edits one diagnostic carries in JSON; the bytes of edit
// text are bounded by FIX_BYTES.
JSON_NOTES :: 8
JSON_EDITS :: 16

// A diagnostic as its JSON line takes it. The stages past verify are not
// stages of this package, so the names are given as text.
Json_Diagnostic :: struct {
	code, stage, message: string,
	span:                 Span,
	args:                 []Arg,
	fix:                  Maybe(Fix),
	notes:                []Note,
}

STAGE_TEXT := [Stage]string {
	.Lex     = "lex",
	.Parse   = "parse",
	.Resolve = "resolve",
	.Check   = "check",
	.Verify  = "verify",
}

// Every diagnostic of a file, a line each, then the summary.
render_json :: proc(out: io.Writer, file, source: string, diagnostics: []Diagnostic) {
	lines := index_lines(source)
	defer delete(lines.starts)
	for d in diagnostics {
		message := fill(CATALOGUE[d.code].template, d.args, context.temp_allocator)
		json_line(out, file, lines, {fmt.tprint(d.code), STAGE_TEXT[CATALOGUE[d.code].stage], message, d.span, d.args, d.fix, d.notes})
	}
	json_summary(out, len(diagnostics))
}

// One diagnostic's line.
render_json_one :: proc(out: io.Writer, file, source: string, d: Json_Diagnostic) {
	lines := index_lines(source)
	defer delete(lines.starts)
	json_line(out, file, lines, d)
}

// The last line of every JSON answer. Every diagnostic is an error and none
// is left out.
json_summary :: proc(out: io.Writer, errors: int) {
	io.write_string(out, `{"summary":{"errors":`)
	io.write_int(out, errors)
	io.write_string(out, `,"warnings":0,"shown":`)
	io.write_int(out, errors)
	io.write_string(out, `,"omitted":0}}` + "\n")
}

// text as a JSON string. Bytes that are not UTF-8 become U+FFFD.
json_string :: proc(out: io.Writer, text: string) {
	valid := strings.to_valid_utf8(text, "�", context.temp_allocator)
	io.write_byte(out, '"')
	// Only the quote, the backslash and the control bytes are escaped, and
	// none of them is part of a longer rune.
	for i in 0 ..< len(valid) {
		switch c := valid[i]; {
		case c == '"' || c == '\\':
			io.write_byte(out, '\\')
			io.write_byte(out, c)
		case c == '\n':
			io.write_string(out, `\n`)
		case c < 0x20:
			fmt.wprintf(out, `\u%04x`, c)
		case:
			io.write_byte(out, c)
		}
	}
	io.write_byte(out, '"')
}

// {"file":F,"start":POS,"end":POS}, the position of a span in source.
json_span :: proc(out: io.Writer, file, source: string, span: Span) {
	lines := index_lines(source)
	defer delete(lines.starts)
	span_object(out, file, lines, span)
}

@(private = "file")
span_object :: proc(out: io.Writer, file: string, lines: Lines, span: Span) {
	io.write_string(out, `{"file":`)
	json_string(out, file)
	place(out, lines, `,"start":{"line":`, span.start)
	place(out, lines, `,"end":{"line":`, span.end)
	io.write_byte(out, '}')
}

@(private = "file")
place :: proc(out: io.Writer, lines: Lines, opening: string, offset: int) {
	line, col := position(lines, offset)
	io.write_string(out, opening)
	io.write_int(out, line)
	io.write_string(out, `,"col":`)
	io.write_int(out, col)
	io.write_string(out, `,"byte":`)
	io.write_int(out, offset)
	io.write_byte(out, '}')
}

@(private = "file")
json_line :: proc(out: io.Writer, file: string, lines: Lines, d: Json_Diagnostic) {
	io.write_string(out, `{"code":`)
	json_string(out, d.code)
	io.write_string(out, `,"severity":"error","stage":`)
	json_string(out, d.stage)
	io.write_string(out, `,"span":`)
	span_object(out, file, lines, d.span)
	io.write_string(out, `,"message":`)
	json_string(out, d.message)
	io.write_string(out, `,"args":{`)
	for arg, i in d.args {
		if i > 0 { io.write_byte(out, ',') }
		json_string(out, arg.name)
		io.write_byte(out, ':')
		json_string(out, arg.value)
	}
	io.write_string(out, `},"fix":`)
	fix, has_fix := d.fix.?
	withheld := has_fix && (len(fix.edits) > JSON_EDITS || edit_bytes(fix) > FIX_BYTES)
	if has_fix {
		io.write_string(out, `{"certain":true,"edits":` if fix.certain else `{"certain":false,"edits":`)
		if withheld {
			io.write_string(out, "null}")
		} else {
			io.write_byte(out, '[')
			for e, i in fix.edits {
				if i > 0 { io.write_byte(out, ',') }
				io.write_string(out, `{"span":`)
				span_object(out, file, lines, e.span)
				io.write_string(out, `,"text":`)
				json_string(out, e.text)
				io.write_byte(out, '}')
			}
			io.write_string(out, "]}")
		}
	} else {
		io.write_string(out, "null")
	}
	io.write_string(out, `,"notes":[`)
	for note, i in d.notes[:min(len(d.notes), JSON_NOTES)] {
		if i > 0 { io.write_byte(out, ',') }
		io.write_string(out, `{"span":`)
		span_object(out, file, lines, note.span)
		io.write_string(out, `,"message":`)
		json_string(out, note.message)
		io.write_byte(out, '}')
	}
	io.write_byte(out, ']')
	more := len(d.notes) - JSON_NOTES
	if more > 0 || withheld {
		io.write_string(out, `,"omitted":{`)
		separator := ""
		if more > 0 {
			fmt.wprintf(out, `"notes":%d`, more)
			separator = ","
		}
		if withheld { fmt.wprintf(out, `%s"edits":%d,"edit_bytes":%d`, separator, len(fix.edits), edit_bytes(fix)) }
		io.write_byte(out, '}')
	}
	io.write_string(out, "}\n")
}

// The line and column, both from 1, of the byte at offset of source.
line_and_column :: proc(source: string, offset: int) -> (line, col: int) {
	lines := index_lines(source)
	defer delete(lines.starts)
	return position(lines, offset)
}
