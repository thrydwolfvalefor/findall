--[[
update.lua - findAll module: //find update (download the newest findAll from GitHub and reload)

  //find update            newer version on GitHub? download it, install it, reload findAll.
  //find update check      only say which version GitHub has.
  //find update force      install GitHub's version even if it is the same or older
                           (repair a broken install).
  //find update previous   go back to the release before yours.
  //find update 2.0.0      install that exact version.
  //find update list       the versions you can pick.
  (//findall update ... works the same.)

  Repo: https://github.com/thrydwolfvalefor/findall
    main          - the newest release.
    v<version>    - a branch (or tag / GitHub Release) per release, e.g. v2.0.0.

  What it does:
    1. Reads manifest.txt: "version=X" plus one "file=<name> <bytes>" line per file.
    2. Downloads every file into memory and checks it: exact size, .lua files must compile,
       findAll.lua must carry the manifest's version (GitHub's raw files are cached for a few
       minutes after a release - an old copy is refused, try again later).
    3. Only then writes: each file it replaces is first copied to
       backup/<name> v<old> pre-update <date time>.<ext>. If a write fails, every file already
       written is put back.
    4. Reloads findAll; afterwards one line says "Updated and reloaded - findAll vX (was vY)."

  Never touched: data/ (your item lists and settings), questlog/, titlelog/, currlog/, backup/,
  releases/ - only plain file names in the addon folder can be written.
  The download blocks the game for a few seconds (questdata.lua / kidata.lua are ~0.5 MB each;
  15 s timeout per file).
]]

local M = { version = '1.0.1' }

local REPO_RAW = 'https://raw.githubusercontent.com/thrydwolfvalefor/findall/'
local BRANCH = 'main'
local VERSION_LIST_URLS = {
    'https://api.github.com/repos/thrydwolfvalefor/findall/branches?per_page=100',
    'https://api.github.com/repos/thrydwolfvalefor/findall/tags?per_page=100',
}
local MIN_VERSION = '2.0.0'        -- the first release published on GitHub
local MAIN_FILE = 'findAll.lua'
local TIMEOUT_SECONDS = 15
local NOTIFY_FILE = 'update_notify.txt'

local COLOR = { info = 207, ok = 158, err = 167 }
local function say(s) windower.add_to_chat(COLOR.info, 'findAll: ' .. s) end
local function err(s) windower.add_to_chat(COLOR.err, 'findAll: ' .. s) end

-- Plain file names only (no folders, no ..), known kinds of file.
local function is_safe_name(name)
    if name == '' or name:find('[/\\:]') or name:find('%.%.') or name:sub(1, 1) == '.' then return false end
    local n = name:lower()
    return n:match('%.lua$') or n:match('%.md$') or n:match('%.txt$') or n == 'license'
end

local function path(name) return windower.addon_path .. name end

local function read_file(p)
    local f = io.open(p, 'rb')
    if not f then return nil end
    local s = f:read('*a')
    f:close()
    return s
end

local function write_file(p, content)
    local f, e = io.open(p, 'wb')
    if not f then return false, e end
    local ok, werr = f:write(content)
    f:close()
    if not ok then return false, werr end
    return true
end

-- "1.20261204" vs "2.0.0" -> -1 / 0 / 1
local function ver_cmp(a, b)
    local pa, pb = {}, {}
    for n in tostring(a):gmatch('%d+') do pa[#pa + 1] = tonumber(n) end
    for n in tostring(b):gmatch('%d+') do pb[#pb + 1] = tonumber(n) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y and -1 or 1 end
    end
    return 0
end

-- HTTPS GET with Windower's LuaSec. Returns the body, or nil + error.
local function http_get(url)
    local ok_https, https = pcall(require, 'ssl.https')
    if not ok_https or not https then
        return nil, 'LuaSec (ssl.https) is not available in this Windower install'
    end
    local ltn12 = require('ltn12')
    pcall(function() https.TIMEOUT = TIMEOUT_SECONDS end)
    pcall(function() require('socket.http').TIMEOUT = TIMEOUT_SECONDS end)
    local chunks = {}
    local full = url .. (url:find('?', 1, true) and '&' or '?') .. 't=' .. os.time()
    local ok, r1, code = pcall(https.request, {
        url = full,
        sink = ltn12.sink.table(chunks),
        protocol = 'any',
        options = 'all',
        verify = 'none',
        headers = { ['Cache-Control'] = 'no-cache', ['User-Agent'] = 'findAll-Windower' },
    })
    if not ok then return nil, tostring(r1) end
    if r1 == nil then return nil, tostring(code) end
    if code ~= 200 then return nil, 'HTTP ' .. tostring(code) end
    return table.concat(chunks)
end

local function parse_manifest(text)
    local m = { files = {} }
    for line in (text .. '\n'):gmatch('([^\r\n]*)\r?\n') do
        local v = line:match('^%s*version%s*=%s*([%d%.]+)%s*$')
        if v then m.version = v end
        local name, size = line:match('^%s*file%s*=%s*(.-)%s+(%d+)%s*$')
        if name then m.files[#m.files + 1] = { name = name, size = tonumber(size) } end
    end
    if not m.version then return nil, 'manifest.txt has no version line' end
    if #m.files == 0 then return nil, 'manifest.txt lists no files' end
    return m
end

local function backup_name(name, old_ver)
    local stem, ext = name:match('^(.*)(%.[^%.]+)$')
    if not stem then stem, ext = name, '' end
    return 'backup/' .. stem .. ' v' .. old_ver .. ' pre-update ' .. os.date('%Y-%m-%d %H%M') .. ext
end

local function ensure_dir(rel)
    local full = windower.addon_path .. rel
    local exists = false
    pcall(function() exists = windower.dir_exists(full) end)
    if not exists then pcall(windower.create_dir, full) end
end

-- Released versions on GitHub (branches / tags v<version>), newest first.
local function fetch_versions()
    local list, seen, read_any, last_err = {}, {}, false, nil
    for _, url in ipairs(VERSION_LIST_URLS) do
        local body, e = http_get(url)
        if body then
            read_any = true
            for name in body:gmatch('"name"%s*:%s*"v(%d+%.[%d%.]*%d)"') do
                if not seen[name] and ver_cmp(name, MIN_VERSION) >= 0 then
                    seen[name] = true
                    list[#list + 1] = name
                end
            end
        else
            last_err = e
        end
    end
    if not read_any then return nil, last_err end
    table.sort(list, function(a, b) return ver_cmp(a, b) > 0 end)
    return list
end

local function pick_version(want)
    local list, e = fetch_versions()
    if not list then return nil, 'could not read the version list from GitHub (' .. tostring(e) .. ')' end
    if #list == 0 then return nil, 'GitHub has no release versions yet' end
    local current = _addon.version
    if want == 'previous' then
        for _, v in ipairs(list) do
            if ver_cmp(v, current) < 0 then return v end
        end
        return nil, 'no release older than v' .. current .. ' to go back to (oldest you can pick: v' .. list[#list] .. ')'
    end
    for _, v in ipairs(list) do
        if v == want then return v end
    end
    if ver_cmp(want, MIN_VERSION) < 0 then
        return nil, 'v' .. want .. ' is older than v' .. MIN_VERSION .. ', the first version with //find update'
    end
    return nil, 'no release v' .. want .. ' on GitHub. Versions: ' .. table.concat(list, ', ')
end

local function do_update(mode, ref, pinned)
    local current = _addon.version
    local base = REPO_RAW .. ref .. '/'
    say('Update: checking GitHub (thrydwolfvalefor/findall, ' .. ref .. ')...')
    local text, e = http_get(base .. 'manifest.txt')
    if not text then err('Update: could not read manifest.txt from GitHub (' .. tostring(e) .. ').'); return end
    local man, perr = parse_manifest(text)
    if not man then err('Update: ' .. perr .. '.'); return end
    local cmp = ver_cmp(man.version, current)
    if pinned then
        if cmp == 0 and mode ~= 'force' then
            say('Update: you already have v' .. current .. '. //find update force ' .. man.version .. ' reinstalls it.')
            return
        end
        say('Update: installing v' .. man.version .. ' (you have v' .. current .. ').')
    elseif mode == 'check' then
        if cmp > 0 then
            say('Update: v' .. man.version .. ' is on GitHub (you have v' .. current .. '). //find update installs it.')
        elseif cmp == 0 then
            say('Update: you have the newest version (v' .. current .. ').')
        else
            say('Update: GitHub has v' .. man.version .. ', older than yours (v' .. current .. ').')
        end
        return
    elseif cmp <= 0 and mode ~= 'force' then
        say('Update: already up to date (v' .. current .. (cmp < 0 and (', GitHub has v' .. man.version) or '') .. '). //find update force installs GitHub\'s copy anyway.')
        return
    end

    -- Download and check everything before writing anything.
    local downloads = {}
    for _, f in ipairs(man.files) do
        if not is_safe_name(f.name) then
            err('Update: manifest.txt names an unexpected file "' .. f.name .. '" - update cancelled, nothing changed.')
            return
        end
        local body, derr = http_get(base .. f.name)
        if not body then err('Update: could not download ' .. f.name .. ' (' .. tostring(derr) .. ') - nothing changed.'); return end
        if #body ~= f.size then
            err('Update: ' .. f.name .. ' is ' .. #body .. ' bytes, manifest says ' .. f.size ..
                ' - GitHub may still be serving an older copy. Nothing changed; try again in a few minutes.')
            return
        end
        if f.name:lower():match('%.lua$') then
            local chunk, cerr = loadstring(body, f.name)
            if not chunk then err('Update: ' .. f.name .. ' does not compile (' .. tostring(cerr) .. ') - nothing changed.'); return end
        end
        if f.name == MAIN_FILE and not body:find("_addon.version = '" .. man.version .. "'", 1, true) then
            err('Update: GitHub\'s findAll.lua is not v' .. man.version .. ' yet (cached copy). Nothing changed; try again in a few minutes.')
            return
        end
        downloads[#downloads + 1] = { name = f.name, body = body }
    end
    local has_main = false
    for _, d in ipairs(downloads) do if d.name == MAIN_FILE then has_main = true end end
    if not has_main then err('Update: manifest.txt has no findAll.lua - nothing changed.'); return end

    -- Back up, then write. A failed write puts back what was written.
    ensure_dir('backup')
    local written, changed = {}, 0
    local function roll_back()
        for _, w in ipairs(written) do
            if w.old then write_file(path(w.name), w.old) else os.remove(path(w.name)) end
        end
        err('Update: cancelled - ' .. #written .. ' file(s) already written were put back.')
    end
    for _, d in ipairs(downloads) do
        local old = read_file(path(d.name))
        if old ~= d.body then
            if old then
                local bn = backup_name(d.name, current)
                local ok, berr = write_file(path(bn), old)
                if not ok then err('Update: could not back up ' .. d.name .. ' to ' .. bn .. ' (' .. tostring(berr) .. ').'); roll_back(); return end
            end
            local ok, werr = write_file(path(d.name), d.body)
            if not ok then err('Update: could not write ' .. d.name .. ' (' .. tostring(werr) .. ').'); roll_back(); return end
            written[#written + 1] = { name = d.name, old = old }
            changed = changed + 1
        end
    end

    say('Update: downloaded v' .. man.version .. ' (' .. changed .. ' file(s) changed, old copies in backup/) - reloading...')
    write_file(path(NOTIFY_FILE), current)
    coroutine.schedule(function() windower.send_command('lua r findall') end, 0.5)
end

-- args = the words after "update"
function M.command(args)
    local sub, want = '', nil
    for _, a in ipairs(args) do
        a = tostring(a):lower()
        if a == 'help' then
            say('//find update - install the newest findAll from GitHub and reload. check = only compare versions; force = install even if not newer; previous = back to the release before yours; <version> = that release; list = versions you can pick. data/, questlog/, titlelog/ and currlog/ are never touched.')
            return
        elseif a == 'list' or a == 'versions' then
            local list, e = fetch_versions()
            if not list then err('Update: could not read the version list from GitHub (' .. tostring(e) .. ').')
            elseif #list == 0 then say('Update: no release versions on GitHub yet.')
            else say('Update: versions you can pick (newest first): ' .. table.concat(list, ', ') .. '. You have v' .. _addon.version .. '.') end
            return
        elseif a == 'check' or a == 'force' then
            sub = a
        elseif a == 'previous' or a == 'prev' or a == 'back' then
            want = 'previous'
        elseif a:match('^v?%d+%.[%d%.]*%d$') then
            want = a:gsub('^v', '')
        else
            err('Update: unknown option "' .. a .. '" - use //find update [check|force|previous|<version>|list].')
            return
        end
    end
    if want and sub == 'check' then err('Update: check compares with the newest release - use //find update list to see the versions.'); return end
    local ok, e
    if want then
        local v, why = pick_version(want)
        if not v then err('Update: ' .. why .. '.'); return end
        ok, e = pcall(do_update, sub, 'v' .. v, true)
    else
        ok, e = pcall(do_update, sub, BRANCH)
    end
    if not ok then err('Update: failed (' .. tostring(e) .. ') - nothing was reloaded.') end
end

-- Returns true if the command was //find update (and handled it).
function M.handle(...)
    local args = {...}
    local i = 1
    while args[i] and args[i]:match('^[:!]') do i = i + 1 end
    if not args[i] or args[i]:lower() ~= 'update' then return false end
    local rest = {}
    for j = i + 1, #args do rest[#rest + 1] = args[j] end
    M.command(rest)
    return true
end

-- After an update's reload: one line saying what changed.
do
    local old = read_file(path(NOTIFY_FILE))
    if old then
        os.remove(path(NOTIFY_FILE))
        old = old:match('^%s*(.-)%s*$')
        coroutine.schedule(function()
            windower.add_to_chat(COLOR.ok, 'findAll: Updated and reloaded - findAll v' .. _addon.version .. (old ~= '' and (' (was v' .. old .. ')') or '') .. '.')
        end, 1)
    end
end

return M

--[[ Changelog (update.lua)
  1.0.0 (findAll 1.20261205) - //find update [check|force|previous|<version>|list] from
                               github.com/thrydwolfvalefor/findall (main + v<version> branches).
                               manifest.txt size / compile / version checks, backups to backup/,
                               roll back on a failed write, reload + "Updated and reloaded" line.
  1.0.1 (findAll 2.0.0)      - first GitHub release is v2.0.0 (versions are no longer dates).
]]
