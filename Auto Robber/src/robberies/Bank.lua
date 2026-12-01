local Bank = {
	name = "Bank",
	destination = Vector3.new(763, 1, 479),
	targetCash = "$6000",
	baseTarget = "$3000",
	lockName = "Bank",
	lockWhenMissing = true,
}

function Bank.run(core)
	local isLocked = core:lockChecker(Bank.lockName, Bank.lockWhenMissing)

	if not core:travel(Bank.destination, isLocked, "Teleporting to Bank...") then
		return false
	end

	local target = core:getHeistTarget(Bank)
	if not core:waitForCash(
		target,
		isLocked,
		"Robbing Bank (" .. target .. ", base " .. Bank.baseTarget .. ")",
		"Bank",
		Bank.baseTarget
	) then
		return false
	end

	return core:collect("Collecting Bank cash...")
end

return Bank
