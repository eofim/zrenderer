module zrenderer.server;

import app : createOutputDirectory;
import config : Config;
import logging : zLogLevel = LogLevel;
import std.conv : ConvException;
import std.getopt : GetoptResult, GetOptException;
import std.stdio : stderr;
import vibe.core.core;
import vibe.core.log : LogLevel;
import vibe.http.router;
import vibe.http.server;
import vibe.http.log : HTTPLogger;
import zconfig : loadConfig, ConfigLoaderConfig;
import zrenderer.server.auth;
import zrenderer.server.globals : defaultConfig, accessTokens;
import zrenderer.server.routes;

enum usage = "A REST server to render sprites from Ragnarok Online";

int main(string[] args)
{
    ConfigLoaderConfig clc = { configFilename: "zrenderer.conf" };
    GetoptResult helpInformation;

    Config config;

    try
    {
        config = loadConfig!(Config, usage)(args, helpInformation, clc);

        import std.exception : enforce;
        import validation : isJobArgValid, isCanvasArgValid;

        enforce!GetOptException(isJobArgValid(config.job), "job ids are not valid.");
        enforce!GetOptException(isCanvasArgValid(config.canvas), "canvas is not valid.");
    }
    catch (GetOptException e)
    {
        stderr.writefln("Error parsing options: %s", e.msg);
        return 1;
    }
    catch (ConvException e)
    {
        stderr.writefln("Error parsing options: %s", e.msg);
        return 1;
    }

    if (helpInformation.helpWanted)
    {
        return 0;
    }

    import zrenderer.server.personal : exitWithParent, reloadPersonalTokens, startPersonal;

    if (config.personalonly)
    {
        exitWithParent();
        // Sem token, os ícones e minimapas daqui saem com os arquivos pessoais
        config.hosts = ["127.0.0.1"];
    }

    defaultConfig = config;

    createOutputDirectory(config.outdir);

    if (config.logfile.length > 0)
    {
        import vibe.core.log : registerLogger, FileLogger;

        auto filelogger = cast(shared) new FileLogger(config.logfile);
        filelogger.minLevel = config.loglevel.toVibeLogLevel();

        registerLogger(filelogger);
    }

    if (!createOrLoadAccessTokens(config.tokenfile, config.personalconfig.length > 0))
    {
        return 1;
    }

    import resource.base : ResourceException;
    import resource.vfs : mountGrfs;

    try
    {
        mountGrfs(config.resourcepath, config.grf);
    }
    catch (ResourceException err)
    {
        stderr.writeln(err.msg);
        return 1;
    }

    import iteminfo : loadItemInfo;
    import vibe.core.log : logWarn;

    auto items = loadItemInfo(config.systempath, (_, msg) => logWarn("%s", msg));
    itemResourceNames = items.resourceNames;
    itemSources = items.sources;

    minimapAliases = loadMinimapAliases(config.resourcepath);

    import spriteexport : Kind, loadEntries;

    exportEntries = loadEntries(config.resourcepath, items.viewItems, (_, msg) => logWarn("%s", msg),
            config.mergeclients);

    if (config.mapsgrf.length > 0)
    {
        import mapexport : mapsGrf;
        import resource.grf : Grf;

        try
        {
            mapsGrf = new Grf(config.mapsgrf);
        }
        catch (ResourceException err)
        {
            logWarn("3D maps are disabled: %s", err.msg); // O arquivo é grande e pode ser enviado depois
        }
    }

    import zrenderer.server.downloads : DownloadManager, downloadManager;

    downloadManager = new DownloadManager();

    auto router = new URLRouter;

    if (defaultConfig.enableCORS)
    {
        router.any("*", &addCORSOriginHeader);
    }
    if (config.personalonly)
    {
        router.any("*", &reloadPersonalTokens);
    }
    else if (config.personalconfig.length > 0)
    {
        try
        {
            router.any("*", startPersonal(config));
        }
        catch (Exception err)
        {
            stderr.writeln(err.msg);
            return 1;
        }
    }
    router.post("/render", &handleRenderRequest);
    router.get("/download/:id", &handleDownloadRequest);
    router.get("/item/icon/:id", &handleItemIcon);
    router.get("/item/collection/:id", &handleItemCollection);
    router.get("/item/:id/zip", &handleItemZip);
    router.get("/collection/:name", &handleCollectionIcon);
    router.get("/skill/icon/:name", &handleSkillIcon);
    router.get("/status/icon/:name", &handleStatusIcon);
    router.get("/map/minimap/:name", &handleMinimap);
    router.get("/map/:server/:map/zip", &handleMapZip);
    static foreach (kind; __traits(allMembers, Kind))
    {
        router.get("/" ~ kind ~ "/grf", &handleExportGrf!(__traits(getMember, Kind, kind)));
        router.get("/" ~ kind ~ "/:id/zip", &handleExportZip!(__traits(getMember, Kind, kind)));
    }
    router.get("/token/info", &getAccessTokenInfo);
    if (!config.personalonly) // Lá só existe uma parte dos tokens, e gravar apagaria os outros
    {
        router.get("/admin/tokens", &getAccessTokens);
        router.post("/admin/tokens", &newAccessToken);
        router.post("/admin/tokens/:id", &modifyAccessToken);
        router.delete_("/admin/tokens/:id", &revokeAccessToken);
    }
    router.get("/admin/health", &getHealth);

    if (defaultConfig.enableCORS)
    {
        router.corsOptionsRoute!("/render", "POST");
        router.corsOptionsRoute!("/download/:id", "GET");
        router.corsOptionsRoute!("/item/icon/:id", "GET");
        router.corsOptionsRoute!("/item/collection/:id", "GET");
        router.corsOptionsRoute!("/item/:id/zip", "GET");
        router.corsOptionsRoute!("/collection/:name", "GET");
        router.corsOptionsRoute!("/skill/icon/:name", "GET");
        router.corsOptionsRoute!("/status/icon/:name", "GET");
        router.corsOptionsRoute!("/map/minimap/:name", "GET");
        router.corsOptionsRoute!("/map/:server/:map/zip", "GET");
        static foreach (kind; __traits(allMembers, Kind))
        {
            router.corsOptionsRoute!("/" ~ kind ~ "/grf", "GET");
            router.corsOptionsRoute!("/" ~ kind ~ "/:id/zip", "GET");
        }
        router.corsOptionsRoute!("/token/info", "GET");
        router.corsOptionsRoute!("/admin/tokens", "GET, POST");
        router.corsOptionsRoute!("/admin/tokens/:id", "POST, DELETE");
        router.corsOptionsRoute!("/admin/health", "GET");
    }

    auto settings = new HTTPServerSettings;
    settings.bindAddresses = config.hosts;
    settings.port = config.port;
    settings.accessLogFormat = "%h - %u %t \"%r\" %s %b \"%{Referer}i\" \"%{User-Agent}i\" \"%{x-token-desc}i\"";
    settings.accessLogger = new MaskedConsoleLogger(settings, settings.accessLogFormat);

    if (defaultConfig.enableSSL)
    {
        import vibe.stream.tls : createTLSContext, TLSContextKind;

        settings.tlsContext = createTLSContext(TLSContextKind.server);
        settings.tlsContext.useCertificateChainFile(defaultConfig.certificateChainFile);
        settings.tlsContext.usePrivateKeyFile(defaultConfig.privateKeyFile);
    }

    auto listener = listenHTTP(settings, router);

    import vibe.core.args : finalizeCommandLineOptions;

    finalizeCommandLineOptions(null);

    try
    {
        runApplication();
    }
    catch (Throwable e)
    {
        import vibe.core.log : logError;

        logError("%s in %s:%d", e.msg, e.file, e.line);
    }

    listener.stopListening();

    return 0;
}

bool createOrLoadAccessTokens(const scope string tokenfilename, bool withPersonal)
{
    import std.file : exists, FileException, write;
    import zrenderer.server.personal : addMissingTokens;

    const newFile = !exists(tokenfilename);

    if (newFile)
    {
        accessTokens = new AccessTokenDB;

        AccessToken accessToken = accessTokens.generateAccessToken();
        accessToken.isAdmin = true;
        accessToken.isValid = true;
        accessToken.description = "Auto-generated Admin Token";

        try
        {
            import std.string : join;
            import std.stdio : File;

            auto f = File(tokenfilename, "w");
            f.writeln(accessTokens.lastId);
            f.writeln(serializeAccessToken(accessToken));
        }
        catch (FileException err)
        {
            stderr.writeln(err.message);
            return false;
        }

        import std.stdio : writefln;

        writefln("Created access token file including a randomly generated admin token: %s", accessToken.token);
        accessTokens.storeToken(accessToken);
    }
    else
    {
        accessTokens = parseAccessTokensFile(tokenfilename);
        if (accessTokens.lastId < 0)
        {
            return true; // Precisa ser corrigido à mão: gravar por cima apagaria os tokens
        }
    }

    if (withPersonal && addMissingTokens(accessTokens, newFile))
    {
        try
        {
            write(tokenfilename, accessTokens.serialize());
        }
        catch (FileException err)
        {
            stderr.writeln(err.message);
            return false;
        }
    }

    return true;
}

LogLevel toVibeLogLevel(zLogLevel loglevel) pure nothrow @safe @nogc
{
    switch (loglevel)
    {
        case zLogLevel.all:
            return LogLevel.min;
        case zLogLevel.trace:
            return LogLevel.trace;
        case zLogLevel.info:
            return LogLevel.info;
        case zLogLevel.warning:
            return LogLevel.warn;
        case zLogLevel.error:
            return LogLevel.error;
        case zLogLevel.critical:
            return LogLevel.critical;
        case zLogLevel.fatal:
            return LogLevel.fatal;
        case zLogLevel.off:
            return LogLevel.none;
        default:
            return LogLevel.min;
    }
}

class MaskedConsoleLogger : HTTPLogger
{
    import std.regex : regex, replaceAll;

    auto accesstokenRegex = regex(r"(accesstoken=)([^&\n\r\t\s]+)");

    this(HTTPServerSettings settings, string format)
    {
        super(settings, format);
    }

    override void writeLine(const(char)[] ln)
    {
        import vibe.core.log : logInfo;

        logInfo("%s", replaceAll(ln, accesstokenRegex, "$1***"));
    }
}

void corsOptionsRoute(string path, string methods)(URLRouter router)
{
    router.match(HTTPMethod.OPTIONS, path,
       delegate void(HTTPServerRequest req, HTTPServerResponse res) @safe
       {
           const allowHeaders = req.headers.get("Access-Control-Request-Headers", string.init);
           if (allowHeaders != string.init)
           {
                res.headers.addField("Access-Control-Allow-Headers", allowHeaders);
                const varyHeader = res.headers.get("Vary", string.init);
                if (varyHeader != string.init)
                {
                    res.headers["Vary"] = varyHeader ~ ", Access-Control-Request-Headers";
                }
                else
                {
                    res.headers.addField("Vary", "Access-Control-Request-Headers");
                }
           }
           res.headers.addField("Access-Control-Allow-Methods", methods);
           res.statusCode = HTTPStatus.noContent;
           res.writeBody("");
       });
}
