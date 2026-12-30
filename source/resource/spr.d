module resource.spr;

import resource.base;
import resource.palette : Palette;
import draw : Color, RawImage;

private enum MinSprSize = 2 + 6 + 1024;
private enum PngVersion = 0x202; // The RGBA images are PNG files, right side up (Zero Global)

class SprResource : BaseResource
{
    private ubyte[] _buffer;
    private Palette _palette;
    private RawImage[][2] _images;
    private ulong[][2] _imageDataOffsets;
    private ushort _ver;

    static immutable(string[]) fileExtensions = ["spr"];
    static immutable(string) filePath = "sprite";

    this(string filename, string resourcePath)
    {
        super(filename, resourcePath, filePath, fileExtensions);
    }

    /**
      Loads the file specified by filename. If the file does not exist
      an ResourceException is thrown. If there is an error during the file parsing
      a ResourceException is thrown.
      Throws: ResourceException
     */
    override void load()
    {
        if (this.filename.length == 0)
        {
            return;
        }

        import resource.vfs : readResource;

        this._buffer = readResource(this.filename);

        this.readData(this._buffer);
        this._usable = true;
    }

    override void load(const(ubyte)[] buffer)
    {
        this._buffer = buffer.dup;
        this.readData(this._buffer);
        this._usable = true;
    }

    /**
      Returns the image corresponding to the given sprite type and index.
      If the type or index are out of bounds an empty image is instead returned.
      Returns: const(RawImage) or const(RawImage.init)
     */
    const(RawImage) image(uint index, uint sprtype) const pure nothrow @safe @nogc
    in (sprtype < 2, "Spr type can only be 0 or 1")
    {
        if (sprtype > 1 || index >= this._images[sprtype].length)
        {
            return RawImage.init;
        }

        const img = this._images[sprtype][index];
        if (img.pixels == img.pixels.init)
        {
            return RawImage.init;
        }
        return this._images[sprtype][index];
    }

    ulong numberOfImages() const pure nothrow @safe @nogc
    {
        return this._images[0].length + this._images[1].length;
    }

    ulong numberOfPalImages() const pure nothrow @safe @nogc
    {
        return this._images[0].length;
    }

    ulong numberOfRgbaImages() const pure nothrow @safe @nogc
    {
        return this._images[1].length;
    }

    ushort ver() const pure nothrow @safe @nogc
    {
        return this._ver;
    }

    const(Palette) palette() const pure nothrow @safe @nogc
    {
        return this._palette;
    }

    /// How many pixels of the indexed images use each palette index. Index 0 (transparent) is not counted.
    uint[256] paletteUsage() const
    {
        uint[256] usage;
        foreach (i, const img; this._images[0])
        {
            ulong offset = this._imageDataOffsets[0][i];
            const compressed = this._ver >= 0x201;
            const ulong size = compressed ? this._buffer.peekLE!ushort(&offset) : img.width * img.height;

            for (ulong j = 0; j < size; ++j)
            {
                const index = this._buffer[offset + j];
                if (index != 0)
                {
                    ++usage[index];
                }
                else if (compressed)
                {
                    ++j; // Length of the transparent run
                }
            }
        }
        return usage;
    }

    int opApply(scope int delegate(const(RawImage)) dg) const
    {
        int result = 0;
        foreach (const img; this._images[0])
        {
            result = dg(img);
            if (result)
            {
                break;
            }
        }
        foreach (const img; this._images[1])
        {
            result = dg(img);
            if (result)
            {
                break;
            }
        }
        return result;
    }

    int opApply(scope int delegate(ulong, const(RawImage)) dg) const
    {
        int result = 0;
        foreach (i, const img; this._images[0])
        {
            result = dg(i, img);
            if (result)
            {
                break;
            }
        }
        foreach (i, const img; this._images[1])
        {
            result = dg(i, img);
            if (result)
            {
                break;
            }
        }
        return result;
    }

    /**
       Extracts spr data from the previously loaded buffer
       If the buffer does not contain a valid spr file. A ResourceException
       is thrown.
       Throws: ResourceException
     */
    private void readData(const(ubyte)[] buffer)
    {
        import std.conv : to;
        import std.exception : enforce;

        enforce!ResourceException(buffer.length >= MinSprSize,
                "Spr file: '" ~ this.filename ~ "' does not have enough bytes to be " ~
                "valid. Has: " ~ buffer.length.to!string ~ " bytes. " ~
                "Should have: " ~ MinSprSize.to!string ~ " bytes.");

        enforce!ResourceException(buffer[0 .. 2] == ['S', 'P'],
                "Spr file: '" ~ this.filename ~ "' does not have a valid signature.");

        import std.bitmanip : littleEndianToNative, peek;
        import std.system : Endian;

        this._palette = cast(Color[]) buffer[$ - 1024 .. $];

        ulong offset = 2;

        this._ver = buffer.peekLE!ushort(&offset);
        const palImages = buffer.peekLE!ushort(&offset);
        auto rgbaImages = 0;
        if (this._ver >= 0x200)
        {
            rgbaImages = buffer.peekLE!ushort(&offset);
        }

        this._images[0] = new RawImage[palImages];
        this._images[1] = new RawImage[rgbaImages];
        this._imageDataOffsets[0] = new ulong[palImages];
        this._imageDataOffsets[1] = new ulong[rgbaImages];

        for (auto i = 0; i < palImages; ++i)
        {
            RawImage img;
            img.width = buffer.peekLE!ushort(&offset);
            img.height = buffer.peekLE!ushort(&offset);

            ulong size = img.width * img.height;

            this._imageDataOffsets[0][i] = offset;

            if (this._ver >= 0x201)
            {
                size = buffer.peekLE!ushort(&offset);
            }

            this._images[0][i] = img;

            offset += size;
        }

        if (this._ver >= 0x200)
        {
            for (auto i = 0; i < rgbaImages; ++i)
            {
                RawImage img;
                img.width = buffer.peekLE!ushort(&offset);
                img.height = buffer.peekLE!ushort(&offset);

                ulong size = img.width * img.height;

                this._imageDataOffsets[1][i] = offset;

                this._images[1][i] = img;

                size *= 4;
                if (this._ver >= PngVersion)
                {
                    size = buffer.peekLE!uint(&offset);
                }
                offset += size;
            }
        }
    }

    void loadImageData(uint index, uint sprtype, const scope Palette palette = Palette.init)
    {
        if (sprtype > 1 || index >= this._images[sprtype].length)
        {
            return;
        }

        auto img = &this._images[sprtype][index];

        if (img.pixels != img.pixels.init)
        {
            return;
        }

        const Palette pal = (palette == Palette.init) ? this._palette : palette;

        auto offset = this._imageDataOffsets[sprtype][index];
        ulong size;

        img.pixels = new Color[img.width * img.height];

        if (this._ver >= 0x201 && sprtype == 0)
        {
            size = this._buffer.peekLE!ushort(&offset);
        }
        else
        {
            size = img.width * img.height;
        }

        if (sprtype == 0)
        {
            for (auto j = 0, p = 0; j < size; ++j, ++p)
            {
                const palid = this._buffer[offset + j];
                if (palid == 0 && this._ver >= 0x201)
                {
                    const len = this._buffer[offset + j + 1];
                    Color color = pal[palid];
                    color.a(0x00);
                    img.pixels[p .. p + len] = color;
                    j++;
                    p += len - 1;
                }
                else
                {
                    img.pixels[p] = pal[palid];
                    img.pixels[p].a = palid == 0 ? 0x00 : 0xFF;
                }
            }
        }
        else if (this._ver >= PngVersion)
        {
            import std.exception : enforce;

            const pngSize = this._buffer.peekLE!uint(&offset);
            enforce!ResourceException(pngSize <= this._buffer.length - offset, "Spr file: '" ~ this.filename ~ "' is truncated.");
            readPng(this._buffer[offset .. offset + pngSize], *img, this.filename);
        }
        else if (sprtype == 1)
        {
            for (auto p = 0; p < img.pixels.length; ++p)
            {
                // RGBA images are stored with a negative y-axis
                const x = p % img.width;
                const y = (p / img.width) + 1;
                const destPixel = img.pixels.length - (y * img.width) + x;

                version (BigEndian)
                {
                    img.pixels[destPixel] = cast(Color) this._buffer.peekLE!uint(&offset);
                }
                else
                {
                    import std.bitmanip : peek;

                    img.pixels[destPixel] = cast(Color) this._buffer.peek!uint(&offset);
                }
            }
        }
    }

    void loadAllImageData(const Palette palette = Palette.init)
    {
        for (auto i = 0; i < this._images[0].length; ++i)
        {
            this.loadImageData(i, 0, palette);
        }
        for (auto i = 0; i < this._images[1].length; ++i)
        {
            this.loadImageData(i, 1, palette);
        }
    }
}

/// Fills the pixels of img, which has to have the size of the PNG
private void readPng(const(ubyte)[] data, ref RawImage img, string filename)
{
    import libpng.png;
    import std.exception : enforce;

    png_image png;
    png.version_ = PNG_IMAGE_VERSION;
    scope (exit) png_image_free(&png);

    enforce!ResourceException(png_image_begin_read_from_memory(&png, data.ptr, data.length) != 0 &&
            png.width == img.width && png.height == img.height,
            "Spr file: '" ~ filename ~ "' has an invalid PNG image.");
    png.format = PNG_FORMAT_RGBA;
    enforce!ResourceException(png_image_finish_read(&png, null, img.pixels.ptr, 0, null) != 0,
            "Spr file: '" ~ filename ~ "' has an invalid PNG image.");
}

unittest
{
    import std.bitmanip : nativeToLittleEndian;

    // 1x2: red on top of half transparent blue
    const png = cast(const(ubyte)[]) x"89504e470d0a1a0a0000000d49484452000000010000000208060000009981b6270000001249444154789c63f8cfc0f09f8181e17f03001179037ebf6719fa0000000049454e44ae426082";
    const size = nativeToLittleEndian(cast(ushort) 1)[] ~ nativeToLittleEndian(cast(ushort) 2)[] ~
        nativeToLittleEndian(cast(uint) png.length)[] ~ png;
    const header = cast(const(ubyte)[]) x"53 50 02 02 00 00 02 00";

    auto spr = new SprResource("test", "");
    spr.load(header ~ size ~ size ~ new ubyte[1024]);
    spr.loadImageData(1, 1);
    const pixels = spr.image(1, 1).pixels;
    assert(cast(const(ubyte)[]) pixels == cast(const(ubyte)[]) x"FF 00 00 FF 00 00 FF 80");
}
