/**
  Um segundo conjunto de arquivos na mesma porta. Ele roda em um processo próprio, com GRFs, tabelas e imagens prontas
  separados, e só recebe os pedidos de um token com personalFiles. Assim o processo principal nunca lê esses arquivos.
 */
module zrenderer.server.personal;

import config : Config;
import vibe.core.log : logError;
import vibe.http.server : HTTPServerRequest, HTTPServerRequestDelegateS, HTTPServerResponse;
import zrenderer.server.auth : AccessToken, AccessTokenDB, checkAuth, parseAccessTokensFile;
import zrenderer.server.globals : accessTokens, defaultConfig;

/// Liga o processo com config.personalconfig e devolve a rota que repassa os pedidos a ele
HTTPServerRequestDelegateS startPersonal(const Config config)
{
    import core.thread : Thread;
    import std.exception : enforce;
    import std.file : exists, thisExePath;
    import std.getopt : GetoptResult;
    import vibe.http.proxy : reverseProxyRequest;
    import zconfig : ConfigLoaderConfig, loadConfig;

    const file = config.personalconfig;
    enforce(exists(file), "personalconfig: \"" ~ file ~ "\" does not exist");

    GetoptResult help;
    ConfigLoaderConfig clc = {configFilename: file};
    string[] args = [thisExePath, "--config=" ~ file];
    const port = loadConfig!(Config, "")(args, help, clc).port;
    enforce(port != config.port, "personalconfig: \"" ~ file ~ "\" needs a different port");

    const command = [thisExePath, "--config=" ~ file, "--tokenfile=" ~ config.tokenfile, "--personalonly=true"];
    auto watcher = new Thread({
        import core.time : seconds;
        import std.process : pipeProcess, Redirect, wait;

        while (true)
        {
            try
            {
                // O processo termina quando este pipe fecha, mesmo se o principal for morto
                auto process = pipeProcess(command, Redirect.stdin);
                logError("The server of %s stopped with status %d. Restarting it.", file, wait(process.pid));
            }
            catch (Exception err)
            {
                logError("Could not start the server of %s: %s", file, err.msg);
            }
            Thread.sleep(5.seconds);
        }
    });
    watcher.isDaemon = true;
    watcher.start();

    auto forward = reverseProxyRequest("127.0.0.1", port);
    return (scope HTTPServerRequest req, scope HTTPServerResponse res) @trusted {
        const token = checkAuth(req, accessTokens);
        if (!token.isNull && isPersonalRequest(token.get, req.requestPath.toString))
        {
            forward(req, res);
        }
    };
}

/// Os tokens são sempre administrados pelo processo principal
private bool isPersonalRequest(const AccessToken token, string path) @safe
{
    import std.algorithm.searching : startsWith;

    return token.capabilities.personalFiles && !path.startsWith("/admin/") && path != "/token/info";
}

/// No processo dos arquivos pessoais: termina junto com o principal
void exitWithParent()
{
    import core.stdc.stdlib : _Exit;
    import core.thread : Thread;
    import std.stdio : stdin;

    auto watcher = new Thread({
        while (stdin.readln().length > 0)
        {
        }
        _Exit(0);
    });
    watcher.isDaemon = true;
    watcher.start();
}

/// No processo dos arquivos pessoais: só vale token com personalFiles, e o que o principal muda no arquivo vale na hora
void reloadPersonalTokens(scope HTTPServerRequest, scope HTTPServerResponse) @trusted
{
    import std.datetime.systime : SysTime;
    import std.file : timeLastModified;

    static SysTime loaded;
    const modified = timeLastModified(defaultConfig.tokenfile);
    if (modified != loaded)
    {
        auto tokens = parseAccessTokensFile(defaultConfig.tokenfile);
        if (tokens.lastId >= 0) // Senão o principal ainda está gravando: o próximo pedido lê de novo
        {
            loaded = modified;
            accessTokens = onlyPersonal(tokens);
        }
    }
}

private AccessTokenDB onlyPersonal(AccessTokenDB all)
{
    auto personal = new AccessTokenDB;
    foreach (token; all.tokenMap)
    {
        if (token.capabilities.personalFiles)
        {
            personal.storeToken(token);
        }
    }
    return personal;
}

/// Cria a chave que faltar. Devolve true se o arquivo de tokens precisa ser gravado.
bool addMissingTokens(AccessTokenDB tokens, bool newFile)
{
    import std.algorithm.searching : any;

    void add(string description, bool personalFiles)
    {
        auto token = tokens.generateAccessToken();
        token.isValid = true;
        token.description = description;
        token.capabilities.downloadSprites = true;
        token.capabilities.personalFiles = personalFiles;
        tokens.storeToken(token);
    }

    const missing = !tokens.tokenMap.byValue.any!(token => token.capabilities.personalFiles);
    if (newFile)
    {
        add("Arquivos oficiais", false);
    }
    if (missing)
    {
        add("Arquivos pessoais e oficiais", true);
    }
    return newFile || missing;
}

unittest
{
    auto tokens = new AccessTokenDB;
    AccessToken admin = {id: 0, token: "admin", isValid: true, isAdmin: true};
    tokens.storeToken(admin);
    tokens.lastId = 0;

    assert(addMissingTokens(tokens, true) && tokens.tokenMap.length == 3);
    assert(!addMissingTokens(tokens, false) && tokens.tokenMap.length == 3);

    // Nem o admin recebe os arquivos pessoais sem a permissão
    assert(!isPersonalRequest(tokens.getById(0).get, "/render"));
    assert(!isPersonalRequest(tokens.getById(1).get, "/render"));
    assert(isPersonalRequest(tokens.getById(2).get, "/render"));
    assert(!isPersonalRequest(tokens.getById(2).get, "/admin/tokens"));

    auto personal = onlyPersonal(tokens);
    assert(personal.tokenMap.length == 1 && !personal.getById(2).isNull);
}
