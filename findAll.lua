--[[
Copyright © 2013-2015, Giuliano Riccio
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

* Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.
* Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.
* Neither the name of findAll nor the
names of its contributors may be used to endorse or promote products
derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL Giuliano Riccio BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
]]

_addon.name    = 'findAll'
_addon.author  = 'Zohno'
_addon.version = '2.7.2'
_addon.commands = {'findall'}

require('chat')
require('lists')
require('logger')
require('sets')
require('tables')
require('strings')
require('pack')

file  = require('files')
slips = require('slips')
config = require('config')
texts = require('texts')
res = require('resources')
-- 2.7.0 MEMORY RELEASE: item names / gear fields / examine texts come from faitems.lua
-- (findAll/data/fa_items.dat + fa_desc.dat on disk) instead of res.items / res.item_descriptions.
-- Code before this change: backup/*.lua v2.6.0 pre-2.7.0, or //find update 2.6.0.
items_db = require('faitems')
questsearch = require('questsearch')  -- quest/mission lookup (//find quest <words>, //find mission <words>)
titlesearch = require('titlesearch')  -- title lookup (//find title <words>)
currsearch = require('currsearch')    -- currency lookup (//find cur <words>)
updater = require('update')            -- //find update (download the newest findAll from GitHub)
gearlog = require('gearlog')           -- gear + augments log (//find aug <words>, findAll/gearlog/)
potsearch = require('potsearch')       -- //find pots, //find stockup (supply counts)
platetimer = require('platetimer')     -- //find plates (Sortie plate timers, findAll/platelog/)

-- Key item examine text (generated from the game DATs; item text comes from res.item_descriptions)
-- 2.7.0: kidata.lua (476 KB) is loaded only when a -full search shows key item text, and is
-- dropped again 60 s after the last use (it used to stay loaded all the time).
kidata = nil
local kidata_token = 0
function kidata_get()
    if not kidata then
        local ok, t = pcall(dofile, windower.addon_path..'kidata.lua')
        kidata = (ok and type(t) == 'table') and t or {}
    end
    kidata_token = kidata_token + 1
    local token = kidata_token
    coroutine.schedule(function()
        if token == kidata_token then kidata = nil collectgarbage('collect') end
    end, 60)
    return kidata
end

defaults = {}
defaults.Track = ''
defaults.Tracker = {}
defaults.KeyItemDisplay = true

settings = config.load(defaults)

tracker = texts.new(settings.Track, settings.Tracker, settings)

do
    config.register(settings, function(settings)
        tracker:text(settings.Track)
        tracker:visible(settings.Track ~= '' and windower.ffxi.get_info().logged_in)
    end)

    local bag_ids = res.bags:rekey('english'):key_map(string.lower):map(table.get-{'id'})

    local variable_cache = S{}
    tracker:register_event('reload', function()
        for variable in tracker:it() do
            local bag_name, search = variable:match('(.*):(.*)')

            local bag = bag_name == 'all' and 'all' or bag_ids[bag_name:lower()]
            if not bag and bag_name ~= 'all' then
                warning('Unknown bag: %s':format(bag_name))
            else
                if not S{'$freespace', '$usedspace', '$maxspace'}:contains(search:lower()) then
                    -- 2.7.0: matched from findAll/data/fa_items.dat (was res.items:name / name_log)
                    local items = S(items_db.ids_matching(windower.wc_match-{search}))
                    items_db.clear()
                    if items:empty() then
                        warning('No items matching "%s" found.':format(search))
                    else
                        variable_cache:add({
                            name = variable,
                            bag = bag,
                            type = 'item',
                            ids = items,
                            search = search,
                        })
                    end
                else
                    variable_cache:add({
                        name = variable,
                        bag = bag,
                        type = 'info',
                        search = search,
                    })
                end
            end
        end
    end)

    do
        local update = T{}

        local search_bag = function(bag, ids)
            return bag:filter(function(item)
                return type(item) == 'table' and ids:contains(item.id)
            end):reduce(function(acc, item)
                return type(item) == 'table' and item.count + acc or acc
            end, 0)
        end

        local last_check = 0

        windower.register_event('prerender', function()
            -- 2.7.0: nothing tracked (settings Track is empty) = no work and no garbage
            if next(variable_cache) == nil then
                return
            end
            if os.clock() - last_check < 0.25 then
                return
            end
            last_check = os.clock()

            local items = T{}
            for variable in variable_cache:it() do
                if variable.type == 'info' then
                    local info
                    if variable.bag == 'all' then
                        info = {
                            max = 0,
                            count = 0
                        }
                        for bag_info in T(windower.ffxi.get_bag_info()):it() do
                            info.max = info.max + bag_info.max
                            info.count = info.count + bag_info.count
                        end
                    else
                        info = windower.ffxi.get_bag_info(variable.bag)
                    end

                    update[variable.name] =
                        variable.search == '$freespace' and (info.max - info.count)
                        or variable.search == '$usedspace' and info.count
                        or variable.search == '$maxspace' and info.max
                        or nil
                elseif variable.type == 'item' then
                    if variable.bag == 'all' then
                        for id in bag_ids:it() do
                            if not items[id] then
                                items[id] = T(windower.ffxi.get_items(id))
                            end
                        end
                    else
                        if not items[variable.bag] then
                            items[variable.bag] = T(windower.ffxi.get_items(variable.bag))
                        end
                    end

                    update[variable.name] = variable.bag ~= 'all' and search_bag(items[variable.bag], variable.ids) or items:reduce(function(acc, bag)
                        return acc + search_bag(bag, variable.ids)
                    end, 0)
                end
            end

            if not update:empty() then
                tracker:update(update)
            end
        end)
    end
end
string.query_escape = function(str)
    return (str:gsub('[()%.%+?-]', '%%%1'))
end

zone_search            = windower.ffxi.get_info().logged_in
first_pass             = true
item_names             = T{}
key_item_names         = T{}

-- Short labels for the key item categories in res/key_items.lua (shown after the KI name)
key_item_category_labels = {
    ['Temporary Key Items'] = 'Temporary',
    ['Permanent Key Items'] = 'Permanent',
}

function key_item_category(category)
    if category == nil or category == '' then
        return nil
    end
    return key_item_category_labels[category] or category
end

-- -full: the examine text for an item / key item, as a list of lines
local all_jobs_mask = 0
for i = 1, 22 do all_jobs_mask = all_jobs_mask + 2^i end

local function item_jobs_text(jobs)
    if jobs == nil then return nil end
    local ids = {}
    if type(jobs) == 'number' then
        if jobs % 2^23 - (jobs % 2) == all_jobs_mask then return 'All Jobs' end
        for i = 1, 22 do
            if math.floor(jobs / 2^i) % 2 == 1 then ids[#ids+1] = i end
        end
    elseif type(jobs) == 'table' then
        for k, v in pairs(jobs) do
            local jid = type(k) == 'number' and k or v
            if type(jid) == 'number' and jid >= 1 and jid <= 22 then ids[#ids+1] = jid end
        end
        if #ids == 22 then return 'All Jobs' end
    end
    if #ids == 0 then return nil end
    table.sort(ids)
    for i, jid in ipairs(ids) do
        ids[i] = res.jobs[jid] and res.jobs[jid].ens or tostring(jid)
    end
    return table.concat(ids, '/')
end

function description_lines(kind, id)
    local lines = {}
    local text
    if kind == 'key item' then
        text = kidata_get()[tonumber(id)]
    else
        text = items_db.desc(tonumber(id))   -- 2.7.0: was res.item_descriptions
        local item = items_db[tonumber(id)]  -- 2.7.0: was res.items
        if item and item.level and item.level > 0 then
            local jobs = item_jobs_text(item.jobs)
            local lv = 'Lv.'..item.level..(jobs and ' '..jobs or '')
            if item.superior_level and item.superior_level > 0 then lv = lv..'  Su'..item.superior_level end
            if item.item_level and item.item_level > 0 then lv = lv..'  <Item Level: '..item.item_level..'>' end
            text = (text and text ~= '' and text..'\n' or '')..lv
        end
    end
    if text == nil or text == '' then
        lines[1] = '(no description available)'
        return lines
    end
    for line in (text..'\n'):gmatch('(.-)\n') do
        lines[#lines+1] = line
    end
    return lines
end

function key_item_category_tag(id)
    local category = key_item_names[id] and key_item_names[id].category
    return category and ' '..('['..category..']'):color(259) or ''
end
global_storages        = T{}
storages_path          = 'data/'
storages_order_tokens  = L{'temporary', 'inventory', 'wardrobe', 'wardrobe 2', 'wardrobe 3', 'wardrobe 4', 'wardrobe 5', 'wardrobe 6', 'wardrobe 7', 'wardrobe 8', 'safe', 'safe 2', 'storage', 'locker', 'satchel', 'sack', 'case'}
-- This is to maintain sorting order. I don't know why this was done, but omitting this will sort the bags arbitrarily, which (I guess) was not intended
storages_order         = S(res.bags:map(string.gsub-{' ', ''} .. string.lower .. table.get-{'english'})):sort(function(name1, name2)
    local index1 = storages_order_tokens:find(name1)
    local index2 = storages_order_tokens:find(name2)

    if not index1 and not index2 then
        return name1 < name2
    end

    if not index1 then
        return false
    end

    if not index2 then
        return true
    end

    return index1 < index2
end)
-- 2.7.0: slip names from the slip number (the same name update() saves) - this used to read
-- res.items at load, which kept the whole 25 MB item list in memory from the start.
local storage_slips_order = slips.storages:map(function(id)
    return 'slip '..tostring(slips.get_slip_number_by_id(id)):lpad('0', 2)
end)
merged_storages_orders = storages_order + storage_slips_order + L{'key items'}

function search(query, export, full)    
    update_global_storage()
    update()
    if query:length() == 0 then
        return
    end

    local character_set    = S{}
    local character_filter = S{}
    local terms            = ''

    for _, query_element in ipairs(query) do
        local char = query_element:match('^([:!]%a+)$')
        if char then
            if char:sub(1, 1) == '!' then
                character_filter:add(char:sub(2):lower():gsub("^%l", string.upper))
            else
                character_set:add(char:sub(2):lower():gsub("^%l", string.upper))
            end
        else
            terms = query_element
        end
    end

    if character_set:length() == 0 and terms == '' then
        return
    end

    local new_item_ids = S{}
    local new_key_item_ids = S{}

    for character_name, storages in pairs(global_storages) do
        for storage_name, storage in pairs(storages) do
            if storage_name == 'key items' then
                for id, quantity in pairs(storage) do
                    id = tostring(id)

                    if key_item_names[id] == nil then
                        new_key_item_ids:add(id)
                    end
                end
            elseif storage_name ~= 'gil' then
                for id, quantity in pairs(storage) do
                    id = tostring(id)

                    if item_names[id] == nil then
                        new_item_ids:add(id)
                    end
                end
            end
            coroutine.yield()
        end
    end

    for id,_ in pairs(new_item_ids) do
        local item = items_db[tonumber(id)]   -- 2.7.0: was res.items
	    if item then
            item_names[id] = {
                ['name'] = item.name,
                ['long_name'] = item.name_log
            }
        end
    end

    for id,_ in pairs(new_key_item_ids) do
        local key_item = res.key_items[tonumber(id)]
	    if key_item then
            key_item_names[id] = {
                ['name'] = key_item.name,
                ['long_name'] = key_item.name,
                ['category'] = key_item_category(key_item.category)
            }
        end
    end
    

    local results_items     = S{}
    local results_key_items = S{}
    local terms_pattern     = ''

    if terms ~= '' then
        terms_pattern = terms:query_escape():gsub('%a', function(char) return string.format("[%s%s]", char:lower(), char:upper()) end)
    end

    for id, names in pairs(item_names) do
        if terms_pattern == '' or item_names[id].name:find(terms_pattern)
            or item_names[id].long_name:find(terms_pattern)
        then
            results_items:add(id)
        end
    end
    
    if settings.KeyItemDisplay then
          for id in pairs(key_item_names) do
               if terms_pattern == '' or key_item_names[id].name:match(terms_pattern) then
                    results_key_items:add(id)
               end
          end
     end

    log('Searching: '..query:concat(' '))

    local no_results   = true
    local sorted_names = global_storages:keyset():sort()
                                                 :reverse()

    if windower.ffxi.get_info().logged_in then
        sorted_names = sorted_names:append(sorted_names:remove(sorted_names:find(windower.ffxi.get_player().name)))
                               :reverse()
    end

    local export_file

    if export ~= nil then
        export_file = io.open(windower.addon_path..'data/'..export, 'w')

        if export_file == nil then
            error('The file "'..export..'" cannot be created.')
        else
            export_file:write('"char";"storage";"item";"quantity"\n')
        end
    end

    local total_quantity = 0
    local show_desc      = full and terms ~= ''
    local result_desc    = {}   -- result line -> {kind, id} (for -full)
    local described      = {}   -- each item / key item's text is shown once
    
    for _, character_name in ipairs(sorted_names) do
        if (character_set:length() == 0 or character_set:contains(character_name)) and not character_filter:contains(character_name) then
            local storages = global_storages[character_name]

            for _, storage_name in ipairs(merged_storages_orders) do
                local results = L{}

                if storage_name~= 'gil' and storages[storage_name] ~= nil then
                    for id, quantity in pairs(storages[storage_name]) do
                        if storage_name == 'key items' and results_key_items:contains(id) then
                            if terms_pattern ~= '' then
                                total_quantity = total_quantity + quantity
                                results:append(
                                    (character_name..'/'..storage_name..':'):color(259)..' '..
                                    key_item_names[id].name:gsub('('..terms_pattern..')', ('%1'):color(258))..key_item_category_tag(id)..
                                    (quantity > 1 and ' '..('('..quantity..')'):color(259) or '')
                                )
                            else
                                results:append(
                                    (character_name..'/'..storage_name..':'):color(259)..' '..key_item_names[id].name..key_item_category_tag(id)..
                                    (quantity > 1 and ' '..('('..quantity..')'):color(259) or '')
                                )
                            end
                            result_desc[results[results:length()]] = {'key item', id}

                            if export_file ~= nil then
                                export_file:write('"'..character_name..'";"'..storage_name..'";"'..key_item_names[id].name..(key_item_names[id].category and ' ['..key_item_names[id].category..']' or '')..'";"'..quantity..'"\n')
                            end

                            no_results = false
                        elseif storage_name ~= 'key items' and results_items:contains(id) then
                            if terms_pattern ~= '' then
                                total_quantity = total_quantity + quantity
                                results:append(
                                    (character_name..'/'..storage_name..':'):color(259)..' '..
                                    item_names[id].name:gsub('('..terms_pattern..')', ('%1'):color(258))..
                                    (item_names[id].name:match(terms_pattern) and '' or ' ['..item_names[id].long_name:gsub('('..terms_pattern..')', ('%1'):color(258))..']')..
                                    (quantity > 1 and ' '..('('..quantity..')'):color(259) or '')
                                )
                            else
                                results:append(
                                    (character_name..'/'..storage_name..':'):color(259)..' '..item_names[id].name..
                                    (quantity > 1 and ' '..('('..quantity..')'):color(259) or '')
                                )
                            end
                            result_desc[results[results:length()]] = {'item', id}

                            if export_file ~= nil then
                                export_file:write('"'..character_name..'";"'..storage_name..'";"'..item_names[id].name..'";"'..quantity..'"\n')
                            end

                            no_results = false
                        end
                    end

                    results:sort()

                    for i, result in ipairs(results) do
                        log(result)
                        local rd = show_desc and result_desc[result]
                        if rd and not described[rd[1]..rd[2]] then
                            described[rd[1]..rd[2]] = true
                            for _, line in ipairs(description_lines(rd[1], rd[2])) do
                                log('    '..line)
                            end
                        end
                    end
                end
                coroutine.yield()
            end
        end
    end

    if total_quantity > 0 then
        log('Total: ' .. total_quantity)
    end

    if export_file ~= nil then
        export_file:close()
        log('The results have been saved to "'..export..'"')
    end

    if no_results then
        if terms ~= '' then
            if character_set:length() == 0 and character_filter:length() == 0 then
                log('You have no items that match \''..terms..'\'.')
            else
                log('You have no items that match \''..terms..'\' on the specified characters.')
            end
        else
            log('You have no items on the specified characters.')
        end
    end
end

function get_local_storage()
    local items    = windower.ffxi.get_items()
    local storages = {}

    if not items then
        return false
    end

    storages.gil = items.gil

    for _, storage_name in ipairs(storages_order) do
        storages[storage_name] = T{}

        for _, data in ipairs(items[storage_name]) do
            if type(data) == 'table' then
				if data.id ~= 0 then
					local id = tostring(data.id)
					storages[storage_name][id] = (storages[storage_name][id] or 0) + data.count
				end
			end
        end
    end

    local slip_storages = slips.get_player_items()

    for _, slip_id in ipairs(slips.storages) do
        local slip_name     = 'slip '..tostring(slips.get_slip_number_by_id(slip_id)):lpad('0', 2)
        storages[slip_name] = T{}

        for _, id in ipairs(slip_storages[slip_id]) do
            storages[slip_name][tostring(id)] = 1
        end
    end
    
    local key_items= windower.ffxi.get_key_items()
    
    storages['key items'] = T{}
    
    for _, id in ipairs(key_items) do
        storages['key items'][tostring(id)] = 1
    end

    return storages
end

function encase_key(key)
    if type(key) == 'number' then
        return '['..tostring(key)..']'
    elseif type(key) == 'string' then
        return '["'..key..'"]'
    else
        return tostring(key)
    end
end

-- 2.7.0: builds the text in one buffer (table.concat) instead of joining a longer and longer
-- string per line - same file contents, far less garbage on every item update.
local function make_table_into(buf, tab, tab_offset)
    -- Won't work for circular references or keys containing double quotes
    local offset = (" "):rep(tab_offset)
    buf[#buf+1] = "{\n"
    for i,v in pairs(tab) do
        buf[#buf+1] = offset..encase_key(i)..' = '
        if type(v) == 'table' then
            make_table_into(buf, v, tab_offset+2)
            buf[#buf+1] = ',\n'
        else
            buf[#buf+1] = tostring(v)..',\n'
        end
    end
    buf[#buf+1] = offset..'}'
end

function make_table(tab,tab_offset)
    local buf = {}
    make_table_into(buf, tab, tab_offset)
    return table.concat(buf)
end

function update()
    if not windower.ffxi.get_info().logged_in then
        print('You have to be logged in to use this addon.')
        return false
    end

    if zone_search == false then
        notice('findAll has not detected a fully loaded inventory yet.')
        return false
	end

    local player_name   = windower.ffxi.get_player().name
    local self_storage  = file.new(storages_path..'\\'..player_name..'.lua')

    if not self_storage:exists() then
        self_storage:create()
    end
    
	local local_storage = get_local_storage()

	if local_storage then
		global_storages[player_name] = local_storage
	else
		return false
	end
    
    self_storage:write('return '..make_table(local_storage,0)..'\n')
    pcall(gearlog.save)   -- gear + augments log (findAll/gearlog/), only rewritten when it changed
    items_db.clear()      -- 2.7.0: drop the items cached for this update
    collectgarbage()
    return true
end


function update_global_storage()
    local player_name   = windower.ffxi.get_player().name
    
    global_storages = T{} -- global_storages[server str][character_name str][inventory_name str][item_id num] = count num
    
    for _,f in pairs(windower.get_dir(windower.addon_path.."\\"..storages_path)) do
        if f:sub(-4) == '.lua' and f:sub(1,-5) ~= player_name then
            local success,result = pcall(dofile,windower.addon_path..'\\'..storages_path..'\\'..f)
            if success then
                global_storages[f:sub(1,-5)] = result
            else
                warning('Unable to retrieve updated item storage for %s.':format(f:sub(1,-5)))
            end
        end
    end
end

windower.register_event('load', update:cond(function() return windower.ffxi.get_info().logged_in end))

windower.register_event('incoming chunk', function(id,original,modified,injected,blocked)
    local seq = original:unpack('H',3)
	if (next_sequence and seq == next_sequence) and zone_search then
		update()
        next_sequence = nil
	end

	if id == 0x00B then -- Last packet of an old zone
        zone_search = false
    elseif id == 0x00A then -- First packet of a new zone, redundant because someone could theoretically load findAll between the two
		zone_search = false
	elseif id == 0x01D and not zone_search then
	-- This packet indicates that the temporary item structure should be copied over to
	-- the real item structure, accessed with get_items(). Thus we wait one packet and
	-- then trigger an update.
        zone_search = true
		next_sequence = (seq+22)%0x10000 -- 128 packets is about 1 minute. 22 packets is about 10 seconds.
    elseif (id == 0x1E or id == 0x1F or id == 0x20) and zone_search then
    -- Inventory Finished packets aren't sent for trades and such, so this is more
    -- of a catch-all approach. There is a subtantial delay to avoid spam writing.
    -- The idea is that if you're getting a stream of incoming item packets (like you're gear swapping in an intense fight),
    -- then it will keep putting off triggering the update until you're not.
        next_sequence = (seq+22)%0x10000
	end
end)

windower.register_event('ipc message', function(str)
    if str == 'findAll update' then
        update()
    end
end)

handle_command = function(...)
    if updater.handle(...) then return end
    if questsearch.handle(...) then return end
    if titlesearch.handle(...) then return end
    if currsearch.handle(...) then return end
    if gearlog.handle(...) then return end
    if potsearch.handle(...) then return end
    if platetimer.handle(...) then return end
    if first_pass then
        first_pass = false
        windower.send_ipc_message('findAll update')
        windower.send_command('wait 0.05;findall '..table.concat({...},' '))
    else
        first_pass = true
        local params = L{...}
        local query  = L{}
        local export = nil
        local full   = false

        -- convert command line params (SJIS) to UTF-8
        for i, elm in ipairs(params) do
            params[i] = windower.from_shift_jis(elm)
        end

        -- -full / -desc: also show the examine text of each matching item / key item
        for i = params:length(), 1, -1 do
            local p = params[i]:lower()
            if p == '-full' or p == '--full' or p == '-desc' then
                full = true
                params:remove(i)
            end
        end

        while params:length() > 0 and params[1]:match('^[:!]%a+$') do
            query:append(params:remove(1))
        end

        if params:length() > 0 then
            export = params[params:length()]:match('^--export=(.+)$') or params[params:length()]:match('^-e(.+)$')

            if export ~= nil then
                export = export:gsub('%.csv$', '')..'.csv'

                params:remove(params:length())

                if export:match('['..('\\/:*?"<>|'):escape()..']') then
                    export = nil

                    error('The filename cannot contain any of the following characters: \\ / : * ? " < > |')
                end
            end

            query:append(params:concat(' '))
        end

        search(query, export, full)
        if export == nil then currsearch.after_items(query) end
        release_search_data()   -- 2.7.0
    end
end

-----------------------------------------------------------------------
-- 2.7.0 MEMORY RELEASE - what findAll lets go of after a search, and its garbage collection.
-- Before 2.7.0 every other character's storage file, every item / key item name ever searched
-- and res.key_items stayed in memory until findAll was unloaded.
-----------------------------------------------------------------------
function release_search_data()
    local me = windower.ffxi.get_info().logged_in and windower.ffxi.get_player()
    local own = me and global_storages[me.name]
    global_storages = T{}
    if own then global_storages[me.name] = own end   -- this character's (small) table, as update() keeps it
    item_names     = T{}
    key_item_names = T{}
    rawset(res, 'key_items', nil)   -- res reloads it from disk on the next search
    items_db.clear()
    collectgarbage('collect')
end

-- Same GC tuning as GardenHelper 2.60 / MuleLogger 2.62: collect a little sooner and in
-- bigger steps, plus a full collect every 2 minutes while logged in.
collectgarbage('setpause', 110)
collectgarbage('setstepmul', 300)
do
    local function gc_tick()
        collectgarbage('collect')
        coroutine.schedule(gc_tick, 120)
    end
    coroutine.schedule(gc_tick, 120)
end

windower.register_event('unload', function() items_db.close() end)

windower.register_event('unhandled command', function(command, ...)
    if command:lower() == 'find' then
        local me = windower.ffxi.get_mob_by_target('me')
        if me then
            handle_command(':%s':format(me.name), ...)
        else
            handle_command(...)
        end
    end
end)

windower.register_event('addon command', handle_command)

--[[ Changelog
  1.20190514 - Original findAll by Zohno.
  1.20261025 - Added quest/mission search: //find quest <words>, //find mission <words>.
               Case-insensitive, punctuation-insensitive, every word must match name or category.
               Shows status (Completed / Active / Current / Not started), category and log ID.
               Status words filter: active, completed, notstarted. No words = per-category summary.
               Status is read from 0x056 quest/mission log packets (sent on zone) and cached per
               character in findAll/questlog/. Names come from questdata.lua (LandSandBoat IDs).
  1.20261026 - Quest/mission search v2 (questsearch.lua / questdata.lua):
               Official names, client + summary / mission orders read from the game DATs.
               1-3 results show a detail card: status on every cached character, client, summary,
               reward + requirements (LandSandBoat data). List lines show (k/N chars done).
               Flags: -wiki (copy BG-Wiki link), -all (every character per line), -brief.
               //find mission next  (or //find next): current + next step of each mission line.
               Assault and Campaign added; CoP shows extra progress flags; search also matches
               client NPC / place and chapter, falling back to summary text.
  1.20261026.1 - //find quest here (or zone): quests given by NPCs in your current zone with a
               completed / active / not started count, plus quests from elsewhere whose summary
               mentions the zone. Status words and extra words narrow it (//find quest here active).
  1.20261026.2 - Fame needed now shown on list lines too ("needs San d'Oria fame 3"), and fame
               requirements are also read from older LandSandBoat NPC scripts (136 quests total).
  1.20261026.3 - (repeatable) tag on quests the game marks with '+' or the wikis call repeatable;
               'repeatable' search word (//find quest here repeatable). Rewards, requirements and
               fame for ~745 more quests filled in from BG-Wiki and FFXIclopedia.
  1.20261026.4 - Fame 1 requirements are kept and shown ("needs Bastok fame 1"); every quest with
               a known fame need also gets a numeric fame= field in questdata.lua for sorting later.
  1.20261026.5 - Second wiki pass: 91 of the 108 quests left over from the first pass filled in
               (Abyssea Dominion Ops and variants, Adoulin, Aht Urhgan Promotions, Jeuno quests).
  1.20261027 - Quest/mission search: one line per result is the default (-brief / -short force it);
               -full or -all shows the detail cards. One-liners include (repeatable, Fame <area> N).
               //find = the character you're on only; //findall = every character with a saved log,
               each line listing Done / Active / New characters; //findall :Name ... = one character.
  1.20261027.1 - Fix: completed quests showed yellow "Active (done before)". The game keeps a quest's
               'current' flag set after you complete it, so completed now always wins (green).
  1.20261030 - Key item results now show their category after the name, e.g.
               "Shadowhammer/key items: Chocobo companion [Mounts]". Categories come from Windower's
               res/key_items.lua: Temporary, Permanent, Abyssea, Voidwatch, Geas Fete, Mounts,
               Mog Garden, Magical Maps, Claim Slips, Active Effects. Also added to -export output.
  1.20261030.1 - -full (or -desc) on an item search shows the examine text under each matching item /
               key item (once per item). Items: res/item_descriptions.lua plus a Lv./jobs/Item Level line.
               Key items: new kidata.lua, generated from the game's English key item DAT (ROM/175/35.DAT).
               e.g. //find zeruhn -full   //findall claim slip -full
  1.20261115 - Title search (new titlesearch.lua / titledata.lua): //find title <words>, //findall title <words>.
               Every title in res/titles.lua; each line shows Owned / Missing / Current / ? per character,
               the title #id and which title-changer NPC (zone, gil) sells it back. Ownership is read from
               the title NPC menus (open each NPC's menu once per character) and saved in findAll/titlelog/.
               //find title alone = current title, owned count and NPCs not visited yet.
               Status words: owned, missing, current, unknown. Flags: -full (every NPC), -wiki.
  1.20261204 - Currency search (new currsearch.lua): //find cur <words>, //findall cur <words>
               (also currency / currencies). Partial, case-insensitive: //find cur acco = Unity Accolades.
               Every value in both Currencies menus (0x113 / 0x118) plus Gil, saved per character in
               findAll/currlog/. Asked from the server ~12s after login and when you search (if older
               than 20s); also caught whenever you open the Currencies menu. //findall shows each
               character's value, a total and how old it is. Short names: soe, ua, cp, gp, ap, is, an, rp.
               Flags: -zero (show 0 values), -wiki. A normal item search now also lists matching
               non-zero currencies at the end, so //find accolades works too.
  1.20261205 - //find update (new update.lua): downloads the newest findAll from
               github.com/thrydwolfvalefor/findall, checks it (sizes, compiles, version), backs up the
               files it replaces to backup/ and reloads. check / force / previous / <version> / list.
               data/, questlog/, titlelog/ and currlog/ are never touched.
  2.0.0      - Versions are plain numbers from now on (major.minor.patch), not dates. 2.0.0 sorts
               above every 1.<date> release, so //find update still sees it as newer.
               First release published to github.com/thrydwolfvalefor/findall.
  2.1.0      - Gear log (new gearlog.lua): every weapon / armor piece with its augments, path / rank,
               slot, bag, worn, lv / ilvl, jobs and examine text, saved to findAll/gearlog/<Name>.lua
               right after findAll's normal item update (only when something changed) - one line per
               item, readable by Claude and usable as GearSwap {name=..., augments={...}} entries.
               //find aug <words> searches names and augment text (//find aug store tp), //findall aug
               for every character, -all includes unaugmented gear, -gs prints GearSwap lines,
               //find aug alone = per-slot summary, //find gear save = write it now.
               data/<Name>.lua and the item search are unchanged.
  2.2.0      - //find pots (new potsearch.lua): Silent Oil and Prism Powder counts - total, how many are
               in your inventory and which bags hold the rest; red = none, yellow = under 12, green =
               a stack. //findall pots = one line per character plus totals. Also pot / oils / powders.
  2.3.0      - Sortie plate timers (new platetimer.lua): an item search that matches the plates
               (//find plate, //find ruspix, //findall plate) ends with each character's shiny
               Ra'Kaznarian plate timer (ready 20 h after entering Sortie) and Ruspix's plate count
               (excess hours, full at 100) with the time it will be full. Entering Sortie and the
               Ruspix trade are seen from your key items and saved in findAll/platelog/.
               //find plate entered <time ago> and //find plate ruspix <hours|full> set them by hand.
  2.4.0      - Plate timers are their own command now: //find plates (//findall plates = every
               character). An item search for "plate" is a plain item search again. Setters:
               //find plates entered <time ago>, //find plates ruspix <hours|full>.
  2.5.0      - //find title <words> now lists only titles you own (or wear); titles not owned or not
               known yet are counted at the end. Add missing / unknown / all to list those. When no
               title NPC menu has been read yet it says so (talk to a title-changer NPC once).
  2.6.0      - //find stockup (potsearch.lua 1.1): Silent Oil, Prism Powder, Red Curry Bun (target 36
               each), Instant Reraise III and Instant Warp (target 1 each) - total, inventory, other
               bags and how many to buy or move to inventory. //findall stockup = every character.
  ===========================================================================================
  2.7.0      - *** MAJOR PROCESS CHANGE: MEMORY RELEASE *** (findAll used 31-42 MB, now a few MB)
               If anything about item names, -full text, the gear log, quest search or the tracker
               looks wrong from here on, compare with 2.6.0: //find update 2.6.0 puts it back, and
               the 2.6.0 files are in backup/ as "<file> v2.6.0 pre-2.7.0.lua".
               What changed:
               * NEW faitems.lua: item names, gear fields (category, level, item level, jobs, slots)
                 and examine texts are read from findAll/data/fa_items.dat + fa_desc.dat (built once
                 from Windower's res files, rebuilt when they change) instead of res.items and
                 res.item_descriptions, which kept ~35 MB in memory all the time.
                 Used by: item search, -full, gear log (gearlog.lua 1.1), tracker wildcards.
               * Storage slip names come from the slip number (no res.items at load).
               * kidata.lua (key item text) loads only for a -full search, dropped 60 s later.
               * questdata.lua loads only for //find quest / mission, dropped 2 min after
                 (questsearch.lua 2.5).
               * After each search: other characters' storages, the name caches and res.key_items
                 are let go (read again from disk next search).
               * Tracker: no work at all when nothing is tracked (was 4 checks a second).
               * Saving data/<Name>.lua builds the text in one buffer (less garbage).
               * GC: setpause 110 / setstepmul 300 + a full collect every 2 min (like GH / ML).
               Search results, files and commands are unchanged.
  ===========================================================================================
  2.7.1      - Memory: 2.7.0 still went back up to 22-28 MB, because Windower's extdata library (augments, for
               the gear log) loaded the whole item list by itself. It now reads the small list too.
  2.7.2      - Fix: updating from 2.7.0 to 2.7.1 could freeze the game for minutes: the item file could not be
               replaced and was built again for every item. It is written another way now, and tried once.
]]
