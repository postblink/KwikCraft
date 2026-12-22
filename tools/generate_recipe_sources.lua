-- Generate a compact, deterministic reference catalog from What's Training? 11.4.8.
-- Run: lua5.1 tools/generate_recipe_sources.lua /path/to/WhatsTraining > RecipeSources.lua
local root = assert(arg[1], 'usage: lua5.1 tools/generate_recipe_sources.lua /path/to/WhatsTraining')
local env = { L = setmetatable({}, { __index = function(_, key) return key end }) }
local profs = { 'FirstAid','Mining','Cooking','Skinning','Herbalism','Blacksmithing',
    'Fishing','Alchemy','Leatherworking','Tailoring','Enchanting','Engineering' }
local names = { [129]='First Aid',[186]='Mining',[185]='Cooking',[393]='Skinning',[182]='Herbalism',
    [164]='Blacksmithing',[356]='Fishing',[171]='Alchemy',[165]='Leatherworking',
    [197]='Tailoring',[333]='Enchanting',[202]='Engineering' }
for _, name in ipairs(profs) do
    local f = assert(loadfile(root .. '/Crafting/Recipes/Camelot/' .. name .. '.lua'))
    setfenv(f, {}); f('WhatsTraining', env)
end
local keys = {}; for id in pairs(env.Recipes) do keys[#keys+1] = id end; table.sort(keys)
print('-- Generated from What\'s Training? 11.4.8 Camelot recipe data. See LICENSE-WhatsTraining.txt.')
print('-- Reference catalog, not proof of live availability, full eligibility, or tradability.')
print('local _, addon = ...')
print('addon.recipeSourceCatalog = {')
for _, id in ipairs(keys) do
    print('    [' .. string.format('%q', assert(names[id])) .. '] = {')
    local records = env.Recipes[id]
    table.sort(records, function(a,b) return a.spell < b.spell end)
    for _, r in ipairs(records) do
        if type(r.spell) == 'number' and type(r.skill) == 'number' and not r.rank then
            local fields = { 'spell=' .. r.spell, 'skill=' .. r.skill }
            if type(r.creates) == 'number' then fields[#fields+1] = 'creates=' .. r.creates end
            if type(r.teach) == 'number' then fields[#fields+1] = 'teach=' .. r.teach end
            if type(r.source) == 'table' then
                local src = {}; for _, v in ipairs(r.source) do src[#src+1] = string.format('%q',v) end
                fields[#fields+1] = 'source={' .. table.concat(src,',') .. '}'
            end
            if r.bound ~= nil then fields[#fields+1] = 'bound=' .. tostring(r.bound) end
            print('        {' .. table.concat(fields,',') .. '},')
        end
    end
    print('    },')
end
print('}')
