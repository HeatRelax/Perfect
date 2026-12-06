local Core = {}
Core.__index = Core

local function getQueueTeleportFn()
	if type(queueteleport) == "function" then
		return queueteleport
	end
	if type(queue_on_teleport) == "function" then
		return queue_on_teleport
	end
	return nil
end

-- These are the disconnect reasons where teleporting back would only loop or
-- fight the client. Everything else is treated as an accidental disconnect.
local NO_REJOIN_ERROR_NAMES = {
	-- Intentional / user-requested disconnects.
	"DisconnectClientRequest",
	"DisconnectDuplicatePlayer",
	"DisconnectDuplicateTicket",
	"DisconnectIllegalTeleport",

	-- Client, security, account, or moderation problems a rejoin cannot fix.
	"DisconnectSecurityKeyMismatch",
	"DisconnectNewSecurityKeyMismatch",
	"DisconnectProtocolMismatch",
	"DisconnectBadhash",
	"DisconnectWrongVersion",
	"DisconnectBySecurityPolicy",
	"DisconnectBlockedIP",
	"DisconnectCloudEditKick",
	"DisconnectModeratedGame",
	"DisconnectVerboselyModeratedGame",
	"DisconnectPrivateServerKickout",
	"DisconnectCollaboratorPermissionRevoked",
	"DisconnectCollaboratorUnderage",
	"DisconnectCollaboratorNotAgeVerified",
	"DisconnectCollaboratorTrustedConnectionsRequired",
	"DisconnectCollaboratorOwnerActionRequired",
	"DisconnectCollaboratorTooManyCollaborators",
	"DisconnectCollaboratorUnknownError",
	"DisconnectCollaboratorRequestedEviction",
	"DisconnectCollaboratorTrustedConnectionsRequiredPC",
	"DisconnectRemoteAttestationUnsupported",
	"DisconnectRemoteAttestationGeneralFailure",
	"DisconnectRemoteAttestationTimeout",
	"DisconnectRemoteAttestationOSOutOfDate",
	"DisconnectRemoteAttestationBootValidationFailure",
	"ScreentimeLockoutKick",
	"AndroidAnticheatKick",
	"AndroidEmulatorKick",
	"AndroidRootedKick",
	"DisconnectRomarkEndOfTest",
	"TeleportUnauthorized",

	-- Permanent join errors.
	"PlacelaunchDisabled",
	"PlacelaunchRestricted",
	"PlacelaunchUnauthorized",
	"PlacelaunchUserPrivacyUnauthorized",
	"PlacelaunchVipOwnerNotPresent",
	"PlacelaunchAgeVerificationRequired",
	"PlacelaunchParentalApprovalRequired",
	"PlacelaunchCoreGated",
	"PlacelaunchCollaborationCoreGated",
	"PlacelaunchCreatorBan",
	"PlacelaunchDeviceBlock",
	"PlacelaunchCustomMessage",
	"PlacelaunchOtherError",
}

local NO_REJOIN_ERRORS = {}
for _, name in ipairs(NO_REJOIN_ERROR_NAMES) do
	local ok, value = pcall(function()
		return Enum.ConnectionError[name]
	end)
	if ok and value then
		NO_REJOIN_ERRORS[value] = true
	end
end

local function getDisconnectCode(guiService)
	if not guiService then
		return nil
	end

	local ok, code = pcall(function()
		return guiService:GetErrorCode()
	end)
	if ok and typeof(code) == "EnumItem" then
		return code
	end
	return nil
end

local function formatErrorName(code)
	if not code then
		return "Unknown"
	end
	return (tostring(code):gsub("^Enum%.ConnectionError%.", ""))
end

local function describeDisconnect(code)
	local name = formatErrorName(code)
	if name == "DisconnectConnectionLost"
		or name == "DisconnectTransportIoInternetError"
		or name == "NetworkTimeout" then
		return "Connection lost"
	end
	if name == "DisconnectLuaKick" then
		return "Kicked"
	end
	if name == "ServerShutdown" then
		return "Server shut down"
	end
	if name == "DisconnectIdle" then
		return "Idle disconnect"
	end
	if name == "DisconnectTimeout"
		or name == "DisconnectHashTimeout"
		or name == "ReplicatorTimeout" then
		return "Connection timed out"
	end
	if name == "DisconnectModeratedGame"
		or name == "DisconnectVerboselyModeratedGame" then
		return "Moderated"
	end
	return "Disconnected"
end

local function readErrorPromptMessage(prompt)
	if not prompt then
		return ""
	end

	local label = prompt:FindFirstChild("ErrorMessage", true)
	if label and (label:IsA("TextLabel") or label:IsA("TextButton")) then
		return label.Text
	end
	return ""
end

local function attachOverlay(shared, gui)
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local ok = pcall(function()
		gui.Parent = shared.services.coreGui
	end)
	if not ok or not gui.Parent then
		gui.Parent = shared.getPlayer():WaitForChild("PlayerGui")
	end
end

local function readHudText(pathFn)
	local ok, result = pcall(pathFn)
	if ok and result then
		if typeof(result) == "Instance" and (result:IsA("TextLabel") or result:IsA("TextBox") or result:IsA("TextButton")) then
			return tostring(result.Text)
		end
		return tostring(result)
	end
	return "..."
end

function Core.new(shared, performance, stats)
	local self = setmetatable({}, Core)
	self.shared = shared
	self.services = shared.services
	self.settings = shared.settings
	self.performance = performance
	self.stats = stats
	self.state = {
		rejoining = false,
		teleporting = false,
		kickHandling = false,
		kickAttempts = 0,
		teleportToken = 0,
		teleportFailed = false,
		teleportStarted = false,
		teleportError = nil,
		reconnectLabel = "Reconnecting",
		switchingTeam = false,
		recovering = false,
		holdingPrompt = false,
		hiding = false,
		midHeist = false,
		currentRobbery = nil,
		robberyStartedAt = nil,
		cashWatch = nil,
		lastBagValue = nil,
		aborted = false,
		abortReason = nil,
		aborting = false,
		doneRobberies = {},
		pendingLoot = 0,
		pendingKnown = false,
	}
	self.stepText = "Starting..."
	self.stepLabel = nil
	self.deathConnection = nil
	self.characterAddedConnection = nil
	self.cameraConnection = nil
	self.seasonRewardConnection = nil
	self.antiAfkConnection = nil
	self.noclipConnections = {}
	self.positionLockCFrame = nil
	self.positionLockUntil = 0
	self.positionLockConnection = nil
	self.activeTween = nil
	self.pingCached = nil
	self.pingCachedAt = 0
	self.stopped = false
	self.skipIntroEnabled = not (shared.settings.skipIntro
		and shared.settings.skipIntro.enabled == false)
	self.skipIntroHudUntil = 0
	self.hideSeasonRewards = not (shared.settings.seasonRewards
		and shared.settings.seasonRewards.hideUi == false)
	self.hideSeasonRewardButton = not (shared.settings.seasonRewards
		and shared.settings.seasonRewards.hidePhoneButton == false)
	return self
end

function Core:setStep(text)
	self.stepText = tostring(text)
	if self.stepLabel and self.stepLabel.Parent then
		self.stepLabel.Text = "Step: " .. self.stepText
	end

	-- Matches "Robbing Club ($12000, base $6000)" and falls back to the
	-- older "Robbing Club ($12000)" label.
	local robberyName, targetText, baseText = self.stepText:match(
		"^Robbing (%a+) %((%$[%d,]+), base (%$[%d,]+)%)"
	)
	if not robberyName then
		robberyName, targetText = self.stepText:match("^Robbing (%a+) %((%$[%d,]+)")
	end
	if robberyName and self.state.currentRobbery ~= robberyName then
		self.state.currentRobbery = robberyName
		self.state.robberyStartedAt = os.clock()

		-- The bag HUD can still show the previous heist's amount for a while
		-- after a collect teleport. In deferred mode that amount is exactly
		-- the queued loot, so it is a known baseline and the settle wait can
		-- be skipped. In immediate mode, snapshot the live bag and let
		-- getHeistEarned settle it.
		local defer = self:isDeferCollect()
		local startValue
		if defer then
			self:syncPendingFromBag()
			startValue = self:getPendingTotal()
		else
			local statsHud = self.shared.getStatsHud()
			local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
			local bagVisible = cashBagHud and cashBagHud.Visible or false
			local startLabel = self.shared.getCashLabel()
			startValue = bagVisible and startLabel
				and self.shared.parseCash(startLabel.Text) or nil
		end

		self.state.cashWatch = targetText and {
			target = targetText,
			base = baseText,
			bagStart = startValue,
			settled = defer or nil,
			startedAt = os.clock(),
			lastProgressAt = os.clock(),
			earnedChangedAt = os.clock(),
			bestEarned = 0,
		} or nil
		self.state.lastBagValue = nil
	end
end

function Core:getCharacter()
	return self.shared.getCharacter()
end

function Core:getRoot()
	return self.shared.getRoot()
end

function Core:hasOtherPlayers()
	return self.shared.hasOtherPlayers()
end

-- Robberies that are finished for this cycle, either because the bag was
-- collected or because a player joined and the heist was abandoned. The list
-- resets with the Core on the next rejoin.
function Core:markRobberyDone(name)
	if name then
		self.state.doneRobberies[name] = true
	end
end

function Core:isRobberyDone(name)
	return name ~= nil and self.state.doneRobberies[name] == true
end

-- Deferred collection keeps every heist's loot in the bag and banks it in as
-- few base trips as the wallet allows. Setting heists.deferCollect = false
-- restores the old collect-after-every-heist flow.
function Core:isDeferCollect()
	return not (self.settings.heists and self.settings.heists.deferCollect == false)
end

-- Live cash-bag value, or nil when the bag HUD is hidden or unavailable.
function Core:getBagValue()
	local statsHud = self.shared.getStatsHud()
	local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
	if not cashBagHud or not cashBagHud.Visible then
		return nil
	end
	local label = self.shared.getCashLabel()
	if not label then
		return nil
	end
	return self.shared.parseCash(label.Text)
end

-- True when a respawn would destroy money. The queued total is checked first
-- because it is authoritative after a re-execution; the live bag catches loot
-- that was picked up outside the deferred queue (mini heists, partial rounds).
function Core:hasLootToLose()
	self:syncPendingFromBag()
	if self:getPendingTotal() > 0 then
		return true
	end
	local bagValue = self:getBagValue()
	return bagValue ~= nil and bagValue > 0
end

-- The bag HUD can lag the server by a frame or two after a payout. Wait for
-- it to clear before the next SetTeam respawn is allowed to run.
function Core:waitForBagEmpty(timeout)
	local deadline = os.clock() + (timeout or self.settings.timing.bagEmptyTimeout or 1.2)
	while os.clock() < deadline do
		local bagValue = self:getBagValue()
		if bagValue == nil or bagValue <= 0 then
			return true
		end
		task.wait(0.05)
	end
	local bagValue = self:getBagValue()
	return bagValue == nil or bagValue <= 0
end

-- True once the bank is confirmed. The live bag is authoritative when it
-- clears, but the HUD can stay visible with the old amount long after the
-- wallet was paid, so a matching cash increase also counts. `expected` is the
-- amount this bank should pay; pass 0 to check the bag only.
function Core:isBanked(cashBefore, expected)
	local bagValue = self:getBagValue()
	if bagValue == nil or bagValue <= 0 then
		return true
	end

	if expected and expected > 0 and cashBefore and cashBefore > 0 and self.stats then
		self.stats:updateCash()
		local paid = self.stats:getCash() - cashBefore
		-- Allow a small shortfall for a bag cap or a rounded HUD, but never
		-- treat a partial payout as confirmation of the whole bank.
		local needed = math.max(expected - 50, expected * 0.95)
		if paid > 0 and paid >= needed then
			return true
		end
	end

	return false
end

-- Poll both bank signals for a few seconds instead of trusting a single
-- frame. A payout packet and its HUD updates are not guaranteed to arrive
-- inside the collect wait.
function Core:waitForBank(cashBefore, expected, timeout)
	local deadline = os.clock() + (timeout
		or self.settings.timing.bankSettleTimeout
		or 3)
	repeat
		if self:isBanked(cashBefore, expected) then
			return true
		end
		task.wait(0.05)
	until os.clock() >= deadline
	return self:isBanked(cashBefore, expected)
end

-- One bank attempt. Writes the base position, waits for the payout, and
-- reports whether the loot is confirmed gone. `bounce` first steps a short
-- distance off the pad so a bank trigger that only runs on entry can fire
-- again. `queued` marks the deferred-collect path, where clearing the local
-- queue after an idle-at-base also means the money is safe.
function Core:attemptBank(expected, cashBefore, options)
	options = options or {}
	if self.stopped or self.state.aborted then
		return false
	end

	if options.bounce then
		local base = self.settings.finalCFrame
		local offset = self.settings.timing.bankBounceOffset or 16
		local away = base.Position + Vector3.new(offset, 0, 0)
		for _ = 1, 10 do
			if self.stopped or self.state.aborted then
				return false
			end
			local root = self:getRoot()
			if root then
				root.Position = away
			end
			task.wait()
		end
		task.wait(self.settings.timing.bankBouncePause or 0.15)
	end

	if not self:teleportToBase(options.label) then
		return false
	end

	-- teleportToBase's guard may have idled at the base because another
	-- player joined; that idle banks the bag and clears the queue.
	if options.queued and self:getPendingTotal() <= 0 then
		return true
	end

	task.wait(self:getCollectWait())
	self.state.midHeist = false

	if self:isDead() then
		self:rejoin()
		return false
	end

	if options.queued and self:getPendingTotal() <= 0 then
		return true
	end

	return self:waitForBank(cashBefore, expected)
end

function Core:getPendingTotal()
	return math.max(0, tonumber(self.state.pendingLoot) or 0)
end

-- The wallet's usable capacity, with a configurable safety margin so a late
-- payout cannot be truncated at the exact limit.
function Core:getWalletLimit()
	local heists = self.settings.heists or {}
	local capacity = tonumber(heists.walletCapacity) or 35000
	local safety = math.max(0, tonumber(heists.walletSafety) or 0)
	return math.max(0, capacity - safety)
end

-- A re-execution can start while the character still carries loot from the
-- previous run. Adopt that bag once so the wallet check and the per-heist
-- baseline do not treat it as this cycle's earnings.
function Core:syncPendingFromBag()
	if self.state.pendingKnown then
		return
	end
	self.state.pendingKnown = true
	local bagValue = self:getBagValue()
	if bagValue and bagValue > self:getPendingTotal() then
		self.state.pendingLoot = bagValue
	end
end

function Core:clearPendingLoot()
	self.state.pendingLoot = 0
	-- Re-check the live bag next time. If the HUD still shows the just-banked
	-- total for a frame, adopting it as the next baseline is safer than
	-- treating it as fresh loot and instantly completing the next heist.
	self.state.pendingKnown = false
end

-- Clear the abort flag and report whether the run can continue. Main calls
-- this both for the aborted robbery and for a robbery that an abort already
-- marked done, so the rest of the cycle never inherits the flag.
function Core:clearAbort()
	self.state.aborted = false
	self.state.abortReason = nil
	return not self.state.rejoining and not self.state.aborting and not self.stopped
end

-- Main uses this to tell "the heist was abandoned on purpose" apart from a
-- fatal failure. Returns true only when an abort was set and the run can
-- continue.
function Core:consumeAbort()
	if not self.state.aborted then
		return false
	end
	return self:clearAbort()
end

-- Loot earned in the current heist. The HUD can still show the previous
-- heist's amount when a new heist starts, so the first moments are spent
-- settling on a baseline: whatever the bag shows then is treated as stale and
-- only later growth (or a reset below the baseline) counts as this round's
-- loot. Deferred mode skips the settle wait because the queued total is the
-- exact baseline, and the earned delta (not the total bag) drives completion.
function Core:getHeistEarned()
	local watch = self.state.cashWatch
	if not watch then
		return 0
	end

	local maxTarget = self.shared.parseCash(watch.target) or 0
	local statsHud = self.shared.getStatsHud()
	local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
	local value
	if cashBagHud and cashBagHud.Visible then
		local label = self.shared.getCashLabel()
		value = label and self.shared.parseCash(label.Text) or nil
	end

	local now = os.clock()
	local settleTime = self.settings.timing.bagSettleTime or 1.5

	if not watch.settled then
		if now - (watch.startedAt or now) >= settleTime then
			watch.settled = true
			watch.bagStart = value
			watch.bagReset = false
			watch.earnedChangedAt = now
			watch.lastProgressAt = now
		end
		return 0, maxTarget, value, false
	end

	local earned = 0
	local fresh = false
	if value == nil or value <= 0 then
		-- The bag emptied (or is hidden). If it comes back already at the
		-- maximum it is this round's loot, not a stale baseline.
		watch.sawEmpty = true
	end
	if value then
		if watch.sawEmpty and maxTarget > 0 and value >= maxTarget
			and not watch.bagReset then
			watch.bagReset = true
			watch.bagStart = 0
			watch.earnedChangedAt = now
			watch.lastProgressAt = now
		elseif watch.bagStart and maxTarget > 0 and watch.bagStart >= maxTarget
			and value >= maxTarget and not watch.bagReset
			and (now - (watch.startedAt or now)) >= settleTime + 1 then
			-- The baseline itself was taken at the maximum (stale HUD from the
			-- previous, already banked heist). A bag still at the maximum after
			-- a volley or two is this round's full payout.
			watch.bagReset = true
			watch.bagStart = 0
			watch.earnedChangedAt = now
			watch.lastProgressAt = now
		end
		if watch.bagStart == nil then
			-- The bag was hidden when the baseline was taken. Its first
			-- visible value becomes the baseline; a stale bag must not count.
			watch.bagStart = value
			watch.earnedChangedAt = now
			watch.lastProgressAt = now
		elseif not watch.bagReset and value < watch.bagStart then
			-- A drop to near zero is a fresh round starting. A drop to
			-- another large amount is just the HUD switching to a different
			-- heist's stale bag, so move the baseline instead of counting it.
			local resetThreshold = math.max(100, maxTarget * 0.05)
			if value <= resetThreshold then
				watch.bagReset = true
			else
				watch.bagStart = value
				watch.earnedChangedAt = now
				watch.lastProgressAt = now
			end
		end

		if watch.bagReset then
			earned = value
			fresh = value > 0
		elseif watch.bagStart then
			earned = value - watch.bagStart
			fresh = value > watch.bagStart
		end
	end

	if earned < 0 then
		earned = 0
	end
	if maxTarget > 0 and earned > maxTarget then
		earned = maxTarget
	end

	return earned, maxTarget, value, fresh
end

-- True once this heist's bag has really reached its expected payout.
function Core:hasCash(targetText)
	local watch = self.state.cashWatch
	if not watch or watch.target ~= targetText then
		-- Deferred loot from earlier heists is still in the bag, so the total
		-- bag value can no longer answer this question.
		if self:isDeferCollect() and self:getPendingTotal() > 0 then
			return false
		end
		return self.shared.hasCash(targetText)
	end

	local earned, maxTarget, value, fresh = self:getHeistEarned()
	local baseTarget = self.shared.parseCash(watch.base or "") or maxTarget
	local now = os.clock()

	if earned > (watch.bestEarned or 0) then
		watch.bestEarned = earned
		watch.earnedChangedAt = now
		watch.lastProgressAt = now
	end

	local flat = now - (watch.earnedChangedAt or now)
	local timing = self.settings.timing

	-- In immediate mode the bag starts empty each round, so its total value
	-- is the round's loot. Deferred mode must use the earned delta because
	-- earlier heists' loot is still in the bag.
	local reached = earned
	if not self:isDeferCollect() and value then
		reached = value
	end

	-- This heist's payout must reach its known maximum (the game cannot pay
	-- more) and the bag must have grown since the baseline, so either a stale
	-- bag or loot queued by an earlier heist cannot complete this one. The
	-- maximum is definitive, so there is no confirm delay: the next check
	-- after the bag hits it starts the next heist immediately.
	if maxTarget > 0 and fresh and reached >= maxTarget then
		return true
	end

	-- Without VIP the round caps at the base payout. Collect it once the
	-- payout stops growing. Heists that must reach their full target
	-- (Jewelry) skip this shortcut because their loot restocks and can keep
	-- filling.
	if not watch.requireMax and baseTarget > 0 and fresh
		and reached >= baseTarget and flat >= (timing.baseCapTimeout or 2) then
		return true
	end

	-- Some heists can run out of loot before either cap. The game marks
	-- those bags "Robbery Success!" once every box is empty. Jewelry opts
	-- out (requireMax) because its boxes restock and the bag can still fill.
	if not watch.requireMax and (watch.bestEarned or 0) > 0 then
		local statsHud = self.shared.getStatsHud()
		local cashBagHud = statsHud and statsHud:FindFirstChild("CashBagHUD")
		local bagCash = cashBagHud and cashBagHud:FindFirstChild("Cash")
		local stolenLabel = bagCash and bagCash:FindFirstChild("CashStolen")
		local successText = stolenLabel and stolenLabel:IsA("TextLabel")
			and string.lower(stolenLabel.Text) or ""
		if string.find(successText, "success", 1, true) then
			return true
		end
	end

	return false
end

-- Mad City VIP (gamepass 1999880424) doubles every main-heist payout. The
-- target helper runs inside heist loops, so a yielding web call there would
-- add a round trip to every check; the answer is cached instead. It expires
-- after vip.refreshSeconds so a pass bought mid-run is picked up, and the
-- in-game purchase prompt updates it immediately. A failed lookup is not
-- cached, so the next heist retries it.
function Core:hasVIP()
	local vip = self.settings.vip or {}
	if vip.enabled == false then
		return false
	end
	if vip.override ~= nil then
		return vip.override == true
	end

	local now = os.clock()
	local refresh = tonumber(vip.refreshSeconds) or 300
	if self.state.vipOwned ~= nil and self.state.vipCheckedAt
		and (now - self.state.vipCheckedAt) < refresh then
		return self.state.vipOwned
	end

	local player = self.shared.getPlayer()
	local marketplace = self.services.marketplaceService
	if not player or not marketplace then
		return self.state.vipOwned == true
	end

	self:watchVIPPurchase()

	local gamepassId = tonumber(vip.gamepassId) or 1999880424
	for attempt = 1, 3 do
		local ok, owns = pcall(function()
			return marketplace:UserOwnsGamePassAsync(player.UserId, gamepassId)
		end)
		if ok then
			local previous = self.state.vipOwned
			self.state.vipOwned = owns == true
			self.state.vipCheckedAt = now
			if self.stats and previous ~= self.state.vipOwned then
				self.stats:recordEvent(self.state.vipOwned
					and "VIP gamepass owned - doubled payout targets"
					or "VIP gamepass not owned - base payout targets")
			end
			return self.state.vipOwned
		end
		if attempt < 3 then
			task.wait(0.5)
		end
	end

	-- The lookup failed. Keep the last known answer (or none) so the next
	-- heist retries instead of locking in a wrong value.
	warn("VIP gamepass check failed; using the last known payout targets")
	return self.state.vipOwned == true
end

-- A pass bought while the farm runs should apply without waiting for the
-- cache to expire. Connect once; the rejoin reloads the whole script.
function Core:watchVIPPurchase()
	if self.vipPurchaseConnection or not self.services.marketplaceService then
		return
	end

	local player = self.shared.getPlayer()
	local vip = self.settings.vip or {}
	local gamepassId = tonumber(vip.gamepassId) or 1999880424
	self.vipPurchaseConnection =
		self.services.marketplaceService.PromptGamePassPurchaseFinished:Connect(
			function(who, passId, purchased)
				if not purchased or who ~= player then
					return
				end
				if tonumber(passId) ~= gamepassId then
					return
				end
				self.state.vipOwned = true
				self.state.vipCheckedAt = os.clock()
				if self.stats then
					self.stats:recordEvent(
						"VIP gamepass purchased - doubled payout targets")
				end
			end
		)
end

-- Effective payout target for a robbery. VIP earns base x2, so the target is
-- computed from `baseTarget` instead of trusting a separately maintained
-- string. Without VIP (or with the pass disabled) the farm stops at the base
-- payout. Ship has no baseTarget because its payout is fixed and not affected
-- by the VIP bonus.
function Core:getHeistTarget(robbery)
	local base = robbery.baseTarget
	if not base then
		return robbery.targetCash
	end
	if not self:hasVIP() then
		return base
	end
	local baseValue = self.shared.parseCash(base)
	if baseValue and baseValue > 0 then
		return "$" .. self.shared.formatNumber(baseValue * 2)
	end
	return robbery.targetCash or base
end

-- True when the bag has shown no growth for `timeout` seconds, which means
-- the heist is still on the server's loot cooldown.
function Core:heistStalled(timeout)
	local watch = self.state.cashWatch
	if not watch then
		return false
	end
	return (os.clock() - (watch.lastProgressAt or watch.startedAt or os.clock())) >= timeout
end

-- Live round-trip time in seconds. Used to size the short waits that only
-- exist so the server sees the new position before the next teleport.
function Core:getPing()
	local now = os.clock()
	if self.pingCached and (now - self.pingCachedAt) < 1 then
		return self.pingCached
	end

	local ping
	local player = self.shared.getPlayer()
	if player and type(player.GetNetworkPing) == "function" then
		local ok, value = pcall(function()
			return player:GetNetworkPing()
		end)
		if ok and type(value) == "number" and value > 0 then
			ping = value > 5 and value / 1000 or value
		end
	end

	if not ping then
		local statsService = self.services.statsService
		if statsService then
			local ok, value = pcall(function()
				return statsService.Network.ServerStatsItem["Data Ping"]:GetValue()
			end)
			if ok and type(value) == "number" and value > 0 then
				ping = value > 5 and value / 1000 or value
			end
		end
	end

	ping = ping or 0.2
	self.pingCached = ping
	self.pingCachedAt = now
	return ping
end

-- The criminal base only needs the position to replicate once. One round trip
-- plus a small buffer is enough for the server to register and pay out.
function Core:getBaseWait()
	local timing = self.settings.timing
	local ping = self:getPing()
	return math.clamp(
		ping + (timing.baseWaitBuffer or 0.05),
		timing.baseWaitMin or 0.1,
		timing.baseWaitMax or 0.75
	)
end

-- Collecting is the only wait where a late packet costs the payout: the next
-- heist starts as soon as this returns. Give it a full round trip plus 300ms
-- instead of the shorter buffer used for parking and station waits.
function Core:getCollectWait()
	local timing = self.settings.timing
	return self:getPing() + (timing.collectWaitBuffer or 0.3)
end

-- Per-heist farm cap. The global maxFarmSeconds (or the caller's fallback)
-- remains the absolute safety cap; a named limit can only make it stricter.
-- Unknown names keep the fallback, so a new heist still has a cap.
function Core:getFarmTimeLimit(name, fallback)
	local timing = self.settings.timing or {}
	local limit = fallback or timing.maxFarmSeconds
	local limits = timing.heistTimeLimits
	local named = name and limits and tonumber(limits[name])
	if named and named > 0 and (not limit or named < limit) then
		limit = named
	end
	return limit
end

function Core:getInstancePosition(instance)
	return self.shared.getInstancePosition(instance)
end

function Core:findPrompt(container)
	return self.shared.findPrompt(container)
end

function Core:lockChecker(heistName, lockWhenMissing)
	return self.shared.createLockChecker(heistName, lockWhenMissing)
end

function Core:isDead()
	if self.state.switchingTeam or self.state.hiding then
		return false
	end

	local humanoid = self.shared.getHumanoid()
	if not humanoid then
		return false
	end
	return humanoid.Health <= 0 or humanoid:GetState() == Enum.HumanoidStateType.Dead
end

-- The server promotes a respawned Prisoners character back to Criminals once
-- it accepts the heist position. Both the team name and the two accepted team
-- colors are checked so a replication delay cannot hide the promotion.
function Core:isCriminal(player)
	player = player or self.shared.getPlayer()
	if not player then
		return false
	end

	local team = player.Team
	if team and team.Name == "Criminals" then
		return true
	end

	local color = player.TeamColor
	return color == BrickColor.new("Bright red")
		or color == BrickColor.new("Bright violet")
end

function Core:waitForCriminal(timeout)
	local deadline = os.clock()
		+ (timeout or self.settings.movement.respawnPromoteTimeout or 8)
	while os.clock() < deadline do
		if self:isCriminal() then
			return true
		end
		if self.stopped or self.state.aborted then
			return false
		end
		task.wait(0.05)
	end
	return self:isCriminal()
end

-- Criminals can no longer be selected directly. Switching to Prisoners is
-- accepted and forces a fresh respawn; the immediate heist teleport that
-- follows promotes the character to Criminals again.
function Core:setTeamToPrisoners()
	local replicatedStorage = self.services.replicatedStorage
	local remote = replicatedStorage:FindFirstChild("RemoteFunction") or replicatedStorage:WaitForChild("RemoteFunction", 15)
	if not remote or not remote:IsA("RemoteFunction") then
		warn("ReplicatedStorage.RemoteFunction not found")
		return false
	end

	local ok, err = pcall(function()
		remote:InvokeServer("SetTeam", "Prisoners")
	end)
	if not ok then
		warn("Failed to invoke SetTeam Prisoners:", tostring(err))
		return false
	end
	return true
end

-- Hold `position` with CFrame writes on every frame for `duration` seconds.
-- The character is re-read each frame because a team respawn can replace it
-- while the loop runs. renderStep selects RenderStepped (deprecated respawn
-- method) instead of the default Stepped (teleporter method).
function Core:spamCFrame(position, duration, renderStep)
	local player = self.shared.getPlayer()
	local runService = self.services.runService
	local target = CFrame.new(position)
	local elapsed = 0
	local connection

	local function update(dt)
		if self.stopped or self.state.aborted then
			if connection then
				connection:Disconnect()
			end
			return
		end

		elapsed += dt or 0
		local character = player and player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root then
			root.CFrame = target
		end

		if elapsed >= duration and connection then
			connection:Disconnect()
		end
	end

	if renderStep then
		connection = runService.RenderStepped:Connect(update)
	else
		connection = runService.Stepped:Connect(function(_, dt)
			update(dt)
		end)
	end

	-- The connection normally disconnects itself after `duration`. The
	-- deadline is a safety net for a paused or stalled frame loop.
	local deadline = os.clock() + duration + 3
	while connection.Connected and os.clock() < deadline do
		task.wait()
	end
	if connection.Connected then
		connection:Disconnect()
	end
	return not (self.stopped or self.state.aborted)
end

-- Alternate first-teleport method: step onto workspace.Teleporter1, wait for
-- the touch to process, then hold the destination for one round trip plus a
-- frame. Kept because it is bag-safe: it can answer a mid-farm correction
-- without respawning the character.
function Core:teleporterSpamTeleport(position)
	local movement = self.settings.movement
	local teleporterName = movement.teleporterName or "Teleporter1"
	local teleporter = self.services.workspace:FindFirstChild(teleporterName)
	local root = self:getRoot()
	if not teleporter or not teleporter:IsA("BasePart") or not root then
		warn("workspace." .. teleporterName .. " not found for the teleporter method")
		return false
	end

	root.CFrame = teleporter.CFrame
	-- The teleporter can rebuild the character (team change). Treat that
	-- window like a deliberate respawn so a transient Died event cannot
	-- trigger a rejoin.
	self.state.switchingTeam = true
	task.wait(movement.teleporterSettle or 0.3)
	local landed = self:spamCFrame(
		position,
		self:getPing() + (movement.teleporterSpamBuffer or 0.1),
		false
	)
	self.state.switchingTeam = false
	return landed
end

-- Primary first-teleport method: SetTeam("Prisoners") forces a respawn, then
-- the destination is held on RenderStepped for one round trip plus a frame
-- while the server rebuilds the character.
function Core:respawnSpamTeleport(position)
	local movement = self.settings.movement
	self.state.switchingTeam = true
	if not self:setTeamToPrisoners() then
		self.state.switchingTeam = false
		return false
	end

	local landed = self:spamCFrame(
		position,
		self:getPing() + (movement.respawnSpamBuffer or 0.2),
		true
	)
	self.state.switchingTeam = false
	return landed
end

-- Teleport used to answer a correction. The selected method is used, but a
-- SetTeam respawn destroys unbanked loot: when the bag has loot, keep the
-- same RenderStepped hold without the team switch instead.
function Core:recoveryTeleport(position)
	local movement = self.settings.movement
	if (movement.teleportMethod or "respawn") == "respawn" then
		if self:hasLootToLose() then
			return self:spamCFrame(
				position,
				self:getPing() + (movement.respawnSpamBuffer or 0.2),
				true
			)
		end
		return self:respawnSpamTeleport(position)
	end
	return self:teleporterSpamTeleport(position)
end

-- The first teleport of every heist uses the landing method selected by
-- movement.teleportMethod. Both methods write the destination on every frame
-- so the new character lands before server correction can pull it back. Main
-- heists require an empty bag because a respawn destroys unbanked loot. Mini
-- heists pass options.ignoreBag = true: their pickups are not turned in, so
-- only a non-zero queued total (main-heist loot) blocks the teleport.
function Core:respawnTeleport(destination, label, isLocked, options)
	if self.stopped or self.state.aborted then
		return false
	end
	if not self:guard(isLocked) then
		return false
	end

	local ignoreBag = type(options) == "table" and options.ignoreBag == true
	local landingHold = type(options) == "table" and tonumber(options.landingHold) or 0

	-- Queued main-heist loot is never sacrificed, even for a mini heist.
	if self:getPendingTotal() > 0 then
		return false
	end

	if not ignoreBag then
		if self:hasLootToLose() then
			return false
		end

		-- Catch a payout that replicated between the caller's check and now.
		task.wait(self.settings.movement.respawnSettle or 0.2)
		if self:hasLootToLose() then
			return false
		end
	end

	local position = destination
	if typeof(destination) == "CFrame" then
		position = destination.Position
	end
	if typeof(position) ~= "Vector3" then
		return false
	end

	if label then
		self:setStep(label)
	end
	self:cancelTween()
	self:releasePosition()

	local player = self.shared.getPlayer()
	local frames = math.max(
		1,
		math.floor(self.settings.movement.respawnTeleportFrames or 50)
	)

	-- One setting selects the landing method. "respawn" is the primary
	-- method; "teleporter" is the alternate bag-safe one.
	local method = self.settings.movement.teleportMethod or "respawn"
	local landed
	if method == "respawn" then
		landed = self:respawnSpamTeleport(position)
	else
		landed = self:teleporterSpamTeleport(position)
	end
	if not landed then
		return false
	end

	-- If the respawn completed after the loop, repeat a short frame-spam
	-- correction instead of leaving the character at the spawn point.
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not character or not character.Parent or not humanoid
		or humanoid.Health <= 0 or not root then
		return false
	end

	self:bindDeath()
	if label then
		self:setStep(label)
	end

	-- Mini heists move constantly, so they keep the frame-spam persist:
	-- the destination is written every frame through the promotion.
	if ignoreBag then
		if (root.Position - position).Magnitude > 8 then
			for _ = 1, 10 do
				character = player.Character
				root = character and character:FindFirstChild("HumanoidRootPart")
				if root then
					root.Position = position
				end
				task.wait()
			end
		end

		-- The server can correct the landing while the promotion replicates.
		-- Re-spam the destination after the promotion; if the correction still
		-- wins, report failure so the caller can fall back to normal travel.
		self:waitForCriminal()

		character = player.Character
		root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not character.Parent or not root then
			return false
		end
		if (root.Position - position).Magnitude > 8 then
			for _ = 1, frames do
				if self.stopped or self.state.aborted then
					break
				end
				character = player.Character
				root = character and character:FindFirstChild("HumanoidRootPart")
				if root then
					root.Position = position
				end
				task.wait()
			end
		end

		if landingHold > 0 then
			local holdDeadline = os.clock() + landingHold
			while os.clock() < holdDeadline do
				if self.stopped or self.state.aborted then
					break
				end
				character = player.Character
				root = character and character:FindFirstChild("HumanoidRootPart")
				if root then
					root.Position = position
				end
				task.wait()
			end
		end

		task.wait(self.settings.movement.respawnSettle or 0.2)
		character = player.Character
		root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or (root.Position - position).Magnitude > 8 then
			return false
		end
		return true
	end

	-- Main heists: one teleport with the selected method, then teleport back
	-- whenever the server pulls the character away. The position is only
	-- persisted once it actually holds.
	self:waitForCriminal()
	if not self:stableLanding(position, isLocked, landingHold) then
		return false
	end

	task.wait(self.settings.movement.respawnSettle or 0.2)
	character = player.Character
	root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or (root.Position - position).Magnitude > 8 then
		return false
	end
	return true
end

-- Main-heist landing stabilizer. After the one teleport the server can pull
-- the character back to the heist entrance; the position is checked every
-- frame and any correction is answered by re-running the teleport method
-- (never a raw CFrame write). The landing only counts as done once no
-- correction has happened for stableLandingHold seconds, and only then is the
-- position persisted. Mini heists keep the frame-spam path in respawnTeleport.
function Core:stableLanding(position, isLocked, persistTime)
	local movement = self.settings.movement
	local threshold = movement.stableLandingDistance or 8
	local holdTime = movement.stableLandingHold or 1.5
	local attempts = math.max(1, math.floor(movement.stableLandingAttempts or 10))
	local deadline = os.clock() + (movement.stableLandingTimeout or 12)
	local target = CFrame.new(position)
	local corrections = 0
	local stableSince = os.clock()

	if not self:getRoot() then
		return false
	end

	while os.clock() < deadline do
		if self.stopped or self.state.aborted or (isLocked and isLocked()) then
			return false
		end

		local current = self:getRoot()
		if not current then
			return false
		end

		if (current.Position - position).Magnitude > threshold then
			-- A correction landed. Answer it with the teleport method, which
			-- is what the server accepts, then restart the quiet window.
			corrections += 1
			if corrections > attempts then
				return false
			end
			if not self:recoveryTeleport(position) then
				return false
			end
			stableSince = os.clock()
		elseif (os.clock() - stableSince) >= holdTime then
			if corrections > 0 and self.stats then
				self.stats:recordEvent(
					"Landing stable after " .. corrections .. " correction(s)")
			end
			self:enforcePosition(target,
				math.max(tonumber(persistTime) or 0, movement.heistPersistTime or 1))
			return true
		end

		task.wait()
	end
	return false
end

function Core:getTeleportData()
	local character = self.shared.getCharacter()
	if character then
		local ok, pivot = pcall(function()
			return character:GetPivot()
		end)
		if ok and pivot then
			return pivot
		end
	end
	return self.settings.finalCFrame
end

-- Infinite Yield style rejoin: kick + Teleport when alone, otherwise rejoin
-- the exact same job. The first attempt is immediate; if it fails, the retry
-- loop keeps trying until a teleport starts.
function Core:rejoin(reason)
	-- A disconnect retry loop is already rejoining; an intentional rejoin
	-- arriving mid-outage must not mark the state or record a second rejoin.
	if self.state.rejoining or self.state.kickHandling then
		return
	end
	self.state.rejoining = true
	if self.stats then
		self.stats:recordRejoin(reason or "flow")
	end
	self.state.reconnectLabel = "Rejoining server"
	self:setStep("Rejoining server...")

	local rejoinSettings = self.settings.rejoin

	if rejoinSettings.queueHandler then
		local queueFn = getQueueTeleportFn()
		if queueFn then
			local handler = type(rejoinSettings.queueHandler) == "string" and rejoinSettings.queueHandler or [[
				local players = game:GetService("Players")
				local player = players.LocalPlayer
				local joinData = player:GetJoinData()
				local teleportData = joinData and joinData.TeleportData
				if typeof(teleportData) == "CFrame" then
					player.CharacterAdded:Wait()
					task.wait(0.2)
					if player.Character then
						player.Character:PivotTo(teleportData)
					end
				end
			]]
			pcall(queueFn, handler)
		else
			warn("Incompatible executor: missing queue_on_teleport / queueteleport")
		end
	end

	if self.stats then
		self.stats:flush()
	end

	-- The loop below suppresses the disconnect watcher for the whole retry
	-- sequence, so a failed teleport never falls through to the watcher.
	self:startReconnectLoop("rejoin", true)
end

-- One teleport request, run in its own thread so a request that hangs on a
-- dead connection cannot freeze the retry loop. Every attempt bumps a token;
-- a late result from an abandoned request is ignored.
function Core:startTeleportAttempt()
	local token = (self.state.teleportToken or 0) + 1
	self.state.teleportToken = token
	self.state.teleportFailed = false
	self.state.teleportStarted = false
	self.state.teleportError = nil
	self.state.teleporting = true

	local players = self.services.players
	local player = self.shared.getPlayer()
	local teleportService = self.services.teleportService
	local teleportData = self:getTeleportData()
	local alone = #players:GetPlayers() <= 1
	-- A same-job teleport keeps failing if the old server shut down while the
	-- client was disconnected. After a few tries, fall back to a fresh server
	-- so a dead job can never trap the retry loop.
	local usePlace = alone or (self.state.kickAttempts or 0) > 3

	task.spawn(function()
		local ok, err
		if usePlace then
			ok, err = pcall(function()
				teleportService:Teleport(game.PlaceId, player, teleportData)
			end)
		else
			ok, err = pcall(function()
				teleportService:TeleportToPlaceInstance(
					game.PlaceId,
					game.JobId,
					player,
					nil,
					teleportData
				)
			end)
		end

		if self.state.teleportToken ~= token then
			return
		end

		if ok then
			self.state.teleportStarted = true
		else
			self.state.teleportFailed = true
			self.state.teleportError = tostring(err)
		end
		self.state.teleporting = false
	end)
end

-- Retry a teleport until it starts. `kickMaxAttempts = 0` means retry forever,
-- which is what an unattended farm wants: a multi-minute internet outage just
-- leaves the loop retrying until the connection returns. Failures back off
-- from kickRetryDelay to kickMaxDelay, so a long outage stays responsive
-- without hammering the teleport endpoint.
function Core:startReconnectLoop(kind, kickFirst)
	if self.state.kickHandling then
		return
	end

	local rejoinSettings = self.settings.rejoin
	local maxAttempts = rejoinSettings.kickMaxAttempts or 0
	local retryDelay = rejoinSettings.kickRetryDelay or 0.5
	local maxDelay = rejoinSettings.kickMaxDelay or 4
	local timeout = rejoinSettings.kickTeleportTimeout or 12
	local leaveGrace = rejoinSettings.kickLeaveGrace or 5

	self.state.kickHandling = true
	self.state.kickAttempts = 0

	task.spawn(function()
		local attempt = 0
		local delay = retryDelay
		local firstDelay = rejoinSettings.kickFirstDelay or 0
		if firstDelay > 0 then
			task.wait(firstDelay)
		end

		while not self.stopped do
			if attempt > 0 then
				-- Sleep in small steps so a re-execution can stop the loop
				-- immediately instead of waiting out a long backoff.
				local slept = 0
				while slept < delay and not self.stopped do
					task.wait(0.25)
					slept += 0.25
				end
				delay = math.min(delay * 2, maxDelay)
			end
			if self.stopped then
				break
			end
			if maxAttempts > 0 and attempt >= maxAttempts then
				break
			end

			attempt += 1
			self.state.kickAttempts = attempt

			-- The Infinite Yield trick: kick first so the old "Rejoining..."
			-- prompt is replaced before the teleport. Only the first attempt
			-- needs it; later attempts are already on the error screen.
			if kickFirst and attempt == 1
				and #self.services.players:GetPlayers() <= 1 then
				pcall(function()
					self.shared.getPlayer():Kick("\nRejoining...")
				end)
				task.wait(0.3)
			end

			local suffix = maxAttempts > 0 and ("/" .. maxAttempts) or ""
			if kind == "rejoin" then
				self:setStep(string.format(
					"Rejoining server... (attempt %d%s)",
					attempt,
					suffix
				))
			else
				self:setStep(string.format(
					"%s - rejoining... (attempt %d%s)",
					self.state.reconnectLabel or "Reconnecting",
					attempt,
					suffix
				))
			end
			warn(string.format(
				"[Auto Robber] %s attempt %d%s",
				kind == "rejoin" and "Rejoin" or "Reconnect",
				attempt,
				maxAttempts > 0 and ("/" .. maxAttempts) or " (infinite)"
			))

			if self.stats then
				self.stats:recordReconnectAttempt(attempt, maxAttempts, kind)
			end

			self:startTeleportAttempt()

			-- A dead connection can leave the request pending forever. Wait
			-- for a result, then start the next attempt on timeout.
			local startedAt = os.clock()
			while not self.stopped
				and not self.state.teleportStarted
				and not self.state.teleportFailed
				and os.clock() - startedAt < timeout do
				task.wait(0.1)
			end

			local accepted = self.state.teleportStarted
				and not self.state.teleportFailed
			local timedOut = not self.state.teleportStarted
				and not self.state.teleportFailed

			if self.stats then
				self.stats:recordReconnectResult(accepted, kind)
			end

			if self.stopped then
				break
			end

			if accepted then
				-- The request was accepted. If it really starts, the client
				-- leaves and this thread dies with the process. If we are
				-- still here after the grace period, the request stalled.
				local leaveAt = os.clock()
				while not self.stopped
					and not self.state.teleportFailed
					and os.clock() - leaveAt < leaveGrace do
					task.wait(0.25)
				end
				if self.state.teleportFailed then
					warn("[Auto Robber] " .. kind .. " teleport failed after start: "
						.. tostring(self.state.teleportError))
				elseif not self.stopped then
					warn("[Auto Robber] " .. kind .. " teleport has not left yet; retrying")
				end
			elseif self.state.teleportFailed then
				warn("[Auto Robber] " .. kind .. " attempt failed: "
					.. tostring(self.state.teleportError))
			elseif timedOut then
				warn("[Auto Robber] " .. kind .. " attempt timed out; retrying")
			end

			-- Abandon any request that is still pending; its token no longer
			-- matches, so a late success or failure cannot affect the loop.
			self.state.teleporting = false
		end

		self.state.kickHandling = false
		if self.stopped then
			return
		end
		if maxAttempts > 0 and attempt >= maxAttempts then
			self:setStep("Reconnect failed - rejoin manually")
			warn("[Auto Robber] Automatic reconnect stopped after "
				.. tostring(attempt) .. " attempts")
		end
	end)
end

function Core:handleDisconnect(reason, code)
	if self.state.rejoining or self.state.teleporting then
		return
	end
	if self.state.kickHandling then
		return
	end

	local codeName = formatErrorName(code)
	local message = tostring(reason or ""):gsub("%s+", " "):sub(1, 200)
	if message == "" then
		message = codeName
	end

	self.state.reconnectLabel = describeDisconnect(code)
	self:setStep(self.state.reconnectLabel .. " - rejoining...")
	warn(string.format("[Auto Robber] Disconnect detected (%s): %s", codeName, message))

	if self.stats then
		self.stats:recordDisconnect(codeName, message, true)
		self.stats:flush()
	end

	-- The same retry loop as an intentional rejoin. It never gives up when
	-- kickMaxAttempts is 0, so a long outage simply keeps retrying.
	self:startReconnectLoop("disconnect", false)
end

function Core:watchForDisconnects()
	local guiService = self.services.guiService
	local coreGui = self.services.coreGui
	local teleportService = self.services.teleportService
	local player = self.shared.getPlayer()
	local lastHandledAt = 0

	local function handle(message)
		if self.state.rejoining or self.state.teleporting then
			return
		end

		local now = os.clock()
		if now - lastHandledAt < 2 then
			return
		end
		lastHandledAt = now

		-- A kick prompt (Error Code 267) is authoritative even if
		-- GuiService still reports an older, non-rejoinable code.
		local text = tostring(message or "")
		local kicked = string.find(text, "Error Code: 267", 1, true) ~= nil
			or string.find(string.lower(text), "kicked", 1, true) ~= nil

		local code = getDisconnectCode(guiService)
		if code and NO_REJOIN_ERRORS[code] and not kicked then
			self:setStep(describeDisconnect(code) .. " - rejoin manually")
			warn(string.format(
				"[Auto Robber] Disconnect will not be auto-rejoined (%s): %s",
				formatErrorName(code),
				tostring(message or "")
			))
			if self.stats then
				self.stats:recordDisconnect(formatErrorName(code), message, false)
				self.stats:flush()
			end
			return
		end

		self:handleDisconnect(message, code)
	end

	if guiService then
		local ok, err = pcall(function()
			guiService.ErrorMessageChanged:Connect(function(message)
				if type(message) == "string" and message ~= "" then
					handle(message)
				end
			end)
		end)
		if not ok then
			warn("[Auto Robber] Could not watch GuiService.ErrorMessageChanged: " .. tostring(err))
		end
	end

	task.spawn(function()
		local ok, err = pcall(function()
			local promptGui = coreGui:WaitForChild("RobloxPromptGui", 60)
			local overlay = promptGui and promptGui:WaitForChild("promptOverlay", 60)
			if not overlay then
				warn("[Auto Robber] RobloxPromptGui.promptOverlay not found")
				return
			end

			-- Read the message as soon as it exists. The label is often filled
			-- a frame after the prompt appears, so retry briefly.
			local function onPrompt(prompt)
				task.spawn(function()
					local deadline = os.clock() + 1
					while os.clock() < deadline do
						if prompt.Visible == false or prompt.Parent == nil then
							return
						end
						local message = readErrorPromptMessage(prompt)
						if message ~= "" then
							handle(message)
							return
						end
						task.wait(0.05)
					end
				end)
			end

			-- The ErrorPrompt instance is reused for later errors, so its
			-- text can change without a new DescendantAdded event.
			local watched = {}
			local function watchPrompt(prompt)
				if watched[prompt] then
					onPrompt(prompt)
					return
				end
				watched[prompt] = true
				onPrompt(prompt)
				local label = prompt:FindFirstChild("ErrorMessage", true)
				if label and label:IsA("TextLabel") then
					label:GetPropertyChangedSignal("Text"):Connect(function()
						if label.Text ~= "" and prompt.Visible ~= false then
							handle(label.Text)
						end
					end)
				end
			end

			overlay.DescendantAdded:Connect(function(descendant)
				if descendant.Name == "ErrorPrompt" then
					watchPrompt(descendant)
				end
			end)

			local existing = overlay:FindFirstChild("ErrorPrompt", true)
			if existing then
				watchPrompt(existing)
			end

			print("[Auto Robber] Disconnect watcher active")

			-- Poll as a backstop: a kick can be shown by reusing the prompt
			-- (text change only) or before the connections above are made.
			while not self.stopped do
				task.wait(0.1)
				local prompt = overlay:FindFirstChild("ErrorPrompt", true)
				if prompt and prompt.Visible ~= false then
					local message = readErrorPromptMessage(prompt)
					if message ~= "" then
						handle(message)
					end
				end
			end
		end)
		if not ok then
			warn("[Auto Robber] Disconnect prompt watcher failed: " .. tostring(err))
		end
	end)

	if teleportService then
		teleportService.TeleportInitFailed:Connect(function(failedPlayer, result, message)
			if failedPlayer ~= player then
				return
			end

			-- Record the failure for the retry loop. Do not clear the
			-- rejoining flag or stop here: the loop decides when to retry,
			-- and it keeps going until a teleport starts.
			self.state.teleporting = false
			self.state.teleportFailed = true
			self.state.teleportError = tostring(message)
			warn(string.format(
				"[Auto Robber] Teleport failed (%s): %s",
				tostring(result),
				tostring(message)
			))
		end)
	end
end

function Core:bindDeath()
	local player = self.shared.getPlayer()

	if self.deathConnection then
		self.deathConnection:Disconnect()
		self.deathConnection = nil
	end
	if self.characterAddedConnection then
		self.characterAddedConnection:Disconnect()
		self.characterAddedConnection = nil
	end

	local function hook(character)
		if not character then
			return
		end
		if self.deathConnection then
			self.deathConnection:Disconnect()
			self.deathConnection = nil
		end

		local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 30)
		if not humanoid then
			return
		end

		self.deathConnection = humanoid.Died:Connect(function()
			if self.state.hiding or self.state.switchingTeam then
				return
			end
			self:setStep("Died - rejoining...")
			self:rejoin("death")
		end)
	end

	hook(player.Character)
	self.characterAddedConnection = player.CharacterAdded:Connect(hook)
end

function Core:stop()
	self.stopped = true
	if self.cameraConnection then
		self.cameraConnection:Disconnect()
		self.cameraConnection = nil
	end
	if self.seasonRewardConnection then
		self.seasonRewardConnection:Disconnect()
		self.seasonRewardConnection = nil
	end
	if self.antiAfkConnection then
		pcall(function()
			self.antiAfkConnection:Disconnect()
		end)
		self.antiAfkConnection = nil
	end
	if self.vipPurchaseConnection then
		pcall(function()
			self.vipPurchaseConnection:Disconnect()
		end)
		self.vipPurchaseConnection = nil
	end

	-- A reload can stop a core while a noclip listener is still running.
	-- Disconnect every listener so the old core cannot keep the shared
	-- character non-collidable after the new one starts.
	for connection in pairs(self.noclipConnections) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	self.noclipConnections = {}
	self:cancelTween()
	self:releasePosition()
	self:setNoclip(false)

	-- Release the single-instance guard so a deliberate reload can start.
	_G.AR = nil
end

-- The join menu keeps the HUD hidden until Play is pressed. Enable the same
-- gameplay GUIs that UI_Mainmenu:Play() enables, so the farm HUD is visible.
function Core:enableGameplayHud()
	local player = self.services.players.LocalPlayer
	local playerGui = player and player:FindFirstChild("PlayerGui")
	if not playerGui then
		return
	end

	-- SeasonGUI is deliberately excluded: it is the full-screen season
	-- rewards page, and watchSeasonRewards keeps it closed.
	for _, name in ipairs({ "MainGUI", "MessageGUI", "MarkerGUI", "NewsGUI" }) do
		local gui = playerGui:FindFirstChild(name)
		if gui and gui:IsA("ScreenGui") and not gui.Enabled then
			gui.Enabled = true
		end
	end

	local blur = self.services.lighting:FindFirstChild("Blur")
	if blur and blur:IsA("BlurEffect") and blur.Size ~= 0 then
		blur.Size = 0
	end
end

-- Remove the join loadscreen and team-selection menu from this client. The
-- server's LoadingGUI is replicated to PlayerGui, so destroying the local copy
-- is enough to skip the fade without touching the server script. SpawnGUI is
-- detached instead of destroyed because other UI scripts still look it up.
function Core:clearJoinUi()
	local player = self.services.players.LocalPlayer
	local playerGui = player and player:FindFirstChild("PlayerGui")
	if not playerGui then
		return
	end

	local loading = playerGui:FindFirstChild("LoadingGUI")
	if loading then
		local frame = loading:FindFirstChild("LoadingFrame")
		local background = frame and frame:FindFirstChild("Background")
		if background then
			-- Satisfy UI_Mainmenu's "BackgroundTransparency >= 0.05" wait
			-- before the instance disappears.
			pcall(function()
				background.BackgroundTransparency = 1
			end)
		end
		pcall(function()
			loading:Destroy()
		end)
	end

	local spawnGui = playerGui:FindFirstChild("SpawnGUI")
	if spawnGui and spawnGui:IsA("ScreenGui") then
		if spawnGui.Enabled then
			spawnGui.Enabled = false
		end
		-- Detach it so UI_Mainmenu cannot show the menu again. Keep the
		-- instance alive for scripts that still hold a reference to it.
		if spawnGui.Parent then
			spawnGui.Parent = nil
		end
	end
end

function Core:skipIntro()
	if not self.skipIntroEnabled then
		return
	end

	local player = self.shared.getPlayer()
	local playerGui = player:WaitForChild("PlayerGui", 10)
	if not playerGui then
		return
	end

	self:clearJoinUi()
	self:enableGameplayHud()

	-- The menu script can disable the HUD during its startup even when it has
	-- not been replicated yet, so keep re-enabling it for a short window. The
	-- camera lock below applies this deadline every frame.
	local settings = self.settings.skipIntro or {}
	local seconds = tonumber(settings.hudSeconds) or 15
	self.skipIntroHudUntil = os.clock() + seconds

	-- The menu camera is a BindToRenderStep at Camera priority, so a plain
	-- CameraType change is not enough; unbind it here and in the camera lock.
	pcall(function()
		self.services.runService:UnbindFromRenderStep("MainMenuCamera")
	end)

	pcall(function()
		game:GetService("UserInputService").ModalEnabled = false
	end)
	pcall(function()
		self.services.guiService.SelectedObject = nil
	end)
end

-- The phone's Rewards button opens PlayerGui.SeasonGUI, a full-screen list
-- of every season/rank reward. Keep the page closed and hide the button so
-- it cannot cover the screen mid-run.
function Core:watchSeasonRewards()
	if not self.hideSeasonRewards and not self.hideSeasonRewardButton then
		return
	end

	local function enforce()
		if self.stopped then
			return
		end

		local player = self.services.players.LocalPlayer
		local playerGui = player and player:FindFirstChild("PlayerGui")
		if not playerGui then
			return
		end

		if self.hideSeasonRewards then
			local seasonGui = playerGui:FindFirstChild("SeasonGUI")
			if seasonGui then
				if seasonGui:IsA("ScreenGui") and seasonGui.Enabled then
					seasonGui.Enabled = false
				end
				local seasonHud = seasonGui:FindFirstChild("SeasonHUD")
				if seasonHud and seasonHud:IsA("GuiObject") and seasonHud.Visible then
					seasonHud.Visible = false
				end
			end
		end

		if self.hideSeasonRewardButton then
			local mainGui = playerGui:FindFirstChild("MainGUI")
			local phoneHud = mainGui and mainGui:FindFirstChild("PhoneHUD")
			local phone = phoneHud and phoneHud:FindFirstChild("Phone")
			local home = phone and phone:FindFirstChild("HomeScreen")
			local rewards = home and home:FindFirstChild("Rewards")
			if rewards and rewards:IsA("GuiObject") and rewards.Visible then
				rewards.Visible = false
			end
		end
	end

	enforce()
	self.seasonRewardConnection = self.services.runService.Heartbeat:Connect(enforce)
end

function Core:startCameraLock()
	if self.cameraConnection then
		self.cameraConnection:Disconnect()
		self.cameraConnection = nil
	end

	local function enforce()
		if self.stopped then
			return
		end

		if self.skipIntroEnabled then
			self:clearJoinUi()
			if os.clock() < self.skipIntroHudUntil then
				self:enableGameplayHud()
			end

			-- UI_Mainmenu re-binds this on join. Unbinding every frame keeps
			-- its Scriptable camera tour from overriding the gameplay camera.
			pcall(function()
				self.services.runService:UnbindFromRenderStep("MainMenuCamera")
			end)
		end

		local camera = self.services.workspace.CurrentCamera
		if not camera then
			return
		end

		local character = self.shared.getCharacter()
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if not humanoid then
			return
		end

		if camera.CameraType ~= Enum.CameraType.Custom then
			camera.CameraType = Enum.CameraType.Custom
		end
		if camera.CameraSubject ~= humanoid then
			camera.CameraSubject = humanoid
		end

		local player = self.services.players.LocalPlayer
		if player and humanoid.Health > 0 then
			local playerGui = player:FindFirstChild("PlayerGui")
			local spawnGui = playerGui and playerGui:FindFirstChild("SpawnGUI")
			if spawnGui and spawnGui:IsA("ScreenGui") and spawnGui.Enabled then
				spawnGui.Enabled = false
			end
		end
	end

	enforce()
	self.cameraConnection = self.services.runService.RenderStepped:Connect(enforce)

	if type(getgenv) == "function" then
		local ok, env = pcall(getgenv)
		if ok and type(env) == "table" then
			local previous = env.MadCityAutoRobberCameraConnection
			if previous and previous ~= self.cameraConnection and type(previous.Disconnect) == "function" then
				pcall(previous.Disconnect, previous)
			end
			env.MadCityAutoRobberCameraConnection = self.cameraConnection
		end
	end
end

function Core:switchTeam(label)
	if self.stopped then
		return nil
	end

	local player = self.shared.getPlayer()
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local previousCharacter = character
	local previousAlive = humanoid ~= nil and humanoid.Health > 0

	-- A living character can go straight to the heist. The robbery itself
	-- promotes the Prisoners team to Criminals, so no extra respawn is needed.
	if previousAlive and character and character.Parent and character:FindFirstChild("HumanoidRootPart") then
		self.state.switchingTeam = false
		self:bindDeath()
		if label then
			self:setStep(label)
		end
		return character
	end

	self:setStep("Switching team & respawning...")
	self.state.switchingTeam = true
	self:setTeamToPrisoners()

	local deadline = os.clock() + 12
	local retryAt = os.clock() + 6

	while os.clock() < deadline do
		player = self.shared.getPlayer()
		character = player.Character
		local currentHumanoid = character and character:FindFirstChildOfClass("Humanoid")
		local freshCharacter = character ~= previousCharacter or not previousAlive

		if character and character.Parent and freshCharacter
			and currentHumanoid
			and currentHumanoid.Health > 0
			and currentHumanoid:GetState() ~= Enum.HumanoidStateType.Dead
			and character:FindFirstChild("HumanoidRootPart") then
			break
		end

		if os.clock() >= retryAt then
			-- The first SetTeam did not register; retry once.
			self:setTeamToPrisoners()
			retryAt = os.clock() + 6
		end

		task.wait(0.05)
	end

	self.state.switchingTeam = false
	self:bindDeath()
	if label then
		self:setStep(label)
	end
	return player.Character
end

function Core:antiAfk()
	local virtualUser = self.services.virtualUser
	local ok, err = pcall(function()
		virtualUser:CaptureController()
		virtualUser:ClickButton2(Vector2.new())
	end)
	if not ok then
		warn("Anti-AFK nudge failed:", tostring(err))
	end
end

-- Roblox fires Idled after 20 minutes without local input. The VirtualUser
-- nudge resets that timer even while the character is farming and nobody is
-- touching the client. The periodic nudge in idleAtBase stays as a backup.
function Core:bindAntiAfk()
	if self.antiAfkConnection then
		return
	end
	local player = self.shared.getPlayer()
	if not player then
		return
	end
	self.antiAfkConnection = player.Idled:Connect(function()
		if not self.stopped then
			self:antiAfk()
		end
	end)
end

-- A tween left running during an abort would keep moving the character back
-- toward the heist. Cancel it before parking at the base.
function Core:cancelTween()
	local tween = self.activeTween
	self.activeTween = nil
	if tween then
		pcall(function()
			tween:Cancel()
		end)
	end
end

function Core:stopAllNoclip()
	for connection in pairs(self.noclipConnections) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	self.noclipConnections = {}
	self:setNoclip(false)
end

-- True when the character is close enough to the criminal base for the game
-- to bank the bag.
function Core:isAtBase()
	local root = self.shared.getRoot()
	if not root then
		return false
	end
	local base = self.settings.finalCFrame
	local snapDistance = self.settings.idle.snapDistance or 5
	return (root.Position - base.Position).Magnitude <= snapDistance
end

-- Park at the criminal base. Called once when an idle starts and again on
-- every idle tick so physics or server correction cannot leave the character
-- somewhere else while another player is in the server.
function Core:parkAtBase()
	local character = self.shared.getCharacter()
	if not character or not character.Parent then
		return
	end

	local root = character:FindFirstChild("HumanoidRootPart")
	if not root then
		return
	end

	local base = self.settings.finalCFrame
	local snapDistance = self.settings.idle.snapDistance or 5
	if (root.Position - base.Position).Magnitude > snapDistance then
		character:PivotTo(base)
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
	end

	-- Keep re-applying the exact base CFrame while idling. The timer is
	-- refreshed on every idle tick, so server correction cannot drift it.
	self:enforcePosition(base, self.settings.movement.teleportLockTime)
end

-- Direct frame-spam teleport to the collect position. This deliberately
-- avoids the Prisoners team switch and respawn used by travel: the character
-- is moved in place, then the base CFrame is locked through the collect wait.
function Core:teleportToBase(label)
	if label then
		self:setStep(label)
	end
	if not self:guard(nil) then
		return false
	end

	local base = self.settings.finalCFrame
	local position = base.Position
	local frames = math.max(
		1,
		math.floor(self.settings.movement.baseTeleportFrames or 50)
	)

	self:cancelTween()
	self:releasePosition()

	for _ = 1, frames do
		if self.stopped or self.state.aborted then
			return false
		end
		local character = self.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root then
			root.Position = position
		end
		task.wait()
	end

	local character = self.shared.getCharacter()
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not character or not root then
		warn("Character not found for base teleport")
		return false
	end
	if (root.Position - position).Magnitude > 8 then
		root.Position = position
		task.wait(0.1)
	end

	local hold = math.max(self:getCollectWait() + 0.25, 1)
	self:enforcePosition(base, hold)
	return true
end

-- Stop every movement writer and hold the character at the base until the
-- server is solo again. The heist loop is blocked inside this call, so
-- nothing can teleport the character back to the heist while it runs.
function Core:idleAtBase(isLocked, robberyName)
	if self.state.aborting then
		return false
	end

	self.state.aborting = true
	self.state.hiding = true
	self.state.midHeist = false

	self:releasePosition()
	self:cancelTween()
	self:parkAtBase()
	self:stopAllNoclip()

	self:setStep(robberyName and (robberyName .. " aborted - idling...")
		or "Player in server - idling...")
	-- No team switch here. The character is already alive and is held at the
	-- base by the CFrame lock; switching to Prisoners would force a respawn.
	task.wait(0.5)
	self:parkAtBase()
	task.wait(self:getBaseWait())

	if self.stats then
		self.stats:beginIdle()
	end

	local idleSettings = self.settings.idle
	local idleStart = os.clock()
	local lastNudge = os.clock()

	while not self.stopped and self.shared.hasOtherPlayers() do
		self:parkAtBase()

		if (os.clock() - lastNudge) >= idleSettings.antiAfkInterval then
			self:antiAfk()
			lastNudge = os.clock()
		end

		self:setStep(string.format(
			"%s (%ds)...",
			robberyName and (robberyName .. " aborted - idling")
				or "Player in server - idling",
			math.floor(os.clock() - idleStart)
		))

		task.wait(idleSettings.checkInterval)
	end

	if self.stats then
		self.stats:endIdle()
	end

	-- The idle park is the criminal-base collect point, so the game banks the
	-- whole bag while the character waits here. Drop the queued total before
	-- the cycle resumes; otherwise the next wallet check would flush an empty
	-- bag and waste a trip. Keep it when the character never made it to the
	-- base, so the next check still knows there is loot to bank.
	if self:isAtBase() then
		self:clearPendingLoot()
	end

	self.state.hiding = false
	self.state.aborting = false

	if self.stopped then
		return false
	end
	if isLocked and isLocked() then
		self:rejoin()
		return false
	end
	if self:isDead() then
		self:rejoin()
		return false
	end
	return true
end

-- A player joined while the bot was robbing: the heist is over. Mark it as
-- robbed so the cycle does not come back to it, then hold at the base until
-- the server is solo again. Any partial bag is abandoned; the game treats the
-- heist as collected, so it cannot be re-robbed until the next rejoin.
function Core:abortHeist(isLocked)
	if self.state.aborted or self.state.aborting then
		return false
	end

	local robberyName = self.state.currentRobbery
	self.state.aborted = true
	self.state.abortReason = "player"

	if robberyName then
		self:markRobberyDone(robberyName)
		if self.stats then
			self.stats:recordEvent(robberyName .. ": aborted (player joined), marked robbed")
		end
	end

	self.state.currentRobbery = nil
	self.state.robberyStartedAt = nil
	self.state.cashWatch = nil
	self.state.lastBagValue = nil

	self:idleAtBase(isLocked, robberyName)
	return false
end

function Core:waitForSolo(isLocked, resumeLabel)
	if self.stopped or self.state.aborted then
		return false
	end
	if not self.shared.hasOtherPlayers() then
		return true
	end

	-- Mid-heist: another player ends the heist instead of pausing it. Do not
	-- resume the farm after the server is solo again.
	if self.state.midHeist then
		return self:abortHeist(isLocked)
	end

	-- Between heists: park at the base and resume the current step.
	if not self:idleAtBase(isLocked, nil) then
		return false
	end
	if resumeLabel then
		self:setStep(resumeLabel)
	end
	return true
end

function Core:guardLock(isLocked)
	if isLocked and isLocked() then
		self:rejoin()
		return false
	end
	return true
end

function Core:guard(isLocked)
	if self.stopped or self.state.aborted then
		return false
	end
	if isLocked and not self:guardLock(isLocked) then
		return false
	end
	if self:isDead() then
		self:rejoin()
		return false
	end
	return self:waitForSolo(isLocked, self.stepText)
end

function Core:setNoclip(enabled)
	local character = self.shared.getCharacter()
	if not character then
		return
	end

	for _, descendant in ipairs(character:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.CanCollide = not enabled
		end
	end
end

-- Smooth tween used by Jewelry. options may include:
--   style/direction: easing names ("Sine", "InOut")
--   arcScale/arcMax: gentle vertical arc, as a fraction of the distance
--   noclip: disable collision for the glide and restore it afterwards
function Core:tweenTo(destination, speed, isLocked, options)
	if not self:guard(isLocked) then
		return false
	end

	options = options or {}
	speed = math.max(speed or self.settings.movement.boxTweenSpeed, 1)
	local root = self.shared.getRoot()
	if not root then
		return false
	end

	local startPosition = root.Position
	local distance = (destination - startPosition).Magnitude
	if distance < 0.5 then
		return true
	end

	local duration = distance / speed
	local direction = (destination - startPosition).Unit
	local flatDirection = Vector3.new(direction.X, 0, direction.Z)
	local lookDirection = flatDirection.Magnitude > 0.001 and flatDirection or nil

	local function cframeAt(position)
		if lookDirection then
			return CFrame.lookAt(position, position + lookDirection)
		end
		return CFrame.new(position)
	end

	local arcScale = tonumber(options.arcScale) or 0
	local arcHeight = 0
	if arcScale > 0 then
		arcHeight = distance * arcScale
		local arcMax = tonumber(options.arcMax)
		if arcMax and arcMax > 0 and arcHeight > arcMax then
			arcHeight = arcMax
		end
	end

	local style = options.style or "Linear"
	if type(style) == "string" then
		style = Enum.EasingStyle[style] or Enum.EasingStyle.Linear
	end
	local easingDirection = options.direction or "Out"
	if type(easingDirection) == "string" then
		easingDirection = Enum.EasingDirection[easingDirection]
			or Enum.EasingDirection.Out
	end

	local useNoclip = options.noclip == true
	if useNoclip then
		self:setNoclip(true)
	end

	local proxy = Instance.new("NumberValue")
	proxy.Value = 0

	local paused = false
	local connection = proxy.Changed:Connect(function(progress)
		if self.state.aborted then
			return
		end

		if (isLocked and isLocked()) or self:isDead() then
			self:rejoin()
			return
		end

		if self.shared.hasOtherPlayers() then
			paused = true
			return
		end

		paused = false
		local character = self.shared.getCharacter()
		local currentRoot = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not currentRoot then
			return
		end

		local position = startPosition:Lerp(destination, progress)
		if arcHeight > 0 then
			position += Vector3.new(0, arcHeight * math.sin(math.pi * progress), 0)
		end
		character:PivotTo(cframeAt(position))
	end)

	local tween = self.services.tweenService:Create(
		proxy,
		TweenInfo.new(duration, style, easingDirection),
		{ Value = 1 }
	)

	local function cleanup()
		connection:Disconnect()
		proxy:Destroy()
		if useNoclip then
			self:setNoclip(false)
		end
		self.activeTween = nil
	end

	tween:Play()
	self.activeTween = tween
	while tween.PlaybackState == Enum.PlaybackState.Playing do
		if self.state.aborted then
			tween:Cancel()
			cleanup()
			return false
		end

		if (isLocked and isLocked()) or self:isDead() then
			tween:Cancel()
			cleanup()
			self:rejoin()
			return false
		end

		if self.shared.hasOtherPlayers() then
			tween:Pause()
			if not self:waitForSolo(isLocked, self.stepText) then
				tween:Cancel()
				cleanup()
				return false
			end
			tween:Play()
		end

		self.services.runService.Heartbeat:Wait()
	end

	local character = self.shared.getCharacter()
	local currentRoot = character and character:FindFirstChild("HumanoidRootPart")
	if character and currentRoot and not paused and not self:isDead() then
		character:PivotTo(cframeAt(destination))
	end

	cleanup()
	if self.state.aborted then
		return false
	end
	return not paused and not self:isDead() and not (isLocked and isLocked())
end

-- A single PivotTo can be undone by server position correction or physics a
-- moment later. Re-applying the same CFrame on RunService.Stepped for a short
-- window makes travel, vent and collect teleports stick where they were sent.
function Core:enforcePosition(targetCFrame, duration)
	if not targetCFrame then
		return
	end

	self.positionLockCFrame = targetCFrame
	self.positionLockUntil = os.clock()
		+ math.max(duration or self.settings.movement.teleportLockTime or 0.6, 0.05)

	if self.positionLockConnection then
		return
	end

	local movement = self.settings.movement
	local threshold = movement.positionLockThreshold or 4
	local interval = movement.positionLockWriteInterval or 0.2

	self.positionLockConnection = self.services.runService.Stepped:Connect(function()
		local target = self.positionLockCFrame
		if self.stopped or not target or os.clock() > self.positionLockUntil then
			self:releasePosition()
			return
		end

		local character = self.shared.getCharacter()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not character or not root then
			return
		end

		-- Keep the character still, but never answer a correction with a raw
		-- CFrame write: the server rejects those and rubber-bands the
		-- character back. Recover with the teleport method instead, one
		-- recovery at a time, and never while a proximity hold, tween, or team
		-- switch is in progress: moving the character cancels the hold.
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		if (root.Position - target.Position).Magnitude <= threshold then
			self.positionLockStableAt = os.clock()
			return
		end
		if self.state.recovering or self.state.holdingPrompt
			or self.activeTween or self.state.switchingTeam then
			return
		end
		local now = os.clock()
		if now - (self.positionLockLastWrite or 0) < interval then
			return
		end
		-- Bounded recoveries: a server that keeps pulling cannot make the
		-- method run forever. The budget refills after a stable period.
		local maxRecoveries = movement.positionLockMaxRecoveries or 3
		if (self.positionLockRecoveries or 0) >= maxRecoveries then
			if now - (self.positionLockStableAt or 0) < 3 then
				return
			end
			self.positionLockRecoveries = 0
		end
		self.positionLockLastWrite = now
		self.positionLockRecoveries = (self.positionLockRecoveries or 0) + 1
		self.state.recovering = true
		local position = target.Position
		task.spawn(function()
			self:recoveryTeleport(position)
			self.state.recovering = false
		end)
	end)
end

function Core:releasePosition()
	if self.positionLockConnection then
		self.positionLockConnection:Disconnect()
		self.positionLockConnection = nil
	end
	self.positionLockCFrame = nil
	self.positionLockUntil = 0
	self.positionLockLastWrite = nil
	self.positionLockRecoveries = 0
	self.positionLockStableAt = 0
end

-- Pin the character to the heist's payout spot. Bank, Casino, and Club fill
-- the bag only while the player stays on the marked position, so keep
-- re-applying it for the whole farm instead of letting gravity or the game
-- drag the character away after the short teleport lock.
function Core:holdPosition(cframe)
	if not cframe then
		return
	end
	self:enforcePosition(cframe, self.settings.timing.maxFarmSeconds or 120)
end

function Core:pivot(targetCFrame, isLocked, label)
	if label then
		self:setStep(label)
	end
	if not self:guard(isLocked) then
		return false
	end

	local character = self.shared.getCharacter()
	if not character then
		warn("Character not found for teleport")
		return false
	end

	character:PivotTo(targetCFrame)
	self:enforcePosition(targetCFrame)
	return true
end

function Core:waitGuarded(seconds, isLocked, label)
	if label then
		self:setStep(label)
	end

	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		if not self:guard(isLocked) then
			return false
		end
		task.wait(0.05)
	end
	return true
end

function Core:waitForGame()
	self:setStep("Waiting for game & character...")
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end

	local player = self.shared.getPlayer()
	while not player.Character or not player.Character.Parent do
		player.CharacterAdded:Wait()
		task.wait(0.1)
	end

	local character = player.Character
	local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 30)
	local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 30)

	while not humanoid or not root or humanoid.Health <= 0 do
		task.wait(0.1)
		character = player.Character
		if not character or not character.Parent then
			player.CharacterAdded:Wait()
			character = player.Character
		end
		humanoid = character and character:FindFirstChildOfClass("Humanoid")
		root = character and character:FindFirstChild("HumanoidRootPart")
	end

	local workspace = self.services.workspace
	if not workspace.CurrentCamera then
		workspace:GetPropertyChangedSignal("CurrentCamera"):Wait()
	end

	task.wait(0.1)
end

function Core:createPlayerListOverlay()
	local shared = self.shared
	local coreGui = shared.services.coreGui
	local players = self.services.players

	local existing = coreGui:FindFirstChild("HeistPlayerListOverlay")
	if existing then
		existing:Destroy()
	end

	local playerGui = shared.getPlayer():FindFirstChild("PlayerGui")
	if playerGui and playerGui:FindFirstChild("HeistPlayerListOverlay") then
		playerGui.HeistPlayerListOverlay:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "HeistPlayerListOverlay"
	gui.DisplayOrder = 2147483647
	attachOverlay(shared, gui)

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.Position = UDim2.new(0, 12, 0.5, 64)
	panel.Size = UDim2.new(0, 235, 0, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	panel.BackgroundTransparency = 0.2
	panel.BorderSizePixel = 0
	panel.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = panel

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 8)
	padding.PaddingBottom = UDim.new(0, 8)
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 3)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.LayoutOrder = 1
	title.Size = UDim2.new(1, 0, 0, 18)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 13
	title.TextColor3 = Color3.fromRGB(220, 225, 235)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "Players (0)"
	title.Parent = panel

	local list = Instance.new("ScrollingFrame")
	list.Name = "List"
	list.LayoutOrder = 2
	list.Size = UDim2.new(1, 0, 0, 0)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = Color3.fromRGB(90, 95, 110)
	list.ScrollingDirection = Enum.ScrollingDirection.Y
	list.Parent = panel

	local listLayout = Instance.new("UIListLayout")
	listLayout.Padding = UDim.new(0, 2)
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Parent = list

	local rows = {}
	local rowHeight = 18
	local maxListHeight = 150

	local function teamColor(player)
		local team = player.Team
		if team then
			local ok, brickColor = pcall(function()
				return team.TeamColor
			end)
			if ok and brickColor then
				local okColor, color = pcall(function()
					return brickColor.Color
				end)
				if okColor and color then
					return color
				end
			end
		end
		return Color3.fromRGB(200, 205, 215)
	end

	local function ensureRow(player)
		local row = rows[player]
		if row and row.Parent then
			return row
		end

		row = Instance.new("TextLabel")
		row.Name = "Player"
		row.Size = UDim2.new(1, -6, 0, rowHeight)
		row.BackgroundTransparency = 1
		row.Font = Enum.Font.GothamMedium
		row.TextSize = 13
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.TextTruncate = Enum.TextTruncate.AtEnd
		row.Text = player.Name
		row.TextColor3 = teamColor(player)
		row.Parent = list

		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(255, 255, 255)
		stroke.Transparency = 0.8
		stroke.Thickness = 1
		stroke.Parent = row

		rows[player] = row
		return row
	end

	local function refresh()
		local listPlayers = players:GetPlayers()
		table.sort(listPlayers, function(a, b)
			return string.lower(a.Name) < string.lower(b.Name)
		end)

		local seen = {}
		for index, player in ipairs(listPlayers) do
			seen[player] = true
			local row = ensureRow(player)
			row.LayoutOrder = index
			row.Text = player.Name
			row.TextColor3 = teamColor(player)
		end

		for player, row in pairs(rows) do
			if not seen[player] then
				row:Destroy()
				rows[player] = nil
			end
		end

		title.Text = "Players (" .. #listPlayers .. ")"
		local height = math.min(#listPlayers * (rowHeight + 2), maxListHeight)
		list.Size = UDim2.new(1, 0, 0, height)
	end

	refresh()

	task.spawn(function()
		while true do
			if not gui.Parent then
				attachOverlay(shared, gui)
			end
			refresh()
			task.wait(0.5)
		end
	end)
end

function Core:createSessionOverlay()
	local shared = self.shared
	local coreGui = shared.services.coreGui

	local existing = coreGui:FindFirstChild("HeistSessionOverlay")
	if existing then
		existing:Destroy()
	end

	local playerGui = shared.getPlayer():FindFirstChild("PlayerGui")
	if playerGui and playerGui:FindFirstChild("HeistSessionOverlay") then
		playerGui.HeistSessionOverlay:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "HeistSessionOverlay"
	gui.DisplayOrder = 2147483647
	attachOverlay(shared, gui)

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(1, 0.5)
	panel.Position = UDim2.new(1, -12, 0.5, 0)
	panel.Size = UDim2.new(0, 270, 0, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	panel.BackgroundTransparency = 0.2
	panel.BorderSizePixel = 0
	panel.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = panel

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 9)
	padding.PaddingBottom = UDim.new(0, 9)
	padding.PaddingLeft = UDim.new(0, 11)
	padding.PaddingRight = UDim.new(0, 11)
	padding.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 2)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	local order = 0
	local function nextOrder()
		order += 1
		return order
	end

	local function divider()
		local line = Instance.new("Frame")
		line.Name = "Divider"
		line.LayoutOrder = nextOrder()
		line.Size = UDim2.new(1, 0, 0, 1)
		line.BackgroundColor3 = Color3.fromRGB(60, 62, 72)
		line.BackgroundTransparency = 0.25
		line.BorderSizePixel = 0
		line.Parent = panel
		return line
	end

	local function header(text)
		local label = Instance.new("TextLabel")
		label.Name = "Header"
		label.LayoutOrder = nextOrder()
		label.Size = UDim2.new(1, 0, 0, 15)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.GothamBold
		label.TextSize = 11
		label.TextColor3 = Color3.fromRGB(135, 140, 160)
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.Text = text
		label.Parent = panel
		return label
	end

	local function row(name, valueColor)
		local rowFrame = Instance.new("Frame")
		rowFrame.Name = name
		rowFrame.LayoutOrder = nextOrder()
		rowFrame.Size = UDim2.new(1, 0, 0, 16)
		rowFrame.BackgroundTransparency = 1
		rowFrame.Parent = panel

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Size = UDim2.new(0.52, 0, 1, 0)
		nameLabel.BackgroundTransparency = 1
		nameLabel.Font = Enum.Font.GothamMedium
		nameLabel.TextSize = 12
		nameLabel.TextColor3 = Color3.fromRGB(185, 190, 205)
		nameLabel.TextXAlignment = Enum.TextXAlignment.Left
		nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
		nameLabel.Text = name
		nameLabel.Parent = rowFrame

		local valueLabel = Instance.new("TextLabel")
		valueLabel.Size = UDim2.new(0.48, 0, 1, 0)
		valueLabel.Position = UDim2.new(0.52, 0, 0, 0)
		valueLabel.BackgroundTransparency = 1
		valueLabel.Font = Enum.Font.GothamSemibold
		valueLabel.TextSize = 12
		valueLabel.TextColor3 = valueColor or Color3.fromRGB(220, 225, 235)
		valueLabel.TextXAlignment = Enum.TextXAlignment.Right
		valueLabel.TextTruncate = Enum.TextTruncate.AtEnd
		valueLabel.Text = "..."
		valueLabel.Parent = rowFrame

		return rowFrame, valueLabel, nameLabel
	end

	local titleFrame = Instance.new("Frame")
	titleFrame.Name = "Title"
	titleFrame.LayoutOrder = nextOrder()
	titleFrame.Size = UDim2.new(1, 0, 0, 20)
	titleFrame.BackgroundTransparency = 1
	titleFrame.Parent = panel

	local titleLabel = Instance.new("TextLabel")
	titleLabel.Size = UDim2.new(0.6, 0, 1, 0)
	titleLabel.BackgroundTransparency = 1
	titleLabel.Font = Enum.Font.GothamBold
	titleLabel.TextSize = 13
	titleLabel.TextColor3 = Color3.fromRGB(175, 170, 255)
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.Text = "SESSION"
	titleLabel.Parent = titleFrame

	local ageLabel = Instance.new("TextLabel")
	ageLabel.Size = UDim2.new(0.4, 0, 1, 0)
	ageLabel.Position = UDim2.new(0.6, 0, 0, 0)
	ageLabel.BackgroundTransparency = 1
	ageLabel.Font = Enum.Font.GothamMedium
	ageLabel.TextSize = 11
	ageLabel.TextColor3 = Color3.fromRGB(140, 145, 165)
	ageLabel.TextXAlignment = Enum.TextXAlignment.Right
	ageLabel.Text = "0s"
	ageLabel.Parent = titleFrame

	divider()

	local _, earnedValue = row("Earned", Color3.fromRGB(120, 240, 150))
	local netRow, netValue = row("Net", Color3.fromRGB(120, 240, 150))
	local _, sessionRateValue = row("Per hour", Color3.fromRGB(120, 240, 150))
	local farmRateRow, farmRateValue = row("Farm /hr", Color3.fromRGB(150, 230, 170))
	local averageRow, averageValue = row("Avg / server", Color3.fromRGB(150, 230, 170))
	local serverCountRow, serverCountValue = row("Servers")
	local bestRow, bestValue, bestName = row("Best server", Color3.fromRGB(235, 210, 125))

	divider()
	local serverHeader = header("THIS SERVER (#1)")
	local _, serverCashValue = row("Cash", Color3.fromRGB(120, 240, 150))
	local _, serverRateValue = row("Per hour", Color3.fromRGB(120, 240, 150))
	local serverFarmRow, serverFarmValue = row("Farm /hr", Color3.fromRGB(150, 230, 170))

	divider()
	header("HEISTS")
	local _, heistCountValue = row("Completed")
	local _, heistCashValue = row("Cash", Color3.fromRGB(235, 210, 125))
	local heistFailRow, heistFailValue = row("Failed", Color3.fromRGB(235, 145, 145))

	divider()
	header("TIME")
	local _, runtimeValue = row("Runtime")
	local offlineRow, offlineValue = row("Offline")
	local _, idleValue = row("Idle")

	local function money(value)
		value = math.max(0, math.floor((tonumber(value) or 0) + 0.5))
		return "$" .. shared.formatNumber(value)
	end

	local function signedMoney(value)
		value = math.floor((tonumber(value) or 0) + 0.5)
		local sign = value < 0 and "-" or ""
		return sign .. "$" .. shared.formatNumber(math.abs(value))
	end

	local function duration(seconds)
		seconds = math.max(0, math.floor(tonumber(seconds) or 0))
		local days = math.floor(seconds / 86400)
		local hours = math.floor((seconds % 86400) / 3600)
		local minutes = math.floor((seconds % 3600) / 60)
		local secs = seconds % 60
		if days > 0 then
			return string.format("%dd %dh %dm", days, hours, minutes)
		elseif hours > 0 then
			return string.format("%dh %dm %ds", hours, minutes, secs)
		elseif minutes > 0 then
			return string.format("%dm %ds", minutes, secs)
		end
		return string.format("%ds", secs)
	end

	local function update(snapshot)
		if not gui.Parent then
			attachOverlay(shared, gui)
		end

		local earned = tonumber(snapshot.sessionCashGained) or 0
		local cashLost = tonumber(snapshot.sessionCashLost) or 0
		local runtime = tonumber(snapshot.sessionRuntime) or 0
		local idle = tonumber(snapshot.sessionIdleSeconds) or 0
		local offline = tonumber(snapshot.sessionOfflineSeconds) or 0
		local servers = tonumber(snapshot.sessionServers) or 1
		local failures = tonumber(snapshot.sessionRobberyFailures) or 0
		local serverIdle = tonumber(snapshot.serverIdleSeconds) or 0
		local bestNumber = tonumber(snapshot.sessionBestServerNumber) or 0
		local bestCash = tonumber(snapshot.sessionBestServerCash) or 0

		ageLabel.Text = duration(snapshot.sessionWallSeconds)
		earnedValue.Text = money(earned)
		netRow.Visible = cashLost >= 1
		netValue.Text = signedMoney(earned - cashLost)
		sessionRateValue.Text = money(snapshot.sessionCashPerHour)
		farmRateRow.Visible = idle >= 60
		farmRateValue.Text = money(snapshot.sessionFarmingPerHour)
		averageRow.Visible = servers > 1
		averageValue.Text = money(snapshot.sessionCashPerServer)
		serverCountRow.Visible = servers > 1
		serverCountValue.Text = tostring(servers)
		bestRow.Visible = servers > 1
		bestName.Text = bestNumber > 0 and string.format("Best (#%d)", bestNumber) or "Best server"
		bestValue.Text = money(bestCash)

		serverHeader.Text = string.format(
			"THIS SERVER (#%d)",
			tonumber(snapshot.serverNumber) or 1
		)
		serverCashValue.Text = money(snapshot.serverCash)
		serverRateValue.Text = money(snapshot.serverCashPerHour)
		serverFarmRow.Visible = serverIdle >= 60
		serverFarmValue.Text = money(snapshot.serverFarmingPerHour)

		heistCountValue.Text = tostring(tonumber(snapshot.sessionRobberies) or 0)
		heistCashValue.Text = money(snapshot.sessionRobberyCash)
		heistFailRow.Visible = failures > 0
		heistFailValue.Text = tostring(failures)

		runtimeValue.Text = duration(runtime)
		offlineRow.Visible = offline >= 30
		offlineValue.Text = duration(offline)
		idleValue.Text = string.format(
			"%s (%.1f%%)",
			duration(idle),
			tonumber(snapshot.sessionIdlePercent) or 0
		)
	end

	return update
end

function Core:createOverlay()
	local shared = self.shared
	local coreGui = shared.services.coreGui

	local existing = coreGui:FindFirstChild("HeistStatsOverlay")
	if existing then
		existing:Destroy()
	end

	local playerGui = shared.getPlayer():FindFirstChild("PlayerGui")
	if playerGui and playerGui:FindFirstChild("HeistStatsOverlay") then
		playerGui.HeistStatsOverlay:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "HeistStatsOverlay"
	gui.DisplayOrder = 2147483647
	attachOverlay(shared, gui)

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(0, 0.5)
	frame.Position = UDim2.new(0, 12, 0.5, 0)
	frame.Size = UDim2.new(0, 235, 0, 0)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	frame.BackgroundTransparency = 0.2
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = frame

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 8)
	padding.PaddingBottom = UDim.new(0, 8)
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = frame

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame

	local function makeLabel(name, order, color)
		local label = Instance.new("TextLabel")
		label.Name = name
		label.LayoutOrder = order
		label.Size = UDim2.new(1, 0, 0, 20)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.GothamSemibold
		label.TextSize = 14
		label.TextColor3 = color
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextTruncate = Enum.TextTruncate.AtEnd
		label.Text = name .. ": ..."
		label.Parent = frame
		return label
	end

	local cashLabel = makeLabel("Cash", 1, Color3.fromRGB(120, 240, 150))
	local levelLabel = makeLabel("Level", 2, Color3.fromRGB(140, 195, 255))
	local xpLabel = makeLabel("XP", 3, Color3.fromRGB(235, 210, 125))
	local stepLabel = makeLabel("Step", 4, Color3.fromRGB(220, 225, 235))
	stepLabel.Text = "Step: " .. self.stepText
	self.stepLabel = stepLabel

	local sessionOverlay
	local sessionOk, sessionErr = pcall(function()
		sessionOverlay = self:createSessionOverlay()
	end)
	if not sessionOk then
		warn("[Auto Robber] Session overlay failed: " .. tostring(sessionErr))
	end

	local lastSnapshotUpdate = 0
	local sessionOverlayBroken = false
	task.spawn(function()
		while true do
			if not gui.Parent then
				attachOverlay(shared, gui)
			end

			local statsHud = shared.getStatsHud()
			local cashText = readHudText(function() return statsHud.CashHUD.Cash.Amount end)
			local levelText = readHudText(function() return statsHud.LevelHUD.Level.Level end)
			local xpText = readHudText(function() return statsHud.LevelHUD.Bar.Title end)

			cashLabel.Text = "Cash: " .. shared.formatCash(cashText)
			levelLabel.Text = "Level: " .. levelText
			xpLabel.Text = "XP: " .. xpText
			stepLabel.Text = "Step: " .. self.stepText

			local now = os.clock()
			if self.stats and (now - lastSnapshotUpdate) >= 1 then
				lastSnapshotUpdate = now
				local ok, snapshot = pcall(function()
					return self.stats:getSnapshot()
				end)
				if ok and type(snapshot) == "table" and sessionOverlay and not sessionOverlayBroken then
					local updateOk, updateErr = pcall(sessionOverlay, snapshot)
					if not updateOk then
						sessionOverlayBroken = true
						warn("[Auto Robber] Session overlay update failed: " .. tostring(updateErr))
					end
				end
			end

			task.wait(0.25)
		end
	end)

	local playerListOk, playerListErr = pcall(self.createPlayerListOverlay, self)
	if not playerListOk then
		warn("[Auto Robber] Player list overlay failed: " .. tostring(playerListErr))
	end

	if self.performance and type(self.performance.attach) == "function" then
		local ok, err = pcall(self.performance.attach, self)
		if not ok then
			warn("[Auto Robber] Performance boost failed: " .. tostring(err))
		end
	end
end

function Core:startNoclip(isLocked)
	local connection = self.services.runService.Stepped:Connect(function()
		if not self.shared.hasOtherPlayers() and not self:isDead() and not (isLocked and isLocked()) then
			self:setNoclip(true)
		end
	end)
	self.noclipConnections[connection] = true
	return connection
end

function Core:stopNoclip(connection)
	if connection then
		connection:Disconnect()
		self.noclipConnections[connection] = nil
	end
	self:setNoclip(false)
end

function Core:runCashLoop(targetText, isLocked, name, baseTargetText, options)
	local display = name or targetText
	local start = os.clock()
	local appearTimeout = self.settings.timing.bagAppearTimeout
	local farmLimit = self:getFarmTimeLimit(display)
	while not self.stopped and not self.state.aborted and not self:hasCash(targetText) do
		-- Optional caller watcher (for example the Ship departure monitor).
		-- Stop the farm as soon as it reports the heist can no longer pay.
		if options and options.shouldStop and options.shouldStop() then
			return options.stopOutcome or "stopped"
		end

		if (isLocked and isLocked()) or self:isDead() then
			self:rejoin()
			return "fail"
		end

		if self.shared.hasOtherPlayers() then
			if not self:waitForSolo(isLocked, "Robbing (" .. targetText .. ")") then
				return "fail"
			end
		end

		if (isLocked and isLocked()) or self:isDead() then
			self:rejoin()
			return "fail"
		end

		-- The bag has shown no growth: this heist is still on the server's
		-- loot cooldown. Skip it instead of waiting the full farm timeout.
		if appearTimeout and self:heistStalled(appearTimeout) then
			warn("No cash progress for " .. display .. " - skipping")
			if self.stats then
				self.stats:recordEvent("No loot at " .. display .. " (cooldown, skipped)")
			end
			return "timeout"
		end

		if farmLimit and (os.clock() - start) >= farmLimit then
			warn(string.format(
				"Reached %s farm limit (%ss) - collecting partial bag",
				display,
				tostring(farmLimit)
			))
			if self.stats then
				self.stats:recordEvent(string.format(
					"%s farm limit reached (%ss, skipped)",
					display,
					tostring(farmLimit)
				))
			end
			return "timeout"
		end

		-- Tight poll: a completed bag should hand off to the next heist on
		-- the next frame, not up to 50ms later.
		task.wait(0.02)
	end
	if self.stopped or self.state.aborted then
		return "fail"
	end
	return "target"
end

function Core:waitForCash(targetText, isLocked, label, name, baseTargetText, options)
	if isLocked and not self:guardLock(isLocked) then
		return false
	end
	if self.state.aborted then
		return false
	end

	self:setStep(label or ("Robbing (" .. targetText .. ")"))
	local noclipConnection = self:startNoclip(isLocked)

	-- The heist fills the bag only while the player stays on the payout
	-- spot. Keep the character there for the whole farm.
	local root = self.shared.getRoot()
	if root then
		self:holdPosition(root.CFrame)
	end

	self.state.midHeist = true
	local outcome = self:runCashLoop(targetText, isLocked, name, baseTargetText, options)
	self.state.midHeist = false

	self:stopNoclip(noclipConnection)

	if outcome == "fail" then
		return false, outcome
	end
	local success = not self:isDead() and not (isLocked and isLocked())
	return success, outcome
end

function Core:travel(destination, isLocked, label)
	if not self:guard(isLocked) then
		return false
	end

	-- First heist teleport: use the SetTeam("Prisoners") respawn race. The
	-- respawn destroys the bag, so bank any leftover loot first. If banking
	-- or the respawn fails, fall back to the normal travel path.
	if self.settings.movement.respawnTeleport ~= false then
		local safe = not self:hasLootToLose()
		if not safe then
			if self.stats then
				self.stats:recordEvent("Banking loot before respawn teleport")
			end
			safe = self:flushCollect("Banking loot before respawn...")
			if not safe and not self.state.aborted and not self.state.rejoining
				and not self:isDead() then
				safe = self:flushCollect("Retrying bank before respawn...")
			end
			safe = safe and not self:hasLootToLose()
		end

		if safe and self:respawnTeleport(destination, label, isLocked, {
			landingHold = self.settings.movement.respawnLandingHold or 0.8,
		}) then
			self.state.midHeist = true
			return true
		end

		if not self:guard(isLocked) then
			return false
		end
	end

	self:switchTeam(label)
	if not self:guard(isLocked) then
		return false
	end

	self:setNoclip(true)
	local success = self:pivot(CFrame.new(destination), isLocked, label)
	self:setNoclip(false)

	if not success then
		return false
	end

	self.state.midHeist = true
	return true
end

-- Queue this heist's loot instead of making a base trip. The loot is already
-- in the bag, so stats are recorded now; the actual bank happens when the
-- wallet would overflow or at the end of the cycle.
function Core:queueCollect(robberyName)
	local watch = self.state.cashWatch
	local earned = watch and watch.bestEarned or 0
	local current = self:getHeistEarned()
	if current > earned then
		earned = current
	end

	local maxTarget = watch and self.shared.parseCash(watch.target) or 0
	if maxTarget > 0 and earned > maxTarget then
		earned = maxTarget
	end
	if earned < 0 then
		earned = 0
	end

	local duration = self.state.robberyStartedAt
		and (os.clock() - self.state.robberyStartedAt)
		or 0

	self.state.pendingLoot = self:getPendingTotal() + earned
	self.state.pendingKnown = true

	self.lastCollectEarned = earned
	self.lastCollectHadProgress = earned > 0

	if self.stats and earned > 0 then
		self.stats:recordRobbery(robberyName, earned, duration)
	end

	if robberyName then
		self:markRobberyDone(robberyName)
	end

	self.state.midHeist = false
	self.state.currentRobbery = nil
	self.state.robberyStartedAt = nil
	self.state.cashWatch = nil
	self.state.lastBagValue = nil

	self:setStep(string.format(
		"%s loot queued ($%s pending)",
		robberyName or "Heist",
		self.shared.formatNumber(self.state.pendingLoot)
	))
	return true
end

-- Bank the queued loot in one base trip. The base auto-collects the whole
-- bag when the character is parked on finalCFrame, so deferred mode needs
-- only the wallet-overflow trip and the final trip.
function Core:flushCollect(label)
	if self.state.aborted then
		return false
	end

	self:syncPendingFromBag()
	local pending = self:getPendingTotal()
	if pending <= 0 then
		return true
	end

	local cashBefore
	if self.stats then
		self.stats:updateCash()
		cashBefore = self.stats:getCash()
	end

	local stepLabel = label or ("Collecting $"
		.. self.shared.formatNumber(pending) .. " loot...")
	local attempts = math.max(1, math.floor(self.settings.timing.bankAttempts or 3))
	local collected = false

	for attempt = 1, attempts do
		local attemptLabel = attempt == 1
			and stepLabel
			or ("Retrying collect (" .. attempt .. "/" .. attempts .. ")...")
		collected = self:attemptBank(pending, cashBefore, {
			label = attemptLabel,
			bounce = attempt > 1,
			queued = true,
		})
		if collected then
			break
		end
		if self.state.aborted or self.state.rejoining or self:isDead() then
			break
		end
		-- An idle-at-base may have banked the bag while the attempt waited.
		if self:getPendingTotal() <= 0 then
			collected = true
			break
		end
	end

	if not collected then
		local bagValue = self:getBagValue() or 0
		self.state.pendingLoot = math.max(self:getPendingTotal(), bagValue)
		self.state.pendingKnown = true
		if self.stats then
			self.stats:recordEvent("Collect incomplete ($"
				.. self.shared.formatNumber(self.state.pendingLoot)
				.. " still in bag)")
		end
		return false
	end

	if self.stats then
		self.stats:updateCash()
		local cash = self.stats:getCash()
		if cashBefore and cash and cash > cashBefore then
			local paid = cash - cashBefore
			-- A short payout means the bag was capped or a packet was late.
			-- The per-heist loot was already recorded; this is diagnostics.
			if paid + 1 < pending then
				self.stats:recordEvent(string.format(
					"Collect: paid %s of %s queued",
					"$" .. self.shared.formatNumber(paid),
					"$" .. self.shared.formatNumber(pending)
				))
			end
		end
	end

	self:clearPendingLoot()
	self:setStep("Collected $" .. self.shared.formatNumber(pending) .. " loot")
	return true
end

-- Called before each heist. When the queued bag plus this heist's maximum
-- payout would overflow the wallet, bank first. This is the only mid-cycle
-- base trip; everything else waits for the final collect.
function Core:prepareForHeist(name, targetText)
	if not self:isDeferCollect() then
		return true
	end

	self:syncPendingFromBag()
	local pending = self:getPendingTotal()
	if pending <= 0 then
		return true
	end

	local target = self.shared.parseCash(targetText) or 0
	local limit = self:getWalletLimit()
	if pending + target <= limit then
		return true
	end

	if self.stats then
		self.stats:recordEvent(string.format(
			"%s: wallet needs room (%s + %s > %s)",
			tostring(name or "Heist"),
			"$" .. self.shared.formatNumber(pending),
			"$" .. self.shared.formatNumber(target),
			"$" .. self.shared.formatNumber(limit)
		))
	end

	local label = "Wallet limit - collecting $"
		.. self.shared.formatNumber(pending) .. "..."
	local collected = self:flushCollect(label)
	if not collected and not self.state.aborted and not self.state.rejoining
		and self:getPendingTotal() > 0 then
		collected = self:flushCollect("Retrying collect...")
	end
	return collected
end

function Core:collect(label)
	if self.state.aborted then
		return false
	end

	local robberyName = self.state.currentRobbery
	if not robberyName and label then
		robberyName = label:match("Collecting (%a+) cash")
	end

	if self:isDeferCollect() then
		return self:queueCollect(robberyName)
	end

	-- Snapshot the loot earned and the total cash right before the collect
	-- teleport. The cash increase across the wait is this heist's real
	-- payout; a payout from the previous heist that landed late is already
	-- part of the snapshot and cannot be counted twice.
	local watch = self.state.cashWatch
	local bagEarned = watch and watch.bestEarned or 0
	local earnedBefore, maxTarget, bagValue, bagFresh = self:getHeistEarned()

	-- A fresh bag already sitting at the heist's known maximum is a full
	-- payout even when the total cash HUD has not caught up yet.
	if maxTarget and maxTarget > 0 and bagFresh and bagValue and bagValue >= maxTarget then
		earnedBefore = maxTarget
	end

	local cashBefore
	if self.stats then
		self.stats:updateCash()
		cashBefore = self.stats:getCash()
	end

	-- What this bank should pay: the earned delta, the known max payout, or
	-- the live bag value. Used to confirm the payout even when the bag HUD
	-- stays visible with a stale amount after the wallet was credited.
	local expected = earnedBefore
	if maxTarget and maxTarget > 0 and bagFresh and bagValue and bagValue >= maxTarget then
		expected = maxTarget
	end
	if expected <= 0 and bagValue and bagValue > 0 then
		expected = bagValue
	end

	local attempts = math.max(1, math.floor(self.settings.timing.bankAttempts or 3))
	local collected = false

	for attempt = 1, attempts do
		local attemptLabel = attempt == 1
			and label
			or ("Retrying collect (" .. attempt .. "/" .. attempts .. ")...")
		collected = self:attemptBank(expected, cashBefore, {
			label = attemptLabel,
			bounce = attempt > 1,
		})
		if collected then
			break
		end
		if self.state.aborted or self.state.rejoining or self:isDead() then
			break
		end
	end

	if not collected then
		local remaining = self:getBagValue() or 0
		self.state.pendingLoot = math.max(self:getPendingTotal(), remaining)
		self.state.pendingKnown = true
		if self.stats then
			self.stats:recordRobberyFailure(robberyName, "collect incomplete")
		end
		return false
	end

	local earned = earnedBefore
	if self.stats then
		self.stats:updateCash()
		local cash = self.stats:getCash()
		if cashBefore and cash and cash > cashBefore then
			earned = math.max(earned, cash - cashBefore)
		end
	end

	if maxTarget and maxTarget > 0 and earned > maxTarget then
		earned = maxTarget
	end

	self.lastCollectEarned = earned
	self.lastCollectHadProgress = (bagEarned > 0) or (earnedBefore > 0)

	if self.stats and earned > 0 then
		local duration = self.state.robberyStartedAt
			and (os.clock() - self.state.robberyStartedAt)
			or 0
		self.stats:recordRobbery(robberyName, earned, duration)
	end

	self:clearPendingLoot()

	if robberyName then
		self:markRobberyDone(robberyName)
	end

	self.state.currentRobbery = nil
	self.state.robberyStartedAt = nil
	self.state.cashWatch = nil
	self.state.lastBagValue = nil
	return true
end

function Core:start()
	if self.stopped then
		return
	end
	self:skipIntro()
	self:watchSeasonRewards()
	self:startCameraLock()
	self:watchForDisconnects()
	self:waitForGame()
	self:bindAntiAfk()
	self:createOverlay()
	self:bindDeath()
end

return Core
