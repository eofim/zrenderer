module resource.lua;

import resource.base;

class LuaResource : BaseResource
{
    private ubyte[] _buffer;

    static immutable(string[]) fileExtensions = ["lub", "lua"];
    static immutable(string) filePath = "luafiles514/lua files";

    this(string filename, string resourcePath)
    {
        super(filename, resourcePath, filePath, fileExtensions);
    }

    override void load()
    {
        if (this._filename.length == 0)
        {
            return;
        }

        import resource.vfs : NotFound, rankOf, readResource;
        import std.exception : enforce;
        import std.format : format;
        import std.path : setExtension;

        const basename = this._filename;
        size_t bestRank = NotFound;

        // The source with the highest priority wins, no matter which extension it uses
        foreach (extension; this.fileExtensions)
        {
            const filename = setExtension(basename, extension);
            const rank = rankOf(filename);

            if (rank == NotFound || rank > bestRank)
            {
                continue;
            }

            auto buffer = readResource(filename);
            if (buffer.length > 0)
            {
                bestRank = rank;
                this._filename = filename;
                this._buffer = buffer;
            }
        }

        enforce!ResourceException(bestRank != NotFound,
                format("LuaResource (%s) does not exist or is empty", this.name));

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
