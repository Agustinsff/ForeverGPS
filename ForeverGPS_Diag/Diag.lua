-- ForeverGPS Diagnóstico
-- Prueba qué APIs de posición / orientación / velocidad / distancia responden en WoW: Forever,
-- dentro y fuera de mazmorras, y si devuelven valores "secretos" (reglas de Midnight).
-- Comandos: /fgpsdiag (mostrar/ocultar), /fgpsdiag snap (guardar captura), /fgpsdiag clear (borrar capturas)
-- Las capturas quedan en WTF\Account\<cuenta>\SavedVariables\ForeverGPS_Diag.lua tras /reload o salir.

local ADDON = ...
local issecret = issecretvalue or function() return false end

local function pack(...) return { n = select("#", ...), ... } end

-- Convierte un valor en texto: coloreado para la ventana y plano para la captura.
local function show(v)
	if issecret(v) then return "|cffff5050SECRETO|r", "SECRET" end
	if v == nil then return "|cff888888nil|r", "nil" end
	local t = type(v)
	if t == "number" then
		local s = (math.floor(v) == v) and tostring(v) or string.format("%.3f", v)
		return "|cff60ff60" .. s .. "|r", s
	elseif t == "boolean" or t == "string" then
		local s = tostring(v)
		return "|cff60ff60" .. s .. "|r", s
	elseif t == "table" then
		if issecret(v.x) or issecret(v.y) then return "|cffff5050SECRETO|r", "SECRET" end
		if type(v.x) == "number" and type(v.y) == "number" then
			local s = string.format("x=%.4f y=%.4f", v.x, v.y)
			return "|cff60ff60" .. s .. "|r", s
		end
		return "table", "table"
	end
	return t, t
end

-- Ejecuta fn protegida y devuelve sus resultados como texto coloreado y plano.
local function probe(fn)
	local r = pack(pcall(fn))
	if not r[1] then
		local msg = tostring(r[2]):gsub("^.-:%d+: ", ""):sub(1, 60)
		return "|cffff9900ERROR: " .. msg .. "|r", "ERROR: " .. msg
	end
	if r.n <= 1 then return show(nil) end
	local colored, plain = {}, {}
	for i = 2, r.n do
		colored[#colored + 1], plain[#plain + 1] = show(r[i])
	end
	return table.concat(colored, ", "), table.concat(plain, ", ")
end

local function inCombat()
	local c = InCombatLockdown()
	return issecret(c) or c
end

local function unitExists(unit)
	local ok, e = pcall(UnitExists, unit)
	if not ok then return false end
	return issecret(e) or e
end

-- Ítems con rango conocido (lista de LibRangeCheck). Puede que algunos no existan en Forever:
-- en ese caso devuelven nil y se ve en la tabla.
local FRIEND_ITEMS = { { 5, 37727 }, { 8, 34368 }, { 10, 32321 }, { 15, 1251 }, { 20, 21519 }, { 25, 31463 },
	{ 30, 1180 }, { 35, 18904 }, { 40, 34471 }, { 45, 32698 }, { 60, 32825 }, { 80, 35278 } }
local HARM_ITEMS = { { 5, 37727 }, { 8, 34368 }, { 10, 32321 }, { 15, 33069 }, { 20, 10645 }, { 25, 24268 },
	{ 30, 835 }, { 35, 24269 }, { 40, 28767 }, { 45, 23836 }, { 60, 32825 }, { 80, 35278 } }

local IsItemInRangeFn = (C_Item and C_Item.IsItemInRange) or IsItemInRange

local function requestItems()
	if not (C_Item and C_Item.RequestLoadItemDataByID) then return end
	for _, list in ipairs({ FRIEND_ITEMS, HARM_ITEMS }) do
		for _, e in ipairs(list) do pcall(C_Item.RequestLoadItemDataByID, e[2]) end
	end
end

-- Hechizos del libro con rango distinto (uno por rango, hasta 8), para IsSpellInRange.
local rangeSpells = {}

local function spellInfo(id)
	if C_Spell and C_Spell.GetSpellInfo then
		local info = C_Spell.GetSpellInfo(id)
		if info then return info.name, info.maxRange end
	elseif GetSpellInfo then
		local name, _, _, _, _, maxRange = GetSpellInfo(id)
		return name, maxRange
	end
end

local function scanSpells()
	local found, byRange = {}, {}
	local function consider(id)
		if type(id) ~= "number" or issecret(id) then return end
		local ok, name, maxRange = pcall(spellInfo, id)
		if ok and name and type(maxRange) == "number" and not issecret(maxRange) and maxRange > 0
			and not byRange[maxRange] then
			byRange[maxRange] = true
			found[#found + 1] = { id = id, name = name, range = maxRange }
		end
	end
	pcall(function()
		if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
			local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
			for i = 1, C_SpellBook.GetNumSpellBookSkillLines() do
				local line = C_SpellBook.GetSpellBookSkillLineInfo(i)
				if line then
					for j = line.itemIndexOffset + 1, line.itemIndexOffset + line.numSpellBookItems do
						local item = C_SpellBook.GetSpellBookItemInfo(j, bank)
						if item and not item.isPassive then consider(item.spellID or item.actionID) end
					end
				end
			end
		elseif GetNumSpellTabs then
			for t = 1, GetNumSpellTabs() do
				local _, _, offset, num = GetSpellTabInfo(t)
				for j = offset + 1, offset + num do
					local _, id = GetSpellBookItemInfo(j, "spell")
					consider(id)
				end
			end
		end
	end)
	table.sort(found, function(a, b) return a.range < b.range end)
	while #found > 8 do table.remove(found) end
	rangeSpells = found
end

local function spellInRange(id, name, unit)
	if C_Spell and C_Spell.IsSpellInRange then return C_Spell.IsSpellInRange(id, unit) end
	return IsSpellInRange(name, unit)
end

-- Arma todas las filas: { sección } o { etiqueta, coloreado, plano }.
local function collect()
	local rows = {}
	local function section(title) rows[#rows + 1] = { title } end
	local function add(label, fn) local c, p = probe(fn); rows[#rows + 1] = { label, c, p } end
	local function skip(label, why) rows[#rows + 1] = { label, "|cffaaaaaa" .. why .. "|r", why } end
	local combat = inCombat()

	section("Estado")
	add("InCombatLockdown()", InCombatLockdown)
	add("IsInInstance()", IsInInstance)
	add("GetInstanceInfo() nombre/tipo/id", function()
		local r = pack(GetInstanceInfo())
		return r[1], r[2], r[8]
	end)
	add("GetRealZoneText()", GetRealZoneText)
	add("GetSubZoneText()", GetSubZoneText)
	add("GetMinimapZoneText()", GetMinimapZoneText)
	add("GetZoneText()", GetZoneText)

	section("Posición del jugador")
	add("UnitPosition(player) y,x,z,inst", function() return UnitPosition("player") end)
	add("C_Map.GetBestMapForUnit(player)", function() return C_Map.GetBestMapForUnit("player") end)
	add("C_Map.GetPlayerMapPosition", function()
		local map = C_Map.GetBestMapForUnit("player")
		if issecret(map) or not map then return map end
		return C_Map.GetPlayerMapPosition(map, "player")
	end)
	add("GetPlayerFacing()", GetPlayerFacing)
	add("GetUnitSpeed(player) actual/correr", function() return GetUnitSpeed("player") end)
	add("IsFalling() / IsSwimming()", function() return IsFalling(), IsSwimming() end)

	section("Grupo (party1)")
	if unitExists("party1") then
		add("UnitPosition(party1)", function() return UnitPosition("party1") end)
		add("UnitInRange(party1)", function() return UnitInRange("party1") end)
		add("UnitDistanceSquared(party1)", function() return UnitDistanceSquared("party1") end)
	else
		skip("party1", "sin grupo")
	end

	section("Objetivo (target)")
	if unitExists("target") then
		add("UnitName(target)", function() return UnitName("target") end)
		add("UnitGUID(target) -> npcID", function()
			local guid = UnitGUID("target")
			if issecret(guid) or type(guid) ~= "string" then return guid end
			local kind, _, _, _, _, npcID = strsplit("-", guid)
			return kind, npcID
		end)
		-- ¿Hay algo NO secreto que identifique al NPC dentro de la mazmorra?
		add("UnitLevel / UnitHealthMax", function() return UnitLevel("target"), UnitHealthMax("target") end)
		add("UnitClassification / CreatureType", function()
			return UnitClassification("target"), UnitCreatureType("target")
		end)
		add("UnitCreatureFamily / UnitSex", function() return UnitCreatureFamily("target"), UnitSex("target") end)
		add("UnitReaction / UnitIsDead", function() return UnitReaction("player", "target"), UnitIsDead("target") end)
		add("GetRaidTargetIndex(target)", function() return GetRaidTargetIndex("target") end)
		add("Tooltip línea 1", function()
			local data = C_TooltipInfo and C_TooltipInfo.GetUnit("target")
			local line = data and data.lines and data.lines[1]
			return line and line.leftText
		end)
		add("Tooltip guid", function()
			local data = C_TooltipInfo and C_TooltipInfo.GetUnit("target")
			return data and data.guid
		end)
		add("Modelo: FileID / DisplayInfo", function()
			local m = ForeverGPSDiagModel or CreateFrame("PlayerModel", "ForeverGPSDiagModel", UIParent)
			m:SetSize(1, 1)
			m:SetUnit("target")
			local fileID = m.GetModelFileID and m:GetModelFileID()
			local display = m.GetDisplayInfo and m:GetDisplayInfo()
			return fileID, display
		end)
		add("Texto de su placa de nombre", function()
			local plate = C_NamePlate.GetNamePlateForUnit("target")
			local uf = plate and plate.UnitFrame
			local fs = uf and (uf.name or uf.Name)
			return fs and fs:GetText()
		end)
		add("UnitPosition(target)", function() return UnitPosition("target") end)
		add("UnitDistanceSquared(target)", function() return UnitDistanceSquared("target") end)
		add("UnitIsVisible(target)", function() return UnitIsVisible("target") end)
		if combat then
			skip("CheckInteractDistance 1-4", "omitido en combate (función protegida)")
			skip("IsItemInRange", "omitido en combate (función protegida)")
		else
			add("CheckInteractDistance 1/2/3/4", function()
				return CheckInteractDistance("target", 1), CheckInteractDistance("target", 2),
					CheckInteractDistance("target", 3), CheckInteractDistance("target", 4)
			end)
			local harm = UnitCanAttack("player", "target")
			local list = (not issecret(harm) and harm) and HARM_ITEMS or FRIEND_ITEMS
			for _, e in ipairs(list) do
				add(string.format("IsItemInRange %dyd (%d)", e[1], e[2]), function()
					return IsItemInRangeFn(e[2], "target")
				end)
			end
		end
		for _, s in ipairs(rangeSpells) do
			add(string.format("IsSpellInRange %dyd %s", s.range, s.name), function()
				return spellInRange(s.id, s.name, "target")
			end)
		end
	else
		skip("target", "sin objetivo: seleccioná un NPC")
	end

	section("Placas de nombre")
	add("C_NamePlate.GetNamePlates() cantidad", function()
		local plates = C_NamePlate.GetNamePlates()
		return plates and #plates or 0
	end)
	if unitExists("nameplate1") then
		add("UnitGUID(nameplate1)", function() return UnitGUID("nameplate1") end)
		add("UnitPosition(nameplate1)", function() return UnitPosition("nameplate1") end)
		if not combat then
			add("CheckInteractDistance(nameplate1,4)", function() return CheckInteractDistance("nameplate1", 4) end)
		end
	end
	return rows
end

-- Ventana
local frame = CreateFrame("Frame", "ForeverGPSDiagFrame", UIParent, "BackdropTemplate")
frame:SetSize(520, 200)
frame:SetPoint("LEFT", UIParent, "LEFT", 40, 0)
frame:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 } })
frame:SetBackdropColor(0, 0, 0, 0.85)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
frame:SetClampedToScreen(true)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -8)
title:SetText("ForeverGPS diagnóstico  |cffaaaaaa/fgpsdiag snap guarda captura|r")

local labels = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
labels:SetPoint("TOPLEFT", 10, -26)
labels:SetJustifyH("LEFT")
labels:SetWidth(230)

local values = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
values:SetPoint("TOPLEFT", 245, -26)
values:SetJustifyH("LEFT")
values:SetWidth(265)
values:SetWordWrap(false)

local function render()
	local rows = collect()
	local l, v = {}, {}
	for _, r in ipairs(rows) do
		if #r == 1 then
			l[#l + 1], v[#v + 1] = "|cffffd100" .. r[1] .. "|r", " "
		else
			l[#l + 1], v[#v + 1] = r[1], r[2]
		end
	end
	labels:SetText(table.concat(l, "\n"))
	values:SetText(table.concat(v, "\n"))
	frame:SetHeight(labels:GetStringHeight() + 36)
end

local elapsedSince = 0
frame:SetScript("OnUpdate", function(_, elapsed)
	elapsedSince = elapsedSince + elapsed
	if elapsedSince >= 0.5 then
		elapsedSince = 0
		render()
	end
end)

-- Capturas guardadas
local function snapshot(tag)
	ForeverGPSDiagDB.snaps = ForeverGPSDiagDB.snaps or {}
	local snap = { tag = tag, time = date("%Y-%m-%d %H:%M:%S"), results = {} }
	local section = ""
	for _, r in ipairs(collect()) do
		if #r == 1 then
			section = r[1]
		else
			snap.results[#snap.results + 1] = section .. " | " .. r[1] .. " = " .. r[3]
		end
	end
	local list = ForeverGPSDiagDB.snaps
	list[#list + 1] = snap
	while #list > 60 do table.remove(list, 1) end
	print(string.format("|cffffd100ForeverGPS|r: captura #%d guardada (%s). Se escribe al disco con /reload.", #list, tag))
end

local lastCombatSnap = 0
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("SPELLS_CHANGED")
events:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON then
		ForeverGPSDiagDB = ForeverGPSDiagDB or {}
		if not ForeverGPSDiagDB.shown then frame:Hide() end
		requestItems()
	elseif event == "SPELLS_CHANGED" then
		if not inCombat() then scanSpells() end
	elseif event == "PLAYER_ENTERING_WORLD" then
		C_Timer.After(5, function()
			local inst = IsInInstance()
			if issecret(inst) then inst = "?" end
			if frame:IsShown() then snapshot(inst == true and "entrada a instancia" or (inst == "?" and "entrada (estado secreto)" or "exterior")) end
		end)
	elseif event == "PLAYER_REGEN_DISABLED" then
		if GetTime() - lastCombatSnap > 60 then
			lastCombatSnap = GetTime()
			C_Timer.After(2, function() if frame:IsShown() then snapshot("en combate") end end)
		end
	end
end)

SLASH_FOREVERGPSDIAG1 = "/fgpsdiag"
SlashCmdList.FOREVERGPSDIAG = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "snap" then
		snapshot("manual")
	elseif msg == "clear" then
		ForeverGPSDiagDB.snaps = {}
		print("|cffffd100ForeverGPS|r: capturas borradas.")
	else
		frame:SetShown(not frame:IsShown())
		ForeverGPSDiagDB.shown = frame:IsShown()
	end
end
