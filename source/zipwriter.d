module zipwriter;

import resource.grf : PackedFile;

/// Writes a zip directly to disk. std.zip keeps every file in memory until the end.
struct ZipWriter
{
    import std.stdio : File;

    private File _file;
    private ubyte[] _directory;
    private uint _count;

    @disable this(this);

    this(string path)
    {
        this._file = File(path, "wb");
    }

    void add(string name, const PackedFile file)
    {
        import std.bitmanip : nativeToLittleEndian;
        import std.conv : to;
        import std.digest.crc : crc32Of;
        import std.string : representation;

        const start = this._file.tell.to!uint;
        // A zlib stream is a deflate stream with a header of 2 bytes and a checksum of 4 bytes
        const data = file.data[2 .. $ - 4];

        // Flags (UTF-8 name), deflate, 1980-01-01 00:00
        ubyte[] fields = [20, 0, 0, 8, 8, 0, 0, 0, 0x21, 0];
        fields ~= crc32Of(file.unpack())[];
        fields ~= nativeToLittleEndian(data.length.to!uint);
        fields ~= nativeToLittleEndian(file.realSize);
        fields ~= nativeToLittleEndian(name.length.to!ushort);
        fields ~= [0, 0]; // Extra field

        this._file.rawWrite("PK\x03\x04".representation ~ fields ~ name.representation);
        this._file.rawWrite(data);

        // Made on Unix, regular file with permissions 644
        this._directory ~= "PK\x01\x02".representation ~ cast(ubyte[]) [20, 3] ~ fields ~ new ubyte[6] ~
            nativeToLittleEndian(0x81A4_0000)[] ~ nativeToLittleEndian(start)[] ~ name.representation;
        ++this._count;
    }

    void finish()
    {
        import std.bitmanip : nativeToLittleEndian;
        import std.conv : to;
        import std.string : representation;

        const start = this._file.tell.to!uint;
        const count = nativeToLittleEndian(this._count.to!ushort);
        this._file.rawWrite(this._directory);
        this._file.rawWrite("PK\x05\x06".representation ~ new ubyte[4] ~ count[] ~ count[] ~
                nativeToLittleEndian(this._directory.length.to!uint)[] ~ nativeToLittleEndian(start)[] ~ new ubyte[2]);
        this._file.close();
    }
}

unittest
{
    import resource.vfs : packResource;
    import std.conv : to;
    import std.file : read, remove, tempDir;
    import std.path : buildPath;
    import std.process : thisProcessID;
    import std.zip : ZipArchive;

    const path = buildPath(tempDir(), "zrenderer_zip_" ~ thisProcessID.to!string ~ ".zip");
    scope (exit) remove(path);

    auto writer = ZipWriter(path);
    writer.add("a.txt", packResource(cast(const(ubyte)[]) "first"));
    writer.add("몬스터/b.txt", packResource(new ubyte[5000]));
    writer.add("empty.txt", packResource([]));
    writer.finish();

    auto archive = new ZipArchive(read(path));
    ubyte[] content(string name)
    {
        return archive.expand(archive.directory[name]); // Checks the CRC
    }

    assert(archive.directory.length == 3);
    assert(content("a.txt") == cast(const(ubyte)[]) "first");
    assert(content("몬스터/b.txt") == new ubyte[5000]);
    assert(content("empty.txt").length == 0);
}
