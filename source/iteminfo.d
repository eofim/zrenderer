module iteminfo;

import logging : LogLevel, LogDg;
import luad.state : LuaState;

/**
  Loads the resource names (used by icons and collections) of all items.
  Returns: Resource name by item id. Empty if systemPath does not contain an Iteminfo.
 */
string[uint] loadItemResourceNames(string systemPath, LogDg log)
{
    string[uint] names;

    auto L = new LuaState;
    L.openLibs();

    L["__zr_AddItem"] = delegate void(uint id, string unidentified, string identified) {
        const name = identified.length > 0 ? identified : unidentified;
        if (name.length > 0)
        {
            names[id] = decodeResourceName(name);
        }
    };
    L.doString(q"LUA
function AddItem(id, _, unidentifiedResource, _, identifiedResource)
    __zr_AddItem(id, unidentifiedResource or "", identifiedResource or "")
    return true, "good"
end
LUA");

    runItemInfo(L, systemPath, log);
    return names;
}

/**
  Runs the Iteminfo of the client the same way the client does. So files loaded with require or dofile, their
  priority and compiled files work too. The Add* functions it calls (e.g. AddItem) are optional and have to be
  defined in L.
 */
void runItemInfo(LuaState L, string systemPath, LogDg log)
{
    import luad.error : LuaErrorException;
    import resource.casepath : findPathCaseInsensitive;
    import std.array : replace;
    import std.file : read;
    import std.path : absolutePath, buildNormalizedPath, dirName;

    const system = buildNormalizedPath(absolutePath(systemPath));

    string mainFile;
    foreach (candidate; ["Iteminfo.lua", "Iteminfo.lub", "itemInfo_true.lub", "itemInfo_true.lua", "iteminfo_new.lub"])
    {
        mainFile = findPathCaseInsensitive(system, candidate);
        if (mainFile.length > 0)
        {
            break;
        }
    }

    if (mainFile.length == 0)
    {
        log(LogLevel.warning, "No Iteminfo found in \"" ~ system ~ "\". Item icons and collections by id are not available.");
        return;
    }

    // name is a module ("System.Folder.File") or a path ("System/Folder/File.lub") relative to the client
    L["__zr_Read"] = delegate string(string name, bool isModule) {
        const path = (isModule ? name.replace(".", "/") : name).replace("\\", "/");
        foreach (extension; isModule ? [".lua", ".lub"] : [""])
        {
            // The folder itself doesn't have to be called System
            foreach (base; [dirName(system), system])
            {
                string relative = path ~ extension;
                if (base == system)
                {
                    import std.algorithm.searching : startsWith;
                    import std.uni : toLower;

                    if (!relative.toLower.startsWith("system/"))
                    {
                        continue;
                    }
                    relative = relative["system/".length .. $];
                }

                const file = findPathCaseInsensitive(base, relative);
                if (file.length > 0)
                {
                    return cast(string) read(file);
                }
            }
        }
        log(LogLevel.warning, "Iteminfo references a missing file: " ~ name);
        return "";
    };

    try
    {
        L.doString(ClientFunctions);
        L["__zr_Main"] = cast(string) read(mainFile);
        L.doString(`assert(loadstring(__zr_Main, "=Iteminfo"))() local ok, msg = main() if ok == false then error(msg) end`);
    }
    catch (LuaErrorException err)
    {
        log(LogLevel.error, "While loading " ~ mainFile ~ ": " ~ err.msg);
    }
}

/// Name of a texture or sprite as UTF-8
string decodeResourceName(string name)
{
    import resource.str : decodeName;

    return isUtf8Korean(name) ? name : decodeName(cast(const(ubyte)[]) name);
}

// Some clients (e.g. twRO) ship the names as UTF-8 instead of Windows-949
private bool isUtf8Korean(string name)
{
    import std.algorithm.searching : any;
    import std.utf : byDchar, UTFException, validate;

    try
    {
        validate(name);
    }
    catch (UTFException)
    {
        return false;
    }
    return name.byDchar.any!(c => c >= '가' && c <= '힣');
}

private enum ClientFunctions = q"LUA
local loaded = {}

local function run(name, isModule)
    local code = __zr_Read(name, isModule)
    if code ~= "" then
        return assert(loadstring(code, "=" .. name))()
    end
end

function require(name)
    if not loaded[name] then
        loaded[name] = true
        run(name, true)
    end
end

function dofile(name)
    return run(name, false)
end

-- Everything the caller did not ask for
setmetatable(_G, { __index = function(_, name)
    if type(name) == "string" and name:match("^Add") then
        return function() return true, "good" end
    end
end })
LUA";

unittest
{
    import std.conv : to;
    import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
    import std.path : buildPath;
    import std.process : thisProcessID;

    const base = buildPath(tempDir(), "zrenderer_iteminfo_" ~ thisProcessID.to!string);
    mkdirRecurse(buildPath(base, "System", "Custom"));
    scope (exit) rmdirRecurse(base);

    uint warnings = 0;
    void log(LogLevel level, string)
    {
        if (level >= LogLevel.warning)
        {
            ++warnings;
        }
    }

    const system = buildPath(base, "System");
    assert(loadItemResourceNames(system, &log).length == 0);
    assert(warnings == 1);

    write(buildPath(system, "iteminfo.lua"), `
        function main()
            local seen = {}
            for _, file in pairs({ "System.Custom.First", "System.Custom.Missing", "System.Custom.second" }) do
                require(file)
                for id, item in pairs(tbl) do
                    if not seen[id] then
                        seen[id] = true
                        AddItem(id, "", item.u, "", item.i, 0, 0)
                        AddItemIdentifiedDesc(id, "text")
                    end
                end
            end
            return true, "good"
        end`);
    write(buildPath(system, "Custom", "First.lua"), `tbl = { [1] = { u = "u1", i = "first" }, [2] = { u = "u2", i = "" } }`);
    // Windows-949 encoded name
    write(buildPath(system, "Custom", "Second.lua"), cast(const(ubyte)[]) "tbl = { [1] = { u = '', i = 'second' }, [3] = { u = '', i = '" ~
            cast(const(ubyte)[]) [0xBB, 0xA1, 0xB0, 0xA3] ~ cast(const(ubyte)[]) "' }, [4] = { u = '', i = '빨간' } }");

    auto names = loadItemResourceNames(system, &log);
    assert(names == [1u: "first", 2u: "u2", 3u: "빨간", 4u: "빨간"]);
    assert(warnings == 2);
}
