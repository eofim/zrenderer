module zrenderer.server.routes.itemicon;

import vibe.core.log : logError;
import vibe.http.server : HTTPServerRequest, HTTPServerResponse;
import vibe.http.status;
import zrenderer.server.globals : defaultConfig;
import zrenderer.server.routes : setErrorResponse;

/// Nome do recurso por ID do item, carregado ao iniciar o servidor
__gshared string[uint] itemResourceNames;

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
    import std.algorithm.searching : canFind;

    const name = req.params.get("name", string.init);
    if (name.length == 0 || name.canFind('/', '\\') || name.canFind(".."))
    {
        setErrorResponse(res, HTTPStatus.badRequest, "Invalid collection name");
        return;
    }

    serveTexture(res, name, "collection");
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

    serveTexture(res, *resourceName, textureType);
}

private void serveTexture(HTTPServerResponse res, string resourceName, string textureType)
{
    import imageformats.bmp : loadBmpFile, rawImageToPngBytes;
    import resource : buildFilepath;
    import resource.vfs : resourceExists;

    const path = buildFilepath(defaultConfig.resourcepath, "texture/유저인터페이스/" ~ textureType, resourceName ~ ".bmp");
    if (!resourceExists(path))
    {
        setErrorResponse(res, HTTPStatus.notFound, "Texture file not found");
        return;
    }

    ubyte[] png;
    try
    {
        png = rawImageToPngBytes(loadBmpFile(path));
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
