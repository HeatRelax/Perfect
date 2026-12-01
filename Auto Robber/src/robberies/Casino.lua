local Casino = {
	name = "Casino",
	destination = Vector3.new(1655, 26, 524),
	targetCash = "$8000",
	baseTarget = "$4000",
	lockName = "Casino",
	lockWhenMissing = true,
}

local function collectLeverEvents(core)
	local events = {}
	local seen = {}

	local function add(event)
		if event and event:IsA("RemoteEvent") and not seen[event] then
			seen[event] = true
			table.insert(events, event)
		end
	end

	local objectSelection = core.services.workspace:FindFirstChild("ObjectSelection")
	if objectSelection then
		for _, child in ipairs(objectSelection:GetChildren()) do
			if child.Name == "Lever" then
				local lever2 = child:FindFirstChild("Lever")
				local lever3 = lever2 and lever2:FindFirstChild("Lever")
				local event = lever3 and lever3:FindFirstChild("Event")
				add(event)

				for _, descendant in ipairs(child:GetDescendants()) do
					if descendant.Name == "Event" and descendant:IsA("RemoteEvent") then
						add(descendant)
					end
				end
			end
		end
	end

	if #events == 0 then
		for _, descendant in ipairs(core.services.workspace:GetDescendants()) do
			if descendant.Name == "Event" and descendant:IsA("RemoteEvent") and descendant.Parent and descendant.Parent.Name == "Lever" then
				add(descendant)
			end
		end
	end

	return events
end

local function fireLevers(events, times)
	for _, event in ipairs(events) do
		if event and event.Parent then
			for _ = 1, times do
				pcall(function()
					event:FireServer()
				end)
			end
		end
	end
end

local function farm(core, isLocked)
	if not core:guardLock(isLocked) then
		return false
	end

	local target = core:getHeistTarget(Casino)
	core:setStep("Robbing Casino (" .. target .. ", base " .. Casino.baseTarget .. ")")
	core.state.midHeist = true

	-- Once the levers open the vault the game fills the bag by itself while
	-- the player stays on the payout spot.
	local root = core:getRoot()
	if root then
		core:holdPosition(root.CFrame)
	end

	local events = collectLeverEvents(core)
	local deadline = os.clock() + 3
	while #events < 4 and os.clock() < deadline do
		if not core:guard(isLocked) then
			core.state.midHeist = false
			return false
		end
		task.wait(0.1)
		events = collectLeverEvents(core)
	end

	local movement = core.settings.movement
	local farmLimit = core:getFarmTimeLimit("Casino")

	fireLevers(events, movement.firesPerLever)

	local start = os.clock()
	local nextFire = os.clock() + core.settings.timing.leverRefire
	local appearTimeout = core.settings.timing.bagAppearTimeout
	local noclipConnection = core:startNoclip(isLocked)
	local leversOpen = false

	while not core:hasCash(target) do
		if isLocked() or core:isDead() then
			core.state.midHeist = false
			core:stopNoclip(noclipConnection)
			core:rejoin()
			return false
		end

		if core:hasOtherPlayers() then
			if not core:waitForSolo(isLocked, "Robbing Casino (" .. target .. ")") then
				core.state.midHeist = false
				core:stopNoclip(noclipConnection)
				return false
			end
		end

		-- The bag moving proves the vault is open; from then on the game
		-- fills it automatically and the levers no longer need firing.
		if not leversOpen and core:getHeistEarned() > 0 then
			leversOpen = true
		end

		-- If nothing has filled the bag within the timeout, the round is
		-- still on the server's loot cooldown.
		if appearTimeout and core:heistStalled(appearTimeout) then
			warn("No cash progress at Casino - skipping")
			if core.stats then
				core.stats:recordEvent("No loot at Casino (cooldown, skipped)")
			end
			break
		end

		if not leversOpen and os.clock() >= nextFire then
			events = collectLeverEvents(core)
			fireLevers(events, movement.firesPerLever)
			nextFire = os.clock() + core.settings.timing.leverRefire
		end

		if farmLimit and (os.clock() - start) >= farmLimit then
			warn(string.format(
				"Reached Casino farm limit (%ss) - collecting partial bag",
				tostring(farmLimit)
			))
			if core.stats then
				core.stats:recordEvent(string.format(
					"Casino farm limit reached (%ss, skipped)",
					tostring(farmLimit)
				))
			end
			break
		end

		task.wait(0.02)
	end

	core.state.midHeist = false
	core:stopNoclip(noclipConnection)
	return not core:isDead() and not isLocked()
end

function Casino.run(core)
	local isLocked = core:lockChecker(Casino.lockName, Casino.lockWhenMissing)

	if not core:travel(Casino.destination, isLocked, "Teleporting to Casino...") then
		return false
	end

	if not farm(core, isLocked) then
		return false
	end

	return core:collect("Collecting Casino cash...")
end

return Casino
