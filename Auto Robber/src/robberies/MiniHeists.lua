--[[
	Mini heists: fast sweep of the $500 cash pickups plus the custom-prompt
	objects scattered around the map.

	Cash pickups:

		workspace.ObjectSelection.Cash (Model)
			CashReward (IntValue)
			Cash (MeshPart)
				Cash (Script)
					Event (RemoteEvent)

	Once the server accepts a pickup it marks the model as taken:

		workspace.ObjectSelection.Cash (Model)
			Nope
				Cash (MeshPart)
					Cash (Script)
						Event (RemoteEvent)

	The server only accepts the event when the player is close to the pickup,
	so the sweep teleports onto the nearest one, fires, then polls for the
	"Nope" marker. The moment it appears the pickup is confirmed collected and
	the sweep moves straight to the next nearest pickup, with no fixed
	post-fire delay.

	Prompt objects (ATMs, slot machines, safes, diamond boxes, TVs and cash
	registers) use the game's custom proximity-prompt flow instead of a
	ProximityPrompt:

		workspace.ObjectSelection.ATM (Model)
			ATM (Part)
				ATM (Script)
					Event (RemoteEvent)

	The legit client fires ReplicatedStorage.PromptHold:FireServer(part), holds
	for 10 * 0.34 = 3.4 seconds, then fires the object's Event. The server-side
	prompt guard requires at least 2.57s (10 * 0.34 * 0.8 - 0.15), rejects
	anything outside 15 studs, and only accepts the Criminal team colors
	(Bright red / Bright violet). The sweep uses a 2.8s hold: far enough above
	2.57s to survive event-dispatch jitter, but 0.6s faster than the visual
	hold. On success the part is renamed to "Nope".
]]

local MiniHeists = {}

local CRIMINAL_RED = BrickColor.new("Bright red")
local CRIMINAL_VIOLET = BrickColor.new("Bright violet")

-- The guard accepts 2.57s (10 * 0.34 * 0.8 - 0.15). Live tests showed 2.58s
-- and 2.59s are a coin flip because of event-dispatch jitter, while 2.7s and
-- 2.8s are reliable. The legit client's visual hold is 3.4s.
local PROMPT_HOLD = 2.8
local PROMPT_RANGE = 15
-- Stay put when the next object is already inside this radius. One stud of
-- margin keeps the guard's 15-stud check satisfied while the hold is pinned.
local PROMPT_CLUSTER_RANGE = PROMPT_RANGE - 1

-- Only the objects that pay enough to justify a prompt hold. The $100 TipJar
-- is deliberately absent. Tier 1 runs before the cash registers (tier 2).
local PROMPT_OBJECTS = {
	ATM = { part = "ATM", reward = 1000, tier = 1 },
	SlotMachine = { part = "SlotMachine", reward = 1000, tier = 1 },
	Safe = { part = "SmashCash", reward = 1000, tier = 1 },
	DiamondBox = { part = "SmashCash", reward = 1000, tier = 1 },
	TV = { part = "StealTV", reward = 500, tier = 1 },
	CashRegister = { part = "SmashCash", reward = 500, tier = 2 },
}

-- One prompt pass is enough for a server visit: Main.lua rejoins after the
-- cycle. Slot machines do not respawn on a timer either; the game only reopens
-- them when HeistStatus.Casino.Locked flips to false.
local promptSweepDone = false

-- A pickup is unavailable as soon as the server moves its Cash part under a
-- "Nope" child (or removes the model entirely).
local function isTaken(model)
	if not model or not model.Parent then
		return true
	end
	return model:FindFirstChild("Nope") ~= nil
end

local function findPickups(core)
	local selection = core.services.workspace:FindFirstChild("ObjectSelection")
	if not selection then
		return {}
	end

	local pickups = {}
	for _, child in ipairs(selection:GetChildren()) do
		if child.Name == "Cash" and child:IsA("Model") and not isTaken(child) then
			local part = child:FindFirstChild("Cash")
			local cashScript = part and part:FindFirstChild("Cash")
			local event = cashScript and cashScript:FindFirstChild("Event")
			if part and part:IsA("BasePart") and part.Parent == child
				and event and event:IsA("RemoteEvent") then
				local reward = child:FindFirstChild("CashReward")
				pickups[#pickups + 1] = {
					model = child,
					part = part,
					event = event,
					reward = reward and reward:IsA("IntValue") and reward.Value or 0,
				}
			end
		end
	end
	return pickups
end

local function nearestPickup(core, pickups, used)
	local root = core:getRoot()
	if not root then
		return nil
	end

	local best, bestDistance
	for _, pickup in ipairs(pickups) do
		if not used[pickup.model]
			and not isTaken(pickup.model)
			and pickup.part.Parent == pickup.model
			and pickup.event.Parent then
			local distance = (pickup.part.Position - root.Position).Magnitude
			if not bestDistance or distance < bestDistance then
				best = pickup
				bestDistance = distance
			end
		end
	end
	return best
end

-- Poll the model until the server marks it taken. Returns true on the frame
-- the "Nope" structure shows up, false if the timeout expires first.
local function waitForTaken(pickup, timeout, pollInterval)
	local deadline = os.clock() + timeout
	while os.clock() < deadline do
		if isTaken(pickup.model) then
			return true
		end
		task.wait(pollInterval)
	end
	return isTaken(pickup.model)
end

-- The object script is a direct child of the prompt part and exposes an
-- "Event" RemoteEvent. Match that shape instead of relying on the script name.
local function findPromptEvent(part)
	for _, child in ipairs(part:GetChildren()) do
		if child:IsA("Script") then
			local event = child:FindFirstChild("Event")
			if event and event:IsA("RemoteEvent") then
				return event
			end
		end
	end
	return nil
end

local function findPromptPart(model, partName)
	for _, child in ipairs(model:GetChildren()) do
		if child.Name == partName and child:IsA("BasePart") then
			local event = findPromptEvent(child)
			if event then
				return child, event
			end
		end
	end
	return nil
end

local function findPromptObjects(core)
	local selection = core.services.workspace:FindFirstChild("ObjectSelection")
	if not selection then
		return {}
	end

	local objects = {}
	for _, model in ipairs(selection:GetChildren()) do
		local config = model:IsA("Model") and PROMPT_OBJECTS[model.Name]
		if config then
			local part, event = findPromptPart(model, config.part)
			if part and event then
				local reward = config.reward
				local rewardValue = model:FindFirstChild("CashReward")
				if rewardValue and rewardValue:IsA("IntValue") then
					reward = rewardValue.Value
				end
				objects[#objects + 1] = {
					model = model,
					part = part,
					event = event,
					reward = reward,
					tier = config.tier,
				}
			end
		end
	end
	return objects
end

-- The prompt scripts rename their main part to "Nope" on success. The model
-- itself keeps its original name, so the part is the success marker.
local function isPromptTaken(object)
	local part = object.part
	return part == nil
		or not part.Parent
		or part.Parent ~= object.model
		or part.Name == "Nope"
end

-- Tier 1 (ATMs, slot machines, safes, diamond boxes, TVs) runs before the
-- cash registers. Within a tier the higher payout wins, then the nearest
-- object. The list is re-scanned every step so a reset object can rejoin.
-- When a station group is active, its remaining members are cleared first.
local function bestPromptObject(root, objects, used, preferred)
	if not root then
		return nil
	end

	local function pick(list)
		local best, bestScore, bestDistance
		for _, object in ipairs(list) do
			if not used[object.part] and not isPromptTaken(object) then
				local distance = (object.part.Position - root.Position).Magnitude
				local score = object.tier * 1000000 - object.reward
				if not bestScore or score < bestScore
					or (score == bestScore and distance < bestDistance) then
					best = object
					bestScore = score
					bestDistance = distance
				end
			end
		end
		return best
	end

	if preferred then
		local group = {}
		for _, object in ipairs(objects) do
			if preferred[object.part] then
				group[#group + 1] = object
			end
		end
		local best = pick(group)
		if best then
			return best
		end
	end
	return pick(objects)
end

-- Smallest enclosing circle centre in the XZ plane. The optimum is always
-- defined by one, two or three of the points, so testing every point, pair
-- midpoint and triple circumcentre is exact for these small groups.
local function stationCentre(points)
	local bestX, bestZ, bestMax
	local function consider(x, z)
		local maxDistance = 0
		for _, point in ipairs(points) do
			local dx = point.X - x
			local dz = point.Z - z
			local distance = dx * dx + dz * dz
			if distance > maxDistance then
				maxDistance = distance
			end
		end
		if not bestMax or maxDistance < bestMax then
			bestX, bestZ, bestMax = x, z, maxDistance
		end
	end

	for _, point in ipairs(points) do
		consider(point.X, point.Z)
	end
	for i = 1, #points do
		for j = i + 1, #points do
			local a, b = points[i], points[j]
			consider((a.X + b.X) / 2, (a.Z + b.Z) / 2)
		end
	end
	for i = 1, #points do
		for j = i + 1, #points do
			for k = j + 1, #points do
				local a, b, c = points[i], points[j], points[k]
				local d = 2 * (a.X * (b.Z - c.Z)
					+ b.X * (c.Z - a.Z)
					+ c.X * (a.Z - b.Z))
				if math.abs(d) > 0.0001 then
					local a2 = a.X * a.X + a.Z * a.Z
					local b2 = b.X * b.X + b.Z * b.Z
					local c2 = c.X * c.X + c.Z * c.Z
					consider(
						(a2 * (b.Z - c.Z) + b2 * (c.Z - a.Z) + c2 * (a.Z - b.Z)) / d,
						(a2 * (c.X - b.X) + b2 * (a.X - c.X) + c2 * (b.X - a.X)) / d
					)
				end
			end
		end
	end
	return bestX, bestZ
end

-- Pick one standing spot that covers the anchor and as many nearby same-tier
-- objects as possible. The station is above the highest part, so the guard's
-- 15-stud check sees the same short vertical offset as a normal teleport.
local function findPromptStation(anchor, objects, used, tpHeight)
	local anchorPosition = anchor.part.Position
	local candidates = {}
	for _, object in ipairs(objects) do
		if object ~= anchor
			and object.tier == anchor.tier
			and not used[object.part]
			and not isPromptTaken(object)
			and (object.part.Position - anchorPosition).Magnitude
				<= PROMPT_CLUSTER_RANGE * 2 then
			candidates[#candidates + 1] = object
		end
	end
	if #candidates == 0 then
		return nil
	end

	table.sort(candidates, function(a, b)
		return (a.part.Position - anchorPosition).Magnitude
			< (b.part.Position - anchorPosition).Magnitude
	end)
	while #candidates > 6 do
		table.remove(candidates)
	end

	local bestGroup, bestStation, bestMax
	local count = #candidates
	for mask = 0, 2 ^ count - 1 do
		local group = { anchor }
		for i = 1, count do
			if math.floor(mask / 2 ^ (i - 1)) % 2 == 1 then
				group[#group + 1] = candidates[i]
			end
		end
		if #group > 1 then
			local points = {}
			local maxY = -math.huge
			for _, object in ipairs(group) do
				local position = object.part.Position
				points[#points + 1] = position
				if position.Y > maxY then
					maxY = position.Y
				end
			end
			local x, z = stationCentre(points)
			local station = Vector3.new(x, maxY + tpHeight, z)
			local maxDistance = 0
			for _, point in ipairs(points) do
				local distance = (station - point).Magnitude
				if distance > maxDistance then
					maxDistance = distance
				end
			end
			if maxDistance <= PROMPT_CLUSTER_RANGE
				and (not bestGroup
					or #group > #bestGroup
					or (#group == #bestGroup and maxDistance < bestMax)) then
				bestGroup = group
				bestStation = station
				bestMax = maxDistance
			end
		end
	end
	if not bestGroup then
		return nil
	end
	return bestStation, bestGroup
end

local function isCriminal(player)
	local color = player and player.TeamColor
	return color == CRIMINAL_RED or color == CRIMINAL_VIOLET
end

local function waitForPromptTaken(object, timeout, pollInterval)
	local deadline = os.clock() + timeout
	while os.clock() < deadline do
		if isPromptTaken(object) then
			return true
		end
		task.wait(pollInterval)
	end
	return isPromptTaken(object)
end

local function runCashSweep(core, settings)
	local pickups = findPickups(core)
	if #pickups == 0 then
		return true
	end

	local stats = core.stats
	local cashBefore
	if stats then
		stats:updateCash()
		cashBefore = stats:getCash()
	end

	local preFireDelay = settings.preFireDelay or core:getBaseWait()
	local confirmTimeout = settings.confirmTimeout or math.max(core:getBaseWait(), 0.25)
	local pollInterval = settings.pollInterval or 0.02
	local tpHeight = settings.tpHeight or 3
	local fireAttempts = settings.fireAttempts or 2

	local noclipConnection = core:startNoclip(nil)
	local used = {}
	local collected = 0
	local expected = 0
	local aborted = false

	core:setStep(string.format("Sweeping mini heists (%d)...", #pickups))

	while not core.stopped do
		if core:isDead() then
			aborted = true
			core:rejoin("mini heist sweep")
			break
		end

		-- Another player joined: stop at a safe boundary. The next robbery
		-- flow will idle until the server is solo again.
		if core:hasOtherPlayers() then
			break
		end

		-- Re-scan every iteration so the sweep always heads for the closest
		-- pickup that is still available, including one that respawned while
		-- the sweep was running.
		pickups = findPickups(core)
		local pickup = nearestPickup(core, pickups, used)
		if not pickup then
			break
		end
		used[pickup.model] = true

		local character = core.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			break
		end

		local targetCFrame = CFrame.new(pickup.part.Position + Vector3.new(0, tpHeight, 0))
		character:PivotTo(targetCFrame)
		core:enforcePosition(targetCFrame, core.settings.movement.teleportLockTime)
		task.wait(preFireDelay)

		-- Fire, then poll for the "Nope" marker. If the server rejected the
		-- attempt (the position may not have replicated yet), re-teleport and
		-- try again. Move on the instant the pickup is confirmed taken.
		local taken = false
		for attempt = 1, fireAttempts do
			if isTaken(pickup.model) then
				break
			end
			if pickup.part.Parent ~= pickup.model or not pickup.event.Parent then
				break
			end

			pickup.event:FireServer(pickup.part)
			taken = waitForTaken(pickup, confirmTimeout, pollInterval)
			if taken then
				break
			end

			if attempt < fireAttempts then
				character:PivotTo(targetCFrame)
				core:enforcePosition(targetCFrame, core.settings.movement.teleportLockTime)
				task.wait(preFireDelay)
			end
		end

		if taken then
			collected += 1
			expected += pickup.reward
		end
	end

	core:stopNoclip(noclipConnection)
	core:setStep("Mini heists done (" .. collected .. " collected)")

	if stats and collected > 0 then
		-- The HUD can lag behind the server by a moment; prefer the real cash
		-- delta and fall back to the pickups' advertised rewards.
		task.wait(1)
		stats:updateCash()
		local earned = 0
		local cashAfter = stats:getCash()
		if cashBefore and cashAfter and cashAfter > cashBefore then
			earned = cashAfter - cashBefore
		else
			earned = expected
		end
		stats:recordEvent(string.format(
			"Mini heists: %d pickup%s (+%s)",
			collected,
			collected == 1 and "" or "s",
			"$" .. core.shared.formatNumber(earned)
		))
	end

	if aborted then
		return false
	end
	return not core:isDead()
end

-- Custom-prompt sweep. Every object follows the same sequence as the legit
-- client: teleport within range (or stay put when already in range), fire
-- PromptHold with the part, hold, then fire the object's Event. The server
-- guard clears the pending hold on every Event, so a retry starts with a
-- fresh PromptHold. Clustered objects are cleared from one spot; one hold
-- still pays exactly one object.
local function runPromptSweep(core, settings)
	if promptSweepDone then
		return true
	end
	if settings.promptEnabled == false then
		return true
	end
	if core:hasOtherPlayers() then
		return true
	end

	local player = core.shared.getPlayer()
	if not isCriminal(player) then
		return true
	end

	local promptHold = core.services.replicatedStorage:FindFirstChild("PromptHold")
	if not promptHold or not promptHold:IsA("RemoteEvent") then
		return true
	end

	local objects = findPromptObjects(core)
	if #objects == 0 then
		return true
	end

	local stats = core.stats
	local cashBefore
	if stats then
		stats:updateCash()
		cashBefore = stats:getCash()
	end

	local preFireDelay = settings.preFireDelay or core:getBaseWait()
	local holdTime = math.clamp(settings.promptHold or PROMPT_HOLD, PROMPT_HOLD, 10)
	local confirmTimeout = math.max(settings.confirmTimeout or 0.35, core:getBaseWait())
	local pollInterval = settings.pollInterval or 0.02
	local tpHeight = math.min(settings.tpHeight or 3, PROMPT_RANGE - 1)
	local attempts = settings.promptAttempts or 2

	local noclipConnection = core:startNoclip(nil)
	local used = {}
	local stationParts
	local collected = 0
	local expected = 0
	local aborted = false
	local completed = false

	core:setStep(string.format("Sweeping prompt mini heists (%d)...", #objects))

	while not core.stopped do
		if core:isDead() then
			aborted = true
			core:rejoin("prompt mini heist sweep")
			break
		end

		if core:hasOtherPlayers() then
			break
		end
		if not isCriminal(player) then
			break
		end

		local currentRoot = core:getRoot()
		if not currentRoot then
			break
		end

		objects = findPromptObjects(core)
		local object = bestPromptObject(currentRoot, objects, used, stationParts)
		if not object then
			completed = true
			break
		end
		if stationParts and not stationParts[object.part] then
			-- The preferred group is gone (taken or unavailable); stop
			-- preferring it and fall back to the normal priority order.
			stationParts = nil
		end
		used[object.part] = true
		if stationParts then
			stationParts[object.part] = nil
			if next(stationParts) == nil then
				stationParts = nil
			end
		end

		local character = core.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			break
		end

		-- Clustered objects (the three-register corners, the 14-stud register
		-- pair, the slot-machine pairs) can share one standing spot. When the
		-- next object is already inside the guard's 15-stud radius, stay put.
		-- Otherwise pick a station that covers the anchor plus as many nearby
		-- same-tier objects as possible, so the whole group is cleared without
		-- another teleport. One hold still pays exactly one object.
		local distance = (object.part.Position - root.Position).Magnitude
		local stayPut = settings.promptCluster ~= false
			and distance <= PROMPT_CLUSTER_RANGE

		local targetCFrame
		if stayPut then
			targetCFrame = root.CFrame
			core:enforcePosition(targetCFrame, holdTime + confirmTimeout + 0.5)
		else
			local station, group
			if settings.promptCluster ~= false then
				station, group = findPromptStation(object, objects, used, tpHeight)
			end
			if station then
				targetCFrame = CFrame.new(station)
				stationParts = {}
				for _, member in ipairs(group) do
					if member ~= object then
						stationParts[member.part] = true
					end
				end
				if next(stationParts) == nil then
					stationParts = nil
				end
			else
				targetCFrame = CFrame.new(object.part.Position + Vector3.new(0, tpHeight, 0))
			end
			character:PivotTo(targetCFrame)
			core:enforcePosition(
				targetCFrame,
				preFireDelay + holdTime + confirmTimeout + 0.5
			)
			task.wait(preFireDelay)
		end

		local taken = false
		for attempt = 1, attempts do
			if core:isDead() then
				break
			end
			if not isCriminal(player) then
				break
			end
			if isPromptTaken(object) then
				break
			end
			if not promptHold.Parent or not object.event.Parent then
				break
			end

			-- The normal teleport lock is much shorter than the hold. Keep the
			-- character pinned inside the guard's 15-stud radius for the whole
			-- hold, then refresh once more before the Event.
			core:enforcePosition(targetCFrame, holdTime + confirmTimeout + 0.5)

			promptHold:FireServer(object.part)
			task.wait(holdTime)

			if core:isDead() then
				break
			end
			if not isCriminal(player) then
				break
			end
			if isPromptTaken(object) then
				taken = true
				break
			end
			if not object.event.Parent then
				break
			end

			core:enforcePosition(targetCFrame, confirmTimeout + 0.5)
			object.event:FireServer()
			taken = waitForPromptTaken(object, confirmTimeout, pollInterval)
			if taken then
				break
			end

			-- A rejected Event cleared the server's pending hold, so a retry
			-- has to repeat the full PromptHold + hold sequence.
			if attempt < attempts then
				if stayPut then
					core:enforcePosition(
						targetCFrame,
						holdTime + confirmTimeout + 0.5
					)
				else
					character:PivotTo(targetCFrame)
					core:enforcePosition(
						targetCFrame,
						preFireDelay + holdTime + confirmTimeout + 0.5
					)
					task.wait(preFireDelay)
				end
			end
		end

		if taken then
			collected += 1
			expected += object.reward
		end
	end

	core:stopNoclip(noclipConnection)
	core:setStep("Prompt mini heists done (" .. collected .. " collected)")

	if stats and collected > 0 then
		-- Match the cash sweep: prefer the real balance delta so VIP or other
		-- payout multipliers are included, then fall back to the listed value.
		task.wait(1)
		stats:updateCash()
		local earned = 0
		local cashAfter = stats:getCash()
		if cashBefore and cashAfter and cashAfter > cashBefore then
			earned = cashAfter - cashBefore
		else
			earned = expected
		end
		stats:recordEvent(string.format(
			"Prompt mini heists: %d object%s (+%s)",
			collected,
			collected == 1 and "" or "s",
			"$" .. core.shared.formatNumber(earned)
		))
	end

	if aborted then
		return false
	end

	-- A clean pass is not repeated: the cycle rejoins after Bank. A pass that
	-- was interrupted by another player is left open so a later MiniHeists
	-- call can finish the remaining objects.
	if not core.stopped and completed and not core:hasOtherPlayers() then
		promptSweepDone = true
	end
	return not core:isDead()
end

function MiniHeists.run(core)
	if core.stopped then
		return false
	end

	-- Never leave an active heist early: sweeps only run between robberies.
	if core.state.midHeist then
		return true
	end

	local settings = core.settings.miniHeists or {}
	if settings.enabled == false then
		return true
	end

	local pickups = findPickups(core)
	local promptObjects = {}
	if settings.promptEnabled ~= false and not promptSweepDone then
		promptObjects = findPromptObjects(core)
	end
	local promptReady = #promptObjects > 0
		and isCriminal(core.shared.getPlayer())

	if #pickups == 0 and not promptReady then
		return true
	end

	if core:hasOtherPlayers() then
		if not core:waitForSolo(nil, "Sweeping mini heists...") then
			return false
		end
	end
	if core:isDead() then
		core:rejoin("mini heist sweep")
		return false
	end

	if #pickups > 0 then
		if not runCashSweep(core, settings) then
			return false
		end
	end

	if not runPromptSweep(core, settings) then
		return false
	end

	return not core:isDead()
end

return MiniHeists
