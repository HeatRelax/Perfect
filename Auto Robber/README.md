# Mad City Auto Robber

## Layout

```
Main.lua                  entry point (the executor only loads this)
src/
  Shared.lua              services, settings, game primitives, cash formatting
  Core.lua                flow engine (travel, guards, idling, HUD, rejoin, disconnect recovery)
  Stats.lua               runtime stats and local persistence
  Performance.lua         automatic performance boost (3D rendering stays on)
  robberies/
    Jewelry.lua
    Club.lua
    Ship.lua
    Casino.lua
    Bank.lua
    MiniHeists.lua        cash pickups and custom-prompt objects
```

## HUD

The left panel shows live cash, level, XP, and the current step. Cash is
expanded and comma-formatted, so both `$10342575` and `$10M` display as an
exact amount such as `$10,342,575`. It uses the total balance
(`CashHUD.Cash.Amount`); robbery completion watches the cash bag
(`CashBagHUD.Cash.Amount`) while it is visible.

A second panel on the middle-right tracks the current session:

- `SESSION` header — wall-clock age since the session started. This includes
  offline gaps between executions.
- `Earned` — gross cash gained during the session.
- `Net` — gross gains minus detected losses; shown after a loss.
- `Per hour` — session cash divided by script runtime.
- `Farm /hr` — session cash divided by productive time (runtime minus idle);
  shown after a minute of idle time.
- `Avg / server` — session cash divided by servers visited; shown after a hop.
- `Servers` / `Best (#N)` — servers visited and the best single-server total;
  shown after a hop.
- `THIS SERVER (#N)` — cash, hourly rate, and (after a minute of idle) farming
  rate for the current server.
- `HEISTS` — main robberies completed, their cash, and failures (shown after a
  failure).
- `TIME` — `Runtime` (time the script ran), `Offline` (the gap between
  executions, shown after 30 seconds), and `Idle` (time waiting in-server,
  with its share of runtime).

`Runtime` excludes offline gaps; the session age in the header includes them.
Rates use runtime, while `Farm /hr` excludes idle time.

Below the left panel, a player list shows every player in the server. Each
name is colored with that player's team color; players without a team appear
gray. The list updates automatically as players join, leave, or change teams.

## Season rewards

The phone's `Rewards` button normally opens `PlayerGui.SeasonGUI`, a
full-screen list of every season/rank reward. The Auto Robber keeps
`SeasonGUI` disabled and `SeasonHUD` hidden, and hides the phone's
`HomeScreen.Rewards` button so the page cannot cover the screen. The phone's
team-change screen is untouched. Settings live in
`Shared.settings.seasonRewards`:

- `hideUi` (true) — keep `SeasonGUI` closed.
- `hidePhoneButton` (true) — hide the phone's `Rewards` button.

## Camera, loadscreen, and team switching

The join loadscreen (`PlayerGui.LoadingGUI`) and the team-selection menu
(`PlayerGui.SpawnGUI`, driven by `StarterPlayerScripts.UI.UI_Mainmenu`) are
removed on the client as soon as the Auto Robber starts. The menu's
`MainMenuCamera` render step is unbound every frame, the camera is locked to
your character's humanoid, and the gameplay HUD (`MainGUI`, `MessageGUI`,
`MarkerGUI`, `SeasonGUI`, `NewsGUI`) is re-enabled for the first
`skipIntro.hudSeconds` seconds so the menu script cannot leave it hidden.
The phone's team-change screen is untouched.

Settings live in `Shared.settings.skipIntro`:

- `enabled` (true) — remove the loadscreen/team menu and restore the HUD.
- `hudSeconds` (15) — how long to keep re-enabling the HUD after join.

Every heist's first teleport uses the landing method selected by
`movement.teleportMethod`:

- `"respawn"` (default) — call
  `ReplicatedStorage.RemoteFunction:InvokeServer("SetTeam", "Prisoners")` to
  force a fresh respawn, then hold the destination on `RunService.RenderStepped`
  for the ping plus `movement.respawnSpamBuffer` (0.2s).
- `"teleporter"` (alternate) — set the root to `workspace.Teleporter1`'s CFrame
  (`movement.teleporterName`), wait `movement.teleporterSettle` (0.3s) for the
  touch to process, then hold the destination with `CFrame` writes on
  `RunService.Stepped` for the live ping plus `movement.teleporterSpamBuffer`
  (0.1s), disconnecting when the duration is reached.

Both implementations stay in `Core` (`respawnSpamTeleport` and
`teleporterSpamTeleport`); switching is a one-line change to `teleportMethod`.
Corrections use `core:recoveryTeleport()`: the selected method, except that a
SetTeam respawn is skipped while the bag holds loot (it would destroy it), and
the same RenderStepped hold runs without the team switch instead.
After either method the server promotes the character back to Criminals within
about two seconds. Mini heists then keep the frame-spam persist (they move
constantly). Main-heist travel instead uses `core:stableLanding()`: one
teleport, then the position is checked every frame; any correction (tpback) is
answered by re-running the teleport method itself, and the landing is only
accepted after `stableLandingHold` (1.5s) with no correction (capped by
`stableLandingAttempts`/`stableLandingTimeout`). Only then is the position
persisted with the position lock for at least `heistPersistTime` (1s), and the
event log notes `Landing stable after N correction(s)`. If it never
stabilizes, the call reports failure so the caller can fall back to normal
travel. For main heists the method only runs when the bag is empty;
`core:travel` banks any leftover loot first and falls back to the normal
teleport if banking or the teleport fails. Mini heists do not turn their
pickups in, so they use it on every teleport and pass `ignoreBag = true`;
queued main-heist loot still blocks it, and the sweep never makes a base trip
of its own (the next main heist banks the queue before its respawn).

The collect/bank teleport is the same 50-frame position spam at
`settings.finalCFrame` (2023, 26, 424), but without a team switch, so banking
never respawns the character or destroys the bag.

The Jewelry farm's very first approach to the boxes is the one exception: it
uses the first-teleport method, because a normal in-store entry gets pulled back
to the store front by server correction. That placement pass fires no box
events; `STATIONS` repeats the first point, so the next visit immediately runs
the normal firing pass from the same spot. If queued loot blocks the teleport,
it falls back to a no-fire pivot/tween placement.

Banking is confirmed by either signal: the live bag HUD clearing, or the wallet
crediting this bank's expected payout. The bag HUD can stay visible with the
old amount long after the wallet was paid, so `flushCollect` and `collect` make
up to `timing.bankAttempts` (3) attempts: re-spam the base, poll for
`bankSettleTimeout` (3s), then for the retries step `bankBounceOffset` (16)
studs off the pad and back so an entry-triggered bank runs again. The Main
failure and final-collect loops keep retrying at the base instead of ending
the cycle with loot still queued.

Robbery cash targets. VIP is detected from gamepass `1999880424`; owners earn
double and use the doubled target, while everyone else stops at the base
payout the game actually grants:

| Robbery | VIP target (2x) | Base target |
| --- | --- | --- |
| Bank | `$6000` | `$3000` |
| Casino | `$8000` | `$4000` |
| Club | `$12000` | `$6000` |
| Jewelry | `$10000` | `$5000` |
| Ship | `$4000` (fixed) | `$4000` (fixed) |

The Ship payout is fixed at `$4000`; it is not affected by the VIP bonus.
VIP ownership is checked with `MarketplaceService:UserOwnsGamePassAsync` and
cached for `vip.refreshSeconds` (300s), so a pass bought while farming is picked
up without a rejoin; a purchase made through the in-game prompt updates the
cache immediately. If the lookup fails, the last known answer is kept and the
next heist retries; a non-VIP never waits for money the game will not pay.
`vip.override` (`nil`) can force the VIP branch on or off for testing.

By default `Shared.settings.skipCasino = true` leaves Casino out of the cycle.
It pays `$8,000` but takes about 42s on the live server (`~$190/s`), below the
rest of the cycle, so that time is better spent starting a fresh server.
`Shared.settings.skipBank = true` also leaves Bank out: it pays `$6,000` but
averages about 38s (`~$158/s`), the lowest rate of the remaining heists. Set
either flag to `false` to restore that heist.

Every heist banks its bag immediately after the round, so the default is
immediate mode (`Shared.settings.heists.deferCollect = false`). A robbery only
counts loot that belongs to its own round: after arriving, the script waits
`bagSettleTime` (1.5s) for the bag HUD to stop showing the previous heist's
amount, treats whatever it shows as the stale baseline, and checks the total
bag value against the target. A round only completes when this heist's earned
delta (current bag minus baseline) reaches its known maximum (the game can
never pay more than the doubled target) and the bag has grown since the
baseline. If the HUD drops to near zero, a fresh round started and its value is
this round's loot; a drop to another large amount is just a different heist's
stale bag, so the baseline moves instead.

Deferred mode (`deferCollect = true`) is still available and keeps the old
queue-everything behavior, but it must not be combined with the first-teleport
method unless the bag is empty. The teleport checks the bag itself and banks
first whenever necessary.
Jewelry keeps farming through empty periods: when every box is broken, the
script keeps scanning until the store restocks, then continues firing. It only
collects once the bag reaches the full target (or the Jewelry farm cap is
hit), so the `Robbery Success!` label no longer ends a round early. The event
log reports `Jewelry: boxes empty, waiting for restock` and
`Jewelry: boxes restocked, resuming` when that happens.

Each robbery defines its `baseTarget` (and `targetCash` for reference).
`Core:getHeistTarget` returns `base x2` only when gamepass `1999880424` is
owned; otherwise it returns the base target, so a non-VIP round completes at
the real cap instead of waiting for impossible money. The doubled target is
definitive and completes on the next check with no confirm delay. The base-cap
shortcut only applies while waiting for a target higher than the base: when
this heist's earned delta reaches `baseTarget` and stays flat for
`baseCapTimeout` (2s), the round is complete. Jewelry sets `requireMax` and
always waits for its effective target, because its boxes restock and the bag
can keep filling.

Two timers keep depleted servers from wasting a full farm cycle:

- `bagAppearTimeout` (10s): if the bag has not grown at all, the robbery is
  still on the server's loot cooldown, so it is skipped and the next robbery
  starts.
- `heistTimeLimits`: the per-heist farm caps. Jewelry normally fills in about
  10s and caps at 13s; Club, Bank, Casino, and Ship average 38-41s and cap at
  50s. A heist that hits its cap stops farming, logs a skip, and queues the
  partial bag through the normal `collect` path. `maxFarmSeconds` (120s) and
  `jewelryMaxFarmSeconds` (180s) remain as absolute fallbacks.

Skips are recorded in the event log, for example
`No loot at Club (cooldown, skipped)` or
`Club farm limit reached (50s, skipped)`.

## Cycle

1. Sweep the mini heists once, before Jewelry. Mini-heist pickups are not
   turned in, so the sweep does not make a bank trip.
2. Run `robberyOrder` (Jewelry, Club, Ship; Casino and Bank are skipped by
   default), skipping heists that are already done or not available. Every
   heist banks at `2023, 26, 424` before the next heist starts.
3. Sweep the mini heists once more after the last heist.
4. Make one final safety bank if any loot remains.
5. Rejoin for a fresh server.

## Per-heist banking and loot safety

Every heist ends with `core:collect`, which frame-spams the collect position
`settings.finalCFrame` (2023, 26, 424) for `movement.baseTeleportFrames` (50)
frames, waits `core:getCollectWait()` (live ping + 300ms), and then waits for
the live bag HUD to clear before returning. No `SetTeam` is used, so banking
never respawns the character.

The next heist's first teleport rebuilds the character. `core:travel` therefore
checks `core:hasLootToLose()` (queued total plus the live bag) before using the
first-teleport method. If anything is still in the bag, it banks first; if
banking fails, it falls back to the normal teleport instead of risking the
loot.
`core:flushCollect` and `core:collect` both refuse to clear the queue until
the bank is confirmed: `core:waitForBank()` accepts either an empty bag HUD or
a wallet increase matching the expected payout, so a lagging bag HUD or a
missed pad landing cannot strand the cycle.

The mini-heist sweeps use the same first-teleport method on every teleport, not
just the first. Their pickups are not turned in, so the sweep skips the bank
trip; the bag value they leave behind is banked by the next main heist's
pre-teleport check. Two consecutive teleport failures disable the method for the
rest of the run and fall back to normal pivots. Queued main-heist loot still
blocks it and is banked before the sweep continues.

Settings:

- `heists.deferCollect` (false) — queue loot across heists instead of banking
  after each one. The respawn race still refuses to run with a non-empty bag.
- `heists.walletCapacity` (35000) — the game's wallet limit.
- `heists.walletSafety` (1000) — headroom kept below the limit.
- `movement.respawnTeleport` (true) — enable the first-teleport method.
- `movement.teleportMethod` ("respawn") — `"respawn"` is the primary SetTeam
  method; `"teleporter"` is the alternate. Both stay implemented.
- `movement.teleporterName` ("Teleporter1") — the part stepped onto first.
- `movement.teleporterSettle` (0.3s) — wait after stepping onto the part.
- `movement.teleporterSpamBuffer` (0.1s) — added to the ping for the Stepped
  hold.
- `movement.respawnSpamBuffer` (0.2s) — added to the ping for the
  RenderStepped hold.
- `movement.respawnTeleportFrames` (50) — position writes in the mini-heist
  post-landing correction passes.
- `movement.stableLandingDistance` (8) — max studs from the destination to
  count as landed.
- `movement.stableLandingHold` (1.5s) — quiet window with no correction before
  a main-heist landing is accepted.
- `movement.stableLandingAttempts` (10) — correction (tpback) cap before giving
  up.
- `movement.stableLandingTimeout` (12s) — overall landing wait cap.
- `movement.heistPersistTime` (1s) — minimum position-lock time after a stable
  main-heist landing.
- `movement.baseTeleportFrames` (50) — position writes per bank.
- `miniHeists.respawnEveryTeleport` (true) — teleport on every mini-heist
  move. Set to `false` to use it only on the first move of a sweep.
- `vip.enabled` (true) — check the VIP gamepass.
- `vip.gamepassId` (1999880424) — the VIP gamepass; owning it doubles the
  main-heist targets. Without it the base targets are used.
- `vip.refreshSeconds` (300) — how long a VIP lookup stays cached.
- `vip.override` (nil) — force VIP on (`true`) or off (`false`) for testing.

## Anti-AFK

`Core:bindAntiAfk()` connects `Players.LocalPlayer.Idled` and runs the
standard `VirtualUser:CaptureController()` plus
`VirtualUser:ClickButton2(Vector2.new())` nudge, the same hook the reference
anti-AFK uses. Roblox fires `Idled` after 20 minutes without local input; the
nudge resets that timer, so a farming character is not kicked for idling. The
connection is removed in `Core:stop()`.

`idleAtBase` also runs the same nudge every `settings.idle.antiAfkInterval`
(60s) as a backup while another player is in the server and the bot is parked
at the base.

## Bank, Club, Ship, and Casino farm spots

These heists fill the bag automatically while the character stands on the
marked payout spot. After the teleport, `core:waitForCash` calls
`core:holdPosition(root.CFrame)`, which re-applies the position on every
`RunService.Stepped` frame for the whole farm, so gravity, physics, or server
position correction cannot drag the character off the spot.

Casino and Bank are skipped by default (`skipCasino = true`,
`skipBank = true`). When Casino is enabled, it is the only one that needs an
action: the four levers must be pushed to open the vault. The script fires
them every `timing.leverRefire` (0.5s) until the bag starts growing, then
stops and lets the game fill the bag. Bank, Club, and Ship do no actions at
all: the character stays put until the bag reaches its determined amount, then
the loot is banked at `2023, 26, 424` before the next heist.

## Ship

`workspace.CargoBoat.ShipBody` must be docked at
`2501.69653, 30.1412277, 278.305176` with the orientation
`(-1, 0, 0, 0, 1, 0, 0, 0, -1)`. The position check allows 0.1 studs of grace
on each axis, and the orientation check allows 0.01 of drift.

After the dock check, `ReplicatedStorage.HeistStatus.CargoShip.Locked` must be
a `BoolValue` set to `true`. That flag can briefly report the wrong state, so it
is only consulted once the position is confirmed. Finally,
`workspace.CargoBoat.Robbable` must also be a `BoolValue` set to `true`.

When every check passes, the script teleports to `2504, 71, 380`, holds that
position, and waits for the bag to reach `$4000`. If the ship is not docked,
locked, or robbable, the heist is skipped without marking it done, so a later
check in the same cycle can still catch it.

While the heist is running, a `RunService.Heartbeat` watcher tracks
`CargoBoat.ShipBody` every frame. A move of more than 0.75 studs from the dock
position, or 0.05 of orientation drift, held for 0.2s counts as the boat
leaving. The farm stops immediately, the partial bag is collected, and the
cycle continues instead of waiting out the 10s no-loot timeout. The 0.75-stud
threshold is intentionally looser than the 0.1-stud dock check so normal boat
jitter cannot trigger a false departure.

The ship is checked at its own turn in the order and again before Bank and
Casino when those are enabled. It never jumps ahead of Jewelry or Club.

## Another player joins

A player joining the server ends the current heist instead of pausing it.
When `core:waitForSolo` sees a second player while `state.midHeist` is true, it
calls `core:abortHeist`, which:

- marks the current robbery as done for this cycle (`core:isRobberyDone`);
- releases the farm position lock, cancels any active tween, and disconnects
  the noclip listeners, so the bank/collect-point teleports cannot fight each
  other;
- CFrame-teleports to the criminal base (`settings.finalCFrame`) and locks the
  position, without switching teams or forcing a respawn, and stays there
  until the server is solo again. Only the anti-AFK nudge runs while it waits;
- returns `false` so the heist loop unwinds without collecting again.

`Main.lua` sees the abort, skips the rest of that robbery, and continues with
the next one in `robberyOrder`. Parking at the base banks both the partial bag
and the already-queued loot, so `idleAtBase` clears the pending total; the game
treats the aborted heist as collected, so it would not be robbable again until
the next rejoin anyway. The cycle still ends with the usual rejoin.

## Mini heists

Once at the start of each cycle before Jewelry, and once after the last heist
before the final collect, the script sweeps the ten `$500` cash pickups under
`workspace.ObjectSelection.Cash` (the Season 1 map currently exposes eight;
the sweep scans whatever is present). Each pickup is a `Cash` model containing
a `CashReward` IntValue and a `Cash` MeshPart whose `Cash` script exposes an
`Event` RemoteEvent.

The server accepts a pickup when the player is within 30 studs, and pickups
have no hold, so every Event fired from one spot is independent. The sweep
picks one station that covers the nearest pickup plus as many nearby pickups
as possible (Season 2's ten form two groups of four plus a pair), waits one
live round trip (`core:getBaseWait()`) for the position to replicate, then
fires the whole group. It polls the models for the `Nope` marker the server
adds when a pickup is claimed (`Cash.Nope.Cash.Event`); a member still open
after `miniHeists.confirmTimeout` (0.35s) is re-fired from the same pinned
station up to `miniHeists.fireAttempts` (2) times. The pickup list is
re-scanned every step, so the sweep always targets the closest pickup that is
still available, including one that respawned mid-sweep.

A station in the middle of a house can be within range of every pickup but
still only claim one, so after a group only partly fills, each straggler is
re-fired from directly above its own part up to
`miniHeists.cashRetryAttempts` (default 2) times. This recovers the three
house pickups per cluster that the shared station misses; the airport pair
still completes in one group fire. The retry only runs for groups with more
than one member and costs about one round trip per missed pickup.

Every mini-heist teleport uses the same first-teleport method as the main
heists: the chosen station is held through the landing and the script waits
for the Criminal promotion before firing. Mini-heist pickups are not turned
in, so the sweep skips the bank trip and keeps moving; the bag value left
behind is banked by the next main heist's pre-teleport check. Two consecutive
teleport failures disable the method for the rest of the run and fall back to
normal pivots. Set `miniHeists.respawnEveryTeleport = false` to use it only on
the first move of a sweep.

Pickups respawn after roughly 20-60 seconds, so each boundary sweep takes
whatever is available without delaying the heist chain. Per-robbery sweeps are
deliberately gone: waiting on a respawn between heists wastes more time than
the pickups are worth. A sweep also stops early if another player joins; the
next robbery then idles until the server is solo again. Settings live in
`Shared.settings.miniHeists` (`cashCluster`, `cashRetryAttempts`,
`confirmTimeout`, `fireAttempts`, `respawnEveryTeleport`).

### Prompt mini heists

After the cash pickups, the sweep clears the custom-proximity-prompt objects
that pay at least `miniHeists.minPromptReward` (default `$1,000`): ATMs
(`$1,000`), slot machines (`$1,000`), safes (`$1,000`), and diamond boxes
(`$1,000`-`$2,500`). The `$500` TVs and cash registers, the single `$100` tip
jar, and Season 2's five Luggage pieces (`$300` each) are skipped: each prompt
hold costs about 3s, so those objects earn far less per second than the main
heists. Lower `minPromptReward` to `500` to restore the TVs and registers. The
real payout is read from each model's `CashReward` when it has one, so the
threshold and priority order follow the live values.

Two Season 2 slot machines near the casino ceiling at `(1723, 27, 743)` and
`(1731, 27, 762)` rejected holds repeatedly while the two open-floor slots
paid: the first failed every live cycle, the second failed 2 of 5. Both are
skipped by `miniHeists.skipPromptPositions` within `skipPromptRadius`
(6 studs). Remove an entry if the map changes.

These objects do not use a `ProximityPrompt`. Each has a part (`ATM`,
`SlotMachine`, `SmashCash`, or `StealTV`) with a same-named `Script` that
exposes an `Event` RemoteEvent. The legit client fires
`ReplicatedStorage.PromptHold:FireServer(part)`, holds for
`10 * 0.34 = 3.4s`, and then fires the object's `Event`. The server-side guard
requires at least `2.57s` (`10 * 0.34 * 0.8 - 0.15`), rejects anything outside
15 studs, and only accepts the Criminal team colors (`Bright red` and
`Bright violet`). The sweep uses a **2.8s** hold: live tests showed 2.58-2.59s
is a coin flip because of event-dispatch jitter, while 2.7-2.8s is reliable.
It keeps the character pinned on the target for the whole hold and treats a
part renamed to `Nope` as collected. It never fires the `Event` early, so it
cannot build the guard's four-strikes-in-300s kick.

The guard stores one pending hold per player and consumes it on the first
`Event`, so two prompt objects can never be robbed at the same time. A second
`PromptHold` replaces the first, and firing two Events from one hold pays only
the first. The sweep therefore teleports directly above each object, waits for
the position to replicate, holds once, and moves on as soon as the part is
renamed to `Nope`. That is the fastest safe sequence: the only unavoidable
cost is the 2.8s hold plus one round trip to confirm the payout.

`promptAttempts` defaults to `1`. Across four live cycles every success
completed on the first hold, while rejected objects failed both attempts, so a
retry only doubled the time lost. Raise it to `2` if first holds start failing
on a server.

Only one prompt pass runs per server visit, because `Main.lua` rejoins after
the cycle. Higher-paying objects run first. Slot machines only reset when
`ReplicatedStorage.HeistStatus.Casino.Locked` becomes `false`, not on a timer.
Settings live in `Shared.settings.miniHeists` (`promptEnabled`, `promptHold`,
`promptAttempts`, `minPromptReward`, `skipPromptPositions`, `debug`). Set
`debug = true` to print one `[mini]` console line per cash station and prompt
object with its duration, position, attempt count, and result; the default is
off.

## Teleport methods

The first heist teleport and the collect/bank teleport do not rely on a single
`PivotTo`. The first teleport uses the method selected by
`movement.teleportMethod` (see above): the default respawn method holds the
destination on `RenderStepped` for the ping plus 0.2s after
`SetTeam("Prisoners")`, and the alternate teleporter method does the same on
`RunService.Stepped` for the ping plus 0.1s after stepping onto Teleporter1.
The bank teleport writes
`HumanoidRootPart.Position` for 50 frames (`movement.baseTeleportFrames`)
without a team switch. Every other teleport (vent, farm spots, fallback
travel, mini-heist moves) still registers its target with
`core:enforcePosition(targetCFrame)`. While the lock is active, a
`RunService.Stepped` connection zeroes the root's linear and angular velocity
every physics step. When the character is pulled more than
`movement.positionLockThreshold` (4 studs) away, the lock does not write a raw
CFrame back: it runs the teleport method to recover (one recovery at a time,
at most once per `movement.positionLockWriteInterval`). Recoveries are skipped
while a proximity prompt hold is in progress, during tweens, and during team
switches, because moving the character cancels a hold. At most
`movement.positionLockMaxRecoveries` (3) recoveries run per lock; the budget
refills after 3s of a stable position. Raw CFrame answers to a correction are
what the server rejects and rubber-bands.

The lock is timed rather than indefinite, so later movement and teleports are
never blocked:

- `movement.teleportLockTime` (0.6s) — how long the target is re-applied.
- `movement.positionLockThreshold` (4) — drift in studs before the lock
  re-writes the CFrame.
- `movement.positionLockWriteInterval` (0.2s) — minimum time between lock
  writes.
- `movement.positionLockMaxRecoveries` (3) — teleport-method recoveries per
  lock before backing off; refills after 3s stable.
- `core:holdPosition(cframe)` extends the same lock for the whole farm
  (`heistTimeLimits`); Bank, Club, Ship, and Casino use it so the bag keeps
  filling.
- The collect base teleport holds `settings.finalCFrame` for the collect wait
  plus 0.25s, and the idle loop refreshes the same lock every tick.
- A newer teleport replaces the target and restarts the timer.
- `core:releasePosition()` clears it early; the Jewelry vent calls this so the
  temporary vent-trigger CFrame is not overwritten.
- An abort due to another player releases the lock before parking at the base,
  so the farm spot and the base cannot fight over the character.
- `Core:stop` releases the lock along with the noclip listeners.

## Ping-based waits

The collect step no longer sleeps a fixed 1.5s at the criminal base.
`Core:getPing()` reads `Player:GetNetworkPing()` (falling back to the `Stats`
service's `Data Ping`). `Core:getBaseWait()` waits one round trip plus a 100ms
buffer, clamped to 0.1-1.0s, for parking and station timing. The collect step
uses `Core:getCollectWait()` instead, which waits the live ping plus 300ms so
a late payout packet cannot be skipped. The collect teleport is the 50-frame
position spam at `settings.finalCFrame` (`core:teleportToBase`), followed by
the position lock through that wait; it does not switch to Prisoners. The
server pays out when it registers the player at the base. `core:flushCollect`
uses the same wait, then `core:waitForBank()` accepts either an empty bag HUD
or a matching wallet increase before clearing the queue. A stale bag HUD that
never clears gets up to `timing.bankAttempts` (3) tries: the first re-spams the
base, and later tries step `bankBounceOffset` (16) studs off the pad and back
so an entry-triggered bank can run again. `timing.bankSettleTimeout` (3s) is
the per-attempt poll window; `timing.bankBouncePause` (0.15s) is the pause
between leaving and re-entering the pad.

Per-heist stats use the increase of the total cash HUD across the collect
wait, capped at the heist's maximum; a fresh bag already sitting at that
maximum is recorded as the full payout even if the total HUD has not updated
yet. Deferred mode still records the bag delta when the loot is queued.

The same live wait is used before each mini-heist fire. The Jewelry vent is
fully event-driven: `workspace.JewelryStore.JewelryVent.Vent.Break` is watched
before the trigger fires, and the station volleys start on the frame that
sound plays. Character movement remains a fallback if the sound is missing,
with `timing.ventWait` (1.5s) only as a safety cap. Other checks were
tightened as well: the cash target polls every 20ms, guards every 50ms, Casino
levers refire every 0.5s, and Jewelry volleys every 0.1s.

## Jewelry box farm

Jewelry uses exactly the three requested station visits, in this order:
`(-83, 31, 823)`, the same station again, then `(-134, 26, 827)`. The very
first approach to the boxes uses the first-teleport method and
fires nothing: it only places the character, so server correction cannot pull
it back to the store front. It waits for the server's Criminal promotion, and
the 13s farm budget starts after this placement, so the promotion wait does not
eat the firing window. Because the first point is repeated, the second visit
immediately runs the normal firing pass from the same spot. Later approaches
and the in-store moves glide with a sine in/out tween at 30 studs/s and a
shallow arc; noclip is enabled only for the glide. At each firing station it
fires every live `JewelBox` three times. The per-box deep sweep is disabled
(`jewelryDeepSweep = false`), so no extra position is visited.

If a start-of-heist station is farther than `jewelryFarPivotDistance` (120
studs), the character snaps straight to it instead of tweening across the map
at 30 studs/s. This covers the case where the travel respawn landing is
corrected back to the Prisoners spawn; the in-store moves between the three
stations still use the slow tween.

Settings live in `Shared.settings.movement`:

- `jewelryPasses` (3) — volleys fired from each station.
- `jewelryVolleyInterval` (0.1s) — time between volleys.
- `jewelryStationWait` (0.2s) — minimum settle time after each station
  arrival; the live ping wait is used when it is longer.
- `jewelryTweenSpeed` (30) — glide speed in studs per second.
- `jewelryTweenStyle` (`Sine`) / `jewelryTweenDirection` (`InOut`) — easing.
- `jewelryTweenArcScale` (0.08) / `jewelryTweenArcMax` (6) — gentle vertical
  arc, capped at 6 studs.
- `jewelryFarPivotDistance` (120) — snap to a station farther than this instead
  of tweening to it.
- `jewelryDeepSweep` (false) — keep the route to the three stations only.

The character's position is locked through each station's settle and volleys,
so server position correction cannot drag it out of hit range. The vent entry
and event-driven vent wait are unchanged; the friend's direct entry CFrame is
only used when the vent trigger/prompt is missing.

When every box is broken, the farm does not stop: it waits 0.1s per scan and
resumes the stations as soon as the store restocks. The round is collected
only at the full `$10000` target; the named `heistTimeLimits.Jewelry` cap
(13s) stops a slow round and banks the partial bag immediately, while
`jewelryMaxFarmSeconds` (180s) is the absolute fallback. The event log reports
`Jewelry: boxes empty, waiting for restock`,
`Jewelry: boxes restocked, resuming`,
`Jewelry: first station respawn placement (no fire)`, and
`Jewelry farm limit reached (13s, skipped)` when those paths run.

## Stats

The Auto Robber tracks a full run in the background and shows it in the HUD
panels. It records:

- session, run, and all-time runtime;
- current cash, cash gained/lost, net change, and cash per hour;
- total cash gained, average per session, average per server, and average per
  robbery;
- sessions, servers visited, rejoins (with reasons), disconnects, and
  reconnect attempts;
- robberies completed, per-hour rate, failures, breakdown, and earnings;
- mini heist sweeps, with pickups collected and cash gained;
- idle time while other players are in the server;
- unique players seen, join events, peak server size, and total player time;
- best session, best run, previous session/run, best server, and recent events.

Stats persist across rejoins through `getgenv` and a local JSON file named
`MadCityAutoRobberStats_<PlaceId>.json` in the executor workspace.

A session is broader than a run. The run follows the intentional rejoin flow
and resets when a fresh execution is not a rejoin. A session keeps its
`startedAt`, cash, runtime, server count, heists, and player stats across server
hops and manual re-executions. Every save writes a heartbeat
(`activeSession.lastSeenAt`). If a new execution sees a heartbeat within
`Shared.settings.stats.sessionResumeWindow` (900s), it resumes the session and
increments the server count when `game.JobId` changed; re-executing in the same
server does not count as a new server. Older than that window, the previous
session is summarized into `lastSession` and a new session starts.

`Runtime` is accumulated while the script is running, so it does not include
the offline gap between a hop and the next execution. The session age in the
panel header is wall-clock time since the session began and does include those
gaps. `Idle` is tracked while the script waits in-server. `Per hour` uses
runtime, while `Farm /hr` excludes idle time from the denominator.

To force a fresh session, clear the saved state before the next execution:
`getgenv().MadCityAutoRobberStats_<PlaceId> = nil` and delete
`MadCityAutoRobberStats_<PlaceId>.json`. Deleting only the file is not enough
when the executor keeps `getgenv` alive between re-executions. Alternatively,
wait longer than `sessionResumeWindow` so the saved session goes stale.

Progress is saved every 30 seconds (`Shared.settings.stats.persistInterval`)
and before intentional rejoins, disconnect recovery, and shutdown.

Useful commands:

```lua
getgenv().MadCityAutoRobberStats:GetSnapshot()  -- raw stats table
getgenv().MadCityAutoRobberStats:Stop()         -- stop tracking and save
```

`GetSnapshot()` includes the session fields used by the overlay:
`sessionNumber`, `sessionResumed`, `sessionWallSeconds`, `sessionRuntime`,
`sessionOfflineSeconds`, `sessionServers`, `sessionCashGained`,
`sessionCashLost`, `sessionCashPerHour`, `sessionCashPerServer`,
`sessionFarmingSeconds`, `sessionFarmingPerHour`, `sessionRobberies`,
`sessionRobberyCash`, `sessionRobberyFailures`, `sessionIdleSeconds`,
`sessionIdlePercent`, `sessionBestServerCash`, `sessionBestServerNumber`,
`serverNumber`, `serverCash`, `serverCashPerHour`, `serverIdleSeconds`, and
`serverFarmingPerHour`.

`MadCityAutoRobberStats_*.json` is in `.gitignore` and must never be committed.
A missing or unwritable state file is logged and ignored; it never stops the
Auto Robber.

## Disconnect recovery

The Auto Robber watches for Roblox's disconnect/kick prompt. When the client is
kicked or loses its connection, it:

- shows `Connection lost - rejoining...`, `Kicked - rejoining...`, or a similar
  message in the stats HUD;
- logs the full error code and message to the executor console;
- teleports back with `Teleport` when alone in the server, otherwise
  `TeleportToPlaceInstance` for the current job;
- retries forever. The first attempt is immediate, then failures back off from
  `kickRetryDelay` (0.5s) to `kickMaxDelay` (4s). A request that hangs on a dead
  connection is abandoned after `kickTeleportTimeout` (12s) and retried; a
  request that was accepted but has not left the server after `kickLeaveGrace`
  (5s) is retried too;
- falls back to `Teleport(game.PlaceId)` after three failed same-job attempts,
  so a server that shut down while the client was offline cannot trap the loop
  on an impossible `TeleportToPlaceInstance`.

A long outage is the point of the loop: if the internet is gone for three
minutes, the client keeps retrying every few seconds and the next attempt after
the connection returns rejoins the game. There is no `Reconnect failed - rejoin
manually` state while `kickMaxAttempts` is `0` (the default); setting it above
`0` restores a hard cap for debugging.

The watcher listens to `GuiService.ErrorMessageChanged`, the
`RobloxPromptGui.promptOverlay` error prompt, and its `ErrorMessage` text
changes, and it also polls the prompt every 0.1s. That matters because the
`ErrorPrompt` instance is reused for later errors: a second kick can change only
its text, with no new `DescendantAdded` event. The prompt is read immediately
(the label can be filled a frame later, so it retries for up to a second), and a
hidden prompt is ignored so stale text cannot trigger a false rejoin. A message
containing `Error Code: 267` or "kicked" always rejoins, even if
`GuiService:GetErrorCode()` still reports an older error.
`GuiService:GetErrorCode()` is used to ignore errors that a rejoin cannot fix,
such as moderation, security checks, a wrong client version, or a private server
kick. It also ignores `DisconnectClientRequest`, which is what an intentional
leave looks like.

The Auto Robber's own `core:rejoin()` flow uses the same retry loop, so a
teleport that fails at the end of a cycle or on death is retried instead of
ending on `Rejoin failed - rejoin manually`. It keeps the `Kick` + `Teleport`
trick for the first attempt when alone, because that is what replaces the old
prompt before the teleport request.

Limitations: this runs inside the Roblox client. If the client process crashes,
hangs, or is closed, Lua stops running and nothing can rejoin. If the internet is
completely down, the teleport calls keep failing and are retried until it
returns. A Roblox-wide outage or a moderation ban cannot be bypassed by
rejoining.

## Performance boost

The script enables the performance setup automatically at startup; there is no
menu or panel. It applies:

- **Low Graphics** — forces the lowest Roblox quality level.
- **No Shadows** — disables global and soft shadows.
- **No Post Effects** — removes bloom, blur, depth of field, sky, and atmosphere.
- **No Particles** — disables particle emitters, trails, beams, fire, and smoke.
- **Low Terrain** — flattens water waves and reflections.
- **Hide Roblox UI** — hides the Roblox topbar, chat, player list, and backpack; the Auto Robber overlays stay visible.
- **Unlock FPS** — raises the executor FPS cap.

3D rendering stays enabled; there is no black overlay. The game remains visible
and the Auto Robber stats HUD stays on top.

To turn the boost off without stopping the script:

```lua
getgenv().MadCityAutoRobberPerformance:DisableAll()
```

To restore everything and release the handle:

```lua
getgenv().MadCityAutoRobberPerformance:Destroy()
```

## Hosting

Upload `Main.lua` and the whole `src/` folder to the same directory on GitHub.
Point the executor at `Main.lua`:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/LuaSecurity/Perfect/refs/heads/main/Auto%20Robber/Main.lua"))()
```

If the repo or folder moves, update `baseUrl` at the top of `Main.lua`.

### Single instance

`Main.lua` sets `_G.AR = true` when it starts and refuses to run if `_G.AR` is
already set. Executing the script twice in one client would run two farms on
the same character, both writing the position every frame, which can force a
character reset. `Core:stop()` clears the flag, so a deliberate reload still
works; if a script is killed without stopping, clear it with `_G.AR = nil`
before starting again. Rejoining also resets it.

## Editing

- `src/Shared.lua` — service references, shared settings, game helpers, cash formatting
- `src/robberies/<Name>.lua` — one robbery per file (destination, cash target, behavior)
- `src/Core.lua` — shared flow engine; normally does not need changing
- `src/Stats.lua` — runtime stats and local persistence
- `src/Performance.lua` — automatic performance boost (3D rendering stays on)
- `src/robberies/MiniHeists.lua` — fast sweep of the map cash pickups at the start and end of a cycle
- Robbery order lives in `Shared.settings.robberyOrder`; Casino and Bank are
  skipped by default (`skipCasino`, `skipBank`), and Ship sits between Club
  and Bank and is also checked before Bank/Casino when they are enabled

### Adding a robbery

Create `src/robberies/<Name>.lua`:

```lua
local Example = {
    name = "Example",
    destination = Vector3.new(0, 0, 0),
    targetCash = "$1000",
    lockName = "Example",
    lockWhenMissing = true,
}

function Example.run(core)
    local isLocked = core:lockChecker(Example.lockName, Example.lockWhenMissing)

    if not core:travel(Example.destination, isLocked, "Teleporting to Example...") then
        return false
    end

    if not core:waitForCash(Example.targetCash, isLocked, "Robbing Example...") then
        return false
    end

    return core:collect("Collecting Example cash...")
end

return Example
```

Then add `"Example"` to `Shared.settings.robberyOrder`.

## Robbery API

| Method | Purpose |
| --- | --- |
| `core:travel(destination, isLocked, label)` | first-teleport method if needed, noclip teleport |
| `core:enforcePosition(cframe, duration)` | re-apply a teleport target on `RunService.Stepped` |
| `core:releasePosition()` | clear the active teleport lock |
| `core:collect(label)` | deferred mode: queue this heist's payout and stats; immediate mode: base teleport, wait, record the real payout |
| `core:flushCollect(label)` | bank the whole queued bag in one base trip and clear the queue |
| `core:prepareForHeist(name, target)` | flush first only when the queued bag plus the next target would overflow the wallet |
| `core:isDeferCollect()` | true unless `heists.deferCollect` is explicitly false |
| `core:getPendingTotal()` | queued loot waiting for the next base trip |
| `core:getWalletLimit()` | `walletCapacity - walletSafety` |
| `core:bindAntiAfk()` | connect the `LocalPlayer.Idled` VirtualUser nudge |
| `core:teleportToBase(label)` | direct CFrame base teleport with a position lock |
| `core:getPing()` | live round-trip time in seconds (Player API, Stats fallback) |
| `core:getBaseWait()` | ping plus a 100ms buffer, clamped to 0.1-1.0s |
| `core:getCollectWait()` | ping plus a 300ms buffer for the collect payout |
| `core:waitForCash(target, isLocked, label, name, baseTarget, options)` | generic wait-until-cash flow, pins the farm spot; `options.shouldStop`/`stopOutcome` can end it early |
| `core:waitForSolo(isLocked, label)` | idle while other players are present; aborts the active heist |
| `core:guard(isLocked)` | solo, alive, and heist-open check |
| `core:abortHeist(isLocked)` | abandon the active heist, mark it done, park at the base |
| `core:isRobberyDone(name)` | true when a robbery is finished for this cycle |
| `core:consumeAbort()` | clears an abort; true only when one was set and the run can continue |
| `core:clearAbort()` | unconditionally clears the abort flag; true when the run can continue |
| `core:guardLock(isLocked)` | heist-open check only |
| `core:tweenTo(position, speed, isLocked)` | smooth movement |
| `core:startNoclip(isLocked)` / `core:stopNoclip(conn)` | noclip pump |
| `core:hasCash(target)` | true once this heist has earned its expected payout |
| `core:getHeistEarned()` | bag growth since the heist started, capped at the heist maximum |
| `core:holdPosition(cframe)` | pin the character to the farm spot for the whole heist |
| `core:lockChecker(name, lockWhenMissing)` | builds a heist lock checker |
| `core:setStep(label)` | updates the overlay status |
| `core:rejoin()` | rejoin with the Infinite Yield method |
| `core:getInstancePosition(instance)` | part/model position helper |
| `core:findPrompt(container)` | finds a ProximityPrompt |
