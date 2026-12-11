-- Action Speed Multiplier 1.3.2: actions whose work is not paced by their time alone. Dividing the time
-- (ActionSpeedMultiplier.lua) either left them at vanilla speed or cut their work short. Each fix keeps the
-- vanilla amount of work and does it ActionSpeed times as fast. Shared: the server loads it too.
--
--   Clock work, single player (shearing, blood, hutch floor/nest, milking, animal water, trough): one unit per
--     frame at most, and the last unit lost when the divided time is kept as an int (same cause as hutch eggs).
--   Lighting a BBQ or fireplace with kindling: each attempt is a short run of independent rolls; a failed attempt
--     ended there (the player had to try again). Like the campfire does in vanilla, a new attempt is queued.
--   Forcing a door/window open with a crowbar, chopping a tree: one attempt / hit per animation event
--     (server: fixed 1040 / 1500 ms); the time is -1, nothing was divided.
--   Washing blood off a vehicle: runs until clean on its own 15-tick accumulator; nothing was divided.
--   Reading a book you cannot learn from: the 200-tick check came after the shortened book had ended.
--   Picking up a caught fish, pouring drainables together (servers): the server only works on fixed
--     100 / 90 ms events, which the shortened action ended before; the fish was lost, the pour left half done.

local ASM = ActionSpeedMultiplierLua
ASM.clockFixOff = nil -- tests only: true runs the clock actions without the catch-up (the 1.3.1 behaviour)

local function m() return ASM.actionMultiplier() end
local function singlePlayer() return not isClient() and not isServer() end

local function logFail(what, err)
	print("[ActionSpeedMultiplier] " .. what .. " failed: " .. tostring(err))
end

-- How many times to do one unit of event-driven work now: m per event, fractions carried over (m 2.5 ->
-- 2, 3, 2, 3...; m 0.5 -> every other event).
local function repeats(action)
	local carry = (action._ASM_carry or 0) + m()
	local n = math.floor(carry)
	action._ASM_carry = carry - n
	return n
end

local function wrapOnce(cls, key, name, make)
	if not cls or not cls[name] or cls["_ASM_w_" .. key] then return false end
	cls["_ASM_w_" .. key] = true
	cls[name] = make(cls[name])
	return true
end

-- Clock work in single player. These actions add the frame's game-time multiplier to self.timer in update and
-- do one unit when floor(timer / timePerX) passes lastTimer, then set lastTimer to it: one unit per frame even
-- when the divided clock passed several. Before the update, the units the frame will pass beyond one are done
-- one by one, by setting the timer just short of each boundary so the original crosses exactly that one. At
-- perform, units that the int-truncated time cut off are done the same way, up to what vanilla's full time
-- would give (floor(full divided time / divided clock)). Stops when the action stops itself (no wool, thirst 0).
local CLOCK_TYPES = { "ISShearAnimal", "ISGatherBloodFromAnimal", "ISHutchCleanFloor", "ISHutchCleanNest",
	"ISMilkAnimal", "ISGiveWaterToAnimal", "ISAddWaterToTrough" }

local function clockOf(action)
	for k, v in pairs(action) do
		if type(k) == "string" and k:sub(1, 7) == "timePer" and type(v) == "number" and v > 0 then return v end
	end
end

-- calls fn(action) with forceStop/forceComplete marking the action ended (instance fields shadow the class methods)
local function watchEnd(action, fn)
	action._ASM_ended = nil
	local classStop, classComplete = action.forceStop, action.forceComplete
	action.forceStop = function(a, ...) a._ASM_ended = true; return classStop(a, ...) end
	action.forceComplete = function(a, ...) a._ASM_ended = true; return classComplete(a, ...) end
	local ok, err = pcall(fn, action)
	action.forceStop, action.forceComplete = nil, nil
	if not ok then logFail("clock catch-up", err) end
	return not action._ASM_ended
end

-- one unit each from lastTimer + 1 up to target (exclusive of the final, real update when atUpdate)
local function stepUnits(action, original, target, mult, args)
	local per = clockOf(action)
	if not per then return end
	return watchEnd(action, function(a)
		local guard = 0
		while a.lastTimer + 1 <= target and not a._ASM_ended and guard < 1000 do
			guard = guard + 1
			local before = a.lastTimer
			a.timer = (a.lastTimer + 1) * per - mult + per * 1e-4
			original(a, unpack(args))
			if a.lastTimer <= before then break end -- the original did no unit (its own guard): stop
		end
	end)
end

local function wrapClock(cls, name)
	wrapOnce(cls, "clockUpdate", "update", function(original)
		return function(self, ...)
			if singlePlayer() and not ASM.clockFixOff and self._ASM_clocksScaled and type(self.timer) == "number" and type(self.lastTimer) == "number" then
				local per = clockOf(self)
				if per then
					local mult = getGameTime():getMultiplier()
					local final = self.timer + mult
					local target = math.floor(final / per)
					if target - self.lastTimer > 1 then
						local alive = stepUnits(self, original, target - 1, mult, { ... })
						if not alive then return end
						self.timer = final - mult
					end
				end
			end
			return original(self, ...)
		end
	end)
	wrapOnce(cls, "clockPerform", "perform", function(original)
		return function(self, ...)
			if singlePlayer() and not ASM.clockFixOff and self._ASM_clocksScaled and self._ASM_fullTime and type(self.timer) == "number"
				and type(self.lastTimer) == "number" and self.update then
				local per = clockOf(self)
				if per then
					local target = math.floor(self._ASM_fullTime / per + 1e-6)
					if target > self.lastTimer then
						stepUnits(self, self.update, target, getGameTime():getMultiplier(), {})
					end
				end
			end
			return original(self, ...)
		end
	end)
end

-- Kindling, BBQ / fireplace: every attempt rolls on its own, so a faster attempt just ends sooner; vanilla does
-- not try again when an attempt ends unlit (the campfire's ISLightFromKindle:perform queues a new one itself).
-- When the time was divided, perform queues the next attempt with the same stick and plank, while the BBQ has fuel
-- and is not lit (a broken stick or low endurance fails isValid: the action stops without perform, no retry).

local function wrapKindling()
	wrapOnce(ISBBQLightFromKindle, "retry", "perform", function(original)
		return function(self, ...)
			local r = original(self, ...)
			if self._ASM_clocksScaled and not isServer() then
				local ok, err = pcall(function()
					local bbq, inv = self.bbq, self.character:getInventory()
					if not bbq or bbq:getObjectIndex() == -1 or bbq:isLit() or not bbq:hasFuel() then return end
					if not self.plank or not inv:contains(self.plank) then return end
					if not self.item or not inv:contains(self.item) then return end
					ISTimedActionQueue.add(ISBBQLightFromKindle:new(self.character, self.plank, self.item, bbq))
				end)
				if not ok then logFail("BBQ kindling retry", err) end
			end
			return r
		end
	end)
end

-- Crowbar: m attempts per ForceOpenAttempt event while the door still holds ("struggle").
local function wrapForceOpen()
	wrapOnce(ISForceOpen, "attempts", "animEvent", function(original)
		return function(self, event, ...)
			if event ~= "ForceOpenAttempt" or isClient() or m() == 1 then return original(self, event, ...) end
			local n = repeats(self)
			for i = 1, n do
				if i > 1 and self.outcome ~= "struggle" then break end
				original(self, event, ...)
			end
		end
	end)
end

-- Tree: m hits per ChopTree event, until the tree is down.
local function wrapChopTree()
	wrapOnce(ISChopTreeAction, "hits", "animEvent", function(original)
		return function(self, event, ...)
			if event ~= "ChopTree" or isClient() or not self.axe or m() == 1 then return original(self, event, ...) end
			local n = repeats(self)
			for i = 1, n do
				if i > 1 and (not self.tree or self.tree:getObjectIndex() == -1) then break end
				original(self, event, ...)
			end
		end
	end)
end

-- Vehicle washing: the accumulator gets m frames' worth.
local function wrapWashVehicle()
	wrapOnce(ISWashVehicle, "accumulator", "updateWashing", function(original)
		return function(self, ...)
			local mult = m()
			if mult ~= 1 and type(self.accumulator) == "number" then
				self.accumulator = math.max(0, self.accumulator + getGameTime():getMultiplier() * (mult - 1))
			end
			return original(self, ...)
		end
	end)
end

-- Reading: the "can't learn this" check comes after 200 ticks of pageTimer; it gets m frames' worth.
local function wrapReadABook()
	wrapOnce(ISReadABook, "pageTimer", "update", function(original)
		return function(self, ...)
			if self._ASM_clocksScaled and type(self.pageTimer) == "number" then
				self.pageTimer = self.pageTimer + getGameTime():getMultiplier() * ((self._ASM_m or 1) - 1)
			end
			return original(self, ...)
		end
	end)
end

-- Fish pickup: if the fish was not added during the action (server: no 100 ms event reached progress 0.8 / 0.7),
-- add it at complete, as PickupFishUpdate does.
local function wrapPickupFish()
	wrapOnce(ISPickupFishAction, "complete", "complete", function(original)
		return function(self, ...)
			if not isClient() and not self.fishInInv and self.item then
				local ok, err = pcall(function()
					self.fishInInv = true
					local inv = self.character:getInventory()
					inv:AddItem(self.item)
					sendAddItemToContainer(inv, self.item)
					self.character:getModData()["fishing_CatchDone_" .. self.item:getFullType()] = true
					self.character:getModData().Fishing_IsFirstFishing = true
				end)
				if not ok then logFail("fish pickup at complete", err) end
			end
			return original(self, ...)
		end
	end)
end

-- Pouring drainables together: finish the pour at complete (server: the 90 ms update events may not have come).
local function wrapConsolidate()
	wrapOnce(ISConsolidateDrainable, "complete", "complete", function(original)
		return function(self, ...)
			if not isClient() and self.drainable and self.intoItem and type(self.fromTarget) == "number" and type(self.intoTarget) == "number" then
				local ok, err = pcall(function()
					self.drainable:setUsedDelta(self.fromTarget)
					self.intoItem:setUsedDelta(self.intoTarget)
					if isServer() then
						sendItemStats(self.intoItem)
						sendItemStats(self.drainable)
					end
				end)
				if not ok then logFail("pour at complete", err) end
			end
			return original(self, ...)
		end
	end)
end

local REQUIRES = {
	"TimedActions/Animals/ISShearAnimal", "TimedActions/Animals/ISGatherBloodFromAnimal",
	"TimedActions/Animals/ISHutchCleanFloor", "TimedActions/Animals/ISHutchCleanNest",
	"TimedActions/Animals/ISMilkAnimal", "TimedActions/Animals/ISGiveWaterToAnimal",
	"FeedingTrough/TimedActions/ISAddWaterToTrough", "TimedActions/ISBBQLightFromKindle", "TimedActions/ISForceOpen", "TimedActions/ISChopTreeAction",
	"Vehicles/TimedActions/ISWashVehicle", "TimedActions/ISReadABook",
	"TimedActions/Fishing/TimedActions/ISPickupFishAction", "TimedActions/ISConsolidateDrainable",
}

local function install()
	for _, name in ipairs(CLOCK_TYPES) do wrapClock(_G[name], name) end
	wrapKindling()
	wrapForceOpen()
	wrapChopTree()
	wrapWashVehicle()
	wrapReadABook()
	wrapPickupFish()
	wrapConsolidate()
end

for _, path in ipairs(REQUIRES) do pcall(require, path) end
install()
Events.OnGameStart.Add(install)
if Events.OnServerStarted then Events.OnServerStarted.Add(install) end

ASM.CLOCK_TYPES = CLOCK_TYPES
ASM.repeats = repeats
print("[ActionSpeedMultiplier] action fixes installed: clock " .. tostring(ISShearAnimal ~= nil and ISShearAnimal._ASM_w_clockUpdate == true)
	.. ", BBQ kindling retry " .. tostring(ISBBQLightFromKindle ~= nil and ISBBQLightFromKindle._ASM_w_retry == true)
	.. ", tree " .. tostring(ISChopTreeAction ~= nil and ISChopTreeAction._ASM_w_hits == true))
