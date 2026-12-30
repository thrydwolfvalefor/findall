--[[
potsearch.lua - findAll module: //find pots and //find stockup

  //find pots              Silent Oil and Prism Powder on the character you're on: total,
                           how many are in your inventory (the only place you can use them from)
                           and which other bags hold the rest.
  //find stockup           the AutoAttack stock-up list: Silent Oil, Prism Powder, Red Curry Bun
                           (36 each), Instant Reraise III and Instant Warp (1 each) - same counts,
                           plus how many short you are of each target (in your inventory).
  //findall pots / stockup     one line per character (from findAll's saved item lists) + totals
  //findall :Name pots / stockup  one specific character
  (also: //find pot, oils, powders;  //find stock, supplies, topoff)

  Counts come from findAll's own item lists (data/<Name>.lua); the character you're on is read
  live.
  pots colors:    red = none, yellow = under a stack (12), green = a stack or more.
  stockup colors: green = target met in your inventory, yellow = enough but some is in other bags
                  (move it to your inventory), red = short overall.
]]

local ps = {}

local LISTS = {
    pots = {
        title = 'pots',
        items = {
            { id = 4165, name = 'Silent Oil',   short = 'Oil' },
            { id = 4164, name = 'Prism Powder', short = 'Powder' },
        },
    },
    stockup = {
        title = 'stock-up',
        items = {   -- same list and targets as AutoAttack's aa buy stockup (nav.lua N.TOPOFF)
            { id = 4165, name = 'Silent Oil',          short = 'Oil',    min = 36 },
            { id = 4164, name = 'Prism Powder',        short = 'Powder', min = 36 },
            { id = 5759, name = 'Red Curry Bun',       short = 'Bun',    min = 36 },
            { id = 6697, name = 'Instant Reraise III', short = 'RR III', min = 1 },
            { id = 4181, name = 'Instant Warp',        short = 'Warp',   min = 1 },
        },
    },
}
local cmd_words = {
    pots = 'pots', pot = 'pots', oils = 'pots', powders = 'pots',
    stockup = 'stockup', stock = 'stockup', supplies = 'stockup', topoff = 'stockup',
}

local STACK = 12
local COLOR = { header = 207, info = 8, none = 167, low = 160, ok = 158, dim = 160, err = 167 }
local function c(col, s) return string.char(31, col) .. s end

local bag_label = { inventory = 'inv', wardrobe = 'wardrobe', safe = 'safe', safe2 = 'safe2', storage = 'storage',
    locker = 'locker', satchel = 'satchel', sack = 'sack', case = 'case', temporary = 'temp' }
local bag_rank = { inventory = 1, satchel = 2, sack = 3, case = 4, safe = 5, safe2 = 6, storage = 7, locker = 8 }

local function current_name()
    local info = windower.ffxi.get_info()
    local p = info.logged_in and windower.ffxi.get_player()
    return p and p.name
end

-- storages table (as in data/<Name>.lua) -> { [id] = { total = n, inv = n, bags = { {bag, n}, ... } } }
local function count(storages, items)
    local out = {}
    for _, it in ipairs(items) do
        local key = tostring(it.id)
        local r = { total = 0, inv = 0, bags = {} }
        for bag, list in pairs(storages) do
            if type(list) == 'table' and bag ~= 'key items' and not bag:match('^slip') then
                local n = tonumber(list[key] or list[it.id]) or 0
                if n > 0 then
                    r.total = r.total + n
                    if bag == 'inventory' then r.inv = n else r.bags[#r.bags + 1] = { bag = bag, n = n } end
                end
            end
        end
        table.sort(r.bags, function(a, b) return (bag_rank[a.bag] or 50) < (bag_rank[b.bag] or 50) end)
        out[it.id] = r
    end
    return out
end

local function col(it, r)
    if it.min then
        if r.inv >= it.min then return COLOR.ok end
        if r.total >= it.min then return COLOR.low end
        return COLOR.none
    end
    return r.total == 0 and COLOR.none or (r.total < STACK and COLOR.low or COLOR.ok)
end

local function need_text(it, r)
    if not it.min or r.inv >= it.min then return '' end
    local short = it.min - r.inv
    if r.total >= it.min then return c(COLOR.low, (' - move %d to inventory'):format(short)) end
    return c(COLOR.none, (' - need %d'):format(it.min - r.total)) ..
        (r.total > r.inv and c(COLOR.low, (', move %d to inventory'):format(r.total - r.inv)) or '')
end

local function item_text(it, r)
    local s = c(COLOR.info, it.name .. ' ') .. c(col(it, r), tostring(r.total))
    if it.min then s = s .. c(COLOR.dim, ' / ' .. it.min) end
    if r.total > 0 then
        local parts = { 'inv ' .. r.inv }
        for _, b in ipairs(r.bags) do parts[#parts + 1] = (bag_label[b.bag] or b.bag) .. ' ' .. b.n end
        s = s .. c(COLOR.dim, ' (' .. table.concat(parts, ', ') .. ')')
    end
    return s .. need_text(it, r)
end

local function short_text(it, r)
    local s = c(COLOR.info, it.short .. ' ') .. c(col(it, r), tostring(r.total))
    if r.total > r.inv then s = s .. c(COLOR.dim, ' (inv ' .. r.inv .. ')') end
    return s
end

local function load_storages(name)
    local ok, t = pcall(dofile, windower.addon_path .. 'data/' .. name .. '.lua')
    if ok and type(t) == 'table' then return t end
    return nil
end

local function characters(target)
    local me = current_name()
    local list = {}
    if me and (not target or target:lower() == me:lower()) then
        local live = type(get_local_storage) == 'function' and get_local_storage() or nil
        list[#list + 1] = { name = me, st = live or load_storages(me) }
    end
    if target and me and target:lower() == me:lower() then return list end
    local others = {}
    for _, f in ipairs(windower.get_dir(windower.addon_path .. 'data/') or {}) do
        local n = f:match('^(.+)%.lua$')
        if n and n ~= me and (not target or n:lower() == target:lower()) then others[#others + 1] = n end
    end
    table.sort(others)
    for _, n in ipairs(others) do
        local st = load_storages(n)
        if st then list[#list + 1] = { name = n, st = st } end
    end
    return list
end

-- Returns true if the command was //find pots / stockup (and handled it).
function ps.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local which = args[i] and cmd_words[args[i]:lower()]
    if not which then return false end
    -- "//find stock up"
    if args[i]:lower() == 'stock' and args[i + 1] and args[i + 1]:lower() ~= 'up' then return false end
    local L = LISTS[which]

    local chars = characters(target)
    local rows = {}
    for _, ch in ipairs(chars) do
        if ch.st then rows[#rows + 1] = { name = ch.name, counts = count(ch.st, L.items) } end
    end
    if #rows == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no item list for %s - log in on that character first.'):format(target or 'any character'))
        return true
    end

    if #rows == 1 then
        local r = rows[1]
        windower.add_to_chat(COLOR.header, ('findAll: %s - %s'):format(L.title, r.name))
        for _, it in ipairs(L.items) do windower.add_to_chat(COLOR.info, '  ' .. item_text(it, r.counts[it.id])) end
        return true
    end

    windower.add_to_chat(COLOR.header, ('findAll: %s - %d characters'):format(L.title, #rows))
    local totals = {}
    for _, r in ipairs(rows) do
        local parts = {}
        for _, it in ipairs(L.items) do
            local fn = which == 'pots' and item_text or short_text
            parts[#parts + 1] = fn(it, r.counts[it.id])
            totals[it.id] = (totals[it.id] or 0) + r.counts[it.id].total
        end
        windower.add_to_chat(COLOR.info, '  ' .. c(COLOR.header, r.name .. ': ') .. table.concat(parts, c(COLOR.info, ' | ')))
    end
    local tp = {}
    for _, it in ipairs(L.items) do tp[#tp + 1] = (which == 'pots' and it.name or it.short) .. ' ' .. totals[it.id] end
    windower.add_to_chat(COLOR.header, '  Total: ' .. table.concat(tp, ' | '))
    if which == 'stockup' then
        windower.add_to_chat(COLOR.dim, '  Targets: 36 Oil, 36 Powder, 36 Bun, 1 RR III, 1 Warp in inventory (aa buy stockup tops up).')
    end
    return true
end

return ps

--[[ Changelog (potsearch.lua)
  1.0 (findAll 2.2.0) - //find pots / //findall pots: Silent Oil + Prism Powder counts per character
                        (total, inventory, other bags), colored by stack size; //findall adds totals.
  1.1 (findAll 2.6.0) - //find stockup (also stock, supplies, topoff, "stock up"): AutoAttack's
                        stock-up list - Silent Oil, Prism Powder, Red Curry Bun (36 each), Instant
                        Reraise III and Instant Warp (1 each) with the target and how many to buy /
                        move to inventory. //findall stockup = one compact line per character + totals.
]]
