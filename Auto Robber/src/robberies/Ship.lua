--[[
	Ship heist: CargoBoat only pays while the ship is docked at its exact
	position. The ship moves on its route, so check the body CFrame and the
	Robbable flag before committing to the heist.

	Expected docked CFrame (position and 180-degree yaw):
		2501.69653, 30.1412277, 278.305176,
		-1, 0, 0, 0, 1, 0, 0, 0, -1

	The position gets a 0.1-stud grace on each axis so tiny physics movement
	still counts as docked. The orientation must stay within 0.01 of the
	expected axes.

	ReplicatedStorage.HeistStatus.CargoShip.Locked is an extra gate after the
	dock check, because that flag can briefly report the wrong state.
]]

local Ship = {
	name = "Ship",
	destination = Vector3.new(2504, 71, 380),
	targetCash = "$4000",
}

local SHIP_POSITION = Vector3.new(2501.69653, 30.1412277, 278.305176)
local SHIP_RIGHT = Vector3.new(-1, 0, 0)
local SHIP_UP = Vector3.new(0, 1, 0)
local SHIP_LOOK = Vector3.new(0, 0, 1)
local POSITION_TOLERANCE = 0.1
local ROTATION_TOLERANCE = 0.01

-- Departure detection is deliberately looser than the dock check. The boat
-- can jitter a little while docked, so only a sustained move beyond this
-- distance (or rotation) counts as leaving.
local DEPARTURE_DISTANCE = 0.75
local DEPARTURE_ROTATION = 0.05
local DEPARTURE_CONFIRM = 0.2

local function getShipCFrame(shipBody)
	if shipBody:IsA("BasePart") then
		return shipBody.CFrame
	elseif shipBody:IsA("Model") then
		return shipBody:GetPivot()
	end
	return nil
end

local function isNearDock(position)
	return math.abs(position.X - SHIP_POSITION.X) <= POSITION_TOLERANCE
		and math.abs(position.Y - SHIP_POSITION.Y) <= POSITION_TOLERANCE
		and math.abs(position.Z - SHIP_POSITION.Z) <= POSITION_TOLERANCE
end

local function hasDockedOrientation(cframe)
	return (cframe.RightVector - SHIP_RIGHT).Magnitude <= ROTATION_TOLERANCE
		and (cframe.UpVector - SHIP_UP).Magnitude <= ROTATION_TOLERANCE
		and (cframe.LookVector - SHIP_LOOK).Magnitude <= ROTATION_TOLERANCE
end

-- Largest per-axis move from the dock and the largest orientation drift.
local function getDockOffset(cframe)
	local position = cframe.Position
	local distance = math.max(
		math.abs(position.X - SHIP_POSITION.X),
		math.abs(position.Y - SHIP_POSITION.Y),
		math.abs(position.Z - SHIP_POSITION.Z)
	)
	local rotation = math.max(
		(cframe.RightVector - SHIP_RIGHT).Magnitude,
		(cframe.UpVector - SHIP_UP).Magnitude,
		(cframe.LookVector - SHIP_LOOK).Magnitude
	)
	return distance, rotation
end

local function isCargoShipLocked(core)
	local heistStatus = core.services.replicatedStorage:FindFirstChild("HeistStatus")
	local cargoShip = heistStatus and heistStatus:FindFirstChild("CargoShip")
	local locked = cargoShip and cargoShip:FindFirstChild("Locked")
	return locked ~= nil and locked:IsA("BoolValue") and locked.Value == true
end

-- Watch the ship every frame while the heist is running. The caller only
-- starts this after isAvailable confirms the dock, so any sustained move away
-- from the expected CFrame means the boat is leaving. The farm can then stop
-- immediately instead of waiting for the generic no-loot timeout. Returns a
-- handle with hasDeparted/getReason/stop.
function Ship.watchDeparture(core)
	local workspace = core.services.workspace
	local runService = core.services.runService
	local cargoBoat = workspace:FindFirstChild("CargoBoat")
	local shipBody = cargoBoat and cargoBoat:FindFirstChild("ShipBody")
	local departed = false
	local reason = nil
	local awaySince = nil
	local connection

	local function refreshBody()
		if shipBody and shipBody.Parent then
			return shipBody
		end
		cargoBoat = workspace:FindFirstChild("CargoBoat")
		shipBody = cargoBoat and cargoBoat:FindFirstChild("ShipBody")
		return shipBody
	end

	local function finish(nextReason)
		departed = true
		reason = nextReason
		if connection then
			connection:Disconnect()
			connection = nil
		end
	end

	local function check()
		if departed then
			return
		end

		local body = refreshBody()
		local cframe = body and getShipCFrame(body)
		if not cframe then
			finish("missing")
			return
		end

		local distance, rotation = getDockOffset(cframe)
		if distance > DEPARTURE_DISTANCE or rotation > DEPARTURE_ROTATION then
			awaySince = awaySince or os.clock()
			if (os.clock() - awaySince) >= DEPARTURE_CONFIRM then
				finish(distance > DEPARTURE_DISTANCE and "moved" or "rotated")
			end
		else
			awaySince = nil
		end
	end

	connection = runService.Heartbeat:Connect(check)
	check()

	return {
		hasDeparted = function()
			return departed
		end,
		getReason = function()
			return reason
		end,
		stop = function()
			if connection then
				connection:Disconnect()
				connection = nil
			end
		end,
	}
end

function Ship.isAvailable(core)
	local cargoBoat = core.services.workspace:FindFirstChild("CargoBoat")
	if not cargoBoat then
		return false
	end

	local shipBody = cargoBoat:FindFirstChild("ShipBody")
	if not shipBody then
		return false
	end

	local cframe = getShipCFrame(shipBody)
	if not cframe or not isNearDock(cframe.Position) or not hasDockedOrientation(cframe) then
		return false
	end

	-- Position is confirmed first. Locked can lag or briefly report the wrong
	-- state, so it is only used as an extra gate after the dock check.
	if not isCargoShipLocked(core) then
		return false
	end

	local robbable = cargoBoat:FindFirstChild("Robbable")
	return robbable ~= nil and robbable:IsA("BoolValue") and robbable.Value == true
end

function Ship.run(core)
	-- Not docked or not robbable: let the cycle continue without marking the
	-- ship done, so a later check can still catch it.
	if not Ship.isAvailable(core) then
		return true
	end

	local departure = Ship.watchDeparture(core)

	if not core:travel(Ship.destination, nil, "Teleporting to Ship...") then
		departure.stop()
		return false
	end

	local label = "Robbing Ship (" .. Ship.targetCash .. ")"
	core:setStep(label)

	-- The ship pays a fixed $4000. Do not let the "Robbery Success!" label
	-- end the round early; wait for the bag itself to reach the target.
	if core.state.cashWatch then
		core.state.cashWatch.requireMax = true
	end

	local ok, outcome = core:waitForCash(
		Ship.targetCash,
		nil,
		label,
		"Ship",
		nil,
		{
			shouldStop = departure.hasDeparted,
			stopOutcome = "departed",
		}
	)
	local departureReason = departure.getReason()
	departure.stop()

	if not ok then
		return false
	end

	if outcome == "departed" then
		if core.stats then
			core.stats:recordEvent("Ship left the dock ("
				.. (departureReason or "moved") .. ") - collecting partial bag")
		end
		core:setStep("Ship left - collecting partial bag...")
	end

	return core:collect("Collecting Ship cash...")
end

return Ship
