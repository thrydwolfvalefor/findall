--[[
questsearch.lua - quest / mission lookup for findAll

  //find ...     = the character you're on      //findall ... = every character with a saved log
  //findall :Name quest ...  = one specific (other) character

  //find quest <words>        e.g. //find quest pickpocket
  //find mission <words>      e.g. //find mission emissary
  //find quest  /  //find mission      per-category summary
  //find mission next         current + next step of every mission line
  //find next                 same as //find mission next
  //find quest repeatable     only quests the game marks as repeatable (add to any search)
  //find quest here           quests whose client is in your current zone (+ ones whose summary
                              mentions it); add a status word or more words to narrow it

  Words are case- and punctuation-insensitive ("sentry's" = "sentrys"). Every word must
  appear in the name, category, chapter or client (NPC / place) - so //find quest kazham
  lists Kazham quests. If nothing matches, the summary text is searched too.

  Status words filter results:  active  completed (done)  notstarted (new)
  Flags:
    -full / -all     detail card per result: status, client, summary, reward, requirements
    -brief / -short  one line per result (the default)
    -wiki            copy the BG-Wiki link of the first result to the clipboard

  One-line results show name, status, [category #id], (repeatable) and the fame needed.
  With //findall they also show which characters have it done / active / not started.
  Reward / requirements come from LandSandBoat, BG-Wiki and FFXIclopedia.

  Status comes from the 0x056 quest/mission log packets the server sends on every zone.
  The last snapshot of each character is saved in findAll/questlog/<Name>.lua, which is
  also how other characters' statuses are shown. Zone once on each character to record it.
]]

local qs = {}

-- findAll 2.7.0 (questsearch 2.5) MEMORY RELEASE: questdata.lua (636 KB) is loaded only for a
-- quest / mission command and dropped 2 minutes after the last one (it used to stay loaded).
local data = nil
local data_token = 0
local function data_load()
    if data then return end
    local data_ok, t = pcall(dofile, windower.addon_path .. 'questdata.lua')
    if not data_ok or type(t) ~= 'table' then
        t = { quests = {}, missions = {}, order = {} }
        windower.add_to_chat(167, 'findAll: questdata.lua failed to load - quest/mission search disabled.')
    end
    t.order = t.order or {}
    data = t
end
local function data_release_later()
    data_token = data_token + 1
    local token = data_token
    coroutine.schedule(function()
        if token == data_token then data = nil collectgarbage('collect') end
    end, 120)
end

-----------------------------------------------------------------------
-- Labels / order
-----------------------------------------------------------------------
local quest_areas = {
    {key='SANDORIA',    label="San d'Oria"},
    {key='BASTOK',      label='Bastok'},
    {key='WINDURST',    label='Windurst'},
    {key='JEUNO',       label='Jeuno'},
    {key='OTHER_AREAS', label='Other Areas'},
    {key='OUTLANDS',    label='Outlands'},
    {key='AHT_URHGAN',  label='Aht Urhgan'},
    {key='CRYSTAL_WAR', label='Crystal War'},
    {key='ABYSSEA',     label='Abyssea'},
    {key='ADOULIN',     label='Adoulin'},
    {key='COALITION',   label='Coalition'},
}

local mission_areas = {
    {key='SANDORIA', label="San d'Oria Nation", kind='nation', nation=0},
    {key='BASTOK',   label='Bastok Nation',     kind='nation', nation=1},
    {key='WINDURST', label='Windurst Nation',   kind='nation', nation=2},
    {key='ZILART',   label='Rise of the Zilart (RoZ)',       kind='bits'},
    {key='COP',      label='Chains of Promathia (CoP)',      kind='linear'},
    {key='TOAU',     label='Treasures of Aht Urhgan (ToAU)', kind='bits'},
    {key='WOTG',     label='Wings of the Goddess (WotG)',    kind='bits'},
    {key='ACP',      label='A Crystalline Prophecy (ACP)',   kind='linear', nibble=true},
    {key='AMK',      label="A Moogle Kupo d'Etat (AMK)",     kind='linear', nibble=true},
    {key='ASA',      label='A Shantotto Ascension (ASA)',    kind='linear', nibble=true},
    {key='SOA',      label='Seekers of Adoulin (SoA)',       kind='linear'},
    {key='ROV',      label="Rhapsodies of Vana'diel (RoV)",  kind='linear'},
    {key='TVR',      label='The Voracious Resurgence (TVR)', kind='linear', lsb_index=true},
    {key='ASSAULT',  label='Assault',                        kind='bits', no_next=true},
    {key='CAMPAIGN', label='Campaign Ops',                   kind='campaign', no_next=true},
}

-- 0x056 Type -> {quest area, 'cur'|'comp', bytes}
local quest_packets = {
    [0x0050]={'SANDORIA','cur'},    [0x0090]={'SANDORIA','comp'},
    [0x0058]={'BASTOK','cur'},      [0x0098]={'BASTOK','comp'},
    [0x0060]={'WINDURST','cur'},    [0x00A0]={'WINDURST','comp'},
    [0x0068]={'JEUNO','cur'},       [0x00A8]={'JEUNO','comp'},
    [0x0070]={'OTHER_AREAS','cur'}, [0x00B0]={'OTHER_AREAS','comp'},
    [0x0078]={'OUTLANDS','cur'},    [0x00B8]={'OUTLANDS','comp'},
    [0x0080]={'AHT_URHGAN','cur', 16}, [0x00C0]={'AHT_URHGAN','comp', 16},
    [0x0088]={'CRYSTAL_WAR','cur'}, [0x00C8]={'CRYSTAL_WAR','comp'},
    [0x00E0]={'ABYSSEA','cur'},     [0x00E8]={'ABYSSEA','comp'},
    [0x00F0]={'ADOULIN','cur'},     [0x00F8]={'ADOULIN','comp'},
    [0x0100]={'COALITION','cur'},   [0x0108]={'COALITION','comp'},
}

local COLOR = { completed=158, active=159, notstarted=207, unknown=167, header=207, info=8, dim=160 }
local MAX_LINES = 50
local CARD_MAX = 3
local NOT_STARTED, FINISHED = 1000, 999

local function c(col, s) return string.char(31, col) .. s end

-----------------------------------------------------------------------
-- State (raw bitfields / current IDs)
-----------------------------------------------------------------------
local state        -- live state of the logged-in character
local char_name
local save_pending = false

local function new_state()
    return { v = 2, q = {}, mcomp = {}, mcur = {}, nation = nil }
end
state = new_state()

local function u16(d, pos) local a, b = d:byte(pos, pos + 1); return a + b * 256 end
local function u32(d, pos) local a, b, cc, e = d:byte(pos, pos + 3); return a + b * 256 + cc * 65536 + e * 16777216 end

local function to_hex(s)   return (s:gsub('.', function(ch) return ('%02X'):format(ch:byte()) end)) end
local function from_hex(h) return (h:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end)) end

local function has_bit(bits, i)
    if not bits then return nil end
    local b = bits:byte(math.floor(i / 8) + 1)
    if not b then return false end
    return math.floor(b / 2 ^ (i % 8)) % 2 == 1
end

-----------------------------------------------------------------------
-- Per-character cache (findAll/questlog/<Name>.lua)
-----------------------------------------------------------------------
local cache_dir = windower.addon_path .. 'questlog/'
local function cache_path(name) return cache_dir .. name .. '.lua' end

local function serialize(st)
    local out = {'return {', '  v = 2,', '  saved = ' .. os.time() .. ',',
                 '  nation = ' .. tostring(st.nation or 'nil') .. ',', '  q = {'}
    for area, t in pairs(st.q) do
        out[#out+1] = ('    %s = { cur = %s, comp = %s },'):format(area,
            t.cur and ("'" .. to_hex(t.cur) .. "'") or 'nil',
            t.comp and ("'" .. to_hex(t.comp) .. "'") or 'nil')
    end
    out[#out+1] = '  },'
    out[#out+1] = '  mcomp = {'
    for k, bits in pairs(st.mcomp) do out[#out+1] = ("    %s = '%s',"):format(k, to_hex(bits)) end
    out[#out+1] = '  },'
    out[#out+1] = '  mcur = {'
    for k, id in pairs(st.mcur) do out[#out+1] = ('    %s = %d,'):format(k, id) end
    out[#out+1] = '  },'
    out[#out+1] = '}'
    return table.concat(out, '\n')
end

local function save_cache()
    save_pending = false
    if not char_name then return end
    if not windower.dir_exists(cache_dir) then windower.create_dir(cache_dir) end
    local f = io.open(cache_path(char_name), 'w')
    if f then f:write(serialize(state)); f:close() end
end

local function read_cache(name)
    local st = new_state()
    local ok, t = pcall(dofile, cache_path(name))
    if not ok or type(t) ~= 'table' then return nil end
    st.nation = t.nation
    st.saved = t.saved
    for area, v in pairs(t.q or {}) do
        st.q[area] = { cur = v.cur and from_hex(v.cur), comp = v.comp and from_hex(v.comp) }
    end
    for k, h in pairs(t.mcomp or {}) do st.mcomp[k] = from_hex(h) end
    for k, id in pairs(t.mcur or {}) do st.mcur[k] = id end
    if not t.v then -- v1 cache stored SoA/RoV as LSB ids; convert back to raw packet values
        if st.mcur.SOA then st.mcur.SOA = st.mcur.SOA >= 0 and (st.mcur.SOA * 2 + 0x6E) or 0 end
        if st.mcur.ROV then st.mcur.ROV = st.mcur.ROV >= 0 and (st.mcur.ROV + 0x6C) or 0 end
    end
    return st
end

local function refresh_char()
    local info = windower.ffxi.get_info()
    local player = info.logged_in and windower.ffxi.get_player()
    local name = player and player.name
    if name and name ~= char_name then
        char_name = name
        state = read_cache(name) or new_state()
    end
end

-- every character with a cache file, current character first (live state)
local function all_states()
    local list = {}
    if char_name then list[1] = { name = char_name, st = state, me = true } end
    local files = windower.dir_exists(cache_dir) and windower.get_dir(cache_dir) or {}
    local names = {}
    for _, f in ipairs(files) do
        local n = f:match('^(.+)%.lua$')
        if n and n ~= char_name then names[#names+1] = n end
    end
    table.sort(names)
    for _, n in ipairs(names) do
        local st = read_cache(n)
        if st then list[#list+1] = { name = n, st = st } end
    end
    return list
end

-----------------------------------------------------------------------
-- Packet capture
-----------------------------------------------------------------------
local function schedule_save()
    if save_pending then return end
    save_pending = true
    coroutine.schedule(function()
        if not char_name then refresh_char() end
        save_cache()
    end, 5)
end

windower.register_event('incoming chunk', function(id, original)
    if id ~= 0x056 then return end
    local t = u16(original, 0x25)
    local qp = quest_packets[t]
    if qp then
        local area, which, len = qp[1], qp[2], qp[3] or 32
        state.q[area] = state.q[area] or {}
        state.q[area][which] = original:sub(5, 4 + len)
        if t == 0x0080 then
            state.mcur.ASSAULT  = u32(original, 0x15)
            state.mcur.TOAU     = u32(original, 0x19)
            state.mcur.WOTG     = u32(original, 0x1D)
            state.mcur.CAMPAIGN = u32(original, 0x21)
        elseif t == 0x00C0 then
            state.mcomp.ASSAULT = original:sub(0x15, 0x24)
        end
    elseif t == 0x0030 then
        state.mcomp.CAMPAIGN1 = original:sub(0x05, 0x24)
    elseif t == 0x0038 then
        state.mcomp.CAMPAIGN2 = original:sub(0x05, 0x24)
    elseif t == 0x00D0 then
        state.mcomp.SANDORIA = original:sub(0x05, 0x0C)
        state.mcomp.BASTOK   = original:sub(0x0D, 0x14)
        state.mcomp.WINDURST = original:sub(0x15, 0x1C)
        state.mcomp.ZILART   = original:sub(0x1D, 0x24)
    elseif t == 0x00D8 then
        state.mcomp.TOAU = original:sub(0x05, 0x0C)
        state.mcomp.WOTG = original:sub(0x0D, 0x14)
    elseif t == 0xFFFF then
        state.nation = u32(original, 0x05)
        state.mcur.NATION = u32(original, 0x09)
        state.mcur.ZILART = u32(original, 0x0D)
        state.mcur.COP    = u32(original, 0x11)
        state.mcur.COP2   = u32(original, 0x15)
        local b18, b19 = original:byte(0x19), original:byte(0x1A)
        state.mcur.ACP = b18 % 16
        state.mcur.AMK = math.floor(b18 / 16)
        state.mcur.ASA = b19 % 16
        state.mcur.SOA = u32(original, 0x1D)
        state.mcur.ROV = u32(original, 0x21)
    elseif t == 0xFFFE then
        state.mcur.TVR = u32(original, 0x05)
    else
        return
    end
    schedule_save()
end)

windower.register_event('login', function() coroutine.schedule(refresh_char, 2) end)
windower.register_event('logout', function()
    if save_pending then save_cache() end
    char_name = nil; state = new_state()
end)
refresh_char()

-----------------------------------------------------------------------
-- Status
-----------------------------------------------------------------------
local UNKNOWN = {'unknown', 'No data'}

local function quest_status(st, area, id)
    local t = st.q[area]
    if not t or (not t.cur and not t.comp) then return UNKNOWN[1], UNKNOWN[2] end
    local cur, comp = has_bit(t.cur, id), has_bit(t.comp, id)
    -- retail leaves the 'current' bit set after a quest is completed, so completed wins
    if comp then return 'completed', 'Completed' end
    if cur then return 'active', 'Active' end
    return 'notstarted', 'Not started'
end

local function norm(s) return (s:lower():gsub("[^%w%s]", ''):gsub('%s+', ' ')) end

local function is_fin(e)
    return e and e.n and (e.n:lower() == 'fin' or e.n:match('%(Fin%.?%)$') ~= nil)
end

local function hidden(e, id)
    return not e.n or e.n == '' or id >= FINISHED or is_fin(e)
end

-- normalise the "current" value of a linear line to DAT ids
local function linear_current(st, area)
    local cur = st.mcur[area.key]
    if cur == nil then return nil end
    if area.lsb_index and cur > 0 and cur < 110 then -- LandSandBoat sends TVR as a list index
        local e = (data.order[area.key] or {})[cur + 1]
        cur = type(e) == 'table' and e[1] or e or cur
    end
    return cur
end

local function mission_status(st, area, id)
    if area.kind == 'nation' then
        local bits = st.mcomp[area.key]
        if not bits then return UNKNOWN[1], UNKNOWN[2] end
        if st.nation == area.nation and st.mcur.NATION == id then return 'active', 'Current' end
        if has_bit(bits, id) then return 'completed', 'Completed' end
        return 'notstarted', 'Not started'
    elseif area.kind == 'bits' then
        local bits, cur = st.mcomp[area.key], st.mcur[area.key]
        if not bits and cur == nil then return UNKNOWN[1], UNKNOWN[2] end
        if cur == id then return 'active', 'Current' end
        if has_bit(bits, id) then return 'completed', 'Completed' end
        return 'notstarted', 'Not started'
    elseif area.kind == 'campaign' then
        local b1, b2 = st.mcomp.CAMPAIGN1, st.mcomp.CAMPAIGN2
        if not b1 and not b2 then return UNKNOWN[1], UNKNOWN[2] end
        if st.mcur.CAMPAIGN == id and id ~= 0 then return 'active', 'Current' end
        local done = id < 256 and has_bit(b1, id) or (id >= 256 and has_bit(b2, id - 256))
        if done then return 'completed', 'Completed' end
        return 'notstarted', 'Not started'
    else
        local cur = linear_current(st, area)
        if cur == nil then return UNKNOWN[1], UNKNOWN[2] end
        if cur == FINISHED or is_fin((data.missions[area.key] or {})[cur]) then return 'completed', 'Completed' end
        if cur >= NOT_STARTED or (cur == 0 and not area.nibble) then return 'notstarted', 'Not started' end
        if id < cur then return 'completed', 'Completed' end
        if id == cur then
            if area.key == 'COP' and (st.mcur.COP2 or 0) ~= 0 then
                return 'active', ('Current (progress flags %X)'):format(st.mcur.COP2)
            end
            return 'active', 'Current'
        end
        return 'notstarted', 'Not started'
    end
end

local function status_of(kind, st, area, id)
    if kind == 'quest' then return quest_status(st, area.key, id) end
    return mission_status(st, area, id)
end

-----------------------------------------------------------------------
-- Rows
-----------------------------------------------------------------------
local function collect(kind, st0)
    st0 = st0 or state
    local rows = {}
    local areas = kind == 'quest' and quest_areas or mission_areas
    local src = kind == 'quest' and data.quests or data.missions
    for _, area in ipairs(areas) do
        local list = src[area.key]
        if list then
            local ids = {}
            for id, e in pairs(list) do if not hidden(e, id) then ids[#ids+1] = id end end
            table.sort(ids)
            for _, id in ipairs(ids) do
                local e = list[id]
                local st, text = status_of(kind, st0, area, id)
                rows[#rows+1] = {
                    e = e, area = area, id = id, st = st, text = text,
                    hay  = norm(table.concat({e.n, area.label, area.key, e.ch or '', e.c or ''}, ' ')),
                    hay2 = norm(e.s or ''),
                    client = ' ' .. norm(e.c or '') .. ' ',
                }
            end
        end
    end
    return rows
end

-----------------------------------------------------------------------
-- Output helpers
-----------------------------------------------------------------------
local function wiki_url(name)
    local s = name:gsub(' ', '_'):gsub("[^%w_%-%.'!%(%),:]", function(ch) return ('%%%02X'):format(ch:byte()) end)
    return 'https://www.bg-wiki.com/ffxi/' .. s
end

local function short_status(text)
    return (text:gsub(' %(.*%)$', ''))
end

local function chars_line(kind, row, chars)
    local parts = {}
    for _, ch in ipairs(chars) do
        local st, text = status_of(kind, ch.st, row.area, row.id)
        if ch.me or st ~= 'unknown' then
            parts[#parts+1] = c(COLOR[st] or COLOR.info, ch.name .. ' ' .. (ch.me and text or short_status(text)))
        end
    end
    return table.concat(parts, c(COLOR.info, ' | '))
end

local function done_count(kind, row, chars)
    local done, known = 0, 0
    for _, ch in ipairs(chars) do
        local st = status_of(kind, ch.st, row.area, row.id)
        if st ~= 'unknown' then known = known + 1 end
        if st == 'completed' then done = done + 1 end
    end
    return done, known
end

local function print_card(kind, row, chars)
    local e = row.e
    local where = row.area.label .. ' #' .. row.id
    if e.ch then where = row.area.label .. ' - ' .. e.ch .. ' #' .. row.id end
    windower.add_to_chat(COLOR[row.st] or COLOR.info, ('%s%s  [%s]'):format(e.n, e.rp and ' (repeatable)' or '', where))
    windower.add_to_chat(COLOR.info, '  Status: ' .. chars_line(kind, row, chars))
    if e.c then windower.add_to_chat(COLOR.info, '  Client: ' .. e.c) end
    if e.s then windower.add_to_chat(COLOR.info, (kind == 'quest' and '  Summary: ' or '  Orders: ') .. e.s) end
    if e.rw then windower.add_to_chat(COLOR.info, '  Reward*: ' .. e.rw) end
    if e.rq then windower.add_to_chat(COLOR.info, '  Requires*: ' .. e.rq) end
end

local function fame_text(e)
    local fame = {}
    for area, lvl in (e.rq or ''):gmatch("%s*([^;]-) fame (%d+)") do fame[#fame+1] = area .. ' ' .. lvl end
    return #fame > 0 and ('Fame ' .. table.concat(fame, ', ')) or nil
end

local GROUP_LABEL = { completed = 'Done', active = 'Active', notstarted = 'New' }

local function groups_text(kind, row, chars)
    local g = { completed = {}, active = {}, notstarted = {} }
    for _, ch in ipairs(chars) do
        local st = status_of(kind, ch.st, row.area, row.id)
        if g[st] then table.insert(g[st], ch.name) end
    end
    local parts = {}
    for _, k in ipairs({'completed', 'active', 'notstarted'}) do
        if #g[k] > 0 then parts[#parts+1] = c(COLOR[k], GROUP_LABEL[k] .. ': ' .. table.concat(g[k], ', ')) end
    end
    return table.concat(parts, c(COLOR.dim, ' | '))
end

local function print_line(kind, row, chars)
    local e = row.e
    local extra = {}
    if e.rp then extra[#extra+1] = 'repeatable' end
    local f = fame_text(e)
    if f then extra[#extra+1] = f end
    local extra_txt = #extra > 0 and c(COLOR.dim, '  (' .. table.concat(extra, ', ') .. ')') or ''
    if #chars > 1 then
        windower.add_to_chat(COLOR[row.st] or COLOR.info,
            ('  %s  [%s #%d]'):format(e.n, row.area.label, row.id) .. extra_txt .. '  ' .. groups_text(kind, row, chars))
    else
        windower.add_to_chat(COLOR[row.st] or COLOR.info,
            ('  %s - %s  [%s #%d]'):format(e.n, row.text, row.area.label, row.id) .. extra_txt)
    end
end

-----------------------------------------------------------------------
-- Commands
-----------------------------------------------------------------------
local status_words = {
    active='active', current='active', completed='completed', complete='completed', done='completed',
    notstarted='notstarted', new='notstarted', inactive='notstarted', unstarted='notstarted',
}

local function summary(kind, chars)
    local per, order = {}, {}
    for ci, ch in ipairs(chars) do
        for _, r in ipairs(collect(kind, ch.st)) do
            local k = r.area.label
            if not per[k] then per[k] = {}; order[#order+1] = k end
            per[k][ci] = per[k][ci] or {done=0, active=0, total=0}
            local b = per[k][ci]
            b.total = b.total + 1
            if r.st == 'completed' then b.done = b.done + 1 elseif r.st == 'active' then b.active = b.active + 1 end
        end
    end
    local names = {}
    for _, ch in ipairs(chars) do names[#names+1] = ch.name end
    windower.add_to_chat(COLOR.header, ('findAll %s log summary (%s):'):format(kind, table.concat(names, ', ')))
    for _, k in ipairs(order) do
        if #chars == 1 then
            local b = per[k][1]
            windower.add_to_chat(COLOR.info, ('  %-32s %3d/%-3d completed, %d active'):format(k, b.done, b.total, b.active))
        else
            local parts = {}
            for ci, ch in ipairs(chars) do
                local b = per[k][ci]
                parts[#parts+1] = ('%s %d/%d'):format(ch.name, b.done, b.total)
            end
            windower.add_to_chat(COLOR.info, ('  %-32s %s'):format(k, table.concat(parts, '  ')))
        end
    end
    windower.add_to_chat(COLOR.header, ('Usage: //find %s <words> [active|completed|notstarted] [repeatable] [-full] [-wiki]   (//findall = all characters)'):format(kind))
    if kind == 'quest' then windower.add_to_chat(COLOR.header, '       //find quest here [active|completed|notstarted]  - quests given in your current zone') end
    if kind == 'mission' then windower.add_to_chat(COLOR.header, '       //find mission next  - current and next step of each line') end
end

local function find_entry(area, after_id)
    -- next visible mission after after_id in story order
    local list = data.missions[area.key] or {}
    for _, o in ipairs(data.order[area.key] or {}) do
        local id = (type(o) ~= 'table') and o or nil
        if id and id > after_id and list[id] and not hidden(list[id], id) then return id, list[id] end
    end
end

local function first_open(area, st)
    -- first visible mission (story order) that isn't completed
    local list = data.missions[area.key] or {}
    for _, o in ipairs(data.order[area.key] or {}) do
        local id = type(o) ~= 'table' and o or nil
        if id and list[id] and not hidden(list[id], id) then
            local s = mission_status(st, area, id)
            if s ~= 'completed' then return id, list[id], s end
        end
    end
end

local function cut(s, n)
    if not s then return '' end
    if #s <= n then return s end
    return s:sub(1, n - 3) .. '...'
end

local function show_step(area, label, id, e, extra)
    windower.add_to_chat(COLOR.active, ('  %s: %s - %s%s'):format(area.label, label, e.n, e.ch and (' [' .. e.ch .. ']') or ''))
    if e.s then windower.add_to_chat(COLOR.info, '      ' .. cut(e.s, 150)) end
    if extra then windower.add_to_chat(COLOR.dim, '      ' .. extra) end
    local _, ne = find_entry(area, id)
    if ne then windower.add_to_chat(COLOR.dim, ('      then: %s'):format(ne.n)) end
end

local function mission_next_one(state, name)
    windower.add_to_chat(COLOR.header, ('findAll: mission progress for %s'):format(name or '?'))
    for _, area in ipairs(mission_areas) do
        if not area.no_next and (area.kind ~= 'nation' or state.nation == area.nation) then
            local list = data.missions[area.key] or {}
            local s0 = mission_status(state, area, 0)
            if s0 == 'unknown' then
                windower.add_to_chat(COLOR.unknown, ('  %s: no data - zone once'):format(area.label))
            elseif area.kind == 'linear' then
                local cur = linear_current(state, area)
                if cur == FINISHED or is_fin(list[cur]) then
                    windower.add_to_chat(COLOR.completed, ('  %s: all completed'):format(area.label))
                elseif cur >= NOT_STARTED or (cur == 0 and not area.nibble) then
                    local _, fe = first_open(area, new_state())
                    windower.add_to_chat(COLOR.notstarted, ('  %s: not started%s'):format(area.label, fe and (' (first: ' .. fe.n .. ')') or ''))
                else
                    local id, e = cur, list[cur]
                    if not e or hidden(e, cur) then id, e = find_entry(area, cur - 1) end
                    if e then
                        local _, text = mission_status(state, area, id)
                        show_step(area, 'Current', id, e, text ~= 'Current' and text or nil)
                    else
                        windower.add_to_chat(COLOR.completed, ('  %s: all completed'):format(area.label))
                    end
                end
            else
                local cur = area.kind == 'nation' and state.mcur.NATION or state.mcur[area.key]
                if cur and cur ~= 65535 and list[cur] and not hidden(list[cur], cur) then
                    show_step(area, 'Current', cur, list[cur])
                else
                    local id, e = first_open(area, state)
                    if not id then
                        windower.add_to_chat(COLOR.completed, ('  %s: all completed'):format(area.label))
                    else
                        windower.add_to_chat(COLOR.notstarted, ('  %s: no current mission - next not completed: %s'):format(area.label, e.n))
                    end
                end
            end
        end
    end
end

local function mission_next(chars)
    for _, ch in ipairs(chars) do mission_next_one(ch.st, ch.name) end
end

local function run(kind, words, chars)
    local st0 = chars[1] and chars[1].st or state
    local filter, flags, terms, only_rp = nil, {}, {}, false
    for _, w in ipairs(words) do
        local lw = w:lower()
        if lw:match('^%-') then
            flags[lw:sub(2)] = true
        else
            local n = norm(w)
            if n == 'repeatable' or n == 'repeat' then only_rp = true
            elseif status_words[n] and not filter then filter = status_words[n]
            elseif n ~= '' then
                for t in n:gmatch('%S+') do terms[#terms+1] = t end
            end
        end
    end

    if kind == 'mission' and #terms == 1 and terms[1] == 'next' and not filter then return mission_next(chars) end

    -- //find quest here [words]: quests whose client stands in the current zone
    local zone_name, zone_key, zone_mention
    if kind == 'quest' and (terms[1] == 'here' or terms[1] == 'zone') then
        table.remove(terms, 1)
        local info = windower.ffxi.get_info()
        local z = info and res and res.zones and res.zones[info.zone]
        zone_name = z and (z.en or z.english)
        if not zone_name then
            windower.add_to_chat(COLOR.unknown, 'findAll: could not read the current zone.')
            return
        end
        zone_key = ' ' .. norm(zone_name) .. ' '
    end

    if #terms == 0 and not filter and not zone_key and not only_rp then return summary(kind, chars) end

    local rows = collect(kind, st0)
    local function status_ok(r)
        if not filter then return true end
        if #chars <= 1 then return r.st == filter end
        for _, ch in ipairs(chars) do
            if status_of(kind, ch.st, r.area, r.id) == filter then return true end
        end
        return false
    end
    if zone_key then
        local here, mention = {}, {}
        for _, r in ipairs(rows) do
            if r.client:find(zone_key, 1, true) then here[#here+1] = r
            elseif (' ' .. r.hay2 .. ' '):find(zone_key, 1, true) then mention[#mention+1] = r end
        end
        rows = here
        zone_mention = mention
    end
    local function search(field)
        local hits = {}
        for _, r in ipairs(rows) do
            local ok = status_ok(r) and ((not only_rp) or r.e.rp)
            if ok then
                for _, t in ipairs(terms) do
                    if not (r.hay:find(t, 1, true) or (field == 2 and r.hay2:find(t, 1, true))) then ok = false; break end
                end
            end
            if ok then hits[#hits+1] = r end
        end
        return hits
    end
    local hits, in_text = search(1), false
    if #hits == 0 and #terms > 0 and not zone_key then hits = search(2); in_text = #hits > 0 end

    local label_words = {}
    for _, w in ipairs(words) do if not w:match('^%-') then label_words[#label_words+1] = w end end
    local label = table.concat(label_words, ' ')
    if zone_key then
        local n = {completed=0, active=0, notstarted=0}
        for _, r in ipairs(hits) do n[r.st] = (n[r.st] or 0) + 1 end
        windower.add_to_chat(COLOR.header, ('findAll: %d quest(s) given in %s - %s: %d completed, %d active, %d not started'):format(
            #hits, zone_name, chars[1] and chars[1].name or '?', n.completed, n.active, n.notstarted))
    else
        windower.add_to_chat(COLOR.header, ('findAll: %d %s(s) matching "%s"%s'):format(#hits, kind, label,
            in_text and ' (found in summary text)' or ''))
    end

    local full = (flags.full or flags.all) and not (flags.brief or flags.short)
    if full and #hits > MAX_LINES then
        windower.add_to_chat(COLOR.unknown, ('  %d results is too many for -full - showing one line each.'):format(#hits))
        full = false
    end
    if full then
        for _, r in ipairs(hits) do print_card(kind, r, chars) end
        if #hits > 0 and (hits[1].e.rw or hits[1].e.rq or (hits[2] and (hits[2].e.rw or hits[2].e.rq))) then
            windower.add_to_chat(COLOR.dim, '  * reward / requirements from LandSandBoat, BG-Wiki and FFXIclopedia - may differ slightly from retail.')
        end
    else
        for i, r in ipairs(hits) do
            if i > MAX_LINES then
                windower.add_to_chat(COLOR.unknown, ('  ...and %d more - add another word to narrow it down.'):format(#hits - MAX_LINES))
                break
            end
            print_line(kind, r, chars)
        end
    end

    if zone_mention then
        local m = {}
        for _, r in ipairs(zone_mention) do
            local ok = status_ok(r) and ((not only_rp) or r.e.rp)
            for _, t in ipairs(terms) do if ok and not r.hay:find(t, 1, true) then ok = false end end
            if ok then m[#m+1] = r end
        end
        if #m > 0 then
            windower.add_to_chat(COLOR.header, ('findAll: %d more quest(s) from elsewhere that mention %s:'):format(#m, zone_name))
            for i, r in ipairs(m) do
                if i > 20 then
                    windower.add_to_chat(COLOR.unknown, ('  ...and %d more'):format(#m - 20)); break
                end
                print_line(kind, r, chars)
            end
        end
    end

    if #hits > 0 and hits[1].st == 'unknown' then
        windower.add_to_chat(COLOR.unknown, ('findAll: no quest-log data yet for %s - zone once on that character.'):format(chars[1] and chars[1].name or 'this character'))
    end
    if flags.wiki and hits[1] then
        local url = wiki_url(hits[1].e.n)
        windower.copy_to_clipboard(url)
        windower.add_to_chat(COLOR.header, 'findAll: copied to clipboard - ' .. url)
    end
end

local kinds = { quest='quest', quests='quest', mission='mission', missions='mission' }

-- Returns true if the command was a quest/mission search (and handled it).
-- //find passes ':<current name>' first -> that character only.
-- //findall without ':Name' -> every character with a saved quest log (current one first).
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

function qs.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local first = args[i] and args[i]:lower()
    local is_next = first == 'next' and not args[i + 1]
    local kind = first and kinds[first]
    if not kind and not is_next then return false end
    data_load()
    data_release_later()
    refresh_char()
    local chars = pick_chars(target)
    if not chars or #chars == 0 then
        windower.add_to_chat(COLOR.unknown, ('findAll: no saved quest log for %s - log in and zone once on that character.'):format(target or 'any character'))
        return true
    end
    if is_next then mission_next(chars); return true end
    local words = {}
    for j = i + 1, #args do words[#words+1] = windower.from_shift_jis(args[j]) end
    run(kind, words, chars)
    return true
end

return qs

--[[ Changelog (questsearch.lua)
  2.5 (findAll 2.7.0)      - MEMORY RELEASE: questdata.lua loads only for a quest / mission command,
                             dropped 2 minutes after the last one.
  1.0 (findAll 1.20261025) - quest/mission search with status, category, log ID; per-character cache.
  2.0 (findAll 1.20261026) - Official names + client/summary/mission orders read from the game DATs.
                             Detail card for 1-3 hits: status on every cached character, client,
                             summary, reward/requirements (LandSandBoat). (k/N chars done) on list lines.
                             -wiki copies the BG-Wiki link, -all shows every character per line, -brief.
                             //find mission next (or //find next): current + next step per mission line.
                             Assault + Campaign added. CoP shows extra progress flags when present.
                             Linear lines (CoP/SoA/RoV/TVR/ACP/AMK/ASA) now compare raw packet values
                             to DAT ids; v1 caches are converted on load.
                             Searches client NPC/place and chapter too; falls back to summary text.
  2.1 (findAll 1.20261026.1) - //find quest here (or zone): quests given in the current zone with a
                             completed/active/not-started count, plus quests whose summary mentions it.
  2.2 (findAll 1.20261026.2) - Fame needed shown on list lines ("needs San d'Oria fame 3"); fame
                             requirements now also read from older LandSandBoat NPC scripts (136 quests).
  2.3 (findAll 1.20261026.3) - (repeatable) tag from the game's own '+' marker plus wiki data;
                             'repeatable' search word. Rewards / requirements / fame gaps filled from
                             BG-Wiki and FFXIclopedia (~800 quest pages).
  2.4 (findAll 1.20261026.4) - Fame 1 requirements kept and shown; numeric fame= field per quest in
                             questdata.lua for future sorting.
  2.5 (findAll 1.20261026.5) - Second wiki pass: 91 of the 108 remaining quests filled in
                             (Abyssea Dominion Ops / variants, Adoulin, Aht Urhgan Promotions, Jeuno).
  3.0 (findAll 1.20261027) - One line per result is now the default; -full or -all shows detail cards;
                             -brief and -short both force one line. One-liners show (repeatable, Fame X N).
                             //find = current character only; //findall = every character with a saved
                             log (Done / Active / New name lists per line, status words match any
                             character); //findall :Name ... = one specific character.
  3.1 (findAll 1.20261027.1) - Fix: completed quests showed yellow "Active (done before)". Retail keeps
                             the 'current' bit set after completion, so a completed bit now always
                             means Completed (green); Active only when current is set without it.
]]
