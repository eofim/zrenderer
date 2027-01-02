/// Mapas 3D do mapas.grf, do scripts/mapas.py. Ele fica fora da lista grf: os arquivos dele não podem entrar no lugar dos outros
module mapexport;

import resource.grf : Grf, grfKey;

/// Aberto ao iniciar o servidor e só lido depois
__gshared Grf mapsGrf;

/// O nome da lista de arquivos do mapa, ou vazio se ele não existe
string mapListing(const Grf maps, string server, string map)
{
    const key = grfKey("mapas/" ~ server ~ "/" ~ map ~ ".txt");
    return maps !is null && maps.contains(key) ? key : "";
}

/// Zip com tudo que o mapa usa, nas pastas do client
/// Throws: ResourceException
void writeMapZip(string path, const Grf maps, string listing, scope void delegate() onFile)
{
    import resource.str : decodeName;
    import std.algorithm.iteration : splitter;
    import std.algorithm.searching : findSplit;
    import std.array : replace;
    import zipwriter : ZipWriter;

    auto zip = ZipWriter(path);
    foreach (line; maps.read(listing).splitter(cast(ubyte) '\n'))
    {
        const parts = line.findSplit([cast(ubyte) '\t']);
        if (parts[1].length > 0)
        {
            zip.add(decodeName(parts[0]).replace("\\", "/"), maps.readPacked(grfKey(decodeName(parts[2]))));
            onFile();
        }
    }
    zip.finish();
}

unittest
{
    import resource.grf : GrfWriter;
    import resource.vfs : packResource;
    import std.file : read, remove, tempDir;
    import std.path : buildPath;
    import std.process : thisProcessID;
    import std.conv : to;
    import std.zip : ZipArchive;

    const path = buildPath(tempDir(), "zrenderer_maps_" ~ thisProcessID.to!string);
    auto writer = GrfWriter(path ~ ".grf");
    void add(string name, string text)
    {
        writer.add(cast(const(ubyte)[]) name, packResource(cast(const(ubyte)[]) text));
    }
    add("data\\a.rsw", "comum");
    add("kro\\data\\a.rsw", "do kro");
    add("mapas\\kro\\A.txt", "data\\a.rsw\tkro\\data\\a.rsw\n");
    writer.finish();
    scope (exit)
    {
        remove(path ~ ".grf");
        remove(path ~ ".zip");
    }

    const maps = new Grf(path ~ ".grf");
    assert(mapListing(maps, "latam", "a") == "");
    assert(mapListing(null, "kro", "a") == "");
    writeMapZip(path ~ ".zip", maps, mapListing(maps, "kro", "a"), () {});
    auto zip = new ZipArchive(read(path ~ ".zip"));
    assert(zip.directory.length == 1);
    assert(zip.expand(zip.directory["data/a.rsw"]) == cast(const(ubyte)[]) "do kro");
}
