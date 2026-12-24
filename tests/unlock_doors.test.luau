-- Offline test against a fake door table: lune run mods/unlock_doors/unlock_doors.test.luau
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local src = fs.readFile("scripts/unlock_doors.luau")
local found
src, found = string.gsub(src, "KEEP_NOTES = false", "KEEP_NOTES = true")
assert(found == 1)
local OURS, BASE = 0x300401, 0x7FFF8B920000
local POOL, OBJECTS, STATES, MODELS = 0x20000300000, 0x20000400000, 0x20000500000, 0x20000600000
local LIST, DATA, ENTRIES = 0x20000000000, 0x20000100000, 0x20000200000
local failed = 0
local function eq(name, got, want)
    if got ~= want then
        failed += 1
        print("FAIL", name, "got", got, "want", want)
    else
        print("ok  ", name)
    end
end

local function world(opts)
    opts = opts or {}
    local w = { keys = {}, popups = {}, logs = {}, doors = {}, order = {}, swung = nil, mission = false, requests = 0, moves = true, prompts = {}, made = 0, pad = true, clock = 0, total = 0, worst = 0 }
    local GROUPS = 128
    local function combine(d)
        local out = 0
        for bit = 0, 26 do
            local m = bit32.lshift(1, bit)
            for l = 12, 0, -1 do
                if bit32.band(d.mask[l], m) ~= 0 then
                    out = bit32.bor(out, bit32.band(d.value[l], m))
                    break
                end
            end
        end
        d.flags = out
    end
    function w.add(lo, hi, layers, x)
        local d = { lo = lo, hi = hi, mask = {}, value = {}, x = x or 1000 }
        for l = 0, 12 do d.mask[l] = 0; d.value[l] = 0 end
        for l, mv in layers do d.mask[l] = mv[1]; d.value[l] = mv[2] end
        combine(d)
        d.id = string.format("0x%08X%08X", hi, lo)
        d.index = #w.order
        table.insert(w.order, d)
        w.doors[d.id] = d
        return d
    end
    local function put64(b, at, v)
        buffer.writeu32(b, at, v % 4294967296)
        buffer.writeu32(b, at + 4, v // 4294967296)
    end
    -- Regions of the fake memory, built when read, so a read may cover many doors at once.
    local function region(a)
        if a >= DATA and a < DATA + GROUPS * 0x110 then
            local b = buffer.create(GROUPS * 0x110)
            for g = 0, GROUPS - 1 do buffer.fill(b, g * 0x110, 0x80, 16) end
            for _, d in w.order do
                local at, s = (d.index % GROUPS) * 0x110, d.index // GROUPS
                buffer.writeu8(b, at + s, bit32.band(d.lo, 0x7F))
                buffer.writeu32(b, at + 0x10 + s * 16, d.lo)
                buffer.writeu32(b, at + 0x14 + s * 16, d.hi)
                put64(b, at + 0x18 + s * 16, ENTRIES + d.index * 0x130)
            end
            -- a torn slot: the tag doesn't match its key
            buffer.writeu8(b, 5 * 0x110 + 15, 0x11)
            buffer.writeu32(b, 5 * 0x110 + 0x10 + 15 * 16, 0x22)
            put64(b, 5 * 0x110 + 0x18 + 15 * 16, 0xDEAD)
            return DATA, b
        elseif a >= ENTRIES and a < ENTRIES + #w.order * 0x130 then
            local b = buffer.create(#w.order * 0x130)
            for _, d in w.order do
                local at = d.index * 0x130
                put64(b, at, BASE + 0x633F2B0)
                buffer.writeu32(b, at + 0x10, d.lo)
                buffer.writeu32(b, at + 0x14, d.hi)
                buffer.writeu32(b, at + 0x2C, if d.far then 0x1FFFF else 0x40000 + d.index)
                buffer.writeu32(b, at + 0x34, d.flags)
                for l = 0, 12 do
                    buffer.writeu32(b, at + 0x40 + l * 8, d.mask[l])
                    buffer.writeu32(b, at + 0x44 + l * 8, d.value[l])
                end
            end
            return ENTRIES, b
        elseif a >= OBJECTS and a < OBJECTS + #w.order * 0x100 then
            local b = buffer.create(#w.order * 0x100)
            for _, d in w.order do -- 32 m blocks, as the game keeps them
                local at, block = d.index * 0x100, math.floor(d.x / 32)
                put64(b, at + 0x20, MODELS + 0x10000 - 0x5C)
                buffer.writef32(b, at + 0x40, if d.turned then -1 else 1)
                buffer.writef32(b, at + 0x70, d.x - block * 32)
                buffer.writei16(b, at + 0x7C, block)
            end
            return OBJECTS, b
        elseif a >= STATES and a < STATES + #w.order * 4 then
            local b = buffer.create(#w.order * 4)
            for i = 0, #w.order - 1 do buffer.writeu32(b, i * 4, 0x8000000 + 0x40000) end
            return STATES, b
        end
        return nil
    end
    local function read(address, size)
        local a = if type(address) == "string" then tonumber(address) else address
        assert(size >= 1 and size <= 4096, "read size")
        -- what reads were measured to cost in the game
        local near_region = (a >= ENTRIES and a < POOL) or (a >= OBJECTS and a < STATES)
        w.clock += if a >= DATA and a < ENTRIES then 10 elseif near_region then 0.01 else 2.5
        w.total += 1
        local b = buffer.create(size)
        local from, all = region(a)
        if from ~= nil then
            if a - from + size > buffer.len(all) then return nil end
            buffer.copy(b, 0, all, a - from, size)
        elseif a == LIST then
            put64(b, 0, BASE + 0xABC4750 + (opts.skew or 0))
            put64(b, 0x20, BASE + 0xABC4420)
        elseif a == BASE + 0x7C22880 then
            buffer.writeu32(b, 0, GROUPS)
            put64(b, 8, DATA)
        elseif a == BASE + 0xABBE2E8 then
            put64(b, 0, POOL)
        elseif a == POOL then
            put64(b, 0, OBJECTS)
            buffer.writeu32(b, 8, 0x100)
            buffer.writeu32(b, 0x10, if w.loading then 1 else #w.order)
            put64(b, 0x28, STATES)
            buffer.writeu32(b, 0x30, 0x8000000)
        elseif a == BASE + 0x76D5C98 then
            put64(b, 0, MODELS)
            buffer.writeu32(b, 8, 0x20)
        elseif a == MODELS + 0x20000 then
            put64(b, 0, 0x123456789A)
        elseif a == MODELS + 0x20000 - 0x30 and w.size then
            buffer.writef32(b, 0, w.size[1])
            buffer.writef32(b, 0x10, w.size[2])
        elseif a == MODELS + 0x10000 then
            buffer.writeu32(b, 0, 0xC00003)
        elseif a == MODELS + 3 * 0x20 then
            put64(b, 0, MODELS + 0x20000 - 0x60)
        else
            return nil
        end
        return b
    end
    local function has(f, m) return bit32.band(f, m) ~= 0 end
    local natives = {
        ["OBJECT::_GET_DOORS_IN_GROUP"] = function() return string.format("0x%X", LIST) end,
        ["OBJECT::_GET_DOOR_IS_FLAG_SET"] = function(id) return w.doors[id] ~= nil and false end,
        ["OBJECT::_GET_DOOR_OPEN_RATIO"] = function(id) return w.doors[id].open or 0 end,
        ["OBJECT::_SET_DOOR_OPEN_RATIO"] = function(id) w.forced = id end,
        ["OBJECT::_REQUEST_SET_DOOR_FLAGS"] = function(id, high, mask, value, clear)
            local d, l = w.doors[id], if high then 8 else 7
            w.requests += 1
            d.mask[l] = bit32.band(bit32.bor(d.mask[l], mask), bit32.bnot(clear))
            d.value[l] = bit32.bor(bit32.band(d.value[l], bit32.bnot(mask)), bit32.band(value, mask))
            combine(d)
        end,
        ["OBJECT::_START_DOOR_SWING_AWAY_FROM_PLAYER"] = function(id)
            w.swung = id
            if w.moves and bit32.band(w.doors[id].flags, 0x300001) == 0 then w.doors[id].open = -1 end
        end,
        ["PED::IS_PED_IN_ANY_VEHICLE"] = function() return w.driving == true end,
        ["PED::IS_PED_OPENING_DOOR"] = function() return w.opening == true end,
        ["OBJECT::GET_CLOSEST_OBJECT_OF_TYPE"] = function(_x, _y, _z, _r, _m, _o, of_mission) return if of_mission then nil else "prop" end,
        ["OBJECT::_IS_PROP_A_DOOR"] = function(h) return h == "prop" end,
        ["OBJECT::_GET_DOOR_FROM_ENTITY"] = function() return "0x77" end,
        ["OBJECT::_HAS_DOOR_BEEN_REGISTERED"] = function() return false end,
        ["PLAYER::PLAYER_PED_ID"] = function() return "ped" end,
        ["ENTITY::GET_ENTITY_COORDS"] = function(h)
            return if h == "ped" then (w.at or 0) else error("only the player is asked"), 0, 0
        end,
    }
    local vise = {
        log = function(t) table.insert(w.logs, t) end,
        on_tick = function(f) if w.tick == nil then w.tick = f else w.thread = f end end,
        on_unload = function(f) w.unload = f end,
        wait = function(ms) coroutine.yield(ms) end,
        native = {
            available = function() return true end,
            handle_valid = function(h) return type(h) == "string" end,
            call = function(name, _sig, ...)
                local f = natives[name]
                if f == nil then error("unknown native " .. name) end
                return f(...)
            end,
        },
        memory = { read = read },
        perf = { now_ms = function() return w.clock end },
        input = { pad_connected = function() return w.pad end, just_pressed = function(k) local p = w.keys[k]; w.keys[k] = nil; return p == true end },
        gameui = {
            notice = function(_k, title) table.insert(w.popups, title); return 1 end,
            mission_flag = function() return w.mission end,
        },
    }
    local Prompt = {
        at = function(x, _y, _z, text)
            w.made += 1
            w.prompts[w.made] = { x = x, text = text }
            return w.made
        end,
        exists = function(id) return w.prompts[id] ~= nil end,
        pressed = function(id) local p = w.y; w.y = nil; return p == true and w.prompts[id] ~= nil end,
        remove = function(id) w.prompts[id] = nil; return true end,
    }
    function w.prompt()
        local found, count = nil, 0
        for _, p in w.prompts do found = p; count += 1 end
        assert(count <= 1, "more than one prompt")
        return found
    end
    function w.run(n)
        for _ = 1, n do
            local from = w.clock
            w.tick(1 / 30)
            w.sleep = (w.sleep or 0) - 1000 / 30
            if w.sleep <= 0 then
                if w.co == nil or coroutine.status(w.co) == "dead" then w.co = coroutine.create(w.thread) end
                local ok, ms = coroutine.resume(w.co)
                assert(ok, ms)
                w.sleep = ms or 0
            end
            w.worst = math.max(w.worst, w.clock - from)
            if w.clock - from > 1 then w.slow = (w.slow or 0) + 1 end
            w.clock += 1000 / 30 -- the rest of the frame
        end
    end
    function w.press(k) w.keys[k] = true; w.run(1) end
    w.start = function() luau.load(src, { debugName = "unlock_doors", environment = { vise = vise, require = function(m) assert(m == "prompt_helpers"); return Prompt end } })() end
    return w
end

local w = world()
local plain = w.add(0x10000001, 0xF0000001, { [0] = { OURS, 0 } }, 0.1)
local house = w.add(0x10000002, 0xF0000002, { [0] = { OURS, 1 } }, 20)
local barred = w.add(0x10000003, 0xF0000003, { [2] = { 0x400, 0x400 } }, 100)
local stuck = w.add(0x10000004, 0xF0000004, { [0] = { 0x200000, 0x200000 } }, 2)
local scripted = w.add(0x10000005, 0xF0000005, { [7] = { 0x11, 0x11 } }, 200)
local high = w.add(0x10000006, 0xF0000006, { [8] = { 1, 1 } }, 300)
local forced = w.add(0x10000007, 0xF0000007, { [11] = { 1, 1 } }, 400)
local frozen = w.add(0x10000009, 0xF0000009, { [1] = { 0x100000, 0x100000 } }, -3000)
local broken = w.add(0x1000000A, 0xF000000A, { [0] = { 0x80000, 0x80000 } }, 600)
local ghost = w.add(0x1000000B, 0xF000000B, { [0] = { 1, 1 } }, 0.5)
ghost.far = true
local function at(x) w.at = x; w.run(400) end
w.start()
w.run(70)
eq("the prompt is on the closest locked door", w.prompt() and w.prompt().x, 2)
eq("its words", w.prompt().text, "UNLOCK DOOR")
eq("showing it changes nothing", w.requests, 0)
for i = 1, 700 do w.add(0x20000000 + i, i, { [0] = { 1, 1 } }, 5000 + i) end
w.worst, w.slow = 0, 0
w.run(400)
eq("700 more locked doors cost under 1 ms a frame, but for a refresh every 10 s", w.slow <= 4, true)
eq("which stays under 3 ms", w.worst < 3, true)
local before = w.total
w.run(300)
print("     reads per frame with 700 doors:", (w.total - before) / 300, "worst ms", w.worst)
w.run(100)
eq("the prompt isn't made again and again", w.made, 1)
w.y = true
w.run(1)
eq("Y unlocks that door", stuck.flags, 0)
eq("and swings it", w.swung, stuck.id)
eq("only that door", house.flags + bit32.band(barred.flags, 0x400), 0x401)
eq("an unlocked door is left alone", plain.mask[7], 0)
w.run(100)
eq("no prompt on an unlocked door", w.prompt(), nil)
eq("no popup when it worked", #w.popups, 0)
w.press("E")
eq("E does nothing away from a prompt", house.flags, 1)
at(10)
eq("no prompt from afar", w.prompt(), nil)
w.pad = false
at(19)
eq("keyboard words", w.prompt().text, "UNLOCK DOOR (OR E)")
w.driving = true
w.run(2)
eq("no prompt while driving", w.prompt(), nil)
w.driving = false
w.run(40)
w.press("E")
eq("E unlocks", house.flags, 0)
for name, d in { barred = barred, scripted = scripted, high = high, frozen = frozen } do
    at(d.x)
    w.y = true
    w.run(1)
    eq(name .. " unlocks", bit32.band(d.flags, OURS), 0)
end
eq("other flags kept", scripted.flags, 0x10)
at(600)
eq("no prompt on a broken door", w.prompt(), nil)
at(400)
w.y = true
w.run(1)
eq("says when the game holds it shut", w.popups[#w.popups], "DOOR STAYS LOCKED")
w.run(100)
eq("and stops offering it", w.prompt(), nil)
w.mission = true
at(20)
eq("locked again for a mission", house.flags, 1)
eq("barred again", barred.flags, 0x400)
eq("stuck again", stuck.flags, 0x200000)
eq("frozen again", frozen.flags, 0x100000)
eq("the game's own request is back", scripted.mask[7] * 0x100 + scripted.value[7] % 0x100, 0x1111)
eq("the higher request is back", high.mask[8] + high.value[8] * 2, 3)
eq("nothing of ours left behind", house.mask[7] + barred.mask[7], 0)
eq("no prompt in a mission", w.prompt(), nil)
w.mission = false
w.moves, frozen.open = false, 0
at(-3001)
w.y = true
w.run(40)
eq("tries harder when it didn't move", w.forced, frozen.id)
w.run(40)
eq("says so when it stays shut", w.popups[#w.popups], "DOOR WON'T MOVE")
at(500)
local n = w.requests
w.press("F2")
w.run(200)
eq("a report changes nothing", w.requests, n)
eq("a report says so", w.popups[#w.popups], "DOOR REPORT SAVED")
w.at = 2
w.press("F2")
w.run(200)
local named = false
for _, t in w.logs do named = named or string.find(t, "object: 0.0 m, model 0x000000123456789A", 1, true) ~= nil end
eq("the report names objects", named, true)
eq("and which of them are doors", (function()
    for _, t in w.logs do if string.find(t, "A DOOR, id 0x77, registered false", 1, true) then return true end end
    return false
end)(), true)
local function notes(why)
    local count = 0
    for _, t in w.logs do if string.find(t, "no prompt here (" .. why .. ")", 1, true) then count += 1 end end
    return count
end
local popups, before_e = #w.popups, notes("E pressed")
at(700)
w.press("E")
w.run(200)
w.press("E")
w.run(200)
eq("E without a prompt is noted once per place", notes("E pressed") - before_e, 1)
at(800)
w.opening = true
w.run(200)
eq("so is a door tried without a prompt", notes("opening a door"), 1)
eq("notes show nothing on screen", #w.popups, popups)
eq("and change nothing", w.requests, n)
w.opening = false
w.unload("reload")
eq("unload puts it back", frozen.flags, 0x100000)

local function prompt_for(size, turned)
    local s = world()
    s.size, s.at = size, 9
    s.add(0x40000001, 1, { [0] = { 1, 1 } }, 10).turned = turned
    s.start()
    s.run(60)
    local x = s.prompt() and s.prompt().x
    return x and math.round(x * 100) / 100
end
eq("the prompt is by the handle, away from the hinge", prompt_for({ -0.02, 1 }), 10.88)
eq("on a door hung the other way", prompt_for({ -1, 0.02 }), 9.12)
eq("and on one turned around", prompt_for({ -0.02, 1 }, true), 9.12)
eq("in the middle when the hinge isn't at a side", prompt_for({ -0.5, 0.7 }), 10.1)
eq("at the door when its size is unknown", prompt_for(nil), 10)

local early = world()
early.loading = true
early.add(0x30000001, 1, {}, 900)
early.add(0x30000002, 2, { [0] = { 1, 1 } }, 2)
early.at = 1
early.start()
early.run(60)
eq("no prompt while the game loads", early.prompt(), nil)
early.loading = false
early.run(600)
eq("started before the world: still finds the door", early.prompt() and early.prompt().x, 2)

local other = world({ skew = 0x1000 })
local d = other.add(1, 1, { [0] = { 1, 1 } }, 0)
other.start()
other.run(20)
eq("another game version is refused", table.concat(other.popups, ","), "DOOR MOD STOPPED")
eq("and nothing is touched", d.flags + other.requests, 1)

print(if failed == 0 then "all passed" else failed .. " failed")
process.exit(if failed == 0 then 0 else 1)
