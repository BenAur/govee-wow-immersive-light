-- BiomeCastSync v1.5
-- Copyright (C) 2025 BenAur
-- License: GPL-3.0-or-later (see the LICENSE file in this repository)
--
-- Renders two color dots on screen:
--   1. Biome dot (top): sky color of the current zone (day/night aware)
--   2. Cast dot (bottom): color of the spell being cast, and for instant
--      spells the color lingers for the GCD duration after the cast succeeds
--
-- Consumed by an external sampler (govee_sync.py):
--   /bcs micro  -> 4x4 px dots
--   /bcs calib  -> paints magenta/cyan so the sampler can auto-locate the dots
--   /bcs pos    -> prints dot coordinates (manual fallback)
--   /bcs flash  -> tune how long instant spells linger (default 1.5s)

local ADDON, ns = ...

-- Spell color data (ns.SPELL_COLORS overrides, ns.SPELL_SCHOOL school masks,
-- ns.SCHOOL_COLORS palette) lives in SpellSchools.lua, loaded first via the .toc.

-- Specialization fallback colors (1=Arcane 2=Fire 3=Frost)
local SPEC_COLORS = {
    [1] = {0.60, 0.25, 0.95},
    [2] = {1.00, 0.35, 0.05},
    [3] = {0.30, 0.60, 1.00},
}

-- Teleports and portals share one color
local PORTAL_COLOR = {0.80, 0.65, 1.00}

--------------------------------------------------------------------
-- Sky colors per zone: { day, night } as {r,g,b} pairs.
-- Keyed by exact GetZoneText(). Unlisted zones fall back to a generic
-- sky blue by day / dark blue by night. Dungeons/instances are gray.
--------------------------------------------------------------------
local SKY_MAP = {
    -- Eastern Kingdoms
    ["Elwynn Forest"]         = {{0.45,0.70,0.95},{0.04,0.06,0.15}},
    ["Stormwind City"]        = {{0.50,0.72,0.95},{0.05,0.07,0.17}},
    ["Westfall"]              = {{0.60,0.75,0.90},{0.05,0.06,0.14}},
    ["Redridge Mountains"]    = {{0.50,0.68,0.88},{0.05,0.07,0.15}},
    ["Duskwood"]              = {{0.30,0.35,0.50},{0.02,0.03,0.08}},
    ["Stranglethorn Vale"]    = {{0.40,0.75,0.95},{0.03,0.06,0.13}},
    ["Northern Stranglethorn"]= {{0.40,0.75,0.95},{0.03,0.06,0.13}},
    ["The Cape of Stranglethorn"] = {{0.40,0.75,0.95},{0.03,0.06,0.13}},
    ["Swamp of Sorrows"]      = {{0.45,0.58,0.55},{0.03,0.05,0.09}},
    ["Deadwind Pass"]         = {{0.28,0.28,0.42},{0.02,0.02,0.07}},
    ["Burning Steppes"]       = {{0.60,0.38,0.28},{0.12,0.06,0.05}},
    ["Searing Gorge"]         = {{0.55,0.35,0.25},{0.10,0.05,0.04}},
    ["Badlands"]              = {{0.62,0.55,0.42},{0.08,0.07,0.06}},
    ["Loch Modan"]            = {{0.48,0.70,0.92},{0.04,0.06,0.13}},
    ["Wetlands"]              = {{0.42,0.60,0.62},{0.03,0.05,0.09}},
    ["Dun Morogh"]            = {{0.62,0.76,0.95},{0.06,0.09,0.18}},
    ["Ironforge"]              = {{0.55,0.50,0.45},{0.08,0.07,0.06}},
    ["Tirisfal Glades"]       = {{0.35,0.42,0.45},{0.03,0.04,0.07}},
    ["Silverpine Forest"]    = {{0.35,0.45,0.50},{0.03,0.04,0.08}},
    ["Hillsbrad Foothills"]   = {{0.45,0.68,0.90},{0.04,0.06,0.13}},
    ["Arathi Highlands"]      = {{0.48,0.68,0.88},{0.04,0.06,0.13}},
    ["The Hinterlands"]       = {{0.40,0.62,0.75},{0.03,0.05,0.10}},
    ["Western Plaguelands"]   = {{0.42,0.48,0.42},{0.04,0.05,0.05}},
    ["Eastern Plaguelands"]   = {{0.45,0.45,0.42},{0.05,0.05,0.05}},
    ["Ghostlands"]            = {{0.30,0.35,0.30},{0.02,0.03,0.05}},
    ["Eversong Woods"]        = {{0.55,0.65,0.60},{0.06,0.08,0.08}},
    ["Isle of Quel'Danas"]    = {{0.55,0.70,0.85},{0.05,0.07,0.14}},
    -- Kalimdor
    ["Darnassus"]             = {{0.10,0.15,0.25},{0.02,0.04,0.10}},
    ["Teldrassil"]            = {{0.25,0.35,0.55},{0.02,0.04,0.10}},
    ["Darkshore"]             = {{0.25,0.35,0.50},{0.02,0.04,0.09}},
    ["Ashenvale"]             = {{0.30,0.50,0.65},{0.03,0.05,0.10}},
    ["Felwood"]               = {{0.25,0.30,0.25},{0.02,0.03,0.04}},
    ["Winterspring"]          = {{0.65,0.78,0.95},{0.08,0.10,0.18}},
    ["Moonglade"]             = {{0.35,0.45,0.60},{0.04,0.06,0.12}},
    ["Mount Hyjal"]           = {{0.35,0.55,0.70},{0.03,0.06,0.11}},
    ["Azshara"]               = {{0.40,0.55,0.70},{0.04,0.06,0.12}},
    ["Dustwallow Marsh"]      = {{0.40,0.52,0.52},{0.03,0.05,0.08}},
    ["Theramore Isle"]        = {{0.50,0.65,0.80},{0.05,0.07,0.12}},
    ["Feralas"]               = {{0.40,0.62,0.75},{0.03,0.06,0.11}},
    ["Thousand Needles"]      = {{0.55,0.68,0.85},{0.05,0.07,0.13}},
    ["Tanaris"]               = {{0.70,0.72,0.80},{0.08,0.09,0.14}},
    ["Un'Goro Crater"]        = {{0.45,0.65,0.75},{0.04,0.07,0.10}},
    ["Silithus"]              = {{0.60,0.58,0.48},{0.06,0.06,0.05}},
    ["Mulgore"]               = {{0.45,0.68,0.90},{0.04,0.06,0.13}},
    ["Thunder Bluff"]         = {{0.50,0.70,0.90},{0.05,0.07,0.14}},
    ["The Barrens"]           = {{0.60,0.70,0.82},{0.06,0.07,0.12}},
    ["Northern Barrens"]      = {{0.60,0.70,0.82},{0.06,0.07,0.12}},
    ["Southern Barrens"]      = {{0.60,0.70,0.82},{0.06,0.07,0.12}},
    ["Durotar"]               = {{0.55,0.55,0.45},{0.07,0.06,0.05}},
    ["Orgrimmar"]             = {{0.55,0.45,0.35},{0.07,0.06,0.05}},
    ["Stonetalon Mountains"]  = {{0.42,0.58,0.70},{0.04,0.06,0.11}},
    ["Desolace"]              = {{0.50,0.55,0.55},{0.05,0.05,0.07}},
    -- Outland
    ["Hellfire Peninsula"]    = {{0.60,0.40,0.30},{0.10,0.05,0.05}},
    ["Zangarmarsh"]           = {{0.25,0.45,0.50},{0.03,0.06,0.09}},
    ["Terokkar Forest"]       = {{0.35,0.50,0.55},{0.03,0.05,0.09}},
    ["Nagrand"]               = {{0.45,0.65,0.90},{0.05,0.07,0.14}},
    ["Blade's Edge Mountains"]= {{0.40,0.45,0.50},{0.04,0.05,0.08}},
    ["Netherstorm"]           = {{0.35,0.25,0.55},{0.08,0.05,0.15}},
    ["Shadowmoon Valley"]     = {{0.25,0.20,0.35},{0.05,0.04,0.10}},
    ["Shattrath City"]        = {{0.45,0.55,0.70},{0.05,0.07,0.12}},
    ["Silvermoon City"]       = {{0.55,0.60,0.55},{0.06,0.08,0.08}},
    -- Northrend
    ["Borean Tundra"]         = {{0.50,0.70,0.88},{0.05,0.08,0.15}},
    ["Howling Fjord"]         = {{0.45,0.65,0.85},{0.04,0.07,0.13}},
    ["Dragonblight"]          = {{0.50,0.65,0.85},{0.05,0.07,0.14}},
    ["Grizzly Hills"]         = {{0.45,0.62,0.80},{0.04,0.06,0.12}},
    ["Zul'Drak"]              = {{0.35,0.35,0.30},{0.04,0.04,0.05}},
    ["Sholazar Basin"]        = {{0.40,0.62,0.72},{0.04,0.07,0.10}},
    ["The Storm Peaks"]       = {{0.65,0.78,0.95},{0.08,0.11,0.19}},
    ["Icecrown"]              = {{0.35,0.42,0.55},{0.04,0.06,0.11}},
    ["Crystalsong Forest"]    = {{0.40,0.50,0.70},{0.05,0.06,0.12}},
    ["Wintergrasp"]           = {{0.45,0.55,0.70},{0.05,0.06,0.11}},
    ["Dalaran"]               = {{0.55,0.55,0.90},{0.08,0.08,0.20}},
    -- Cataclysm
    ["Vashj'ir"]              = {{0.10,0.35,0.60},{0.01,0.05,0.12}},
    ["Deepholm"]              = {{0.35,0.32,0.35},{0.04,0.04,0.06}},
    ["Uldum"]                 = {{0.72,0.75,0.82},{0.09,0.10,0.15}},
    ["Twilight Highlands"]    = {{0.35,0.30,0.35},{0.04,0.04,0.07}},
    ["Tol Barad"]             = {{0.45,0.50,0.55},{0.05,0.06,0.08}},
    ["Kezan"]                 = {{0.55,0.55,0.50},{0.06,0.06,0.06}},
    ["The Lost Isles"]        = {{0.50,0.60,0.55},{0.05,0.06,0.08}},
    -- WoW: Forever custom content (Skyborne / High Order elves)
    ["Valanaar"]              = {{0.78,0.86,1.00},{0.10,0.11,0.28}},
    ["Zephras Isle"]          = {{0.55,0.80,0.95},{0.05,0.08,0.18}},
}

local DEFAULT_DAY   = {0.45, 0.65, 0.90}
local DEFAULT_NIGHT = {0.04, 0.05, 0.12}
local DUNGEON_GRAY  = {0.35, 0.35, 0.40}

--------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------
local defaults = {
    size  = 64,
    alpha = 1.0,
    point = nil,
    flash = 1.5,   -- seconds an instant spell's color lingers (GCD)
}

local function GetDB()
    if not BiomeCastSyncDB then BiomeCastSyncDB = {} end
    for k, v in pairs(defaults) do
        if BiomeCastSyncDB[k] == nil then BiomeCastSyncDB[k] = v end
    end
    return BiomeCastSyncDB
end

--------------------------------------------------------------------
-- UI
--------------------------------------------------------------------
local main = CreateFrame("Frame", "BiomeCastSyncFrame", UIParent)
main:SetSize(64, 132)
main:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMRIGHT", -60, 60)
main:SetFrameStrata("HIGH")
main:SetClampedToScreen(true)

local biomeTex = main:CreateTexture(nil, "OVERLAY")
biomeTex:SetPoint("TOPLEFT", main, "TOPLEFT")

local castTex = main:CreateTexture(nil, "OVERLAY")
castTex:SetPoint("BOTTOMLEFT", main, "BOTTOMLEFT")

local gapTex = main:CreateTexture(nil, "OVERLAY")
gapTex:SetColorTexture(0, 0, 0, 1)
gapTex:SetPoint("TOP", biomeTex, "BOTTOM")

local function ApplySizeAndAlpha()
    local db = GetDB()
    biomeTex:SetSize(db.size, db.size)
    castTex:SetSize(db.size, db.size)
    local gap = db.size <= 8 and 1 or 4
    gapTex:SetSize(db.size, gap)
    main:SetSize(db.size, db.size * 2 + gap)
    biomeTex:SetAlpha(db.alpha)
    castTex:SetAlpha(db.alpha)
    gapTex:SetAlpha(db.alpha)
end

local function SetPoint(db)
    if db.point then
        main:ClearAllPoints()
        main:SetPoint(db.point.point, UIParent, db.point.relPoint, db.point.x, db.point.y)
    end
end

--------------------------------------------------------------------
-- Logic
--------------------------------------------------------------------
local calibrating = false
local flashColor = nil
local flashUntil = 0

local function CurrentCast()
    local name = UnitCastingInfo("player")
    if name then return name end
    name = UnitChannelInfo("player")
    return name or nil
end

local function SpecColor()
    local spec = GetSpecialization and GetSpecialization() or nil
    return SPEC_COLORS[spec] or DUNGEON_GRAY
end

-- Blend the colors of every school bit set in a combined schoolMask
-- (e.g. Frostfire = Frost+Fire -> average of blue and red-orange).
local function SchoolColor(mask)
    local r, g, b, n = 0, 0, 0, 0
    for bit, c in pairs(ns.SCHOOL_COLORS) do
        if mask % (bit * 2) >= bit then
            r, g, b, n = r + c[1], g + c[2], b + c[3], n + 1
        end
    end
    if n == 0 then return nil end
    return {r / n, g / n, b / n}
end

local function SpellColor(spellName)
    if not spellName then return SpecColor() end
    local c = ns.SPELL_COLORS[spellName]
    if c then return c end
    local lower = string.lower(spellName)
    if string.find(lower, "teleport", 1, true) or string.find(lower, "portal", 1, true) then
        return PORTAL_COLOR
    end
    local mask = ns.SPELL_SCHOOL[spellName]
    if mask then
        local sc = SchoolColor(mask)
        if sc then return sc end
    end
    return SpecColor()
end

local function IsDaytime()
    local ok, hour = pcall(GetGameTime)
    if ok and type(hour) == "number" then
        return hour >= 6 and hour < 18
    end
    return true
end

local function BiomeColor()
    local inInstance, instanceType = IsInInstance()
    if inInstance and instanceType ~= "none" then
        return DUNGEON_GRAY
    end
    local zone = GetZoneText() or ""
    local entry = SKY_MAP[zone]
    if entry then
        return IsDaytime() and entry[1] or entry[2]
    end
    return IsDaytime() and DEFAULT_DAY or DEFAULT_NIGHT
end

local function UpdateCast()
    if calibrating then return end
    local spell = CurrentCast()
    if spell then
        local c = SpellColor(spell)
        castTex:SetColorTexture(c[1], c[2], c[3], 1)
    elseif flashColor and GetTime() < flashUntil then
        castTex:SetColorTexture(flashColor[1], flashColor[2], flashColor[3], 1)
    else
        castTex:SetColorTexture(0.03, 0.03, 0.03, 1)
    end
end

local function UpdateBiome()
    if calibrating then return end
    local c = BiomeColor()
    biomeTex:SetColorTexture(c[1], c[2], c[3], 1)
end

C_Timer.NewTicker(0.05, UpdateCast)
C_Timer.NewTicker(1.0, UpdateBiome)
-- Register events defensively: an unknown event name throws on some
-- clients and would abort the rest of the file (killing /bcs).
local function SafeRegister(frame, event)
    local ok = pcall(frame.RegisterEvent, frame, event)
    if not ok then
        print("|cff33ff99BiomeCastSync:|r event not available on this client: " .. event)
    end
    return ok
end

SafeRegister(main, "PLAYER_ENTERING_WORLD")
SafeRegister(main, "ZONE_CHANGED")
SafeRegister(main, "ZONE_CHANGED_NEW_AREA")
SafeRegister(main, "ZONE_CHANGED_INDOORS")
-- GAME_TIME_CHANGED does not exist on the WoW: Forever client; day/night
-- is re-checked every second by the biome ticker instead.
SafeRegister(main, "UNIT_SPELLCAST_SUCCEEDED")
main:SetScript("OnEvent", function(_, event, ...)
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit = ...
        if unit == "player" then
            -- Modern clients: (unit, castGUID, spellID)
            -- Old clients:   (unit, spellName, rank, ...)
            local a, b = select(2, ...)
            local name
            if type(b) == "number" then
                name = GetSpellInfo and GetSpellInfo(b) or nil
            elseif type(a) == "string" then
                name = a
            end
            if name then
                flashColor = SpellColor(name)
                flashUntil = GetTime() + (GetDB().flash or 1.5)
            end
        end
        return
    end
    UpdateBiome()
    if event == "PLAYER_ENTERING_WORLD" then
        UpdateCast()
    end
end)

--------------------------------------------------------------------
-- Slash commands: /bcs
--------------------------------------------------------------------
local function SavePosition()
    local db = GetDB()
    local point, _, relPoint, x, y = main:GetPoint(1)
    db.point = { point = point, relPoint = relPoint, x = x, y = y }
end

local function PrintPositions()
    local ok, scale = pcall(function() return UIParent:GetEffectiveScale() end)
    if not ok or not scale then scale = 1 end
    local bx, by = biomeTex:GetCenter()
    local cx, cy = castTex:GetCenter()
    if not bx or not by or not cx or not cy then
        print("|cff33ff99BiomeCastSync:|r could not read the dot positions (frame not laid out yet) - try again in a second.")
        return
    end
    local s = math.floor
    -- physical px, bottom-left origin (WoW) and top-left origin (Windows/mss)
    local okH, _, physH = pcall(GetPhysicalScreenSize)
    if not okH or not physH or physH <= 0 then physH = 768 * scale end
    local bxw, byw = s(bx * scale), s(by * scale)
    local cxw, cyw = s(cx * scale), s(cy * scale)
    print(("|cff33ff99BiomeCastSync:|r biome dot = %d, %d (WoW px, bottom-left) = %d, %d (Windows px, top-left)")
        :format(bxw, byw, bxw, s(physH - byw)))
    print(("|cff33ff99BiomeCastSync:|r cast  dot = %d, %d (WoW px, bottom-left) = %d, %d (Windows px, top-left)")
        :format(cxw, cyw, cxw, s(physH - cyw)))
end

SLASH_BIOMECASTSYNC1 = "/bcs"
SlashCmdList["BIOMECASTSYNC"] = function(msg)
    local cmd, rest = string.match(msg, "(%S*)%s*(.*)")
    local arg, arg2 = string.match(rest or "", "(%S*)%s*(%S*)")
    local db = GetDB()
    cmd = string.lower(cmd or "")
    if cmd == "move" or cmd == "unlock" then
        main:EnableMouse(true)
        main:SetMovable(true)
        print("|cff33ff99BiomeCastSync:|r drag the dots, then type |cffffff00/bcs lock|r")
    elseif cmd == "lock" then
        main:EnableMouse(false)
        SavePosition()
        print("|cff33ff99BiomeCastSync:|r position saved.")
    elseif cmd == "size" then
        local n = tonumber(arg)
        if n and n >= 4 and n <= 256 then
            db.size = n
            ApplySizeAndAlpha()
            print("|cff33ff99BiomeCastSync:|r size set to " .. n .. "px.")
        else
            print("Usage: /bcs size <4-256>")
        end
    elseif cmd == "micro" then
        db.size = 4
        db.alpha = 1.0
        ApplySizeAndAlpha()
        print("|cff33ff99BiomeCastSync:|r micro mode: 4x4 px dots. Run /bcs calib, then govee_sync.py --calibrate.")
    elseif cmd == "big" then
        db.size = 64
        ApplySizeAndAlpha()
        print("|cff33ff99BiomeCastSync:|r big mode: 64x64 px dots.")
    elseif cmd == "flash" then
        local n = tonumber(arg)
        if n and n >= 0.2 and n <= 5 then
            db.flash = n
            print("|cff33ff99BiomeCastSync:|r instant-spell linger set to " .. n .. "s.")
        else
            print("Usage: /bcs flash <0.2-5>  (current: " .. (db.flash or 1.5) .. "s)")
        end
    elseif cmd == "corner" then
        local corners = {
            bottomright = { "BOTTOMRIGHT", -10, 10 },
            bottomleft  = { "BOTTOMLEFT", 10, 10 },
            topright    = { "TOPRIGHT", -10, -10 },
            topleft     = { "TOPLEFT", 10, -10 },
        }
        local c = string.lower(arg or "bottomright")
        local p = corners[c]
        if not p then
            print("Usage: /bcs corner <bottomright|bottomleft|topright|topleft>")
        else
            db.point = { point = p[1], relPoint = p[1], x = p[2], y = p[3] }
            SetPoint(db)
            print("|cff33ff99BiomeCastSync:|r dots pinned to the " .. c .. " corner.")
            print("Now run /bcs calib, then govee_sync.py --calibrate, then /bcs calib to update config.json.")
        end
    elseif cmd == "at" then
        local x, y = tonumber(arg), tonumber(arg2)
        if x and y then
            db.point = { point = "BOTTOMLEFT", relPoint = "BOTTOMLEFT", x = x, y = y }
            SetPoint(db)
            print(("|cff33ff99BiomeCastSync:|r dots frame bottom-left at %d, %d (WoW coords, origin bottom-left). Use /bcs pos for dot centers.")
                :format(x, y))
        else
            print("Usage: /bcs at <x> <y>  (WoW screen coords, origin bottom-left)")
        end
    elseif cmd == "reset" then
        db.point = nil
        main:ClearAllPoints()
        main:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMRIGHT", -60, 60)
        print("|cff33ff99BiomeCastSync:|r position reset to the default (bottom-right, -60, 60).")
    elseif cmd == "calib" then
        calibrating = not calibrating
        if calibrating then
            biomeTex:SetColorTexture(1, 0, 1, 1)   -- magenta
            castTex:SetColorTexture(0, 1, 1, 1)    -- cyan
            print("|cff33ff99BiomeCastSync:|r calibration colors ON (magenta/cyan).")
            print("Run  govee_sync.py --calibrate  now, then /bcs calib again to resume.")
        else
            UpdateBiome()
            UpdateCast()
            print("|cff33ff99BiomeCastSync:|r calibration off - back to live colors.")
        end
    elseif cmd == "pos" then
        PrintPositions()
    elseif cmd == "alpha" then
        local n = tonumber(arg)
        if n and n >= 0.1 and n <= 1 then
            db.alpha = n
            ApplySizeAndAlpha()
            print("|cff33ff99BiomeCastSync:|r alpha set to " .. n .. ".")
        else
            print("Usage: /bcs alpha <0.1-1>")
        end
    elseif cmd == "test" then
        local demos = { {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 1, 1} }
        local i = 0
        C_Timer.NewTicker(1.0, function()
            i = i % #demos + 1
            biomeTex:SetColorTexture(demos[i][1], demos[i][2], demos[i][3], 1)
            castTex:SetColorTexture(demos[i][1], demos[i][2], demos[i][3], 1)
        end, #demos * 2)
        print("|cff33ff99BiomeCastSync:|r cycling demo colors for 8s...")
    else
        print("|cff33ff99BiomeCastSync commands:|r")
        print("  /bcs micro - 4px dots (for external samplers)")
        print("  /bcs calib - magenta/cyan calibration colors (for --calibrate)")
        print("  /bcs pos   - print dot coordinates (manual fallback)")
        print("  /bcs flash <0.2-5> - instant-spell linger seconds (GCD)")
        print("  /bcs corner <corner> - pin dots to a corner (bottomright default)")
        print("  /bcs at <x> <y> - set exact position (WoW coords, bottom-left origin)")
        print("  /bcs reset - back to the default position")
        print("  /bcs move / lock - reposition dots by dragging")
        print("  /bcs size <4-256> | alpha <0.1-1> | big | test")
    end
end

--------------------------------------------------------------------
-- Init
--------------------------------------------------------------------
main:SetScript("OnDragStart", function(self) self:StartMoving() end)
main:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    SavePosition()
end)
main:RegisterForDrag("LeftButton")

ApplySizeAndAlpha()
SetPoint(GetDB())
UpdateBiome()
UpdateCast()
