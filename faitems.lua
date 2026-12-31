-- =====================================================================
-- faitems.lua - findAll module (NEW in findAll 2.7.0 - the memory release)
--
-- Item names, gear fields and examine text WITHOUT Windower's res.items
-- and res.item_descriptions in memory.
--
-- Before 2.7.0 findAll touched res.items at load (storage slip names) and
-- res.item_descriptions after every item update (gear log), so both stayed
-- in memory for as long as findAll was loaded: all ~23,800 items with
-- English + Japanese names and texts, about 25 MB + 10 MB of Lua tables.
--
-- Here the items live on disk instead, in two files under findAll/data/:
--   fa_items.dat  one fixed-size line per item id:
--                 id, name, long name, category, level, item level,
--                 superior level, jobs bits, slots bits, examine-text offset
--                 and length - so an id is one seek + one small read.
--   fa_desc.dat   the English examine texts, back to back.
-- Both are built from Windower's res/items.lua and res/item_descriptions.lua
-- the first time (a second or two, once) and again whenever either of
-- those files changes size (a Windower resources update). Recently used
-- items stay in a small cache (cleared past CACHE_MAX, and by findAll
-- after each search / item update).
--
-- Use (works like res.items for what findAll needs):
--   ITEMS[id]          -> {id, en, enl, name, name_log, english, english_log,
--                          category, level, item_level, superior_level,
--                          jobs, slots, type} or nil
--   ITEMS.desc(id)     -> English examine text (with \n line breaks) or nil
--   ITEMS.ids_matching(fn) -> list of ids whose name or long name passes fn
--   ITEMS.clear() / ITEMS.close()
--
-- To go back to the old behaviour, see "Rolling back" in README.md
-- (//find update 2.6.0).
-- =====================================================================

local M = {}

local WPATH = (windower and windower.windower_path) or ''
local APATH = (windower and windower.addon_path) or ''
M.RES_ITEMS = WPATH .. 'res/items.lua'
M.RES_DESC  = WPATH .. 'res/item_descriptions.lua'
M.DAT_FILE  = APATH .. 'data/fa_items.dat'
M.DESC_FILE = APATH .. 'data/fa_desc.dat'
local REC = 160             -- bytes per item line (longest is ~110)
local MAGIC = 'FAITEMS2'   -- 2.7.1: with the item type
local CACHE_MAX = 400

local cache, cache_n = {}, 0
local fh, dh = nil, nil     -- open read handles (items, descriptions)
local max_id = 0

local function say_err(msg)
    if windower and windower.add_to_chat then windower.add_to_chat(167, 'findAll items: [ERROR] ' .. tostring(msg)) end
end

local function file_size(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local n = f:seek('end')
    f:close()
    return n
end

local function clean(v)
    return (tostring(v or ''):gsub('[\t\r\n]', ' '))
end

local function pad(line)
    if #line > REC - 1 then line = line:sub(1, REC - 1) end
    return line .. string.rep(' ', REC - 1 - #line) .. '\n'
end

local function load_res(path)
    local chunk = loadfile(path)
    if not chunk then return nil end
    local ok, t = pcall(chunk)
    chunk = nil
    if not ok or type(t) ~= 'table' then return nil end
    return t
end

-- 2.7.2: the finished .tmp takes the place of the old file. Windows refuses to delete or rename over a
-- file that is still open somewhere (the findAll before a reload), but lets it be written: then the
-- content goes into the old file. Returns true when the new content is there.
local function put_in_place(tmp, path)
    os.remove(path)
    if os.rename(tmp, path) then return true end
    local f = io.open(tmp, 'rb')
    if not f then return false end
    local data = f:read('*a')
    f:close()
    local w = io.open(path, 'wb')
    if not w then return false end
    local ok = w:write(data)
    w:close()
    os.remove(tmp)
    return ok and true or false
end

-- Builds both .dat files. The big res tables exist only inside this
-- function, one after the other, and are collected before it returns.
function M.build()
    M.close()
    local isize, dsize = file_size(M.RES_ITEMS), file_size(M.RES_DESC)
    if not isize then return false, 'cannot read ' .. M.RES_ITEMS end

    -- 1) examine texts -> fa_desc.dat, remembering offset / length per id
    local doff, dlen = {}, {}
    local d = dsize and load_res(M.RES_DESC)
    local dtmp = M.DESC_FILE .. '.tmp'
    local df = io.open(dtmp, 'wb')
    if not df then return false, 'cannot write ' .. dtmp end
    local pos = 0
    if d then
        local ids = {}
        for id, r in pairs(d) do
            if type(id) == 'number' and type(r) == 'table' and type(r.en) == 'string' and r.en ~= '' then ids[#ids + 1] = id end
        end
        table.sort(ids)
        local buf = {}
        for i, id in ipairs(ids) do
            local text = d[id].en:gsub('\r', '')
            buf[#buf + 1] = text
            doff[id], dlen[id] = pos, #text
            pos = pos + #text
            if #buf >= 500 then df:write(table.concat(buf)) buf = {} end
        end
        df:write(table.concat(buf))
        d, ids, buf = nil, nil, nil
        collectgarbage('collect')
    end
    df:close()

    -- 2) items -> fa_items.dat
    local t = load_res(M.RES_ITEMS)
    if not t then os.remove(dtmp) return false, 'res/items.lua did not load' end
    local top = 0
    for id in pairs(t) do
        if type(id) == 'number' and id < 65535 and id > top then top = id end
    end
    local tmp = M.DAT_FILE .. '.tmp'
    local f = io.open(tmp, 'wb')
    if not f then t = nil collectgarbage('collect') os.remove(dtmp) return false, 'cannot write ' .. tmp end
    f:write(pad(table.concat({MAGIC, isize, dsize or 0, top}, '\t')))
    local buf, n = {}, 0
    for id = 1, top do
        local r = t[id]
        if type(r) == 'table' and r.en then
            buf[#buf + 1] = pad(table.concat({id, clean(r.en), clean(r.enl or r.en), clean(r.category),
                tonumber(r.level) or 0, tonumber(r.item_level) or 0, tonumber(r.superior_level) or 0,
                tonumber(r.jobs) or 0, tonumber(r.slots) or 0, doff[id] or -1, dlen[id] or 0, tonumber(r.type) or 0}, '\t'))
        else
            buf[#buf + 1] = pad('')
        end
        n = n + 1
        if n >= 1000 then f:write(table.concat(buf)) buf, n = {}, 0 end
    end
    f:write(table.concat(buf))
    f:close()
    t, buf, doff, dlen = nil, nil, nil, nil
    local done = put_in_place(dtmp, M.DESC_FILE) and put_in_place(tmp, M.DAT_FILE)
    collectgarbage('collect')
    if not done then return false, 'cannot replace ' .. M.DAT_FILE end
    return true
end

local function header(f)
    local head = f and f:read(REC) or ''
    local magic, isize, dsize, top = head:match('^(%S+)\t(%d+)\t(%d+)\t(%d+)')
    return magic, tonumber(isize), tonumber(dsize), tonumber(top)
end

-- Opens the .dat files, building them when missing or out of date.
-- 2.7.2: one try. In 2.7.1 a file that could not be replaced was built again for every single
-- item looked up, which froze the game for minutes (Shadowhammer, 12-31 13:13).
local broken = false
local function ensure()
    if fh then return true end
    if broken then return false end
    local f = io.open(M.DAT_FILE, 'rb')
    local magic, isize, dsize, top = header(f)
    if not f or magic ~= MAGIC or isize ~= file_size(M.RES_ITEMS) or dsize ~= (file_size(M.RES_DESC) or 0)
        or not file_size(M.DESC_FILE) then
        if f then f:close() end
        local ok, err = M.build()
        if not ok then broken = true say_err(tostring(err) .. ' - item names are off until findAll is reloaded.') return false end
        f = io.open(M.DAT_FILE, 'rb')
        magic, isize, dsize, top = header(f)
        if not f or magic ~= MAGIC then
            if f then f:close() end
            broken = true
            say_err('the item file is not right after building it - item names are off until findAll is reloaded.')
            return false
        end
    end
    fh = f
    dh = io.open(M.DESC_FILE, 'rb')
    max_id = top or 0
    return true
end

local function parse(line)
    local id, en, enl, cat, lv, il, su, jobs, slots, doff, dlen, typ =
        line:match('^(%d+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(%d+)\t(%d+)\t(%d+)\t(%d+)\t(%d+)\t(%-?%d+)\t(%d+)\t(%d+)')
    if not id then return nil end
    return {id = tonumber(id), en = en, enl = enl, name = en, name_log = enl, english = en, english_log = enl,
        category = cat, level = tonumber(lv), item_level = tonumber(il), superior_level = tonumber(su),
        jobs = tonumber(jobs), slots = tonumber(slots), doff = tonumber(doff), dlen = tonumber(dlen), type = tonumber(typ)}
end

function M.get(id)
    id = tonumber(id)
    if not id then return nil end
    local c = cache[id]
    if c ~= nil then return c or nil end
    if not ensure() or id < 1 or id > max_id then return nil end
    fh:seek('set', id * REC)
    local r = parse(fh:read(REC) or '')
    if cache_n >= CACHE_MAX then cache, cache_n = {}, 0 end
    cache[id] = r or false
    cache_n = cache_n + 1
    return r
end

function M.desc(id)
    local r = M.get(id)
    if not r or not dh or r.doff < 0 or r.dlen == 0 then return nil end
    dh:seek('set', r.doff)
    return dh:read(r.dlen)
end

-- Every id whose name or long name passes fn(name). Reads the file in
-- 160 KB pieces and keeps no item tables (used by the on-screen tracker).
function M.ids_matching(fn)
    local out = {}
    if not ensure() then return out end
    fh:seek('set', REC)
    while true do
        local data = fh:read(REC * 1024)
        if not data or data == '' then break end
        for line in data:gmatch('[^\n]+') do
            local id, en, enl = line:match('^(%d+)\t([^\t]*)\t([^\t]*)\t')
            if id and (fn(en) or (enl ~= en and fn(enl))) then out[#out + 1] = tonumber(id) end
        end
    end
    return out
end

-- false = no item file: nothing should be saved from what the lookups say
function M.ready() return ensure() end

function M.clear()
    cache, cache_n = {}, 0
end

function M.close()
    if fh then fh:close() fh = nil end
    if dh then dh:close() dh = nil end
    M.clear()
end

return setmetatable(M, {__index = function(_, k)
    if type(k) == 'number' then return M.get(k) end
    return nil
end})
