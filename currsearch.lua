--[[
currsearch.lua - currency lookup for findAll

  //find cur <words>          currencies whose name contains every word, e.g. //find cur acco
  //find currency <words>     same (also: currencies)
  //find cur                  every currency you have (non-zero) on the character you're on
  //findall cur <words>       same, for every character with a saved currency log (+ total)
  //findall :Name cur ...     one specific (other) character
  //find <words>              a normal item search also lists matching currencies at the end,
                              e.g. //find accolades   //find fire crystal

  Words are partial and case-insensitive: "acco" finds Unity Accolades, "spark" Sparks of Eminence.
  Short names also work: soe, ua, cp, gp, is, an, ap, rp.
  Flags:
    -zero / -all   also show currencies that are 0
    -wiki          copy the BG-Wiki link of the first result to the clipboard

  Values come from the two Currencies menus (packets 0x113 and 0x118). findAll asks the server for
  both once a few seconds after login and again when you search on that character (at most every
  20s), and also catches them whenever you open the Currencies menu yourself. Each character is
  saved to findAll/currlog/<Name>.lua, so //findall shows mules you aren't logged in on.
]]

local cs = {}

local packets = require('packets')

local COLOR = { name=207, value=158, zero=160, header=207, info=8, err=167, dim=160 }
local MAX_LINES = 60
local REFRESH_AGE = 20      -- seconds: re-ask the server if the saved values are older than this
local cache_dir = windower.addon_path .. 'currlog/'

local function c(col, s) return string.char(31, col) .. s end
local function norm(s) return (s:lower():gsub("[^%w%s%+]", ''):gsub('%s+', ' ')) end

local function commas(n)
    local s = tostring(math.floor(n))
    local neg = s:sub(1, 1) == '-'
    if neg then s = s:sub(2) end
    s = s:reverse():gsub('(%d%d%d)', '%1,'):reverse():gsub('^,', '')
    return (neg and '-' or '') .. s
end

local function age_text(t)
    if not t then return '?' end
    local d = os.time() - t
    if d < 3600 then return nil end
    if d < 86400 then return ('%dh'):format(math.floor(d / 3600)) end
    return ('%dd'):format(math.floor(d / 86400))
end

-- Short names that match a whole word (in addition to the partial-name match)
local short = {
    soe = 'Sparks of Eminence', sparks = 'Sparks of Eminence',
    ua = 'Unity Accolades', unity = 'Unity Accolades',
    is = 'Imperial Standing',
    an = 'Allied Notes',
    rp = 'Research Marks',
    gil = 'Gil',
}
local short_prefix = {
    cp = 'Conquest Points', gp = 'Guild Points', ap = 'Assault Points',
}

-- Labels to never show (unknown/junk fields)
local function wanted(label) return label:sub(1, 1) ~= '_' end

-----------------------------------------------------------------------
-- State: { v = 1, t = os.time() of last update, vals = { [label] = n } }
-----------------------------------------------------------------------
local state, char_name
local save_pending = false
local last_request = 0

local function new_state() return { v = 1, t = nil, vals = {} } end

local function serialize(st)
    local out = { 'return {', '  v = 1,', ('  t = %s,'):format(st.t and tostring(st.t) or 'nil'), '  vals = {' }
    local keys = {}
    for k in pairs(st.vals) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        out[#out + 1] = ('    [%q] = %d,'):format(k, st.vals[k])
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
    if ok and type(st) == 'table' then st.vals = st.vals or {}; return st end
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
end

local function schedule_save()
    if save_pending then return end
    save_pending = true
    coroutine.schedule(save_cache, 2)
end

local function update_gil()
    if not state then return end
    local items = windower.ffxi.get_items()
    if items and type(items.gil) == 'number' then
        if state.vals['Gil'] ~= items.gil then state.vals['Gil'] = items.gil; schedule_save() end
    end
end

local function all_states()
    local list = {}
    if char_name and state then list[1] = { name = char_name, st = state, me = true } end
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
-- Packets: ask (0x10F / 0x115 = what the Currencies menus send) and capture (0x113 / 0x118)
-----------------------------------------------------------------------
local function request()
    local info = windower.ffxi.get_info()
    if not info.logged_in then return false end
    last_request = os.clock()
    packets.inject(packets.new('outgoing', 0x10F))
    coroutine.schedule(function()
        if windower.ffxi.get_info().logged_in then packets.inject(packets.new('outgoing', 0x115)) end
    end, 0.3)
    return true
end

windower.register_event('incoming chunk', function(id, original)
    if id ~= 0x113 and id ~= 0x118 then return end
    if not state then refresh_char() end
    if not state then return end
    local ok, p = pcall(packets.parse, 'incoming', original)
    if not ok or type(p) ~= 'table' then return end
    for k, v in pairs(p) do
        if type(k) == 'string' and type(v) == 'number' and wanted(k) then
            state.vals[k] = v
        end
    end
    state.t = os.time()
    update_gil()
    schedule_save()
end)

windower.register_event('login', function()
    coroutine.schedule(function()
        refresh_char()
        request()
    end, 12)
end)
windower.register_event('logout', function()
    if save_pending then save_cache() end
    char_name = nil; state = nil
end)
refresh_char()

-----------------------------------------------------------------------
-- Matching / output
-----------------------------------------------------------------------
-- every label known on any of these characters
local function labels_of(chars)
    local set, list = {}, {}
    for _, ch in ipairs(chars) do
        for k in pairs(ch.st.vals) do
            if not set[k] then set[k] = true; list[#list + 1] = k end
        end
    end
    table.sort(list)
    return list
end

local function matches(label, terms)
    local nl = norm(label)
    for _, t in ipairs(terms) do
        local hit = nl:find(t, 1, true)
            or short[t] == label
            or (short_prefix[t] and label:sub(1, #short_prefix[t]) == short_prefix[t])
        if not hit then return false end
    end
    return true
end

local function wiki_url(label)
    local base = label:gsub(' %(.*%)$', ''):gsub(' Stored$', '')
    return 'https://www.bg-wiki.com/ffxi/' .. base:gsub(' ', '_'):gsub("'", '%%27')
end

-- Returns number of currency lines printed.
local function show(terms, flags, chars, opts)
    opts = opts or {}
    local multi = #chars > 1
    local hits = {}
    for _, label in ipairs(labels_of(chars)) do
        if matches(label, terms) then
            local per, total, nonzero = {}, 0, 0
            for _, ch in ipairs(chars) do
                local v = ch.st.vals[label]
                if v then
                    per[#per + 1] = { ch = ch, v = v }
                    total = total + v
                    if v ~= 0 then nonzero = nonzero + 1 end
                end
            end
            if nonzero > 0 or flags.zero then
                hits[#hits + 1] = { label = label, per = per, total = total, nonzero = nonzero }
            end
        end
    end

    if #hits == 0 then
        if not opts.quiet then
            if #terms > 0 then
                windower.add_to_chat(COLOR.err, ('findAll: no currencies match "%s"%s.'):format(
                    table.concat(terms, ' '), flags.zero and '' or ' (or they are all 0 - add -zero to see them)'))
            else
                windower.add_to_chat(COLOR.err, 'findAll: no currency values saved yet.')
            end
        end
        return 0
    end

    if opts.header then
        windower.add_to_chat(COLOR.header, opts.header)
    else
        local who = multi and ('%d characters'):format(#chars) or chars[1].name
        local age = not multi and age_text(chars[1].st.t)
        windower.add_to_chat(COLOR.header, ('findAll: %d currenc%s - %s%s'):format(
            #hits, #hits == 1 and 'y' or 'ies', who, age and c(COLOR.dim, ' (saved ' .. age .. ' ago)') or ''))
    end

    for i, h in ipairs(hits) do
        if i > MAX_LINES then
            windower.add_to_chat(COLOR.dim, ('  ... %d more - add words to narrow it'):format(#hits - MAX_LINES))
            break
        end
        if not multi then
            local v = h.per[1] and h.per[1].v or 0
            windower.add_to_chat(COLOR.info, ('  %s: %s'):format(c(COLOR.name, h.label), c(v ~= 0 and COLOR.value or COLOR.zero, commas(v))))
        else
            table.sort(h.per, function(a, b) return a.v > b.v end)
            local parts, zeros = {}, 0
            for _, p in ipairs(h.per) do
                if p.v ~= 0 or flags.zero then
                    local age = age_text(p.ch.st.t)
                    parts[#parts + 1] = c(COLOR.info, p.ch.name .. ' ') .. c(p.v ~= 0 and COLOR.value or COLOR.zero, commas(p.v))
                        .. (age and c(COLOR.dim, ' (' .. age .. ')') or '')
                else
                    zeros = zeros + 1
                end
            end
            local tail = ''
            if #h.per > 1 then tail = c(COLOR.info, ' | ') .. c(COLOR.header, 'Total ' .. commas(h.total)) end
            if zeros > 0 then tail = tail .. c(COLOR.dim, (' (0 on %d other%s)'):format(zeros, zeros == 1 and '' or 's')) end
            windower.add_to_chat(COLOR.info, ('  %s: %s%s'):format(c(COLOR.name, h.label),
                table.concat(parts, c(COLOR.info, ', ')), tail))
        end
    end
    if multi and not opts.header then
        windower.add_to_chat(COLOR.dim, '  (2d) = saved 2 days ago, last time you logged in on that character')
    end
    if flags.wiki then
        local url = wiki_url(hits[1].label)
        windower.copy_to_clipboard(url)
        windower.add_to_chat(COLOR.header, 'findAll: copied to clipboard - ' .. url)
    end
    return #hits
end

local function summary(chars)
    windower.add_to_chat(COLOR.header, ('findAll: currencies saved for %d characters (//findall cur <words> to search)'):format(#chars))
    for _, ch in ipairs(chars) do
        local n = 0
        for _, v in pairs(ch.st.vals) do if v ~= 0 then n = n + 1 end end
        local age = age_text(ch.st.t)
        windower.add_to_chat(COLOR.info, ('  %s: %d non-zero%s'):format(c(COLOR.name, ch.name), n,
            c(COLOR.dim, age and (' (saved ' .. age .. ' ago)') or (ch.st.t and '' or ' (never)'))))
    end
end

local function pick_chars(target)
    if not target then return all_states() end
    if char_name and state and target:lower() == char_name:lower() then
        return { { name = char_name, st = state, me = true } }
    end
    for _, ch in ipairs(all_states()) do
        if ch.name:lower() == target:lower() then return { ch } end
    end
    return nil
end

local function split_words(words)
    local terms = {}
    for _, w in ipairs(words) do
        for part in w:gmatch('%S+') do
            local n = norm(part)
            if n ~= '' then terms[#terms + 1] = n end
        end
    end
    return terms
end

local cmd_words = { cur = true, curr = true, currency = true, currencies = true, money = true }

-- Returns true if the command was a currency search (and handled it).
function cs.handle(...)
    local args = {...}
    local i, target = 1, nil
    while args[i] and args[i]:match('^[:!]') do
        if not target and args[i]:match('^:') then target = args[i]:sub(2) end
        i = i + 1
    end
    local first = args[i] and args[i]:lower()
    if not cmd_words[first] then return false end
    refresh_char()
    update_gil()

    local words, flags = {}, {}
    for j = i + 1, #args do
        local a = windower.from_shift_jis(args[j])
        local la = a:lower()
        if la == '-zero' or la == '-all' or la == '-full' then flags.zero = true
        elseif la == '-wiki' then flags.wiki = true
        elseif la == '-brief' or la == '-short' then flags.zero = false
        else words[#words + 1] = a end
    end
    local terms = split_words(words)

    local function go()
        local chars = pick_chars(target)
        if not chars or #chars == 0 then
            windower.add_to_chat(COLOR.err, ('findAll: no saved currencies for %s - log in on that character first.'):format(target or 'any character'))
            return
        end
        if #chars > 1 and #terms == 0 and not flags.zero then summary(chars); return end
        show(terms, flags, chars)
    end

    -- fresh values for the character we're on, if the search includes it
    local includes_me = char_name and (not target or target:lower() == char_name:lower())
    local stale = not state or not state.t or os.time() - state.t > REFRESH_AGE
    if includes_me and stale and os.clock() - last_request > 3 and request() then
        coroutine.schedule(go, 1.2)
    else
        go()
    end
    return true
end

-- Called after a normal item search: list currencies matching the same words (non-zero only).
-- query = the findAll query list (':Name' / '!Name' elements + one search string).
function cs.after_items(query)
    local target, excluded, text = nil, {}, nil
    local nsel = 0
    for _, q in ipairs(query) do
        local ch = q:match('^:(%a+)$')
        local ex = q:match('^!(%a+)$')
        if ch then target = ch; nsel = nsel + 1
        elseif ex then excluded[ex:lower()] = true
        else text = q end
    end
    if not text or text:find('[%*%?]') then return end
    local terms = split_words({ text })
    if #terms == 0 then return end
    for _, t in ipairs(terms) do if #t < 3 and not short[t] and not short_prefix[t] then return end end
    refresh_char()
    update_gil()
    local chars
    if nsel == 1 then chars = pick_chars(target)
    elseif nsel == 0 then chars = all_states()
    else return end
    if not chars or #chars == 0 then return end
    local kept = {}
    for _, ch in ipairs(chars) do if not excluded[ch.name:lower()] then kept[#kept + 1] = ch end end
    if #kept == 0 then return end
    show(terms, {}, kept, { quiet = true, header = 'Currencies matching "' .. text .. '":' })
end

return cs

--[[ Changelog (currsearch.lua)
  1.0 (findAll 1.20261204) - //find cur <words> / //findall cur <words> (also currency, currencies):
                             partial, case-insensitive search over every Currencies / Currencies 2
                             value (packets 0x113 / 0x118, labels from Windower's packet fields) plus Gil.
                             Asked from the server ~12s after login and on search (if older than 20s),
                             caught whenever the Currencies menu opens, saved in findAll/currlog/<Name>.lua.
                             //findall lists each character's value, a total and how old the saved value is.
                             Short names: soe/sparks, ua/unity, cp, gp, ap, is, an, rp, gil.
                             Flags: -zero (show 0 values), -wiki. A normal item search also lists
                             matching non-zero currencies at the end (//find accolades).
]]
