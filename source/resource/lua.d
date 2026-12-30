module resource.lua;

import resource.base;

struct LuaVersion
{
    size_t rank; // See resource.vfs.ranksOf
    string filename;
    ubyte[] buffer;
}

class LuaResource : BaseResource
{
    private ubyte[] _buffer;

    static immutable(string[]) fileExtensions = ["lub", "lua"];
    static immutable(string) filePath = "luafiles514/lua files";

    this(string filename, string resourcePath)
    {
        super(filename, resourcePath, filePath, fileExtensions);
    }

    /// The file as it exists in every source (disk and GRFs), highest priority first
    LuaVersion[] versions() const
    {
        import resource.vfs : ranksOf, readResource;
        import std.algorithm.sorting : sort;
        import std.array : array;
        import std.path : setExtension;

        LuaVersion[size_t] byRank;

        // On disk the .lua is an edited copy of the .lub. Inside of a GRF the game reads the .lub: FLRO has old .lua leftovers.
        foreach (extension; fileExtensions)
        {
            const filename = setExtension(this._filename, extension);
            foreach (rank; ranksOf(filename))
            {
                auto buffer = readResource(filename, rank);
                if (buffer.length > 0 && (rank == 0 || rank !in byRank))
                {
                    byRank[rank] = LuaVersion(rank, filename, buffer);
                }
            }
        }

        return byRank.values.sort!((a, b) => a.rank < b.rank).array;
    }

    override void load()
    {
        if (this._filename.length == 0)
        {
            return;
        }

        import std.exception : enforce;
        import std.format : format;

        auto versions = this.versions();
        enforce!ResourceException(versions.length > 0,
                format("LuaResource (%s) does not exist or is empty", this.name));

        this._filename = versions[0].filename;
        this._buffer = versions[0].buffer;

        this._usable = true;
    }

    override void load(const(ubyte)[] buffer)
    {
        this._buffer = buffer.dup;
        this._usable = true;
    }

    import luad.state : LuaState;

    void loadIntoLuaState(ref LuaState L)
    {
        if (this._buffer.length == 0)
        {
            return;
        }

        import luad.error : LuaErrorException;

        try
        {
            import luad.c.lua : lua_gettop, lua_pop, lua_pcall, lua_error, LUA_MULTRET;
            import luad.c.lauxlib : luaL_loadbuffer;
            import std.exception : enforce;

            const top = lua_gettop(L.state);

            auto ret = luaL_loadbuffer(L.state, cast(char*) this._buffer.ptr, this._buffer.length,
                    this._filename.ptr);

            if (ret > 0)
            {
                lua_error(L.state);
            }

            //enforce!ResourceException(lua_pcall(L.state, 0, LUA_MULTRET, 0) == 0, "Error loading lua resource.");
            ret = lua_pcall(L.state, 0, LUA_MULTRET, 0);
            if (ret > 0)
            {
                lua_error(L.state);
            }

            const ntop = lua_gettop(L.state);
            lua_pop(L.state, ntop - top);
        }
        catch (LuaErrorException err)
        {
            throw new ResourceException("While loading lua resource \"" ~ this.filename ~ "\": " ~ err.msg);
        }
    }
}
