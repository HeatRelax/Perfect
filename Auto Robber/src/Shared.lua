local players = game:GetService("Players")
local replicatedStorage = game:GetService("ReplicatedStorage")
local coreGui = game:GetService("CoreGui")
local guiService = game:GetService("GuiService")
local workspace = game:GetService("Workspace")
local runService = game:GetService("RunService")
local teleportService = game:GetService("TeleportService")
local tweenService = game:GetService("TweenService")
local virtualUser = game:GetService("VirtualUser")
local lighting = game:GetService("Lighting")
local starterGui = game:GetService("StarterGui")
local httpService = game:GetService("HttpService")
local statsService = game:GetService("Stats")
local marketplaceService = game:GetService("MarketplaceService")

local Shared = {}

Shared.services = {
	players = players,
	replicatedStorage = replicatedStorage,
	coreGui = coreGui,
	guiService = guiService,
	workspace = workspace,
	runService = runService,
	teleportService = teleportService,
	tweenService = tweenService,
	virtualUser = virtualUser,
	lighting = lighting,
	starterGui = starterGui,
	httpService = httpService,
	statsService = statsService,
	marketplaceService = marketplaceService,
}

Shared.settings = {
	-- Ship is checked before Casino and Bank when they are enabled and docked.
	robberyOrder = { "Jewelry", "Club", "Ship", "Casino", "Bank" },

	-- Casino pays $8,000 but takes about 42s on the live server (~$190/s),
	-- which is below the rest of the cycle. Skipping it frees that time for
	-- a fresh server and keeps the queued loot under the wallet cap, so no
	-- mid-cycle base trip is needed. Set to false to run the five-heist order.
	skipCasino = true,

	-- Bank pays $6,000 but averages about 38s on the live server (~$158/s),
	-- also below the cycle average. Skipping it leaves Jewelry, Club, and Ship
	-- (at most $26,000 queued), so the final collect still fits the wallet
	-- without a mid-cycle trip. Set to false to restore Bank.
	skipBank = true,

	-- The criminal base also serves as the collect position. Every heist banks
	-- here before the next SetTeam respawn can destroy the bag.
	finalCFrame = CFrame.new(2023, 26, 424),

	movement = {
		boxTweenSpeed = 75,
		boxYOffset = -6,
		firesPerLever = 1,

		-- Position lock: only re-write the CFrame when the character drifted
		-- more than positionLockThreshold studs, at most once per
		-- positionLockWriteInterval. Per-frame writes trigger the server's
		-- anti-cheat rubber-band.
		positionLockThreshold = 4,
		positionLockWriteInterval = 0.2,

		-- After a teleport, re-apply the target CFrame on RunService.Stepped
		-- for this many seconds so position correction cannot drag the
		-- character off the destination.
		teleportLockTime = 0.6,

		-- First heist teleport. The landing method is selected here:
		--   "teleporter" (default) - step onto workspace.Teleporter1, wait
		--     teleporterSettle, then hold the destination on
		--     RunService.Stepped for ping + teleporterSpamBuffer.
		--   "respawn" (deprecated) - SetTeam("Prisoners") through
		--     ReplicatedStorage.RemoteFunction, then hold the destination on
		--     RunService.RenderStepped for ping + respawnSpamBuffer.
		-- Flip teleportMethod to switch; both implementations stay in Core
		-- (Core:teleporterSpamTeleport and Core:respawnSpamTeleport).
		-- The method only runs when the bag is empty; otherwise Core banks
		-- first or falls back to normal travel.
		respawnTeleport = true,
		teleportMethod = "teleporter",
		teleporterName = "Teleporter1",
		teleporterSettle = 0.3,

		-- Exactly the requested method: after the Teleporter1 step and its
		-- 0.3s settle, hold the destination on RunService.Stepped for the live
		-- ping + 0.1s.
		teleporterSpamBuffer = 0.1,
		respawnSpamBuffer = 0.2,
		respawnTeleportFrames = 50,
		respawnPromoteTimeout = 8,

		-- A late pickup payout can appear in the bag just before SetTeam. Wait
		-- this long and re-check so the respawn never races a pending deposit.
		respawnSettle = 0.2,

		-- Main-heist travel holds the landing this long after the promotion.
		-- A far respawn can be corrected a few frames later; the hold lets the
		-- position writes win before the heist starts.
		respawnLandingHold = 0.8,

		-- Main-heist landing stabilizer. The position is checked every frame
		-- after the one teleport; any correction is answered immediately by
		-- re-running the method's frame hold. The landing is accepted only
		-- after stableLandingHold seconds with no correction, then persisted
		-- for at least heistPersistTime. stableLandingAttempts caps the
		-- corrections and stableLandingTimeout caps the whole wait. Mini
		-- heists keep the frame-spam persist instead.
		stableLandingDistance = 8,
		stableLandingHold = 1.5,
		stableLandingAttempts = 10,
		stableLandingTimeout = 12,
		heistPersistTime = 1,

		-- Banking uses the same frame-spam method without SetTeam, so the
		-- payout position is accepted without another respawn.
		baseTeleportFrames = 50,

		-- Jewelry glides between its three stations instead of teleporting.
		-- The tween uses a sine in/out ease with a shallow arc at 30 studs/s.
		jewelryPasses = 3,
		jewelryVolleyInterval = 0.1,
		jewelryStationWait = 0.2,
		jewelryTweenSpeed = 30,
		jewelryTweenStyle = "Sine",
		jewelryTweenDirection = "InOut",
		jewelryTweenArcScale = 0.08,
		jewelryTweenArcMax = 6,

		-- If the travel landing was corrected and the character starts far
		-- from the store, snap to the station instead of tweening across the
		-- map at 30 studs/s. The three in-store stations stay tweened.
		jewelryFarPivotDistance = 120,

		-- The request is the three predefined stations only. Keep the
		-- per-box deep sweep disabled so no extra position is visited.
		jewelryDeepSweep = false,
		jewelryDeepSweepAfter = 2,
	},

	miniHeists = {
		enabled = true,

		-- The server checks the player's replicated position, so each teleport
		-- waits for the live ping before firing (preFireDelay is omitted on
		-- purpose). Cash pickups are confirmed by the "Nope" marker; polling
		-- stops as soon as the whole station group is marked.
		confirmTimeout = 0.35,
		pollInterval = 0.02,
		fireAttempts = 2,
		tpHeight = 3,

		-- Cash pickups have no hold and accept every Event fired within 30
		-- studs. When cashCluster is true, the sweep picks one station per
		-- nearby group and fires every pickup in range together.
		cashCluster = true,

		-- Mini heist pickups are not turned in. Every mini-heist teleport uses
		-- the SetTeam respawn race by default; set this to false to respawn
		-- only on the first teleport of a run. Queued main-heist loot still
		-- blocks the respawn either way.
		respawnEveryTeleport = true,

		-- A station placed in the middle of a house can cover every pickup
		-- within 28 studs but still only claim one. After a group only partly
		-- fills, each straggler is re-fired from directly above its own part.
		-- Two attempts recover the extra house pickups without materially
		-- delaying the sweep; set to 1 to save about a second per house.
		cashRetryAttempts = 2,

		-- Custom prompt objects (ATMs, slot machines, safes, diamond boxes,
		-- TVs, cash registers) use ReplicatedStorage.PromptHold plus the
		-- object's Event. The legit client's visual hold is 10 * 0.34 =
		-- 3.4s; the server guard only requires 2.57s. Live tests put the
		-- practical floor near 2.6s, so promptHold defaults to 2.8s for a safe
		-- margin. It is clamped to 2.8-10s so a misconfiguration cannot fall
		-- below the guard's minimum or past its 13.4s ceiling.
		promptEnabled = true,
		promptHold = 2.8,

		-- One attempt is enough: across four live cycles every successful
		-- object completed on the first hold, while rejected objects failed
		-- both attempts. A second hold only doubles the time lost on a dead
		-- object. Raise this to 2 if a server starts losing first holds.
		promptAttempts = 1,

		-- A prompt hold costs about 3s, so only objects that pay at least
		-- this much are swept. The default drops the $500 TVs and cash
		-- registers (and anything cheaper); set to 500 to restore them, or
		-- 0 to sweep every entry in PROMPT_OBJECTS.
		minPromptReward = 1000,

		-- Two Season 2 slot machines at (1723, 27, 743) and (1731, 27, 762)
		-- rejected holds repeatedly while the two open-floor slots paid: the
		-- first failed every live cycle, the second failed 2 of 5. They sit
		-- near the casino ceiling, so the hold is unreliable. Skip them by
		-- position; remove an entry if the map changes. The radius absorbs
		-- small part movement.
		skipPromptPositions = {
			Vector3.new(1723, 27, 743),
			Vector3.new(1731, 27, 762),
		},
		skipPromptRadius = 6,

		-- Print one console line per cash station and prompt object with its
		-- duration, position, and result. Use this to check whether a slow
		-- house object is worth its hold; it is off for normal runs.
		debug = false,
	},

	-- Every heist banks its bag at finalCFrame before the next heist starts.
	-- That keeps the bag empty for the next SetTeam respawn race and avoids
	-- losing queued loot when the character is rebuilt.
	heists = {
		deferCollect = false,
		walletCapacity = 35000,
		walletSafety = 1000,
	},

	-- Mad City VIP doubles every main-heist payout. Ownership is checked
	-- through MarketplaceService and cached for refreshSeconds so a pass
	-- bought mid-run is picked up; a purchase made through the in-game prompt
	-- updates the cache immediately. Without it (or if the lookup fails), the
	-- farm stops at the base payout the game actually grants.
	vip = {
		enabled = true,
		gamepassId = 1999880424,
		refreshSeconds = 300,

		-- Debug/testing only: true forces the doubled (VIP) targets, false
		-- forces the base targets, nil uses the real gamepass check. Handy
		-- for testing the VIP branch on an account that does not own it.
		override = nil,
	},

	timing = {
		-- All of these are upper bounds. The base and vent waits exit as soon
		-- as the server has registered the position instead of sleeping the
		-- full timeout.
		ventWait = 1.5,
		leverRefire = 0.5,
		bagAppearTimeout = 10,

		-- The bag HUD can show the previous heist's amount for a moment after
		-- arriving. Whatever it shows during this window becomes the stale
		-- baseline; only later growth (or a reset below it) counts.
		bagSettleTime = 1.5,

		-- A round caps at the base payout without VIP and at twice the base
		-- with it. The doubled target is definitive and completes instantly.
		-- The base cap is only accepted once the earned amount stays flat
		-- for this long, so a mid-fill pause cannot collect early.
		baseCapTimeout = 2,
		maxFarmSeconds = 120,

		-- Per-heist farm caps. A heist that has not filled its bag by this
		-- many seconds is stopped and its partial loot is queued. Jewelry
		-- normally fills in about 10s; the other heists average 38-41s, so
		-- 50s leaves a small margin without sitting on a stalled round.
		-- maxFarmSeconds stays as the absolute fallback for unknown names.
		heistTimeLimits = {
			Jewelry = 13,
			Club = 50,
			Bank = 50,
			Casino = 50,
			Ship = 50,
		},

		-- Jewelry waits through restock gaps until the bag reaches the full
		-- target, so it gets a longer absolute safety cap than the others.
		-- The named Jewelry limit above is what normally applies.
		jewelryMaxFarmSeconds = 180,

		-- Base wait = live ping + buffer, clamped to these bounds. The
		-- server needs the position plus one round trip to register it.
		baseWaitBuffer = 0.1,
		baseWaitMin = 0.1,
		baseWaitMax = 1.0,

		-- The collect wait is live ping plus this buffer. It is longer than
		-- the base wait so the payout always lands before the next heist.
		collectWaitBuffer = 0.3,

		-- After a bank, wait for the bag HUD to clear before allowing the
		-- next respawn. A stale bag must never be mistaken for an empty one.
		bagEmptyTimeout = 1.2,

		-- Banking retries. The server can miss the base landing when a heist
		-- ends mid-station, and the bag HUD can stay visible with the old
		-- amount after the wallet has already been paid. Each attempt re-spams
		-- the base, waits this long for the bag/wallet to agree, then the next
		-- attempt steps off the pad and back so an entry-triggered bank runs.
		bankSettleTimeout = 3,
		bankAttempts = 3,
		bankBounceOffset = 16,
		bankBouncePause = 0.15,
	},

	idle = {
		checkInterval = 0.1,
		snapDistance = 5,
		antiAfkInterval = 60,
	},

	-- The join loadscreen and team-selection menu live in
	-- StarterPlayerScripts.UI.UI_Mainmenu. That script keeps the gameplay HUD
	-- disabled, binds a Scriptable "MainMenuCamera" render step and waits for
	-- the server's LoadingGUI to fade before it lets the player press Play.
	-- The Auto Robber removes the GUI and restores the gameplay camera/HUD so
	-- a run starts immediately.
	skipIntro = {
		enabled = true,

		-- How long to keep re-enabling the HUD after join (seconds). The menu
		-- script disables MainGUI once at startup; this also covers a late
		-- start where the menu script has not run yet.
		hudSeconds = 15,
	},

	-- The phone's Rewards button opens PlayerGui.SeasonGUI, a full-screen
	-- list of every season/rank reward. Keep that UI closed and hide the
	-- phone button so it cannot cover the screen during a run.
	seasonRewards = {
		hideUi = true,
		hidePhoneButton = true,
	},

	rejoin = {
		delay = 0,
		queueHandler = false,

		-- Automatic recovery from unintentional kicks / disconnects. The
		-- reconnect loop never gives up while kickMaxAttempts is 0: a long
		-- internet outage just keeps retrying until the connection returns.
		-- Retries back off from kickRetryDelay to kickMaxDelay, so recovery
		-- is quick once the network is back without hammering the endpoint.
		kickFirstDelay = 0,
		kickRetryDelay = 0.5,
		kickMaxDelay = 4,
		kickTeleportTimeout = 12,
		kickLeaveGrace = 5,
		kickMaxAttempts = 0, -- 0 = retry forever
	},

	stats = {
		enabled = true,

		-- How often progress is written to the executor workspace (seconds).
		persistInterval = 30,
		maxEvents = 20,
		resumeWindow = 600,

		-- A session continues across server hops and re-executions. If no
		-- heartbeat was saved for this many seconds, the next execution
		-- starts a new session instead of continuing the old one.
		sessionResumeWindow = 900,
	},
}

local cachedPlayer = players.LocalPlayer

function Shared.getPlayer()
	if cachedPlayer and cachedPlayer.Parent then
		return cachedPlayer
	end

	cachedPlayer = players.LocalPlayer
	while not cachedPlayer do
		task.wait(0.1)
		cachedPlayer = players.LocalPlayer
	end
	return cachedPlayer
end

function Shared.getCharacter()
	return Shared.getPlayer().Character
end

function Shared.getRoot()
	local character = Shared.getCharacter()
	return character and (character:FindFirstChild("HumanoidRootPart") or character:FindFirstChildWhichIsA("BasePart"))
end

function Shared.getHumanoid()
	local character = Shared.getCharacter()
	return character and character:FindFirstChildOfClass("Humanoid")
end

function Shared.hasOtherPlayers()
	return #players:GetPlayers() > 1
end

function Shared.getHeistLock(heistName)
	local status = replicatedStorage:FindFirstChild("HeistStatus")
	local heist = status and status:FindFirstChild(heistName)
	local locked = heist and heist:FindFirstChild("Locked")
	if locked and locked:IsA("BoolValue") then
		return locked
	end
	return nil
end

function Shared.createLockChecker(heistName, lockWhenMissing)
	return function()
		local locked = Shared.getHeistLock(heistName)
		if not locked then
			return lockWhenMissing
		end
		return locked.Value ~= false
	end
end

function Shared.getInstancePosition(target)
	if not target then
		return nil
	end

	if target:IsA("BasePart") then
		return target.Position
	end

	if target:IsA("Model") then
		local primary = target.PrimaryPart or target:FindFirstChildWhichIsA("BasePart", true)
		if primary then
			return primary.Position
		end
	end

	local part = target:FindFirstChildWhichIsA("BasePart", true)
	return part and part.Position
end

function Shared.findPrompt(container)
	if not container then
		return nil
	end
	return container:FindFirstChildWhichIsA("ProximityPrompt", true)
end

local CASH_SUFFIXES = {
	K = 1000,
	M = 1000000,
	B = 1000000000,
	T = 1000000000000,
}

local function formatWithCommas(value)
	local text = string.format("%.0f", value)
	local sign = ""

	if text:sub(1, 1) == "-" then
		sign = "-"
		text = text:sub(2)
	end

	local reversed = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	reversed = reversed:gsub("^,", "")
	return sign .. reversed
end

-- The cash HUD normally contains "$10342575", but the game sometimes
-- abbreviates it ("$10M") or adds separators. Expand and re-format it so the
-- overlay always shows the exact amount with commas.
function Shared.parseCash(text)
	local raw = tostring(text or "")
	local body = raw:match("^%D*(.*)$")

	if not body or body == "" then
		return nil
	end

	local numberText, suffix = body:match("^([%d,%.]+)%s*([KkMmBbTt]?)$")
	if not numberText then
		return nil
	end

	local number = tonumber((numberText:gsub(",", "")))
	if not number then
		return nil
	end

	local multiplier = 1
	if suffix ~= "" then
		multiplier = CASH_SUFFIXES[suffix:upper()] or 1
	end

	return number * multiplier
end

function Shared.formatCash(text)
	local raw = tostring(text or "")
	local prefix = raw:match("^(%D*)") or ""
	local value = Shared.parseCash(raw)

	if not value then
		return raw
	end

	return prefix .. formatWithCommas(value)
end

function Shared.formatNumber(value)
	value = tonumber(value)
	if not value then
		return "0"
	end
	return formatWithCommas(value)
end

function Shared.getStatsHud()
	local playerGui = Shared.getPlayer():FindFirstChild("PlayerGui")
	local mainGui = playerGui and playerGui:FindFirstChild("MainGUI")
	return mainGui and mainGui:FindFirstChild("StatsHUD")
end

function Shared.getCashLabel()
	local statsHud = Shared.getStatsHud()
	local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
	local cash = cashBagHud and cashBagHud:FindFirstChild("Cash")
	return cash and cash:FindFirstChild("Amount")
end

-- Total cash shown in the main HUD. Unlike the cash bag label, this one keeps
-- the player's full balance and does not reset when a robbery is collected.
function Shared.getTotalCashLabel()
	local statsHud = Shared.getStatsHud()
	local cashHud = statsHud and statsHud:FindFirstChild("CashHUD")
	local cash = cashHud and cashHud:FindFirstChild("Cash")
	return cash and cash:FindFirstChild("Amount")
end

function Shared.hasCash(targetText)
	local statsHud = Shared.getStatsHud()
	local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
	if not cashBagHud or not cashBagHud.Visible then
		return false
	end

	local label = Shared.getCashLabel()
	if not label or not label:IsA("TextLabel") then
		return false
	end

	local value = Shared.parseCash(label.Text)
	local target = Shared.parseCash(targetText)
	if value and target then
		return value >= target
	end

	return (string.gsub(label.Text, "%s+", "")) == targetText
end

return Shared
