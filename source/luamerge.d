module luamerge;

import luad.state : LuaState;
import logging : LogLevel, LogDg;
import resource : ResourceManager, ResourceException;
import resource.lua : LuaResource, LuaVersion;

/// A Lua file that only contains tables. The first name that a source has is used.
struct TableFile
{
    string[] names;
    bool optional = false;
}

/**
  Loads the tables of every source (disk and GRFs) and merges them by key, so entries that are missing
  in an outdated file are taken from the other sources. The highest priority wins if a key exists more than once.

  The constants (e.g. ACCESSORY_IDs) can have different values per source. That's why the files using them are
  executed with the constants of their own source. Only constants missing there are taken from the others.
  Throws: ResourceException if a file that is not optional can't be loaded from any source
 */
void loadMergedTables(ref LuaState L, ResourceManager resManager, LogDg log,
        const TableFile[] constantFiles, const TableFile[] dataFiles)
{
    L.doString(MergeHelpers);

    foreach (file; constantFiles)
    {
        loadTableFile(L, resManager, log, file, true);
    }
    foreach (file; dataFiles)
    {
        loadTableFile(L, resManager, log, file, false);
    }

    L.doString("__zr_MergeFinish()");
}

private void loadTableFile(ref LuaState L, ResourceManager resManager, LogDg log, const TableFile file, bool constants)
{
    import luad.lfunction : LuaFunction;
    import std.algorithm.searching : canFind;
    import std.algorithm.sorting : sort;

    LuaVersion[] versions;
    foreach (name; file.names)
    {
        foreach (candidate; resManager.get!LuaResource(name).versions())
        {
            if (!versions.canFind!(existing => existing.rank == candidate.rank))
            {
                versions ~= candidate;
            }
        }
    }
    versions.sort!((a, b) => a.rank < b.rank);

    auto run = L.get!LuaFunction("__zr_MergeRun");
    string lastError = "LuaResource (" ~ file.names[0] ~ ") does not exist or is empty";
    bool loaded = false;

    foreach (ver; versions)
    {
        const error = run.call!string(cast(string) ver.buffer, ver.filename, ver.rank, constants);
        if (error.length == 0)
        {
            loaded = true;
        }
        else
        {
            import std.conv : to;

            lastError = "While loading lua resource \"" ~ ver.filename ~ "\" (source " ~ ver.rank.to!string ~ "): " ~ error;
            log(LogLevel.warning, lastError);
        }
    }

    if (!loaded)
    {
        if (!file.optional)
        {
            throw new ResourceException(lastError);
        }
        log(LogLevel.info, lastError);
    }
}

private enum MergeHelpers = q"LUA
local merged = {}
local constantsOf = {}
local completed = {}

local function fill(target, source)
    for key, value in pairs(source) do
        if rawget(target, key) == nil then
            target[key] = value
        end
    end
end

-- Lists of ids can't be merged by key
local lists = { RobeTopLayer = true }

local function append(target, source)
    local known = {}
    for _, value in ipairs(target) do
        known[value] = true
    end
    for _, value in ipairs(source) do
        if not known[value] then
            target[#target + 1] = value
        end
    end
end

function __zr_MergeRun(code, name, source, isConstants)
    local chunk, err = loadstring(code, "=" .. name)
    if chunk == nil then
        return err
    end

    local own = constantsOf[source] or {}
    constantsOf[source] = own

    if not isConstants and not completed[source] then
        completed[source] = true
        for global, value in pairs(own) do
            if type(value) == "table" then
                fill(value, merged[global])
            end
        end
    end

    local defined = setmetatable({}, { __index = function(_, global)
        if own[global] ~= nil then
            return own[global]
        elseif merged[global] ~= nil then
            return merged[global]
        end
        return _G[global]
    end })
    setfenv(chunk, defined)
    local ok, message = pcall(chunk)

    for global, value in pairs(defined) do
        if type(value) == "table" then
            if merged[global] == nil then
                merged[global] = {}
            end
            if lists[global] then
                append(merged[global], value)
            else
                fill(merged[global], value)
            end
        elseif merged[global] == nil then
            if type(value) == "function" then
                setfenv(value, _G)
            end
            merged[global] = value
        end
        if isConstants then
            own[global] = value
        end
    end

    return ok and "" or tostring(message)
end

function __zr_MergeFinish()
    for global, value in pairs(merged) do
        _G[global] = value
    end
    __zr_MergeRun = nil
    __zr_MergeFinish = nil
end
LUA";

unittest
{
    import luad.lfunction : LuaFunction;

    auto L = new LuaState;
    L.openLibs();
    L.doString(MergeHelpers);

    string run(string code, size_t source, bool constants)
    {
        return L.get!LuaFunction("__zr_MergeRun").call!string(code, "test", source, constants);
    }

    // HAT_B has a different id per source, HAT_C and HAT_D only exist in one of them
    assert(run("IDS = { HAT_A = 1, HAT_B = 2, HAT_D = 9 }", 0, true) == "");
    assert(run("IDS = { HAT_A = 1, HAT_B = 5, HAT_C = 2 }", 1, true) == "");

    assert(run("NAMES = { [IDS.HAT_A] = 'a0', [IDS.HAT_B] = 'b0' } RobeTopLayer = { IDS.HAT_A }", 0, false) == "");
    assert(run("NAMES = { [IDS.HAT_A] = 'a1', [IDS.HAT_B] = 'b1', [IDS.HAT_C] = 'c1', [IDS.HAT_D] = 'd1' }" ~
                " RobeTopLayer = { IDS.HAT_B, IDS.HAT_A }", 1, false) == "");
    // A source without constants uses the merged ones, a broken one is reported and skipped
    assert(run("NAMES = { [IDS.HAT_B] = 'b2', [77] = 'x2' }", 2, false) == "");
    assert(run("NAMES = { [IDS.MISSING] = 'y' }", 3, false).length > 0);
    assert(run("not lua", 4, false).length > 0);
    L.doString("__zr_MergeFinish()");

    L.doString(`
        assert(NAMES[1] == "a0" and NAMES[2] == "b0") -- highest priority wins
        assert(NAMES[5] == "b1") -- id of its own source
        assert(NAMES[9] == "d1" and NAMES[77] == "x2")
        assert(IDS.HAT_B == 2 and IDS.HAT_C == 2)
        assert(#RobeTopLayer == 2 and RobeTopLayer[1] == 1 and RobeTopLayer[2] == 5)
        assert(__zr_MergeRun == nil)
    `);
}
