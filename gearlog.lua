--[[
gearlog.lua - findAll module: every piece of gear (weapons + armor) with its augments, saved per
character to findAll/gearlog/<Name>.lua in a form Claude (or GearSwap) can read directly.

  //find aug <words>        augmented gear whose name OR augments contain every word
                            e.g. //find aug store tp    //find aug toutatis    //find aug wsd
  //find aug                how many augmented pieces per slot + where the gear log is saved
  //findall aug <words>     same, every character with a saved gear log
  //findall :Name aug ...   one specific character
  Short names: wsd, stp, da, ta, qa, dt, pdt, mdt, mab, macc, acc, atk, racc, ratk, fc, th.
  Flags:
    -all     include gear with no augments too (e.g. //find aug -all kasuga)
    -gs      print each hit as a GearSwap line:  back={ name="Toutatis's Cape", augments={'DEX+20',...}}
             (the first one is also copied to the clipboard)
  //find gear save          write the gear log now (it is normally written by itself)

  When it's written: right after findAll's own item update (the one that writes data/<Name>.lua,
  once your inventory has finished loading after a zone / item changes settle), and only if
  something changed. It reads the same item data findAll already has - no extra packets.

  gearlog/<Name>.lua (one line per item, sorted by slot then name):
    name      item name as GearSwap wants it        log   long (log) name
    id        item id                               slot  GearSwap slot(s): main sub range ammo head
    bag       where it is (inventory, wardrobe3, safe2, slip 12, ...)        neck ear body hands ring
    eq        true = being worn right now                                     back waist legs feet
    lv / ilvl level and item level                  jobs  e.g. 'WAR/PLD/DRK' or 'All Jobs'
    augments  the augment lines, exactly as GearSwap / the game show them (missing = none)
    path, rank  Unity / Odyssey / JSE path and rank (where the item has them)
    desc      the item's examine text (base stats), lines joined with ' / '
  Items on storage slips are listed with bag = 'slip NN' (slips don't keep augments).

  Nothing else in findAll changes: data/<Name>.lua (item search, //findall, -export) keeps its
  format, and gearlog/ is a separate folder so it is never mistaken for a character's storage.
]]

local gl = {}

local res = require('resources')
-- findAll 2.7.0 (gearlog 1.1) MEMORY RELEASE: items and examine texts come from faitems.lua
-- (data/fa_items.dat + fa_desc.dat) instead of res.items / res.item_descriptions.
local ITEMS = require('faitems')
-- 2.7.1: Windower's extdata library looks up res.items[id].type for every augment it reads, which
-- loaded the whole 25 MB item list again a minute after the start (2.7.0 measured 22-28 MB).
-- It gets the small one: nothing in findAll asks res.items for anything else.
rawset(res, 'items', ITEMS)
local ext_ok, extdata = pcall(require, 'extdata')
if not ext_ok then extdata = nil end

local COLOR = { name=207, aug=158, none=160, header=207, info=8, err=167, dim=160 }
local MAX_LINES = 60
local cache_dir = windower.addon_path .. 'gearlog/'

local function c(col, s) return string.char(31, col) .. s end
local function norm(s) return (s:lower():gsub('[^%w%s%%%+%-]', ''):gsub('%s+', ' ')) end

-- bag id -> name used by findAll / get_items ('wardrobe2', 'safe2', ...)
local bag_key = {}
for id, b in pairs(res.bags) do bag_key[id] = (b.english or b.en):gsub(' ', ''):lower() end
local bag_order = { 'inventory', 'wardrobe', 'wardrobe2', 'wardrobe3', 'wardrobe4', 'wardrobe5', 'wardrobe6',
    'wardrobe7', 'wardrobe8', 'safe', 'safe2', 'storage', 'locker', 'satchel', 'sack', 'case', 'temporary' }

-- res slot id -> GearSwap slot name
local gs_slot = { [0]='main', [1]='sub', [2]='range', [3]='ammo', [4]='head', [5]='body', [6]='hands',
    [7]='legs', [8]='feet', [9]='neck', [10]='waist', [11]='ear', [12]='ear', [13]='ring', [14]='ring', [15]='back' }
local slot_rank = { main=1, sub=2, range=3, ammo=4, head=5, neck=6, ear=7, body=8, hands=9, ring=10, back=11, waist=12, legs=13, feet=14 }

local function id_list(v)
    local ids = {}
    if type(v) == 'number' then
        for i = 0, 31 do if math.floor(v / 2 ^ i) % 2 == 1 then ids[#ids + 1] = i end end
    elseif type(v) == 'table' then
        for k, x in pairs(v) do
            local n = type(k) == 'number' and k or x
            if type(n) == 'number' then ids[#ids + 1] = n end
        end
    end
    table.sort(ids)
    return ids
end

local function slot_text(item)
    local seen, out = {}, {}
    for _, sid in ipairs(id_list(item.slots)) do
        local s = gs_slot[sid]
        if s and not seen[s] then seen[s] = true; out[#out + 1] = s end
    end
    return table.concat(out, '/')
end

local function jobs_text(jobs)
    local ids = {}
    for _, j in ipairs(id_list(jobs)) do if j >= 1 and j <= 22 then ids[#ids + 1] = j end end
    if #ids == 0 then return nil end
    if #ids >= 22 then return 'All Jobs' end
    for i, j in ipairs(ids) do ids[i] = res.jobs[j] and res.jobs[j].ens or tostring(j) end
    return table.concat(ids, '/')
end

local function is_gear(item) return item and (item.category == 'Weapon' or item.category == 'Armor') end

local function desc_text(id)
    local t = ITEMS.desc(id)   -- 2.7.0: was res.item_descriptions
    if not t or t == '' then return nil end
    return (t:gsub('\r', ''):gsub('\n', ' / '))
end

local function decode_augs(entry)
    if not extdata or type(entry.extdata) ~= 'string' or #entry.extdata ~= 24 then return nil end
    local ok, d = pcall(extdata.decode, entry)
    if not ok or type(d) ~= 'table' then return nil end
    local augs = {}
    for _, a in ipairs(d.augments or {}) do
        if type(a) == 'string' and a ~= '' and a:lower() ~= 'none' then augs[#augs + 1] = a end
    end
    return augs, d
end

-----------------------------------------------------------------------
-- Build + save
-----------------------------------------------------------------------
local last_written = {}   -- name -> file text

local function build()
    local info = windower.ffxi.get_info()
    if not info.logged_in then return nil end
    local player = windower.ffxi.get_player()
    local items = windower.ffxi.get_items()
    if not player or not items then return nil end
    if not ITEMS.ready() then return nil end   -- 2.7.2: keep the log there is

    -- what is being worn: bag id + index
    local worn = {}
    if type(items.equipment) == 'table' then
        for k, v in pairs(items.equipment) do
            if type(k) == 'string' and not k:match('_bag$') and type(v) == 'number' and v > 0 then
                local b = items.equipment[k .. '_bag']
                if b then worn[b .. ':' .. v] = true end
            end
        end
    end

    local list = {}
    for _, bag in ipairs(bag_order) do
        local entries = items[bag]
        if type(entries) == 'table' then
            local bag_id
            for id, k in pairs(bag_key) do if k == bag then bag_id = id end end
            for idx, e in ipairs(entries) do
                if type(e) == 'table' and e.id and e.id ~= 0 then
                    local item = ITEMS[e.id]   -- 2.7.0: was res.items
                    if is_gear(item) then
                        local augs, d = decode_augs(e)
                        list[#list + 1] = {
                            name = item.en or item.english, log = item.enl or item.english_log, id = e.id,
                            slot = slot_text(item), bag = bag, eq = bag_id and worn[bag_id .. ':' .. (e.slot or idx)] or nil,
                            lv = item.level, ilvl = (item.item_level or 0) > 0 and item.item_level or nil,
                            jobs = jobs_text(item.jobs), augments = augs and #augs > 0 and augs or nil,
                            path = d and d.path or nil, rank = d and d.rank and d.augment_system == 4 and d.rank or nil,
                            desc = desc_text(e.id),
                        }
                    end
                end
            end
        end
    end
    -- storage slips (ids only)
    local ok, slips = pcall(require, 'slips')
    if ok and slips then
        local ok2, held = pcall(slips.get_player_items)
        if ok2 and type(held) == 'table' then
            for _, slip_id in ipairs(slips.storages) do
                local slip_name = ('slip %02d'):format(slips.get_slip_number_by_id(slip_id))
                for _, id in ipairs(held[slip_id] or {}) do
                    local item = ITEMS[id]   -- 2.7.0: was res.items
                    if is_gear(item) then
                        list[#list + 1] = { name = item.en or item.english, log = item.enl or item.english_log, id = id,
                            slot = slot_text(item), bag = slip_name, lv = item.level,
                            ilvl = (item.item_level or 0) > 0 and item.item_level or nil, jobs = jobs_text(item.jobs),
                            desc = desc_text(id) }
                    end
                end
            end
        end
    end

    table.sort(list, function(a, b)
        local ra = slot_rank[a.slot:match('^[^/]*')] or 99
        local rb = slot_rank[b.slot:match('^[^/]*')] or 99
        if ra ~= rb then return ra < rb end
        if a.name ~= b.name then return a.name < b.name end
        return a.bag < b.bag
    end)
    return player.name, list, items.gil
end

local function q(s) return ('%q'):format(s):gsub('\\\n', '\\n') end

local function serialize(name, list)
    local augmented = 0
    for _, it in ipairs(list) do if it.augments then augmented = augmented + 1 end end
    local out = {
        '-- findAll gear log: every weapon / armor piece ' .. name .. ' has, with augments.',
        '-- Fields: name (GearSwap name), log (long name), id, slot (GearSwap slot), bag, eq (worn now),',
        '--   lv, ilvl, jobs, augments (exact augment lines; missing = none), path / rank (Unity, Odyssey,',
        '--   JSE paths), desc (examine text / base stats). {name=..., augments={...}} works as a GearSwap item.',
        'return {',
        '  character = ' .. q(name) .. ',',
        '  saved = ' .. os.time() .. ',  -- ' .. os.date('!%Y-%m-%d %H:%M UTC'),
        '  findall = ' .. q(_addon.version) .. ',',
        ('  count = %d, augmented = %d,'):format(#list, augmented),
        '  items = {',
    }
    for _, it in ipairs(list) do
        local f = { 'name=' .. q(it.name) }
        if it.log and it.log ~= it.name then f[#f + 1] = 'log=' .. q(it.log) end
        f[#f + 1] = 'id=' .. it.id
        f[#f + 1] = 'slot=' .. q(it.slot)
        f[#f + 1] = 'bag=' .. q(it.bag)
        if it.eq then f[#f + 1] = 'eq=true' end
        if it.lv then f[#f + 1] = 'lv=' .. it.lv end
        if it.ilvl then f[#f + 1] = 'ilvl=' .. it.ilvl end
        if it.jobs then f[#f + 1] = 'jobs=' .. q(it.jobs) end
        if it.augments then
            local a = {}
            for i, s in ipairs(it.augments) do a[i] = q(s) end
            f[#f + 1] = 'augments={' .. table.concat(a, ',') .. '}'
        end
        if it.path then f[#f + 1] = 'path=' .. q(it.path) end
        if it.rank then f[#f + 1] = 'rank=' .. it.rank end
        if it.desc then f[#f + 1] = 'desc=' .. q(it.desc) end
        out[#out + 1] = '    { ' .. table.concat(f, ', ') .. ' },'
    end
    out[#out + 1] = '  },'
    out[#out + 1] = '}'
    return table.concat(out, '\n') .. '\n'
end

-- strip the 'saved' line so an unchanged inventory doesn't rewrite the file
local function body_of(text) return (text:gsub('\n  saved = [^\n]*', '')) end

local function write_file(path, text)
    local f = io.open(path, 'w')
    if not f then return false end
    f:write(text); f:close()
    return true
end

-- force = write even if nothing changed. Returns name, count, augmented (or nil).
function gl.save(force)
    local ok, name, list = pcall(build)
    if not ok or not name then return nil end
    local text = serialize(name, list)
    local body = body_of(text)
    if not force then
        if last_written[name] == nil then
            local f = io.open(cache_dir .. name .. '.lua', 'r')
            if f then last_written[name] = body_of(f:read('*a')); f:close() end
        end
        if last_written[name] == body then return name, #list end
    end
    if not windower.dir_exists(cache_dir) then windower.create_dir(cache_dir) end
    if write_file(cache_dir .. name .. '.lua', text) then last_written[name] = body end
    local augmented = 0
    for _, it in ipairs(list) do if it.augments then augmented = augmented + 1 end end
    return name, #list, augmented
end

-----------------------------------------------------------------------
-- Search
-----------------------------------------------------------------------
local function read_log(name)
    local path = cache_dir .. name .. '.lua'
    if not windower.file_exists(path) then return nil end
    local ok, t = pcall(dofile, path)
    if ok and type(t) == 'table' and type(t.items) == 'table' then return t end
    return nil
end

local function all_logs(target)
    local me = windower.ffxi.get_info().logged_in and windower.ffxi.get_player()
    me = me and me.name
    local files = windower.dir_exists(cache_dir) and windower.get_dir(cache_dir) or {}
    local names = {}
    for _, f in ipairs(files) do
        local n = f:match('^(.+)%.lua$')
        if n and (not target or n:lower() == target:lower()) then names[#names + 1] = n end
    end
    table.sort(names, function(a, b)
        if a == me then return true elseif b == me then return false end
        return a < b
    end)
    local out = {}
    for _, n in ipairs(names) do
        local t = read_log(n)
        if t then out[#out + 1] = { name = n, log = t } end
    end
    return out
end

local function gs_line(it)
    local slot = it.slot:match('^[^/]*')
    if slot == 'ear' then slot = 'ear1' elseif slot == 'ring' then slot = 'ring1' end
    if not it.augments then return ('%s="%s"'):format(slot, it.name) end
    local a = {}
    for i, s in ipairs(it.augments) do a[i] = "'" .. s:gsub("'", "\\'") .. "'" end
    return ('%s={ name="%s", augments={%s,}}'):format(slot, it.name, table.concat(a, ','))
end

local function age_text(t)
    if not t then return nil end
    local d = os.time() - t
    if d < 3600 then return nil end
    if d < 86400 then return ('%dh'):format(math.floor(d / 3600)) end
    return ('%dd'):format(math.floor(d / 86400))
end

local function summary(chars)
    for _, ch in ipairs(chars) do
        local per, order = {}, {}
        for _, it in ipairs(ch.log.items) do
            if it.augments then
                local s = it.slot:match('^[^/]*')
                if not per[s] then per[s] = 0; order[#order + 1] = s end
                per[s] = per[s] + 1
            end
        end
        local parts = {}
        for _, s in ipairs(order) do parts[#parts + 1] = s .. ' ' .. per[s] end
        local age = age_text(ch.log.saved)
        windower.add_to_chat(COLOR.header, ('findAll: %s - %d gear, %d augmented%s'):format(ch.name,
            ch.log.count or #ch.log.items, ch.log.augmented or 0, age and c(COLOR.dim, ' (saved ' .. age .. ' ago)') or ''))
        if #parts > 0 then windower.add_to_chat(COLOR.info, '  ' .. table.concat(parts, ', ')) end
    end
    windower.add_to_chat(COLOR.dim, '  Saved in Windower/addons/findAll/gearlog/<Name>.lua. //find aug <words> to search augments.')
end

-- short names: the term OR what it stands for must match
local alias = {
    wsd = 'weapon skill damage', stp = 'store tp', da = 'double attack', ta = 'triple attack',
    qa = 'quadruple attack', dt = 'damage taken', pdt = 'phys dmg taken', mdt = 'magic dmg taken',
    mab = 'mag atk bns', macc = 'mag acc', acc = 'accuracy', atk = 'attack', racc = 'rng acc',
    ratk = 'rng atk', fc = 'fast cast', crit = 'crit', regen = 'regen', refresh = 'refresh', th = 'treasure hunter',
}

local function run(terms, flags, chars)
    local hits = {}
    for _, ch in ipairs(chars) do
        for _, it in ipairs(ch.log.items) do
            if it.augments or flags.all then
                local hay = norm(it.name .. ' ' .. (it.log or '') .. ' ' .. table.concat(it.augments or {}, ' ') ..
                    ' ' .. (it.path and ('path ' .. it.path) or ''))
                local ok = true
                for _, t in ipairs(terms) do
                    if not hay:find(t, 1, true) and not (alias[t] and hay:find(alias[t], 1, true)) then ok = false; break end
                end
                if ok then hits[#hits + 1] = { ch = ch.name, it = it } end
            end
        end
    end
    if #hits == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no %sgear matches "%s".'):format(flags.all and '' or 'augmented ', table.concat(terms, ' ')))
        return
    end
    local multi = #chars > 1
    windower.add_to_chat(COLOR.header, ('findAll: %d %spiece%s'):format(#hits, flags.all and '' or 'augmented ', #hits == 1 and '' or 's'))
    for i, h in ipairs(hits) do
        if i > MAX_LINES then
            windower.add_to_chat(COLOR.dim, ('  ... %d more - add words to narrow it'):format(#hits - MAX_LINES))
            break
        end
        local it = h.it
        if flags.gs then
            windower.add_to_chat(COLOR.info, '  ' .. (multi and (h.ch .. ': ') or '') .. gs_line(it))
        else
            local where = (multi and (h.ch .. '/') or '') .. it.bag .. (it.eq and ', worn' or '')
            local augs = it.augments and c(COLOR.aug, table.concat(it.augments, ', ')) or c(COLOR.none, 'no augments')
            if it.rank then augs = augs .. c(COLOR.aug, ' R' .. it.rank) end
            windower.add_to_chat(COLOR.info, ('  %s %s  %s'):format(c(COLOR.name, it.name),
                c(COLOR.dim, '[' .. it.slot .. ', ' .. where .. ']'), augs))
        end
    end
    if flags.gs then
        windower.copy_to_clipboard(gs_line(hits[1].it))
        windower.add_to_chat(COLOR.header, 'findAll: first line copied to the clipboard.')
    end
end

-- Returns true if the command was handled here.
function gl.handle(...)
    local args = {...}
    local i, target, me_prefixed = 1, nil, false
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local first = args[i] and args[i]:lower()
    local second = args[i + 1] and args[i + 1]:lower()

    if first == 'gear' and (second == 'save' or second == 'write') then
        local name, n, a = gl.save(true)
        if name then
            windower.add_to_chat(COLOR.header, ('findAll: gear log saved for %s - %d gear, %d augmented (findAll/gearlog/%s.lua).'):format(name, n, a or 0, name))
        else
            windower.add_to_chat(COLOR.err, 'findAll: could not read your gear - log in first.')
        end
        return true
    end
    if first ~= 'aug' and first ~= 'augs' and first ~= 'augment' and first ~= 'augments' then return false end

    gl.save()   -- make sure the character you're on is current
    local chars = all_logs(target)
    if #chars == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no saved gear log for %s - log in on that character first.'):format(target or 'any character'))
        return true
    end
    local words, flags = {}, {}
    for j = i + 1, #args do
        local a = windower.from_shift_jis(args[j])
        local la = a:lower()
        if la == '-all' or la == '-full' then flags.all = true
        elseif la == '-gs' then flags.gs = true
        else words[#words + 1] = a end
    end
    local terms = {}
    for _, w in ipairs(words) do
        local n = norm(w)
        if n ~= '' then terms[#terms + 1] = n end
    end
    if #terms == 0 and not flags.all then summary(chars) else run(terms, flags, chars) end
    return true
end

return gl

--[[ Changelog (gearlog.lua)
  1.0 (findAll 2.1.0) - Gear log: every weapon / armor piece per character with augments (extdata
                        decode), path / rank, slot, bag, worn, lv / ilvl, jobs and examine text, saved to
                        findAll/gearlog/<Name>.lua after findAll's own item update (only when changed).
                        //find aug <words> (name or augment text), //findall aug, -all, -gs,
                        //find aug (summary), //find gear save.
]]
