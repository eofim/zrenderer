module zrenderer.dataexport;

import config : Config;
import logging : LogLevel, LogDg, BasicLogger;
import luad.error : LuaErrorException;
import luad.state : LuaState;
import luamerge : TableFile, loadMergedTables;
import resource : ResourceManager, ResourceException;
import std.getopt : GetoptResult, GetOptException;
import std.stdio : writefln, stderr;

enum usage = "Exports the texts and tables of the client (skills, statuses, items, ...) as JSON files\n" ~
    "to the folder json inside of the output directory. Uses the options grf, resourcepath and systempath.";

private enum ExportScript = import("export.lua");

int main(string[] args)
{
    import std.algorithm.comparison : max;
    import std.conv : ConvException;
    import std.file : FileException, mkdirRecurse;
    import std.path : buildPath;
    import zconfig : loadConfig, ConfigLoaderConfig;

    ConfigLoaderConfig clc = { configFilename: "zrenderer.conf" };
    GetoptResult helpInformation;
    Config config;

    try
    {
        config = loadConfig!(Config, usage)(args, helpInformation, clc);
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

    auto logger = BasicLogger.get(max(config.loglevel, LogLevel.warning));
    LogDg log = (level, msg) { logger.log(level, msg); };

    const directory = buildPath(config.outdir, "json");

    try
    {
        import resource.vfs : mountGrfs;

        mountGrfs(config.resourcepath, config.grf);
        mkdirRecurse(directory);

        bool complete = exportTables(new ResourceManager(config.resourcepath), directory, log);
        complete = exportSystem(config.systempath, directory, log) && complete;
        complete = exportItems(config.systempath, directory, log) && complete;
        exportAssets(config.resourcepath, config.systempath, config.mergeclients, directory, log);

        if (!complete)
        {
            stderr.writeln("Not everything could be exported, see the messages above.");
            return 2;
        }
    }
    catch (ResourceException err)
    {
        stderr.writeln(err.msg);
        return 1;
    }
    catch (FileException err)
    {
        stderr.writeln(err.msg);
        return 1;
    }

    return 0;
}

private LuaState createExportState()
{
    import iteminfo : decodeResourceName;
    import std.json : JSONOptions, JSONValue;
    import clienttext : decodeText;

    auto L = new LuaState;
    L.openLibs();
    L["__zr_JsonString"] = delegate string(string raw) {
        return JSONValue(decodeText(raw)).toString(JSONOptions.doNotEscapeSlashes);
    };
    L["__zr_JsonResource"] = delegate string(string raw) {
        return JSONValue(decodeResourceName(raw)).toString(JSONOptions.doNotEscapeSlashes);
    };
    L.doString(ExportScript);
    return L;
}

/// Writes the result of a function of export.lua. Existing files are kept if there is nothing to export.
private bool writeJson(LuaState L, string name, string directory, LogDg log)
{
    import luad.lfunction : LuaFunction;
    import std.file : write;
    import std.path : buildPath;

    try
    {
        auto result = L.get!LuaFunction("__zr_Export").call!(string[])(name);
        const count = result[1];
        if (count == "0")
        {
            log(LogLevel.warning, name ~ ": nothing found, not exported");
            return false;
        }

        write(buildPath(directory, name ~ ".json"), result[0]);
        writefln("%-20s %s", name, count);
        return true;
    }
    catch (LuaErrorException err)
    {
        log(LogLevel.error, name ~ ": " ~ err.msg);
        return false;
    }
}

/// Tables inside of the GRFs
private bool exportTables(ResourceManager resManager, string directory, LogDg log)
{
    import luamanager : luaLoader;

    auto L = createExportState();

    loadMergedTables(L, resManager, log, [
        TableFile(["skillinfoz/jobinheritlist"], true),
        TableFile(["skillinfoz/skillid"], true),
        TableFile(["stateicon/efstids"], true),
        TableFile(["datainfo/enumvar"], true)
    ], [
        TableFile(["skillinfoz/skillinfolist"], true),
        TableFile(["skillinfoz/skilldescript"], true),
        TableFile(["skillinfoz/skilldelaylist"], true),
        TableFile(["skillinfoz/skilltreeview"], true),
        TableFile(["datainfo/pcjobname"], true),
        TableFile(["stateicon/stateiconinfo"], true),
        TableFile(["stateicon/stateiconimginfo"], true),
        TableFile(["datainfo/addrandomoptionnametable"], true),
        TableFile(["datainfo/titletable"], true),
        TableFile(["datainfo/lapineddukddakbox"], true),
        TableFile(["datainfo/lapineupgradebox"], true),
        TableFile(["itemreform/itemreformsystem"], true),
        TableFile(["probabilityinfo/packageitem"], true),
        TableFile(["itemdbnametbl"], true)
    ]);

    // The enchants are not a table, they are built by functions
    try
    {
        luaLoader("enchant/enchantlist_f", resManager, L, log);
        luaLoader("enchant/enchantlist", resManager, L, log);
    }
    catch (ResourceException err)
    {
        log(LogLevel.warning, err.msg);
    }

    bool complete = true;
    foreach (name; ["skills", "jobs", "statuses", "random-options", "titles", "lapine-mix", "lapine-upgrade",
            "reforms", "packages", "item-names", "enchants"])
    {
        complete = writeJson(L, name, directory, log) && complete;
    }
    return complete;
}

/// Tables inside of the System folder
private bool exportSystem(string systemPath, string directory, LogDg log)
{
    import resource.casepath : findPathCaseInsensitive;
    import std.file : read;
    import std.typecons : tuple;

    bool complete = true;
    foreach (entry; [
        tuple("achievements", ["Achievement_list.lub", "Achievements.lub"]),
        tuple("quests", ["OngoingQuestInfoList_True.lub", "OngoingQuestInfoList.lub"]),
        tuple("maps", ["MapInfo_true.lub", "MapInfo.lub", "MapInfo.lua"])
    ])
    {
        auto L = createExportState();
        foreach (file; entry[1])
        {
            const path = findPathCaseInsensitive(systemPath, file);
            if (path.length == 0)
            {
                continue;
            }

            try
            {
                L["__zr_File"] = cast(string) read(path);
                L.doString(`assert(loadstring(__zr_File, "=System"))()`);
            }
            catch (LuaErrorException err)
            {
                log(LogLevel.error, "While loading " ~ path ~ ": " ~ err.msg);
            }
            break;
        }
        complete = writeJson(L, entry[0], directory, log) && complete;
    }
    return complete;
}

private bool exportItems(string systemPath, string directory, LogDg log)
{
    import iteminfo : runItemInfo;

    auto L = createExportState();
    runItemInfo(L, systemPath, log);
    return writeJson(L, "items", directory, log);
}

/// Everything that has files in the client: the names of the ids by kind, the items using them and the maps.
/// scripts/novidades.py compares it between two versions of a client.
private void exportAssets(string resourcePath, string systemPath, bool mergeClients, string directory, LogDg log)
{
    import iteminfo : loadItemInfo;
    import resource.vfs : listGrfFiles;
    import spriteexport : Kind, loadEntries;
    import std.algorithm.searching : canFind, endsWith;
    import std.conv : to;
    import std.file : write;
    import std.json : JSONOptions, JSONValue;
    import std.path : buildPath;

    JSONValue result;
    foreach (kind, entries; loadEntries(resourcePath, loadItemInfo(systemPath, log).viewItems, log, mergeClients))
    {
        JSONValue[string] names;
        foreach (id, entry; entries)
        {
            uint[] items;
            foreach (item; entry.items)
            {
                items ~= item.id;
            }
            names[id.to!string] = JSONValue([
                "name": JSONValue(entry.constant), "items": JSONValue(items), "file": JSONValue(entry.files[0])
            ]);
        }
        const name = kind.to!Kind.to!string;
        result[name] = names;
        writefln("%-20s %d", name, names.length);
    }

    string[string] maps;
    foreach (file; listGrfFiles(buildPath(resourcePath, "data")))
    {
        if (file.endsWith(".rsw") && !file.canFind('/'))
        {
            maps[file[0 .. $ - 4]] = "";
        }
    }
    result["map"] = maps;
    writefln("%-20s %d", "map", maps.length);

    write(buildPath(directory, "assets.json"), result.toString(JSONOptions.doNotEscapeSlashes));
}
