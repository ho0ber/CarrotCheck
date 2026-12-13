-- CarrotCheck: warns if mounted WITHOUT Carrot on a Stick, or dismounted WITH it equipped.
-- Left-click the icon to equip or remove the carrot (out of combat). Optionally swaps on mount/dismount.

local CARROT_ID = 11122
local TRINKET_SLOTS = { 13, 14 }
local SLOT_NAMES = { [13] = "top", [14] = "bottom" }
local DEFAULTS = {
    size = 64, locked = false, hideWhenPass = true, point = "CENTER", x = 0, y = 150,
    slot = 13,     -- trinket slot the carrot goes into
    auto = false,  -- swap automatically on mount / dismount
}
local AUTO_TRIES = 5  -- auto-swap attempts (one per second) before giving up

-- Stored as byte escapes; the game shows it as normal text.
local FAIL_TEXT = "\075\117\110\103\032\080\111\119\032\080\101\110\105\115\032\040\111\032\195\172\095\195\173\041\061\111"
local PASS_TEXT = "MY MANS. (^_^)/ |(^_^)"

local db
local f = CreateFrame("Frame", "CarrotCheckFrame", UIParent)
f:SetFrameStrata("LOW")
f:SetClampedToScreen(true)
f:SetMovable(true)
f:EnableMouse(true)
f:RegisterForDrag("LeftButton")

local icon = f:CreateTexture(nil, "ARTWORK")
icon:SetAllPoints()

local border = f:CreateTexture(nil, "OVERLAY")
border:SetPoint("TOPLEFT", -3, 3)
border:SetPoint("BOTTOMRIGHT", 3, -3)
border:SetColorTexture(1, 0, 0, 1)
border:SetDrawLayer("BACKGROUND", -1)

local label = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
label:SetPoint("TOP", f, "BOTTOM", 0, -4)

local function Print(msg)
    print("CarrotCheck: " .. msg)
end

local function GetCarrotIcon()
    local tex
    if C_Item and C_Item.GetItemIconByID then tex = C_Item.GetItemIconByID(CARROT_ID) end
    if not tex and GetItemIcon then tex = GetItemIcon(CARROT_ID) end
    return tex or "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- Returns the trinket slot holding the carrot, or nil.
local function CarrotSlot()
    for _, slot in ipairs(TRINKET_SLOTS) do
        if GetInventoryItemID("player", slot) == CARROT_ID then return slot end
    end
end

local function CarrotEquipped()
    return CarrotSlot() ~= nil
end

-- Swapping -------------------------------------------------------------------
-- Trinkets can only be changed out of combat, and out of combat the equip API is not protected,
-- so a plain click handler is enough: no secure button or macro text is needed.
local Container = C_Container or {}
local GetNumSlots = Container.GetContainerNumSlots or GetContainerNumSlots
local GetBagItemID = Container.GetContainerItemID or GetContainerItemID
local GetBagItemLink = Container.GetContainerItemLink or GetContainerItemLink
local GetNumFreeSlots = Container.GetContainerNumFreeSlots or GetContainerNumFreeSlots
local BagToInventoryID = Container.ContainerIDToInventoryID or ContainerIDToInventoryID
local EquipItem = (C_Item and C_Item.EquipItemByName) or EquipItemByName

local function InCombat()
    return InCombatLockdown and InCombatLockdown() and true or false
end

-- Returns the link of the first copy of an item in the bags, or nil.
local function FindInBags(itemID)
    if not (GetNumSlots and GetBagItemID and GetBagItemLink) then return nil end
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, GetNumSlots(bag) or 0 do
            if GetBagItemID(bag, slot) == itemID then return GetBagItemLink(bag, slot) end
        end
    end
end

-- Remembered trinkets are per character (the rest of the settings are shared).
local function Last()
    local key = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
    db.last[key] = db.last[key] or {}
    return db.last[key]
end

-- Records what is in each trinket slot, so it can be put back when the carrot comes off.
-- clearedSlot: a slot that was just emptied by the player; nothing should be put back there.
local function RememberTrinkets(clearedSlot)
    if not db then return end
    local last = Last()
    for _, slot in ipairs(TRINKET_SLOTS) do
        local id = GetInventoryItemID("player", slot)
        if id and id ~= CARROT_ID then
            last[slot] = { id = id, link = GetInventoryItemLink("player", slot) }
        elseif not id and slot == clearedSlot then
            last[slot] = nil
        end
    end
end

-- Moves an equipped item to the first free slot in a normal bag.
local function Unequip(slot, manual)
    if PickupInventoryItem and PutItemInBackpack and GetNumFreeSlots then
        for bag = 0, NUM_BAG_SLOTS or 4 do
            local free, family = GetNumFreeSlots(bag)
            if free and free > 0 and (family == nil or family == 0) then
                if ClearCursor then ClearCursor() end
                PickupInventoryItem(slot)
                if bag == 0 then
                    PutItemInBackpack()
                elseif PutItemInBag and BagToInventoryID then
                    PutItemInBag(BagToInventoryID(bag))
                end
                if CursorHasItem and CursorHasItem() and ClearCursor then ClearCursor() end
                return true
            end
        end
    end
    if manual then Print("no trinket remembered for that slot, and no free bag space to take the carrot off.") end
    return false
end

-- Puts the carrot on (want = true) or takes it off and restores the previous trinket (want = false).
-- Returns false when nothing could be attempted. manual = the player asked, so explain failures.
local function SetCarrot(want, manual)
    if InCombat() then
        if manual then Print("can't swap trinkets in combat.") end
        return false
    end
    local at = CarrotSlot()
    if want then
        if at then return true end
        local link = EquipItem and FindInBags(CARROT_ID)
        if not link then
            if manual then Print("Carrot on a Stick isn't in your bags.") end
            return false
        end
        RememberTrinkets()
        EquipItem(link, db.slot)
        return true
    end
    if not at then return true end
    local saved = Last()[at]
    local link = saved and EquipItem and FindInBags(saved.id)
    if link then
        EquipItem(link, at)
        return true
    end
    return Unequip(at, manual)
end

local pending       -- auto-swap in progress: { want = bool, tries = n, nextAt = time }
local lastMounted   -- mount state at the previous Update, to spot mounting / dismounting

local function ToggleCarrot()
    if not db then return end
    pending = nil
    SetCarrot(not CarrotEquipped(), true)
end

-- Auto-swap is triggered only by mounting or dismounting, never by the state merely being "wrong",
-- so taking the carrot off by hand while riding sticks. A dismount in combat waits for combat to end.
local function RunPending()
    if not pending then return end
    local mounted = IsMounted() and true or false
    if CarrotEquipped() == pending.want or mounted ~= pending.want then
        pending = nil
        return
    end
    if InCombat() or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")) then return end
    local now = GetTime()
    if now < pending.nextAt then return end
    if pending.tries >= AUTO_TRIES then
        pending = nil
        return
    end
    pending.tries = pending.tries + 1
    pending.nextAt = now + 1
    if not SetCarrot(pending.want, false) then pending = nil end
end

local configOpen = false

local function Update()
    if not db then return end
    local mounted = IsMounted() and true or false
    if lastMounted ~= nil and mounted ~= lastMounted and db.auto then
        pending = { want = mounted, tries = 0, nextAt = 0 }
    end
    lastMounted = mounted
    RunPending()

    local equipped = CarrotEquipped()
    -- While an auto-swap is under way, show the state it is about to reach instead of flashing a warning.
    if pending and not InCombat() then equipped = pending.want end

    if mounted and not equipped then
        -- FAIL: mounted without carrot
        border:SetColorTexture(1, 0.1, 0.1, 1)
        label:SetText("|cffff3333" .. FAIL_TEXT .. "|r")
        icon:SetDesaturated(true)
        f:Show()
    elseif (not mounted) and equipped then
        -- FAIL: dismounted with carrot still equipped
        border:SetColorTexture(1, 0.1, 0.1, 1)
        label:SetText("|cffff3333" .. FAIL_TEXT .. "|r")
        icon:SetDesaturated(false)
        f:Show()
    else
        -- PASS
        border:SetColorTexture(0.3, 1, 0.3, 1)
        label:SetText("|cff55ff55" .. PASS_TEXT .. "|r")
        icon:SetDesaturated(false)
        -- Always stay visible while unlocked or while settings are open so you can position it
        if db.hideWhenPass and db.locked and not configOpen then
            f:Hide()
        else
            f:Show()
        end
    end
end

local function ApplySize()
    f:SetSize(db.size, db.size)
end

local function ApplyPosition()
    f:ClearAllPoints()
    f:SetPoint(db.point, UIParent, db.point, db.x, db.y)
end

-- Mouse: left-click swaps, right-click opens settings, dragging moves the icon while unlocked.
local dragged = false
f:SetScript("OnDragStart", function(self)
    if db and not db.locked then
        dragged = true
        self:StartMoving()
    end
end)
f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, _, x, y = self:GetPoint()
    db.point, db.x, db.y = point, x, y
end)
f:SetScript("OnMouseDown", function()
    dragged = false
end)
f:SetScript("OnMouseUp", function(_, button)
    if dragged then return end  -- the end of a drag is not a click
    if button == "RightButton" then
        if CarrotCheck_OpenConfig then CarrotCheck_OpenConfig() end
    elseif button == "LeftButton" then
        ToggleCarrot()
        Update()
    end
end)
f:SetScript("OnEnter", function(self)
    if not GameTooltip or not db then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("CarrotCheck")
    GameTooltip:AddLine("Left-click: equip or remove the carrot", 1, 1, 1)
    GameTooltip:AddLine("Right-click: settings", 1, 1, 1)
    if not db.locked then GameTooltip:AddLine("Drag: move", 1, 1, 1) end
    GameTooltip:Show()
end)
f:SetScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
end)

-- Poll lightly in addition to events (mount state can change without a clean event on all clients).
-- The poll lives on its own frame: OnUpdate does not run on a hidden frame, and the icon hides itself.
local poller = CreateFrame("Frame")
local elapsed = 0
poller:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed > 0.2 then elapsed = 0; Update() end
end)

-- Config window ------------------------------------------------------------
-- Template label lookup: newer clients expose labels as frame.Text / .Low / .High, older ones only
-- as globals named after the frame. If neither exists, make our own so the window still builds.
local function TemplateText(frame, key, point, relPoint, x, y)
    local name = frame:GetName()
    local fs = frame[key] or frame[key:lower()] or (name and _G[name .. key])
    if not fs then
        fs = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        fs:SetPoint(point, frame, relPoint, x, y)
    end
    return fs
end

local cfg
local function RefreshConfig()
    if not cfg then return end
    cfg.slider:SetValue(db.size)
    cfg.sliderText:SetText("Icon size: " .. db.size)  -- OnValueChanged is silent when the value is unchanged
    cfg.lock:SetChecked(db.locked)
    cfg.hide:SetChecked(db.hideWhenPass)
    cfg.auto:SetChecked(db.auto)
    cfg.slot:SetText("Carrot goes in: " .. SLOT_NAMES[db.slot] .. " trinket slot")
end

function CarrotCheck_OpenConfig()
    if not cfg then
        cfg = CreateFrame("Frame", "CarrotCheckConfig", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        cfg:SetSize(280, 240)
        cfg:SetPoint("CENTER", 0, -100)
        cfg:SetFrameStrata("DIALOG")
        cfg:SetMovable(true); cfg:EnableMouse(true)
        cfg:RegisterForDrag("LeftButton")
        cfg:SetScript("OnDragStart", cfg.StartMoving)
        cfg:SetScript("OnDragStop", cfg.StopMovingOrSizing)
        cfg:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 8, right = 8, top = 8, bottom = 8 },
        })

        local title = cfg:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOP", 0, -16)
        title:SetText("CarrotCheck")

        local close = CreateFrame("Button", nil, cfg, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)

        local slider = CreateFrame("Slider", "CarrotCheckSizeSlider", cfg, "OptionsSliderTemplate")
        slider:SetPoint("TOP", 0, -55)
        slider:SetWidth(200)
        slider:SetMinMaxValues(24, 200)
        slider:SetValueStep(2)
        if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(true) end
        TemplateText(slider, "Low", "TOPLEFT", "BOTTOMLEFT", 0, 0):SetText("24")
        TemplateText(slider, "High", "TOPRIGHT", "BOTTOMRIGHT", 0, 0):SetText("200")
        local sliderText = TemplateText(slider, "Text", "BOTTOM", "TOP", 0, 2)
        slider:SetScript("OnValueChanged", function(_, v)
            v = math.floor(v + 0.5)
            db.size = v
            sliderText:SetText("Icon size: " .. v)
            ApplySize()
        end)
        cfg.slider = slider
        cfg.sliderText = sliderText

        local lock = CreateFrame("CheckButton", "CarrotCheckLockCheck", cfg, "UICheckButtonTemplate")
        lock:SetPoint("TOPLEFT", 30, -90)
        TemplateText(lock, "Text", "LEFT", "RIGHT", 2, 0):SetText("Lock position")
        lock:SetScript("OnClick", function(self)
            db.locked = self:GetChecked() and true or false
            Update()
        end)
        cfg.lock = lock

        local hide = CreateFrame("CheckButton", "CarrotCheckHideCheck", cfg, "UICheckButtonTemplate")
        hide:SetPoint("TOPLEFT", 30, -118)
        TemplateText(hide, "Text", "LEFT", "RIGHT", 2, 0):SetText("Hide when check is passed")
        hide:SetScript("OnClick", function(self)
            db.hideWhenPass = self:GetChecked() and true or false
            Update()
        end)
        cfg.hide = hide

        local auto = CreateFrame("CheckButton", "CarrotCheckAutoCheck", cfg, "UICheckButtonTemplate")
        auto:SetPoint("TOPLEFT", 30, -146)
        TemplateText(auto, "Text", "LEFT", "RIGHT", 2, 0):SetText("Swap automatically on mount / dismount")
        auto:SetScript("OnClick", function(self)
            db.auto = self:GetChecked() and true or false
            pending = nil
        end)
        cfg.auto = auto

        local slot = CreateFrame("Button", "CarrotCheckSlotButton", cfg, "UIPanelButtonTemplate")
        slot:SetSize(220, 22)
        slot:SetPoint("TOP", 0, -186)
        slot:SetScript("OnClick", function()
            db.slot = (db.slot == 13) and 14 or 13
            RefreshConfig()
        end)
        cfg.slot = slot

        cfg:SetScript("OnShow", function() configOpen = true; Update() end)
        cfg:SetScript("OnHide", function() configOpen = false; Update() end)
        tinsert(UISpecialFrames, "CarrotCheckConfig")
    end
    RefreshConfig()
    cfg:Show()
end

-- Init ---------------------------------------------------------------------
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
f:RegisterUnitEvent("UNIT_AURA", "player")
-- Not every client has this event, and registering an unknown event is an error.
pcall(f.RegisterEvent, f, "PLAYER_MOUNT_DISPLAY_CHANGED")
f:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == "CarrotCheck" then
        CarrotCheckDB = CarrotCheckDB or {}
        db = CarrotCheckDB
        for k, v in pairs(DEFAULTS) do if db[k] == nil then db[k] = v end end
        if db.slot ~= 13 and db.slot ~= 14 then db.slot = DEFAULTS.slot end
        db.last = db.last or {}
        icon:SetTexture(GetCarrotIcon())
        ApplySize(); ApplyPosition()
    elseif not db then
        return
    elseif event == "PLAYER_ENTERING_WORLD" then
        icon:SetTexture(GetCarrotIcon())
        RememberTrinkets()
        Update()
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        RememberTrinkets(arg1)
        Update()
    else
        Update()
    end
end)

SLASH_CARROTCHECK1 = "/carrot"
SLASH_CARROTCHECK2 = "/cc"
SlashCmdList["CARROTCHECK"] = function(msg)
    if not db then return end
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "lock" then db.locked = true; Update(); print("CarrotCheck: locked")
    elseif msg == "unlock" then db.locked = false; Update(); print("CarrotCheck: unlocked")
    elseif msg == "reset" then
        db.point, db.x, db.y, db.size = DEFAULTS.point, DEFAULTS.x, DEFAULTS.y, DEFAULTS.size
        ApplyPosition(); ApplySize(); Update(); print("CarrotCheck: reset")
    elseif msg == "toggle" then
        ToggleCarrot(); Update()
    elseif msg == "auto" then
        db.auto = not db.auto
        pending = nil
        Print("automatic swap on mount / dismount " .. (db.auto and "on" or "off"))
    elseif msg == "slot 1" or msg == "slot 2" then
        db.slot = (msg == "slot 1") and 13 or 14
        Print("carrot goes in the " .. SLOT_NAMES[db.slot] .. " trinket slot")
    else
        CarrotCheck_OpenConfig()
        return
    end
    RefreshConfig()
end
