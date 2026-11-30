package main

import (
	"bytes"
	"encoding/json"
)

// jsonStr is json_str from src/60-json.sh: the quoted JSON string the artifact
// emits, byte-wise, so a multibyte glyph is re-emitted unchanged and a control
// byte becomes the same \u00XX escape. encoding/json would also escape <, >
// and &, which the bash output does not, and the ported views are compared
// against it.
func jsonStr(s string) string {
	var b bytes.Buffer
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\':
			b.WriteString(`\\`)
		case '"':
			b.WriteString(`\"`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if c < 0x20 || c == 0x7f {
				const hex = "0123456789abcdef"
				b.WriteString(`\u00`)
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

// jsonNullableStr is json_nullable_str: null for empty and for the `-` the
// human views print for "not applicable".
func jsonNullableStr(v string) string {
	if v == "" || v == "-" {
		return "null"
	}
	return jsonStr(v)
}

// jsonNullableNum is json_nullable_num: a bare number, null otherwise.
func jsonNullableNum(v string) string {
	if isNum(v) {
		return v
	}
	return "null"
}

// encodeIndent is `json.dumps(value, ensure_ascii=False, indent=2)` with the
// trailing newline the callers add themselves. Encoder.Encode ends the value
// with one newline; it is removed here so a caller can count the bytes the
// bash renderer counts.
func encodeIndent(v any) (string, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(v); err != nil {
		return "", err
	}
	out := buf.Bytes()
	if len(out) > 0 && out[len(out)-1] == '\n' {
		out = out[:len(out)-1]
	}
	return string(out), nil
}
