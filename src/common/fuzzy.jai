// Fuzzy matching for the app picker (pure; tested in tests/run.jai).

// fzf-flavoured subsequence score of `query` in `text` (both lower-case). 0 = no match.
fuzzy_score :: (text: string, query: string) -> float {
    if !query.count return 1;
    if !text.count return 0;
    // tiers: whole-text prefix > substring at a word start > any substring > scattered subsequence
    sub := find_index_from_left(text, query);
    if sub == 0 return 1000 - cast(float) text.count;
    if sub > 0 {
        i := sub;
        while i >= 0 {
            if i == 0 || is_word_sep(text[i - 1]) return 700 - cast(float) text.count;   // e.g. "libreoffice calc"
            nxt := find_index_from_left(text, query, i + 1);
            if nxt < 0 break;
            i = nxt;
        }
        return 400 - cast(float) text.count;
    }
    // greedy left-to-right subsequence with bonuses
    score := 0.0;
    ti := 0;
    prev_match := -2;
    for qi: 0..query.count-1 {
        qc := query[qi];
        found := -1;
        while ti < text.count {
            if text[ti] == qc { found = ti; break; }
            ti += 1;
        }
        if found < 0 return 0;
        s := 16.0;
        if found == prev_match + 1 s += 12;                                    // consecutive
        if found == 0 s += 20;                                                // start of text
        else {
            if is_word_sep(text[found - 1]) s += 14;   // word start
        }
        if prev_match >= 0 s -= cast(float) min(found - prev_match - 1, 10) * 1.5;               // gap penalty
        score += s;
        prev_match = found;
        ti += 1;
    }
    return score - cast(float) text.count * 0.2;   // shorter names rank higher
}

is_word_sep :: (c: u8) -> bool { return c == #char " " || c == #char "-" || c == #char "_" || c == #char "." || c == #char "/"; }

