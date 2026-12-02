// Minimal JSON parser (enough for lavender IPC). Allocates with the context allocator (use temp per message).

Json_Kind :: enum u8 { NULL; BOOL; NUMBER; STRING; ARRAY; OBJECT; }

Json :: struct {
    kind:   Json_Kind;
    b:      bool;
    n:      float64;
    s:      string;
    items:  [..] *Json;      // array items or object values
    keys:   [..] string;     // object keys
}

json_parse :: (text: string) -> *Json, bool {
    p := Json_Parser.{src = text};
    v := parse_value(*p);
    return v, v != null && !p.failed;
}

json_field :: (j: *Json, key: string) -> *Json {
    if !j || j.kind != .OBJECT return *JSON_NULL;
    for j.keys if it == key return j.items[it_index];
    return *JSON_NULL;
}

json_int  :: (j: *Json, default := 0) -> int { if !j || j.kind != .NUMBER return default; return cast(int) j.n; }
json_num  :: (j: *Json, default := 0.0) -> float64 { if !j || j.kind != .NUMBER return default; return j.n; }
json_bool :: (j: *Json) -> bool { return j && j.kind == .BOOL && j.b; }
json_text :: (j: *Json) -> string { if !j || j.kind != .STRING return ""; return j.s; }

JSON_NULL: Json;

#scope_file

Json_Parser :: struct { src: string; pos: int; failed: bool; }

skip_ws :: (p: *Json_Parser) {
    while p.pos < p.src.count {
        c := p.src[p.pos];
        if c != #char " " && c != #char "\n" && c != #char "\r" && c != #char "\t" break;
        p.pos += 1;
    }
}

parse_value :: (p: *Json_Parser) -> *Json {
    skip_ws(p);
    if p.pos >= p.src.count { p.failed = true; return null; }
    c := p.src[p.pos];
    j := New(Json);
    if c == #char "{" {
        j.kind = .OBJECT;
        p.pos += 1;
        skip_ws(p);
        if p.pos < p.src.count && p.src[p.pos] == #char "}" { p.pos += 1; return j; }
        while true {
            skip_ws(p);
            if p.pos >= p.src.count || p.src[p.pos] != #char "\"" { p.failed = true; return j; }
            key := parse_string(p);
            skip_ws(p);
            if p.pos >= p.src.count || p.src[p.pos] != #char ":" { p.failed = true; return j; }
            p.pos += 1;
            v := parse_value(p);
            if !v return j;
            array_add(*j.keys, key);
            array_add(*j.items, v);
            skip_ws(p);
            if p.pos < p.src.count && p.src[p.pos] == #char "," { p.pos += 1; continue; }
            if p.pos < p.src.count && p.src[p.pos] == #char "}" { p.pos += 1; break; }
            p.failed = true; break;
        }
    } else if c == #char "[" {
        j.kind = .ARRAY;
        p.pos += 1;
        skip_ws(p);
        if p.pos < p.src.count && p.src[p.pos] == #char "]" { p.pos += 1; return j; }
        while true {
            v := parse_value(p);
            if !v return j;
            array_add(*j.items, v);
            skip_ws(p);
            if p.pos < p.src.count && p.src[p.pos] == #char "," { p.pos += 1; continue; }
            if p.pos < p.src.count && p.src[p.pos] == #char "]" { p.pos += 1; break; }
            p.failed = true; break;
        }
    } else if c == #char "\"" {
        j.kind = .STRING;
        j.s = parse_string(p);
    } else if c == #char "t" && begins_with(slice(p.src, p.pos, p.src.count - p.pos), "true") {
        j.kind = .BOOL; j.b = true; p.pos += 4;
    } else if c == #char "f" && begins_with(slice(p.src, p.pos, p.src.count - p.pos), "false") {
        j.kind = .BOOL; j.b = false; p.pos += 5;
    } else if c == #char "n" && begins_with(slice(p.src, p.pos, p.src.count - p.pos), "null") {
        j.kind = .NULL; p.pos += 4;
    } else {
        j.kind = .NUMBER;
        start := p.pos;
        while p.pos < p.src.count {
            ch := p.src[p.pos];
            if (ch >= #char "0" && ch <= #char "9") || ch == #char "-" || ch == #char "+" || ch == #char "." || ch == #char "e" || ch == #char "E" p.pos += 1;
            else break;
        }
        if p.pos == start { p.failed = true; return null; }
        v, ok := string_to_float64(slice(p.src, start, p.pos - start));
        j.n = v;
        if !ok p.failed = true;
    }
    return j;
}

parse_string :: (p: *Json_Parser) -> string {
    p.pos += 1;   // opening quote
    b: String_Builder;
    while p.pos < p.src.count {
        c := p.src[p.pos];
        if c == #char "\"" { p.pos += 1; break; }
        if c == #char "\\" && p.pos + 1 < p.src.count {
            e := p.src[p.pos + 1];
            p.pos += 2;
            if e == {
                case #char "n"; append(*b, "\n");
                case #char "t"; append(*b, "\t");
                case #char "r"; append(*b, "\r");
                case #char "u";
                    if p.pos + 4 <= p.src.count {
                        hex := slice(p.src, p.pos, 4);
                        v, ok := string_to_int(hex, 16);
                        if ok && v < 0x80 append(*b, cast(u8) v);
                        else append(*b, "?");
                        p.pos += 4;
                    }
                case; append(*b, e);
            }
            continue;
        }
        append(*b, c);
        p.pos += 1;
    }
    return builder_to_string(*b);
}
