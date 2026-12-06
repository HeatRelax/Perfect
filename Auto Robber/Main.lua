--[[
	Mad City Auto Robber
	Entry point. Host Main.lua next to src/, then run this file.
]]

-- Single-instance guard. Executing the script twice in the same client would
-- run two farms on one character: both write the position every frame and
-- fight each other, which can force a character reset. The first instance
-- claims _G.AR; a second execution sees it and exits immediately. A deliberate
-- Core:stop clears it so a reload can start again.
if _G.AR then
	warn("[Auto Robber] already running (_G.AR is set) - skipping duplicate instance")
	return
end
_G.AR = true

local repo = "HeatRelax/Perfect"
local repoPath = "Auto%20Robber/"

local function httpGet(url)
	local ok, body = pcall(function()
		return game:HttpGet(url)
	end)

	if ok and type(body) == "string" and body ~= "" and not body:match("^404:") then
		return body
	end
	return nil, body
end

local function resolveCommitSha()
	local url = "https://api.github.com/repos/" .. repo .. "/commits/main?t="
		.. os.time() .. "&r=" .. math.random(100000, 999999)
	local body = httpGet(url)
	if not body then
		return nil
	end
	return body:match('"sha"%s*:%s*"([0-9a-f]+)"')
end

local cachedSha
if type(getgenv) == "function" then
	local ok, env = pcall(getgenv)
	if ok and type(env) == "table" and type(env.MadCityAutoRobberCommit) == "string" then
		cachedSha = env.MadCityAutoRobberCommit
	end
end

-- Pin module downloads to an immutable commit. The API lookup keeps the pin
-- current; the cached value and the refs/heads fallback keep startup working
-- when GitHub rate-limits the API or the raw CDN serves an old copy.
local commitSha = resolveCommitSha() or cachedSha

if commitSha and type(getgenv) == "function" then
	local ok, env = pcall(getgenv)
	if ok and type(env) == "table" then
		env.MadCityAutoRobberCommit = commitSha
	end
end

local baseUrls = {}
if commitSha then
	table.insert(baseUrls, "https://raw.githubusercontent.com/" .. repo .. "/" .. commitSha .. "/" .. repoPath)
end
table.insert(baseUrls, "https://raw.githubusercontent.com/" .. repo .. "/refs/heads/main/" .. repoPath)
table.insert(baseUrls, "https://raw.githubusercontent.com/" .. repo .. "/main/" .. repoPath)
table.insert(baseUrls, "https://cdn.jsdelivr.net/gh/" .. repo .. "@main/" .. repoPath)

-- The rejoin reload always fetches the branch head. A stale cached SHA or a
-- rate-limited API must not pin the next run to an old commit (that is how a
-- moved module can suddenly go missing).
local reloadUrl = "https://raw.githubusercontent.com/" .. repo .. "/refs/heads/main/" .. repoPath .. "Main.lua"

local function fetchSource(path)
	local lastError

	for _, baseUrl in ipairs(baseUrls) do
		local url = baseUrl .. path .. ".lua?t=" .. os.time() .. "&r=" .. math.random(100000, 999999)

		for attempt = 1, 2 do
			local source, err = httpGet(url)
			if source then
				return source
			end

			lastError = tostring(err)
			if attempt < 2 then
				task.wait(0.25)
			end
		end
	end

	error("Failed to download " .. path .. ".lua\n" .. tostring(lastError), 0)
end

local function loadScript(path)
	local source = fetchSource(path)
	local chunk, compileError = loadstring(source)
	if not chunk then
		error("Failed to compile " .. path .. ": " .. tostring(compileError), 0)
	end
	return chunk()
end

local function loadModule(path, requiredFunction)
	local module = loadScript(path)
	if type(module) ~= "table" then
		error(path .. " did not return a table (got " .. type(module) .. ")", 0)
	end
	if requiredFunction and type(module[requiredFunction]) ~= "function" then
		error(path .. " is missing " .. requiredFunction, 0)
	end
	return module
end

local Shared = loadModule("src/Shared")
if type(Shared.settings) ~= "table" or type(Shared.settings.robberyOrder) ~= "table" then
	error("src/Shared.lua is missing settings.robberyOrder", 0)
end

local Performance = loadModule("src/Performance", "attach")

local Core = loadModule("src/Core", "new")

local robberies = {}
for _, robberyName in ipairs(Shared.settings.robberyOrder) do
	-- Casino ($8,000 in about 42s) and Bank ($6,000 in about 38s) are the
	-- slowest heists per dollar on the live server. Skipping them frees that
	-- time for a fresh cycle and keeps the queued total under the wallet cap,
	-- so no mid-cycle base trip is needed.
	local skip = (Shared.settings.skipCasino and robberyName == "Casino")
		or (Shared.settings.skipBank and robberyName == "Bank")
	if not skip then
		table.insert(robberies, loadModule("src/robberies/" .. robberyName, "run"))
	end
end

local MiniHeists = loadModule("src/robberies/MiniHeists", "run")

local env
if type(getgenv) == "function" then
	local ok, result = pcall(getgenv)
	if ok and type(result) == "table" then
		env = result
	end
end

local core = Core.new(Shared, Performance)

local dryRun = env and env.MadCityAutoRobberDryRun == true
if dryRun then
	print("[Auto Robber] dry run: loaded " .. #robberies .. " robberies at " .. tostring(commitSha or "latest"))
	return
end

if env then
	local previousCore = env.MadCityAutoRobberCore
	if previousCore and previousCore ~= core and type(previousCore.stop) == "function" then
		pcall(previousCore.stop, previousCore)
	end
	env.MadCityAutoRobberCore = core
end

local Stats = loadModule("src/Stats", "new")
local stats = Stats.new(Shared)
core.stats = stats
stats:start()

local function clearTeleportQueue()
	if type(clearteleportqueue) == "function" then
		pcall(clearteleportqueue)
		return true
	end
	if type(clear_teleport_queue) == "function" then
		pcall(clear_teleport_queue)
		return true
	end
	if type(clearqueueonteleport) == "function" then
		pcall(clearqueueonteleport)
		return true
	end
	return false
end

if type(queue_on_teleport) == "function" then
	clearTeleportQueue()
	local url = reloadUrl .. "?t=" .. os.time() .. "&r=" .. math.random(100000, 999999)
	queue_on_teleport(("loadstring(game:HttpGet(%q))()"):format(url))
end

print("[Auto Robber] loaded " .. tostring(commitSha or "latest"))

core:start()

-- A heist abandoned because another player joined is already marked as
-- robbed. Keep moving through the cycle instead of stopping the whole run;
-- only a real failure (rejoin, death, missing module) ends it.
local function runRobbery(robbery)
	if core:isRobberyDone(robbery.name) then
		-- An abort marks the interrupted heist done before the flow unwinds.
		-- Clear that flag here, or the next wallet check would see it and
		-- stop the cycle.
		return core:clearAbort()
	end
	-- Do not flush the wallet for a heist that is not available anyway.
	if robbery.isAvailable and not robbery.isAvailable(core) then
		return true
	end
	-- Deferred collection keeps loot in the bag. Bank it first only when this
	-- heist's maximum payout would not fit in the wallet. The effective target
	-- is the base payout unless the VIP gamepass is owned.
	if not core:prepareForHeist(robbery.name, core:getHeistTarget(robbery)) then
		return false
	end
	if robbery.run(core) then
		return true
	end
	if core:consumeAbort() then
		return true
	end
	-- A real failure ends the cycle. Bank the queued loot when the core is
	-- still healthy; a death or rejoin would lose it anyway. Retry a couple of
	-- times because a heist that ends mid-station can leave the bank pad
	-- trigger and the bag HUD one packet behind.
	if not core.stopped and not core.state.rejoining and not core:isDead() then
		local cleared = core:flushCollect("Banking queued loot before stopping...")
		local retries = 0
		while not cleared and retries < 2 and core:guard()
			and core:getPendingTotal() > 0 do
			retries += 1
			cleared = core:flushCollect("Retrying collect...")
		end
	end
	return false
end

local function findRobbery(name)
	for _, robbery in ipairs(robberies) do
		if robbery.name == name then
			return robbery
		end
	end
end

local Ship = findRobbery("Ship")

-- The ship is time-limited, but it does not jump ahead of Jewelry or Club.
-- It is checked after Club and before Casino/Bank, plus before any mini sweep
-- that would otherwise run before those heists.
local function runShipPriority()
	if not Ship or core:isRobberyDone(Ship.name) then
		return true
	end
	return runRobbery(Ship)
end

-- Mini heists run only at the cycle boundaries: one sweep before Jewelry and
-- one after the last heist. Per-robbery sweeps are deliberately gone so the
-- heist chain never waits on a respawning pickup.
if not MiniHeists.run(core) then
	if not core:consumeAbort() then
		return
	end
end

for index, robbery in ipairs(robberies) do
	-- Catch the ship if it docked after its turn but before Casino/Bank.
	if robbery.name == "Casino" or robbery.name == "Bank" then
		if not runShipPriority() then
			return
		end
	end

	if not runRobbery(robbery) then
		return
	end

	local nextRobbery = robberies[index + 1]
	if nextRobbery and (nextRobbery.name == "Ship"
		or nextRobbery.name == "Casino"
		or nextRobbery.name == "Bank") then
		if not runShipPriority() then
			return
		end
	end
end

-- Final sweep, then one final bank for everything still in the bag. A failed
-- sweep must not strand the queued loot, so the collect still runs whenever
-- the core is healthy.
if not MiniHeists.run(core) then
	if not core:consumeAbort() then
		return
	end
end

if core:guard() then
	-- Keep banking until the queue is really empty. Ending the cycle with
	-- loot still in the bag strands the character idle (and the next rejoin
	-- would lose the money), so retry at the base instead of giving up after
	-- a fixed short window.
	local collected = false
	local attempts = 0
	while core:guard() and (not collected or core:getPendingTotal() > 0) do
		attempts += 1
		local label = attempts == 1
			and "Collecting all loot..."
			or ("Retrying collect (" .. attempts .. ")...")
		collected = core:flushCollect(label)
		if collected or core:getPendingTotal() <= 0 then
			collected = true
			break
		end
		task.wait(1)
	end
	-- Never rejoin with loot still in the bag; the next server would lose it.
	if collected and core:getPendingTotal() <= 0 and core:guard() then
		core:rejoin("cycle")
	end
end
