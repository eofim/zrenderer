module resource.grf;

import resource.base : ResourceException, peekLE;

private enum HeaderSize = 46;

private enum EntryFlag : ubyte
{
    file = 0x01,
    encryptMixed = 0x02,
    encryptHeader = 0x04
}

private struct GrfEntry
{
    uint packedSize;
    uint alignedSize;
    uint realSize;
    ubyte flags;
    ulong offset;
}

/// Read only GRF archive (versions 0x200 and 0x300). Only the file table is kept in memory.
/// The file is opened for every read, so one instance can be shared between threads.
class Grf
{
    private string _path;
    private GrfEntry[string] _entries;

    /// Throws: ResourceException
    this(string path)
    {
        import std.exception : enforce, ErrnoException;
        import std.format : format;
        import std.stdio : File;

        this._path = path;

        try
        {
            auto file = File(path, "rb");
            const fileSize = file.size;

            enforce!ResourceException(fileSize >= HeaderSize, "Not a GRF file: " ~ path);
            const header = file.rawRead(new ubyte[HeaderSize]);

            enforce!ResourceException(header[0 .. 15] == cast(const(ubyte)[]) "Master of Magic" ||
                    header[0 .. 13] == cast(const(ubyte)[]) "Event Horizon", "Not a GRF file: " ~ path);

            const ver = header.peekLE!uint(42);
            enforce!ResourceException(ver == 0x200 || ver == 0x300,
                    format("GRF version 0x%x is not supported: %s", ver, path));

            const is300 = ver == 0x300;
            // 0x300 has 64 bit offsets and 4 unknown bytes in front of the file table
            const ulong tableOffset = HeaderSize + (is300 ? header.peekLE!ulong(30) + 4 : header.peekLE!uint(30));

            enforce!ResourceException(tableOffset <= fileSize && fileSize - tableOffset >= 8,
                    "GRF file table is out of bounds: " ~ path);
            file.seek(tableOffset);
            const sizes = file.rawRead(new ubyte[8]);
            const packedSize = sizes.peekLE!uint(0);
            enforce!ResourceException(packedSize <= fileSize - tableOffset - 8,
                    "GRF file table is truncated: " ~ path);

            // An archive without files has an empty table
            if (packedSize > 0)
            {
                this.readTable(inflate(file.rawRead(new ubyte[packedSize]), sizes.peekLE!uint(4), path), is300);
            }
        }
        catch (ErrnoException err)
        {
            throw new ResourceException(err.msg);
        }
    }

    private void readTable(const(ubyte)[] table, bool is300)
    {
        import resource.str : decodeName;
        import std.algorithm.searching : countUntil;
        import std.exception : enforce;

        const entrySize = is300 ? 21 : 17;

        while (table.length > 0)
        {
            const nameLength = table.countUntil(0);
            enforce!ResourceException(nameLength >= 0 && table.length - nameLength - 1 >= entrySize,
                    "GRF file table is truncated: " ~ this._path);

            const rawName = table[0 .. nameLength];
            const data = table[nameLength + 1 .. nameLength + 1 + entrySize];
            table = table[nameLength + 1 + entrySize .. $];

            const flags = data[12];
            if (flags & EntryFlag.file)
            {
                this._entries[grfKey(decodeName(rawName))] = GrfEntry(data.peekLE!uint(0), data.peekLE!uint(4),
                        data.peekLE!uint(8), flags, is300 ? data.peekLE!ulong(13) : data.peekLE!uint(13));
            }
        }
    }

    auto keys() const
    {
        return this._entries.byKey;
    }

    /// key has to be created with grfKey
    bool contains(string key) const pure nothrow @safe
    {
        return (key in this._entries) !is null;
    }

    /// Throws: ResourceException
    ubyte[] read(string key) const
    {
        const file = this.readPacked(key);
        return file.realSize == 0 ? [] : inflate(file.data, file.realSize, this._path ~ ":" ~ key);
    }

    /// The file as it is stored, already decrypted
    /// Throws: ResourceException
    PackedFile readPacked(string key) const
    {
        import std.exception : enforce, ErrnoException;
        import std.stdio : File;

        const entry = key in this._entries;
        const name = this._path ~ ":" ~ key;
        enforce!ResourceException(entry !is null, "File does not exist: " ~ name);

        if (entry.realSize == 0)
        {
            return PackedFile.init;
        }

        ubyte[] buffer;
        try
        {
            auto file = File(this._path, "rb");
            const start = entry.offset + HeaderSize;
            enforce!ResourceException(start <= file.size && entry.alignedSize <= file.size - start &&
                    entry.packedSize <= entry.alignedSize, "GRF entry is out of bounds: " ~ name);
            file.seek(start);
            buffer = file.rawRead(new ubyte[entry.alignedSize]);
        }
        catch (ErrnoException err)
        {
            throw new ResourceException(err.msg);
        }

        if (entry.flags & EntryFlag.encryptMixed)
        {
            import std.algorithm.comparison : among;
            import std.path : extension;

            // The client only encrypts the header of these, regardless of the flag
            if (extension(key).among(".gnd", ".gat", ".act", ".str"))
            {
                decryptHeader(buffer);
            }
            else
            {
                decryptMixed(buffer, entry.packedSize);
            }
        }
        else if (entry.flags & EntryFlag.encryptHeader)
        {
            decryptHeader(buffer);
        }

        return PackedFile(buffer[0 .. entry.packedSize], entry.realSize);
    }
}

/// A file as a zlib stream
struct PackedFile
{
    const(ubyte)[] data;
    uint realSize;

    /// Throws: ResourceException
    ubyte[] unpack() const
    {
        return this.realSize == 0 ? [] : inflate(this.data, this.realSize, "packed file");
    }
}

/// Writes a new GRF (version 0x200, not encrypted)
struct GrfWriter
{
    import std.stdio : File;

    private File _file;
    private ubyte[] _table;
    private uint _count;
    private uint[ubyte[32]] _stored; // Offset by the hash of the content

    @disable this(this);

    this(string path)
    {
        this._file = File(path, "wb");
        this._file.rawWrite(new ubyte[HeaderSize]);
    }

    /// name is Windows-949 encoded and uses backslashes. Identical files are stored once.
    void add(const(ubyte)[] name, const PackedFile file)
    {
        import std.bitmanip : nativeToLittleEndian;
        import std.conv : to;
        import std.digest.sha : sha256Of;

        const packedSize = file.data.length.to!uint;
        const alignedSize = (packedSize + 7) / 8 * 8;

        const hash = sha256Of(file.data);
        const stored = hash in this._stored;
        const start = stored is null ? (this._file.tell - HeaderSize).to!uint : *stored;
        if (stored is null)
        {
            this._stored[hash] = start;
            this._file.rawWrite(file.data);
            this._file.rawWrite(new ubyte[alignedSize - packedSize]);
        }

        this._table ~= name ~ cast(ubyte) 0;
        this._table ~= nativeToLittleEndian(packedSize);
        this._table ~= nativeToLittleEndian(alignedSize);
        this._table ~= nativeToLittleEndian(file.realSize);
        this._table ~= EntryFlag.file;
        this._table ~= nativeToLittleEndian(start);
        ++this._count;
    }

    void finish()
    {
        import std.bitmanip : nativeToLittleEndian;
        import std.conv : to;
        import std.string : representation;
        import std.zlib : compress;

        const tableOffset = (this._file.tell - HeaderSize).to!uint;
        const packed = cast(const(ubyte)[]) compress(this._table);
        this._file.rawWrite(nativeToLittleEndian(packed.length.to!uint)[]);
        this._file.rawWrite(nativeToLittleEndian(this._table.length.to!uint)[]);
        this._file.rawWrite(packed);

        this._file.seek(0);
        // The 15 zero bytes end the signature and tell the client that nothing is encrypted
        this._file.rawWrite("Master of Magic".representation ~ new ubyte[15] ~ nativeToLittleEndian(tableOffset)[] ~
                nativeToLittleEndian(0u)[] ~ nativeToLittleEndian(this._count + 7)[] ~ nativeToLittleEndian(0x200u)[]);
        this._file.close();
    }
}

/// Files in a GRF are case insensitive and use backslashes
string grfKey(string path)
{
    import std.array : replace;
    import std.uni : toLower;

    return path.replace("\\", "/").toLower;
}

/// Throws: ResourceException
private ubyte[] inflate(const(ubyte)[] data, uint realSize, string name)
{
    import std.exception : enforce;
    import std.zlib : uncompress, ZlibException;

    ubyte[] result;
    try
    {
        result = cast(ubyte[]) uncompress(data, realSize);
    }
    catch (ZlibException err)
    {
        throw new ResourceException("Could not decompress " ~ name ~
                " (damaged or encrypted with a custom key): " ~ err.msg);
    }

    enforce!ResourceException(result.length == realSize, "Unexpected size after decompressing " ~ name);
    return result;
}

// GRF encryption: a single DES round without a key

private immutable ubyte[64] InitialPermutation = [
    58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
    62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
    57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
    61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7
];

private immutable ubyte[64] FinalPermutation = [
    40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
    38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
    36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
    34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25
];

private immutable ubyte[48] Expansion = [
    32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
    16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1
];

private immutable ubyte[32] PBox = [
    16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
    2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25
];

private immutable ubyte[64][8] SBoxes = [
    [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
     4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
    [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
     0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
    [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
     13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
    [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
     10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
    [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
     4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
    [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
     9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
    [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
     1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
    [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
     7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11]
];

private enum EncryptedHeaderBlocks = 20;

private void decryptHeader(ubyte[] buffer)
{
    import std.algorithm.comparison : min;

    foreach (i; 0 .. min(EncryptedHeaderBlocks, buffer.length / 8))
    {
        decryptBlock(buffer[i * 8 .. i * 8 + 8]);
    }
}

private void decryptMixed(ubyte[] buffer, uint packedSize)
{
    import std.conv : to;

    decryptHeader(buffer);

    const digits = packedSize.to!string.length;
    const cycle = digits < 3 ? 3 : digits < 5 ? digits + 1 : digits < 7 ? digits + 9 : digits + 15;

    size_t plainBlocks = 0;
    foreach (i; EncryptedHeaderBlocks .. buffer.length / 8)
    {
        auto block = buffer[i * 8 .. i * 8 + 8];
        if (i % cycle == 0)
        {
            decryptBlock(block);
            continue;
        }

        if (plainBlocks == 7)
        {
            unshuffleBlock(block);
            plainBlocks = 0;
        }
        ++plainBlocks;
    }
}

/// Bit 1 is the most significant bit of the first byte, like in the DES tables
private bool bit(const(ubyte)[] data, uint number) pure nothrow @safe @nogc
{
    return ((data[(number - 1) / 8] >> (7 - (number - 1) % 8)) & 1) != 0;
}

private void permute(ubyte[] block, ref immutable ubyte[64] table) pure nothrow @safe @nogc
{
    ubyte[8] result;
    foreach (i, source; table)
    {
        result[i / 8] |= bit(block, source) << (7 - i % 8);
    }
    block[] = result[];
}

private void decryptBlock(ubyte[] block) pure nothrow @safe @nogc
{
    permute(block, InitialPermutation);

    ubyte[4] substituted;
    foreach (box; 0 .. 8)
    {
        uint value = 0;
        foreach (i; 0 .. 6)
        {
            value = (value << 1) | bit(block[4 .. 8], Expansion[box * 6 + i]);
        }
        // The outer bits select the row, the inner bits the column
        const index = (value & 0x20) | ((value & 1) << 4) | ((value >> 1) & 0xF);
        substituted[box / 2] |= SBoxes[box][index] << (box % 2 == 0 ? 4 : 0);
    }

    foreach (i, source; PBox)
    {
        block[i / 8] ^= bit(substituted[], source) << (7 - i % 8);
    }

    permute(block, FinalPermutation);
}

private void unshuffleBlock(ubyte[] block) pure nothrow @safe @nogc
{
    static immutable ubyte[2][7] swaps = [
        [0x00, 0x2B], [0x6C, 0x80], [0x01, 0x68], [0x48, 0x77], [0x60, 0xFF], [0xB9, 0xC0], [0xFE, 0xEB]
    ];

    ubyte last = block[7];
    foreach (swap; swaps)
    {
        if (last == swap[0] || last == swap[1])
        {
            last = last == swap[0] ? swap[1] : swap[0];
            break;
        }
    }

    const ubyte[8] result = [block[3], block[4], block[6], block[0], block[1], block[2], block[5], last];
    block[] = result[];
}

unittest
{
    import std.digest.crc : crc32Of, crcHexString;
    import std.uni : toLower;

    // Checksums were created with the implementation of roBrowser
    ubyte[] pattern()
    {
        auto data = new ubyte[4096];
        foreach (i, ref value; data)
        {
            value = cast(ubyte)(i * 7 + (i >> 8) * 13);
        }
        return data;
    }

    auto header = pattern();
    decryptHeader(header);
    assert(crcHexString(crc32Of(header)).toLower == "4024bc7a");

    auto mixed = pattern();
    decryptMixed(mixed, 4090);
    assert(crcHexString(crc32Of(mixed)).toLower == "a02277e8");
}

unittest
{
    import resource.vfs : mountGrfs, readResource, resourceExists;
    import std.bitmanip : nativeToLittleEndian;
    import std.conv : to;
    import std.exception : assertThrown;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
    import std.path : buildPath;
    import std.process : thisProcessID;
    import std.zlib : compress;

    const base = buildPath(tempDir(), "zrenderer_grf_" ~ thisProcessID.to!string);
    mkdirRecurse(buildPath(base, "data"));
    scope (exit) rmdirRecurse(base);

    string createGrf(string name, uint ver, string[string] files)
    {
        ubyte[] content, table;
        foreach (filename, text; files)
        {
            const packed = cast(ubyte[]) compress(text);
            table ~= cast(const(ubyte)[]) filename ~ cast(ubyte) 0;
            table ~= nativeToLittleEndian(cast(uint) packed.length) ~ nativeToLittleEndian(cast(uint) packed.length) ~
                nativeToLittleEndian(cast(uint) text.length) ~ cast(ubyte) 1;
            table ~= ver == 0x300 ? nativeToLittleEndian(cast(ulong) content.length)[].dup
                : nativeToLittleEndian(cast(uint) content.length)[].dup;
            content ~= packed;
        }
        const packedTable = cast(ubyte[]) compress(table);

        ubyte[] header = cast(ubyte[]) "Master of Magic".dup ~ new ubyte[15];
        if (ver == 0x300)
        {
            header ~= nativeToLittleEndian(cast(ulong) content.length) ~ nativeToLittleEndian(cast(uint) files.length);
            content ~= new ubyte[4];
        }
        else
        {
            header ~= nativeToLittleEndian(cast(uint) content.length) ~ nativeToLittleEndian(0u) ~
                nativeToLittleEndian(cast(uint) files.length + 7);
        }
        header ~= nativeToLittleEndian(ver);

        const path = buildPath(base, name);
        write(path, header ~ content ~ nativeToLittleEndian(cast(uint) packedTable.length) ~
                nativeToLittleEndian(cast(uint) table.length) ~ packedTable);
        return path;
    }

    const first = createGrf("first.grf", 0x300, ["data\\Both.txt": "first", "data\\disk.txt": "grf"]);
    // The folder name is Windows-949 encoded
    const second = createGrf("second.grf", 0x200, ["data\\both.txt": "second",
            "data\\\xB8\xF3\xBD\xBA\xC5\xCD\\a.spr": "korean"]);
    write(buildPath(base, "data", "disk.txt"), "disk");
    write(buildPath(base, "broken.grf"), "Master of Magic");

    assertThrown!ResourceException(new Grf(buildPath(base, "broken.grf")));
    assertThrown!ResourceException(new Grf(buildPath(base, "missing.grf")));

    mountGrfs(base, [first, second]);

    string text(string path)
    {
        return cast(string) readResource(buildPath(base, path));
    }

    assert(text("data/BOTH.txt") == "first"); // First GRF wins, case insensitive
    assert(text("data/disk.txt") == "disk"); // Files on disk win
    assert(text("data/몬스터/a.spr") == "korean");
    assert(!resourceExists(buildPath(base, "data/missing.txt")));
    assertThrown!ResourceException(text("data/missing.txt"));
}

unittest
{
    import resource.str : encodeName;
    import resource.vfs : packResource;
    import std.conv : to;
    import std.file : remove, tempDir;
    import std.path : buildPath;
    import std.process : thisProcessID;

    const path = buildPath(tempDir(), "zrenderer_writer_" ~ thisProcessID.to!string ~ ".grf");
    scope (exit) remove(path);

    auto writer = GrfWriter(path);
    writer.add(encodeName("data/A.txt"), packResource(cast(const(ubyte)[]) "first"));
    writer.add(encodeName("data/몬스터/empty.txt"), packResource([]));
    writer.add(encodeName("data/b.txt"), packResource(new ubyte[5000]));
    writer.add(encodeName("data/c.txt"), packResource(new ubyte[5000]));
    writer.finish();

    auto grf = new Grf(path);
    assert(grf.read("data/a.txt") == cast(const(ubyte)[]) "first");
    assert(grf.contains("data/몬스터/empty.txt") && grf.read("data/몬스터/empty.txt").length == 0);
    assert(grf.read("data/b.txt") == new ubyte[5000] && grf.read("data/c.txt") == new ubyte[5000]);
    assert(grf._entries["data/b.txt"].offset == grf._entries["data/c.txt"].offset);
}
