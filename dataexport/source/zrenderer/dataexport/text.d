module zrenderer.dataexport.text;

/**
  Converts a text of the client to UTF-8. The files of a client are a mix of UTF-8, Windows-1252 (Portuguese,
  Spanish, English) and Windows-949 (Korean) and nothing tells which one was used.
 */
string decodeText(string raw)
{
    import std.algorithm.searching : all, any, canFind;
    import std.encoding : transcode, Windows1252String;
    import std.string : representation;
    import std.utf : toUTF8, UTFException, validate;
    import zencoding.windows949 : fromWindows949;

    const bytes = raw.representation;
    if (bytes.all!(b => b < 0x80))
    {
        return raw;
    }

    try
    {
        validate(raw);
        return raw;
    }
    catch (UTFException)
    {
    }

    // High bytes of western texts: ÀÁÂÃÇÉÊÍÑÓÔÕÚÜ àáâãçéêíñóôõúü ¡ ¿ ª º ° « » nbsp and typographic punctuation
    static immutable(ubyte)[] western = [
        0xC0, 0xC1, 0xC2, 0xC3, 0xC7, 0xC9, 0xCA, 0xCD, 0xD1, 0xD3, 0xD4, 0xD5, 0xDA, 0xDC,
        0xE0, 0xE1, 0xE2, 0xE3, 0xE7, 0xE9, 0xEA, 0xED, 0xF1, 0xF3, 0xF4, 0xF5, 0xFA, 0xFC,
        0xA1, 0xBF, 0xAA, 0xBA, 0xB0, 0xAB, 0xBB, 0xA0, 0x85, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97
    ];

    if (bytes.any!(b => b >= 0x80 && !western.canFind(b)) && hasOnlyPairs(bytes))
    {
        const korean = fromWindows949(bytes).toUTF8;
        if (!korean.canFind('\uFFFD'))
        {
            return korean;
        }
    }

    string text;
    transcode(cast(Windows1252String) raw, text);
    return text;
}

/// Whether every high byte is followed by a possible second byte of a Windows-949 character.
/// fromWindows949 drops the first byte silently if it isn't.
private bool hasOnlyPairs(const(ubyte)[] bytes) pure nothrow @safe @nogc
{
    for (size_t i = 0; i < bytes.length; ++i)
    {
        if (bytes[i] >= 0x80 && (++i >= bytes.length || bytes[i] <= 0x40))
        {
            return false;
        }
    }
    return true;
}

unittest
{
    static string raw(const(ubyte)[] bytes...)
    {
        return cast(string) bytes.idup;
    }

    assert(decodeText("Judex") == "Judex");
    assert(decodeText("Poção") == "Poção");
    assert(decodeText("Descri" ~ raw(0xE7, 0xE3) ~ "o") == "Descrição");
    assert(decodeText("AMALDI" ~ raw(0xC7, 0xC3) ~ "O") == "AMALDIÇÃO");
    assert(decodeText("5 " ~ raw(0xD7) ~ " 3") == "5 × 3");
    assert(decodeText("Kafra" ~ raw(0xAE)) == "Kafra®");
    assert(decodeText(raw(0xBB, 0xA1, 0xB0, 0xA3) ~ "_1") == "빨간_1");
}
