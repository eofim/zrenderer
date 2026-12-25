module imageformats.bmp;

import draw : RawImage;

/// Carrega um arquivo BMP (da pasta de recursos ou de uma GRF) e retorna uma RawImage
RawImage loadBmpFile(string filename)
{
    import resource.texture : decodeBmp;
    import resource.vfs : readResource;

    return decodeBmp(readResource(filename), filename);
}

/// Converte RawImage para PNG em memória (retorna bytes)
ubyte[] rawImageToPngBytes(const scope RawImage image)
{
    import imageformats.png : saveToPngFile;
    import std.file : exists, read, remove, tempDir;
    import std.path : buildPath;
    import std.uuid : randomUUID;

    const tempFile = buildPath(tempDir(), "zrenderer_" ~ randomUUID().toString() ~ ".png");
    scope (exit)
    {
        if (exists(tempFile))
        {
            remove(tempFile);
        }
    }

    saveToPngFile(image, tempFile);
    return cast(ubyte[]) read(tempFile);
}
