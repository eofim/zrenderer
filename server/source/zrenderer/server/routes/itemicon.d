module zrenderer.server.routes.itemicon;

import vibe.core.log : logError;
import vibe.http.server : HTTPServerRequest, HTTPServerResponse;
import vibe.http.status;
import zrenderer.server.globals : defaultConfig;
import zrenderer.server.routes : setErrorResponse;

/// Nome do recurso por ID do item, carregado ao iniciar o servidor
__gshared string[uint] itemResourceNames;

/// Entrada do iteminfo por ID do item, carregada ao iniciar o servidor
__gshared string[uint] itemSources;

/// Mapas que usam o minimapa de outro mapa, carregado ao iniciar o servidor
__gshared string[string] minimapAliases;

/// Serve o ícone de um item por ID
void handleItemIcon(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    serveItemTexture(req, res, "item");
}

/// Serve a imagem de coleção de um item por ID
void handleItemCollection(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    serveItemTexture(req, res, "collection");
}

/// Serve uma imagem de coleção por nome
void handleCollectionIcon(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    serveNamedTexture(req, res, "유저인터페이스/collection", ".bmp");
}

/// Serve o ícone de uma habilidade pelo nome (ex: AB_JUDEX, o aegisName do skills.json)
void handleSkillIcon(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    serveNamedTexture(req, res, "유저인터페이스/item", ".bmp");
}

/// Serve o ícone de um status pelo nome do arquivo (o icon do statuses.json)
void handleStatusIcon(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    serveNamedTexture(req, res, "effect", "");
}

/// Serve o minimapa de um mapa (ex: prontera)
void handleMinimap(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    import resource : buildFilepath;
    import resource.vfs : resourceExists;
    import std.uni : toLower;

    string name = req.params.get("name", string.init).toLower;
    if (!isValidName(name))
    {
        setErrorResponse(res, HTTPStatus.badRequest, "Invalid name");
        return;
    }

    enum directory = "유저인터페이스/map";
    // Um apelido pode apontar para outro apelido. O limite evita um ciclo sem fim.
    foreach (_; 0 .. 8)
    {
        const target = name in minimapAliases;
        if (target is null || resourceExists(buildFilepath(defaultConfig.resourcepath, "texture/" ~ directory, name ~ ".bmp")))
        {
            break;
        }
        name = *target;
    }

    serveTexture(res, directory, name ~ ".bmp");
}

/// Lê os apelidos de minimapa do resnametable.txt do client
string[string] loadMinimapAliases(string resourcePath)
{
    import resource : buildFilepath;
    import resource.vfs : readResource, resourceExists;

    const path = buildFilepath(resourcePath, "", "resnametable.txt");
    return resourceExists(path) ? parseMinimapAliases(readResource(path)) : null;
}

private string[string] parseMinimapAliases(const(ubyte)[] table)
{
    import resource.str : decodeName;
    import std.algorithm.searching : endsWith, findSplit, findSplitAfter;
    import std.string : lineSplitter, strip;
    import std.uni : toLower;

    string[string] aliases;
    // Linha: 유저인터페이스\map\new_1-1.bmp#유저인터페이스\map\new_zone01.bmp#
    foreach (line; decodeName(table).toLower.lineSplitter)
    {
        const from = line.strip.findSplit("#");
        const to = from[2].findSplit("#");
        const name = from[0].findSplitAfter("/map/")[1];
        const target = to[0].findSplitAfter("/map/")[1];
        if (from[0].findSplitAfter("/map/") && to[0].findSplitAfter("/map/") && name.endsWith(".bmp") &&
                target.endsWith(".bmp"))
        {
            aliases[name[0 .. $ - 4]] = target[0 .. $ - 4];
        }
    }
    return aliases;
}

unittest
{
    auto aliases = parseMinimapAliases(cast(const(ubyte)[]) ("// x\r\nnew_1-1.gat#new_zone01.gat#\r\n" ~
            "ui\\map\\New_1-1.bmp#ui\\map\\new_zone01.bmp#\r\nui\\map\\a.bmp\r\n"));
    assert(aliases == ["new_1-1": "new_zone01"]);
}

private bool isValidName(string name)
{
    import std.algorithm.searching : canFind;

    return name.length > 0 && !name.canFind('/') && !name.canFind('\\') && !name.canFind("..");
}

private void serveNamedTexture(HTTPServerRequest req, HTTPServerResponse res, string directory, string extension)
{
    const name = req.params.get("name", string.init);
    if (!isValidName(name))
    {
        setErrorResponse(res, HTTPStatus.badRequest, "Invalid name");
        return;
    }

    serveTexture(res, directory, name ~ extension);
}

private void serveItemTexture(HTTPServerRequest req, HTTPServerResponse res, string textureType)
{
    import std.conv : to;
    import std.exception : ifThrown;

    const itemId = req.params.get("id", string.init).to!uint.ifThrown(0u);
    if (itemId == 0)
    {
        setErrorResponse(res, HTTPStatus.badRequest, "Invalid item ID");
        return;
    }

    const resourceName = itemId in itemResourceNames;
    if (resourceName is null)
    {
        setErrorResponse(res, HTTPStatus.notFound, "Item not found");
        return;
    }

    serveTexture(res, "유저인터페이스/" ~ textureType, *resourceName ~ ".bmp");
}

/// directory é relativo a data/texture
private void serveTexture(HTTPServerResponse res, string directory, string filename)
{
    import imageformats.bmp : rawImageToPngBytes;
    import resource : buildFilepath;
    import resource.texture : decodeTexture;
    import resource.vfs : readResource, resourceExists;

    const path = buildFilepath(defaultConfig.resourcepath, "texture/" ~ directory, filename);
    if (!resourceExists(path))
    {
        setErrorResponse(res, HTTPStatus.notFound, "Texture file not found");
        return;
    }

    ubyte[] png;
    try
    {
        png = rawImageToPngBytes(decodeTexture(readResource(path), path));
    }
    catch (Exception err)
    {
        logError("Error loading texture %s: %s", path, err.msg);
        setErrorResponse(res, HTTPStatus.internalServerError, "Error loading texture");
        return;
    }

    res.contentType("image/png");
    res.writeBody(png);
}
