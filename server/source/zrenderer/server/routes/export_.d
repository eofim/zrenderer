module zrenderer.server.routes.export_;

import spriteexport : ExportEntry, Kind, writeGrf, writeItemZip, writeZip;
import vibe.core.log : logError;
import vibe.core.path : NativePath;
import vibe.core.task : Task;
import vibe.http.fileserver : HTTPFileServerSettings, sendFile;
import vibe.http.server : HTTPServerRequest, HTTPServerResponse;
import vibe.http.status;
import zrenderer.server.auth : checkAuth;
import zrenderer.server.globals : accessTokens, defaultConfig;
import zrenderer.server.routes : setErrorResponse, unauthorized;

/// NPCs, monstros, chapéus e capas por ID, carregados ao iniciar o servidor e só lidos depois
__gshared ExportEntry[uint][Kind.max + 1] exportEntries;

/// Serve um GRF com tudo de um tipo. É gerado no primeiro pedido depois de iniciar o servidor.
void handleExportGrf(Kind kind)(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    import std.conv : to;
    import std.file : exists;
    import std.path : absolutePath, buildPath;
    import vibe.core.sync : TaskMutex, scopedMutexLock;

    if (!canDownload(req, res))
    {
        return;
    }
    if (exportEntries[kind].length == 0)
    {
        setErrorResponse(res, HTTPStatus.notFound, "Not found in the client");
        return;
    }

    // Pedidos simultâneos esperam o mesmo arquivo. Os GRFs do client só são lidos ao iniciar.
    static TaskMutex mutex;
    static bool ready;
    if (mutex is null)
    {
        mutex = new TaskMutex;
    }

    enum filename = kind.to!string ~ ".grf";
    const path = buildPath(defaultConfig.outdir, filename).absolutePath;
    {
        auto lock = scopedMutexLock(mutex);
        if (!ready || !exists(path))
        {
            ready = writeInWorker(path, kind, 0);
        }
        if (!ready)
        {
            setErrorResponse(res, HTTPStatus.internalServerError, "Error creating the GRF");
            return;
        }
    }

    sendDownload(req, res, path, filename);
}

/// Serve um zip com os arquivos de um ID e as instruções para adicionar no client
void handleExportZip(Kind kind)(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    import std.conv : to;
    import std.exception : ifThrown;
    import std.file : exists, remove;
    import std.path : absolutePath, buildPath;
    import std.uuid : randomUUID;

    if (!canDownload(req, res))
    {
        return;
    }

    const id = req.params.get("id", string.init).to!uint.ifThrown(0u);
    if (id !in exportEntries[kind])
    {
        setErrorResponse(res, HTTPStatus.notFound, "Not found in the client");
        return;
    }

    const path = buildPath(defaultConfig.outdir, "export_" ~ randomUUID().toString() ~ ".zip").absolutePath;
    scope (exit)
    {
        if (exists(path))
        {
            remove(path);
        }
    }

    if (!writeInWorker(path, kind, id))
    {
        setErrorResponse(res, HTTPStatus.internalServerError, "Error creating the zip");
        return;
    }
    sendDownload(req, res, path, kind.to!string ~ "_" ~ id.to!string ~ ".zip");
}

/// Serve um zip com os arquivos de um item. São poucos e pequenos, então não precisa de outra thread.
void handleItemZip(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    import std.conv : to;
    import std.exception : ifThrown;
    import std.file : exists, remove;
    import std.path : absolutePath, buildPath;
    import std.uuid : randomUUID;
    import zrenderer.server.routes.itemicon : itemResourceNames, itemSources;

    if (!canDownload(req, res))
    {
        return;
    }

    const id = req.params.get("id", string.init).to!uint.ifThrown(0u);
    const path = buildPath(defaultConfig.outdir, "export_" ~ randomUUID().toString() ~ ".zip").absolutePath;
    scope (exit)
    {
        if (exists(path))
        {
            remove(path);
        }
    }

    try
    {
        const resource = id in itemResourceNames;
        if (resource is null || !writeItemZip(path, defaultConfig.resourcepath, id, *resource, itemSources.get(id, "")))
        {
            setErrorResponse(res, HTTPStatus.notFound, "Not found in the client");
            return;
        }
    }
    catch (Exception err)
    {
        logError("Error creating %s: %s", path, err.msg);
        setErrorResponse(res, HTTPStatus.internalServerError, "Error creating the zip");
        return;
    }
    sendDownload(req, res, path, "item_" ~ id.to!string ~ ".zip");
}

/// Serve um zip com o mapa 3D de um servidor: terreno, modelos, texturas, sons e efeitos
void handleMapZip(HTTPServerRequest req, HTTPServerResponse res) @trusted
{
    import mapexport : mapListing, mapsGrf;
    import std.file : exists, remove;
    import std.path : absolutePath, buildPath;
    import std.uuid : randomUUID;

    if (!canDownload(req, res))
    {
        return;
    }

    const listing = mapListing(mapsGrf, req.params.get("server", string.init), req.params.get("map", string.init));
    if (listing.length == 0)
    {
        setErrorResponse(res, HTTPStatus.notFound, "Not found in the client");
        return;
    }

    const path = buildPath(defaultConfig.outdir, "export_" ~ randomUUID().toString() ~ ".zip").absolutePath;
    scope (exit)
    {
        if (exists(path))
        {
            remove(path);
        }
    }

    if (!writeInWorker(path, Kind.init, 0, listing))
    {
        setErrorResponse(res, HTTPStatus.internalServerError, "Error creating the zip");
        return;
    }
    sendDownload(req, res, path, "map.zip");
}

private bool canDownload(HTTPServerRequest req, HTTPServerResponse res)
{
    const accessToken = checkAuth(req, accessTokens);
    if (accessToken.isNull || (!accessToken.get.isAdmin && !accessToken.get.capabilities.downloadSprites))
    {
        unauthorized(res);
        return false;
    }
    return true;
}

private void sendDownload(HTTPServerRequest req, HTTPServerResponse res, string path, string filename)
{
    res.headers["Content-Disposition"] = "attachment; filename=\"" ~ filename ~ "\"";
    auto settings = new HTTPFileServerSettings;
    settings.cacheControl = "private, no-cache";
    sendFile(req, res, NativePath(path), settings);
}

/// Fora da thread principal, para as outras rotas continuarem respondendo. O id 0 gera o GRF, e listing o zip de um mapa.
private bool writeInWorker(string path, Kind kind, uint id, string listing = "")
{
    import vibe.core.concurrency : receiveOnly;
    import vibe.core.core : runWorkerTask;

    runWorkerTask(&exportWorker, Task.getThis, path, kind, id, listing);
    return receiveOnly!bool();
}

private void exportWorker(Task caller, string path, Kind kind, uint id, string listing) nothrow
{
    import mapexport : mapsGrf, writeMapZip;
    import vibe.core.concurrency : send;
    import vibe.core.core : yield;

    bool done = false;
    try
    {
        // Sem o yield, um servidor com um núcleo só não desenharia nada enquanto o arquivo é gerado
        if (listing.length > 0)
        {
            writeMapZip(path, mapsGrf, listing, () => yield());
        }
        else if (id == 0)
        {
            writeGrf(path, defaultConfig.resourcepath, kind, exportEntries[kind], () => yield());
        }
        else
        {
            writeZip(path, defaultConfig.resourcepath, kind, exportEntries[kind][id], () => yield());
        }
        done = true;
    }
    catch (Throwable err)
    {
        logError("Error creating %s: %s", path, err.msg);
    }

    try
    {
        send(caller, done);
    }
    catch (Exception err)
    {
        logError("Error answering the download: %s", err.msg);
    }
}
