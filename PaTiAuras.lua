-- PaTiAuras: small, optional aura and buff watcher. Shows what is active, missing or expiring.
-- It never decides or casts anything; no other PaTi addon is required.
local addonName, ns = ...
local UI, L, Config, Watch, AuraWindow, Spells = ns.UI, ns.UI.L, ns.Config, ns.Watch, ns.AuraWindow, ns.Spells

local DB
local window = AuraWindow.frame

local function say(key, ...)
    print("|cff68caffPaTiAuras:|r " .. L[key]:format(...))
end

local function addonVersion()
    local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    return getMetadata and getMetadata(addonName, "Version") or "?"
end

local function isSecret(value) return issecretvalue ~= nil and issecretvalue(value) == true end

local alertsError -- last error PaTiAlerts raised in Sync (diagnostics only)

-- PaTiAlerts is optional (AGENTS.md §3): report only if it is installed with API version 1, never depend on it.
-- Sent: your watched personal buffs and weapon imbues that are missing or expiring (Auras.Alerts) and your watched
-- group buffs that a living, online member lacks (Auras.GroupAlerts, one line per buff); pcall so a problem
-- in PaTiAlerts never breaks PaTiAuras. Test mode and "disabled" send an empty list (their alerts disappear).
-- What a click on the alert's row in PaTiAlerts may cast — the same as a click on the line here (owner 2026-10-14).
-- Own list: Auras.AlertCast (missing castable buff, imbue or tracking on you; an expiring buff or imbue again). Group buff: the spell, cast on the
-- member chosen out of combat (Watch.Group target). Unknown spells: nothing.
local function ownCast(item)
    if not item.entry.castable or not Spells.IsKnown(item.entry.spellID) then return nil end
    return ns.Auras.AlertCast(item, Spells.CastName(item.entry.spellID), isSecret)
end

local function groupCast(group)
    if not Spells.IsKnown(group.entry.spellID) then return nil end
    return Spells.CastName(group.entry.spellID)
end

-- Diagnostics (owner 2026-11-24: Lightning Shield read Missing in combat while it was on): the first time per combat
-- that an own buff reads MISSING, what the client returned is kept in DB.combatMissing (last 5) for /pa debug.
local loggedThisCombat = {}
local COMBAT_MISSING_KEEP = 5
local function noteCombatMissing(items)
    if not InCombatLockdown() then loggedThisCombat = {}; return end
    for _, item in ipairs(items) do
        local key = item.entry.key
        if item.entry.category == "personal" and item.result.state == "MISSING" and not loggedThisCombat[key] then
            loggedThisCombat[key] = true
            local player = Watch.info.player
            if type(DB.combatMissing) ~= "table" then DB.combatMissing = {} end
            table.insert(DB.combatMissing, 1, ("%s %s: %s"):format(date("%Y-%m-%d %H:%M:%S"), key,
                ns.AuraScan.Describe(player and player.helpful)))
            while #DB.combatMissing > COMBAT_MISSING_KEEP do table.remove(DB.combatMissing) end
        end
    end
end

local function reportAlerts()
    local api = _G.PaTiAlertsAPI
    if type(api) ~= "table" or api.version ~= 1 or type(api.Sync) ~= "function" then return end
    local list = {}
    if DB.enabled and not Watch.testMode then
        local items = Watch.Own(DB) -- buffs, procs, imbues and tracking of the own list
        noteCombatMissing(items)
        list = ns.Auras.Alerts(items, { missing = L.STATUS_MISSING, expiring = L.STATUS_EXPIRING,
            imbueMissing = L.ALERT_IMBUE_MISSING, imbueExpiring = L.ALERT_IMBUE_EXPIRING }, DB.showMissing, isSecret,
            ownCast)
        local groupAlerts = ns.Auras.GroupAlerts(Watch.Group(DB), { missing = L.STATUS_MISSING,
            missingOn = L.ALERT_GROUP_MISSING }, DB.showMissing, isSecret, groupCast)
        for _, alert in ipairs(groupAlerts) do list[#list + 1] = alert end
    end
    local ok, err = pcall(api.Sync, "PaTiAuras", list)
    if not ok then alertsError = tostring(err):sub(1, 120) end -- /pa debug only; PaTiAuras keeps running
end

-- After every redraw (events and the 0.5 s timer redraw), so "expiring" reaches PaTiAlerts in time.
AuraWindow.afterUpdate = function() if DB then reportAlerts() end end

local function update()
    if DB then AuraWindow.Update(DB) end
end

-- Profile, known spells or settings changed.
local updateWeaponCheck -- defined with the events below

local function rebuild()
    if not DB then return end
    -- Once: weapon imbues, procs and tracking join an own list saved before 2026-10-06 (needs a readable spellbook).
    if Spells.Rescan() then Watch.ApplyUnifyOnce(DB, Watch.ClassProfile()) end
    Watch.Rebuild(DB)
    Watch.RefreshAll()
    update()
    if updateWeaponCheck then updateWeaponCheck() end
end

-- The window holds secure click-to-buff buttons, so showing, hiding, moving, scaling and anything that changes
-- their targets (test mode) is only possible out of combat.
local function combatBlocked()
    if InCombatLockdown() then say("COMBAT_LOCKED"); return true end
    return false
end

-- Settings ---------------------------------------------------------------------------------------

local modal

local function scaleItems()
    local items = {}
    for _, scale in ipairs(Config.SCALES) do
        items[#items + 1] = { value = scale, text = function() return ("%d %%"):format(scale * 100 + 0.5) end }
    end
    return items
end

local refreshOwnButton = function() end -- set once the settings exist

local function buildSettings()
    modal = UI.CreateModal("PaTiAurasSettings", function() return "PaTiAuras " .. L.SETTINGS end, 400)
    -- "On" and "show missing" change which lines exist; in combat the secure click buttons could not follow.
    local LINE_KEYS = { enabled = true, showMissing = true }
    local function box(label, key)
        return UI.CreateCheckbox(modal, label, {
            get = function() return DB[key] end,
            set = function(value)
                if LINE_KEYS[key] and combatBlocked() then return end
                DB[key] = value
                rebuild()
            end,
        })
    end
    modal:AddSection("GENERAL")
    modal:AddControls(box("ENABLE", "enabled"), UI.CreateCheckbox(modal, "LOCK_WINDOW", {
        get = function() return window:IsLocked() end,
        set = function(locked) window:SetLocked(locked) end,
    }))
    modal:AddRow("LANGUAGE", UI.CreateLanguageDropdown(modal, DB, 170))
    modal:AddRow("SCALE", UI.CreateDropdown(modal, 170, {
        items = scaleItems,
        get = function() return DB.scale end,
        set = function(scale)
            DB.scale = scale
            if not combatBlocked() then window:SetScale(scale) end -- else applied after combat
        end,
    }))
    UI.AddWindowSettings(modal, window) -- panel opacity (PaTiShared)

    -- WATCH: the one list of what to watch (DB.watch), as a multi-select popup of your character's entries.
    modal:AddSection("WATCH")
    -- Own buffs (owner 2026-10-06): your own list, edited in its own window (OwnBuffs.lua); the popup has the rest.
    local ownButton = UI.CreateButton(modal, function() return L.OWN_BUFFS_BUTTON:format(ns.OwnBuffs.Count()) end, 240,
        function() ns.OwnBuffs.Open() end)
    modal:AddControl(ownButton)
    refreshOwnButton = function() ownButton.label:SetText(L.OWN_BUFFS_BUTTON:format(ns.OwnBuffs.Count())) end
    local watchButton
    local function watchLabel()
        local on, total = 0, 0
        for _, group in ipairs(Watch.Choices(Watch.ClassProfile())) do
            for _, def in ipairs(group.defs) do
                total = total + 1
                if DB.watch[def.key] ~= false then on = on + 1 end
            end
        end
        return total > 0 and L.WATCH_SELECT:format(on, total) or L.WATCH_NONE
    end
    local function watchItems()
        local items = {}
        for _, group in ipairs(Watch.Choices(Watch.ClassProfile())) do
            items[#items + 1] = { header = true, text = string.upper(L["WATCH_" .. group.category:upper()]) }
            for _, def in ipairs(group.defs) do
                items[#items + 1] = { text = Watch.DefName(def), checked = DB.watch[def.key] ~= false, keepOpen = true,
                    onClick = function()
                        if combatBlocked() then return end -- lines (and their click buttons) change
                        -- Toggles this entry; a concrete weapon imbue switches the others of its slot off.
                        Watch.SetWatched(DB, def, DB.watch[def.key] == false, Watch.ClassProfile())
                        rebuild()
                        watchButton.label:SetText(watchLabel())
                    end }
            end
        end
        return items
    end
    watchButton = UI.CreateButton(modal, watchLabel, 240, function(self)
        UI.ShowPopup(self, watchItems, 240, "LEFT")
    end)
    modal:AddControl(watchButton)
    modal:HookScript("OnShow", function()
        watchButton.label:SetText(watchLabel())
        refreshOwnButton()
    end)

    modal:AddSection("DISPLAY")
    -- What to show (owner 2026-10-06): all, only missing (and expiring), or only active. Stored in the two existing
    -- flags (showMissing, onlyMissing) so PaTiAlerts keeps its meaning. Lines change: out of combat only.
    local shows = { { value = "all", text = "SHOW_ALL" }, { value = "missing", text = "SHOW_ONLY_MISSING" },
        { value = "active", text = "SHOW_ONLY_ACTIVE" } }
    modal:AddRow("SHOW", UI.CreateDropdown(modal, 170, {
        items = function() return shows end,
        get = function() return Config.ShowMode(DB) end,
        set = function(mode)
            if combatBlocked() then return end
            Config.SetShowMode(DB, mode)
            rebuild()
        end,
    }))
    -- Columns of the grid (1–3). In combat the secure buttons cannot move: saved now, shown after combat.
    local columns = {}
    for count = 1, Config.MAX_COLUMNS do columns[#columns + 1] = { value = count, text = tostring(count) } end
    modal:AddRow("COLUMNS", UI.CreateDropdown(modal, 170, {
        items = function() return columns end,
        get = function() return DB.columns end,
        set = function(count)
            DB.columns = count
            if InCombatLockdown() then say("LAYOUT_AFTER_COMBAT") end
            update()
        end,
    }))
    modal:AddControls(box("SHOW_TIMERS", "showTimers"), box("SHOW_CHARGES", "showCharges"))
    modal:AddControls(box("SHOW_EXPIRING", "showExpiring"))
    modal:Finish(function()
        -- rebuild() moves the secure buff/line buttons and SetScale touches the protected window: not in combat.
        if combatBlocked() then return end
        Config.RestoreDefaults(DB)
        window:ApplyTheme() -- Restore Defaults: theme back to default
        window:ApplyOpacity()
        UI.SetLanguage(DB.language)
        window:SetLocked(DB.locked)
        window:SetScale(DB.scale)
        rebuild()
    end)
end

ns.OwnBuffs.Init({
    db = function() return DB end,
    profile = function() return Watch.ClassProfile() end,
    changed = function() rebuild(); refreshOwnButton() end,
    combatBlocked = function() return combatBlocked() end,
    say = say,
})

local function openSettings()
    if not modal then buildSettings() end
    modal:Show()
end

-- New auras ------------------------------------------------------------------------------------
-- On the first start and whenever an aura becomes available that was never offered (newly learned spell,
-- profile update), a small dialog lists just those — pre-checked, changes apply at once. Closing it (also ESC)
-- marks them as seen; later changes happen in the settings. Never shown in combat (waits for the end of combat).

local newAurasDialog, newAurasWaiting, dialogCount = nil, false, 0

local function promptNewAuras()
    if not DB or Watch.testMode or (newAurasDialog and newAurasDialog:IsShown()) then return end
    if InCombatLockdown() then newAurasWaiting = true; return end
    newAurasWaiting = false
    local profile, offered = Watch.ClassProfile(), {}
    for _, category in ipairs(Watch.CATEGORIES) do
        -- Only group buffs: everything on yourself is in "My auras" (settings), never offered here.
        for _, def in ipairs(category == "group" and profile and profile[category] or {}) do
            if Watch.IsOffered(def, category) then offered[#offered + 1] = def end
        end
    end
    local new = Config.NewDefs(offered, DB.seen)
    if #new == 0 then return end
    -- The list differs each time, so every prompt gets its own small modal (rare: first start, new spells).
    dialogCount = dialogCount + 1
    local dialog = UI.CreateModal("PaTiAurasNewAuras" .. dialogCount, "NEW_AURAS_TITLE", 320)
    dialog:AddLabel("NEW_AURAS_QUESTION")
    for _, def in ipairs(new) do
        dialog:AddControls(UI.CreateCheckbox(dialog, function() return Watch.DefName(def) end, {
            get = function() return DB.watch[def.key] ~= false end,
            set = function(value)
                if combatBlocked() then return end
                Watch.SetWatched(DB, def, value, Watch.ClassProfile())
                rebuild()
            end,
        }))
    end
    dialog:AddLabel("NEW_AURAS_LATER")
    dialog:Finish()
    dialog:HookScript("OnHide", function()
        for _, def in ipairs(new) do DB.seen[def.key] = true end
    end)
    newAurasDialog = dialog
    dialog:Show()
end

-- Commands -------------------------------------------------------------------------------------

local function toggleTestMode()
    if combatBlocked() then return end
    Watch.testMode = not Watch.testMode
    window:SetTestMode(Watch.testMode)
    rebuild()
end

local function setShown(shown, quiet)
    if InCombatLockdown() then -- secure buff buttons: the window cannot be shown/hidden in combat
        if not quiet then say("COMBAT_LOCKED") end
        return false
    end
    window:SetShown(shown)
    if shown then update() elseif not quiet then say("HIDDEN_HINT") end
    return true
end

-- Optional PaTiSuite control panel: the same rules as the commands, without chat lines (false = not possible now).
window.suiteSetShown = function(shown) return setShown(shown, true) end

local function toggleCollapsed()
    if combatBlocked() then return end -- secure buff buttons: no hide/resize in combat
    DB.collapsed = not DB.collapsed
    update()
end

local function resetPosition()
    if combatBlocked() then return end
    DB.point, DB.relativePoint, DB.x, DB.y = nil, nil, nil, nil
    window:Attach(DB, -330, 120)
end

local function printLines(title, list)
    print("|cff68caffPaTiAuras " .. title .. ":|r")
    for _, line in ipairs(list) do print("  " .. line) end
end

local function groupType()
    if IsInRaid and IsInRaid() then return "raid" end
    return (IsInGroup and IsInGroup()) and "party" or "solo"
end

local function specText()
    if GetSpecialization and GetSpecializationInfo then
        local index = GetSpecialization()
        if index then
            local _, name = GetSpecializationInfo(index)
            if name then return name end
        end
    end
    return "n/a (talents)"
end


-- /pa debug: facts for bug reports. No names, no personal data.
-- Saved watch value per weapon imbue of your profile (to see a deselected one in /pa debug).
local function weaponWatchText()
    local parts = {}
    for _, def in ipairs(Watch.profile and Watch.profile.weapon or {}) do
        parts[#parts + 1] = def.key .. "=" .. tostring(DB.watch[def.key])
    end
    return #parts > 0 and table.concat(parts, ", ") or "none"
end

local function printDebug()
    local version, build, _, interface = GetBuildInfo()
    local _, classFile = UnitClass("player")
    local counts = Watch.Count()
    local clickable = 0
    for _, entry in ipairs(Watch.entries.group) do
        if Spells.IsKnown(entry.spellID) then clickable = clickable + 1 end
    end
    printLines("Debug", {
        ("Addon %s %s · PaTiShared UI %s"):format(addonName, addonVersion(), tostring(UI.VERSION)),
        ("WoW %s (build %s, interface %s) · locale %s · UI language %s"):format(tostring(version), tostring(build),
            tostring(interface), GetLocale(), UI.GetLanguage()),
        ("Class %s · spec %s · %s · combat %s · test mode %s"):format(tostring(classFile), specText(), groupType(),
            InCombatLockdown() and "yes" or "no", Watch.testMode and "on" or "off"),
        ("Profile %s · tracked: personal %d, procs %d, group %d, weapon %d, tracking %d · clickable %d · pending secure: %s"):format(
            Watch.profile and Watch.profile.name or "none", counts.personal, counts.procs, counts.group, counts.weapon,
            counts.tracking, clickable, AuraWindow.HasPendingSecure() and "yes" or "no"),
        ("APIs: auras %s · issecretvalue %s · spellbook %s"):format(ns.AuraScan.ApiName(), issecretvalue and "yes" or "no",
            Spells.Rescan() and "ok" or "unreadable"),
        ("Last caught errors: aura read %s · PaTiAlerts %s"):format(ns.AuraScan.lastError or "none",
            alertsError or "none"),
        ("Weapon watch (nil = default on, false = off): %s"):format(weaponWatchText()),
        ("Missing in combat (last): %s"):format(DB.combatMissing and DB.combatMissing[1] or "none"),
        unpack(ns.WeaponImbues.Describe(GetTime(), DB, false, Watch.Weapon(DB))),
    })
end

-- /pa auras: what this client reports for every profile spell ID (to confirm the IDs in game).
local function printAuraCheck()
    local profile = Watch.ClassProfile()
    local list = { ("Aura API %s · issecretvalue %s · last read error: %s"):format(ns.AuraScan.ApiName(),
        issecretvalue and "yes" or "no", ns.AuraScan.lastError or "none") }
    local function describe(label, id)
        local name = Spells.Name(id)
        return ("%s id=%d: %s · known=%s · ranks=%d"):format(label, id, name or "ID NOT FOUND",
            tostring(name ~= nil and Spells.IsKnown(id)), #Spells.Ranks(id))
    end
    if profile then list[#list + 1] = "Profile " .. profile.name end
    local weapons = false
    for _, category in ipairs(Watch.CATEGORIES) do
        for _, def in ipairs(profile and profile[category] or {}) do
            if def.slot and category == "weapon" then weapons = true end -- enchant APIs: once, after the spells
            if def.spellID then
                list[#list + 1] = describe(category .. " " .. def.key, def.spellID)
                for _, variant in ipairs(def.variants or {}) do
                    list[#list + 1] = describe("    + same buff", variant)
                end
            end
        end
    end
    if weapons then
        for _, line in ipairs(ns.WeaponImbues.Describe(GetTime(), DB, true, Watch.Weapon(DB))) do
            list[#list + 1] = line
        end
    end
    if #(profile and profile.tracking or {}) > 0 then
        for _, line in ipairs(ns.Tracking.Describe()) do list[#list + 1] = line end
    end
    if not profile then list[#list + 1] = L.NO_PROFILE end
    printLines("Auras", list)
end

local COMMANDS = {
    [""] = function() setShown(not window:IsShown()) end,
    show = function() setShown(true) end,
    hide = function() setShown(false) end,
    test = toggleTestMode,
    lock = function() window:SetLocked(true) end,
    unlock = function() window:SetLocked(false) end,
    reset = resetPosition,
    settings = openSettings,
    debug = printDebug,
    auras = printAuraCheck,
    version = function() say("VERSION", addonVersion()) end,
    about = function() say("ABOUT", addonVersion()) end,
    changelog = function() printLines(addonVersion(), { L.CHANGELOG_0_1_0 }) end,
}

SLASH_PATIAURAS1 = "/patiauras"
SLASH_PATIAURAS2 = "/pa"
SlashCmdList.PATIAURAS = function(message)
    local text = (message or ""):match("^%s*(.-)%s*$"):lower()
    local command = COMMANDS[text] or COMMANDS[text:match("^(%S+)")]
    if command and DB then command() else say("HELP") end
end

window:SetMenu(function()
    if not DB then return {} end
    local combat = InCombatLockdown()
    local combatTip = combat and "COMBAT_LOCKED" or nil
    return {
        { text = "SETTINGS", onClick = openSettings },
        { text = window:IsLocked() and "UNLOCK" or "LOCK", onClick = function() window:SetLocked(not window:IsLocked()) end },
        { text = DB.collapsed and "EXPAND" or "COLLAPSE", disabled = combat, tooltip = combatTip, onClick = toggleCollapsed },
        { text = "TEST_MODE", checked = Watch.testMode, disabled = combat, tooltip = combatTip, onClick = toggleTestMode },
        { text = "HIDE", disabled = combat, tooltip = combatTip, onClick = function() setShown(false) end },
    }
end)

-- Events ---------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "GROUP_ROSTER_UPDATE", "UNIT_AURA",
    "UNIT_CONNECTION", "UNIT_FLAGS", "SPELLS_CHANGED", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED" }) do
    events:RegisterEvent(event)
end
for _, event in ipairs({ "PLAYER_SPECIALIZATION_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED", "CHARACTER_POINTS_CHANGED",
    "UNIT_INVENTORY_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "WEAPON_ENCHANT_CHANGED", "WEAPON_SLOT_CHANGED",
    "MINIMAP_UPDATE_TRACKING" }) do
    pcall(events.RegisterEvent, events, event) -- not every client generation has these
end
-- Your own successful casts: a listed weapon imbue learns its enchant ID (Watch.NoteCast, OwnList.lua).
if events.RegisterUnitEvent then
    pcall(events.RegisterUnitEvent, events, "UNIT_SPELLCAST_SUCCEEDED", "player")
else
    pcall(events.RegisterEvent, events, "UNIT_SPELLCAST_SUCCEEDED")
end

-- Weapon imbues and tracking: no UNIT_AURA. Inventory/equipment/tracking events are the main signal; whether this
-- client fires them is unconfirmed, so a slow check (every 1 s, only while imbues or tracking are watched) repaints
-- on changes only.
local WEAPON_CHECK_SECONDS = 1
local weaponCheck = CreateFrame("Frame")
weaponCheck:Hide()
local sinceWeaponCheck = 0
weaponCheck:SetScript("OnUpdate", function(_, elapsed)
    sinceWeaponCheck = sinceWeaponCheck + elapsed
    if sinceWeaponCheck < WEAPON_CHECK_SECONDS then return end
    sinceWeaponCheck = 0
    local changed = Watch.RefreshWeapons()
    if Watch.ApplyLearnStep(DB, GetTime()) then rebuild(); return end
    if Watch.RefreshTracking() then changed = true end
    if changed then update() end
end)
updateWeaponCheck = function() -- assigns the local declared above rebuild()
    weaponCheck:SetShown(DB ~= nil and DB.enabled and not Watch.testMode
        and (#Watch.entries.weapon > 0 or #Watch.entries.tracking > 0 or Watch.IsLearning()))
end

events:SetScript("OnEvent", function(_, event, unit, _, spellID)
    if event == "PLAYER_LOGIN" then
        PaTiAurasDB = Config.Migrate(PaTiAurasDB, Watch.ClassProfile()) -- the profile: once, for schema 1 → 2
        DB = PaTiAurasDB
        UI.SetLanguage(DB.language)
        window:Attach(DB, -330, 120)
        if not InCombatLockdown() then window:SetScale(DB.scale) end -- /reload in combat: after combat
        rebuild()
        promptNewAuras()
        local version = addonVersion()
        if DB.lastChangelog ~= version then
            if DB.lastChangelog then say("UPDATED", version) end
            DB.lastChangelog = version
        end
    elseif not DB then
        return
    elseif event == "UNIT_AURA" or event == "UNIT_CONNECTION" or event == "UNIT_FLAGS" then
        if Watch.IsWatchedUnit(unit) and not Watch.testMode then
            Watch.RefreshUnit(unit)
            update()
        end
    elseif event == "UNIT_INVENTORY_CHANGED" or event == "PLAYER_EQUIPMENT_CHANGED"
        or event == "WEAPON_ENCHANT_CHANGED" or event == "WEAPON_SLOT_CHANGED" then
        if event ~= "UNIT_INVENTORY_CHANGED" or unit == "player" then
            local changed = Watch.RefreshWeapons()
            if Watch.ApplyLearnStep(DB, GetTime()) then rebuild() elseif changed then update() end
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if unit == "player" then
            Watch.NoteCast(DB, spellID, GetTime())
            updateWeaponCheck() -- the 1 s check also runs while a cast waits to be learned
        end
    elseif event == "MINIMAP_UPDATE_TRACKING" then
        if Watch.RefreshTracking() then update() end
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- Combat over: buff buttons point at the next missing member again, window gets its real size/scale.
        window:SetScale(DB.scale)
        update()
        if newAurasWaiting then promptNewAuras() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        update() -- tooltips switch to "target fixed until combat ends"
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        Watch.RefreshAll()
        update()
    else -- spells, talents or spec changed
        rebuild()
        promptNewAuras() -- a newly learned buff may be new to the watch list
    end
end)
UI.OnLanguageChanged(update)
UI.OnThemeChanged(update) -- state colours follow the theme (static ones repaint themselves, UI.Paint)
