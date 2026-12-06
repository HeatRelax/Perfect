local Jewelry = {
	name = "Jewelry",
	destination = Vector3.new(-77, 87, 813),
	targetCash = "$10000",
	baseTarget = "$5000",
	lockName = "Jewel",
	lockWhenMissing = false,
}

-- The request is the three predefined stations only, in this order:
-- (-83, 31, 823), the same station again, then (-134, 26, 827). The server
-- accepts a hit only for a box near the player, so the farm glides between
-- these spots and fires every live box from each one.
local STATIONS = {
	Vector3.new(-83, 31, 823),
	Vector3.new(-83, 31, 823),
	Vector3.new(-134, 26, 827),
}

-- The friend's vent-entry CFrame, kept as a fallback for rounds where the vent
-- trigger/prompt is missing. The primary entry still uses the vent event.
local ENTRY_CFRAME = CFrame.new(
	-81.6908951, 82.7215195, 804.913574,
	-0.374641657, -0.927169681, 2.01761723e-05,
	-2.01761723e-05, 2.99215317e-05, 1,
	-0.927169681, 0.374641687, -2.99215317e-05
)

local function isBox(instance, folder)
	if not instance or instance == folder or instance.Name == "JewelryManager" then
		return false
	end
	return instance:IsA("BasePart") or instance:IsA("Model")
end

local function getBoxHp(box)
	local hp = box and box:FindFirstChild("HP")
	if hp and hp:IsA("IntValue") then
		return hp.Value
	end
	return 1
end

-- The friend's script scans descendants for "JewelBox", which also catches
-- boxes nested inside a model. Keep the direct-child scan as a fallback for
-- rounds where the store renames or reparents the boxes.
local function collectBoxes(core, folder)
	local boxes = {}
	local seen = {}
	local foundNamed = false

	for _, box in ipairs(folder:GetDescendants()) do
		if box.Name == "JewelBox" then
			foundNamed = true
			if not seen[box] then
				seen[box] = true
				if core:getInstancePosition(box) and getBoxHp(box) > 0 then
					table.insert(boxes, box)
				end
			end
		end
	end

	if not foundNamed then
		for _, child in ipairs(folder:GetChildren()) do
			if isBox(child, folder) and core:getInstancePosition(child) and getBoxHp(child) > 0 then
				table.insert(boxes, child)
			end
		end
	end

	return boxes
end

-- JewelryManager may live inside JewelryBoxes or directly under JewelryStore.
local function findRemote(store, folder)
	local manager = folder and folder:FindFirstChild("JewelryManager")
	if not manager and store then
		manager = store:FindFirstChild("JewelryManager")
	end
	local remote = manager and manager:FindFirstChild("Event")
	if remote and remote:IsA("RemoteEvent") then
		return remote
	end
	return nil
end

local function fireBoxes(remote, boxes)
	local fired = 0
	for _, box in ipairs(boxes) do
		if box.Parent and getBoxHp(box) > 0 then
			local ok = pcall(function()
				remote:FireServer(box)
			end)
			if ok then
				fired += 1
			end
		end
	end
	return fired
end

-- One station: glide to it at 30 studs/s with a sine in/out ease and a shallow
-- arc, let the position replicate, then fire every live box `jewelryPasses`
-- times. The position lock stays active through the settle and the volleys so
-- server position correction cannot drag the character away.
--
-- options.placementOnly marks the very first approach to the boxes. That pass
-- uses the SetTeam("Prisoners") respawn race and fires nothing: the normal
-- tween gets pulled back to the store front by server correction, while the
-- respawn frame-spam sticks. The duplicate first station fires normally on
-- the next visit, so no box is skipped.
local function sweepStation(core, isLocked, remote, folder, station, label, options)
	local movement = core.settings.movement
	local waitTime = math.max(core:getBaseWait(), movement.jewelryStationWait or 0.2)
	local passes = math.max(1, math.floor(movement.jewelryPasses or 3))
	local interval = math.max(0, movement.jewelryVolleyInterval or 0.1)
	local target = CFrame.new(station)
	local placementOnly = type(options) == "table" and options.placementOnly == true
	local doneCheck = type(options) == "table" and options.doneCheck or nil

	if placementOnly and core:respawnTeleport(station, label, isLocked, {
		landingHold = movement.respawnLandingHold or 0.8,
	}) then
		core:enforcePosition(target, waitTime + 0.2)
		if core.stats then
			core.stats:recordEvent("Jewelry: first station respawn placement (no fire)")
		end
		return true
	end

	-- A failed travel landing can leave the character at the spawn. Tweening
	-- across the map at 30 studs/s takes minutes and the server corrects it,
	-- so snap to the first station instead and let the position lock hold it.
	local root = core:getRoot()
	local startPosition = root and root.Position
	local far = startPosition
		and (station - startPosition).Magnitude > (movement.jewelryFarPivotDistance or 120)
	if far then
		core:releasePosition()
		if not core:pivot(target, isLocked, label) then
			return false
		end
	else
		-- Release the previous station's lock before the glide; it would
		-- otherwise fight the tween on RunService.Stepped.
		core:releasePosition()
		if not core:tweenTo(station, movement.jewelryTweenSpeed or 30, isLocked, {
			style = movement.jewelryTweenStyle or "Sine",
			direction = movement.jewelryTweenDirection or "InOut",
			arcScale = movement.jewelryTweenArcScale or 0.08,
			arcMax = movement.jewelryTweenArcMax or 6,
			noclip = true,
		}) then
			return false
		end
	end
	core:enforcePosition(target, waitTime + passes * interval + 0.2)

	if not core:waitGuarded(waitTime, isLocked) then
		return false
	end

	-- The placement pass is done once the character is standing on the
	-- station; box firing starts on the next visit. A failed respawn can still
	-- have switched the team before its landing check, so give the server the
	-- normal promotion window before the next visit starts firing.
	if placementOnly then
		core:waitForCriminal()
		return true
	end

	for pass = 1, passes do
		if not core:guard(isLocked) then
			return false
		end

		local boxes = collectBoxes(core, folder)
		if #boxes > 0 then
			core:enforcePosition(target, interval + 0.2)
			fireBoxes(remote, boxes)
		end

		-- Leave the moment the bag reaches its target: do not finish the
		-- remaining volleys or glide to the next station.
		if doneCheck and doneCheck() then
			return true
		end

		if pass < passes then
			task.wait(interval)
		end
	end

	return true
end

-- Fallback when the station route stops adding loot: visit every live box and
-- fire it from a few studs below, where the server's hit range still reaches.
local function deepSweep(core, isLocked, remote, folder, label)
	local movement = core.settings.movement
	local target = core:getHeistTarget(Jewelry)
	local waitTime = math.max(core:getBaseWait(), movement.jewelryStationWait or 0.2)
	local yOffset = movement.boxYOffset or -6
	local passes = math.max(1, math.floor(movement.jewelryPasses or 3))
	local interval = math.max(0, movement.jewelryVolleyInterval or 0.1)
	local boxes = collectBoxes(core, folder)

	if #boxes == 0 then
		return true
	end

	-- The sweep teleports below the store floor, so noclip is only needed
	-- here. The normal station route stands on the floor and keeps collision.
	local noclipConnection = core:startNoclip(isLocked)
	local function finish(result)
		core:releasePosition()
		core:stopNoclip(noclipConnection)
		return result
	end

	core:setStep(label .. " (deep sweep)")

	for _, box in ipairs(boxes) do
		if not core:guard(isLocked) then
			return finish(false)
		end

		local position = core:getInstancePosition(box)
		if position then
			local target = CFrame.new(position + Vector3.new(0, yOffset, 0))
			if not core:pivot(target, isLocked) then
				return finish(false)
			end
			core:enforcePosition(target, waitTime + passes * interval + 0.2)

			if not core:waitGuarded(waitTime, isLocked) then
				return finish(false)
			end

			for pass = 1, passes do
				if not core:guard(isLocked) then
					return finish(false)
				end
				core:enforcePosition(target, interval + 0.2)
				fireBoxes(remote, { box })
				if pass < passes then
					task.wait(interval)
				end
			end
		end

		if core:hasCash(target) then
			core:setStep(label)
			return finish(true)
		end
	end

	core:setStep(label)
	return finish(true)
end

-- Open the store by firing the vent's touch interest and prompt from wherever
-- the character is. No position writes: teleporting onto the trigger and back
-- gave the anti-cheat two extra position changes to correct.
local function fireVent(core)
	local workspace = core.services.workspace
	local store = workspace:FindFirstChild("JewelryStore")
	local vent = store and store:FindFirstChild("JewelryVent")
	local trigger = vent and vent:FindFirstChild("Trigger")
	local prompt = core:findPrompt(trigger) or core:findPrompt(vent) or core:findPrompt(store)
	local root = core:getRoot()
	local fired = false

	if trigger and trigger:IsA("BasePart") and root then
		local touchInterest = trigger:FindFirstChildOfClass("TouchTransmitter") or trigger:FindFirstChild("TouchInterest")
		if typeof(firetouchinterest) == "function" then
			pcall(firetouchinterest, root, trigger, 0)
			task.wait(0.04)
			pcall(firetouchinterest, root, trigger, 1)
			fired = true
		elseif touchInterest then
			-- Without firetouchinterest the touch cannot be fired remotely.
			fired = false
		end
	end

	if prompt then
		prompt.HoldDuration = 0
		prompt:InputHoldBegin()
		task.wait(0.05)
		prompt:InputHoldEnd()
		if typeof(fireproximityprompt) == "function" then
			pcall(fireproximityprompt, prompt)
			fired = true
		end
	end

	return fired
end

local function findVentSound(core)
	local store = core.services.workspace:FindFirstChild("JewelryStore")
	local jewelryVent = store and store:FindFirstChild("JewelryVent")
	local vent = jewelryVent and jewelryVent:FindFirstChild("Vent")
	local sound = vent and vent:FindFirstChild("Break")
	if sound and sound:IsA("Sound") then
		return sound
	end
	return nil
end

-- Connect before the trigger fires so the server's Play call cannot be
-- missed. The farm starts the instant the vent break sound begins.
local function watchVentSound(sound)
	if not sound then
		return nil, function() end
	end

	local started = false
	local connections = {}

	local function markStarted()
		started = true
	end

	table.insert(connections, sound.Played:Connect(markStarted))
	table.insert(connections, sound:GetPropertyChangedSignal("Playing"):Connect(function()
		if sound.Playing then
			markStarted()
		end
	end))

	local function cleanup()
		for _, connection in ipairs(connections) do
			connection:Disconnect()
		end
	end

	return function()
		return started
	end, cleanup
end

-- The vent break sound is the server's own "vent opened" signal, so start
-- the farm on the frame it plays. Horizontal movement stays as a fallback
-- for rounds where the sound is missing, and the timeout is only a safety
-- cap rather than a fixed wait.
local function waitForVentStart(core, isLocked, fromPosition, soundStarted, timeout)
	core:setStep("Waiting at Jewelry vent...")

	local deadline = os.clock() + (timeout or 1.5)
	while os.clock() < deadline do
		if not core:guard(isLocked) then
			return false
		end

		if soundStarted and soundStarted() then
			return true
		end

		local root = core:getRoot()
		if root and fromPosition then
			-- Compare horizontal movement only: the vent teleport can change
			-- Y without moving the character through the store.
			local dx = root.Position.X - fromPosition.X
			local dz = root.Position.Z - fromPosition.Z
			if dx * dx + dz * dz > 25 then
				return true
			end
		end

		task.wait(0.02)
	end
	return true
end

local function farm(core, isLocked, options)
	if not core:guardLock(isLocked) then
		core.state.midHeist = false
		return false
	end

	local placed = type(options) == "table" and options.placed == true

	local target = core:getHeistTarget(Jewelry)
	local label = "Robbing Jewelry (" .. target .. ", base " .. Jewelry.baseTarget .. ")"
	core:setStep(label)

	-- Jewelry boxes restock, so a bag that is not full yet can keep filling.
	-- Never collect early: wait for the full target even when every box is
	-- currently broken.
	if core.state.cashWatch then
		core.state.cashWatch.requireMax = true
	end

	local workspace = core.services.workspace
	local store = workspace:FindFirstChild("JewelryStore")
	local folder = store and store:FindFirstChild("JewelryBoxes")
	local remote = findRemote(store, folder)

	if not folder or not remote then
		warn("JewelryBoxes or JewelryManager.Event not found")
		core.state.midHeist = false
		return false
	end

	local movement = core.settings.movement
	local timing = core.settings.timing
	local farmLimit = core:getFarmTimeLimit(
		"Jewelry",
		timing.jewelryMaxFarmSeconds or timing.maxFarmSeconds
	)
	local deepSweepEnabled = movement.jewelryDeepSweep ~= false
	local deepSweepAfter = math.max(1, math.floor(movement.jewelryDeepSweepAfter or 2))
	local debug = getgenv().MadCityAutoRobberDebugJewelry
	local start = os.clock()
	core.state.midHeist = true

	-- The stations stand on the store floor, so the farm keeps normal
	-- collision. Noclip is enabled only for the deep-sweep fallback below.
	local function finish(result)
		core:releasePosition()
		core.state.midHeist = false
		return result
	end

	local lastEarned = core:getHeistEarned()
	local stalledCycles = 0
	local deepSweepNotified = false
	local restockNotified = false
	local cycle = 0

	while not core:hasCash(target) do
		if core.stopped then
			return finish(false)
		end

		if isLocked() or core:isDead() then
			finish(false)
			core:rejoin()
			return false
		end

		if core:hasOtherPlayers() then
			if not core:waitForSolo(isLocked, label) then
				return finish(false)
			end
			core:setStep(label)
		end

		local elapsed = os.clock() - start
		if farmLimit and elapsed >= farmLimit then
			-- The bag may have filled on the last sweep; do not warn about a
			-- round that is actually complete.
			if core:hasCash(target) then
				break
			end
			warn(string.format(
				"Reached Jewelry farm limit (%ss) before hitting %s - collecting partial bag",
				tostring(farmLimit),
				target
			))
			if core.stats then
				core.stats:recordEvent(string.format(
					"Jewelry farm limit reached (%ss, skipped)",
					tostring(farmLimit)
				))
			end
			break
		end

		local boxes = collectBoxes(core, folder)
		if #boxes == 0 then
			-- Every box is broken. The store restocks them quickly, so keep
			-- the farm alive and rescan instead of collecting a partial bag.
			if not restockNotified then
				restockNotified = true
				if core.stats then
					core.stats:recordEvent("Jewelry: boxes empty, waiting for restock")
				end
			end
			if debug then
				print("[JEWDBG] waiting for restock at", string.format("%.1f", elapsed))
			end
			task.wait(0.1)
			continue
		end

		if restockNotified then
			restockNotified = false
			if core.stats then
				core.stats:recordEvent("Jewelry: boxes restocked, resuming")
			end
		end

		cycle += 1
		for index, station in ipairs(STATIONS) do
			-- When the entry already placed the character on the first station
			-- there is nothing to set up: the first visit fires normally.
			-- Otherwise the very first approach is a respawn placement with no
			-- box events. STATIONS repeats the first point, so that second
			-- visit immediately runs the normal firing pass from the same spot.
			local stationOptions = {
				placementOnly = (not placed and cycle == 1 and index == 1),
				doneCheck = function()
					return core:hasCash(target)
				end,
			}
			if not sweepStation(core, isLocked, remote, folder, station, label, stationOptions) then
				return finish(false)
			end

			-- The first placement is setup, not farm time: it can spend several
			-- seconds in the SetTeam respawn and Criminal promotion. Start the
			-- farm-limit budget after it so the boxes still get the full window.
			if stationOptions.placementOnly then
				start = os.clock()
			end

			if debug then
				print(
					"[JEWDBG] station", index, "cycle", cycle,
					"earned", core:getHeistEarned(),
					"at", string.format("%.1f", elapsed)
				)
			end

			if core:hasCash(target) then
				return finish(not core:isDead() and not isLocked())
			end
		end

		local earned = core:getHeistEarned()
		if earned > lastEarned then
			lastEarned = earned
			stalledCycles = 0
			deepSweepNotified = false
		else
			stalledCycles += 1
		end

		if deepSweepEnabled and stalledCycles >= deepSweepAfter then
			stalledCycles = 0
			if not deepSweepNotified then
				deepSweepNotified = true
				if core.stats then
					core.stats:recordEvent("Jewelry: stations stalled, deep sweep")
				end
			end
			if not deepSweep(core, isLocked, remote, folder, label) then
				return finish(false)
			end
			lastEarned = core:getHeistEarned()
			if core:hasCash(target) then
				return finish(not core:isDead() and not isLocked())
			end
		end
	end

	return finish(not core:isDead() and not isLocked())
end

function Jewelry.run(core)
	local isLocked = core:lockChecker(Jewelry.lockName, Jewelry.lockWhenMissing)
	local timing = core.settings.timing

	-- Go straight to the first box station. The vent is opened by firing its
	-- touch interest from here instead of teleporting onto it and back, so the
	-- anti-cheat only sees one position change for the whole entry.
	if not core:travel(STATIONS[1], isLocked, "Teleporting to Jewelry...") then
		return false
	end

	-- Watch the vent break sound before the trigger fires so a fast Play call
	-- is not missed. Its first frame is the signal to start farming.
	local ventSound = findVentSound(core)
	local soundStarted, stopSoundWatch = watchVentSound(ventSound)

	core:setNoclip(true)
	local fired = fireVent(core)
	core:setNoclip(false)

	if not fired then
		-- No remote touch available. Use the friend's direct entry CFrame and
		-- give the server a second to register the new position.
		core:setStep("Entering Jewelry...")
		if core:pivot(ENTRY_CFRAME, isLocked) then
			core:enforcePosition(ENTRY_CFRAME, 1.2)
			core:waitGuarded(1, isLocked)
		end
	end

	-- Wait for the vent-open signal (or the timeout). There is no position to
	-- compare against: the character is not standing on the trigger.
	waitForVentStart(core, isLocked, nil, soundStarted, timing.ventWait)
	stopSoundWatch()

	-- The vent may have moved the character inside the store. Re-assert the
	-- station briefly so the farm starts from the right spot.
	core:enforcePosition(CFrame.new(STATIONS[1]), 1)

	if not farm(core, isLocked, { placed = true }) then
		return false
	end

	return core:collect("Collecting Jewelry cash...")
end

return Jewelry
