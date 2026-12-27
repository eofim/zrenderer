/**
  Free colors of the KafraMods Stylist (char_stylist.data of the Kafraverse server).
  Port of Plugins/Interface/KafraMods/StylistColors.h and Infer/GetMaterial in Stylist.cpp of rodecomp-plugins:
  change them together, otherwise the images no longer match the game.
  shortcut: authored materials (native_stylist/*.nsb, *.nsm) are not read, add them if the client ever ships any.
 */
module stylist;

import draw : Color;
import resource : Palette, ResourceManager, SprResource;

private enum : uint
{
    HairEnabled = 1,
    SkinEnabled = 2
}

private enum : ubyte
{
    BodyArea = 1,
    BodyPoint = 2,
    HeadPoint = 3
}

private enum : ubyte
{
    SkinRegion = 0,
    HairRegion = 1,
    FirstOutfitRegion = 2,
    LastRegion = 33,
    NoRegion = 255
}

private enum DataSize = 185;
private enum HeaderSize = 25;
private enum MaxEntries = 32;
private enum Bodies = 3;

struct StylistColors
{
    private struct Entry
    {
        ubyte type;
        ubyte slot;
        ubyte target;
        uint rgb;
    }

    private uint enabled;
    private uint[Bodies] bodyHash;
    private uint hair;
    private uint skin;
    private Entry[] entries;
}

/// The 185 bytes in hexadecimal. Returns: false if they are not a valid style of protocol 3
bool parseStylist(const scope string hex, out StylistColors colors) pure nothrow @safe
{
    if (hex.length != DataSize * 2)
    {
        return false;
    }

    ubyte[DataSize] data;
    foreach (i, ref value; data)
    {
        foreach (c; hex[i * 2 .. i * 2 + 2])
        {
            const digit = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10
                : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (digit < 0)
            {
                return false;
            }
            value = cast(ubyte)(value << 4 | digit);
        }
    }

    uint read32(size_t at)
    {
        return data[at] | data[at + 1] << 8 | data[at + 2] << 16 | cast(uint) data[at + 3] << 24;
    }

    const count = data[HeaderSize - 1];
    if (data[0] != 3 || count > MaxEntries)
    {
        return false;
    }

    colors.enabled = data[1];
    foreach (i, ref hash; colors.bodyHash)
    {
        hash = read32(4 + i * 4);
    }
    colors.hair = read32(16) & 0xFFFFFF;
    colors.skin = read32(20) & 0xFFFFFF;

    foreach (i; 0 .. count)
    {
        const e = data[HeaderSize + i * 5 .. HeaderSize + (i + 1) * 5];
        const entry = StylistColors.Entry(e[0] & 15, e[0] >> 4, e[1], e[2] << 16 | e[3] << 8 | e[4]);
        const isValid = entry.type == HeadPoint ? entry.target > 0
            : entry.type == BodyPoint ? entry.slot < Bodies && entry.target > 0
            : entry.type == BodyArea && entry.slot < Bodies && entry.target >= FirstOutfitRegion
                && entry.target <= LastRegion;
        if (!isValid)
        {
            return false;
        }
        colors.entries ~= entry;
    }

    return true;
}

bool isStylistArgValid(const scope string hex) pure nothrow @safe
{
    StylistColors colors;
    return hex.length == 0 || parseStylist(hex, colors);
}

/// Palette of the sprite with the colors applied on top of native (the numbered palette or the sprite's own)
Palette stylistPalette(const SprResource spr, const(Color)[] native, const StylistColors colors, bool head,
        ResourceManager resManager)
{
    // Same files for the whole life of the server (see mountGrfs), one cache per render worker
    static Material[string] materials;

    auto material = spr.name in materials;
    if (material is null)
    {
        materials[spr.name] = createMaterial(spr, head, resManager);
        material = spr.name in materials;
    }

    return recolor(*material, native, colors, head);
}

private struct Material
{
    uint[256] base; /// 0xRRGGBB
    uint[256] usage; /// Number of pixels
    ubyte[256] region = NoRegion;
    uint hash;
}

private bool isKeyColor(uint rgb) pure nothrow @safe @nogc
{
    return (rgb >> 16) >= 254 && (rgb >> 8 & 255) < 4 && (rgb & 255) >= 254;
}

/// Bit n: the index differs between the first palette found and palette n + 1
private alias PaletteChanges = ulong[256];

private Material createMaterial(const SprResource spr, bool head, ResourceManager resManager)
{
    Material material;
    material.hash = resourceHash("sprite\\" ~ spr.name ~ ".spr");
    material.usage = spr.paletteUsage();
    foreach (i, const color; spr.palette)
    {
        material.base[i] = color.r << 16 | color.g << 8 | color.b;
    }

    string prefix, suffix;
    paletteNames(spr.name, head, prefix, suffix);

    PaletteChanges changes;
    const found = findPaletteChanges(resManager, prefix, suffix, changes);
    assignRegions(material, head, found, changes);
    return material;
}

/// Body palettes: 몸/<job>_<sex>_<n> or 몸/costume_N/<job>_<sex>_<n>_N. Head: 머리/머리<id>_<sex>_<n>.
private void paletteNames(string sprName, bool head, out string prefix, out string suffix) pure @safe
{
    import std.array : replace, split;
    import std.string : endsWith, startsWith;

    const parts = sprName.replace("\\", "/").split("/");
    const doram = parts[0] == "도람족";
    string base = parts[$ - 1];

    if (head)
    {
        prefix = (doram ? "도람족/머리/머리" : "머리/머리") ~ base ~ "_";
        return;
    }

    prefix = doram ? "도람족/body/" : "몸/";
    if (parts.length > 1 && parts[$ - 2].startsWith("costume_"))
    {
        suffix = parts[$ - 2]["costume".length .. $];
        if (base.endsWith(suffix))
        {
            base = base[0 .. $ - suffix.length];
        }
        prefix ~= parts[$ - 2] ~ "/";
    }
    prefix ~= base ~ "_";
}

private uint findPaletteChanges(ResourceManager resManager, string prefix, string suffix, ref PaletteChanges changes)
{
    import std.conv : to;
    import resource : PaletteResource, ResourceException;

    enum Samples = 64;
    const(Color)[] first;
    uint found = 0;

    for (uint n = 0; n < Samples * 2 && found <= Samples; ++n)
    {
        const name = prefix ~ n.to!string ~ suffix;
        if (!resManager.exists!PaletteResource(name))
        {
            continue;
        }

        auto palette = resManager.get!PaletteResource(name);
        try
        {
            palette.load();
        }
        catch (ResourceException err)
        {
            continue;
        }

        if (found == 0)
        {
            first = palette.palette;
        }
        else
        {
            foreach (i, const color; palette.palette)
            {
                if ((color.color ^ first[i].color) & 0xFFFFFF)
                {
                    changes[i] |= 1UL << (found - 1);
                }
            }
        }
        ++found;
    }

    return found;
}

private void assignRegions(ref Material m, bool head, uint palettes, const ref PaletteChanges changes) pure @safe
{
    import core.bitop : popcnt;
    import std.algorithm.mutation : SwapStrategy;
    import std.algorithm.sorting : sort;

    uint[] used;
    foreach (uint index; 1 .. 256)
    {
        if (m.usage[index] == 0 || isKeyColor(m.base[index]))
        {
            continue;
        }
        // Every human sprite keeps the skin in these indices
        if (index >= 128 && index < 136)
        {
            m.region[index] = SkinRegion;
        }
        else if (index >= 8)
        {
            used ~= index;
        }
    }

    if (head)
    {
        // Hair is what the hair palettes change
        foreach (index; used)
        {
            if (palettes < 2 || changes[index])
            {
                m.region[index] = HairRegion;
            }
        }
        return;
    }

    // Indices that change in nearly the same palettes (Jaccard >= 0.7) are one layer of the outfit,
    // the others are grouped by ramps of eight colors.
    static struct Layer
    {
        ulong bits;
        ubyte group;
    }

    Layer[] layers;
    ubyte[32] rampGroup;
    ubyte next = FirstOutfitRegion;

    ubyte allocate()
    {
        return next < LastRegion ? next++ : LastRegion;
    }

    used.sort!((a, b) => m.usage[a] > m.usage[b], SwapStrategy.stable);
    foreach (index; used)
    {
        const bits = palettes >= 3 ? changes[index] : 0;
        if (popcnt(bits) >= 2)
        {
            ubyte group = 0;
            foreach (layer; layers)
            {
                if (popcnt(layer.bits & bits) * 10 >= popcnt(layer.bits | bits) * 7)
                {
                    group = layer.group;
                    break;
                }
            }
            if (group == 0)
            {
                group = allocate();
                layers ~= Layer(bits, group);
            }
            m.region[index] = group;
        }
        else
        {
            if (rampGroup[index / 8] == 0)
            {
                rampGroup[index / 8] = allocate();
            }
            m.region[index] = rampGroup[index / 8];
        }
    }
}

private Palette recolor(const ref Material material, const(Color)[] native, const StylistColors colors, bool head)
        pure nothrow @safe
{
    import std.algorithm.searching : countUntil;

    Palette output = native.dup;

    if (colors.enabled & SkinEnabled)
    {
        shade(material, output, colors.skin, i => material.region[i] == SkinRegion);
    }
    if (head && colors.enabled & HairEnabled)
    {
        shade(material, output, colors.hair, i => material.region[i] == HairRegion);
    }

    // Outfit colors belong to one body sprite: on foot, mounted or a costume
    const slot = head ? -1 : colors.bodyHash[].countUntil(material.hash);

    // A point wins over its area
    foreach (areas; [true, false])
    {
        foreach (const entry; colors.entries)
        {
            const mine = entry.type == HeadPoint ? head : slot >= 0 && entry.slot == slot;
            if (!mine || areas != (entry.type == BodyArea))
            {
                continue;
            }
            if (areas)
            {
                shade(material, output, entry.rgb, i => material.region[i] == entry.target);
            }
            else
            {
                shade(material, output, entry.rgb, i => i == entry.target && material.usage[i] > 0);
            }
        }
    }

    return output;
}

/// Applies hue and saturation of target and moves the lightness, keeping the shading of the sprite
private void shade(const ref Material material, Palette output, uint target,
        scope bool delegate(size_t) pure nothrow @safe @nogc selected) pure nothrow @safe
{
    import std.algorithm.comparison : clamp;

    double light = 0;
    double weight = 0;
    foreach (i; 1 .. 256)
    {
        if (selected(i) && !isKeyColor(material.base[i]))
        {
            const double count = material.usage[i] > 0 ? material.usage[i] : 1;
            light += toHsl(material.base[i]).l * count;
            weight += count;
        }
    }
    if (weight == 0)
    {
        return;
    }

    light = clamp(light / weight, 0.004, 0.996);
    const requested = toHsl(target);
    const desired = clamp(requested.l, 0.03, 0.97);

    foreach (i; 1 .. 256)
    {
        if (selected(i) && !isKeyColor(material.base[i]))
        {
            const old = toHsl(material.base[i]).l;
            const l = old <= light ? old * desired / light
                : (old - light) * (1 - desired) / (1 - light) + desired;
            const rgb = fromHsl(Hsl(requested.h, requested.s, l));
            output[i].r = cast(ubyte)(rgb >> 16);
            output[i].g = cast(ubyte)(rgb >> 8);
            output[i].b = cast(ubyte) rgb;
        }
    }
}

private struct Hsl
{
    double h = 0;
    double s = 0;
    double l = 0;
}

private Hsl toHsl(uint rgb) pure nothrow @safe @nogc
{
    import std.algorithm.comparison : max, min;

    const r = (rgb >> 16 & 255) / 255.0;
    const g = (rgb >> 8 & 255) / 255.0;
    const b = (rgb & 255) / 255.0;
    const hi = max(r, g, b);
    const lo = min(r, g, b);
    const delta = hi - lo;

    Hsl hsl;
    hsl.l = (hi + lo) * 0.5;
    if (delta == 0)
    {
        return hsl;
    }
    hsl.s = delta / (hsl.l > 0.5 ? 2 - hi - lo : hi + lo);
    hsl.h = (hi == r ? (g - b) / delta + (g < b ? 6 : 0) : hi == g ? (b - r) / delta + 2 : (r - g) / delta + 4) / 6;
    return hsl;
}

private uint fromHsl(Hsl color) pure nothrow @safe @nogc
{
    import std.algorithm.comparison : clamp;
    import std.math : abs, floor;

    const l = clamp(color.l, 0.0, 1.0);
    const c = (1 - abs(2 * l - 1)) * clamp(color.s, 0.0, 1.0);
    const hue = (color.h - floor(color.h)) * 6;
    const x = c * (1 - abs(hue % 2 - 1));
    const m = l - c / 2;

    double r = 0, g = 0, b = 0;
    if (hue < 1) { r = c; g = x; }
    else if (hue < 2) { r = x; g = c; }
    else if (hue < 3) { g = c; b = x; }
    else if (hue < 4) { g = x; b = c; }
    else if (hue < 5) { r = x; b = c; }
    else { r = c; b = x; }

    uint channel(double v)
    {
        return cast(uint)(clamp(v + m, 0.0, 1.0) * 255 + 0.5);
    }

    return channel(r) << 16 | channel(g) << 8 | channel(b);
}

/// FNV-1a over the Windows-949 bytes of the path with \ as separator and lower case ASCII letters
private uint resourceHash(string path)
{
    uint hash = 2_166_136_261;

    void add(ubyte value)
    {
        hash = (hash ^ (value >= 'A' && value <= 'Z' ? value + 32 : value)) * 16_777_619;
    }

    foreach (dchar c; path)
    {
        if (c < 0x80)
        {
            add(c == '/' ? '\\' : cast(ubyte) c);
        }
        else
        {
            const code = windows949Code(c);
            add(code >> 8);
            add(code & 255);
        }
    }

    return hash;
}

/// zencoding only decodes, so the table is reversed once per thread
private ushort windows949Code(dchar c)
{
    import zencoding.windows949 : fromWindows949;

    static ushort[wchar] codes;
    if (codes.length == 0)
    {
        foreach (lead; 0x81 .. 0xFF)
        {
            foreach (trail; 0x41 .. 0xFF)
            {
                const ubyte[2] bytes = [cast(ubyte) lead, cast(ubyte) trail];
                const decoded = fromWindows949(bytes[]);
                if (decoded.length == 1 && decoded[0] != 0xFFFD)
                {
                    codes.require(decoded[0], cast(ushort)(lead << 8 | trail));
                }
            }
        }
    }

    return c <= wchar.max ? codes.get(cast(wchar) c, 0) : 0;
}

unittest
{
    // Saved by the game for a female High Priest
    assert(resourceHash("sprite\\인간족/몸통/여/하이프리_여.spr") == 0x5EDC8635);
    assert(resourceHash("sprite\\인간족/몸통/여/하이프리_여.SPR") == 0x5EDC8635);
}

unittest
{
    string prefix, suffix;
    paletteNames("인간족/몸통/남/로드나이트_남", false, prefix, suffix);
    assert(prefix == "몸/로드나이트_남_" && suffix == "");
    paletteNames("인간족/몸통/남/costume_1/룬나이트_남_1", false, prefix, suffix);
    assert(prefix == "몸/costume_1/룬나이트_남_" && suffix == "_1");
    paletteNames("도람족/머리통/여/3_여", true, prefix, suffix);
    assert(prefix == "도람족/머리/머리3_여_" && suffix == "");
}

unittest
{
    import std.array : replicate;
    import std.format : format;

    string style(ubyte enabled, uint hash, string entries, size_t count)
    {
        return format("03%02XFFFF", enabled) ~ format("%(%02X%)", nativeBytes(hash)) ~ "0000000000000000"
            ~ "7D7DD900" ~ "DB9BB300" ~ format("%02X", count) ~ entries ~ "00".replicate(160 - entries.length / 2);
    }

    StylistColors colors;
    assert(isStylistArgValid(""));
    assert(!isStylistArgValid("03"));
    assert(!isStylistArgValid("ZZ" ~ style(3, 0, "", 0)[2 .. $]));
    assert(!isStylistArgValid("02" ~ style(3, 0, "", 0)[2 .. $]));
    assert(!isStylistArgValid(style(3, 0, "", 33)));
    assert(!isStylistArgValid(style(0, 7, "0122FF0000", 1))); // area 34
    assert(!isStylistArgValid(style(0, 7, "3105FF0000", 1))); // body slot 3
    assert(parseStylist(style(3, 0, "", 0), colors) && colors.hair == 0xD97D7D && colors.skin == 0xB39BDB);

    // Area 2 red and index 11 (also in area 2) blue
    assert(parseStylist(style(0, 7, "0102FF0000" ~ "020B0000FF", 2), colors));

    Material material;
    material.hash = 7;
    foreach (i; 10 .. 14)
    {
        material.base[i] = 0x808080;
        material.usage[i] = 1;
        material.region[i] = 2;
    }
    material.region[13] = 3;
    auto native = new Color[256];

    auto painted = recolor(material, native, colors, false);
    assert(painted[10].r == 255 && painted[10].g == 0 && painted[10].b == 0);
    assert(painted[11].r == 0 && painted[11].b == 255);
    assert(painted[13] == native[13]);

    // Colors of another body are not used
    material.hash = 8;
    assert(recolor(material, native, colors, false) == native);
}

version (unittest) private ubyte[4] nativeBytes(uint value)
{
    import std.bitmanip : nativeToLittleEndian;

    return nativeToLittleEndian(value);
}

unittest
{
    // Index 20 and 21 change together, 22 changes alone, 40 never, 130 is skin
    Material material;
    PaletteChanges changes;
    foreach (i; [20, 21, 22, 40, 130])
    {
        material.usage[i] = 1;
        material.base[i] = 0x102030;
    }
    changes[20] = changes[21] = 0b0011;
    changes[22] = 0b1100;

    auto head = material;
    assignRegions(material, false, 5, changes);
    assert(material.region[20] == material.region[21] && material.region[20] != material.region[22]);
    assert(material.region[40] >= FirstOutfitRegion && material.region[40] != material.region[22]);
    assert(material.region[130] == SkinRegion && material.region[1] == NoRegion);

    assignRegions(head, true, 5, changes);
    assert(head.region[20] == HairRegion && head.region[40] == NoRegion);
}
