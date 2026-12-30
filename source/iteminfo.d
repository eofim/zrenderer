module iteminfo;

import core.memory : GC;
import logging : LogLevel, LogDg;
import luad.state : LuaState;

/// An item with a view (ClassNum)
struct ViewItem
{
    uint id;
    uint view;
    string resource;
    string description; // As it is in the file, one line per line
    string source; // The entry of the Iteminfo as Lua code
}

struct ItemInfo
{
    string[uint] resourceNames; // Used by icons and collections
    ViewItem[] viewItems;
    string[uint] sources; // The entry of every item as Lua code, used by the item downloads
}

/// Empty if systemPath does not contain an Iteminfo
ItemInfo loadItemInfo(string systemPath, LogDg log)
{
    ItemInfo info;

    auto L = new LuaState;
    L.openLibs();

    L["__zr_AddItem"] = delegate void(uint id, string unidentified, string identified, string source) {
        const name = identified.length > 0 ? identified : unidentified;
        if (name.length > 0)
        {
            info.resourceNames[id] = decodeResourceName(name);
            info.sources[id] = source;
        }
    };
    auto addView = delegate void(uint id, uint view, string unidentified, string identified, string description,
            string source) {
        // The unidentified one is a generic image that every client has
        const name = identified.length > 0 ? identified : unidentified;
        info.viewItems ~= ViewItem(id, view, decodeResourceName(name), description, source);
    };
    // The memory of Lua is not scanned by the garbage collector. Both delegates share the same context.
    GC.addRoot(addView.ptr);
    scope (exit) GC.removeRoot(addView.ptr);
    L["__zr_AddView"] = addView;
    L.doString(q"LUA
local fields = { "unidentifiedDisplayName", "unidentifiedResourceName", "unidentifiedDescriptionName",
    "identifiedDisplayName", "identifiedResourceName", "identifiedDescriptionName", "slotCount", "ClassNum",
    "EffectID", "costume", "PackageID" }

local function toCode(value)
    if type(value) == "string" then
        return string.format("%q", value)
    elseif type(value) == "table" then
        local lines = {}
        for _, line in ipairs(value) do
            lines[#lines + 1] = "\n\t\t\t" .. toCode(line)
        end
        return "{" .. table.concat(lines, ",") .. (#lines > 0 and "\n\t\t}" or "}")
    end
    return tostring(value)
end

function AddItem(id, _, unidentifiedResource, _, identifiedResource, _, view)
    -- The Iteminfo adds the items of the global tbl, but this is only a convention
    local item = type(tbl) == "table" and type(tbl[id]) == "table" and tbl[id] or {}
    local code = {}
    for _, field in ipairs(fields) do
        if item[field] ~= nil then
            code[#code + 1] = "\t\t" .. field .. " = " .. toCode(item[field])
        end
    end
    local source = #code > 0 and "\t[" .. id .. "] = {\n" .. table.concat(code, ",\n") .. "\n\t}," or ""
    __zr_AddItem(id, unidentifiedResource or "", identifiedResource or "", source)
    view = tonumber(view) or 0
    if view > 0 then
        local description = type(item.identifiedDescriptionName) == "table" and item.identifiedDescriptionName or {}
        __zr_AddView(id, view, unidentifiedResource or "", identifiedResource or "", table.concat(description, "\n"),
            source)
    end
    return true, "good"
end
LUA");

    runItemInfo(L, systemPath, log);
    return info;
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
    auto readFile = delegate string(string name, bool isModule) {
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
    GC.addRoot(readFile.ptr);
    scope (exit) GC.removeRoot(readFile.ptr);
    L["__zr_Read"] = readFile;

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
    assert(loadItemInfo(system, &log).resourceNames.length == 0);
    assert(warnings == 1);

    write(buildPath(system, "iteminfo.lua"), `
        function main()
            local seen = {}
            for _, file in pairs({ "System.Custom.First", "System.Custom.Missing", "System.Custom.second" }) do
                require(file)
                for id, item in pairs(tbl) do
                    if not seen[id] then
                        seen[id] = true
                        AddItem(id, "", item.u, "", item.i, 0, item.ClassNum or 0)
                        AddItemIdentifiedDesc(id, "text")
                    end
                end
            end
            return true, "good"
        end`);
    write(buildPath(system, "Custom", "First.lua"), `tbl = { [1] = { u = "u1", i = "first", ClassNum = 7,
            identifiedDescriptionName = { "a", 'say "b"' } }, [2] = { u = "u2", i = "" } }`);
    // Windows-949 encoded name
    write(buildPath(system, "Custom", "Second.lua"), cast(const(ubyte)[]) "tbl = { [1] = { u = '', i = 'second' }, [3] = { u = '', i = '" ~
            cast(const(ubyte)[]) [0xBB, 0xA1, 0xB0, 0xA3] ~ cast(const(ubyte)[]) "' }, [4] = { u = '', i = '빨간' } }");

    auto info = loadItemInfo(system, &log);
    assert(info.viewItems == [ViewItem(1, 7, "first", "a\nsay \"b\"", "\t[1] = {\n" ~
            "\t\tidentifiedDescriptionName = {\n\t\t\t\"a\",\n\t\t\t\"say \\\"b\\\"\"\n\t\t},\n\t\tClassNum = 7\n\t},")]);
    assert(info.sources.length == 4 && info.sources[1] == info.viewItems[0].source);
    assert(info.sources[2] == ""); // This test names the resource "u" and "i", which are not fields of the client
    assert(info.resourceNames == [1u: "first", 2u: "u2", 3u: "빨간", 4u: "빨간"]);
    assert(warnings == 2);
}
