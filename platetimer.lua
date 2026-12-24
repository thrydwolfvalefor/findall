--[[
platetimer.lua - findAll module: Sortie plate timers (shiny Ra'Kaznarian plate + Ruspix's plate)

  //find plates            timers for the character you're on
  //findall plates         every character (timer logs + saved key items)
  //findall :Name plates   one specific character
  Lines:
    Shiny Ra'Kaznarian plate: have it | ready - get it at the Diaphanous Transposer |
                              ready in 14h 22m (Thu 14:05)
    Ruspix's plate:           37.5 / 100 excess hours - full in 62h 30m (Sun 03:10) | FULL - trade it to Ruspix

  How the timers work (BG-Wiki):
    - Entering Sortie turns the shiny plate dull. 20 Earth hours after that entry the Diaphanous
      Transposer (Outer Ra'Kaznar) gives you a new shiny plate.
    - Every hour you are able to enter Sortie but don't is an "excess" hour. Ruspix's plate fills
      from those at 5:1 and is full after 100 excess hours; trade it to Ruspix for a shiny plate.
      After that trade, the wait until you enter starts charging Ruspix's plate again.

  How findAll knows: it watches your key items. The shiny plate disappearing while you are in a
  Ra'Kaznar zone = you entered Sortie (time saved). A shiny plate showing up before the 20 hours
  are up = you traded Ruspix's plate (its count starts again from 0). Saved per character in
  findAll/platelog/<Name>.lua.

  When findAll hasn't seen it happen yet (first run, or the plate was used on another PC) you can
  tell it:
    //find plates entered 5h       you entered Sortie 5 hours ago (also 5h30m, 90m, 1d2h)
    //find plates entered now      you just entered
    //find plates ruspix 40        Ruspix's plate has 40 excess hours right now (0-100)
    //find plates ruspix full      it's full
  Until then the Ruspix count is shown as "at least" (counted from when findAll first saw you
  holding a shiny plate).
]]

local pt = {}

local res = require('resources')

local KI_SHINY, KI_DULL, KI_RUSPIX = 3300, 3301, 3328
local READY_SECS = 20 * 3600       -- shiny plate again 20 h after entering Sortie
local RUSPIX_FULL = 100            -- excess hours to fill Ruspix's plate
local EARLY_SLACK = 30 * 60        -- a shiny plate this long before the 20 h = Ruspix trade
local cache_dir = windower.addon_path .. 'platelog/'

local COLOR = { header = 207, info = 8, ok = 158, wait = 160, err = 167, dim = 160, full = 204 }
local function c(col, s) return string.char(31, col) .. s end

-----------------------------------------------------------------------
-- State per character:
--   shiny / dull / ruspix  last seen key items (true/false)
--   entered   os.time() of the last Sortie entry (nil = unknown)
--   ready     os.time() from which you were able to enter (shiny earned); excess counts from here
--   excess    Ruspix excess hours banked before 'ready'
--   known     false = the Ruspix count started when findAll first saw it (a lower bound)
-----------------------------------------------------------------------
local state, char_name
local function new_state() return { v = 1, excess = 0, known = false } end

local function serialize(st)
    local keys = { 'shiny', 'dull', 'ruspix', 'entered', 'ready', 'excess', 'known' }
    local out = { 'return {', '  v = 1,' }
    for _, k in ipairs(keys) do
        local v = st[k]
        if v ~= nil then
            local txt = type(v) == 'number' and (('%.4f'):format(v):gsub('%.?0+$', '')) or tostring(v)
            if (k == 'entered' or k == 'ready') and type(v) == 'number' then
                txt = txt .. ',  -- ' .. os.date('%Y-%m-%d %H:%M', v)
                out[#out + 1] = ('  %s = %s'):format(k, txt)
            else
                out[#out + 1] = ('  %s = %s,'):format(k, txt)
            end
        end
    end
    out[#out + 1] = '}'
    return table.concat(out, '\n') .. '\n'
end

local function read_log(name)
    local path = cache_dir .. name .. '.lua'
    if not windower.file_exists(path) then return nil end
    local ok, st = pcall(dofile, path)
    if ok and type(st) == 'table' then st.excess = st.excess or 0; return st end
    return nil
end

local function save()
    if not char_name or not state then return end
    if not windower.dir_exists(cache_dir) then windower.create_dir(cache_dir) end
    local f = io.open(cache_dir .. char_name .. '.lua', 'w')
    if f then f:write(serialize(state)); f:close() end
end

local function refresh_char()
    local info = windower.ffxi.get_info()
    local p = info.logged_in and windower.ffxi.get_player()
    local name = p and p.name
    if name and name ~= char_name then
        char_name = name
        state = read_log(name) or new_state()
    elseif not name then
        char_name, state = nil, nil
    end
end

local function in_rakaznar()
    local z = res.zones[windower.ffxi.get_info().zone]
    return z and (z.en or z.english or ''):find("Ra'Kaznar", 1, true) ~= nil
end

-- Ruspix excess hours right now (capped), for a state table
local function ruspix_now(st, now)
    local h = st.excess or 0
    if st.ready and now > st.ready then h = h + (now - st.ready) / 3600 end
    return math.min(RUSPIX_FULL, h)
end

-----------------------------------------------------------------------
-- Watch the key items
-----------------------------------------------------------------------
local last_count = 0

local function check()
    refresh_char()
    if not state then return end
    local list = windower.ffxi.get_key_items()
    if type(list) ~= 'table' then return end
    local have, n = {}, 0
    for _, id in ipairs(list) do have[id] = true; n = n + 1 end
    -- right after login / a reload the list may still be arriving: look again a bit later
    if last_count == 0 then
        last_count = n
        coroutine.schedule(check, 10)
        return
    end
    -- a much shorter list than before = still loading after a zone: don't trust it
    if last_count > 20 and n < last_count * 0.9 then return end
    last_count = n
    local now = os.time()
    local shiny, changed = have[KI_SHINY] == true, false

    if state.shiny == true and not shiny and in_rakaznar() then
        -- shiny plate used: entered Sortie
        if state.ready and now > state.ready then
            state.excess = math.min(RUSPIX_FULL, (state.excess or 0) + (now - state.ready) / 3600)
        end
        state.entered = now
        state.ready = now + READY_SECS
        changed = true
        windower.add_to_chat(COLOR.info, ('findAll: Sortie entered - shiny Ra\'Kaznarian plate again %s.'):format(os.date('%a %H:%M', state.ready)))
    elseif state.shiny == false and shiny then
        if state.entered and now < state.entered + READY_SECS - EARLY_SLACK then
            -- shiny plate before the 20 h: Ruspix's plate was traded
            state.excess = 0
            state.known = true
            state.ready = now
            windower.add_to_chat(COLOR.info, 'findAll: Ruspix\'s plate traded - its count starts again from 0.')
        elseif not state.ready or state.ready > now then
            state.ready = now
        end
        changed = true
    elseif state.shiny == nil and shiny then
        -- first time findAll sees this character: able to enter from now (at least)
        state.ready = state.ready or now
        changed = true
    end
    for _, k in ipairs({ { 'shiny', KI_SHINY }, { 'dull', KI_DULL }, { 'ruspix', KI_RUSPIX } }) do
        local v = have[k[2]] == true
        if state[k[1]] ~= v then state[k[1]] = v; changed = true end
    end
    if changed then save() end
end

local pending = false
local function schedule_check(delay)
    if pending then return end
    pending = true
    coroutine.schedule(function() pending = false; check() end, delay or 3)
end

windower.register_event('incoming chunk', function(id)
    if id == 0x055 then schedule_check(3) end   -- key item log
end)
windower.register_event('login', function() last_count = 0; schedule_check(10) end)
windower.register_event('logout', function() char_name, state, last_count = nil, nil, 0 end)
windower.register_event('zone change', function() schedule_check(8) end)
refresh_char()
schedule_check(5)

-----------------------------------------------------------------------
-- Output
-----------------------------------------------------------------------
local function dur(secs)
    secs = math.max(0, math.floor(secs))
    local d, h, m = math.floor(secs / 86400), math.floor(secs % 86400 / 3600), math.floor(secs % 3600 / 60)
    if d > 0 then return ('%dd %dh'):format(d, h) end
    if h > 0 then return ('%dh %02dm'):format(h, m) end
    return ('%dm'):format(m)
end
local function when(t) return os.date('%a %H:%M', t) end

-- lines for one character. st = platelog state (may be nil), kis = key item set from data/ (may be nil)
local function lines_for(name, st, kis)
    local now = os.time()
    local has_shiny = (st and st.shiny) or (kis and kis[tostring(KI_SHINY)] ~= nil)
    local has_ruspix = (st and st.ruspix) or (kis and kis[tostring(KI_RUSPIX)] ~= nil)
    local has_dull = (st and st.dull) or (kis and kis[tostring(KI_DULL)] ~= nil)
    if not (has_shiny or has_ruspix or has_dull) then return nil end
    local out = {}
    -- shiny plate
    local s
    if has_shiny then
        s = c(COLOR.ok, 'have it')
    elseif st and st.ready and st.ready <= now then
        s = c(COLOR.ok, 'ready ' .. dur(now - st.ready) .. ' ago') .. c(COLOR.info, ' - get it at the Diaphanous Transposer')
    elseif st and st.ready then
        s = c(COLOR.wait, 'ready in ' .. dur(st.ready - now)) .. c(COLOR.dim, ' (' .. when(st.ready) .. ')')
    else
        s = c(COLOR.dim, 'not known yet - //find plates entered <time ago>')
    end
    if st and st.entered then s = s .. c(COLOR.dim, '  [entered Sortie ' .. when(st.entered) .. ']') end
    out[#out + 1] = c(COLOR.info, "Shiny Ra'Kaznarian plate: ") .. s
    -- Ruspix's plate
    if has_ruspix then
        local r
        if st and (st.ready or (st.excess or 0) > 0) then
            local h = ruspix_now(st, now)
            if h >= RUSPIX_FULL then
                r = c(COLOR.full, 'FULL') .. c(COLOR.info, ' - trade it to Ruspix (Leafallia) for a shiny plate')
            else
                r = c(COLOR.wait, ('%s%.1f / %d excess hours'):format(st.known and '' or 'at least ', h, RUSPIX_FULL))
                local left = (RUSPIX_FULL - h) * 3600
                local start = (st.ready and st.ready > now) and st.ready or now
                r = r .. c(COLOR.dim, (' - full in %s (%s) if you don\'t enter Sortie'):format(dur(start + left - now), when(start + left)))
            end
        else
            r = c(COLOR.dim, 'count not known yet - //find plates ruspix <hours>')
        end
        out[#out + 1] = c(COLOR.info, "Ruspix's plate: ") .. r
    end
    return out
end


-- Timer block for one character (target) or every character (nil).
local function show(target)
    check()
    local names, seen = {}, {}
    local function add(n) if not seen[n] then seen[n] = true; names[#names + 1] = n end end
    if char_name then add(char_name) end
    for _, dir in ipairs({ cache_dir, windower.addon_path .. 'data/' }) do
        if windower.dir_exists(dir) then
            for _, f in ipairs(windower.get_dir(dir) or {}) do
                local n = f:match('^(.+)%.lua$')
                if n then add(n) end
            end
        end
    end
    local printed = false
    for _, n in ipairs(names) do
        if not target or n:lower() == target:lower() then
            local st = (n == char_name) and state or read_log(n)
            local kis
            if n ~= char_name or not st then
                local ok, d = pcall(dofile, windower.addon_path .. 'data/' .. n .. '.lua')
                kis = ok and type(d) == 'table' and d['key items'] or nil
            end
            local lines = lines_for(n, st, kis)
            if lines then
                if not printed then windower.add_to_chat(COLOR.header, 'findAll: Sortie plates'); printed = true end
                for i, l in ipairs(lines) do
                    windower.add_to_chat(COLOR.info, '  ' .. (i == 1 and c(COLOR.header, n .. ': ') or (' '):rep(#n + 2)) .. l)
                end
            end
        end
    end
    if not printed then
        windower.add_to_chat(COLOR.err, ("findAll: no Sortie plates on %s."):format(target or 'any character'))
    end
end

-- //find plates [entered <time ago> | ruspix <hours|full>]. true if handled.
local function parse_ago(s)
    s = s:lower()
    if s == 'now' or s == '0' then return 0 end
    local total, any = 0, false
    for n, u in s:gmatch('(%d+%.?%d*)%s*([dhm])') do
        total = total + tonumber(n) * (u == 'd' and 86400 or u == 'h' and 3600 or 60)
        any = true
    end
    if not any and tonumber(s) then return tonumber(s) * 3600 end
    return any and total or nil
end

function pt.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local a1, a2 = args[i] and args[i]:lower(), args[i + 1] and args[i + 1]:lower()
    if a1 ~= 'plates' then return false end
    if a2 ~= 'entered' and a2 ~= 'ruspix' then
        if a2 then
            windower.add_to_chat(COLOR.err, 'findAll: //find plates, //find plates entered <time ago>, //find plates ruspix <hours|full>')
        else
            show(target)
        end
        return true
    end
    refresh_char()
    if not state then windower.add_to_chat(COLOR.err, 'findAll: log in first.'); return true end
    local rest = table.concat({ select(i + 2, ...) }, '')
    local now = os.time()
    if a2 == 'entered' then
        local ago = parse_ago(rest)
        if not ago then windower.add_to_chat(COLOR.err, 'findAll: //find plates entered <time ago>, e.g. 5h, 5h30m, 90m, now'); return true end
        if state.ready and now > state.ready and (now - ago) > state.ready then
            state.excess = math.min(RUSPIX_FULL, (state.excess or 0) + ((now - ago) - state.ready) / 3600)
        end
        state.entered = now - ago
        state.ready = state.entered + READY_SECS
        save()
        windower.add_to_chat(COLOR.info, ("findAll: Sortie entry saved (%s) - shiny Ra'Kaznarian plate %s."):format(
            when(state.entered), state.ready <= now and 'ready now' or ('in ' .. dur(state.ready - now) .. ', ' .. when(state.ready))))
    else
        local h = rest == 'full' and RUSPIX_FULL or tonumber(rest)
        if not h or h < 0 or h > RUSPIX_FULL then windower.add_to_chat(COLOR.err, "findAll: //find plates ruspix <0-100> or full"); return true end
        state.excess = h
        state.known = true
        if state.ready and state.ready < now then state.ready = now end
        if not state.ready then state.ready = now end
        save()
        windower.add_to_chat(COLOR.info, ("findAll: Ruspix's plate set to %.1f / %d excess hours."):format(h, RUSPIX_FULL))
    end
    return true
end

return pt

--[[ Changelog (platetimer.lua)
  1.0 (findAll 2.3.0) - Sortie plate timers after an item search that matches the plates
                        (//find plate, //find ruspix, //findall plate): shiny Ra'Kaznarian plate
                        ready time (20 h after entering Sortie) and Ruspix's plate excess hours
                        (100 to fill). Entry / Ruspix trade detected from key items (0x055),
                        saved in findAll/platelog/<Name>.lua. //find plate entered <time ago>,
                        //find plate ruspix <hours|full> to set them by hand.
  1.1 (findAll 2.4.0) - Own command: //find plates / //findall plates (no longer added to an item
                        search). Setters are now //find plates entered ... / //find plates ruspix ...
]]
