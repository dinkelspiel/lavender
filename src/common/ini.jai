// Minimal INI editing for freedesktop files (mimeapps.list): read or set `key=value` in a `[Section]`, keeping
// everything else (comments, other sections, order) as written. Pure; unit-tested in tests/run.jai.

ini_get :: (text: string, section: string, key: string) -> string {
    cur := "";
    for raw: split(text, "\n",, temp) {
        line := trim(raw);
        if !line || line[0] == #char "#" continue;
        if line[0] == #char "[" { cur = trim(line, "[] \t"); continue; }
        if cur != section continue;
        eq := find_index_from_left(line, #char "=");
        if eq <= 0 continue;
        if trim(slice(line, 0, eq)) != key continue;
        v := trim(slice(line, eq + 1, line.count - eq - 1));
        // a list "a.desktop;b.desktop;" → the first entry is the default
        sc := find_index_from_left(v, #char ";");
        if sc >= 0 v = slice(v, 0, sc);
        return v;
    }
    return "";
}

// Returns the new text. Replaces the key in `section`, or appends it to that section, or appends the section.
ini_set :: (text: string, section: string, key: string, value: string) -> string {
    lines := split(text, "\n",, temp);
    count := lines.count;
    if count && lines[count - 1] == "" count -= 1;   // trailing newline
    cur := "";
    hit := -1;
    section_end := -1;   // index after the last line of `section`
    for i: 0..count-1 {
        line := trim(lines[i]);
        if line && line[0] == #char "[" { cur = trim(line, "[] \t"); continue; }
        if cur != section continue;
        section_end = i + 1;
        if !line || line[0] == #char "#" continue;
        eq := find_index_from_left(line, #char "=");
        if eq > 0 && trim(slice(line, 0, eq)) == key hit = i;
    }
    if section_end < 0 {
        for i: 0..count-1 if trim(lines[i]) == tprint("[%]", section) section_end = i + 1;   // empty section
    }
    new_line := tprint("%=%", key, value);
    b: String_Builder;
    for i: 0..count-1 {
        if i == hit { append(*b, new_line); append(*b, "\n"); continue; }
        append(*b, lines[i]); append(*b, "\n");
        if hit < 0 && i + 1 == section_end { append(*b, new_line); append(*b, "\n"); }
    }
    if hit < 0 && section_end < 0 {
        if count && trim(lines[count - 1]) append(*b, "\n");
        print_to_builder(*b, "[%]\n%\n", section, new_line);
    }
    return builder_to_string(*b);
}
