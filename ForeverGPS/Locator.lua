-- ForeverGPS: localizador por trilateración.
-- Dentro de las mazmorras el juego no da la posición, pero la flecha de navegación sí da la distancia
-- (C_Navigation.GetDistance) al punto que se esté siguiendo. Se va siguiendo un punto de vuelo tras
-- otro, se anota la distancia a cada uno y se busca el punto (x, y, z) y la velocidad (vx, vy) que
-- mejor explican todas esas distancias (mínimos cuadrados, Gauss-Newton amortiguado).
local _, GPS = ...
local issecret = issecretvalue or function() return false end

local PIN_TAXI = Enum and Enum.SuperTrackingMapPinType and Enum.SuperTrackingMapPinType.TaxiNode or 2

local ACTIVE = 7            -- anclas en rotación
local MIN_SEPARATION = 300  -- dos anclas más cerca que esto (yd) cuentan como una
local SETTLE = 0.05         -- s tras cambiar de ancla antes de aceptar una lectura
local STALE_WINDOW = 0.5    -- mientras tanto, una lectura igual a la anterior es la vieja
local TIMEOUT = 0.8         -- s sin lectura válida: se cuenta como fallo
local MISSES_TO_DROP = 2    -- fallos seguidos para descartar un ancla
local HISTORY = 3           -- lecturas guardadas por ancla
local MAX_AGE = 2.5         -- s: lecturas más viejas no entran al cálculo
local MIN_ANCHORS = 4
local ACCEPT_RMS = 8        -- yd: error medio máximo para aceptar una posición
local REJECTS_TO_RESET = 4
local MAX_SPEED = 40
local EXTRAPOLATE = 0.5     -- s máximos que se adelanta la posición con la velocidad
local HEADING_SPEED = 3     -- yd/s mínimos para actualizar la orientación
local STILL_SAMPLES = 30    -- posiciones que se promedian estando quieto
local STILL_RESET = 6       -- yd: si quieto la posición salta más que esto, se reinicia el promedio
local SMOOTH_TIME = 0.1     -- s: suavizado del punto que se muestra
local SNAP_DISTANCE = 15    -- yd: saltos mayores se muestran de inmediato

local L = {}                -- estado del localizador
GPS.Locator = L

local driver = CreateFrame("Frame")
driver:Hide()

-- Álgebra --------------------------------------------------------------------------------------

-- Resuelve A x = b (n x n) por eliminación gaussiana con pivoteo. Devuelve nil si es singular.
local function solveLinear(A, b, n)
	for col = 1, n do
		local pivot, best = col, math.abs(A[col][col])
		for row = col + 1, n do
			local v = math.abs(A[row][col])
			if v > best then pivot, best = row, v end
		end
		if best < 1e-12 then return nil end
		A[col], A[pivot] = A[pivot], A[col]
		b[col], b[pivot] = b[pivot], b[col]
		for row = col + 1, n do
			local f = A[row][col] / A[col][col]
			if f ~= 0 then
				for k = col, n do A[row][k] = A[row][k] - f * A[col][k] end
				b[row] = b[row] - f * b[col]
			end
		end
	end
	local x = {}
	for row = n, 1, -1 do
		local s = b[row]
		for k = row + 1, n do s = s - A[row][k] * x[k] end
		x[row] = s / A[row][row]
	end
	return x
end

local function det3(m)
	return m[1][1] * (m[2][2] * m[3][3] - m[2][3] * m[3][2])
		- m[1][2] * (m[2][1] * m[3][3] - m[2][3] * m[3][1])
		+ m[1][3] * (m[2][1] * m[3][2] - m[2][2] * m[3][1])
end

-- Elección de anclas -----------------------------------------------------------------------------

-- Elige las anclas con mejor geometría vista desde `center`: direcciones lo más distintas posible
-- (maximiza el determinante de la suma de u·uᵀ), incluida la altura.
local function chooseAnchors(center, deaf)
	local cand = {}
	for id, a in pairs(GPS.Anchors) do
		if not deaf[id] then
			local dx, dy, dz = a[1] - center[1], a[2] - center[2], a[3] - center[3]
			local r = math.sqrt(dx * dx + dy * dy + dz * dz)
			if r > 1 then
				cand[#cand + 1] = { id = id, x = a[1], y = a[2], z = a[3], name = a[5], u = { dx / r, dy / r, dz / r } }
			end
		end
	end
	table.sort(cand, function(p, q) return p.id < q.id end)

	local chosen, order = {}, {}
	local M = { { 1e-3, 0, 0 }, { 0, 1e-3, 0 }, { 0, 0, 1e-3 } }
	local function tooClose(c)
		for _, o in ipairs(chosen) do
			local dx, dy, dz = c.x - o.x, c.y - o.y, c.z - o.z
			if dx * dx + dy * dy + dz * dz < MIN_SEPARATION * MIN_SEPARATION then return true end
		end
	end
	while #cand > 0 do
		local bestIndex, bestScore
		for i, c in ipairs(cand) do
			if not tooClose(c) then
				local u = c.u
				local T = {}
				for r = 1, 3 do
					T[r] = {}
					for k = 1, 3 do T[r][k] = M[r][k] + u[r] * u[k] end
				end
				local score = det3(T)
				if not bestScore or score > bestScore then bestIndex, bestScore = i, score end
			end
		end
		if not bestIndex then break end
		local c = table.remove(cand, bestIndex)
		for r = 1, 3 do
			for k = 1, 3 do M[r][k] = M[r][k] + c.u[r] * c.u[k] end
		end
		chosen[#chosen + 1] = c
		order[#order + 1] = c.id
	end
	return order
end

local function newAnchor(id)
	local a = GPS.Anchors[id]
	return { id = id, x = a[1], y = a[2], z = a[3], name = a[5], hist = {}, misses = 0 }
end

-- Seguimiento del jugador (para devolverlo al terminar) -------------------------------------------

local function rememberTracking()
	local saved = {}
	pcall(function() saved.quest = C_SuperTrack.GetSuperTrackedQuestID() end)
	pcall(function() saved.waypoint = C_SuperTrack.IsSuperTrackingUserWaypoint() end)
	return saved
end

local function restoreTracking(saved)
	pcall(C_SuperTrack.ClearSuperTrackedMapPin)
	if not saved then return end
	if saved.quest and saved.quest ~= 0 then
		pcall(C_SuperTrack.SetSuperTrackedQuestID, saved.quest)
	elseif saved.waypoint then
		pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
	end
end

-- La marca de navegación en pantalla saltaría de punto de vuelo en punto de vuelo: se oculta.
local hookedMarker, guard = false, false
local function hideMarker(hide)
	local marker = SuperTrackedFrame
	if type(marker) ~= "table" or not marker.SetAlpha then return end
	if not hookedMarker then
		hookedMarker = true
		hooksecurefunc(marker, "SetAlpha", function(self, alpha)
			if L.running and not guard and alpha and alpha > 0 then
				guard = true
				self:SetAlpha(0)
				guard = false
			end
		end)
	end
	guard = true
	marker:SetAlpha(hide and 0 or 1)
	guard = false
end

-- Cálculo de la posición -------------------------------------------------------------------------

local function collect(now, since)
	local obs, seen = {}, 0
	for _, a in ipairs(L.anchors) do
		local used = false
		for _, h in ipairs(a.hist) do
			if now - h.t <= MAX_AGE and h.t >= since then
				obs[#obs + 1] = { a = a, d = h.d, t = h.t }
				used = true
			end
		end
		if used then seen = seen + 1 end
	end
	return obs, seen
end

-- Gauss-Newton sobre p = (x, y, z) y, si hay datos de sobra, v = (vx, vy).
local function solve(now)
	-- Lo ideal es usar solo lecturas tomadas desde el último cambio entre andar y estar quieto;
	-- hasta que haya suficientes se usan todas.
	local obs, seen = collect(now, L.motionSince or 0)
	local fresh = seen >= MIN_ANCHORS
	if not fresh then obs, seen = collect(now, 0) end
	if seen < MIN_ANCHORS then return end
	local still = fresh and L.moving == false

	local tmin = now
	for _, o in ipairs(obs) do if o.t < tmin then tmin = o.t end end
	local withVelocity = not still and #obs >= 7 and now - tmin > 0.6
	local n = withVelocity and 5 or 3

	local prev = L.fix
	local p
	if prev and now - prev.t < 3 then
		p = { prev.x, prev.y, prev.z, withVelocity and prev.vx or 0, withVelocity and prev.vy or 0 }
	else
		p = { L.center[1], L.center[2], L.center[3], 0, 0 }
	end
	local zPrior = prev and now - prev.t < 3 and prev.z or nil

	local rms
	for iter = 1, (prev and 4 or 12) do
		local A, b = {}, {}
		for r = 1, n do
			A[r] = {}
			for k = 1, n do A[r][k] = 0 end
			b[r] = 0
		end
		local sum, wsum = 0, 0
		for _, o in ipairs(obs) do
			local dt = o.t - now
			local qx = p[1] + (withVelocity and p[4] * dt or 0)
			local qy = p[2] + (withVelocity and p[5] * dt or 0)
			local dx, dy, dz = qx - o.a.x, qy - o.a.y, p[3] - o.a.z
			local range = math.sqrt(dx * dx + dy * dy + dz * dz)
			if range > 0 then
				local res = range - o.d
				local w = 1 / (1 + 2 * (now - o.t))
				local J = { dx / range, dy / range, dz / range, dx / range * dt, dy / range * dt }
				for r = 1, n do
					for k = 1, n do A[r][k] = A[r][k] + w * J[r] * J[k] end
					b[r] = b[r] - w * J[r] * res
				end
				sum, wsum = sum + w * res * res, wsum + w
			end
		end
		rms = math.sqrt(sum / math.max(wsum, 1e-9))
		-- amortiguación y una referencia débil para la altura, que las anclas lejanas fijan mal
		for r = 1, n do A[r][r] = A[r][r] * 1.001 + 1e-6 end
		if zPrior then
			A[3][3] = A[3][3] + 0.02
			b[3] = b[3] - 0.02 * (p[3] - zPrior)
		end
		local step = solveLinear(A, b, n)
		if not step then return end
		local moved = 0
		for r = 1, n do
			p[r] = p[r] + step[r]
			moved = moved + math.abs(step[r])
		end
		if moved < 0.01 then break end
	end

	local speed = math.sqrt(p[4] * p[4] + p[5] * p[5])
	if speed > MAX_SPEED then p[4], p[5] = 0, 0 end

	if rms > ACCEPT_RMS then
		L.rejects = L.rejects + 1
		if L.rejects >= REJECTS_TO_RESET then
			L.fix, L.rejects = nil, 0
		end
		L.lastRms = rms
		return
	end
	L.rejects = 0
	L.lastRms = rms
	L.fix = { x = p[1], y = p[2], z = p[3], vx = p[4], vy = p[5], t = now, rms = rms, count = seen }
	if withVelocity and L.moving ~= false and speed >= HEADING_SPEED and speed <= MAX_SPEED then
		-- x apunta al norte, y al oeste: el ángulo desde el norte hacia el oeste es la orientación del juego
		local target = math.atan2(p[5], p[4])
		if L.heading then
			local diff = (target - L.heading + math.pi) % (2 * math.pi) - math.pi
			L.heading = L.heading + 0.5 * diff
		else
			L.heading = target
		end
	end
	-- Quieto: se promedian las posiciones para que el punto no tiemble.
	if still then
		local s = L.still
		if s and math.abs(p[1] - s.x) + math.abs(p[2] - s.y) < STILL_RESET then
			s.n = math.min(s.n + 1, STILL_SAMPLES)
			s.x, s.y, s.z = s.x + (p[1] - s.x) / s.n, s.y + (p[2] - s.y) / s.n, s.z + (p[3] - s.z) / s.n
		else
			L.still = { x = p[1], y = p[2], z = p[3], n = 1 }
		end
	else
		L.still = nil
	end
end

-- El juego avisa cuándo el personaje empieza y deja de moverse.
local motion = CreateFrame("Frame")
motion:RegisterEvent("PLAYER_STARTED_MOVING")
motion:RegisterEvent("PLAYER_STOPPED_MOVING")
motion:SetScript("OnEvent", function(_, event)
	L.moving = event == "PLAYER_STARTED_MOVING"
	L.motionSince = GetTime()
	L.still = nil
end)

-- Rotación de anclas -----------------------------------------------------------------------------

local function track(index, now)
	L.current = index
	L.switchedAt, L.prevFrame, L.checked = now, nil, false
	local a = L.anchors[index]
	if not a then return end
	local ok = pcall(C_SuperTrack.SetSuperTrackedMapPin, PIN_TAXI, a.id)
	if not ok then L.pausedUntil = now + 2 end
end

local function replace(index)
	local a = L.anchors[index]
	L.deaf[a.id] = true
	if GPS.Note then GPS.Note(string.format("ancla descartada: %s (%d) motivo=%s", a.name, a.id, a.lastMiss or "?")) end
	local nextId = table.remove(L.pool, 1)
	if nextId then
		L.anchors[index] = newAnchor(nextId)
	else
		table.remove(L.anchors, index)
		if L.current > #L.anchors then L.current = 1 end
	end
end

local function advance(now)
	if #L.anchors == 0 then return end
	track(L.current % #L.anchors + 1, now)
end

local function record(a, d, now)
	table.insert(a.hist, { d = d, t = now })
	while #a.hist > HISTORY do table.remove(a.hist, 1) end
	a.misses = 0
	L.lastAccepted = d
	solve(now)
end

-- Un ancla que no dio lectura: tras varios fallos seguidos se cambia por otra del resto.
local function miss(now)
	local a = L.anchors[L.current]
	a.misses = a.misses + 1
	if a.misses >= MISSES_TO_DROP then
		replace(L.current)
		if #L.anchors < MIN_ANCHORS then
			L.status = "sin anclas suficientes"
			L.pausedUntil = now + 5
		end
		track(math.min(L.current, math.max(#L.anchors, 1)), now)
	else
		advance(now)
	end
end

local function step(now)
	if now < (L.pausedUntil or 0) then return end
	local a = L.anchors[L.current]
	if not a then return end

	-- ¿el juego aceptó seguir este punto de vuelo?
	if not L.checked and now - L.switchedAt > 0.1 and C_SuperTrack.GetSuperTrackedMapPin then
		L.checked = true
		local _, id = C_SuperTrack.GetSuperTrackedMapPin()
		if issecret(id) or id ~= a.id then
			a.lastMiss = "pin rechazado (" .. (issecret(id) and "secreto" or tostring(id)) .. ")"
			miss(now)
			return
		end
	end

	local d = C_Navigation.GetDistance()
	if issecret(d) then
		L.status = "pausado: distancia oculta (combate)"
		L.pausedUntil = now + 1
		return
	end
	L.status = nil
	local waited = now - L.switchedAt
	if type(d) == "number" and d > 0 and waited >= SETTLE then
		local stale = L.lastAccepted and math.abs(d - L.lastAccepted) < 1 and waited < STALE_WINDOW
		if not stale and L.prevFrame and math.abs(d - L.prevFrame) < 2 then
			record(a, d, now)
			advance(now)
			return
		end
		L.prevFrame = d
	end
	if waited >= TIMEOUT then
		a.lastMiss = "sin distancia (" .. tostring(d) .. ")"
		miss(now)
	end
end

driver:SetScript("OnUpdate", function()
	local now = GetTime()
	local ok, err = pcall(step, now)
	if not ok then
		L.status = "error: " .. tostring(err):sub(1, 80)
		if GPS.Note then GPS.Note(L.status) end
		L.pausedUntil = now + 1
	end
end)

-- API ----------------------------------------------------------------------------------------------

function L.Available()
	return C_SuperTrack and C_SuperTrack.SetSuperTrackedMapPin and C_Navigation and C_Navigation.GetDistance
		and GPS.Anchors ~= nil
end

-- center: { x, y, z } aproximado de la mazmorra, para elegir anclas y arrancar el cálculo.
function L.Start(instanceID, center)
	if not L.Available() then return false end
	if L.running and L.instanceID == instanceID then return true end
	if L.running then L.Stop() end

	L.deaf = L.deaf or {}
	L.center = center or { 0, 0, 0 }
	local order = chooseAnchors(L.center, L.deaf)
	if #order < MIN_ANCHORS then return false end
	L.anchors, L.pool = {}, {}
	for i, id in ipairs(order) do
		if i <= ACTIVE then
			L.anchors[i] = newAnchor(id)
		else
			L.pool[#L.pool + 1] = id
		end
	end
	L.instanceID = instanceID
	L.fix, L.heading, L.rejects, L.lastAccepted, L.lastRms, L.status = nil, nil, 0, nil, nil, nil
	L.pausedUntil = 0
	L.still, L.shown, L.motionSince = nil, nil, 0
	local okMoving, isMoving = pcall(function() return IsPlayerMoving and IsPlayerMoving() end)
	if okMoving and not issecret(isMoving) and isMoving ~= nil then
		L.moving = isMoving and true or false
	else
		L.moving = nil
	end
	L.saved = rememberTracking()
	L.running = true
	hideMarker(true)
	track(1, GetTime())
	driver:Show()
	return true
end

function L.Stop()
	if not L.running then return end
	L.running = false
	driver:Hide()
	L.fix = nil
	restoreTracking(L.saved)
	L.saved = nil
	hideMarker(false)
end

-- Posición actual (x norte, y oeste, z), orientación estimada, error medio y anclas usadas.
function L.Get()
	local fix = L.fix
	if not L.running or not fix then return nil end
	local now = GetTime()
	if now - fix.t > 3 then return nil end
	local tx, ty, tz
	if L.still then
		tx, ty, tz = L.still.x, L.still.y, L.still.z
	else
		local ahead = math.min(now - fix.t, EXTRAPOLATE)
		tx, ty, tz = fix.x + fix.vx * ahead, fix.y + fix.vy * ahead, fix.z
	end
	-- el punto mostrado se acerca suavemente al calculado, como el del mapa del juego
	local s = L.shown
	if not s or now - s.t > 1 or math.abs(tx - s.x) + math.abs(ty - s.y) > SNAP_DISTANCE then
		s = { x = tx, y = ty, z = tz, t = now }
		L.shown = s
	elseif now > s.t then
		local k = 1 - math.exp(-(now - s.t) / SMOOTH_TIME)
		s.x, s.y, s.z, s.t = s.x + (tx - s.x) * k, s.y + (ty - s.y) * k, s.z + (tz - s.z) * k, now
	end
	return s.x, s.y, s.z, L.heading, fix.rms, fix.count
end
