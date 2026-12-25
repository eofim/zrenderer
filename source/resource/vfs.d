module resource.vfs;

import resource.base : ResourceException;
import resource.grf : Grf, grfKey;

// Shared by all render workers. Written once in mountGrfs, read only afterwards.
private __gshared Grf[] mountedGrfs;
private __gshared string mountedResourcePath;
private __gshared bool mounted = false;

/**
  Makes the files inside of the GRFs available below resourcePath. Files that exist on disk are
  preferred, then the GRFs in the given order. Only the first call has an effect.
  shortcut: the file tables are read once, restart the server after changing a GRF.
  Throws: ResourceException
 */
void mountGrfs(string resourcePath, const(string)[] grfPaths)
{
    synchronized
    {
        if (mounted)
        {
            return;
        }

        Grf[] grfs;
        foreach (path; grfPaths)
        {
            grfs ~= new Grf(path);
        }

        mountedResourcePath = resourcePath;
        mountedGrfs = grfs;
        mounted = true;
    }
}

/// Key of path inside of the GRFs or an empty string if it is not below the resource path
private string keyOf(string path)
{
    import std.path : buildNormalizedPath;
    import std.string : startsWith;

    const root = grfKey(buildNormalizedPath(mountedResourcePath));
    const key = grfKey(buildNormalizedPath(path));

    if (root.length == 0 || root == ".")
    {
        return key;
    }
    return key.startsWith(root ~ "/") ? key[root.length + 1 .. $] : "";
}

enum size_t NotFound = size_t.max;

/// Where path is found: 0 is the disk, followed by the GRFs. Lower ranks have priority.
size_t rankOf(string path)
{
    import std.file : exists;

    if (exists(path))
    {
        return 0;
    }

    if (mountedGrfs.length > 0)
    {
        const key = keyOf(path);
        foreach (i, grf; mountedGrfs)
        {
            if (grf.contains(key))
            {
                return i + 1;
            }
        }
    }

    return NotFound;
}

bool resourceExists(string path)
{
    return rankOf(path) != NotFound;
}

/// Throws: ResourceException
ubyte[] readResource(string path)
{
    import std.file : read, FileException;

    const rank = rankOf(path);
    if (rank != 0 && rank != NotFound)
    {
        return mountedGrfs[rank - 1].read(keyOf(path));
    }

    try
    {
        return cast(ubyte[]) read(path);
    }
    catch (FileException err)
    {
        throw new ResourceException(err.msg ~ (mountedGrfs.length > 0 ? " (also not found in the GRFs)" : ""));
    }
}

/// Files below directory that are inside of the GRFs, relative to it
string[] listGrfFiles(string directory)
{
    import std.string : startsWith;

    string[] files;
    if (mountedGrfs.length > 0)
    {
        const prefix = keyOf(directory) ~ "/";
        foreach (grf; mountedGrfs)
        {
            foreach (key; grf.keys)
            {
                if (key.startsWith(prefix))
                {
                    files ~= key[prefix.length .. $];
                }
            }
        }
    }
    return files;
}
