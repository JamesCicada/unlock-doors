--!nonstrict
-- Unlock Doors: unlock the locked door you are standing at. For VISE, game version 1.0.2.1.
--
-- Walk up to a locked door and the game's own prompt shows on it: Y on a controller, its
-- key or E on a keyboard. Pressing it unlocks and swings open that one door.
--
--   F2 : write what is around you to vise.log (changes nothing)
--
-- The game keeps every door it knows in one table, and each door has several layers of
-- flags; the highest layer that sets a flag wins. This puts "not locked, not barred, not
-- frozen, not stuck" on the layer meant for scripts, and gives the door its old values back
-- when a mission starts and when this script is reloaded or removed.
--
-- Many house doors are modelled into the building, often with nothing behind them. They are
-- not in that table and can't be opened, so they get no prompt.

local Prompt = require("prompt_helpers")

local KEY_UNLOCK = "E" -- besides the game's own prompt button
local KEY_REPORT = "F2"
local KEEP_NOTES = false -- true: also write to the log when a door is tried and no prompt shows
local PAUSE_IN_MISSIONS = true -- missions can rely on a locked door
local SHOW_AT, HIDE_AT = 2.5, 3.0 -- metres from the door, for the prompt
local NEAR = 30 -- metres; locked doors this close are watched

-- Game 1.0.2.1. Offsets from the start of the game's image.
local ARRAY_TYPE, GROUP_ARRAY_TYPE = 0xABC4750, 0xABC4420
local TABLE_GROUPS, TABLE_DATA = 0x7C22880, 0x7C22888
local GROUP_BYTES, GROUP_SLOTS = 0x110, 16
local FLAGS_AT, LAYERS_AT, OBJECT_AT = 0x34, 0x40, 0x2C
local ID_AT, RECORD_BYTES, MAX_RECORDS = 0x10, 0x130, 8192 -- the records are one array
local OBJECT_POOL = 0xABBE2E8
local MODELS, MODEL_BYTES = 0x76D5C98, 0x76D5CA0
-- The game lets a door swing only when it is not locked, frozen or stuck. (0x80000 is a
-- broken door: that one stays as it is.)
local LOCKED, BARRED, FROZEN, STUCK = 0x1, 0x400, 0x100000, 0x200000
local OURS = LOCKED + BARRED + FROZEN + STUCK
local SCRIPT_LAYERS = { 7, 8 } -- what _REQUEST_SET_DOOR_FLAGS writes with false / true

-- What a read costs depends on where it is, not on its size (measured in game): door
-- records and objects take 0.01 ms, the object pool's lists 2.5 ms, the door table 10 ms.
-- So the table is read once to find the records, and the lists only when they are needed.
-- Searching also stops for this frame once it has used this much time.
local FRAME_MS = 0.6
local REPORT_MS = 3 -- while a report is being written
local READ_MAX = 4096

type Saved = { [number]: { mask: number, value: number } }

local base: number? = nil
local broken: string? = nil
local stopped = false
local saved: { [string]: Saved } = {}
local gave_up: { [string]: boolean } = {}
local mission, mission_check = false, 0

local function log(text: string)
    vise.log("unlock_doors: " .. text)
end

local function popup(title: string, body: string)
    log(title .. " - " .. body)
    if type(vise.gameui) ~= "table" then
        return
    end
    for _, kind in { "toast", "tip" } do
        local ok, id = pcall(vise.gameui.notice, kind, title, body, nil, 4)
        if ok and type(id) == "number" then
            return
        end
    end
    log("the popup was refused")
end

local function door(name: string, sig: string, ...: any): any
    local ok, result = pcall(vise.native.call, name, sig, ...)
    if not ok then
        broken = name .. ": " .. tostring(result)
        return nil
    end
    return result
end

local function read_ptr(b: buffer, at: number): number
    return buffer.readu32(b, at) + buffer.readu32(b, at + 4) * 4294967296
end

-- Where the game's image is, from the type pointers in an array the game hands out. Both
-- have to agree, so a different game version is refused instead of misread.
local function find_base(): number?
    if base ~= nil then
        return base
    end
    local list = door("OBJECT::_GET_DOORS_IN_GROUP", "u32->u64", 0)
    local head = if list ~= nil then vise.memory.read(list, 0x28) else nil
    if head == nil then
        return nil
    end
    local found = read_ptr(head, 0) - ARRAY_TYPE
    if found <= 0 or found % 0x1000 ~= 0 or read_ptr(head, 0x20) - GROUP_ARRAY_TYPE ~= found then
        broken = "this game version lays its doors out differently"
        return nil
    end
    base = found
    return found
end

local function door_table(): (number, number)
    local at = find_base()
    local head = if at ~= nil then vise.memory.read(at + TABLE_GROUPS, 16) else nil
    if head == nil then
        return 0, 0
    end
    local groups = buffer.readu32(head, 0)
    if groups > 65536 or bit32.band(groups, groups - 1) ~= 0 then
        return 0, 0
    end
    return groups, read_ptr(head, TABLE_DATA - TABLE_GROUPS)
end

-- Memory read for the searches: gives the frame back when its time is used up.
local searching = false -- true only inside the search, the one place that may wait
local frame_ms, frame_end = FRAME_MS, 0
local reads, read_ms = 0, 0

local function read(address: number, size: number): buffer?
    if searching and vise.perf.now_ms() >= frame_end then
        searching = false -- the other handler runs meanwhile
        vise.wait(0)
        searching = true
        frame_end = vise.perf.now_ms() + frame_ms
    end
    local from = vise.perf.now_ms()
    local b = vise.memory.read(address, size)
    reads += 1
    read_ms += vise.perf.now_ms() - from
    return b
end

-- The array of door records: found through one part of the table, then walked back to its
-- start. Every record begins with the same type pointer.
local records: { first: number, kind: number }? = nil
local record_retry = 0

local function kind_at(address: number): number
    local b = read(address, 8)
    return if b ~= nil then read_ptr(b, 0) else 0
end

local function find_records(): { first: number, kind: number }?
    if records ~= nil and kind_at(records.first) == records.kind then
        return records
    end
    records = nil
    if vise.perf.now_ms() < record_retry then
        return nil
    end
    record_retry = vise.perf.now_ms() + 5000
    local groups, data = door_table()
    local n = math.min(groups, READ_MAX // GROUP_BYTES)
    local b = if n > 0 then read(data, n * GROUP_BYTES) else nil
    for i = 0, if b ~= nil then n * GROUP_SLOTS - 1 else -1 do
        local group, slot = (i // GROUP_SLOTS) * GROUP_BYTES, i % GROUP_SLOTS
        local tag = buffer.readu8(b :: buffer, group + slot)
        local at = group + 0x10 + slot * 16
        -- A used slot's tag is the low 7 bits of its key; anything else is empty or torn.
        if tag < 0x80 and bit32.band(buffer.readu8(b :: buffer, at), 0x7F) == tag then
            local first = read_ptr(b :: buffer, at + 8)
            local id = read(first + ID_AT, 8)
            if id ~= nil and read_ptr(id, 0) == read_ptr(b :: buffer, at) then
                local kind = kind_at(first)
                for _ = 1, MAX_RECORDS do
                    if kind_at(first - RECORD_BYTES) ~= kind then
                        break
                    end
                    first -= RECORD_BYTES
                end
                records = { first = first, kind = kind }
                return records
            end
        end
    end
    return nil
end

-- Every door the game knows: its raw 64-bit id (low, high), its entry, and a buffer with the record at `at`.
local function all_doors(visit: (number, number, number, buffer, number) -> ())
    local list = find_records()
    if list == nil then
        return
    end
    local per_read = READ_MAX // RECORD_BYTES
    for from = 0, MAX_RECORDS - 1, per_read do
        local start = list.first + from * RECORD_BYTES
        local whole = read(start, per_read * RECORD_BYTES)
        local any = false
        for i = 0, per_read - 1 do
            local b, at = whole, i * RECORD_BYTES
            if b == nil then -- the end of readable memory is inside this part
                b, at = read(start + i * RECORD_BYTES, RECORD_BYTES), 0
            end
            if b ~= nil and read_ptr(b, at) == list.kind then
                any = true
                local low, high = buffer.readu32(b, at + ID_AT), buffer.readu32(b, at + ID_AT + 4)
                if low ~= 0 or high ~= 0 then
                    visit(low, high, start + i * RECORD_BYTES, b, at)
                end
            end
        end
        if not any then
            return
        end
    end
end

local function held(entry: number): boolean
    local flags = vise.memory.read(entry + FLAGS_AT, 4)
    return flags ~= nil and bit32.band(buffer.readu32(flags, 0), OURS) ~= 0
end

type Pool = { data: number, stride: number, slots: number, states: number, used: number }

local POOL_MS = 10000 -- the list can be replaced while the game loads, so look again
local known_pool: Pool? = nil
local pool_read = 0

local function object_pool(): Pool?
    if known_pool ~= nil and not (searching and vise.perf.now_ms() - pool_read > POOL_MS) then
        return known_pool
    end
    local at = find_base()
    local pool = if at ~= nil then read(at + OBJECT_POOL, 8) else nil
    local head = if pool ~= nil then read(read_ptr(pool, 0), 0x38) else nil
    if head == nil then
        return nil
    end
    pool_read = vise.perf.now_ms()
    known_pool = {
        data = read_ptr(head, 0),
        stride = buffer.readu32(head, 8),
        slots = math.min(buffer.readu32(head, 0x10), 0x1FFFF),
        states = read_ptr(head, 0x28),
        used = buffer.readu32(head, 0x30),
    }
    return known_pool
end

local function position_in(b: buffer, at: number): (number, number, number)
    -- x and y are kept as a 32 m block and the place inside it.
    return buffer.readf32(b, at) + buffer.readi16(b, at + 12) * 32,
        buffer.readf32(b, at + 4) + buffer.readi16(b, at + 14) * 32,
        buffer.readf32(b, at + 8)
end

local model_list: buffer? = nil

-- Where the game keeps what it knows about an object's model.
local function model_info(object: number): number?
    local at = find_base()
    local info = read(object + 0x20, 8)
    local index = if info ~= nil then read(read_ptr(info, 0) + 0x5C, 4) else nil
    if model_list == nil and at ~= nil then
        model_list = read(at + MODELS, 12)
    end
    local list = model_list
    if index == nil or list == nil then
        return nil
    end
    local slot = bit32.band(buffer.readu32(index, 0), 0x3FFFFF)
    local model = read(read_ptr(list, 0) + slot * buffer.readu32(list, MODEL_BYTES - MODELS), 8)
    return if model ~= nil then read_ptr(model, 0) else nil
end

local function model_of(object: number): string
    local info = model_info(object)
    local hash = if info ~= nil then read(info + 0x60, 8) else nil
    if hash == nil then
        return "?"
    end
    return string.format("0x%08X%08X", buffer.readu32(hash, 4), buffer.readu32(hash, 0))
end

local function request(id: string, layer: number, mask: number, value: number, clear: number)
    door("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, layer == 8, mask, value, clear)
end

-- True when the door ends up unlocked.
local function unlock(id: string, entry: number): boolean
    local mine = saved[id] or {}
    for _, layer in SCRIPT_LAYERS do
        local now = vise.memory.read(entry + LAYERS_AT + layer * 8, 8)
        if now == nil then
            return false
        end
        local mask = bit32.band(buffer.readu32(now, 0), OURS)
        local value = bit32.band(buffer.readu32(now, 4), OURS)
        -- Values that aren't ours are the game's: remember them, also when it set them anew.
        if mine[layer] == nil or mask ~= OURS or value ~= 0 then
            mine[layer] = { mask = mask, value = value }
        end
        saved[id] = mine
        request(id, layer, OURS, 0, 0)
        if broken ~= nil then
            return false
        end
        if not held(entry) then
            return true
        end
    end
    return false
end

-- Puts back the game's own values on the doors the game still knows.
local function restore()
    if next(saved) ~= nil then
        all_doors(function(low, high)
            local id = string.format("0x%08X%08X", high, low)
            local mine = saved[id]
            if mine ~= nil then
                for layer, was in mine do
                    request(id, layer, was.mask, was.value, OURS - was.mask)
                end
            end
        end)
    end
    saved, gave_up = {}, {}
end

local function in_mission(): boolean
    if not PAUSE_IN_MISSIONS or type(vise.gameui) ~= "table" then
        return false
    end
    local ok, flag = pcall(vise.gameui.mission_flag)
    return ok and flag == true
end

local function coords(handle: any): (number?, number, number)
    if not vise.native.handle_valid(handle) then
        return nil, 0, 0
    end
    local ok, x, y, z = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", handle, false)
    if not ok or type(x) ~= "number" then
        return nil, 0, 0
    end
    return x, y, z
end

type Spot = { x: number, y: number }

-- An object's own position is the door's hinge, so find its middle and its handle side.
-- `b` holds the object from +0x40: its right and forward directions, then its position.
local function door_spots(object: number, b: buffer): (Spot, Spot)
    local x, y = position_in(b, 0x30)
    local info = model_info(object)
    local size = if info ~= nil then read(info + 0x30, 0x18) else nil
    if size == nil then
        return { x = x, y = y }, { x = x, y = y }
    end
    local function along(side: number, front: number): Spot
        return {
            x = x + buffer.readf32(b, 0) * side + buffer.readf32(b, 0x10) * front,
            y = y + buffer.readf32(b, 4) * side + buffer.readf32(b, 0x14) * front,
        }
    end
    local low, high = buffer.readf32(size, 0), buffer.readf32(size, 0x10)
    local back, front = buffer.readf32(size, 4), buffer.readf32(size, 0x14)
    local wide = high - low >= front - back
    if not wide then
        low, high, back, front = back, front, low, high
    end
    local function spot(width: number): Spot
        local depth = (back + front) / 2
        return if wide then along(width, depth) else along(depth, width)
    end
    local middle = spot((low + high) / 2)
    local near_edge, far_edge = low, high
    if math.abs(low) > math.abs(high) then
        near_edge, far_edge = high, low
    end
    -- The hinge is at one edge on a normal door; otherwise the handle side can't be told.
    if math.abs(near_edge) > math.abs(far_edge) * 0.25 then
        return middle, middle
    end
    return middle, spot(far_edge * 0.88)
end

type Near = { id: string, entry: number, index: number, object: number, x: number, y: number, z: number, d: number, handle: Spot }

local function player(): (string?, number, number, number)
    local ok, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
    local x, y, z = coords(if ok then ped else nil)
    if x == nil then
        return nil, 0, 0, 0
    end
    return ped, x, y, z
end

local function distance(n: Near, x: number, y: number, z: number): number
    return math.sqrt((n.x - x) ^ 2 + (n.y - y) ^ 2 + (n.z - z) ^ 2)
end

-- Doors with an object within `range` metres; only locked ones unless `any`.
-- Worked out once per door: looking up its model is slow, and a locked door stays put.
local spots: { [string]: { index: number, x: number, y: number, middle: Spot, handle: Spot } } = {}
local doors_seen, doors_out = 0, 0 -- in the last search: records, and those with an object

local function find_doors(px: number, py: number, pz: number, range: number, any: boolean): { Near }
    local found: { Near } = {}
    local pool = object_pool()
    if pool == nil then
        return found
    end
    local seen, out = 0, 0
    local range_sq = range * range
    all_doors(function(low, high, entry, b, at)
        seen += 1
        local index = buffer.readu32(b, at + OBJECT_AT)
        local slot = bit32.band(index, 0x1FFFF)
        local locked = bit32.band(buffer.readu32(b, at + FLAGS_AT), OURS) ~= 0
        if index ~= 0x1FFFF and slot < pool.slots then
            out += 1
        end
        if index == 0x1FFFF or slot >= pool.slots or not (any or locked) then
            return
        end
        local object = pool.data + slot * pool.stride
        local place = read(object + 0x40, 0x40)
        if place ~= nil then
            local x, y, z = position_in(place, 0x30)
            local dx, dy, dz = x - px, y - py, z - pz
            if dx * dx + dy * dy + dz * dz <= range_sq then
                local id = string.format("0x%08X%08X", high, low)
                if not any and gave_up[id] then
                    return
                end
                local s = spots[id]
                if s == nil or s.index ~= index or s.x ~= x or s.y ~= y then
                    local middle, handle = door_spots(object, place)
                    s = { index = index, x = x, y = y, middle = middle, handle = handle }
                    spots[id] = s
                end
                local n = { id = id, entry = entry, index = index, object = object, x = s.middle.x, y = s.middle.y, z = z, d = 0, handle = s.handle }
                n.d = distance(n, px, py, pz)
                table.insert(found, n)
            end
        end
    end)
    doors_seen, doors_out = seen, out
    if out == 0 then -- nothing at all: what was remembered may be from before the world loaded
        known_pool, records = nil, nil
    end
    return found
end

-- Whether the door's object is still the one its record names. Costs 2.5 ms, so it is only
-- asked right before a prompt is made.
local function still_there(n: Near): boolean
    local pool = object_pool()
    local b = if pool ~= nil then vise.memory.read(pool.states + bit32.band(n.index, 0x1FFFF) * 4, 4) else nil
    if pool == nil or b == nil then
        return false
    end
    local now = buffer.readu32(b, 0)
    return bit32.band(now, 0x7FE0000) == bit32.band(n.index, 0xFFFE0000) and bit32.band(now, pool.used) == pool.used
end

local function closest_first(m: Near, n: Near): boolean
    return m.d < n.d
end

local function describe(n: Near): string
    local b = vise.memory.read(n.entry + FLAGS_AT, 0x74)
    local layers = ""
    if b ~= nil then
        for layer = 0, 12 do
            local at = LAYERS_AT - FLAGS_AT + layer * 8
            if at + 8 <= 0x74 and buffer.readu32(b, at) ~= 0 then
                layers ..= string.format(" %d:%X=%X", layer, buffer.readu32(b, at), buffer.readu32(b, at + 4))
            end
        end
    end
    return string.format("%.1f m, model %s, flags %X, layers%s", n.d, model_of(n.object),
        if b ~= nil then buffer.readu32(b, 0) else 0, layers)
end

local function openness(n: Near): number
    local ratio = door("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", n.id)
    return if type(ratio) == "number" then math.abs(ratio) else 0
end

-- For the log only: a call the game refuses is written down and doesn't stop the mod.
local function ask(name: string, sig: string, ...: any): any
    local ok, result = pcall(vise.native.call, name, sig, ...)
    return if ok then result else "failed"
end

-- Whether the game itself takes this object for a door, and whether it has a record.
local function door_side(model: string, x: number, y: number, z: number): string
    if model == "?" then
        return ""
    end
    local handle: any = nil
    for _, of_mission in { true, false } do
        if handle == nil then
            local h = ask("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h", x, y, z, 0.5, model, 0, of_mission)
            handle = if h ~= "failed" and vise.native.handle_valid(h) then h else nil
        end
    end
    if handle == nil then
        return ", no handle"
    end
    if ask("OBJECT::_IS_PROP_A_DOOR", "h->b", handle) ~= true then
        return ""
    end
    local id = ask("OBJECT::_GET_DOOR_FROM_ENTITY", "h->u64", handle)
    local known = if id ~= "failed" then ask("OBJECT::_HAS_DOOR_BEEN_REGISTERED", "u64->b", id) else "?"
    return string.format(", A DOOR, id %s, registered %s", tostring(id), tostring(known))
end

-- Models of the objects within 4 m, door or not: tells what a stuck "door" really is.
local function report_objects(px: number, py: number, pz: number): number
    local pool = object_pool()
    if pool == nil or pool.stride < 0x80 or pool.stride > READ_MAX then
        return 0
    end
    local count, used = 0, 0
    local per_read = READ_MAX // pool.stride
    for first = 0, pool.slots - 1, 1024 do
        local n = math.min(1024, pool.slots - first)
        local states = read(pool.states + first * 4, n * 4)
        for from = 0, if states ~= nil then n - 1 else -1, per_read do
            local some = math.min(per_read, n - from)
            local any = false
            for i = from, from + some - 1 do
                any = any or bit32.band(buffer.readu32(states :: buffer, i * 4), pool.used) == pool.used
            end
            local at = pool.data + (first + from) * pool.stride
            local b = if any then read(at, some * pool.stride) else nil
            for i = 0, if b ~= nil then some - 1 else -1 do
                if bit32.band(buffer.readu32(states :: buffer, (from + i) * 4), pool.used) == pool.used then
                    used += 1
                    local x, y, z = position_in(b :: buffer, i * pool.stride + 0x70)
                    local d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
                    if d <= 4 and count < 12 then
                        count += 1
                        local model = model_of(at + i * pool.stride)
                        log(string.format("object: %.1f m, model %s%s", d, model, door_side(model, x, y, z)))
                    end
                end
            end
        end
    end
    log(string.format("looked at %d of %d objects; %d doors known, %d of them out", used, pool.slots, doors_seen, doors_out))
    return count
end

local function report(px: number, py: number, pz: number, quiet: boolean)
    local near = find_doors(px, py, pz, NEAR, true)
    table.sort(near, closest_first)
    log(string.format("report at %.1f, %.1f, %.1f", px, py, pz))
    for i = 1, math.min(#near, 4) do
        log(string.format("near %d: %s", i, describe(near[i])))
    end
    local objects = report_objects(px, py, pz)
    if quiet then
        return
    end
    popup("DOOR REPORT SAVED", if #near > 0 and near[1].d <= 4
        then (if held(near[1].entry) then "This door is locked." else "This door isn't locked.")
        else string.format("No working door here. %d objects noted.", objects))
end

local trying: { near: Near, from: number, step: number, wait: number }? = nil

local function open(n: Near)
    log("unlocking: " .. describe(n))
    if not unlock(n.id, n.entry) then
        gave_up[n.id] = true
        if broken == nil then
            popup("DOOR STAYS LOCKED", "The game is holding this one shut.")
        end
        return
    end
    trying = { near = n, from = openness(n), step = 1, wait = 1 }
    door("OBJECT::_START_DOOR_SWING_AWAY_FROM_PLAYER", "u64,f32,b->", n.id, 1.0, false)
end

-- A second after each try, looks whether the door moved.
local function follow_up(dt: number)
    local t = trying
    if t == nil then
        return
    end
    t.wait -= dt
    if t.wait > 0 then
        return
    end
    local now = openness(t.near)
    log(string.format("try %d: open %.2f -> %.2f, %s", t.step, t.from, now, describe(t.near)))
    if math.abs(now - t.from) > 0.05 or now > 0.9 then
        trying = nil
    elseif t.step == 1 then
        t.step, t.wait = 2, 1
        door("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", t.near.id, 1.0, true, 6)
    else
        trying = nil
        popup("DOOR WON'T MOVE", "It's unlocked, but something else holds it shut.")
    end
end

local watched: { Near } = {}
local around: { number }? = nil -- where the player is, while a prompt may show
local reporting, timed = false, false
local quiet = false -- the report was not asked for with F2
local noted: { [string]: boolean } = {}
local notes_left = 60

-- A door was tried where no prompt shows: write down what is there, once per place.
local function note(why: string, px: number, py: number, pz: number)
    local place = string.format("%d,%d,%d", px // 3, py // 3, pz // 3)
    if not KEEP_NOTES or reporting or noted[place] or notes_left <= 0 then
        return
    end
    noted[place] = true
    notes_left -= 1
    log(string.format("no prompt here (%s)%s", why, if mission then ", a mission is on" else ""))
    reporting, quiet = true, true
end

local function search()
    local at = around
    if at == nil or stopped then
        return
    end
    local for_report = reporting
    reads, read_ms = 0, 0
    frame_ms = if for_report then REPORT_MS else FRAME_MS
    local from = vise.perf.now_ms()
    frame_end = from + frame_ms
    searching = true
    if for_report then
        report(at[1], at[2], at[3], quiet)
    else
        watched = find_doors(at[1], at[2], at[3], NEAR, false)
    end
    searching = false
    if for_report or not timed then
        timed = true
        log(string.format("search took %.1f s: %d reads, %.3f ms each, %d locked doors near",
            (vise.perf.now_ms() - from) / 1000, reads, read_ms / math.max(reads, 1), #watched))
    end
    if for_report then
        reporting = false
    end
end

local shown: { near: Near, prompt: number }? = nil
local was_opening = false
local retry = 0

local function hide()
    if shown ~= nil and Prompt.remove(shown.prompt) then
        shown = nil
    end
end

local function offer(px: number, py: number, pz: number, dt: number, key: boolean)
    local best: Near? = nil
    for _, n in watched do
        n.d = distance(n, px, py, pz)
        local reach = if shown ~= nil and shown.near.id == n.id then HIDE_AT else SHOW_AT
        if n.d <= reach and (best == nil or n.d < best.d) and not gave_up[n.id] and held(n.entry) then
            best = n
        end
    end
    if shown ~= nil and (best == nil or best.id ~= shown.near.id or not Prompt.exists(shown.prompt)) then
        hide()
    end
    retry -= dt
    if best ~= nil and shown == nil and retry <= 0 and not still_there(best) then
        retry = 1
    elseif best ~= nil and shown == nil and retry <= 0 then
        local words = if vise.input.pad_connected() then "UNLOCK DOOR" else "UNLOCK DOOR (OR " .. KEY_UNLOCK .. ")"
        -- At the player's height: a door's own position can be on the floor.
        local id, why = Prompt.at(best.handle.x, best.handle.y, pz + 0.3, words)
        if id ~= nil then
            shown = { near = best, prompt = id }
        else
            log("no prompt: " .. tostring(why))
        end
        retry = 1
    end
    if shown ~= nil then
        local n = shown.near
        local pressed = Prompt.pressed(shown.prompt)
        if pressed or key then
            hide()
            open(n)
        end
    end
end

vise.on_tick(function(dt: number)
    if stopped or not vise.native.available() then
        return
    end
    if vise.input.just_pressed(KEY_REPORT) then
        reporting, quiet = true, false
        popup("WRITING DOOR REPORT", "Stay here for a few seconds.")
    end
    -- Read every tick, so a press away from a door isn't kept for the next one.
    local key = vise.input.just_pressed(KEY_UNLOCK)
    mission_check -= dt
    if mission_check <= 0 then
        mission_check = 1
        local busy = in_mission()
        if busy and not mission and next(saved) ~= nil then
            restore()
        end
        mission = busy
    end
    local ped, px, py, pz = player()
    if KEEP_NOTES and mission and key and ped ~= nil then
        log("no prompt here (E pressed), a mission is on")
    end
    if ped == nil or mission or door("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false) == true then
        around = nil
        hide()
    else
        around = { px, py, pz }
        local prompted = shown ~= nil
        offer(px, py, pz, dt, key)
        local opening = ask("PED::IS_PED_OPENING_DOOR", "h->b", ped) == true
        if not prompted and shown == nil and trying == nil then
            if key then
                note("E pressed", px, py, pz)
            elseif opening and not was_opening then
                note("opening a door", px, py, pz)
            end
        end
        was_opening = opening
    end
    follow_up(dt)
    if broken ~= nil then
        stopped = true
        hide()
        popup("DOOR MOD STOPPED", broken)
    end
end)

vise.on_tick(function()
    if vise.native.available() then
        search()
    end
    vise.wait(500)
end)

vise.on_unload(function(reason: string)
    if reason ~= "shutdown" and next(saved) ~= nil then
        pcall(restore)
    end
end)

log("loaded: walk up to a locked door for the prompt, " .. KEY_REPORT .. " writes a report")
