local api = require("api")

-- Glider Bar: a hotbar of gliders in Minecraft style. Scroll the mouse wheel
-- over it to pick another glider: it is put on your back (the game deploys
-- whatever glider you wear, so the usual glider key stays the same).
-- Settings (Addons window -> Installed -> Glider Bar settings, or a right
-- click on the small button at the end of the bar): the wheel only over the
-- bar, or Shift / Ctrl / Alt + wheel anywhere on the screen; full bar or one
-- cell; the glider name under the bar. Drag a glider from the bag onto a
-- slot, right-click a slot to clear it, Ctrl-drag (Shift-drag when Ctrl
-- scrolls) moves the bar, a left click on the small button switches between
-- the full bar and one cell.
local addon = {
    name = "Glider Bar",
    author = "Ako/Defou1t",
    desc = "Hotbar of gliders: scroll over it to wear another glider.",
    version = "1.4.0"
}

-- Kept at the Addon root, so replacing this folder never loses the setup.
local DATA_FILE = "glider_bar_data.lua"
-- Reloading from the Addons window leaves the old copy running (its bar,
-- wheel catcher and handlers) until the client restarts; copies fought over
-- the glider. The newest copy writes its id here, older copies retire.
local OWNER_FILE = "glider_bar_owner.lua"
-- The last steps (wheel, equip, worn glider), to see what happened in game.
local DEBUG_FILE = "glider_bar_debug.lua"

local C = {
    MAX_SLOTS = 9,
    SLOT = 42,             -- slot size
    GAP = 6,
    PAD = 8,
    EQUIP_DELAY_MS = 350,  -- scrolling through slots equips only where it stops
    STEADY_MS = 400,       -- no equip while the height still changes (gliding, falling)
    STEADY_Z = 0.3,
    GIVE_UP_MS = 15000,    -- a wanted glider not worn by then is dropped
    SYNC_MS = 500,         -- the worn glider is read twice a second
    SAVE_DELAY_MS = 2000,
    -- Debuff 4622: time left until a glider can be opened again (it comes
    -- with opening one). The border is gold only without it.
    GLIDER_CD_DEBUFF = "4622",
    CD_GUESS_MS = 4000,    -- countdown when the client gives no time left
    FAST_SYNC_MS = 200,    -- read 5 times a second while it runs
    KEY_NOTE_MS = 3000,
    AUTO_WEAR_MS = 15000,  -- nothing on the back this long: put a glider on, then retry as often
}
local WHEEL_KEYS = {"off", "shift", "ctrl", "alt"}
local KEY_TITLES = {shift = "Shift", ctrl = "Ctrl", alt = "Alt", off = "off"}
local KEY_OPTIONS = {
    off = "Wheel only over the bar",
    shift = "Shift + wheel anywhere",
    ctrl = "Ctrl + wheel anywhere",
    alt = "Alt + wheel anywhere",
}

local state = {
    slots = {},            -- [i] = {id = "itemType", name = "...", path = "..."}
    selected = 1,
    compact = false,
    wheelKey = "off",      -- held with the wheel anywhere: shift / ctrl / alt / off (only over the bar)
    showName = true,       -- the glider name under the bar
    autoWear = true,       -- an empty back gets the shown glider again
    x = 900,
    y = 900,
}

local ui = {slots = {}}
local idSuffix = ""
local dirty, saveAtMs = false, nil
local pending = nil        -- {index, ms, since} glider to put on
local wornName, wornId = nil, nil
local lastSyncMs = -100000
local autoAtMs, autoTries = nil, 0  -- next automatic try; nil while something is on the back
local heights = {}         -- recent {ms, z} of the player
local alive = true
local instanceId = ""
local lastOwnerCheckMs = -100000
local debugLines, debugDirty, debugWriteMs = {}, false, -100000

local function log(message)
    pcall(function() api.Log:Info("[Glider Bar] " .. tostring(message)) end)
end

local function nowMs()
    local ok, value = pcall(function() return api.Time:GetUiMsec() end)
    return ok and tonumber(value) or 0
end

-- ============================================================ storage

local function note(text)
    debugLines[#debugLines + 1] = string.format("%.1f", nowMs() / 1000) .. " " .. tostring(text)
    while #debugLines > 80 do table.remove(debugLines, 1) end
    debugDirty = true
end

local function ownedByOther()
    local ok, onDisk = pcall(api.File.Read, api.File, OWNER_FILE)
    return ok and type(onDisk) == "table" and onDisk.owner ~= nil and tostring(onDisk.owner) ~= instanceId
end

local function retire()
    if not alive then return end
    alive = false
    pending = nil
    pcall(function() if ui.win then ui.win:Show(false) end end)
    pcall(function() if ui.catcher then ui.catcher:Show(false) end end)
    pcall(function() if ui.settings then ui.settings.win:Show(false) end end)
    log("An older copy (" .. instanceId .. ") switched itself off: a newer one is running.")
end

local function writeNow()
    dirty, saveAtMs = false, nil
    if ownedByOther() then return retire() end
    local ok, err = pcall(api.File.Write, api.File, DATA_FILE, state)
    if not ok then log("Save failed: " .. tostring(err)) end
end

local function saveLater()
    dirty = true
    saveAtMs = saveAtMs or (nowMs() + C.SAVE_DELAY_MS)
end

local function load()
    local ok, loaded = pcall(api.File.Read, api.File, DATA_FILE)
    if not ok or type(loaded) ~= "table" then return end
    if type(loaded.slots) == "table" then
        for index = 1, C.MAX_SLOTS do
            local slot = loaded.slots[index]
            if type(slot) == "table" and tonumber(slot.id) then
                state.slots[index] = {id = tostring(slot.id), name = tostring(slot.name or ""), path = slot.path}
            end
        end
    end
    state.selected = math.min(math.max(math.floor(tonumber(loaded.selected) or 1), 1), C.MAX_SLOTS)
    state.compact = loaded.compact == true
    if loaded.shiftWheel == false then state.wheelKey = "off" end
    if KEY_TITLES[tostring(loaded.wheelKey)] then state.wheelKey = tostring(loaded.wheelKey) end
    if loaded.showName == false then state.showName = false end
    if loaded.autoWear == false then state.autoWear = false end
    for _, key in ipairs({"x", "y"}) do
        if tonumber(loaded[key]) then state[key] = tonumber(loaded[key]) end
    end
end

-- ============================================================ game

local function bagCapacity()
    local ok, cap = pcall(api.Bag.Capacity, api.Bag)
    return ok and tonumber(cap) or 150
end

local function bagItem(slot)
    local ok, info = pcall(api.Bag.GetBagItemInfo, api.Bag, 1, slot)
    if ok and type(info) == "table" then return info end
    return nil
end

local function findInBag(id)
    for slot = 1, bagCapacity() do
        local info = bagItem(slot)
        if info and tostring(info.itemType) == tostring(id) then return slot, info end
    end
    return nil
end

local function pickedBagItem()
    local ok, slot = pcall(api.Cursor.GetCursorPickedBagItemIndex, api.Cursor)
    slot = ok and tonumber(slot)
    if not slot or slot == 0 then return nil end
    local info = bagItem(slot)
    if info and tonumber(info.itemType) and tonumber(info.itemType) > 0 then return info end
    return nil
end

-- What is on your back now: name and item type (when the client gives it).
-- The third value is true when the client could not be asked at all.
local function readWorn()
    local slot = EQUIP_SLOT and EQUIP_SLOT.BACKPACK
    if not slot then return nil, nil, true end
    local ok, info = pcall(function() return api.Equipment:GetEquippedItemTooltipInfo(slot) end)
    if not ok then return nil, nil, true end
    if type(info) ~= "table" or type(info.name) ~= "string" or info.name == "" then return nil, nil end
    local id = tonumber(info.itemType) or tonumber(info.itemTypeId) or tonumber(info.type)
    return info.name, id and tostring(id) or nil
end

-- The glider cooldown debuff on you: its time left in ms, true when the
-- client gives none, nil when it is not there.
local lastDebuffs = ""
local function gliderCooldown()
    local ok, count = pcall(function() return api.Unit:UnitDeBuffCount("player") end)
    count = ok and tonumber(count) or 0
    local found, ids = nil, {}
    for index = 1, math.min(count, 40) do
        local okBuff, debuff = pcall(function() return api.Unit:UnitDeBuff("player", index) end)
        if okBuff and type(debuff) == "table" then
            local id = debuff.buff_id or debuff.buffId or debuff.id
            ids[#ids + 1] = tostring(id)
            if tostring(id) == C.GLIDER_CD_DEBUFF then found = tonumber(debuff.timeLeft) or true end
        end
    end
    -- Journal: the debuffs on you whenever the set changes.
    table.sort(ids)
    local key = table.concat(ids, ",")
    if key ~= lastDebuffs then
        lastDebuffs = key
        note("debuffs: " .. (key ~= "" and key or "none"))
    end
    return found
end

local synced = false       -- the first reading after loading is no swap
local cdSeenMs = nil       -- when the current debuff was first seen
local cool = false         -- the glider cannot be opened yet

local function isWorn(slot)
    if not slot or not wornName then return false end
    if wornId and slot.id == wornId then return true end
    return slot.name ~= "" and slot.name == wornName
end

local function playerHeight()
    local ok, a, b, c = pcall(function() return api.Unit:UnitWorldPosition("player") end)
    if not ok then return nil end
    if type(a) == "table" then return tonumber(a.z or a[3]) end
    return tonumber(c)
end

-- True while the player is not going up or down (gliding, falling, jumping):
-- taking a glider off in the air would drop you.
local function steady(ms)
    local z = playerHeight()
    if not z then return true end
    heights[#heights + 1] = {ms = ms, z = z}
    while #heights > 1 and ms - heights[1].ms > C.STEADY_MS do table.remove(heights, 1) end
    if ms - heights[1].ms < C.STEADY_MS * 0.75 then return false end
    for _, entry in ipairs(heights) do
        if math.abs(entry.z - z) > C.STEADY_Z then return false end
    end
    return true
end

-- ============================================================ bar

local refresh

local function filledCount()
    local n = 0
    for index = 1, C.MAX_SLOTS do if state.slots[index] then n = n + 1 end end
    return n
end

-- Shown slots: every filled one plus one empty after the last (to drop on).
local function shownSlots()
    local last = 0
    for index = 1, C.MAX_SLOTS do if state.slots[index] then last = index end end
    return math.min(math.max(last + 1, 1), C.MAX_SLOTS)
end

local function setStatus(text)
    if ui.name then ui.name:SetText(text or "") end
end

local function selectSlot(index, now)
    local slot = state.slots[index]
    if not slot then return end
    if state.selected ~= index then
        state.selected = index
        saveLater()
    end
    if isWorn(slot) then
        pending = nil
    else
        local ms = nowMs()
        pending = {index = index, ms = now and ms or (ms + C.EQUIP_DELAY_MS), since = ms}
    end
    refresh()
end

-- Wheel: next / previous filled slot, round the bar.
local function step(direction)
    if filledCount() == 0 then
        setStatus("Drag a glider from the bag onto the bar.")
        return
    end
    local index = state.selected
    for _ = 1, C.MAX_SLOTS do
        index = (index - 1 + direction) % C.MAX_SLOTS + 1
        if state.slots[index] then break end
    end
    note("wheel " .. direction .. " -> slot " .. index .. " " .. tostring(state.slots[index] and state.slots[index].name))
    selectSlot(index, false)
end

local function equipPending(ms)
    if not pending or ms < pending.ms then return end
    local slot = state.slots[pending.index]
    if not slot or pending.index ~= state.selected or isWorn(slot) then
        pending = nil
        return refresh()
    end
    if ms - pending.since > C.GIVE_UP_MS then
        note("gave up on " .. slot.name .. (pending.waited and " (never steady)" or ""))
        setStatus(slot.name .. ": could not put it on (combat, in the air or no free back slot?)")
        pending = nil
        return
    end
    if not steady(ms) then
        if not pending.waited then note("waiting: height changes (z=" .. tostring(playerHeight()) .. ")") end
        pending.waited = true
        return
    end
    local bagSlot = findInBag(slot.id)
    if not bagSlot then
        note(slot.name .. " (id " .. slot.id .. ") not found in the bag")
        setStatus(slot.name .. " is not in the bag.")
        pending = nil
        return
    end
    local ok, err = pcall(function() api.Bag:EquipBagItem(bagSlot, false) end)
    note("EquipBagItem(" .. bagSlot .. ") for " .. slot.name .. (ok and "" or (" failed: " .. tostring(err))))
    if not ok then log("Equip failed: " .. tostring(err)) end
    -- Checked again after the sync shows what is worn; retried until GIVE_UP_MS.
    pending.ms = ms + 1200
end

-- The glider sometimes comes off by itself (after a pack, for one) and stays
-- off. With nothing on the back for 15 s the shown glider is put on again, or
-- the first other one of the bar that is in the bag; one try every 15 s.
local function autoWear(ms)
    if not state.autoWear or pending or not autoAtMs or ms < autoAtMs then return end
    if not steady(ms) then return end
    -- Asked again right before: a pack may have been picked up since the last sync.
    local name, _, failed = readWorn()
    if name or failed then
        autoAtMs = nil
        return
    end
    autoAtMs = ms + C.AUTO_WEAR_MS
    autoTries = autoTries + 1
    local slot = state.slots[state.selected]
    local bagSlot = slot and findInBag(slot.id)
    for index = 1, C.MAX_SLOTS do
        if bagSlot then break end
        slot = state.slots[index]
        bagSlot = slot and findInBag(slot.id)
    end
    -- Only the first tries go to the journal, so it is not filled with them.
    if not bagSlot then
        if autoTries == 1 then note("back empty: no glider of the bar is in the bag") end
        return
    end
    local ok, err = pcall(function() api.Bag:EquipBagItem(bagSlot, false) end)
    if autoTries <= 3 or not ok then
        note("back empty, try " .. autoTries .. ": EquipBagItem(" .. bagSlot .. ") for " .. slot.name
            .. (ok and "" or (" failed: " .. tostring(err))))
    end
end

local function setSlot(index, info)
    local id = tostring(info.itemType)
    for other = 1, C.MAX_SLOTS do
        if other ~= index and state.slots[other] and state.slots[other].id == id then state.slots[other] = nil end
    end
    state.slots[index] = {id = id, name = tostring(info.name or ("Item " .. id)), path = info.path}
    saveLater()
    if not state.slots[state.selected] then state.selected = index end
    refresh()
end

local function onSlotClick(index, button)
    local kind = tostring(button or ""):lower()
    if kind:find("right", 1, true) or kind == "rbutton" then
        if state.slots[index] then
            setStatus("Removed " .. state.slots[index].name)
            state.slots[index] = nil
            pending = pending and pending.index ~= index and pending or nil
            if index == state.selected then
                -- The worn glider, else the first one left.
                local first
                for other = C.MAX_SLOTS, 1, -1 do
                    if state.slots[other] then first = other end
                end
                for other = 1, C.MAX_SLOTS do
                    if isWorn(state.slots[other]) then first = other end
                end
                state.selected = first or 1
            end
            saveLater()
            refresh()
        end
        return
    end
    local info = pickedBagItem()
    if info then
        pcall(api.Cursor.ClearCursor, api.Cursor)
        return setSlot(index, info)
    end
    if state.slots[index] then selectSlot(index, true) end
end

local function onSlotDrop(index)
    local info = pickedBagItem()
    if not info then return end
    pcall(api.Cursor.ClearCursor, api.Cursor)
    setSlot(index, info)
end

-- Every handler checks first that this copy is still the newest one (the
-- per-frame loop every 2 s, clicks and the wheel every time).
local function guarded(fn, loop)
    return function(...)
        if not alive then return end
        local ms = nowMs()
        if not loop or ms - lastOwnerCheckMs >= 2000 then
            lastOwnerCheckMs = ms
            if ownedByOther() then return retire() end
        end
        local ok, err = pcall(fn, ...)
        if not ok then log("Error: " .. tostring(err)) end
    end
end

local function makeBorder(parent)
    local size = 2
    local parts = {}
    local function piece(a1, x1, y1, a2, x2, y2, horizontal)
        local d = parent:CreateColorDrawable(1, 0.8, 0.2, 0, "overlay")
        d:AddAnchor(a1, parent, x1, y1)
        d:AddAnchor(a2, parent, x2, y2)
        if horizontal then d:SetHeight(size) else d:SetWidth(size) end
        parts[#parts + 1] = d
    end
    piece("TOPLEFT", -size, -size, "TOPRIGHT", size, -size, true)
    piece("BOTTOMLEFT", -size, size, "BOTTOMRIGHT", size, size, true)
    piece("TOPLEFT", -size, -size, "BOTTOMLEFT", -size, size, false)
    piece("TOPRIGHT", size, -size, "BOTTOMRIGHT", size, size, false)
    return parts
end

local function setBorder(parts, r, g, b, a)
    for _, d in ipairs(parts) do pcall(function() d:SetColor(r, g, b, a) end) end
end

local function setIcon(slotWidget, path)
    if slotWidget._path == path then return end
    slotWidget._path = path
    pcall(function() F_SLOT.SetIconBackGround(slotWidget, path) end)
end

-- Shift + wheel anywhere: a transparent full-screen window, shown only while
-- Shift is held, takes the wheel (addons only get the wheel over their own
-- widgets). While it is up it also takes clicks, so Shift-click on the world
-- does not work during that time.
local function createWheelCatcher()
    local catcher = api.Interface:CreateEmptyWindow("glider_bar_wheel" .. idSuffix, "UIParent")
    ui.catcher = catcher
    catcher:RemoveAllAnchors()
    catcher:AddAnchor("TOPLEFT", "UIParent", 0, 0)
    catcher:AddAnchor("BOTTOMRIGHT", "UIParent", 0, 0)
    local fill = catcher:CreateColorDrawable(0, 0, 0, 0.01, "background")
    fill:AddAnchor("TOPLEFT", catcher, 0, 0)
    fill:AddAnchor("BOTTOMRIGHT", catcher, 0, 0)
    catcher:SetHandler("OnWheelUp", guarded(function() step(-1) end))
    catcher:SetHandler("OnWheelDown", guarded(function() step(1) end))
    catcher:Show(false)
    ui.catcherShown = false
end

local function keyDown(key)
    local ok, down = pcall(function()
        if key == "shift" then return api.Input:IsShiftKeyDown() end
        if key == "ctrl" then return api.Input:IsControlKeyDown() end
        if key == "alt" then return api.Input:IsAltKeyDown() end
        return false
    end)
    return ok and down == true
end

local function updateCatcher()
    if not ui.catcher then return end
    local want = keyDown(state.wheelKey)
    if want ~= ui.catcherShown then
        ui.catcherShown = want
        ui.catcher:Show(want)
    end
end

local function createBar()
    local win = api.Interface:CreateEmptyWindow("glider_bar" .. idSuffix, "UIParent")
    ui.win = win
    win:RemoveAllAnchors()
    win:AddAnchor("TOPLEFT", "UIParent", state.x, state.y)
    local bg = win:CreateColorDrawable(0, 0, 0, 0.45, "background")
    bg:AddAnchor("TOPLEFT", win, 0, 0)
    bg:AddAnchor("BOTTOMRIGHT", win, 0, 0)
    win:SetHandler("OnWheelUp", guarded(function() step(-1) end))
    win:SetHandler("OnWheelDown", guarded(function() step(1) end))
    pcall(function() win:EnableDrag(true) end)
    win:SetHandler("OnDragStart", guarded(function()
        if keyDown(state.wheelKey == "ctrl" and "shift" or "ctrl") then
            win:StartMoving()
            pcall(api.Cursor.ClearCursor, api.Cursor)
            pcall(function() api.Cursor:SetCursorImage(CURSOR_PATH.MOVE, 0, 0) end)
        end
    end))
    win:SetHandler("OnDragStop", guarded(function()
        win:StopMovingOrSizing()
        pcall(api.Cursor.ClearCursor, api.Cursor)
        local x, y = win:GetEffectiveOffset()
        state.x, state.y = tonumber(x) or state.x, tonumber(y) or state.y
        saveLater()
    end))
    for index = 1, C.MAX_SLOTS do
        local slot = CreateItemIconButton("glider_bar_slot_" .. index .. idSuffix, win)
        pcall(function() F_SLOT.ApplySlotSkin(slot, slot.back, SLOT_STYLE.BAG_DEFAULT) end)
        slot:SetExtent(C.SLOT, C.SLOT)
        pcall(function() slot:RegisterForClicks("LeftButton") end)
        pcall(function() slot:RegisterForClicks("RightButton", false) end)
        slot:SetHandler("OnClick", guarded(function(_, button) onSlotClick(index, button) end))
        slot:SetHandler("OnDragReceive", guarded(function() onSlotDrop(index) end))
        slot:SetHandler("OnWheelUp", guarded(function() step(-1) end))
        slot:SetHandler("OnWheelDown", guarded(function() step(1) end))
        slot.border = makeBorder(slot)
        ui.slots[index] = slot
    end
    ui.name = win:CreateChildWidget("label", "glider_bar_name" .. idSuffix, 0, true)
    ui.name:SetExtent(400, 16)
    if ui.name.style then
        ui.name.style:SetAlign(ALIGN.LEFT)
        ui.name.style:SetFontSize(13)
        ui.name.style:SetColor(1, 0.9, 0.6, 1)
    end
    ui.toggle = api.Interface:CreateWidget("button", "glider_bar_toggle" .. idSuffix, win)
    pcall(function() api.Interface:ApplyButtonSkin(ui.toggle, BUTTON_BASIC.DEFAULT) end)
    ui.toggle:SetExtent(18, C.SLOT)
    pcall(function() ui.toggle:RegisterForClicks("LeftButton") end)
    pcall(function() ui.toggle:RegisterForClicks("RightButton", false) end)
    ui.toggle:SetHandler("OnClick", guarded(function(_, button)
        local kind = tostring(button or ""):lower()
        if kind:find("right", 1, true) or kind == "rbutton" then
            -- Right click: the settings window.
            return ui.openSettings()
        else
            state.compact = not state.compact
        end
        saveLater()
        refresh()
    end))
    win:Show(true)
end

refresh = function()
    if not ui.win then return end
    local count = state.compact and 1 or shownSlots()
    local x = C.PAD
    for index = 1, C.MAX_SLOTS do
        local slot = ui.slots[index]
        local visible = (state.compact and index == state.selected) or (not state.compact and index <= count)
        slot:Show(visible)
        if visible then
            slot:RemoveAllAnchors()
            slot:AddAnchor("TOPLEFT", ui.win, x, C.PAD)
            x = x + C.SLOT + C.GAP
            local item = state.slots[index]
            setIcon(slot, item and item.path or nil)
            if index == state.selected and item then
                if isWorn(item) and not cool then setBorder(slot.border, 1, 0.8, 0.2, 1)  -- ready to glide
                else setBorder(slot.border, 0.6, 0.6, 0.6, 1) end                       -- going on / cooldown
            else
                setBorder(slot.border, 1, 1, 1, 0)
            end
        end
    end
    ui.toggle:RemoveAllAnchors()
    ui.toggle:AddAnchor("TOPLEFT", ui.win, x, C.PAD)
    ui.toggle:SetText(state.compact and ">" or "<")
    local width = x + 18 + C.PAD
    ui.win:SetExtent(math.max(width, state.compact and 80 or 120), C.SLOT + C.PAD * 2 + (state.showName and 18 or 0))
    ui.name:RemoveAllAnchors()
    ui.name:AddAnchor("TOPLEFT", ui.win, C.PAD, C.SLOT + C.PAD + 2)
    ui.name:Show(state.showName)
    local item = state.slots[state.selected]
    if ui.keyNoteUntil and nowMs() < ui.keyNoteUntil then
        local key = KEY_TITLES[state.wheelKey]
        setStatus(state.wheelKey == "off" and "Wheel anywhere: off (only over the bar)"
            or ("Wheel anywhere while holding " .. key .. "; move the bar: " .. (state.wheelKey == "ctrl" and "Shift" or "Ctrl") .. "-drag"))
    elseif not item then
        setStatus(filledCount() == 0 and "Drag gliders here" or "")
    elseif pending then
        setStatus(item.name .. "...")
    elseif cool and isWorn(item) then
        setStatus(item.name .. "  (" .. math.ceil((ui.coolLeft or 0) / 1000) .. "s)")
    else
        setStatus(item.name)
    end
end

-- ============================================================ settings

local function makeLabel(parent, id, text, x, y, width, height, size, align)
    local label = parent:CreateChildWidget("label", id, 0, true)
    label:SetExtent(width, height)
    label:RemoveAllAnchors()
    label:AddAnchor("TOPLEFT", parent, x, y)
    label:SetText(text or "")
    if label.style then
        label.style:SetAlign(align or ALIGN.LEFT)
        label.style:SetFontSize(size or 14)
        label.style:SetColor(0.08, 0.035, 0.01, 1)
    end
    label:Show(true)
    return label
end

local function makeButton(parent, id, text, x, y, width, height, callback)
    local button = parent:CreateChildWidget("button", id, 0, true)
    pcall(function() api.Interface:ApplyButtonSkin(button, BUTTON_BASIC.DEFAULT) end)
    button:SetExtent(width, height)
    button:RemoveAllAnchors()
    button:AddAnchor("TOPLEFT", parent, x, y)
    button:SetText(text)
    button:SetHandler("OnClick", guarded(callback))
    button:Show(true)
    return button
end

local function refreshSettings()
    local s = ui.settings
    if not s then return end
    for key, button in pairs(s.keyButtons) do
        button:SetText((state.wheelKey == key and ">  " or "") .. KEY_OPTIONS[key] .. (state.wheelKey == key and "  <" or ""))
    end
    s.viewBtn:SetText(state.compact and "View: one cell" or "View: full bar")
    s.nameBtn:SetText(state.showName and "Glider name: On" or "Glider name: Off")
    s.autoBtn:SetText(state.autoWear and "Empty back: put the glider on (every 15 s): On" or "Empty back: put the glider on (every 15 s): Off")
    s.moveLabel:SetText("Move the bar: " .. (state.wheelKey == "ctrl" and "Shift" or "Ctrl") .. " + drag it.")
end

local SETTINGS_W, SETTINGS_H = 440, 374

local function createSettings()
    local win = api.Interface:CreateEmptyWindow("glider_bar_settings" .. idSuffix, "UIParent")
    win:SetExtent(SETTINGS_W, SETTINGS_H)
    local paper = win:CreateColorDrawable(0.93, 0.86, 0.69, 0.98, "background")
    paper:AddAnchor("TOPLEFT", win, 0, 0)
    paper:AddAnchor("BOTTOMRIGHT", win, 0, 0)
    win:RemoveAllAnchors()
    local screenW = tonumber(api.Interface:GetScreenWidth()) or 1920
    local screenH = tonumber(api.Interface:GetScreenHeight()) or 1080
    win:AddAnchor("TOPLEFT", "UIParent", math.floor((screenW - SETTINGS_W) / 2), math.floor((screenH - SETTINGS_H) / 2))
    pcall(function() win:EnableDrag(true) end)
    win:SetHandler("OnDragStart", guarded(function() win:StartMoving() end))
    win:SetHandler("OnDragStop", guarded(function() win:StopMovingOrSizing() end))
    local s = {win = win, keyButtons = {}}
    ui.settings = s
    makeLabel(win, "glider_bar_set_title" .. idSuffix, "Glider Bar settings", 12, 10, SETTINGS_W - 24, 28, 20, ALIGN.CENTER)
    makeButton(win, "glider_bar_set_close" .. idSuffix, "X", SETTINGS_W - 34, 7, 27, 27, function() win:Show(false) end)
    makeLabel(win, "glider_bar_set_h1" .. idSuffix, "Change the glider with the mouse wheel:", 16, 46, SETTINGS_W - 32, 20, 14)
    for index, key in ipairs(WHEEL_KEYS) do
        s.keyButtons[key] = makeButton(win, "glider_bar_set_key_" .. key .. idSuffix, KEY_OPTIONS[key],
            16, 70 + (index - 1) * 32, SETTINGS_W - 32, 28, function()
                state.wheelKey = key
                saveLater()
                refreshSettings()
                refresh()
            end)
    end
    makeLabel(win, "glider_bar_set_warn1" .. idSuffix, "While that key is held, mouse clicks reach only the bar (no Shift-click", 16, 202, SETTINGS_W - 32, 18, 12)
    makeLabel(win, "glider_bar_set_warn2" .. idSuffix, "links into chat or the auction): pick a key you never click with.", 16, 220, SETTINGS_W - 32, 18, 12)
    s.viewBtn = makeButton(win, "glider_bar_set_view" .. idSuffix, "", 16, 250, 196, 28, function()
        state.compact = not state.compact
        saveLater()
        refreshSettings()
        refresh()
    end)
    s.nameBtn = makeButton(win, "glider_bar_set_name" .. idSuffix, "", 228, 250, 196, 28, function()
        state.showName = not state.showName
        saveLater()
        refreshSettings()
        refresh()
    end)
    s.autoBtn = makeButton(win, "glider_bar_set_auto" .. idSuffix, "", 16, 284, SETTINGS_W - 32, 28, function()
        state.autoWear = not state.autoWear
        saveLater()
        refreshSettings()
    end)
    s.moveLabel = makeLabel(win, "glider_bar_set_move" .. idSuffix, "", 16, 324, SETTINGS_W - 32, 18, 13)
    makeLabel(win, "glider_bar_set_slots" .. idSuffix, "Drag gliders from the bag onto the bar; right-click a slot removes it.", 16, 344, SETTINGS_W - 32, 18, 12)
    win:Show(false)
end

ui.openSettings = function()
    if not ui.settings then createSettings() end
    refreshSettings()
    local win = ui.settings.win
    local open = win.IsVisible and win:IsVisible()
    win:Show(not open)
end

-- ============================================================ loop

local function onUpdate()
    if not alive then return end
    local ms = nowMs()
    updateCatcher()
    if ms - lastSyncMs >= ((cool or pending) and C.FAST_SYNC_MS or C.SYNC_MS) then
        lastSyncMs = ms
        local name, id, failed = readWorn()
        if name or failed then
            autoAtMs, autoTries = nil, 0
        elseif not autoAtMs then
            autoAtMs = ms + C.AUTO_WEAR_MS
        end
        local cd = gliderCooldown()
        if name ~= wornName or id ~= wornId then
            note("worn: " .. tostring(name) .. " id " .. tostring(id))
            wornName, wornId = name, id
            if pending and isWorn(state.slots[pending.index]) then pending = nil end
            -- Put on some other way (bag, hotkey): the bar follows.
            if not pending then
                for index = 1, C.MAX_SLOTS do
                    if isWorn(state.slots[index]) and index ~= state.selected then
                        state.selected = index
                        saveLater()
                    end
                end
            end
            refresh()
        end
        synced = true
        local left = 0
        if cd then
            cdSeenMs = cdSeenMs or ms
            left = type(cd) == "number" and cd or math.max(C.CD_GUESS_MS - (ms - cdSeenMs), 500)
        else
            cdSeenMs = nil
        end
        local wasCool = cool
        cool = left > 0
        if cool ~= wasCool then
            note(cool and ("cooldown on: debuff 4622 timeLeft=" .. tostring(cd)) or "cooldown off")
        end
        if cool ~= wasCool or (cool and math.ceil(left / 1000) ~= math.ceil((ui.coolLeft or 0) / 1000)) then
            ui.coolLeft = left
            refresh()
        end
        ui.coolLeft = left
        if ui.keyNoteUntil and ms >= ui.keyNoteUntil then
            ui.keyNoteUntil = nil
            refresh()
        end
    end
    if pending then equipPending(ms) else autoWear(ms) end
    if dirty and saveAtMs and ms >= saveAtMs then writeNow() end
    if alive and debugDirty and ms - debugWriteMs >= 3000 then
        debugDirty, debugWriteMs = false, ms
        pcall(api.File.Write, api.File, DEBUG_FILE, {lines = debugLines})
    end
end

local function OnLoad()
    -- Reloading from the Addons window keeps the old copy's widgets: new names.
    idSuffix = "_" .. tostring(nowMs())
    instanceId = addon.version .. idSuffix
    pcall(api.File.Write, api.File, OWNER_FILE, {owner = instanceId})
    note("loaded " .. instanceId)
    load()
    -- The catcher first, so the bar stays clickable above it.
    local okCatcher, catcherErr = pcall(createWheelCatcher)
    if not okCatcher then log("Shift + wheel unavailable: " .. tostring(catcherErr)) end
    local ok, err = pcall(createBar)
    if not ok then log("Bar failed: " .. tostring(err)) return end
    refresh()
    api.On("UPDATE", guarded(onUpdate, true))
    log(addon.version .. " loaded. " .. (state.wheelKey == "off" and "The wheel over the bar" or (KEY_TITLES[state.wheelKey] .. " + wheel"))
        .. " changes the glider. Settings: Addons window or right-click the < button.")
end

local function OnUnload()
    alive = false
    api.On("UPDATE", function() end)
    if ui.win then ui.win:Show(false) end
    if ui.catcher then ui.catcher:Show(false) end
    if ui.settings then ui.settings.win:Show(false) end
    if dirty then writeNow() end
end

addon.OnLoad = OnLoad
addon.OnUnload = OnUnload
-- The settings button of the Addons window (Installed addons).
addon.OnSettingToggle = guarded(function() ui.openSettings() end)

return addon
