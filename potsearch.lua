--[[
potsearch.lua - findAll module: //find pots

  //find pots              Silent Oil and Prism Powder on the character you're on: total,
                           how many are in your inventory (the only place you can use them from)
                           and which other bags hold the rest.
  //findall pots           same, one line per character (from findAll's saved item lists) + totals
  //findall :Name pots     one specific character
  (also: //find pot, //find oils, //find powders)

  Counts come from findAll's own item lists (data/<Name>.lua); the character you're on is read
  live. Colors: red = none, yellow = under a stack (12), green = a stack or more.
]]

local ps = {}

local POTS = {
    { id = 4165, name = 'Silent Oil' },
    { id = 4164, name = 'Prism Powder' },
}
local STACK = 12
local COLOR = { header = 207, info = 8, none = 167, low = 160, ok = 158, dim = 160, err = 167 }
local function c(col, s) return string.char(31, col) .. s end

local cmd_words = { pots = true, pot = true, oils = true, powders = true }

local bag_label = { inventory = 'inv', wardrobe = 'wardrobe', safe = 'safe', safe2 = 'safe2', storage = 'storage',
    locker = 'locker', satchel = 'satchel', sack = 'sack', case = 'case', temporary = 'temp' }
local bag_rank = { inventory = 1, satchel = 2, sack = 3, case = 4, safe = 5, safe2 = 6, storage = 7, locker = 8 }

local function current_name()
    local info = windower.ffxi.get_info()
    local p = info.logged_in and windower.ffxi.get_player()
    return p and p.name
end

-- storages table (as in data/<Name>.lua) -> { [id] = { total = n, inv = n, bags = { {bag, n}, ... } } }
local function count(storages)
    local out = {}
    for _, pot in ipairs(POTS) do
        local key = tostring(pot.id)
        local r = { total = 0, inv = 0, bags = {} }
        for bag, items in pairs(storages) do
            if type(items) == 'table' and bag ~= 'key items' and not bag:match('^slip') then
                local n = tonumber(items[key] or items[pot.id]) or 0
                if n > 0 then
                    r.total = r.total + n
                    if bag == 'inventory' then r.inv = n else r.bags[#r.bags + 1] = { bag = bag, n = n } end
                end
            end
        end
        table.sort(r.bags, function(a, b) return (bag_rank[a.bag] or 50) < (bag_rank[b.bag] or 50) end)
        out[pot.id] = r
    end
    return out
end

local function col(n) return n == 0 and COLOR.none or (n < STACK and COLOR.low or COLOR.ok) end

local function pot_text(pot, r)
    local s = c(COLOR.info, pot.name .. ' ') .. c(col(r.total), tostring(r.total))
    if r.total > 0 then
        local parts = { 'inv ' .. r.inv }
        for _, b in ipairs(r.bags) do parts[#parts + 1] = (bag_label[b.bag] or b.bag) .. ' ' .. b.n end
        s = s .. c(COLOR.dim, ' (' .. table.concat(parts, ', ') .. ')')
    end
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

-- Returns true if the command was //find pots (and handled it).
function ps.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    if not args[i] or not cmd_words[args[i]:lower()] then return false end

    local chars = characters(target)
    local rows = {}
    for _, ch in ipairs(chars) do
        if ch.st then rows[#rows + 1] = { name = ch.name, counts = count(ch.st) } end
    end
    if #rows == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no item list for %s - log in on that character first.'):format(target or 'any character'))
        return true
    end

    if #rows == 1 then
        local r = rows[1]
        windower.add_to_chat(COLOR.header, 'findAll: pots - ' .. r.name)
        for _, pot in ipairs(POTS) do windower.add_to_chat(COLOR.info, '  ' .. pot_text(pot, r.counts[pot.id])) end
        return true
    end

    windower.add_to_chat(COLOR.header, ('findAll: pots - %d characters'):format(#rows))
    local totals = {}
    for _, r in ipairs(rows) do
        local parts = {}
        for _, pot in ipairs(POTS) do
            parts[#parts + 1] = pot_text(pot, r.counts[pot.id])
            totals[pot.id] = (totals[pot.id] or 0) + r.counts[pot.id].total
        end
        windower.add_to_chat(COLOR.info, '  ' .. c(COLOR.header, r.name .. ': ') .. table.concat(parts, c(COLOR.info, ' | ')))
    end
    local tp = {}
    for _, pot in ipairs(POTS) do tp[#tp + 1] = pot.name .. ' ' .. totals[pot.id] end
    windower.add_to_chat(COLOR.header, '  Total: ' .. table.concat(tp, ' | '))
    return true
end

return ps

--[[ Changelog (potsearch.lua)
  1.0 (findAll 2.2.0) - //find pots / //findall pots: Silent Oil + Prism Powder counts per character
                        (total, inventory, other bags), colored by stack size; //findall adds totals.
]]
