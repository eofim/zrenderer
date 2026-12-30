module spriteexport;

import iteminfo : ViewItem;
import logging : LogLevel, LogDg;
import luad.state : LuaState;
import resource : ResourceManager, buildFilepath;
import resource.lua : LuaResource;

/// Os nomes são usados nas rotas e nos arquivos baixados
enum Kind
{
    npc,
    monster,
    hat,
    robe
}

/// Linha para colar em uma tabela do client, em Windows-949 como o arquivo dela
struct TableLine
{
    string file; // jobname
    string table; // JobNameTable
    string text;
}

struct ExportEntry
{
    uint id;
    string constant; // JT_4_F_KAFRA1
    string[] files; // Caminhos no client com '/', em UTF-8
    TableLine[] lines;
    ViewItem[] items; // Itens que usam o chapéu ou a capa
}

private immutable string[][Kind.max + 1] TableFiles = [
    Kind.npc: ["npcidentity", "jobidentity", "jobname", "shadowtable"],
    Kind.monster: ["npcidentity", "jobidentity", "jobname", "shadowtable"],
    Kind.hat: ["accessoryid", "accname"],
    Kind.robe: ["spriterobeid", "spriterobename"]
];

/// Lê o que o client tem de cada tipo e tem sprite. Vale só a tabela com maior prioridade, como no jogo.
/// Com mergeClients cada GRF é um client diferente: os IDs que faltam em um vêm dos seguintes.
ExportEntry[uint][Kind.max + 1] loadEntries(string resourcePath, ViewItem[] items, LogDg log, bool mergeClients = false)
{
    auto robes = listRobes(resourcePath);
    ExportEntry[uint][Kind.max + 1] result;
    foreach (rows; loadRows(resourcePath, log, mergeClients))
    {
        ExportEntry[uint][Kind.max + 1] client;
        foreach (row; rows)
        {
            if (row.id in result[row.kind])
            {
                continue;
            }

            auto entry = ExportEntry(row.shownId, row.constant, null, row.lines);
            foreach (name; row.names)
            {
                entry.files ~= row.kind == Kind.robe ? robes.get(decode(name), null)
                    : spriteFiles(resourcePath, row.kind, decode(name));
            }

            // Um ID pode ter mais de um nome. A ordem das tabelas Lua muda, então vale o primeiro em ordem alfabética.
            const existing = row.id in client[row.kind];
            if (entry.files.length > 0 && (existing is null || entry.constant < existing.constant))
            {
                client[row.kind][row.id] = entry;
            }
        }
        foreach (kind, entries; client)
        {
            foreach (id, entry; entries)
            {
                result[kind][id] = entry;
            }
        }
    }

    // Versões de um ID que tem outro sprite em outro servidor: usam os mesmos itens
    uint[][uint][Kind.max + 1] variants;
    foreach (kind, entries; result)
    {
        foreach (id, entry; entries)
        {
            if (entry.id != id)
            {
                variants[kind][entry.id] ~= id;
            }
        }
    }

    foreach (item; items)
    {
        Kind kind;
        if (!kindOf(item, kind))
        {
            continue;
        }
        foreach (id; item.view ~ variants[kind].get(item.view, null))
        {
            if (auto entry = id in result[kind])
            {
                entry.items ~= item;
                entry.files ~= itemFiles(resourcePath, item.resource);
            }
        }
    }
    return result;
}

/// O ClassNum 5 pode ser um chapéu, uma capa ou uma arma. Só a descrição diz onde o item é equipado.
/// Sem ela, vale a faixa oficial de IDs. Retorna false se não é chapéu nem capa.
private bool kindOf(const ViewItem item, out Kind kind)
{
    import clienttext : decodeText;
    import std.algorithm.searching : canFind;
    import std.array : split;
    import std.uni : toLower;

    static immutable positions = ["equipa em", "equipado em", "posi", "loca", "위치", "位置"];
    static immutable types = ["tipo", "type", "class", "계열", "系列"];
    static immutable robes = ["capa", "garment", "manto", "걸칠", "披肩", "肩"];
    static immutable hats = ["topo", "meio", "baixo", "cabe", "chap", "upper", "mid", "lower", "head", "상단", "중단",
        "하단", "투구", "頭", "头"];

    static bool any(string text, const string[] words)
    {
        foreach (word; words)
        {
            if (text.canFind(word))
            {
                return true;
            }
        }
        return false;
    }

    // "Equipa em" é mais exato que "Tipo"
    foreach (labels; [positions, types])
    {
        foreach (line; item.description.split('\n'))
        {
            const parts = decodeText(line).toLower.split(':');
            foreach (i; 1 .. parts.length)
            {
                if (!any(parts[i - 1], labels))
                {
                    continue;
                }
                const isRobe = any(parts[i], robes);
                if (isRobe || any(parts[i], hats))
                {
                    kind = isRobe ? Kind.robe : Kind.hat;
                    return true;
                }
            }
        }
    }

    bool within(uint first, uint last)
    {
        return item.id >= first && item.id <= last;
    }

    if (within(2500, 2599) || within(20_500, 20_999) || within(480_000, 489_999))
    {
        kind = Kind.robe;
        return true;
    }
    kind = Kind.hat;
    return within(2200, 2299) || within(5000, 5999) || within(18_500, 20_499) || within(31_000, 31_999) ||
        within(400_000, 439_999);
}

/// Ícone, collection e sprite no chão
private string[] itemFiles(string resourcePath, string resource)
{
    import resource.vfs : resourceExists;
    import std.algorithm.iteration : filter;
    import std.array : array;
    import std.path : buildPath;
    import std.uni : toLower;

    const name = resource.toLower;
    if (name.length == 0)
    {
        return [];
    }
    return [
        "data/texture/유저인터페이스/item/" ~ name ~ ".bmp",
        "data/texture/유저인터페이스/collection/" ~ name ~ ".bmp",
        "data/sprite/아이템/" ~ name ~ ".spr",
        "data/sprite/아이템/" ~ name ~ ".act"
    ].filter!(file => resourceExists(buildPath(resourcePath, file))).array;
}

private struct Row
{
    Kind kind;
    uint id;
    uint shownId; // Diferente do id só nas versões do variantes.grf
    string constant;
    string[] names;
    TableLine[] lines;
}

/// Uma lista por client: só a do primeiro, a não ser com mergeClients
private Row[][] loadRows(string resourcePath, LogDg log, bool mergeClients)
{
    import resource.lua : LuaVersion;
    import std.algorithm.sorting : sort;

    auto resManager = new ResourceManager(resourcePath);
    LuaVersion[string] first;
    LuaVersion[string][size_t] byRank;
    foreach (file; TableFiles[Kind.npc] ~ TableFiles[Kind.hat] ~ TableFiles[Kind.robe])
    {
        auto versions = resManager.get!LuaResource("datainfo/" ~ file).versions();
        if (versions.length == 0)
        {
            log(LogLevel.warning, "Sprite downloads: " ~ file ~ " not found");
            continue;
        }
        first[file] = versions[0];
        foreach (ver; versions)
        {
            byRank[ver.rank][file] = ver;
        }
    }

    if (!mergeClients)
    {
        return [runTables(first, log)];
    }
    Row[][] rows;
    foreach (rank; byRank.keys.sort)
    {
        rows ~= runTables(byRank[rank], log);
    }
    return rows;
}

private Row[] runTables(LuaVersion)(LuaVersion[string] tables, LogDg log)
{
    import luad.lfunction : LuaFunction;

    auto L = new LuaState;
    // Sem isto o coletor de memória pode fechar o Lua antes do destrutor de run, que ainda o usa
    scope (exit) destroy(L);
    L.openLibs();
    // O erro volta como texto: lançar a partir do Lua derruba o servidor
    L.doString(`function __zr_run(code, name)
        local chunk, err = loadstring(code, "=" .. name)
        if chunk == nil then return err end
        local ok, message = pcall(chunk)
        return ok and "" or tostring(message)
    end`);
    auto run = L.get!LuaFunction("__zr_run");

    foreach (file; TableFiles[Kind.npc] ~ TableFiles[Kind.hat] ~ TableFiles[Kind.robe])
    {
        if (file !in tables)
        {
            continue;
        }
        const error = run.call!string(cast(string) tables[file].buffer, file);
        if (error.length > 0)
        {
            log(LogLevel.warning, "Sprite downloads: " ~ error);
        }
    }
    return readRows(L);
}

private Row[] readRows(LuaState L)
{
    import resolver : isMonster, isNPC;
    import std.algorithm.searching : canFind;
    import std.array : split;
    import std.conv : to;

    // Cada linha: grupo, id, constante, nome, segundo nome e depois arquivo, tabela e texto de cada TableLine
    L.doString(`
        __zr_rows = {}
        local function each(ids, names, callback)
            for constant, id in pairs(ids or {}) do
                local name = type(id) == "number" and (names or {})[id]
                if name then
                    -- O variantes.grf, do novidades.py, dá um ID livre a cada versão e guarda aqui o ID e a constante do jogo
                    local original = (VariantOf or {})[id] or { id, constant }
                    local row = callback(original[2], original[1], name)
                    row[2] = id .. "/" .. original[1]
                    __zr_rows[#__zr_rows + 1] = row
                end
            end
        end
        local function named(ids, constant, name)
            return "\t[" .. ids .. "." .. constant .. "] = \"" .. name:gsub("\\", "\\\\") .. "\","
        end

        each(jobtbl, JobNameTable, function(constant, id, name)
            local line = "\t" .. constant .. " = " .. id .. ","
            local row = { "job", tostring(id), constant, name, "",
                "npcidentity", "jobtbl", line,
                "jobname", "JobNameTable", named("jobtbl", constant, name) }
            local shadow = (ShadowFactorTable or {})[id]
            if shadow then
                local ids = (JTtbl or {})[constant] == id and "JTtbl" or "jobtbl"
                local more = { "shadowtable", "ShadowFactorTable", "\t[" .. ids .. "." .. constant .. "] = " .. shadow .. "," }
                if ids == "JTtbl" then
                    more[4], more[5], more[6] = "jobidentity", "JTtbl", line
                end
                for _, value in ipairs(more) do
                    row[#row + 1] = value
                end
            end
            return row
        end)

        each(ACCESSORY_IDs, AccNameTable, function(constant, id, name)
            return { "hat", tostring(id), constant, name, "",
                "accessoryid", "ACCESSORY_IDs", "\t" .. constant .. " = " .. id .. ",",
                "accname", "AccNameTable", named("ACCESSORY_IDs", constant, name) }
        end)

        local top = {}
        for _, id in ipairs(RobeTopLayer or {}) do
            top[id] = true
        end
        each(SPRITE_ROBE_IDs, RobeNameTable, function(constant, id, name)
            local english = (RobeNameTable_Eng or {})[id]
            local row = { "robe", tostring(id), constant, name, english ~= name and english or "",
                "spriterobeid", "SPRITE_ROBE_IDs", "\t" .. constant .. " = " .. id .. ",",
                "spriterobename", "RobeNameTable", named("SPRITE_ROBE_IDs", constant, name) }
            if english then
                row[#row + 1] = "spriterobename"
                row[#row + 1] = "RobeNameTable_Eng"
                row[#row + 1] = named("SPRITE_ROBE_IDs", constant, english)
            end
            if top[id] then
                row[#row + 1] = "spriterobename"
                row[#row + 1] = "RobeTopLayer"
                row[#row + 1] = "\tSPRITE_ROBE_IDs." .. constant .. ","
            end
            return row
        end)`);

    Row[] rows;
    foreach (values; L.get!(string[][])("__zr_rows"))
    {
        Row row;
        const ids = values[1].split("/");
        row.id = ids[0].to!uint;
        row.shownId = ids[1].to!uint;
        if (values[0] != "job")
        {
            row.kind = values[0].to!Kind;
        }
        else if (isNPC(row.id))
        {
            row.kind = Kind.npc;
        }
        else if (isMonster(row.id))
        {
            row.kind = Kind.monster;
        }
        else
        {
            continue;
        }

        row.constant = values[2];
        row.names = values[4].length > 0 ? values[3 .. 5] : values[3 .. 4];
        for (size_t i = 5; i + 2 < values.length; i += 3)
        {
            row.lines ~= TableLine(values[i], values[i + 1], values[i + 2]);
        }
        rows ~= row;
    }
    return rows;
}

private string decode(string raw)
{
    import resource.str : decodeName;
    import std.string : representation;
    import std.uni : toLower;

    return decodeName(raw.representation).toLower;
}

/// O .spr e o .act, quando os dois existem. Os modelos 3D (.gr2) ficam de fora.
private string[] spriteFiles(string resourcePath, Kind kind, string name)
{
    import resource.vfs : resourceExists;
    import std.path : buildPath;

    string[] candidates;
    final switch (kind)
    {
    case Kind.npc:
        candidates = ["npc/" ~ name];
        break;
    case Kind.monster:
        candidates = ["몬스터/" ~ name];
        break;
    case Kind.hat:
        foreach (gender; ["남", "여"])
        {
            foreach (folder; [gender, gender ~ "_doram"])
            {
                candidates ~= "악세사리/" ~ folder ~ "/" ~ gender ~ name;
            }
        }
        break;
    case Kind.robe:
        assert(false, "See listRobes");
    }

    string[] files;
    foreach (candidate; candidates)
    {
        const file = "data/sprite/" ~ candidate;
        if (resourceExists(buildPath(resourcePath, file ~ ".spr")) && resourceExists(buildPath(resourcePath, file ~ ".act")))
        {
            files ~= [file ~ ".spr", file ~ ".act"];
        }
    }
    return files;
}

/// Arquivos por pasta de capa: cada uma tem um sprite por classe e gênero
private string[][string] listRobes(string resourcePath)
{
    import resource.vfs : listGrfFiles;
    import std.algorithm.iteration : uniq;
    import std.algorithm.searching : endsWith, findSplit;
    import std.algorithm.sorting : sort;
    import std.array : array, replace;
    import std.file : dirEntries, exists, SpanMode;
    import std.path : absolutePath, relativePath;
    import std.uni : toLower;

    enum folder = "로브";
    const root = buildFilepath(resourcePath, "sprite", folder);

    string[] files = listGrfFiles(root);
    if (exists(root))
    {
        foreach (entry; dirEntries(root, SpanMode.depth))
        {
            if (entry.isFile)
            {
                files ~= relativePath(entry.name.absolutePath, root.absolutePath).replace("\\", "/").toLower;
            }
        }
    }

    string[][string] robes;
    foreach (file; files)
    {
        const parts = file.findSplit("/");
        // Há arquivos perdidos nessas pastas, até um .bat
        if (parts && (file.endsWith(".act") || file.endsWith(".spr")))
        {
            robes[parts[0]] ~= "data/sprite/" ~ folder ~ "/" ~ file;
        }
    }
    foreach (ref list; robes)
    {
        list = list.sort.uniq.array;
    }
    return robes;
}

/// Sons citados nos .act que existem no client. Chapéus e capas só usam sons comuns, que todo client tem.
private string[] soundsOf(string resourcePath, const ExportEntry entry)
{
    import resource.act : ActResource;
    import resource.vfs : readResource, resourceExists;
    import std.algorithm.searching : canFind, endsWith;
    import std.path : buildPath;

    string[] sounds;
    foreach (file; entry.files)
    {
        if (!file.endsWith(".act"))
        {
            continue;
        }

        auto act = new ActResource(file, resourcePath);
        act.load(readResource(buildPath(resourcePath, file)));
        foreach (event; act.events)
        {
            // "atk" marca o golpe, não é um som
            const sound = "data/wav/" ~ decode(event);
            if (sound.endsWith(".wav") && !sounds.canFind(sound) && resourceExists(buildPath(resourcePath, sound)))
            {
                sounds ~= sound;
            }
        }
    }
    return sounds;
}

private string[] allFiles(string resourcePath, Kind kind, const ExportEntry entry)
{
    import std.algorithm.iteration : uniq;
    import std.algorithm.sorting : sort;
    import std.array : array;

    // Vários itens podem ter o mesmo ícone
    return (entry.files ~ (kind == Kind.npc || kind == Kind.monster ? soundsOf(resourcePath, entry) : null))
        .dup.sort.uniq.array;
}

/// Grava um GRF com tudo de um tipo e as tabelas do client. O arquivo só aparece em path depois de pronto.
/// afterFile roda depois de cada arquivo.
void writeGrf(string path, string resourcePath, Kind kind, const ExportEntry[uint] entries, void delegate() afterFile)
{
    import resource.grf : GrfWriter;
    import resource.str : encodeName;
    import resource.vfs : packResource, readPackedResource;
    import std.algorithm.sorting : sort;
    import std.array : array;
    import std.file : exists, remove, rename;
    import std.path : buildPath;

    const temporary = path ~ ".part";
    scope (failure)
    {
        if (exists(temporary))
        {
            remove(temporary);
        }
    }

    {
        auto grf = GrfWriter(temporary);
        bool[string] written;
        foreach (id; entries.keys.sort)
        {
            foreach (file; allFiles(resourcePath, kind, entries[id]))
            {
                // Vários IDs podem usar o mesmo arquivo
                if (file in written)
                {
                    continue;
                }
                written[file] = true;

                const name = encodeName(file);
                // Um nome danificado no GRF de origem não é alcançado pelo jogo
                if (name.length > 0)
                {
                    grf.add(name, readPackedResource(buildPath(resourcePath, file)));
                }
                afterFile();
            }
        }

        auto resManager = new ResourceManager(resourcePath);
        foreach (table; TableFiles[kind])
        {
            auto versions = resManager.get!LuaResource("datainfo/" ~ table).versions();
            if (versions.length > 0)
            {
                grf.add(encodeName("data/luafiles514/lua files/datainfo/" ~ table ~ ".lub"),
                        packResource(versions[0].buffer));
            }
        }
        grf.finish();
    }
    rename(temporary, path);
}

/// Grava um zip com os arquivos de um ID, as linhas das tabelas e as instruções
void writeZip(string path, string resourcePath, Kind kind, const ExportEntry entry, void delegate() afterFile)
{
    import resource.str : encodeName;
    import resource.vfs : packResource, readPackedResource;
    import std.algorithm.iteration : map;
    import std.array : join, replace;
    import std.path : buildPath;
    import std.string : representation;
    import zipwriter : ZipWriter;

    auto zip = ZipWriter(path);
    foreach (file; allFiles(resourcePath, kind, entry))
    {
        const name = encodeName(file);
        if (name.length > 0)
        {
            zip.add(westernName(name), readPackedResource(buildPath(resourcePath, file)));
        }
        afterFile();
    }
    foreach (line; entry.lines)
    {
        zip.add("lub/" ~ line.table ~ ".txt", packResource((line.text ~ "\r\n").representation));
    }
    if (entry.items.length > 0)
    {
        zip.add("lub/iteminfo.txt", packResource(entry.items.map!(item => item.source).join("\n")
                .representation.replace("\n".representation, "\r\n".representation)));
    }
    zip.add("LEIA-ME.txt", packResource(instructions(kind, entry).replace("\n", "\r\n").representation));
    zip.finish();
}

/// Grava um zip com o ícone, a collection, o sprite no chão e a entrada do iteminfo de um item.
/// Retorna false, sem gravar nada, se o client não tem nenhum dos arquivos.
bool writeItemZip(string path, string resourcePath, uint id, string resource, string source)
{
    import resource.str : encodeName;
    import resource.vfs : packResource, readPackedResource;
    import std.array : replace;
    import std.format : format;
    import std.path : buildPath;
    import std.string : representation;
    import zipwriter : ZipWriter;

    const files = itemFiles(resourcePath, resource);
    if (files.length == 0)
    {
        return false;
    }

    auto zip = ZipWriter(path);
    foreach (file; files)
    {
        const name = encodeName(file);
        if (name.length > 0)
        {
            zip.add(westernName(name), readPackedResource(buildPath(resourcePath, file)));
        }
    }
    if (source.length > 0)
    {
        zip.add("lub/iteminfo.txt", packResource((source ~ "\n").replace("\n", "\r\n").representation));
    }
    zip.add("LEIA-ME.txt", packResource(format(ItemUsage, id).replace("\n", "\r\n").representation));
    zip.finish();
    return true;
}

private enum ItemUsage = `ITEM %1$d

1. ARQUIVOS
Copie a pasta "data" deste zip para a pasta do seu client, ou coloque os arquivos dela na sua GRF,
mantendo os mesmos caminhos. Nomes com letras estranhas, como "¾ÆÀÌÅÛ", estão certos: não renomeie.
O zip traz o ícone, a collection e o sprite no chão. Se algum faltar, o client de origem também não tem.

2. ITEMINFO
Cole a entrada de lub/iteminfo.txt dentro da tabela tbl do iteminfo do seu client (pasta System).
A entrada está na codificação do client de origem: converta se a do seu for outra. Confira se o ID %1$d ainda não é usado.

3. EMULADOR
O item precisa existir no item_db com o ID %1$d.
`;

/// Como um Windows que não é coreano mostra o nome (¸ó½ºÅÍ). É assim que o jogo procura na pasta "data"
/// e que o GRF Editor grava os bytes certos.
private string westernName(const(ubyte)[] name)
{
    import std.array : replace;

    static immutable wchar[32] high = [
        0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D,
        0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A,
        0x0153, 0x9D, 0x017E, 0x0178
    ];

    string result;
    foreach (value; name)
    {
        result ~= value >= 0x80 && value < 0xA0 ? cast(dchar) high[value - 0x80] : cast(dchar) value;
    }
    return result.replace("\\", "/");
}

private enum WornUsage = `Itens que usam este visual: %2$s

O zip traz o ícone, a collection e o sprite no chão de cada item. Se algum faltar, o client de origem também não tem.
As entradas prontas estão em lub/iteminfo.txt. Cole-as dentro da tabela tbl do iteminfo do seu client (pasta System).
No emulador, o item precisa existir no item_db com View: %1$d.
Confira se os IDs dos itens ainda não são usados no seu client e no emulador.`;

private string instructions(Kind kind, const ExportEntry entry)
{
    import std.algorithm.iteration : map;
    import std.array : join;
    import std.conv : to;
    import std.format : format;

    static immutable string[Kind.max + 1] titles = ["NPC", "MONSTRO", "CHAPÉU", "CAPA"];
    static immutable string[Kind.max + 1] usage = [
        Kind.npc: `No emulador, use o ID como sprite do NPC (separe com TAB):
prontera,150,150,4	script	Teste	%1$d,{ end; }
O emulador também precisa aceitar esse ID. Se ele recusar, adicione o ID na lista de NPCs dele.`,
        Kind.monster: `No emulador, o monstro precisa existir no mob_db com o ID %1$d. Para testar: @monster %1$d
Para só trocar a aparência de outro monstro, use o mob_avail.`,
        Kind.hat: WornUsage,
        Kind.robe: WornUsage
    ];

    return format(`%3$s %1$d - %2$s

1. ARQUIVOS
Copie a pasta "data" deste zip para a pasta do seu client, ou coloque os arquivos dela na sua GRF,
mantendo os mesmos caminhos. Nomes com letras estranhas, como "¸ó½ºÅÍ", estão certos: não renomeie.

2. TABELAS
Os arquivos .lub ficam em: data\luafiles514\lua files\datainfo\
Cole a linha de cada .txt antes da última chave } da tabela indicada:

%4$s

Se o .lub abrir com símbolos em vez de texto, ele está compilado. Use uma versão em texto do mesmo arquivo.
Faça uma cópia dos arquivos antes de mudar e salve sem trocar a codificação (ANSI, não UTF-8).

3. ID
Confira se o ID %1$d e o nome %2$s ainda não existem na tabela %5$s do seu client.
Se já existem com o mesmo ID, não cole as linhas de novo: os arquivos do passo 1 bastam.
Se o ID já for de outro, use um ID livre no lugar do %1$d.

4. USO
`, entry.id, entry.constant, titles[kind], entry.lines.map!(line =>
            "lub/" ~ line.table ~ ".txt -> " ~ line.file ~ ".lub, tabela " ~ line.table).join("\n"), entry.lines[0].table) ~
        (kind == Kind.hat || kind == Kind.robe ? format(usage[kind], entry.id, entry.items.length > 0
                ? entry.items.map!(item => item.id.to!string).join(", ") : "nenhum no iteminfo")
            : format(usage[kind], entry.id)) ~ "\n";
}

unittest
{
    import std.algorithm.searching : canFind, find;

    auto L = new LuaState;
    L.openLibs();
    L.doString(`
        jobtbl = { JT_A = 117, JT_PORING = 1002, JT_NOVICE = 0, JT_NO_NAME = 118 }
        JTtbl = { JT_A = 117 }
        JobNameTable = { [0] = "novice", [117] = "sub\\A", [1002] = "PORING" }
        ShadowFactorTable = { [117] = 0.5 }
        ACCESSORY_IDs = { ACCESSORY_X = 5 }
        AccNameTable = { [5] = "_x" }
        SPRITE_ROBE_IDs = { ROBE_W = 1, ROBE_V = 2 }
        RobeNameTable = { "wing", "v" }
        RobeNameTable_Eng = { "wing_eng", "v" }
        RobeTopLayer = { 1 }`);
    const rows = readRows(L);
    assert(rows.length == 5); // Só os IDs que têm nome, sem as classes de jogador

    const npc = rows.find!(row => row.id == 117)[0];
    assert(npc.kind == Kind.npc && npc.names == ["sub\\A"]);
    assert(npc.lines == [
        TableLine("npcidentity", "jobtbl", "\tJT_A = 117,"),
        TableLine("jobname", "JobNameTable", "\t[jobtbl.JT_A] = \"sub\\\\A\","),
        TableLine("shadowtable", "ShadowFactorTable", "\t[JTtbl.JT_A] = 0.5,"),
        TableLine("jobidentity", "JTtbl", "\tJT_A = 117,")
    ]);
    assert(rows.find!(row => row.id == 1002)[0].kind == Kind.monster);
    assert(rows.find!(row => row.kind == Kind.hat)[0].lines[1].text == "\t[ACCESSORY_IDs.ACCESSORY_X] = \"_x\",");

    const wing = rows.find!(row => row.constant == "ROBE_W")[0];
    assert(wing.names == ["wing", "wing_eng"]);
    assert(wing.lines[$ - 1] == TableLine("spriterobename", "RobeTopLayer", "\tSPRITE_ROBE_IDs.ROBE_W,"));
    const v = rows.find!(row => row.constant == "ROBE_V")[0];
    assert(v.names == ["v"] && !v.lines.canFind!(line => line.table == "RobeTopLayer"));

    L.doString(`VariantOf = { [900001] = { 1002, "JT_OTHER" } } jobtbl = { VARIANT_900001 = 900001 }
        JobNameTable = { [900001] = "other" }`);
    const variant = readRows(L).find!(row => row.id == 900_001)[0];
    assert(variant.shownId == 1002 && variant.constant == "JT_OTHER" && variant.kind == Kind.monster);
    assert(variant.lines[0].text == "\tJT_OTHER = 1002," && variant.lines[1].text == "\t[jobtbl.JT_OTHER] = \"other\",");

    foreach (kind; [Kind.npc, Kind.monster, Kind.hat, Kind.robe])
    {
        const text = instructions(kind, ExportEntry(117, "JT_A", null, npc.lines.dup, [ViewItem(5001)]));
        assert(text.canFind("117 - JT_A") && !text.canFind("%"));
        assert(text.canFind("5001") == (kind == Kind.hat || kind == Kind.robe));
    }

    Kind kind;
    assert(kindOf(ViewItem(1, 5, "", "^000088Tipo:^000000 Visual\n^000088Equipa em:^000000 Topo e Meio"), kind) && kind == Kind.hat);
    // Windows-1252: Tipo: Equip. para Cabeça
    assert(kindOf(ViewItem(1, 5, "", "Tipo: Equip. para Cabe\xE7a"), kind) && kind == Kind.hat);
    assert(kindOf(ViewItem(5001, 5, "", "Tipo: Capa"), kind) && kind == Kind.robe);
    assert(kindOf(ViewItem(1, 5, "", "위치 : 걸칠것"), kind) && kind == Kind.robe);
    assert(kindOf(ViewItem(20_503, 13), kind) && kind == Kind.robe);
    assert(kindOf(ViewItem(5001, 1), kind) && kind == Kind.hat);
    assert(!kindOf(ViewItem(1201, 1, "", "Tipo: Adaga"), kind));

    import resource.str : encodeName;

    assert(westernName(encodeName("data/sprite/몬스터/a.act")) == "data/sprite/¸ó½ºÅÍ/a.act");
}
