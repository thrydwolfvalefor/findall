# FindAll

This addon searches items stored on all your characters. To build the initial list, you must login and either receive any item-handling packet, logout, or input the `findall` command on any character at least once with each of them.  
The list is stored on the machine on which the addon is executed, being updated everytime you look for an item, certain packets arrive, or you logout, so this will not work the best if you use multiple PCs, unless you store your Windower installation in Dropbox or somewhere.
The addon will show a warning if your entire inventory has not re-loaded since zoning, but it should still be accurate because Windower's item handling API has moved to being packet based.

It offers an on-screen tracker that keeps track of items you specify or of your used/free space in specified bags.

## Tracker

The settings file has a field that you can use to define what is being tracked in a text box on the screen.
The text supports variables denoted by curly braces preceded by a dollar sign `${}`.
Each variable consists of two parts, the bag indicator and the item name, separated by a colo `:`.
For example, to track the amount of shihei in your inventory, you would do this:
```xml
        <Track>${inventory:shihei}</Track>
```

This will merely display a number on the screen. You can add flavor text outside of the variable:
```xml
        <Track>Shihei: ${inventory:shihei}</Track>
```

You can also use wildcards for item names:
```xml
        <Track>Crystals: ${inventory:*crystal}</Track>
```

You can use any of the bag names defined [here](https://github.com/Windower/Resources/blob/master/lua/bags.lua) as well as the key word `all` to search all bags. Every variable name is case-insensitive.

There are a three variables that can be used instead of item names: `$freespace`, `$usedspace` and `$maxspace`
If those are used, the respective value will be displayed:
```xml
        <Track>Inventory: ${inventory:$freespace}, Wardrobe: ${wardrobe:$freespace}</Track>
```

### Formatting

Since the tracker uses XML for formatting and XML is shitty, this will not work:
```xml
        <Track>
Inventory: ${inventory:$freespace}
Satchel:   ${satchel:$freespace}
Sack:      ${sack:$freespace}
Case:      ${case:$freespace}
Wardrobe:  ${wardrobe:$freespace}
        </Track>
```

The spaces and new lines will all collapse into a single space and you'll get one long and unreadable line.
To make the format appear as you have it in the XML settings file you need to wrap the entire text in `<![CDATA[` and `]]>` tags:
```xml
        <Track>
<![CDATA[Inventory: ${inventory:$freespace}
Satchel:   ${satchel:$freespace}
Sack:      ${sack:$freespace}
Case:      ${case:$freespace}
Wardrobe:  ${wardrobe:$freespace}]]>
        </Track>
```

That will correctly preserve any formatting you have inside the text.
With that, you can even do something like this:
```xml
        <Track>
<![CDATA[Inventory: ${inventory:$usedspace||%2i}/${inventory:$maxspace||%2i} → ${inventory:$freespace||%2i}
Satchel:   ${satchel:$usedspace||%2i}/${satchel:$maxspace||%2i} → ${satchel:$freespace||%2i}
Sack:      ${sack:$usedspace||%2i}/${sack:$maxspace||%2i} → ${sack:$freespace||%2i}
Case:      ${case:$usedspace||%2i}/${case:$maxspace||%2i} → ${case:$freespace||%2i}
Wardrobe:  ${wardrobe:$usedspace||%2i}/${wardrobe:$maxspace||%2i} → ${wardrobe:$freespace||%2i}]]>
        </Track>
```

And it will result in this:

![Tracker example](https://picster.at/img/8/f/9/8f93097ce393a03b4196ef2602186c27.png)

## Commands

### Update ###

```
findall
```

Forces a list update

### Search ###

```
findall [:<character1> [:...]] <query> [-e<filename>|--export=<filename>]
```
* `character1`: the name of the characters to use for the search.
* `...`: variable list of character names.
* `query` the word you are looking for.
* `-e<filename>` or `--export=<filename>` exports the results to a csv file. The file will be created in the data folder.

Looks for any item whose name (long or short) contains the specified value on the specified characters.

## Examples ##

```
findall thaumas
```

Search for "thaumas" on all your characters.

```
findall :alpha :beta thaumas
```

Search for "thaumas" on "alpha" and "beta" characters.

```
findall :omega
```

Show all the items stored on "omega".

----

## TODO

- Use IPC to notify the addon about any change to the character's items list to reduce the amount of file rescans.
- Use IPC to synchronize the list between PCs in LAN or Internet (requires IPC update).

----

## Changelog

### v2.7.2
* **fix**: updating from 2.7.0 to 2.7.1 could freeze the game for minutes: `data/fa_items.dat` could not be replaced while the old findAll still had it open, and was built again for every item. It is now written into the old file, and tried only once.

### v2.7.1
* **fix**: 2.7.0 went back up to 22-28 MB about a minute after the start: Windower's own `extdata` library (it reads the augments for the gear log) loaded the whole item list by itself. It now gets the small list as well. `data/fa_items.dat` is rebuilt once.

### v2.7.0 - MAJOR PROCESS CHANGE: memory release
> **Roll-back point.** 2.7.0 changes *how* findAll gets item names, texts and data, to cut its memory from 31-42 MB to a few MB. If item names, `-full` text, the gear log, quest search or the tracker look wrong after 2.7.0, go back with `//find update 2.6.0` (or the `backup/<file> v2.6.0 pre-2.7.0.lua` copies) and compare. See *Memory (2.7.0)* below.

* **change**: new `faitems.lua` - item names, gear fields and examine texts come from `data/fa_items.dat` + `data/fa_desc.dat` (built once from Windower's res files, rebuilt when those change) instead of `res.items` / `res.item_descriptions` held in memory.
* **change**: `kidata.lua` and `questdata.lua` load only when a search needs them and are dropped again afterwards.
* **change**: after each search, other characters' storages and the name caches are let go.
* **change**: the tracker does nothing when nothing is tracked; GC tuning + a full collect every 2 minutes.
* Results, files and commands are unchanged.

### v2.6.0
* **add**: `//find stockup` - Silent Oil, Prism Powder, Red Curry Bun, Instant Reraise III and Instant Warp against AutoAttack's stock-up targets. See *Pots* below.

### v2.5.0
* **change**: `//find title <words>` lists only titles you own (or wear). Titles not owned / not known yet are counted at the end; add `missing`, `unknown` or `all` to list them.

### v2.4.0
* **change**: Sortie plate timers are their own command, `//find plates` (`//findall plates` for every character). Searching for "plate" is a plain item search again.

### v2.3.0
* **add**: Sortie plate timers after `//find plate` - shiny Ra'Kaznarian plate and Ruspix's plate. See *Sortie plates* below.

### v2.2.0
* **add**: `//find pots` - Silent Oil and Prism Powder counts. See *Pots* below.

### v2.1.0
* **add**: gear log - every weapon / armor piece with its augments saved to `gearlog/<Name>.lua`, and `//find aug <words>` to search augments. See *Gear and augments* below.

### v2.0.0
* **change**: versions are plain numbers now (major.minor.patch) instead of dates. First release on GitHub.

### v1.20261205
* **add**: `//find update` - download the newest findAll from GitHub and reload. See *Updating* below.

### v1.20261204
* **add**: currency search - `//find cur <words>` / `//findall cur <words>`. Partial names work (`//find cur acco` = Unity Accolades). See *Currency search* below.

### v1.20261115
* **add**: title search - `//find title <words>` / `//findall title <words>`. Shows Owned / Missing / Current / ? per character, the title id and the title-changer NPC that sells it back. See *Title search* below.

### v1.20261030.1
* **add**: `-full` (or `-desc`) shows the examine text under each matching item / key item, once per item, e.g. `//find zeruhn -full`. Item text comes from Windower's res (plus a Lv./jobs/Item Level line); key item text comes from the new `kidata.lua`, generated from the game's English key item DAT (ROM/175/35.DAT).

### v1.20261030
* **add**: Key item results show their category after the name, e.g. `Chocobo companion [Mounts]` (Temporary, Permanent, Abyssea, Voidwatch, Geas Fete, Mounts, Mog Garden, Magical Maps, Claim Slips, Active Effects). Also included in `-export`.

### v1.20170501
* **add**: Added a setting to stop the display of keyitems. Maybe someone will add a command toggle for it later?

### v1.20170405
* **fix**: Adjusted the conditions for updating the shared storages.json to make it more robust.
* **add**: Added key item tracking.

### v1.20150521
* **fix**: Fixed after May 2015 FFXI update
* **change**: Future proofed the addon to be less prone to breaks

### v1.20140328
* **change**: Changed the inventory structure refresh rate using packets.
* **add**: IPC usage to track changes across simultaneously active accounts.

### v1.20140210
* **fix**: Fixed bug that occasionally deleted stored inventory structures.
* **change**: Increased the inventory structure refresh rate using packets.

### v1.20131008
* **add**: Added new case storage support.

### v1.20130610
* **add**: Added slips as searchable storages for the current character.
* **add**: The search results will show the long name if the short one doesn't contain the inputted search terms.

### v1.20130605
* **fix**: Fixed weird results names in search results.

### v1.20130603
* **add**: Added export function.
* **change**: Leave the case of items' names untouched

### v1.20130529
* **fix:** Escaped patterns in search terms.
* **change**: Aligned to Windower's addon development guidelines.

### v1.20130524
* **add:** Added temp items support.

### v1.20130521
* **add:** Added characters filter.

### v1.20130520
* First release.

## Quest / mission search (updated 1.20261027)

`//find` searches the character you're on; `//findall` searches every character with a saved quest log; `//findall :Name ...` searches one specific character.

```
//find quest <words>      e.g. //find quest pickpocket
//find mission <words>    e.g. //find mission emissary
//find quest              per-category summary (completed / total, active)
//find mission next       current + next step of every mission line (also: //find next)
//find quest here         quests given in your current zone (+ quests that mention it)
//findall quest <words>   same, with Done / Active / New character lists on each line
```

* Results are one line each by default: name, status, `[category #id]`, `(repeatable, Fame San d'Oria 3)`.
* `-full` (or `-all`) shows a detail card per result: status, client, summary, reward and requirements. `-brief` / `-short` force one line.
* `-wiki` copies the BG-Wiki link of the first result.
* Case- and punctuation-insensitive (`sentry's` = `sentrys`). Every word must appear in the name, category, chapter or client (NPC / place); if nothing matches, the summary text is searched.
* Filter words: `active`, `completed` (`done`), `notstarted` (`new`), `repeatable`. With `//findall` a status word matches if any character has that status.
* Colors: green = completed, yellow = active/current, grey = not started, red = no data yet.
* Status comes from the quest/mission log packets sent on every zone, saved per character in `findAll/questlog/`. Zone once on each character to record it.
* Names, clients and summaries come from the game's data files; rewards / requirements / fame from LandSandBoat, BG-Wiki and FFXIclopedia (may differ slightly from retail).

## Title search (added 1.20261115)

```
//find title <words>       titles you own that match, e.g. //find title abyssea
//find title               current title, owned count, title NPCs not visited yet
//find title missing ...   titles you don't have (also: owned, current, unknown, all)
//findall title <words>    same, with Owned / Missing / ? character lists on each line
//findall :Name title ...  one specific character
```

* From 2.5.0 a plain search lists only titles you own (or wear); matches you don't own or that aren't known yet are counted on a last line. Add `missing`, `unknown` or `all` to list them.
* Each line: title name, status, `#id`, and the title-changer NPC that sells it back, e.g. `Zuah Lepahnyu (Port Jeuno) 400g` (`+N` = more NPCs; `-full` lists them all).
* `-wiki` copies the BG-Wiki link of the first result.
* **Owned / Missing** are read when you open a title-changer NPC's menu (you can cancel straight away). Do this once per character at each NPC; it is saved in `findAll/titlelog/<Name>.lua`.
* **Current** is the title you are wearing. **?** = not known yet: that NPC hasn't been visited, or the title is not sold by any NPC (about 470 of the 1,100 titles).
* Title NPCs: Moozo-Koozo (S. San d'Oria), Styi Palneh (Port Bastok), Burute-Sorute (Windurst Walls), Tuh Almobankha (Lower Jeuno), Zuah Lepahnyu (Port Jeuno), Willah Maratahya (Mhaura), Yulon-Polon (Selbina), Eron-Tomaron (Kazham), Quntsu-Nointsu (Norg), Shupah Mujuuk (Rabao), Aligi-Kufongi (Tavnazian Safehold), Koyol-Futenol (Aht Urhgan Whitegate).
* Menu page / slot order comes from LandSandBoat's title changer scripts.

## Currency search (added 1.20261204)

```
//find cur <words>        e.g. //find cur acco   //find currency sparks
//find cur                every non-zero currency on the character you're on
//findall cur <words>     each character's value + total, e.g. //findall cur accolades
//findall :Name cur ...   one specific character
//find <words>            a normal item search also lists matching non-zero currencies at the end
```

* `cur`, `curr`, `currency`, `currencies` all work. Words are partial and case-insensitive; every word must match.
* Short names: `soe`/`sparks`, `ua`/`unity`, `cp` (conquest), `gp` (guild points), `ap` (assault), `is`, `an`, `rp`, `gil`.
* Flags: `-zero` (or `-all`) also shows currencies that are 0; `-wiki` copies the BG-Wiki link.
* Values are every field of both in-game Currencies menus (packets 0x113 / 0x118) plus Gil. findAll asks the server for them about 12 seconds after login and again when you search (if older than 20 seconds), and also catches them whenever you open the Currencies menu. Each character is saved to `findAll/currlog/<Name>.lua`; `//findall` shows how old another character's values are, e.g. `(2d)`.

## Updating (added 1.20261205, on GitHub from 2.0.0)

findAll lives at https://github.com/thrydwolfvalefor/findall. From in game:

```
//find update            install the newest release and reload findAll
//find update check      only say which version GitHub has
//find update force      reinstall GitHub's copy even if it isn't newer (repair)
//find update previous   go back to the release before yours
//find update <version>  install that release, e.g. //find update 2.0.0
//find update list       the versions you can pick
```

* Every file is downloaded and checked (size, compiles, version) before anything is written; the files it replaces are copied to `backup/` first.
* Your own data is never touched: `data/` (item lists, settings), `questlog/`, `titlelog/`, `currlog/`.
* The download pauses the game for a few seconds (the quest and key item data files are about half a MB each).
* New install: download the repo (Code > Download ZIP), put the files in `Windower/addons/findAll/`, then `//lua l findall`.

## Memory (2.7.0)

findAll 2.7.0 was a memory release (the biggest change to how findAll works since 2.0.0):

| What | Before 2.7.0 (2.6.0 and older) | From 2.7.0 |
|---|---|---|
| Item names (search, gear log, tracker) | `res.items` - all ~23,800 items, ~25 MB, loaded at startup and kept | `faitems.lua` reads `data/fa_items.dat` one item at a time |
| Examine text (`-full`, gear log `desc`) | `res.item_descriptions`, ~10 MB, kept after the first item update | `data/fa_desc.dat`, read per item |
| Key item text (`kidata.lua`) | loaded at startup, kept | loaded for a `-full` search, dropped 60 s later |
| Quest data (`questdata.lua`) | loaded at startup, kept | loaded for a quest / mission command, dropped 2 min later |
| Other characters' storages, name caches | kept after the first search | let go after each search |
| Tracker | checked 4 times a second | only when something is tracked |
| Garbage collection | default | setpause 110, setstepmul 300, full collect every 2 min |

* The two `.dat` files are built the first time findAll 2.7.0 loads (a second or two) and again after a Windower resources update. Deleting them is safe - they are rebuilt.
* **Rolling back:** `//find update 2.6.0` installs the last version before this change. The replaced files are also in `backup/` as `<file> v2.6.0 pre-2.7.0.lua`. `faitems.lua` and the `.dat` files can stay - 2.6.0 doesn't use them.

## Gear and augments (added 2.1.0)

Every weapon and armor piece on a character, with its augments, is saved to `findAll/gearlog/<Name>.lua`. It is written right after findAll's normal item update (when your inventory has finished loading, and after item changes settle) and only when something changed. No extra packets; `data/<Name>.lua` and the item search are unchanged.

```
//find aug <words>        augmented gear whose name or augments contain every word
                          e.g. //find aug store tp   //find aug toutatis   //find aug wsd
//find aug                augmented pieces per slot, and where the log is saved
//findall aug <words>     every character with a saved gear log
//find aug -all <words>   include gear with no augments
//find aug -gs <words>    print GearSwap lines: back={ name="Toutatis's Cape", augments={...}}
//find gear save          write the gear log now
```

Short names: wsd, stp, da, ta, qa, dt, pdt, mdt, mab, macc, acc, atk, racc, ratk, fc, th.

Each line of the log has: `name` (as GearSwap wants it), `log` (long name), `id`, `slot` (GearSwap slot), `bag`, `eq` (worn now), `lv`, `ilvl`, `jobs`, `augments` (exact augment lines), `path` / `rank` (Unity, Odyssey, JSE paths) and `desc` (examine text, base stats). Gear on storage slips is listed with `bag = 'slip NN'` (slips don't keep augments). The file is plain Lua, so you can hand it to Claude for GearSwap set reviews and gear-buying decisions, or `dofile` it from GearSwap.

## Pots and stock-up (added 2.2.0 / 2.6.0)

```
//find pots              Silent Oil and Prism Powder on the character you're on
//findall pots           one line per character, plus totals
//findall :Name pots     one specific character
//find stockup           Silent Oil, Prism Powder, Red Curry Bun (36 each), Instant Reraise III,
                         Instant Warp (1 each): counts, target, and what to buy or move
//findall stockup        one line per character, plus totals
```

`//find stockup` uses the same list and targets as AutoAttack's `aa buy stockup`. Green = target met in your inventory, yellow = you have enough but some is in another bag (move it), red = short (the line says how many to buy). Also `stock`, `supplies`, `topoff`, `stock up`.


Each line shows the total, how many are in your inventory (the only place you can use them from) and which bags hold the rest, e.g. `Silent Oil 17 (inv 5, satchel 12)`. Red = none, yellow = under a stack (12), green = a stack or more. `pot`, `oils` and `powders` work too. Counts come from findAll's saved item lists; the character you're on is read live.

## Sortie plates (added 2.3.0, own command from 2.4.0)

```
//find plates            timers for the character you're on
//findall plates         every character
//findall :Name plates   one specific character
```

```
findAll: Sortie plates
  Shadowhammer: Shiny Ra'Kaznarian plate: ready in 15h 00m (Sat 13:40)  [entered Sortie Fri 17:40]
                Ruspix's plate: 37.5 / 100 excess hours - full in 4d 9h (Wed 07:40) if you don't enter Sortie
```

* Shiny plate: entering Sortie turns it dull; 20 hours later the Diaphanous Transposer gives you a new one. Shows `have it`, `ready ... ago - get it at the Diaphanous Transposer`, or `ready in ...`.
* Ruspix's plate: every hour you could enter Sortie but don't is an excess hour; it's full at 100 and can then be traded to Ruspix (Leafallia) for a shiny plate. After that trade the count starts again from 0.
* findAll sees these from your key items: the shiny plate going away in a Ra'Kaznar zone = entered Sortie; a shiny plate before the 20 hours are up = Ruspix trade. Saved per character in `findAll/platelog/<Name>.lua`.
* If findAll hasn't seen it happen (first run, or you entered on another PC): `//find plates entered 5h` (also `5h30m`, `90m`, `now`) and `//find plates ruspix 40` (or `full`). Until you set the Ruspix count it shows `at least`, counted from when findAll first saw you holding a shiny plate.
* Characters without a timer log yet show what their saved key items say (e.g. `have it`).
