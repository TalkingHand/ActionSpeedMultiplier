-- Action Speed Multiplier: timed actions take the vanilla time divided by the sandbox option ActionSpeed.
--
-- Every timed action's time goes through ISBaseTimedAction:adjustMaxTime: create() on the client and in
-- single player, and NetTimedAction.getDuration (Java) on the server, which calls
-- adjustMaxTime(getDuration()). Dividing there keeps client and server in step. Shared, so the server
-- loads it too.
--
-- Item transfers (ISInventoryTransferAction, ISGrabItemAction) are left alone here: they follow
-- TransferSpeed instead (ActionSpeedMultiplier_Transfer.lua in single player, the Java patch on servers).

require "TimedActions/ISBaseTimedAction"

local DEFAULT_ACTION = 20.0

local TRANSFER_TYPES = {
	ISInventoryTransferAction = true,
	ISGrabItemAction = true,
}

local ASM = {}
ASM.skip = 0 -- > 0 while a call must stay vanilla (ISWashClothing:getDuration)

function ASM.actionMultiplier()
	local vars = SandboxVars and SandboxVars.ActionSpeedMultiplier
	local m = vars and tonumber(vars.ActionSpeed)
	if m and m > 0 then return m end
	return DEFAULT_ACTION
end

-- Some actions do part of their work on their own clock inside update() (one litre of milk, one egg,
-- one dirt patch every timePerX ticks). Those clocks are scaled once with maxTime, or the action ends
-- before its work is done. On a server the same clock sets the period of serverStart's
-- emulateAnimEvent (timePerX * 20 ms), which does the work there.
-- ISDryMyself (towel) uses one charge every useDelay real ms (set in new from the undivided time): the same
-- kind of clock under another name (1.3.2; before, a towel dried 1/m as much).
local function scaleOwnClocks(action, m)
	if action._ASM_clocksScaled then return end
	action._ASM_clocksScaled = true
	action._ASM_m = m
	for k, v in pairs(action) do
		if type(k) == "string" and type(v) == "number" and v > 0 and (k:sub(1, 7) == "timePer" or k == "useDelay") then
			action[k] = v / m
		end
	end
end

local originalAdjust = ISBaseTimedAction.adjustMaxTime

function ISBaseTimedAction:adjustMaxTime(maxTime)
	local t = originalAdjust(self, maxTime)
	if ASM.skip > 0 or type(t) ~= "number" or TRANSFER_TYPES[self.Type] then
		return t
	end
	-- -1: no fixed time, the action runs until its work is done. ISHutchGrabEgg, ISGiveWaterToAnimal and
	-- ISAddWaterToTrough return it from getDuration on a server, ISMilkAnimal everywhere. The time stays -1,
	-- but the work clock is still scaled, or the server takes one egg per 800 ms as vanilla
	-- (serverStart: emulateAnimEvent every timePerEgg * 20 ms; NetTimedAction.start calls
	-- adjustMaxTime(getDuration()) just before serverStart).
	if t < 0 then
		local m = ASM.actionMultiplier()
		if m ~= 1 then scaleOwnClocks(self, m) end
		return t
	end
	if t <= 1 then return t end
	local m = ASM.actionMultiplier()
	if m == 1 then return t end
	scaleOwnClocks(self, m)
	-- the divided time before the game keeps it as an int (ActionSpeedMultiplier_Actions.lua tops up clock work)
	self._ASM_fullTime = t / m
	return math.max(1, t / m)
end

-- ISWashClothing:getDuration already returns adjustMaxTime(maxTime), and create() adjusts again
-- (vanilla adjusts that one twice). Keep the first one vanilla so it is divided once.
local function wrapWashClothing()
	if not ISWashClothing or ISWashClothing._ASM_wrapped then return end
	ISWashClothing._ASM_wrapped = true
	local originalGetDuration = ISWashClothing.getDuration
	function ISWashClothing:getDuration(...)
		ASM.skip = ASM.skip + 1
		local ok, result = pcall(originalGetDuration, self, ...)
		ASM.skip = ASM.skip - 1
		if not ok then
			print("[ActionSpeedMultiplier] ISWashClothing:getDuration failed: " .. tostring(result))
			return self.maxTime
		end
		return result
	end
end

pcall(require, "TimedActions/ISWashClothing")
wrapWashClothing()
Events.OnGameStart.Add(wrapWashClothing)
if Events.OnServerStarted then Events.OnServerStarted.Add(wrapWashClothing) end

-- ISHutchGrabEgg (hutch window, "Grab eggs"), single player. Vanilla update takes one egg each time its
-- timer passes another timePerEgg, at most one per tick, and the action's time is eggs * timePerEgg + 5.
-- Divided, timePerEgg is 2 ticks at 20x and 0.4 at 100x: it can pass more than once in a tick, and the
-- 5-tick slack for the last egg shrinks to under one tick (lost when the game keeps the time as an int).
-- So the eggs that came due in a tick are all taken, and if the time runs out with eggs still in the box,
-- perform takes the rest of the eggs counted when the action began (vanilla takes them all within its time).
-- On a server the eggs come from animEvent instead (serverStart's period, scaled in adjustMaxTime).
-- new is not wrapped: NetTimedAction sends new's parameter names to the server, a vararg wrapper has none.
local function takeEgg(action)
	-- vanilla ISHutchGrabEgg:update, one egg
	local egg = action.nestbox:removeEgg(0)
	if not egg then return false end
	addXp(action.character, Perks.Husbandry, 1)
	action.character:getInventory():AddItem(egg)
	return true
end

local function takeDueEggs(action, count)
	local taken = 0
	while taken < count and action.nestbox and action.nestbox:getEggsNb() > 0 do
		if not takeEgg(action) then break end
		taken = taken + 1
	end
	return taken
end

local function wrapHutchGrabEgg()
	if not ISHutchGrabEgg or ISHutchGrabEgg._ASM_wrapped then return end
	ISHutchGrabEgg._ASM_wrapped = true
	local originalUpdate = ISHutchGrabEgg.update
	function ISHutchGrabEgg:update(...)
		local here = not isClient() and not isServer()
		if here and self._ASM_eggs == nil and self.nestbox then
			self._ASM_eggs = self.nestbox:getEggsNb()
		end
		local before = tonumber(self.lastTimer) or 0
		local r = originalUpdate(self, ...)
		local after = tonumber(self.lastTimer) or 0
		-- vanilla took one egg for this step; take the others that also came due
		if here and self._ASM_clocksScaled and after > before + 1 then
			local ok, err = pcall(takeDueEggs, self, after - before - 1)
			if not ok then print("[ActionSpeedMultiplier] ISHutchGrabEgg catch-up failed: " .. tostring(err)) end
		end
		return r
	end
	local originalPerform = ISHutchGrabEgg.perform
	function ISHutchGrabEgg:perform(...)
		if not isClient() and not isServer() and self._ASM_clocksScaled and self._ASM_eggs then
			local left = self._ASM_eggs - (tonumber(self.lastTimer) or 0)
			if left > 0 then
				local ok, err = pcall(takeDueEggs, self, left)
				if not ok then print("[ActionSpeedMultiplier] ISHutchGrabEgg perform top-up failed: " .. tostring(err)) end
			end
		end
		return originalPerform(self, ...)
	end
end

pcall(require, "TimedActions/Animals/ISHutchGrabEgg")
wrapHutchGrabEgg()
Events.OnGameStart.Add(wrapHutchGrabEgg)
if Events.OnServerStarted then Events.OnServerStarted.Add(wrapHutchGrabEgg) end
ASM.takeDueEggs = takeDueEggs

-- Reloading has no fixed time (getDuration -1), so adjustMaxTime has nothing to divide. The animation runs
-- until its loadFinished / rackingFinished / unloadFinished event at the speed of the character variable
-- ReloadSpeed (m_SpeedScale of the Load*.xml, InsertBullets.xml and RemoveBullets.xml AnimSets; Rack*.xml and
-- Unload*.xml extend Load*.xml and inherit it), and on a server serverStart times the emulated events by
-- ISReloadWeaponAction.getReloadTime = base ms / ReloadSpeed. Each of these actions sets ReloadSpeed afresh in
-- initVars (start, serverStart) through ISReloadWeaponAction.setReloadSpeed, so it is multiplied right after.
-- Racking is one of them: it follows a reload from empty, and also comes after every shot of a pump shotgun or
-- bolt-action rifle (OnPlayerAttackFinished, isRackAfterShoot).
local RELOAD_TYPES = { "ISReloadWeaponAction", "ISInsertMagazine", "ISLoadBulletsInMagazine", "ISUnloadBulletsFromMagazine",
	"ISRackFirearm", "ISEjectMagazine", "ISUnloadBulletsFromFirearm" }

local function scaleReloadSpeed(character)
	local m = ASM.actionMultiplier()
	if m == 1 or not character then return end
	character:setVariable("ReloadSpeed", character:getVariableFloat("ReloadSpeed", 1.0) * m)
end

-- Loading bullets into a magazine (and taking them out) loads one per animation loop: vanilla clears
-- loadedThisLoop when its own loop clock (UpdateLoadBulletsTime, % 1.0) wraps. Sped up, one frame can
-- cover a whole loop or more (step >= 1 at 30 fps and 20x), the clock lands past where it was, the wrap is
-- missed and no bullet ever loads again. Clear the flag whenever the step crossed 1.0.
local function wrapLoopClock(cls, flag)
	local original = cls.updateLoadingTime
	if not original then return end
	function cls:updateLoadingTime(...)
		local before = tonumber(self.updateLoadBulletsTime) or 0
		local step = self.character:getAnimationTimeDelta() * self.character:getVariableFloat("ReloadSpeed", 1.0)
		local r = original(self, ...)
		if before + step >= 1.0 then self[flag] = false end
		return r
	end
end

local function wrapReload()
	for _, name in ipairs(RELOAD_TYPES) do
		local cls = _G[name]
		if cls and not cls._ASM_reloadWrapped and cls.initVars then
			cls._ASM_reloadWrapped = true
			local originalInitVars = cls.initVars
			function cls:initVars(...)
				local r = originalInitVars(self, ...)
				scaleReloadSpeed(self.character)
				return r
			end
			if name == "ISLoadBulletsInMagazine" then wrapLoopClock(cls, "loadedThisLoop") end
			if name == "ISUnloadBulletsFromMagazine" then wrapLoopClock(cls, "unloadedThisLoop") end
		end
	end
end

for _, name in ipairs(RELOAD_TYPES) do pcall(require, "TimedActions/" .. name) end
wrapReload()
Events.OnGameStart.Add(wrapReload)
if Events.OnServerStarted then Events.OnServerStarted.Add(wrapReload) end
ASM.RELOAD_TYPES = RELOAD_TYPES

ActionSpeedMultiplierLua = ASM
print("[ActionSpeedMultiplier] ISBaseTimedAction.adjustMaxTime wrapped, ISHutchGrabEgg update/perform wrapped: " .. tostring(ISHutchGrabEgg ~= nil and ISHutchGrabEgg._ASM_wrapped == true)
	.. ", reload initVars wrapped: " .. tostring(ISReloadWeaponAction ~= nil and ISReloadWeaponAction._ASM_reloadWrapped == true))
