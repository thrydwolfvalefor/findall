--[[
titlesearch.lua - title lookup for findAll

  //find title <words>        titles whose name contains every word, e.g. //find title abyssea
  //find title                summary: current title, owned count, which title NPCs you've visited
  //findall title <words>     same, for every character with a saved title log
  //findall :Name title ...   one specific (other) character

  By default only titles you own (or are wearing) are listed; the rest are counted at the end.
  Status words pick what is listed:  owned   missing (notowned)   current   unknown   all
  Flags:
    -full / -all   list every title NPC that sells the title back (default: first one + "+N")
    -wiki          copy the BG-Wiki link of the first result to the clipboard

  Each line: Title name, status, #id, and where to change to it (NPC (zone) cost).
    Owned / Missing  - known from a title-changer NPC menu you have opened on that character
    Current          - the title you are wearing (read from the 0x061 char stats packet)
    ?                - not known yet: talk to that NPC once, or the title isn't sold by any NPC

  Owned titles come from the title-changer NPC menus: when you talk to one, the server sends
  one bitmask per price page saying which titles you do NOT have. Open each NPC's menu once
  per character (you can cancel straight away) and it is saved to findAll/titlelog/<Name>.lua.
  NPC page / slot order comes from LandSandBoat (scripts/zones/*/npcs title changers).
]]

local ts = {}

local names = require('resources').titles

local data_ok, npcs = pcall(dofile, windower.addon_path .. 'titledata.lua')
if not data_ok or type(npcs) ~= 'table' then
    npcs = {}
    windower.add_to_chat(167, 'findAll: titledata.lua failed to load - title ownership disabled.')
end

-- title id -> list of {npc, zone, cost, zid, ev, page, slot}
local where = {}
local npc_list = {}
for zid, evs in pairs(npcs) do
    for ev, n in pairs(evs) do
        npc_list[#npc_list + 1] = { zid = zid, ev = ev, npc = n.npc, zone = n.zone }
        for page, g in ipairs(n.groups) do
            for slot, tid in ipairs(g.t) do
                where[tid] = where[tid] or {}
                table.insert(where[tid], { npc = n.npc, zone = n.zone, cost = g.cost, zid = zid, ev = ev, page = page, slot = slot })
            end
        end
    end
end
table.sort(npc_list, function(a, b) return a.zone < b.zone end)
for _, l in pairs(where) do table.sort(l, function(a, b) return a.cost < b.cost end) end

local COLOR = { owned=158, current=158, missing=207, unknown=160, header=207, info=8, err=167 }
local MAX_LINES = 50
local cache_dir = windower.addon_path .. 'titlelog/'

local function c(col, s) return string.char(31, col) .. s end
local function u16(d, pos) local a, b = d:byte(pos, pos + 1); return a + b * 256 end
local function u32(d, pos) local a, b, cc, e = d:byte(pos, pos + 3); return a + b * 256 + cc * 65536 + e * 16777216 end
local function norm(s) return (s:lower():gsub("[^%w%s]", ''):gsub('%s+', ' ')) end

-----------------------------------------------------------------------
-- State: { cur = title id, menus = { ['zid:ev'] = {m1..m6} } }
-----------------------------------------------------------------------
local state, char_name
local save_pending = false

local function new_state() return { v = 1, cur = nil, menus = {} } end

local function serialize(st)
    local out = { 'return {', '  v = 1,', ('  cur = %s,'):format(st.cur and tostring(st.cur) or 'nil'), '  menus = {' }
    local keys = {}
    for k in pairs(st.menus) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local m = st.menus[k]
        local vals = {}
        for i = 1, 6 do vals[i] = tostring(m[i] or 0) end
        out[#out + 1] = ('    [%q] = {%s},'):format(k, table.concat(vals, ','))
    end
    out[#out + 1] = '  },'
    out[#out + 1] = '}'
    return table.concat(out, '\n')
end

local function save_cache()
    save_pending = false
    if not char_name or not state then return end
    if not windower.dir_exists(cache_dir) then windower.create_dir(cache_dir) end
    local f = io.open(cache_dir .. char_name .. '.lua', 'w')
    if f then f:write(serialize(state)); f:close() end
end

local function read_cache(name)
    local path = cache_dir .. name .. '.lua'
    if not windower.file_exists(path) then return nil end
    local ok, st = pcall(dofile, path)
    if ok and type(st) == 'table' then st.menus = st.menus or {}; return st end
    return nil
end

local function refresh_char()
    local info = windower.ffxi.get_info()
    local player = info.logged_in and windower.ffxi.get_player()
    local name = player and player.name
    if name and name ~= char_name then
        char_name = name
        state = read_cache(name) or new_state()
    end
    if state and player and not state.cur and type(player.title) == 'number' and player.title > 0 then
        state.cur = player.title
    end
end

local function schedule_save()
    if save_pending then return end
    save_pending = true
    coroutine.schedule(function()
        if not char_name then refresh_char() end
        save_cache()
    end, 3)
end

local function all_states()
    local list = {}
    if char_name then list[1] = { name = char_name, st = state, me = true } end
    local files = windower.dir_exists(cache_dir) and windower.get_dir(cache_dir) or {}
    local others = {}
    for _, f in ipairs(files) do
        local n = f:match('^(.+)%.lua$')
        if n and n ~= char_name then others[#others + 1] = n end
    end
    table.sort(others)
    for _, n in ipairs(others) do
        local st = read_cache(n)
        if st then list[#list + 1] = { name = n, st = st } end
    end
    return list
end

-----------------------------------------------------------------------
-- Packet capture
-----------------------------------------------------------------------
windower.register_event('incoming chunk', function(id, original)
    if id == 0x061 then
        if not state then refresh_char() end
        if not state then return end
        local t = u16(original, 0x45)
        if t ~= state.cur then
            state.cur = t
            schedule_save()
        end
    elseif id == 0x034 then
        local zid, ev = u16(original, 0x2B), u16(original, 0x2D)
        if not (npcs[zid] and npcs[zid][ev]) then return end
        if not state then refresh_char() end
        if not state then return end
        local m = {}
        for k = 0, 5 do m[k + 1] = u32(original, 0x09 + 4 * k) end
        state.menus[zid .. ':' .. ev] = m
        schedule_save()
        local n = npcs[zid][ev]
        windower.add_to_chat(COLOR.info, ('findAll: title list from %s saved for %s.'):format(n.npc, char_name or '?'))
    end
end)

windower.register_event('login', function() coroutine.schedule(refresh_char, 2) end)
windower.register_event('logout', function()
    if save_pending then save_cache() end
    char_name = nil; state = nil
end)
refresh_char()

-----------------------------------------------------------------------
-- Status
-----------------------------------------------------------------------
-- 'current' | 'owned' | 'missing' | 'unknown'
local function status_of(st, tid)
    if st.cur == tid then return 'current' end
    for _, w in ipairs(where[tid] or {}) do
        local m = st.menus[w.zid .. ':' .. w.ev]
        if m then
            local mask = m[w.page] or 0
            local notowned = math.floor(mask / 2 ^ w.slot) % 2 == 1
            return notowned and 'missing' or 'owned'
        end
    end
    return 'unknown'
end

local LABEL = { current = 'Current', owned = 'Owned', missing = 'Missing', unknown = '?' }

local function where_text(tid, full)
    local l = where[tid]
    if not l then return c(COLOR.unknown, 'no title NPC') end
    if full then
        local parts = {}
        for _, w in ipairs(l) do parts[#parts + 1] = ('%s (%s) %dg'):format(w.npc, w.zone, w.cost) end
        return c(COLOR.info, table.concat(parts, '; '))
    end
    local w = l[1]
    local s = ('%s (%s) %dg'):format(w.npc, w.zone, w.cost)
    if #l > 1 then s = s .. (' +%d'):format(#l - 1) end
    return c(COLOR.info, s)
end

local function wiki_url(name)
    return 'https://www.bg-wiki.com/ffxi/' .. name:gsub(' ', '_'):gsub("'", '%%27')
end

-----------------------------------------------------------------------
-- Commands
-----------------------------------------------------------------------
local status_words = {
    owned = 'owned', have = 'owned', got = 'owned',
    missing = 'missing', notowned = 'missing', need = 'missing',
    current = 'current', unknown = 'unknown',
    all = 'all', any = 'all', every = 'all',
}

local function summary(chars)
    for _, ch in ipairs(chars) do
        local st = ch.st
        local owned, missing = 0, 0
        for tid in pairs(where) do
            local s = status_of(st, tid)
            if s == 'owned' or s == 'current' then owned = owned + 1 elseif s == 'missing' then missing = missing + 1 end
        end
        local cur = st.cur and names[st.cur] and names[st.cur].en or 'unknown'
        windower.add_to_chat(COLOR.header, ('%s: wearing %s%s - %d owned / %d missing (of the titles in NPC menus you have opened)'):format(
            ch.name, c(COLOR.owned, cur), c(COLOR.header, ''), owned, missing))
        local todo = {}
        for _, n in ipairs(npc_list) do
            if not st.menus[n.zid .. ':' .. n.ev] then todo[#todo + 1] = ('%s (%s)'):format(n.npc, n.zone) end
        end
        if #todo > 0 then
            windower.add_to_chat(COLOR.unknown, ('  not visited yet (%d): %s'):format(#todo, table.concat(todo, ', ')))
        end
    end
end

local function run(words, flags, chars)
    local want, terms = nil, {}
    for _, w in ipairs(words) do
        local lw = w:lower()
        if status_words[lw] then want = status_words[lw]
        else
            local n = norm(w)
            if n ~= '' then terms[#terms + 1] = n end
        end
    end
    if #terms == 0 and not want then summary(chars); return end
    local default_owned = (want == nil)
    if want == 'all' then want = nil end
    local hidden_missing, hidden_unknown = 0, 0

    local multi = #chars > 1
    local hits = {}
    for tid = 1, 4095 do
        local r = names[tid]
        if r and r.en and r.en ~= '' then
            local nm = norm(r.en)
            local ok = true
            for _, t in ipairs(terms) do
                if not nm:find(t, 1, true) then ok = false; break end
            end
            if ok then
                local per, any = {}, false
                for _, ch in ipairs(chars) do
                    local s = status_of(ch.st, tid)
                    per[#per + 1] = { ch = ch, s = s }
                    if default_owned then
                        if s == 'owned' or s == 'current' then any = true end
                    elseif not want or s == want or (want == 'owned' and s == 'current') then any = true end
                end
                if any then
                    hits[#hits + 1] = { id = tid, name = r.en, per = per }
                elseif default_owned then
                    local all_missing = true
                    for _, p in ipairs(per) do if p.s ~= 'missing' then all_missing = false end end
                    if all_missing then hidden_missing = hidden_missing + 1 else hidden_unknown = hidden_unknown + 1 end
                end
            end
        end
    end
    table.sort(hits, function(a, b) return a.name < b.name end)

    local function hidden_note()
        if not default_owned or hidden_missing + hidden_unknown == 0 then return end
        local parts = {}
        if hidden_missing > 0 then parts[#parts + 1] = hidden_missing .. ' not owned (add: missing)' end
        if hidden_unknown > 0 then parts[#parts + 1] = hidden_unknown .. ' not known yet (add: unknown)' end
        windower.add_to_chat(COLOR.unknown, '  Also matching: ' .. table.concat(parts, ', ') .. ' - or add "all" to list every match.')
        local none_seen = true
        for _, ch in ipairs(chars) do if next(ch.st.menus or {}) then none_seen = false end end
        if hidden_unknown > 0 and none_seen then
            windower.add_to_chat(COLOR.unknown, '  findAll learns which titles you have from the title-changer NPC menus: talk to one once per')
            windower.add_to_chat(COLOR.unknown, '  character (e.g. Tuh Almobankha, Lower Jeuno) - you can cancel right away. //find title = NPCs not visited.')
        end
    end
    if #hits == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no %stitles match "%s".'):format(default_owned and 'owned ' or '', table.concat(words, ' ')))
        hidden_note()
        return
    end
    windower.add_to_chat(COLOR.header, ('findAll: %d title%s'):format(#hits, #hits == 1 and '' or 's'))
    for i, h in ipairs(hits) do
        if i > MAX_LINES then
            windower.add_to_chat(COLOR.unknown, ('  ... %d more - add words to narrow it'):format(#hits - MAX_LINES))
            break
        end
        local status
        if not multi then
            local s = h.per[1].s
            status = c(COLOR[s], LABEL[s])
        else
            local groups = { owned = {}, missing = {}, unknown = {} }
            for _, p in ipairs(h.per) do
                local key = p.s == 'current' and 'owned' or p.s
                local nm = p.ch.name .. (p.s == 'current' and '*' or '')
                table.insert(groups[key], nm)
            end
            local parts = {}
            if #groups.owned > 0 then parts[#parts + 1] = c(COLOR.owned, 'Owned: ' .. table.concat(groups.owned, ', ')) end
            if #groups.missing > 0 then parts[#parts + 1] = c(COLOR.missing, 'Missing: ' .. table.concat(groups.missing, ', ')) end
            if #groups.unknown > 0 then parts[#parts + 1] = c(COLOR.unknown, '?: ' .. table.concat(groups.unknown, ', ')) end
            status = table.concat(parts, c(COLOR.info, ' | '))
        end
        windower.add_to_chat(COLOR.info, ('  %s  %s %s  %s'):format(
            c(COLOR.header, h.name), status, c(COLOR.unknown, '#' .. h.id), where_text(h.id, flags.full)))
    end
    if multi then windower.add_to_chat(COLOR.unknown, '  * = current title') end
    hidden_note()
    if flags.wiki then
        local url = wiki_url(hits[1].name)
        windower.copy_to_clipboard(url)
        windower.add_to_chat(COLOR.header, 'findAll: copied to clipboard - ' .. url)
    end
end

local function pick_chars(target)
    if not target then return all_states() end
    if char_name and target:lower() == char_name:lower() then
        return { { name = char_name, st = state, me = true } }
    end
    for _, ch in ipairs(all_states()) do
        if ch.name:lower() == target:lower() then return { ch } end
    end
    return nil
end

-- Returns true if the command was a title search (and handled it).
function ts.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local first = args[i] and args[i]:lower()
    if first ~= 'title' and first ~= 'titles' then return false end
    refresh_char()
    local chars = pick_chars(target)
    if not chars or #chars == 0 then
        windower.add_to_chat(COLOR.err, ('findAll: no saved title log for %s - log in on that character first.'):format(target or 'any character'))
        return true
    end
    local words, flags = {}, {}
    for j = i + 1, #args do
        local a = windower.from_shift_jis(args[j])
        local la = a:lower()
        if la == '-full' or la == '-all' or la == '--full' then flags.full = true
        elseif la == '-wiki' then flags.wiki = true
        elseif la == '-brief' or la == '-short' then flags.full = false
        else words[#words + 1] = a end
    end
    run(words, flags, chars)
    return true
end

return ts

--[[ Changelog (titlesearch.lua)
  1.0 (findAll 1.20261115) - //find title <words> / //findall title <words>: title name search over
                             res/titles.lua with Owned / Missing / Current / ? status per character,
                             #id and the title-changer NPC (zone, gil) that sells it back.
                             Ownership read from the 0x034 title NPC menu masks (6 pages x 28 slots,
                             bit set = not owned) and cached in findAll/titlelog/<Name>.lua.
                             Current title from 0x061. //find title alone = summary + NPCs not visited.
                             Status words: owned, missing, current, unknown. Flags: -full, -wiki.
  1.1 (findAll 2.5.0) - //find title <words> lists only titles you own (or wear) by default; titles not
                        owned / not known yet are counted at the end ("add: missing / unknown / all").
                        With no NPC menus read yet it says how findAll learns them (talk to a title NPC).
                        New status word: all (every match, the old behaviour).
]]
