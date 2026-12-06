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

	The server accepts the event when the player is within 30 studs, and
	pickups have no hold, so a single station can fire a whole nearby group.
	The sweep picks the largest group it can cover, fires them together, then
	polls for the "Nope" markers. A pickup that is still open after the timeout
	is re-fired from the same pinned station.

	Prompt objects (ATMs, slot machines, safes and diamond boxes by default;
	TVs and cash registers only when miniHeists.minPromptReward is lowered)
	use the game's custom proximity-prompt flow instead of a ProximityPrompt:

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

	The prompt guard stores one pending hold per player and consumes it on the
	first Event, so two prompt objects can never be robbed at the same time.
	The sweep therefore teleports directly above each object, holds once, and
	moves on as soon as the "Nope" marker appears.
]]

local MiniHeists = {}

local CRIMINAL_RED = BrickColor.new("Bright red")
local CRIMINAL_VIOLET = BrickColor.new("Bright violet")

-- The guard accepts 2.57s (10 * 0.34 * 0.8 - 0.15). Live tests showed 2.58s
-- and 2.59s are a coin flip because of event-dispatch jitter, while 2.7s and
-- 2.8s are reliable. The legit client's visual hold is 3.4s.
local PROMPT_HOLD = 2.8
local PROMPT_RANGE = 15
-- Cash pickups have no hold and accept every Event fired within 30 studs, so
-- a station can cover a wider group. Two studs of margin keep a shared spot
-- safely inside that check.
local CASH_STATION_RANGE = 28

-- Every prompt object the sweep knows about. The $100 TipJar and Season 2
-- Luggage ($300 per piece) are deliberately absent: a hold costs about 3s,
-- which is worth far more in the main heists. The $500 TV and cash-register
-- entries stay here so lowering miniHeists.minPromptReward can restore them,
-- but the default $1,000 threshold skips them. Tier 1 runs before tier 2.
-- The real payout is read from the model's CashReward when present.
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

	local settings = core.settings.miniHeists or {}
	local minReward = tonumber(settings.minPromptReward) or 0
	local skipPositions = settings.skipPromptPositions
	local skipRadius = tonumber(settings.skipPromptRadius) or 6
	local objects = {}
	for _, model in ipairs(selection:GetChildren()) do
		local config = model:IsA("Model") and PROMPT_OBJECTS[model.Name]
		if config then
			local part, event = findPromptPart(model, config.part)
			if part and event then
				local skip = false
				if skipPositions then
					for _, position in ipairs(skipPositions) do
						if (part.Position - position).Magnitude <= skipRadius then
							skip = true
							break
						end
					end
				end

				local reward = config.reward
				local rewardValue = model:FindFirstChild("CashReward")
				if rewardValue and rewardValue:IsA("IntValue") then
					reward = rewardValue.Value
				end
				if not skip and reward >= minReward then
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
-- cash registers (tier 2, only present when minPromptReward is lowered).
-- Within a tier the higher payout wins, then the nearest object. The list is
-- re-scanned every step so a reset object can rejoin.
local function bestPromptObject(root, objects, used)
	if not root then
		return nil
	end

	local best, bestScore, bestDistance
	for _, object in ipairs(objects) do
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

-- Pick the largest subset of nearby items that fits inside one station circle
-- of `range`. Every item must expose a `.part` BasePart. The station sits
-- above the highest part, so the same short vertical offset is used as a
-- normal teleport.
local function bestStationGroup(anchor, candidates, range, tpHeight)
	if #candidates == 0 then
		return nil
	end

	local anchorPosition = anchor.part.Position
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
			for _, item in ipairs(group) do
				local position = item.part.Position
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
			if maxDistance <= range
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

-- Cash pickups are independent and have no hold, so a station can cover a
-- wide group. The server accepts every Event fired within 30 studs.
local function findCashStation(anchor, pickups, used, tpHeight)
	local anchorPosition = anchor.part.Position
	local candidates = {}
	for _, pickup in ipairs(pickups) do
		if pickup ~= anchor
			and not used[pickup.model]
			and not isTaken(pickup.model)
			and pickup.part.Parent == pickup.model
			and pickup.event.Parent
			and (pickup.part.Position - anchorPosition).Magnitude
				<= CASH_STATION_RANGE * 2 then
			candidates[#candidates + 1] = pickup
		end
	end
	return bestStationGroup(anchor, candidates, CASH_STATION_RANGE, tpHeight)
end

local function isCriminal(player)
	if not player then
		return false
	end
	local team = player.Team
	if team and team.Name == "Criminals" then
		return true
	end
	local color = player.TeamColor
	return color == CRIMINAL_RED or color == CRIMINAL_VIOLET
end

-- Mini heists do not turn their pickups in, so every mini-heist teleport can
-- use the same SetTeam respawn race as the main heists. The live bag is
-- deliberately ignored: those pickups are left unbanked, while queued
-- main-heist loot still blocks the respawn inside Core. Two consecutive
-- failures disable the race for the rest of the run so a broken SetTeam
-- cannot stall the sweep. Set miniHeists.respawnEveryTeleport = false to
-- respawn only on the first teleport again.
local function tryRespawnTeleport(core, state, targetCFrame, label)
	if not state or not targetCFrame or state.respawnDisabled then
		return false
	end
	local settings = core.settings.miniHeists or {}
	if core.settings.movement.respawnTeleport == false then
		return false
	end
	if settings.respawnEveryTeleport == false and state.respawnUsed then
		return false
	end

	local ok = core:respawnTeleport(targetCFrame.Position, label, nil, {
		ignoreBag = true,
	})
	if ok then
		state.respawnUsed = true
		state.respawnFailures = 0
		return true
	end

	state.respawnFailures = (state.respawnFailures or 0) + 1
	if state.respawnFailures >= 2 then
		state.respawnDisabled = true
	end
	return false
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

local function waitForPickupTaken(member, timeout, pollInterval)
	local deadline = os.clock() + timeout
	while os.clock() < deadline do
		if isTaken(member.model) then
			return true
		end
		task.wait(pollInterval)
	end
	return isTaken(member.model)
end

local function runCashSweep(core, settings, state)
	local pickups = findPickups(core)
	if #pickups == 0 then
		return true, 0
	end

	local debug = settings.debug == true
	local sweepStartedAt = os.clock()
	local initialCount = #pickups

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

		local character = core.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			break
		end

		-- Cash pickups have no hold, so every Event fired within 30 studs is
		-- accepted independently. Pick one station that covers the anchor and
		-- as many nearby pickups as possible, then fire the whole group.
		local groupStartedAt = os.clock()
		local group
		local targetCFrame
		local needsPivot = false
		local distance = (pickup.part.Position - root.Position).Magnitude
		if settings.cashCluster ~= false and distance <= CASH_STATION_RANGE then
			targetCFrame = root.CFrame
			group = { pickup }
			for _, other in ipairs(pickups) do
				if other ~= pickup
					and not used[other.model]
					and not isTaken(other.model)
					and other.part.Parent == other.model
					and other.event.Parent
					and (other.part.Position - root.Position).Magnitude
						<= CASH_STATION_RANGE then
					group[#group + 1] = other
				end
			end
		else
			local station, stationGroup
			if settings.cashCluster ~= false then
				station, stationGroup = findCashStation(pickup, pickups, used, tpHeight)
			end
			if station then
				targetCFrame = CFrame.new(station)
				group = stationGroup
			else
				targetCFrame = CFrame.new(pickup.part.Position + Vector3.new(0, tpHeight, 0))
				group = { pickup }
			end
			needsPivot = true
		end

		-- Every station uses the SetTeam respawn race when it is available.
		-- The respawned character lands directly on the chosen station, so no
		-- extra pivot is needed; refresh the character references afterwards.
		local respawned = tryRespawnTeleport(
			core,
			state,
			targetCFrame,
			"Mini heist respawn..."
		)
		character = core.shared.getCharacter()
		root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			break
		end
		if respawned then
			targetCFrame = CFrame.new(targetCFrame.Position)
			needsPivot = false
		end

		if needsPivot then
			character:PivotTo(targetCFrame)
		end
		core:enforcePosition(
			targetCFrame,
			preFireDelay + confirmTimeout + 0.5
		)
		if needsPivot or respawned then
			task.wait(preFireDelay)
		end

		for _, member in ipairs(group) do
			used[member.model] = true
		end

		local groupExpected = 0
		for _, member in ipairs(group) do
			groupExpected += member.reward
		end

		-- Fire the whole group, then poll the "Nope" markers together. The
		-- Events are independent, so none has to wait for another. A member
		-- that is still open after the timeout is re-fired from the same
		-- pinned station.
		local pending = {}
		for _, member in ipairs(group) do
			if not isTaken(member.model)
				and member.part.Parent == member.model
				and member.event.Parent then
				pending[#pending + 1] = member
			end
		end

		for attempt = 1, fireAttempts do
			if #pending == 0 then
				break
			end
			if attempt > 1 then
				task.wait(preFireDelay)
			end
			core:enforcePosition(
				targetCFrame,
				preFireDelay + confirmTimeout + 0.5
			)
			for _, member in ipairs(pending) do
				member.event:FireServer(member.part)
			end

			local deadline = os.clock() + confirmTimeout
			repeat
				local allTaken = true
				for _, member in ipairs(pending) do
					if not isTaken(member.model) then
						allTaken = false
						break
					end
				end
				if allTaken then
					break
				end
				task.wait(pollInterval)
			until os.clock() >= deadline

			local stillPending = {}
			for _, member in ipairs(pending) do
				if not isTaken(member.model)
					and member.part.Parent == member.model
					and member.event.Parent then
					stillPending[#stillPending + 1] = member
				end
			end
			pending = stillPending
		end

		-- A station in the middle of a house can cover every pickup on paper
		-- but still only claim the one the server considers reachable. Retry
		-- each straggler from directly above its own part.
		if #group > 1 and #pending > 0 then
			local retryAttempts = math.max(1, math.floor(settings.cashRetryAttempts or 1))
			for _, member in ipairs(pending) do
				if core:isDead() then
					break
				end
				if isTaken(member.model)
					or member.part.Parent ~= member.model
					or not member.event.Parent then
					continue
				end

				local memberTarget = CFrame.new(
					member.part.Position + Vector3.new(0, tpHeight, 0)
				)
				character:PivotTo(memberTarget)
				core:enforcePosition(
					memberTarget,
					preFireDelay + confirmTimeout + 0.5
				)
				task.wait(preFireDelay)

				for attempt = 1, retryAttempts do
					if isTaken(member.model) or not member.event.Parent then
						break
					end
					core:enforcePosition(memberTarget, confirmTimeout + 0.5)
					member.event:FireServer(member.part)
					if waitForPickupTaken(member, confirmTimeout, pollInterval) then
						break
					end
					if attempt < retryAttempts then
						character:PivotTo(memberTarget)
						core:enforcePosition(
							memberTarget,
							preFireDelay + confirmTimeout + 0.5
						)
						task.wait(preFireDelay)
					end
				end
			end
		end

		local groupTaken = 0
		for _, member in ipairs(group) do
			if isTaken(member.model) then
				collected += 1
				expected += member.reward
				groupTaken += 1
			end
		end

		if debug then
			print(string.format(
				"[mini] cash %d/%d $%d at %.0f,%.0f,%.0f took %.2fs",
				groupTaken,
				#group,
				groupExpected,
				targetCFrame.Position.X,
				targetCFrame.Position.Y,
				targetCFrame.Position.Z,
				os.clock() - groupStartedAt
			))
		end
	end

	core:stopNoclip(noclipConnection)
	core:setStep("Mini heists done (" .. collected .. " collected)")

	if debug then
		print(string.format(
			"[mini] cash sweep done: %d/%d pickups in %.1fs",
			collected,
			initialCount,
			os.clock() - sweepStartedAt
		))
	end

	if stats and collected > 0 then
		-- The HUD can lag behind the server by a moment; prefer the real cash
		-- delta and fall back to the pickups' advertised rewards. Run it in
		-- the background so the 1s settle does not delay the prompt sweep.
		local collectedCount = collected
		local expectedReward = expected
		local cashAtStart = cashBefore
		task.spawn(function()
			task.wait(1)
			stats:updateCash()
			local earned = 0
			local cashAfter = stats:getCash()
			if cashAtStart and cashAfter and cashAfter > cashAtStart then
				earned = cashAfter - cashAtStart
			else
				earned = expectedReward
			end
			stats:recordEvent(string.format(
				"Mini heists: %d pickup%s (+%s)",
				collectedCount,
				collectedCount == 1 and "" or "s",
				"$" .. core.shared.formatNumber(earned)
			))
		end)
	end

	if aborted then
		return false, collected
	end
	return not core:isDead(), collected
end

-- Custom-prompt sweep. Every object follows the same sequence as the legit
-- client: teleport directly above it, fire PromptHold with the part, hold,
-- then fire the object's Event. The server guard clears the pending hold on
-- every Event, so a retry starts with a fresh PromptHold. One hold pays
-- exactly one object, so each object gets its own teleport and hold.
local function runPromptSweep(core, settings, state)
	if promptSweepDone then
		return true, 0
	end
	if settings.promptEnabled == false then
		return true, 0
	end
	if core:hasOtherPlayers() then
		return true, 0
	end

	local player = core.shared.getPlayer()
	if not isCriminal(player) then
		-- A respawn promotes the character back to Criminals. Only start the
		-- sweep when that path is still available.
		local canRespawn = core.settings.movement.respawnTeleport ~= false
			and state
			and not state.respawnDisabled
		if not canRespawn then
			return true, 0
		end
	end

	local promptHold = core.services.replicatedStorage:FindFirstChild("PromptHold")
	if not promptHold or not promptHold:IsA("RemoteEvent") then
		return true, 0
	end

	local objects = findPromptObjects(core)
	if #objects == 0 then
		return true, 0
	end

	local stats = core.stats
	local cashBefore
	if stats then
		stats:updateCash()
		cashBefore = stats:getCash()
	end

	local debug = settings.debug == true
	local sweepStartedAt = os.clock()
	local initialCount = #objects

	local preFireDelay = settings.preFireDelay or core:getBaseWait()
	local holdTime = math.clamp(settings.promptHold or PROMPT_HOLD, PROMPT_HOLD, 10)
	local confirmTimeout = math.max(settings.confirmTimeout or 0.35, core:getBaseWait())
	local pollInterval = settings.pollInterval or 0.02
	local tpHeight = math.min(settings.tpHeight or 3, PROMPT_RANGE - 1)
	local attempts = settings.promptAttempts or 2

	local noclipConnection = core:startNoclip(nil)
	local used = {}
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
		local object = bestPromptObject(currentRoot, objects, used)
		if not object then
			completed = true
			break
		end
		used[object.part] = true

		local character = core.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			break
		end

		-- The guard only ever holds one prompt, so there is nothing to gain
		-- from standing between two objects. Teleport straight above this
		-- one, wait for the position to replicate, then hold.
		local objectStartedAt = os.clock()
		local objectName = object.model.Name
		local objectReward = object.reward
		local objectPosition = object.part.Position
		local targetCFrame = CFrame.new(objectPosition + Vector3.new(0, tpHeight, 0))

		-- Every object uses the SetTeam respawn race when it is available.
		-- The respawn also promotes the character back to Criminals, which
		-- the prompt guard requires.
		local respawned = tryRespawnTeleport(
			core,
			state,
			targetCFrame,
			"Mini heist respawn..."
		)
		character = core.shared.getCharacter()
		root = character and character:FindFirstChild("HumanoidRootPart")
		player = core.shared.getPlayer()
		if not character or not root then
			break
		end
		if respawned then
			targetCFrame = CFrame.new(targetCFrame.Position)
		elseif not isCriminal(player) then
			-- A partially completed respawn can leave the player on
			-- Prisoners; the prompt guard only accepts Criminals.
			if not core:waitForCriminal(2) then
				break
			end
		end

		if not respawned then
			character:PivotTo(targetCFrame)
		end
		core:enforcePosition(
			targetCFrame,
			preFireDelay + holdTime + confirmTimeout + 0.5
		)
		task.wait(preFireDelay)

		local taken = false
		local attemptsUsed = 0
		-- A lock recovery would teleport the character away and cancel the
		-- proximity hold, so mark the hold as busy for its whole duration.
		core.state.holdingPrompt = true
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

			-- Let an in-flight lock recovery finish before the hold starts;
			-- it would otherwise move the character mid-hold.
			local waitUntil = os.clock() + 2
			while core.state.recovering and os.clock() < waitUntil and not core.stopped do
				task.wait(0.05)
			end

			attemptsUsed += 1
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
				character:PivotTo(targetCFrame)
				core:enforcePosition(
					targetCFrame,
					preFireDelay + holdTime + confirmTimeout + 0.5
				)
				task.wait(preFireDelay)
			end
		end
		core.state.holdingPrompt = false

		if taken then
			collected += 1
			expected += object.reward
		end

		if debug then
			print(string.format(
				"[mini] prompt %s $%d at %.0f,%.0f,%.0f took %.2fs attempts=%d taken=%s",
				objectName,
				objectReward,
				objectPosition.X,
				objectPosition.Y,
				objectPosition.Z,
				os.clock() - objectStartedAt,
				attemptsUsed,
				tostring(taken)
			))
		end
	end

	core:stopNoclip(noclipConnection)
	core:setStep("Prompt mini heists done (" .. collected .. " collected)")

	if debug then
		print(string.format(
			"[mini] prompt sweep done: %d/%d objects in %.1fs",
			collected,
			initialCount,
			os.clock() - sweepStartedAt
		))
	end

	if stats and collected > 0 then
		-- Match the cash sweep: prefer the real balance delta so VIP or other
		-- payout multipliers are included, then fall back to the listed value.
		-- Run it in the background so the 1s settle does not delay Jewelry.
		local collectedCount = collected
		local expectedReward = expected
		local cashAtStart = cashBefore
		task.spawn(function()
			task.wait(1)
			stats:updateCash()
			local earned = 0
			local cashAfter = stats:getCash()
			if cashAtStart and cashAfter and cashAfter > cashAtStart then
				earned = cashAfter - cashAtStart
			else
				earned = expectedReward
			end
			stats:recordEvent(string.format(
				"Prompt mini heists: %d object%s (+%s)",
				collectedCount,
				collectedCount == 1 and "" or "s",
				"$" .. core.shared.formatNumber(earned)
			))
		end)
	end

	if aborted then
		return false, collected
	end

	-- A clean pass is not repeated: the cycle rejoins after Bank. A pass that
	-- was interrupted by another player is left open so a later MiniHeists
	-- call can finish the remaining objects.
	if not core.stopped and completed and not core:hasOtherPlayers() then
		promptSweepDone = true
	end
	return not core:isDead(), collected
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
	local canRespawn = core.settings.movement.respawnTeleport ~= false
	local promptReady = #promptObjects > 0
		and (isCriminal(core.shared.getPlayer()) or canRespawn)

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

	-- Mini heists do not turn their pickups in, so every teleport can use the
	-- SetTeam respawn race. The state only tracks failures and the optional
	-- one-shot mode.
	local sweepState = {
		respawnFailures = 0,
		respawnDisabled = core.settings.movement.respawnTeleport == false,
	}
	local collected = 0

	if #pickups > 0 then
		local ok, cashCollected = runCashSweep(core, settings, sweepState)
		collected += cashCollected or 0
		if not ok then
			return false
		end
	end

	local promptOk, promptCollected = runPromptSweep(core, settings, sweepState)
	collected += promptCollected or 0
	if not promptOk then
		return false
	end

	-- Mini heist pickups are not turned in. Their bag value is left for the
	-- next heist's pre-respawn bank; only queued main-heist loot has to be
	-- banked here (and a non-zero queue blocks mini respawns anyway).
	if core:getPendingTotal() > 0 and not core.stopped and not core:isDead()
		and not core:hasOtherPlayers() then
		if not core:flushCollect("Banking queued loot...") then
			return false
		end
	end

	return not core:isDead()
end

return MiniHeists
