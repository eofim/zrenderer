-- Builds the JSON files from the tables of the client. Every file is an object with the id as key.

-- Text whose encoding is not guessed because it is always the name of a texture or sprite
local function resource(name)
    if name ~= nil and name ~= "" then
        return { __resource = name }
    end
end

local function encode(value, out)
    local kind = type(value)
    if kind == "string" then
        out[#out + 1] = __zr_JsonString(value)
    elseif kind == "number" and value == value and math.abs(value) ~= math.huge then
        out[#out + 1] = string.format("%.14g", value)
    elseif kind == "boolean" then
        out[#out + 1] = tostring(value)
    elseif kind ~= "table" then
        out[#out + 1] = "null"
    elseif value.__resource then
        out[#out + 1] = __zr_JsonResource(value.__resource)
    else
        local keys = {}
        for key, entry in pairs(value) do
            if type(entry) ~= "function" then
                keys[#keys + 1] = key
            end
        end
        if #keys == #value then
            out[#out + 1] = "["
            for i, entry in ipairs(value) do
                if i > 1 then out[#out + 1] = "," end
                encode(entry, out)
            end
            out[#out + 1] = "]"
            return
        end
        table.sort(keys, function(a, b)
            if type(a) == type(b) then return a < b end
            return type(a) == "number"
        end)
        out[#out + 1] = "{"
        for i, key in ipairs(keys) do
            if i > 1 then out[#out + 1] = "," end
            out[#out + 1] = __zr_JsonString(tostring(key))
            out[#out + 1] = ":"
            encode(value[key], out)
        end
        out[#out + 1] = "}"
    end
end

local function nameById(constants)
    local names = {}
    for name, id in pairs(constants or {}) do
        -- Ids can have more than one name, the choice must not change between two exports
        if names[id] == nil or name < names[id] then
            names[id] = name
        end
    end
    return names
end

-- { {id, level}, ... }, the level is optional
local function requirements(list)
    local result = {}
    for _, entry in ipairs(list or {}) do
        result[#result + 1] = { id = entry[1], level = entry[2] or 1 }
    end
    return result
end

local datasets = {}
local skillTabs = {}

-- Called by the skill tree
JobSkillTab = {
    ChangeSkillTabName = function(job, ...)
        skillTabs[job] = { ... }
    end
}

function datasets.skills()
    local result = {}
    for id, skill in pairs(SKILL_INFO_LIST or {}) do
        local delay = (SKILL_DELAY_LIST or {})[id] or {}
        local byJob
        for job, list in pairs(skill.NeedSkillList or {}) do
            byJob = byJob or {}
            byJob[tostring(job)] = requirements(list)
        end
        result[id] = {
            aegisName = skill[1],
            name = skill.SkillName,
            maxLevel = skill.MaxLv,
            type = skill.Type,
            passive = skill.IsPassive,
            spCost = skill.SpAmount,
            apCost = skill.ApAmount,
            range = skill.AttackRange,
            area = skill.SkillScale,
            requires = requirements(skill._NeedSkillList),
            requiresByJob = byJob,
            -- Milliseconds per level
            fixedCast = delay.SkillCastFixedDelay,
            variableCast = delay.SkillCastStatDelay,
            globalDelay = delay.SkillGlobalPostDelay,
            cooldown = delay.SkillSinglePostDelay,
            description = (SKILL_DESCRIPT or {})[id]
        }
    end
    return result
end

function datasets.jobs()
    local result = {}
    local names = nameById(JOBID)
    for id, name in pairs(PCJobNameTable or {}) do
        local skills
        for position, skill in pairs((SKILL_TREEVIEW_FOR_JOB or {})[id] or {}) do
            skills = skills or {}
            skills[#skills + 1] = { position = position, id = skill }
        end
        if skills then
            table.sort(skills, function(a, b) return a.position < b.position end)
        end
        result[id] = {
            aegisName = names[id],
            name = name,
            parent = (JOB_INHERIT_LIST or {})[id],
            skillTabs = skillTabs[id],
            skills = skills
        }
    end
    return result
end

function datasets.statuses()
    local result = {}
    local names = nameById(EFST_IDs)
    local icons = {}
    for _, list in pairs(StateIconImgList or {}) do
        for id, icon in pairs(list) do
            if icons[id] == nil or icon < icons[id] then
                icons[id] = icon
            end
        end
    end
    for id, status in pairs(StateIconList or {}) do
        local lines = {}
        for _, line in ipairs(status.descript or {}) do
            local color = line[2]
            lines[#lines + 1] = {
                text = line[1],
                color = type(color) == "table" and string.format("#%02x%02x%02x", color[1], color[2], color[3]) or nil
            }
        end
        result[id] = {
            aegisName = names[id],
            icon = resource(icons[id]),
            hasTimeLimit = status.haveTimeLimit == 1,
            description = lines
        }
    end
    return result
end

datasets["random-options"] = function()
    local result = {}
    local names = {}
    for name, entry in pairs(EnumVAR or {}) do
        names[entry[1]] = name
    end
    for id, text in pairs(NameTable_VAR or {}) do
        if names[id] ~= "EnumVAR_LAST" then
            result[id] = { aegisName = names[id], text = text }
        end
    end
    return result
end

function datasets.titles()
    local result = {}
    for id, title in pairs(title_tbl or {}) do
        result[id] = type(title) == "table" and title[1] or title
    end
    return result
end

function datasets.enchants() return Table end
function datasets.reforms() return ReformInfo end
function datasets.packages() return tbl end
function datasets.achievements() return achievement_tbl end
function datasets.quests() return QuestInfoList end
function datasets.maps() return mapTbl end
datasets["lapine-mix"] = function() return (tblLapineDdukddakBox or {}).sources end
datasets["lapine-upgrade"] = function() return (tblLapineUpgradeBox or {}).targets end
datasets["item-names"] = function() return ItemDBNameTbl end

local items = {}

function datasets.items() return items end

function AddItem(id, _, unidentifiedResource, name, identifiedResource, slots, view)
    if identifiedResource == nil or identifiedResource == "" then
        identifiedResource = unidentifiedResource
    end
    items[id] = { name = name, resource = resource(identifiedResource), slots = slots, view = view, description = {} }
    return true, "good"
end

function AddItemIdentifiedDesc(id, line)
    local description = items[id].description
    -- The client adds an empty line in front and a link to the website at the end
    if (#description > 0 or line ~= "") and not (line:find("^<URL>") and line:find("[#" .. id .. "]", 1, true)) then
        description[#description + 1] = line
    end
    return true, "good"
end

function AddItemEffectInfo(id, effect)
    items[id].effect = effect
    return true, "good"
end

function AddItemIsCostume(id, costume)
    items[id].costume = costume
    return true, "good"
end

-- Functions and limits of the client used while the enchants are built. It only validates with them.
MAX_SLOT_NUM, MAX_REFINE_LEVEL, MAX_GRADE_LEVEL, MAX_MATERIAL_NUM = math.huge, math.huge, math.huge, math.huge
MessageBox = print
C_GetSlotCount = function() return 0 end

function __zr_Export(name)
    -- An object, even if the ids happen to be 1..n
    local out, count = { "{" }, 0
    local data = datasets[name]() or {}
    local keys = {}
    for key in pairs(data) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == "number"
    end)
    for _, key in ipairs(keys) do
        out[#out + 1] = (count > 0 and ",\n" or "\n") .. __zr_JsonString(tostring(key)) .. ":"
        encode(data[key], out)
        count = count + 1
    end
    out[#out + 1] = "\n}\n"
    return { table.concat(out), tostring(count) }
end
