-- ForeverGPS: arranca el localizador dentro de mazmorras, muestra su estado y pasa la posición
-- al mapa de ForeverDungeonRoutes (si está instalado).
-- /fgps        estado        /fgps on | off   activar o desactivar
-- /fgps badge  mostrar u ocultar el cartelito de estado (oculto por defecto)
-- /fgps log    grabar posiciones (se guardan en SavedVariables al hacer /reload)
local ADDON, GPS = ...
_G.ForeverGPS = GPS
local issecret = issecretvalue or function() return false end
local L = GPS.Locator

local function say(msg) print("|cff4fc3f7ForeverGPS|r: " .. msg) end

local function safe(v)
	if issecret(v) then return nil end
	return v
end

-- Centro aproximado de la mazmorra, con los pisos de ForeverDungeonRoutes.
local function dungeonCenter(instanceID)
	local DR = _G.ForeverDungeonRoutes
	if not (DR and DR.GetDungeonsForInstance and DR.Floors) then return { 0, 0, 0 } end
	local sx, sy, n = 0, 0, 0
	for _, dungeon in ipairs(DR:GetDungeonsForInstance(instanceID) or {}) do
		for _, floor in ipairs(dungeon.floors or {}) do
			local w = DR.Floors[floor] and DR.Floors[floor].world
			if w then
				sx, sy, n = sx + (w[1] + w[3]) / 2, sy + (w[2] + w[4]) / 2, n + 1
			end
		end
	end
	if n == 0 then return { 0, 0, 0 } end
	return { sx / n, sy / n, 0 }
end

local function currentInstance()
	local inInstance, kind = IsInInstance()
	inInstance, kind = safe(inInstance), safe(kind)
	local id = safe((select(8, GetInstanceInfo())))
	if inInstance == true and (kind == "party" or kind == "raid") and type(id) == "number" then
		return id
	end
end

-- Anota un evento en la grabación (si está activa).
local function note(text)
	if ForeverGPSDB and ForeverGPSDB.logging then
		local log = ForeverGPSDB.log
		log[#log + 1] = string.format("%.1f|EVENTO|%s", GetTime(), text)
	end
end
GPS.Note = note

local function describeAvailability()
	local function has(v) return v and "sí" or "NO" end
	return string.format("C_SuperTrack=%s SetSuperTrackedMapPin=%s C_Navigation=%s GetDistance=%s anclas=%s",
		has(C_SuperTrack), has(C_SuperTrack and C_SuperTrack.SetSuperTrackedMapPin), has(C_Navigation),
		has(C_Navigation and C_Navigation.GetDistance), has(GPS.Anchors))
end

-- Autochequeo: deja anotado (en SavedVariables) si en esta versión del juego se consigue posición,
-- y avisa en el chat si no, para notar enseguida cuando un parche lo rompe.
local HEALTH_WAIT = 20
local warned = false

local function recordHealth(ok, reason)
	local version, build, _, interface = GetBuildInfo()
	ForeverGPSDB.health = {
		ok = ok, reason = reason, time = date("%Y-%m-%d %H:%M:%S"),
		client = string.format("%s.%s", tostring(version), tostring(build)), interface = interface,
		instance = L.instanceID,
	}
	if not ok and not warned then
		warned = true
		say("|cffff6060no consigo tu posición en esta mazmorra|r (" .. reason
			.. "). Puede que un parche del juego lo haya roto. Cliente " .. ForeverGPSDB.health.client .. ".")
	end
end

local function scheduleHealth(instanceID, attempt)
	C_Timer.After(HEALTH_WAIT, function()
		if not L.running or L.instanceID ~= instanceID then return end
		if L.Get() then
			recordHealth(true, "posición fijada")
		elseif InCombatLockdown() and (attempt or 1) < 6 then
			scheduleHealth(instanceID, (attempt or 1) + 1) -- en combate la distancia puede estar oculta: se reintenta
		else
			recordHealth(false, L.status or ("sin posición tras " .. HEALTH_WAIT * (attempt or 1) .. " s"))
		end
	end)
end

local function refresh()
	if ForeverGPSDB.disabled then
		L.Stop()
		return
	end
	local inInstance, kind = IsInInstance()
	local id = currentInstance()
	note(string.format("zona: instancia=%s tipo=%s id=%s", tostring(safe(inInstance)), tostring(safe(kind)), tostring(id)))
	if id then
		local wasRunning = L.running and L.instanceID == id
		local ok, started = pcall(L.Start, id, dungeonCenter(id))
		if ok and started then
			if not wasRunning then
				note("localizador iniciado con " .. #L.anchors .. " anclas")
				scheduleHealth(id)
			end
		else
			local why = ok and describeAvailability() or ("error: " .. tostring(started))
			note("no se pudo iniciar: " .. why)
			recordHealth(false, "no se pudo iniciar: " .. why)
		end
	else
		L.Stop()
	end
end

-- Integración con ForeverDungeonRoutes: si el juego no da la posición, se usa la calculada.
local function hookDungeonRoutes()
	local DR = _G.ForeverDungeonRoutes
	if not DR or DR.ForeverGPSHooked or not DR.GetUnitWorldPosition then return end
	DR.ForeverGPSHooked = true
	local origPos, origFacing = DR.GetUnitWorldPosition, DR.GetPlayerFacing
	DR.GetUnitWorldPosition = function(self, unit)
		local x, y, instanceID = origPos(self, unit)
		if x or unit ~= "player" then return x, y, instanceID end
		local fx, fy = L.Get()
		if fx then return fx, fy, L.instanceID end
		return x, y, instanceID
	end
	if origFacing then
		DR.GetPlayerFacing = function(self)
			local facing = origFacing(self)
			if facing then return facing end
			if L.Get() then return L.heading end
			return nil
		end
	end
end

-- Indicador de estado ----------------------------------------------------------------------------
local badge = CreateFrame("Frame", "ForeverGPSBadge", UIParent, "BackdropTemplate")
badge:SetSize(200, 22)
badge:SetPoint("TOP", UIParent, "TOP", 0, -120)
badge:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10,
	insets = { left = 2, right = 2, top = 2, bottom = 2 } })
badge:SetBackdropColor(0, 0, 0, 0.7)
badge:SetMovable(true)
badge:EnableMouse(true)
badge:RegisterForDrag("LeftButton")
badge:SetClampedToScreen(true)
badge:SetScript("OnDragStart", badge.StartMoving)
badge:SetScript("OnDragStop", function(self)
	self:StopMovingOrSizing()
	local point, _, rel, x, y = self:GetPoint()
	ForeverGPSDB.badge = { point, rel, x, y }
end)
badge:Hide()
local badgeText = badge:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
badgeText:SetPoint("CENTER")

local function describe()
	if not L.running then return "inactivo (fuera de mazmorra)" end
	local x, y, z, _, rms, count = L.Get()
	if x then
		return string.format("|cff60ff60fijado|r ±%.0f yd · %d anclas", rms, count), x, y, z
	end
	if L.status then return "|cffffa040" .. L.status .. "|r" end
	return "|cff80c0ffbuscando posición…|r"
end

local sinceBadge = 0
badge:SetScript("OnUpdate", function(self, elapsed)
	sinceBadge = sinceBadge + elapsed
	if sinceBadge >= 0.25 then
		sinceBadge = 0
		local text = describe()
		badgeText:SetText("GPS: " .. text)
		self:SetWidth(badgeText:GetStringWidth() + 20)
	end
end)

-- La grabación corre siempre (también con el localizador apagado, para ver por qué).
local logTimer = 0
local logger = CreateFrame("Frame")
logger:SetScript("OnUpdate", function(_, elapsed)
	logTimer = logTimer + elapsed
	if ForeverGPSDB and ForeverGPSDB.logging and logTimer >= 1 then
		logTimer = 0
		local x, y, z, heading, rms, count = L.Get()
		local log = ForeverGPSDB.log
		log[#log + 1] = string.format("%.1f|%s|%s|%s|%s|%s|%s|%s", GetTime(), L.running and (L.instanceID or "?") or "apagado",
			x and string.format("%.1f", x) or "-", y and string.format("%.1f", y) or "-",
			z and string.format("%.1f", z) or "-", heading and string.format("%.2f", heading) or "-",
			rms and string.format("%.1f", rms) or (L.lastRms and string.format("rech %.1f", L.lastRms) or "-"),
			L.status or (count and tostring(count)) or "-")
		while #log > 1800 do table.remove(log, 1) end
	end
end)

local watcher = CreateFrame("Frame")
watcher:SetScript("OnUpdate", function()
	-- el cartelito solo se ve si se pidió con /fgps badge
	badge:SetShown(L.running == true and ForeverGPSDB ~= nil and ForeverGPSDB.showBadge == true)
end)

-- Eventos y comandos -------------------------------------------------------------------------------
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
events:RegisterEvent("PLAYER_LOGOUT")
events:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON then
		ForeverGPSDB = ForeverGPSDB or {}
		ForeverGPSDB.log = ForeverGPSDB.log or {}
		local b = ForeverGPSDB.badge
		if b then
			badge:ClearAllPoints()
			badge:SetPoint(b[1], UIParent, b[2], b[3], b[4])
		end
	elseif event == "PLAYER_LOGIN" then
		hookDungeonRoutes()
	elseif event == "PLAYER_LOGOUT" then
		L.Stop()
	else
		C_Timer.After(1, refresh)
	end
end)

SLASH_FOREVERGPS1 = "/fgps"
SlashCmdList.FOREVERGPS = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "off" then
		ForeverGPSDB.disabled = true
		L.Stop()
		say("desactivado.")
	elseif msg == "on" then
		ForeverGPSDB.disabled = nil
		refresh()
		say("activado.")
	elseif msg == "badge" then
		ForeverGPSDB.showBadge = not ForeverGPSDB.showBadge
		say(ForeverGPSDB.showBadge and "cartelito de estado visible dentro de mazmorras." or "cartelito de estado oculto.")
	elseif msg == "log" then
		ForeverGPSDB.logging = not ForeverGPSDB.logging
		if ForeverGPSDB.logging then
			ForeverGPSDB.log = {}
			note("inicio de grabación: " .. describeAvailability() .. " corriendo=" .. tostring(L.running == true)
				.. " desactivado=" .. tostring(ForeverGPSDB.disabled == true))
			if not L.running then refresh() end
		end
		say(ForeverGPSDB.logging and "grabando posiciones (1 por segundo). /fgps log para parar y /reload para guardar."
			or "grabación detenida. Hacé /reload para guardarla.")
	else
		local text, x, y, z = describe()
		say(text .. (x and string.format("  (x %.1f, y %.1f, z %.1f)", x, y, z) or ""))
		if L.running and L.anchors then
			local names = {}
			for _, a in ipairs(L.anchors) do
				local last = a.hist[#a.hist]
				names[#names + 1] = string.format("%s %s", a.name, last and string.format("%.0f", last.d) or "?")
			end
			say("anclas: " .. table.concat(names, ", "))
		end
	end
end
