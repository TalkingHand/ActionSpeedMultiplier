-- Single-player in-game test, test environment only: pzt installs this file into the test copy
-- of the mod (TEST_FILES in pzt.conf). Results: "[ActionSpeedMultiplierTest]" lines
-- (failures also "[PZTest] FAIL"). Never error(): under -debug it opens the debugger.

local function log(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
	print("[ActionSpeedMultiplierTest] " .. table.concat(parts, " "))
end

local T = { pass = 0, fail = 0, runs = {} }
ActionSpeedMultiplierTest = T

local function check(label, ok, extra)
	if ok then T.pass = T.pass + 1 else T.fail = T.fail + 1 end
	log(ok and "PASS" or "FAIL", label, extra or "")
	if not ok and PZTest then PZTest.fail("ActionSpeedMultiplierTest " .. label .. " " .. tostring(extra or "")) end
end

local function near(label, got, want, tol)
	tol = tol or 0.01
	check(label, got ~= nil and want ~= nil and math.abs(got - want) <= tol * math.max(1, math.abs(want)),
		"got=" .. tostring(got) .. " want=" .. tostring(want))
end

-- both sides: Lua reads SandboxVars, Java reads SandboxOptions.instance
local function setOption(name, m)
	local opt = getSandboxOptions():getOptionByName("ActionSpeedMultiplier." .. name)
	if opt then opt:setValue(m) end
	SandboxVars.ActionSpeedMultiplier = SandboxVars.ActionSpeedMultiplier or {}
	SandboxVars.ActionSpeedMultiplier[name] = m
end
local function setMultiplier(m) setOption("TransferSpeed", m) end
local function setActionMultiplier(m) setOption("ActionSpeed", m) end

local function setup()
	local player = getPlayer()
	local inv = player:getInventory()
	if not T.bag or T.bag:getContainer() ~= inv then
		T.bag = inv:AddItem("Base.Bag_Schoolbag")
	end
	if not T.plank or not T.plank:getContainer() then
		T.plank = inv:AddItem("Base.Plank")
	end
	return player, inv, T.bag:getInventory()
end

function T.basics()
	check("Java API exposed", ActionSpeedMultiplier ~= nil)
	check("Lua side loaded", ActionSpeedMultiplierLua ~= nil)
	check("transfer option exists", getSandboxOptions():getOptionByName("ActionSpeedMultiplier.TransferSpeed") ~= nil)
	check("action option exists", getSandboxOptions():getOptionByName("ActionSpeedMultiplier.ActionSpeed") ~= nil)
	if ActionSpeedMultiplier then
		near("default transfer multiplier 20", ActionSpeedMultiplier.multiplier(), 20.0)
	end
	if ActionSpeedMultiplierLua then
		near("default action multiplier 20", ActionSpeedMultiplierLua.actionMultiplier(), 20.0)
	end
	check("ISWashClothing getDuration wrapped", ISWashClothing ~= nil and ISWashClothing._ASM_wrapped == true)
	check("single player (Lua side active)", not isClient())
end

-- Lua side (single player): maxTime divided by the multiplier
function T.luaTimes()
	local player, inv, bagInv = setup()
	local times = {}
	for _, m in ipairs({ 1, 2, 4, 0.5 }) do
		setMultiplier(m)
		local a = ISInventoryTransferAction:new(player, T.plank, inv, bagInv)
		times[m] = a.maxTime
		near("queue entry follows maxTime m=" .. m, a.queueList[1].time, a.maxTime)
	end
	log("lua maxTime by multiplier", times[1], times[2], times[4], times[0.5])
	check("vanilla time > 1", times[1] > 1, times[1])
	near("lua m=2", times[2], times[1] / 2)
	near("lua m=4", times[4], times[1] / 4)
	near("lua m=0.5 (slower)", times[0.5], times[1] * 2)

	-- the option's max is 100; a lighter item at 100x would go below 1
	setMultiplier(100)
	local light = player:getInventory():AddItem("Base.Pencil")
	local a = ISInventoryTransferAction:new(player, light, inv, bagInv)
	check("never below 1", a.maxTime >= 1, a.maxTime)
	player:getInventory():Remove(light)
	T.vanillaLua = times[1]
	setMultiplier(20)
end

-- Java side: the duration a server would give (private Transaction.getDuration, patched)
function T.serverTimes()
	if not ActionSpeedMultiplier then check("Java API for serverTimes", false) return end
	local player, inv, bagInv = setup()
	local before = ActionSpeedMultiplier.applied()
	for _, m in ipairs({ 1, 2, 4, 0.5 }) do
		setMultiplier(m)
		local v = ActionSpeedMultiplier.serverDuration(player, T.plank, inv, bagInv, true)
		local p = ActionSpeedMultiplier.serverDuration(player, T.plank, inv, bagInv, false)
		log("server duration ms m=" .. m, "vanilla", v, "patched", p)
		check("server vanilla > 0 m=" .. m, v > 0, v)
		near("server patched = vanilla / m, m=" .. m, p, v / m)
	end
	check("patch ran", ActionSpeedMultiplier.applied() > before, ActionSpeedMultiplier.applied() - before)
	-- the server formula is Lua's maxTime * 20 ms; matches when the containers resolve in single player
	setMultiplier(1)
	local v = ActionSpeedMultiplier.serverDuration(player, T.plank, inv, bagInv, true)
	log("server vanilla", v, "lua vanilla * 20", (T.vanillaLua or 0) * 20)
	setMultiplier(20)
end

-- a real queued transfer, timed in game ms, for two multipliers
function T.transferStart(m)
	local player, inv, bagInv = setup()
	setMultiplier(m)
	-- start from the main inventory
	if T.plank:getContainer() ~= inv then
		T.plank:getContainer():Remove(T.plank)
		inv:AddItem(T.plank)
	end
	local run = { m = m, start = getTimestampMs() }
	T.runs[m] = run
	local a = ISInventoryTransferAction:new(player, T.plank, inv, bagInv)
	run.maxTime = a.maxTime
	a:setOnComplete(function() run.done = getTimestampMs() end)
	ISTimedActionQueue.add(a)
	log("transfer queued m=" .. m, "maxTime", a.maxTime)
end

function T.transferCheck(m)
	local run = T.runs[m]
	local _, _, bagInv = setup()
	check("plank arrived m=" .. m, T.plank:getContainer() == bagInv)
	check("transfer finished m=" .. m, run and run.done ~= nil)
	if run and run.done then
		run.ms = run.done - run.start
		log("transfer took ms m=" .. m, run.ms, "maxTime", run.maxTime)
	end
end

function T.compare()
	local slow, fast = T.runs[1], T.runs[4]
	if slow and fast and slow.ms and fast.ms then
		local ratio = slow.ms / math.max(1, fast.ms)
		log("real time ratio m=1 / m=4", ratio)
		check("m=4 at least 2.5x faster in real time", ratio >= 2.5, ratio)
	else
		check("both timed transfers finished", false)
	end
	setMultiplier(20)
end

-- general actions: adjustMaxTime divides by ActionSpeed, transfers stay out of it
local TestAction = ISBaseTimedAction:derive("ActionSpeedMultiplierTestAction")
function TestAction:isValid() return true end
function TestAction:perform()
	if self.onDone then self.onDone() end
	ISBaseTimedAction.perform(self)
end
function TestAction:new(character, time)
	local o = ISBaseTimedAction.new(self, character)
	o.maxTime = time
	o.stopOnWalk = false
	o.stopOnRun = false
	return o
end

function T.actionTimes()
	local player, inv, bagInv = setup()
	local times = {}
	for _, m in ipairs({ 1, 2, 4, 0.5 }) do
		setActionMultiplier(m)
		times[m] = TestAction:new(player, 100):adjustMaxTime(100)
	end
	log("action adjustMaxTime(100) by multiplier", times[1], times[2], times[4], times[0.5])
	near("action m=2", times[2], times[1] / 2)
	near("action m=4", times[4], times[1] / 4)
	near("action m=0.5 (slower)", times[0.5], times[1] * 2)

	setActionMultiplier(4)
	setMultiplier(1)
	local tr = ISInventoryTransferAction:new(player, T.plank, inv, bagInv)
	near("transfer action not divided by ActionSpeed", tr:adjustMaxTime(100), times[1])
	setActionMultiplier(100)
	near("never below 1", TestAction:new(player, 100):adjustMaxTime(1.5), 1)

	-- an action with its own clock (ISMilkAnimal-style timePerLiter): scaled once with maxTime
	setActionMultiplier(4)
	local clocked = TestAction:new(player, 100)
	clocked.timePerLiter = 40
	clocked.timer = 0
	clocked:adjustMaxTime(100)
	near("own clock timePerLiter divided", clocked.timePerLiter, 10)
	clocked:adjustMaxTime(100)
	near("own clock divided only once", clocked.timePerLiter, 10)
	check("other fields untouched", clocked.timer == 0)
	setActionMultiplier(20)
	setMultiplier(20)
end

-- ISGrabItemAction (pick up from the ground) follows TransferSpeed in single player
function T.grabTimes()
	local player = getPlayer()
	local sq = player:getCurrentSquare()
	local ok, w = pcall(function() return sq:AddWorldInventoryItem("Base.Plank", 0.5, 0.5, 0) end)
	local worldItem = ok and w and w:getWorldItem()
	if not worldItem then check("world item for grab", false) return end
	setMultiplier(4)
	local a = ISGrabItemAction:new(player, worldItem, 100)
	near("grab maxTime m=4", a.maxTime, 25)
	near("grab queue entry follows", a.queueList and a.queueList[1] and a.queueList[1].time, 25)
	pcall(function() sq:transmitRemoveItemFromSquare(worldItem) end)
	setMultiplier(20)
end

-- a real queued action through create()/adjustMaxTime, timed in game ms
function T.actionStart(m)
	local player = getPlayer()
	setActionMultiplier(m)
	local run = { m = m, start = getTimestampMs() }
	T.actionRuns = T.actionRuns or {}
	T.actionRuns[m] = run
	local a = TestAction:new(player, 150)
	a.onDone = function() run.done = getTimestampMs() end
	ISTimedActionQueue.add(a)
	log("test action queued m=" .. m)
end

function T.actionCheck(m)
	local run = T.actionRuns and T.actionRuns[m]
	check("test action finished m=" .. m, run and run.done ~= nil)
	if run and run.done then
		run.ms = run.done - run.start
		log("test action took ms m=" .. m, run.ms)
	end
end

function T.actionCompare()
	local slow, fast = T.actionRuns and T.actionRuns[1], T.actionRuns and T.actionRuns[4]
	if slow and fast and slow.ms and fast.ms then
		local ratio = slow.ms / math.max(1, fast.ms)
		log("action real time ratio m=1 / m=4", ratio)
		check("action m=4 at least 2.5x faster in real time", ratio >= 2.5, ratio)
	else
		check("both timed test actions finished", false)
	end
	setActionMultiplier(20)
end

-- batches: foldQueue on plain tables, then real queued transfers of 15 apples item by item and in one batch
local function setBulk(n) setOption("BulkTransferSize", n) end

function T.bulkFold()
	local fold = ActionSpeedMultiplierLua and ActionSpeedMultiplierLua.foldQueue
	check("foldQueue exposed", fold ~= nil)
	if not fold then return end
	local function list(n, t)
		local l = {}
		for i = 1, n do l[i] = { items = { "a" .. i }, time = t or 5, type = "x" } end
		return { queueList = l }
	end
	setBulk(20)
	local a = list(100, 5)
	local t = fold(a)
	check("100 items, size 20: 5 batches", #a.queueList == 5 and #a.queueList[1].items == 20, #a.queueList)
	near("batch time = 20 items' time", t, 100)
	local total = 0
	for _, e in ipairs(a.queueList) do total = total + e.time end
	near("total = 100 items' time", total, 500)
	check("item order kept", a.queueList[1].items[1] == "a1" and a.queueList[5].items[20] == "a100")
	check("second update: unchanged", fold(a) == nil)
	-- a vanilla bundle of 20 light items with one item's time keeps that time in total
	local c = { queueList = { { items = {}, time = 4, type = "n" }, { items = { "b" }, time = 6, type = "y" } } }
	for i = 1, 20 do c.queueList[1].items[i] = "n" .. i end
	fold(c)
	check("21 items, size 20: 2 batches", #c.queueList == 2, #c.queueList)
	near("bundle time split, not multiplied", c.queueList[1].time + c.queueList[2].time, 10)
	setBulk(1)
	check("size 1: vanilla", fold(list(50)) == nil)
	setBulk(20)
end

function T.bulkStart(n)
	local player, inv, bagInv = setup()
	setMultiplier(2)
	setBulk(n)
	T.apples = T.apples or {}
	for i = 1, 15 do
		local a = T.apples[i]
		if a and a:getContainer() then a:getContainer():Remove(a) end
		T.apples[i] = inv:AddItem("Base.Apple")
	end
	T.bulkRuns = T.bulkRuns or {}
	local run = { n = n, start = getTimestampMs(), exact = 0 }
	T.bulkRuns[n] = run
	for i = 1, 15 do
		local a = ISInventoryTransferAction:new(player, T.apples[i], inv, bagInv)
		run.exact = run.exact + (ActionSpeedMultiplierLua.exactTransferTime[T.apples[i]] or 0)
		ISTimedActionQueue.add(a)
	end
	log("batch queued n=" .. n, "sum of exact times", run.exact)
	-- onComplete blocks merging, so watch arrivals on tick
	T.bulkWatch = function()
		local now = getTimestampMs()
		for i = 1, 15 do
			if T.apples[i]:getContainer() == bagInv then
				run.first = run.first or now
				if i == 15 then run.done = run.done or now end
			end
		end
	end
	Events.OnTick.Add(T.bulkWatch)
end

function T.bulkCheck(n)
	local run = T.bulkRuns and T.bulkRuns[n]
	local _, _, bagInv = setup()
	if T.bulkWatch then Events.OnTick.Remove(T.bulkWatch); T.bulkWatch = nil end
	local arrived = 0
	for i = 1, 15 do if T.apples[i]:getContainer() == bagInv then arrived = arrived + 1 end end
	check("all 15 apples arrived n=" .. n, arrived == 15, arrived)
	check("transfer finished n=" .. n, run and run.done ~= nil)
	if run and run.done then
		run.ms = run.done - run.start
		run.spread = run.done - run.first
		log("15 apples took ms n=" .. n, run.ms, "first to last arrival ms", run.spread)
	end
end

-- The game keeps maxTime as an int (BaseAction.maxTime, LuaTimedActionNew.setTime(int)), so item by item
-- each apple's 4.8 ticks runs as 4 and the total comes out under the exact sum. A batch adds the exact
-- times first, so it should take the exact sum: compared with ms per tick from the plank run (transferStart(1)).
function T.bulkCompare()
	local seq, bulk, plank = T.bulkRuns and T.bulkRuns[1], T.bulkRuns and T.bulkRuns[20], T.runs[1]
	if seq and bulk and seq.ms and bulk.ms and plank and plank.ms and plank.maxTime then
		local msPerTick = plank.ms / plank.maxTime
		local ideal = bulk.exact * msPerTick
		local ratio = bulk.ms / ideal
		log("ms per tick", msPerTick, "ideal ms", ideal, "batch ms", bulk.ms, "item by item ms", seq.ms)
		check("batch takes the exact sum of item times (0.9-1.1x ideal)", ratio >= 0.9 and ratio <= 1.1, ratio)
		check("batch: apples arrive together", bulk.spread <= 100, bulk.spread)
		check("item by item: apples arrive spread out", seq.spread > 200, seq.spread)
	else
		check("plank and both batch runs finished", false)
	end
	setMultiplier(20)
	setBulk(20)
end

-- floor grabs: 15 different types (vanilla grabs up to 20 of one type in one item's time, any weight),
-- queued the way the context menu does; item by item vs one batch, against the exact sum
local GRAB_TYPES = { "Apple", "Banana", "Orange", "Carrots", "Potato", "Tomato", "Lemon", "Lime", "Peach",
	"Pear", "Cabbage", "Corn", "Eggplant", "Onion", "Grapefruit" }

function T.grabBulkStart(n)
	local player = getPlayer()
	local inv = player:getInventory()
	local sq = player:getCurrentSquare()
	setMultiplier(2)
	setBulk(n)
	T.grabRuns = T.grabRuns or {}
	local run = { n = n, exact = 0, items = {} }
	T.grabRuns[n] = run
	local exactTime = ActionSpeedMultiplierLua.exactTransferTime
	local worlds = {}
	for i, t in ipairs(GRAB_TYPES) do
		local ok, item = pcall(function() return sq:AddWorldInventoryItem("Base." .. t, 0.2 + (i % 5) * 0.15, 0.2 + math.floor(i / 5) * 0.2, 0) end)
		if ok and item and item:getWorldItem() then
			run.items[#run.items + 1] = item
			worlds[#worlds + 1] = item:getWorldItem()
		end
	end
	run.start = getTimestampMs()
	for _, w in ipairs(worlds) do
		local time = ISWorldObjectContextMenu.grabItemTime(player, w)
		ISTimedActionQueue.add(ISGrabItemAction:new(player, w, time))
		run.exact = run.exact + (exactTime[w] or 0)
	end
	log("grab queued n=" .. n, "items", #run.items, "sum of exact times", run.exact)
	T.grabWatch = function()
		local now = getTimestampMs()
		local got = 0
		for _, item in ipairs(run.items) do if item:getContainer() == inv then got = got + 1 end end
		if got > 0 then run.first = run.first or now end
		if got == #run.items then run.done = run.done or now end
	end
	Events.OnTick.Add(T.grabWatch)
end

function T.grabBulkCheck(n)
	local run = T.grabRuns and T.grabRuns[n]
	local inv = getPlayer():getInventory()
	if T.grabWatch then Events.OnTick.Remove(T.grabWatch); T.grabWatch = nil end
	if not run then check("grab run n=" .. n, false) return end
	local got = 0
	for _, item in ipairs(run.items) do if item:getContainer() == inv then got = got + 1 end end
	check("15 floor items picked up n=" .. n, #run.items == 15 and got == 15, got .. "/" .. #run.items)
	check("grab finished n=" .. n, run.done ~= nil)
	if run.done then
		run.ms = run.done - run.start
		run.spread = run.done - run.first
		log("15 grabs took ms n=" .. n, run.ms, "first to last pickup ms", run.spread)
	end
	-- clean up so the next run starts with the same inventory weight
	for _, item in ipairs(run.items) do
		if item:getContainer() then item:getContainer():Remove(item) end
	end
end

function T.grabBulkCompare()
	local seq, bulk, plank = T.grabRuns and T.grabRuns[1], T.grabRuns and T.grabRuns[20], T.runs[1]
	if seq and bulk and seq.ms and bulk.ms and plank and plank.ms and plank.maxTime then
		local msPerTick = plank.ms / plank.maxTime
		local ideal = bulk.exact * msPerTick
		local ratio = bulk.ms / ideal
		log("grab ms per tick", msPerTick, "ideal ms", ideal, "batch ms", bulk.ms, "item by item ms", seq.ms)
		check("grab batch takes the exact sum of item times (0.9-1.1x ideal)", ratio >= 0.9 and ratio <= 1.1, ratio)
		check("grab batch: items arrive together", bulk.spread <= 100, bulk.spread)
		check("grab item by item: items arrive spread out", seq.spread > 200, seq.spread)
	else
		check("plank and both grab runs finished", false)
	end
	setMultiplier(20)
	setBulk(20)
end

-- inventory transfers of 15 different types (main inventory -> school bag), item by item vs one batch
function T.mixStart(n)
	local player, inv, bagInv = setup()
	setMultiplier(2)
	setBulk(n)
	-- empty the bag of earlier runs' apples so both runs see the same bag weight
	for i = 1, 15 do
		local a = T.apples and T.apples[i]
		if a and a:getContainer() then a:getContainer():Remove(a) end
	end
	T.mixRuns = T.mixRuns or {}
	local run = { n = n, exact = 0, items = {} }
	T.mixRuns[n] = run
	for _, t in ipairs(GRAB_TYPES) do
		local item = inv:AddItem("Base." .. t)
		if item then run.items[#run.items + 1] = item end
	end
	local exactTime = ActionSpeedMultiplierLua.exactTransferTime
	run.start = getTimestampMs()
	for _, item in ipairs(run.items) do
		ISTimedActionQueue.add(ISInventoryTransferAction:new(player, item, inv, bagInv))
		run.exact = run.exact + (exactTime[item] or 0)
	end
	log("mix queued n=" .. n, "items", #run.items, "sum of exact times", run.exact)
	T.mixWatch = function()
		local now = getTimestampMs()
		local got = 0
		for _, item in ipairs(run.items) do if item:getContainer() == bagInv then got = got + 1 end end
		if got > 0 then run.first = run.first or now end
		if got == #run.items then run.done = run.done or now end
	end
	Events.OnTick.Add(T.mixWatch)
end

function T.mixCheck(n)
	local run = T.mixRuns and T.mixRuns[n]
	local _, _, bagInv = setup()
	if T.mixWatch then Events.OnTick.Remove(T.mixWatch); T.mixWatch = nil end
	if not run then check("mix run n=" .. n, false) return end
	local got = 0
	for _, item in ipairs(run.items) do if item:getContainer() == bagInv then got = got + 1 end end
	check("15 different items moved n=" .. n, #run.items == 15 and got == 15, got .. "/" .. #run.items)
	check("mix finished n=" .. n, run.done ~= nil)
	if run.done then
		run.ms = run.done - run.start
		run.spread = run.done - run.first
		log("15 different items took ms n=" .. n, run.ms, "first to last arrival ms", run.spread)
	end
	for _, item in ipairs(run.items) do
		if item:getContainer() then item:getContainer():Remove(item) end
	end
end

function T.mixCompare()
	local seq, bulk, plank = T.mixRuns and T.mixRuns[1], T.mixRuns and T.mixRuns[20], T.runs[1]
	if seq and bulk and seq.ms and bulk.ms and plank and plank.ms and plank.maxTime then
		local msPerTick = plank.ms / plank.maxTime
		local ideal = bulk.exact * msPerTick
		local ratio = bulk.ms / ideal
		log("mix ms per tick", msPerTick, "ideal ms", ideal, "batch ms", bulk.ms, "item by item ms", seq.ms)
		check("mix batch takes the exact sum of item times (0.9-1.1x ideal)", ratio >= 0.9 and ratio <= 1.1, ratio)
		check("mix batch: items arrive together", bulk.spread <= 100, bulk.spread)
		check("mix item by item: items arrive spread out", seq.spread > 200, seq.spread)
	else
		check("plank and both mix runs finished", false)
	end
	setMultiplier(20)
	setBulk(20)
end

-- Multiplayer batches, checked in single player by calling the pieces directly (no server here):
-- foldQueueMP (client side: regroup the -1-timed queue, first batch cut to what fits) and the Java
-- batch sum (server side: a transaction of several items takes their times added up, light bundles once).
local function freshItems(key, fullType, n, container)
	T[key] = T[key] or {}
	for i, it in ipairs(T[key]) do
		if it:getContainer() then it:getContainer():Remove(it) end
		T[key][i] = nil
	end
	for i = 1, n do T[key][i] = container:AddItem(fullType) end
	return T[key]
end

local function clearItems(key)
	for i, it in ipairs(T[key] or {}) do
		if it:getContainer() then it:getContainer():Remove(it) end
	end
	T[key] = {}
end

-- an empty schoolbag of its own, so earlier tests' items don't fill it
local function mpSetup()
	local player, inv = setup()
	if T.mpBag and T.mpBag:getContainer() then T.mpBag:getContainer():Remove(T.mpBag) end
	T.mpBag = inv:AddItem("Base.Bag_Schoolbag")
	return player, inv, T.mpBag:getInventory()
end

local function mpCleanup()
	if T.mpBag and T.mpBag:getContainer() then T.mpBag:getContainer():Remove(T.mpBag) end
	T.mpBag = nil
end

local function mpAction(player, items, src, dest, perEntry)
	local list = {}
	local k = 1
	while k <= #items do
		local e = { items = {}, time = -1, type = items[k]:getFullType() }
		for j = k, math.min(k + (perEntry or 1) - 1, #items) do e.items[#e.items + 1] = items[j] end
		list[#list + 1] = e
		k = k + (perEntry or 1)
	end
	return { queueList = list, character = player, srcContainer = src, destContainer = dest }
end

function T.mpFold()
	local L = ActionSpeedMultiplierLua
	check("foldQueueMP exposed", L ~= nil and L.foldQueueMP ~= nil and L.roomForBatch ~= nil)
	if not (L and L.foldQueueMP) then return end
	local player, inv, bagInv = mpSetup()
	setBulk(20)
	-- 30 apples, one entry each: batches of 20 and 10 (an empty schoolbag holds 20 apples)
	local apples = freshItems("mpApples", "Base.Apple", 30, inv)
	local a = mpAction(player, apples, inv, bagInv)
	check("30 apples folded", L.foldQueueMP(a) == true)
	check("30 apples: 2 batches 20 + 10", #a.queueList == 2 and #a.queueList[1].items == 20 and #a.queueList[2].items == 10,
		#a.queueList .. " " .. #a.queueList[1].items)
	check("batch times stay -1 (server-timed)", a.queueList[1].time == -1 and a.queueList[2].time == -1)
	check("batch type is the mod's", a.queueList[1].type == "ActionSpeedMultiplier.Batch")
	check("order kept", a.queueList[1].items[1] == apples[1] and a.queueList[2].items[10] == apples[30])
	check("second fold: unchanged", L.foldQueueMP(a) == false)
	-- vanilla bundles (one entry, several items) are flattened too
	local b = mpAction(player, apples, inv, bagInv, 15)
	L.foldQueueMP(b)
	check("2 entries of 15 -> 20 + 10", #b.queueList == 2 and #b.queueList[1].items == 20, #b.queueList)
	clearItems("mpApples")
	-- heavy items: the first batch stops where the bag would be full
	local planks = freshItems("mpPlanks", "Base.Plank", 12, inv)
	local c = mpAction(player, planks, inv, bagInv)
	L.foldQueueMP(c)
	local first = #c.queueList[1].items
	local w = 0
	for _, it in ipairs(c.queueList[1].items) do w = w + it:getUnequippedWeight() end
	local cap = bagInv:getEffectiveCapacity(player)
	local used = bagInv:getCapacityWeight()
	local plankW = planks[1]:getUnequippedWeight()
	log("12 planks into the schoolbag: first batch", first, "weight", w, "bag used", used, "capacity", cap)
	check("first batch fits the bag", first == 1 or used + w <= cap, used + w .. " <= " .. cap)
	check("first batch is as big as fits", first == 12 or used + w + plankW > cap or not bagInv:hasRoomFor(player, w + plankW),
		"first=" .. first)
	check("first batch smaller than 12", first < 12, first)
	local total = 0
	for _, e in ipairs(c.queueList) do total = total + #e.items end
	check("no plank lost", total == 12, total)
	clearItems("mpPlanks")
	-- not the multiplayer form (times not -1), size 1, a single item: left alone
	local d = { queueList = { { items = { "x" }, time = 5, type = "t" }, { items = { "y" }, time = 5, type = "t" } } }
	check("SP-timed entries left alone", L.foldQueueMP(d) == false and #d.queueList == 2)
	setBulk(1)
	local e = mpAction(player, freshItems("mpApples", "Base.Apple", 5, inv), inv, bagInv)
	check("size 1: vanilla", L.foldQueueMP(e) == false and #e.queueList == 5)
	clearItems("mpApples")
	mpCleanup()
	setBulk(20)
end

function T.mpServerTimes()
	if not (ActionSpeedMultiplier and ActionSpeedMultiplier.serverDurationList) then
		check("Java serverDurationList", false)
		return
	end
	local player, inv, bagInv = mpSetup()
	setBulk(20)
	setMultiplier(2)
	local function list(items)
		local l = ArrayList.new()
		for _, it in ipairs(items) do l:add(it) end
		return l
	end
	local planks = freshItems("mpPlanks", "Base.Plank", 5, inv)
	local one = ActionSpeedMultiplier.serverDurationList(player, list({ planks[1] }), inv, bagInv, 1)
	local vmax = ActionSpeedMultiplier.serverDurationList(player, list(planks), inv, bagInv, 1)
	local before = ActionSpeedMultiplier.batched()
	local sum = ActionSpeedMultiplier.serverDurationList(player, list(planks), inv, bagInv, 2)
	local patched = ActionSpeedMultiplier.serverDurationList(player, list(planks), inv, bagInv, 0)
	log("5 planks server ms: one", one, "vanilla (slowest)", vmax, "sum", sum, "patched", patched)
	check("one plank > 0", one > 0, one)
	near("vanilla takes the slowest (= one plank)", vmax, one)
	near("batch sum = 5 planks", sum, 5 * one)
	near("patched = sum / 2", patched, 5 * one / 2)
	check("batch counter ran", ActionSpeedMultiplier.batched() > before)
	-- 25 nails (light, one type): vanilla bundles 20 into one item's time, so 2 items' time
	local nails = freshItems("mpNails", "Base.Nails", 25, inv)
	local nail = ActionSpeedMultiplier.serverDurationList(player, list({ nails[1] }), inv, bagInv, 1)
	local nsum = ActionSpeedMultiplier.serverDurationList(player, list(nails), inv, bagInv, 2)
	log("25 nails server ms: one", nail, "sum", nsum, "nail weight", nails[1]:getWeight())
	near("25 nails = 2 bundles", nsum, 2 * nail)
	-- mixed: 5 planks + 20 nails = 5 planks + 1 nail
	local mixed = {}
	for _, p in ipairs(planks) do mixed[#mixed + 1] = p end
	for i = 1, 20 do mixed[#mixed + 1] = nails[i] end
	local msum = ActionSpeedMultiplier.serverDurationList(player, list(mixed), inv, bagInv, 2)
	near("5 planks + 20 nails = 5 planks + 1 nail", msum, 5 * one + nail)
	-- size 1: vanilla rule (slowest), divided
	setBulk(1)
	local off = ActionSpeedMultiplier.serverDurationList(player, list(planks), inv, bagInv, 0)
	near("size 1: slowest / 2 (vanilla rule)", off, one / 2)
	setBulk(20)
	-- the single-item path is unchanged
	near("single item patched = one / 2", ActionSpeedMultiplier.serverDurationList(player, list({ planks[1] }), inv, bagInv, 0), one / 2)
	clearItems("mpPlanks")
	clearItems("mpNails")
	mpCleanup()
	setMultiplier(20)
end

-- Grabbing eggs from a hutch (ISHutchGrabEgg, 1.2.1). A real hen hutch is built 3 squares from the player
-- (IsoHutch.new with HutchDefinitions "hutchhen", as ISHutch:create) and its first nest box filled with
-- eggs; if that fails, a stub nest box (a Lua table) and the floor object stand in, and the run says so.
-- Server path (no server here): adjustMaxTime(-1) must scale timePerEgg, and serverStart's
-- emulateAnimEvent period (captured by swapping the global for the call) must be 800 ms / ActionSpeed.
local EGG = "Base.Egg"

local function protect(on)
	local p = getPlayer()
	p:setGodMod(on)
	p:setInvisible(on)
	p:setZombiesDontAttack(on)
	if p.setGhostMode then p:setGhostMode(on) end
end

local function invEggs()
	return getPlayer():getInventory():getItemsFromFullType(EGG):size()
end

local function clearInvEggs()
	local inv = getPlayer():getInventory()
	local list = inv:getItemsFromFullType(EGG)
	for i = list:size() - 1, 0, -1 do inv:Remove(list:get(i)) end
end

local function stubNest()
	local nest = { eggs = {} }
	function nest:getEggsNb() return #self.eggs end
	function nest:removeEgg(i) return table.remove(self.eggs, (i or 0) + 1) end
	function nest:addEgg(e) self.eggs[#self.eggs + 1] = e end
	return nest
end

local function eggHutch()
	if T.hutch and T.nest then return T.hutch, T.nest end
	local player = getPlayer()
	local ok, hutch = pcall(function()
		local sq = getCell():getGridSquare(math.floor(player:getX()) + 3, math.floor(player:getY()) + 3, math.floor(player:getZ()))
		if not sq or not HutchDefinitions or not HutchDefinitions.hutchs["hutchhen"] then return nil end
		local def = HutchDefinitions.hutchs["hutchhen"]
		return IsoHutch.new(sq, false, def.baseSprite, def, nil)
	end)
	local nest = ok and hutch and hutch:getNestBox(0)
	if nest then
		T.realHutch = true
		T.hutch, T.nest = hutch, nest
	else
		log("real hutch not built (" .. tostring(hutch) .. "), using a stub nest box")
		T.realHutch = false
		T.hutch, T.nest = player:getCurrentSquare():getFloor(), stubNest()
	end
	return T.hutch, T.nest
end

local function fillNest(nest, n)
	while nest:getEggsNb() > 0 do nest:removeEgg(0) end
	for _ = 1, n do nest:addEgg(instanceItem(EGG)) end
	return nest:getEggsNb()
end

-- the period serverStart would give emulateAnimEvent (ms), or nil
local function serverPeriod(a)
	local saved = emulateAnimEvent
	local period
	emulateAnimEvent = function(_, p) period = p end
	local ok, err = pcall(a.serverStart, a)
	emulateAnimEvent = saved
	if not ok then log("serverStart failed", err) end
	return period
end

function T.eggUnit()
	protect(true)
	local player = getPlayer()
	check("ISHutchGrabEgg wrapped", ISHutchGrabEgg ~= nil and ISHutchGrabEgg._ASM_wrapped == true)
	check("timed actions not instant (debug cheat off)", not player:isTimedActionInstant())
	local hutch, nest = eggHutch()
	check("real hen hutch built", T.realHutch == true, tostring(hutch))
	check("nest box filled with 10 eggs", fillNest(nest, 10) == 10, nest:getEggsNb())

	-- single player: maxTime and the egg clock divided together
	setActionMultiplier(1)
	local v = ISHutchGrabEgg:new(player, nest, hutch)
	near("vanilla getDuration = 10 eggs * 40 + 5", v.maxTime, 405)
	local vt = v:adjustMaxTime(v.maxTime)
	near("m=1: timePerEgg stays 40", v.timePerEgg, 40)
	setActionMultiplier(20)
	local a = ISHutchGrabEgg:new(player, nest, hutch)
	local at = a:adjustMaxTime(a.maxTime)
	log("egg action time m=1", vt, "m=20", at)
	near("m=20: time / 20", at, vt / 20)
	near("m=20: timePerEgg 2", a.timePerEgg, 2)

	-- server: getDuration returns -1, NetTimedAction.start calls adjustMaxTime(-1), then serverStart
	setActionMultiplier(1)
	local s1 = ISHutchGrabEgg:new(player, nest, hutch)
	check("m=1: adjustMaxTime(-1) stays -1", s1:adjustMaxTime(-1) == -1)
	near("m=1: server period 800 ms (vanilla)", serverPeriod(s1), 800)
	setActionMultiplier(20)
	local s20 = ISHutchGrabEgg:new(player, nest, hutch)
	check("m=20: adjustMaxTime(-1) stays -1", s20:adjustMaxTime(-1) == -1)
	near("m=20: timePerEgg 2 after adjustMaxTime(-1)", s20.timePerEgg, 2)
	near("m=20: server period 40 ms", serverPeriod(s20), 40)
	s20:adjustMaxTime(-1)
	near("m=20: server clock divided only once", s20.timePerEgg, 2)

	-- other -1 actions with their own clock (ISMilkAnimal everywhere, watering on servers)
	local milk = TestAction:new(player, -1)
	milk.timePerLiter = 40
	check("-1 action keeps -1", milk:adjustMaxTime(-1) == -1)
	near("-1 action: timePerLiter divided", milk.timePerLiter, 2)
	local zero = TestAction:new(player, 0)
	zero.timePerLiter = 40
	zero:adjustMaxTime(0)
	near("0 (instant) action: clock untouched", zero.timePerLiter, 40)
	fillNest(nest, 0)
	clearInvEggs()
end

-- a real queued egg grab: n eggs at ActionSpeed m, timed until the last egg is in the inventory
function T.eggStart(m, n)
	protect(true)
	local player = getPlayer()
	local hutch, nest = eggHutch()
	clearInvEggs()
	fillNest(nest, n)
	setActionMultiplier(m)
	T.eggRuns = T.eggRuns or {}
	local run = { m = m, n = n, start = getTimestampMs() }
	T.eggRuns[m] = run
	local a = ISHutchGrabEgg:new(player, nest, hutch)
	run.action = a
	ISTimedActionQueue.add(a)
	T.eggWatch = function()
		protect(true)
		if not run.done and invEggs() >= n then run.done = getTimestampMs() end
		local q = ISTimedActionQueue.getTimedActionQueue(player)
		if not run.ended and (not q or not q.queue or #q.queue == 0) then run.ended = getTimestampMs() end
	end
	log("egg grab queued m=" .. m, "eggs", n, "maxTime", a.maxTime, "real hutch", tostring(T.realHutch))
end

function T.eggCheck(m)
	T.eggWatch = nil
	local run = T.eggRuns and T.eggRuns[m]
	if not run then check("egg run m=" .. m .. " started", false) return end
	local _, nest = eggHutch()
	check("egg box empty m=" .. m, nest:getEggsNb() == 0, nest:getEggsNb())
	check("all " .. run.n .. " eggs in the inventory m=" .. m, invEggs() == run.n, invEggs())
	check("egg action ended m=" .. m, run.ended ~= nil)
	if run.done then
		run.ms = run.done - run.start
		log("egg grab took ms m=" .. m, run.ms, "eggs", run.n, "action ended after ms", run.ended and (run.ended - run.start))
	end
	fillNest(nest, 0)
	clearInvEggs()
	setActionMultiplier(20)
end

function T.eggCompare()
	local slow, fast = T.eggRuns and T.eggRuns[1], T.eggRuns and T.eggRuns[20]
	if slow and fast and slow.ms and fast.ms then
		local ratio = slow.ms / math.max(1, fast.ms)
		log("egg real time ratio m=1 / m=20 (5 eggs each)", ratio)
		check("eggs m=20 at least 8x faster in real time", ratio >= 8, ratio)
	else
		check("both egg runs finished", false)
	end
end

function T.eggCleanup()
	T.eggWatch = nil
	if T.hutch and T.realHutch then
		local ok, err = pcall(function() T.hutch:removeHutch() end)
		check("test hutch removed", ok, tostring(err))
	end
	T.hutch, T.nest, T.realHutch = nil, nil, nil
	clearInvEggs()
	setActionMultiplier(20)
	protect(false)
	check("protection off", not getPlayer():isGodMod())
end

-- one OnTick handler at file level (a hot reload replaces it); the state lives in T.eggWatch
Events.OnTick.Add(function()
	if T.eggWatch then
		local ok, err = pcall(T.eggWatch)
		if not ok then log("egg watch failed", err); T.eggWatch = nil end
	end
end)

-- Repeated actions in batches (ActionBatchSize, 1.3.0). Real queued vanilla actions next to the player:
-- dirty bandages cleaned at a bucket on the floor, wet T-shirts wrung, sheets ripped with batch crafting
-- (ISEntityUI.HandcraftStartMultiple). The watcher records every new head of the queue, so a run shows how
-- many actions the game really started (batches and singles), and when the work was done.
local function setBatch(n) setOption("ActionBatchSize", n) end

local function countType(fullType)
	return getPlayer():getInventory():getCountTypeRecurse(fullType)
end

local function removeAll(fullType)
	local inv = getPlayer():getInventory()
	local items = inv:getAllTypeRecurse(fullType)
	for i = items:size() - 1, 0, -1 do
		local it = items:get(i)
		if it:getContainer() then it:getContainer():DoRemoveItem(it) end
	end
end

local function bucket()
	if T.bucketObj and T.bucketObj:getSquare() then
		local fc = T.bucketItem:getFluidContainer()
		if fc then
			fc:Empty()
			fc:addFluid("Water", 10)
		end
		return T.bucketObj
	end
	local player = getPlayer()
	local sq = getCell():getGridSquare(player:getX() + 1, player:getY(), player:getZ())
	local inv = player:getInventory()
	local item = inv:AddItem("Base.Bucket")
	inv:Remove(item)
	local fc = item:getFluidContainer()
	if fc then fc:addFluid("Water", 10) end
	sq:AddWorldInventoryItem(item, 0.5, 0.5, 0)
	T.bucketItem = item
	T.bucketObj = item:getWorldItem()
	return T.bucketObj
end

-- After a run with batches: the gauges moved together, and none is left raised.
local function gaugeChecks(name, run, leftItems)
	if not run.batches or run.batches == 0 then return end
	check("gauge: every unfinished item shows the batch progress " .. name,
		(run.gaugeN or 0) > 0 and (run.gaugeBad or 0) == 0,
		"samples=" .. tostring(run.gaugeN) .. " off=" .. tostring(run.gaugeBad) .. " first " .. tostring(run.gaugeBadAt))
	local multi = false
	for _, n in ipairs(run.sizes or {}) do if n > 1 then multi = true end end
	if multi then
		check("gauge: items still waiting rise too " .. name, (run.gaugeWaiting or 0) > 0, run.gaugeWaiting)
	end
	local raised = 0
	for _, it in ipairs(leftItems or {}) do if it:getJobDelta() > 0 then raised = raised + 1 end end
	check("gauge: none left raised " .. name, raised == 0, raised)
end

local function watchRun(run, doneFn)
	local player = getPlayer()
	run.heads, run.batches, run.sizes = 0, 0, {}
	local last
	T.batchWatch = function()
		protect(true)
		local q = ISTimedActionQueue.getTimedActionQueue(player)
		local head = q and q.queue and q.queue[1]
		if head and head ~= last then
			last = head
			run.heads = run.heads + 1
			if head.Type == "ISASMBatchAction" then
				run.batches = run.batches + 1
				table.insert(run.sizes, #head:getSubs())
			else
				table.insert(run.sizes, 1)
			end
		end
		-- one gauge per batch: every item of an inner action that has not ended shows the batch's progress
		if head and head.Type == "ISASMBatchAction" and head.action and head.begun and head.subs then
			local d = head.action:getJobDelta()
			local cfg = ASMBatch.types[head.innerType]
			for k, s in ipairs(head.subs) do
				if cfg and not head.ended[k] and not s._ASM_skipped then
					for _, p in ipairs(cfg.params) do
						local v = rawget(s, p)
						local list = {}
						local function take(x)
							if x == nil or type(x) ~= "userdata" then return end
							if instanceof(x, "InventoryItem") then table.insert(list, x)
							elseif instanceof(x, "ArrayList") then
								for i = 0, x:size() - 1 do
									if instanceof(x:get(i), "InventoryItem") then table.insert(list, x:get(i)) end
								end
							end
						end
						if type(v) == "table" then
							for _, x in pairs(v) do take(x) end
						else
							take(v)
						end
						for _, it in ipairs(list) do
							local g = it:getJobDelta()
							run.gaugeN = (run.gaugeN or 0) + 1
							if math.abs(g - d) > 0.05 then
								run.gaugeBad = (run.gaugeBad or 0) + 1
								run.gaugeBadAt = run.gaugeBadAt or ("sub " .. k .. " item " .. g .. " batch " .. d)
							end
							if not head.begun[k] and g > (run.gaugeWaiting or 0) then run.gaugeWaiting = g end
						end
					end
				end
			end
		end
		if run.cancelAt and head and head.action and not run.cancelled and head.action:getJobDelta() >= run.cancelAt then
			run.cancelled = true
			run.cancelDelta = head.action:getJobDelta()
			ISTimedActionQueue.clear(player)
		end
		if not run.done and doneFn() then run.done = getTimestampMs() end
		if not run.ended and (not head) then run.ended = getTimestampMs() end
	end
end

function T.batchUnit()
	protect(true)
	local player = getPlayer()
	check("batch option exists", getSandboxOptions():getOptionByName("ActionSpeedMultiplier.ActionBatchSize") ~= nil)
	check("batch default 10", ASMBatch ~= nil and ASMBatch.size() == 10, ASMBatch and ASMBatch.size())
	check("batch action class", ISASMBatchAction ~= nil)
	local n = 0
	for k, cfg in pairs(ASMBatch.types) do
		n = n + 1
		check("batch type class exists " .. k, _G[k] ~= nil)
		check("batch type params <= 10 " .. k, #cfg.params <= 10)
	end
	check("11 batch types", n == 11, n)

	removeAll("Base.BandageDirty")
	local water = bucket()
	-- 42.22.2 has no old recipe "Base.Clean Bandage" (bandages are cleaned with craftRecipe CleanBandage), so
	-- the vanilla ISCleanBandage menu path is unused; a stub recipe drives the class for the batch logic.
	local recipe = {
		getResult = function() return { getType = function() return "Base.Bandage" end } end,
		getTimeToMake = function() return 40 end,
		getName = function() return "Clean Bandage" end,
	}
	local acts = {}
	local q = { queue = {} }
	for i = 1, 7 do
		local it = player:getInventory():AddItem("Base.BandageDirty")
		local a = ISCleanBandage:new(player, it, water, recipe)
		acts[i] = a
		q.queue[i] = a
	end
	local cfg = ASMBatch.types.ISCleanBandage
	local subs = ASMBatch.collect(q, acts[1], cfg, 5)
	check("collect stops at the batch size", #subs == 5, #subs)
	local other = ISCleanBandage:new(player, acts[6].item, player, recipe)
	q.queue[3] = other
	check("collect stops at a different water object", #ASMBatch.collect(q, acts[1], cfg, 5) == 2)
	q.queue[3] = acts[3]
	local b = ASMBatch.build(subs)
	check("mask: item list, water and recipe fixed", b.mask == "LCC", b.mask)
	near("batch time = sum of the 5", b:getDuration(), acts[1]:getDuration() * 5)
	check("batch keeps the original actions", b.subs[3] == acts[3])
	-- server side: rebuilt from new's parameters only
	local s = ISASMBatchAction:new(player, b.innerType, b.count, b.mask, b.a1, b.a2, b.a3, b.a4, b.a5, b.a6, b.a7, b.a8, b.a9, b.a10)
	local ss = s:getSubs()
	check("server rebuild: 5 actions", #ss == 5, #ss)
	local same = #ss == 5
	for i = 1, #ss do
		if ss[i].item ~= acts[i].item or ss[i].waterObject ~= water or ss[i].Type ~= "ISCleanBandage" then same = false end
	end
	check("server rebuild: same items in order, same water", same)
	near("server rebuild: same time", s:getDuration(), b:getDuration())
	local bad = ISASMBatchAction:new(player, "ISFooAction", 3, "CCC")
	check("server refuses unknown inner types", #bad:getSubs() == 0)
	local big = ISASMBatchAction:new(player, "ISCleanBandage", 500, "CCC", acts[1].item, water, recipe)
	check("server refuses over 100", #big:getSubs() == 0)

	-- batch crafting: identical actions from one HandcraftLogic
	local cr = getScriptManager():getCraftRecipe("RipSheets")
	check("vanilla craft recipe RipSheets", cr ~= nil)
	if cr then
		removeAll("Base.Sheet")
		for _ = 1, 3 do player:getInventory():AddItem("Base.Sheet") end
		-- as the craft window (ISHandCraftPanel.new): manual input selection on, inputs filled from what is there
		local logic = HandcraftLogic.new(player, nil, nil)
		logic:setManualSelectInputs(true)
		logic:setContainers(ISInventoryPaneContextMenu.getContainers(player))
		logic:setRecipe(cr)
		logic:autoPopulateInputs()
		local hq = { queue = {} }
		for i = 1, 3 do hq.queue[i] = ISHandcraftAction.FromLogicMultiple(logic) end
		local hs = ASMBatch.collect(hq, hq.queue[1], ASMBatch.types.ISHandcraftAction, 10)
		check("craft actions join", #hs == 3, tostring(#hs) .. " " .. tostring(ASMBatch.whyNot(hq.queue[1], hq.queue[2])))
		if #hs == 3 then
			local hb = ASMBatch.build(hs)
			log("craft batch mask", hb.mask)
			local hr = ISASMBatchAction:new(player, hb.innerType, hb.count, hb.mask, hb.a1, hb.a2, hb.a3, hb.a4, hb.a5, hb.a6, hb.a7, hb.a8, hb.a9, hb.a10)
			local hrs = hr:getSubs()
			check("craft server rebuild: 3 actions with the recipe", #hrs == 3 and hrs[3].craftRecipe == cr, #hrs)
			near("craft batch time = 3 crafts", hb:getDuration(), hs[1]:getDuration() * 3)
		end
		removeAll("Base.Sheet")
	end
	removeAll("Base.BandageDirty")
end

-- Batch crafting through the craft window's path (ISEntityUI.HandcraftStartMultiple, then the queue).
-- recipe "CleanBandage": dirty bandages and a bucket of water in the inventory; "RipSheets": sheets.
-- n = batch size, qty crafts, m = action speed, cancelAt = job delta of the first batch to cancel at.
local CRAFTS = {
	CleanBandage = { input = "Base.BandageDirty", output = "Base.Bandage", per = 1 },
	RipSheets = { input = "Base.Sheet", output = "Base.RippedSheets", per = 10 },
}

local function waterBucket()
	local inv = getPlayer():getInventory()
	removeAll("Base.Bucket")
	removeAll("Base.BucketEmpty")
	local item = inv:AddItem("Base.Bucket")
	local fc = item and item:getFluidContainer()
	if fc then fc:Empty(); fc:addFluid("Water", 10) end
	T.waterItem = item
	return item
end

function T.craftStart(key, recipeName, n, qty, m, cancelAt)
	protect(true)
	local player = getPlayer()
	local c = CRAFTS[recipeName]
	removeAll(c.input)
	removeAll(c.output)
	T.waterItem = nil
	if recipeName == "CleanBandage" then waterBucket() end
	setBatch(n)
	setActionMultiplier(m or 20)
	for _ = 1, qty do player:getInventory():AddItem(c.input) end
	local logic = HandcraftLogic.new(player, nil, nil)
	logic:setManualSelectInputs(true)
	logic:setContainers(ISInventoryPaneContextMenu.getContainers(player))
	logic:setRecipe(getScriptManager():getCraftRecipe(recipeName))
	logic:autoPopulateInputs()
	local run = { key = key, recipe = recipeName, n = n, count = qty, start = getTimestampMs(), cancelAt = cancelAt,
		heads = 0, batches = 0, sizes = {} }
	run.water0 = T.waterItem and T.waterItem:getFluidContainer() and T.waterItem:getFluidContainer():getAmount()
	T.batchRuns = T.batchRuns or {}
	T.batchRuns[key] = run
	local acts = ISEntityUI.HandcraftStartMultiple(player, logic, false, qty, true)
	run.queued = acts and #acts or 0
	watchRun(run, function() return countType(c.input) == 0 end)
	log("craft queued", key, recipeName, "batch", n, "qty", qty, "m", m or 20, "actions", run.queued)
end

function T.craftCheck(key)
	local run = T.batchRuns and T.batchRuns[key]
	T.batchWatch = nil
	if not run then check("craft run " .. key .. " started", false) return end
	local c = CRAFTS[run.recipe]
	local left, made = countType(c.input), countType(c.output)
	local done = run.count - left
	log("craft run", key, "heads", run.heads, "batches", run.batches, "sizes", table.concat(run.sizes, ","),
		"inputs left", left, "outputs", made)
	check("craft: queued " .. run.count .. " actions " .. key, run.queued == run.count, run.queued)
	check("craft: outputs match the inputs used " .. key, made == done * c.per, made .. " for " .. done)
	do
		local leftItems = {}
		local all = getPlayer():getInventory():getItems()
		for i = 0, all:size() - 1 do
			if all:get(i):getFullType() == c.input then table.insert(leftItems, all:get(i)) end
		end
		gaugeChecks(key, run, leftItems)
	end
	if run.water0 then
		local used = run.water0 - T.waterItem:getFluidContainer():getAmount()
		near("craft: 0.5 water per bandage " .. key, used, 0.5 * done, 0.02)
	end
	if run.cancelAt then
		local want = run.cancelDelta and math.floor(run.cancelDelta * math.min(run.n, run.count) + 1e-6) or -1
		check("cancel: crafts whose share had passed are done (+-1) " .. key,
			run.cancelled and math.abs(done - want) <= 1,
			"done=" .. done .. " want=" .. want .. " delta=" .. tostring(run.cancelDelta))
		check("cancel: nothing done after the cancel " .. key, done <= math.min(run.n, run.count), done)
	else
		check("craft: all done " .. key, left == 0, left)
		local wantHeads = run.n > 1 and math.ceil(run.count / run.n) or run.count
		check("craft: actions started " .. key, run.heads == wantHeads, run.heads .. " want " .. wantHeads)
		if run.done then run.ms = run.done - run.start; log("craft run took ms", key, run.ms) end
	end
	removeAll(c.input)
	removeAll(c.output)
	setBatch(10)
	setActionMultiplier(20)
end

function T.craftCompare(batched, single)
	local b, s = T.batchRuns and T.batchRuns[batched], T.batchRuns and T.batchRuns[single]
	if b and s and b.ms and s.ms then
		log("craft real time batched / one by one", b.ms, s.ms, b.ms / math.max(1, s.ms))
		check("batched crafts not slower than one by one (+10%)", b.ms <= s.ms * 1.1, b.ms .. " vs " .. s.ms)
	else
		check("both craft runs finished", false)
	end
end

function T.wringStart(n, count)
	protect(true)
	local player = getPlayer()
	removeAll("Base.Tshirt_DefaultTEXTURE")
	setBatch(n)
	local run = { key = "wring", n = n, count = count, start = getTimestampMs() }
	T.batchRuns = T.batchRuns or {}
	T.batchRuns.wring = run
	local items = {}
	for i = 1, count do
		local it = player:getInventory():AddItem("Base.Tshirt_DefaultTEXTURE")
		it:setWetness(100)
		items[i] = it
		ISTimedActionQueue.add(ISWringClothing:new(player, it))
	end
	run.items = items
	watchRun(run, function()
		for _, it in ipairs(items) do if it:getWetness() > 10 then return false end end
		return true
	end)
	log("wring queued batch", n, "count", count)
end

function T.wringCheck()
	local run = T.batchRuns and T.batchRuns.wring
	T.batchWatch = nil
	if not run then check("wring run started", false) return end
	local wet = 0
	for _, it in ipairs(run.items) do if it:getWetness() > 10 then wet = wet + 1 end end
	log("wring run heads", run.heads, "sizes", table.concat(run.sizes, ","))
	check("wring: all wrung", wet == 0, wet)
	gaugeChecks("wring", run, run.items)
	check("wring: actions started", run.heads == math.ceil(run.count / run.n), run.heads)
	removeAll("Base.Tshirt_DefaultTEXTURE")
	setBatch(10)
end

function T.batchCleanup()
	T.batchWatch = nil
	if T.bucketObj and T.bucketObj:getSquare() then
		local sq = T.bucketObj:getSquare()
		pcall(function() sq:transmitRemoveItemFromSquare(T.bucketObj) end)
		pcall(function() sq:getWorldObjects():remove(T.bucketObj); sq:getObjects():remove(T.bucketObj) end)
	end
	T.bucketObj, T.bucketItem = nil, nil
	removeAll("Base.Bucket")
	T.waterItem = nil
	setBatch(10)
	setActionMultiplier(20)
	protect(false)
	check("batch: protection off", not getPlayer():isGodMod())
end

Events.OnTick.Add(function()
	if T.batchWatch then
		local ok, err = pcall(T.batchWatch)
		if not ok then log("batch watch failed", err); T.batchWatch = nil end
	end
end)

-- Reloading (1.3.2). Reload actions return -1 from getDuration: in single player the animation sets the pace
-- (m_SpeedScale = character variable ReloadSpeed), on a server serverStart's emulateAnimEvent periods
-- (base ms / ReloadSpeed). The mod multiplies ReloadSpeed after initVars of the four loading actions;
-- racking stays vanilla. Real runs: bullets into a 9mm magazine, a magazine into an empty pistol, shells into
-- an empty pump shotgun, at 1x and 20x (real time compared), and 15 bullets at 100x (the loop clock fix).
local function reloadSpeedNow() return getPlayer():getVariableFloat("ReloadSpeed", 1.0) end

local function vanillaReloadSpeed(rack)
	-- the vanilla function, not wrapped: what the game sets before the mod multiplies
	ISReloadWeaponAction.setReloadSpeed(getPlayer(), rack)
	return reloadSpeedNow()
end

local RELOAD_ITEMS = { "Base.Pistol", "Base.Shotgun", "Base.9mmClip", "Base.Bullets9mm", "Base.ShotgunShells" }

local function reloadClear()
	local p = getPlayer()
	p:setPrimaryHandItem(nil)
	p:setSecondaryHandItem(nil)
	for _, t in ipairs(RELOAD_ITEMS) do removeAll(t) end
	T.reloadGun, T.reloadMag = nil, nil
end

local function emptyGun(fullType)
	local p = getPlayer()
	local gun = p:getInventory():AddItem(fullType)
	gun:setCurrentAmmoCount(0)
	gun:setRoundChambered(false)
	gun:setSpentRoundChambered(false)
	gun:setSpentRoundCount(0)
	gun:setJammed(false)
	if gun.setContainsClip then gun:setContainsClip(false) end
	p:setPrimaryHandItem(gun)
	if fullType == "Base.Shotgun" then p:setSecondaryHandItem(gun) end
	return gun
end

local function addRounds(fullType, n)
	local inv = getPlayer():getInventory()
	for _ = 1, n do inv:AddItem(fullType) end
end

-- every emulateAnimEvent/Once period serverStart sets, by event name
local function serverPeriods(a)
	local saved, savedOnce = emulateAnimEvent, emulateAnimEventOnce
	local periods = {}
	emulateAnimEvent = function(_, p, ev) periods[ev] = p end
	emulateAnimEventOnce = function(_, p, ev) periods[ev] = p end
	local ok, err = pcall(a.serverStart, a)
	emulateAnimEvent, emulateAnimEventOnce = saved, savedOnce
	if not ok then log("serverStart failed", err) end
	return periods
end

function T.reloadUnit()
	protect(true)
	reloadClear()
	local p = getPlayer()
	local pistol = emptyGun("Base.Pistol")
	local mag = p:getInventory():AddItem("Base.9mmClip")
	addRounds("Base.Bullets9mm", 5)
	for _, name in ipairs(ActionSpeedMultiplierLua.RELOAD_TYPES) do
		check("reload: initVars wrapped " .. name, _G[name] ~= nil and _G[name]._ASM_reloadWrapped == true)
	end
	check("reload: seven reload classes listed", #ActionSpeedMultiplierLua.RELOAD_TYPES == 7)

	setActionMultiplier(20)
	local v = vanillaReloadSpeed(false)
	local vr = vanillaReloadSpeed(true)
	log("vanilla ReloadSpeed load", v, "rack", vr)
	local actions = {
		ISInsertMagazine = ISInsertMagazine:new(p, pistol, mag),
		ISLoadBulletsInMagazine = ISLoadBulletsInMagazine:new(p, mag, 5),
		ISUnloadBulletsFromMagazine = ISUnloadBulletsFromMagazine:new(p, mag),
		ISReloadWeaponAction = ISReloadWeaponAction:new(p, pistol),
		ISEjectMagazine = ISEjectMagazine:new(p, pistol),
		ISUnloadBulletsFromFirearm = ISUnloadBulletsFromFirearm:new(p, pistol),
	}
	for name, a in pairs(actions) do
		vanillaReloadSpeed(false)
		a:initVars()
		near("reload: " .. name .. " ReloadSpeed x20", reloadSpeedNow(), v * 20)
		vanillaReloadSpeed(false)
		a:initVars()
		near("reload: " .. name .. " initVars twice is still x20 (set afresh)", reloadSpeedNow(), v * 20)
	end
	ISRackFirearm:new(p, pistol):initVars()
	near("reload: racking ReloadSpeed = vanilla rack x20", reloadSpeedNow(), vr * 20)

	setActionMultiplier(1)
	ISInsertMagazine:new(p, pistol, mag):initVars()
	near("reload: x1 = vanilla ReloadSpeed", reloadSpeedNow(), v)

	-- server periods (no server here: serverStart with the emulators swapped out)
	setActionMultiplier(20)
	local per = serverPeriods(ISLoadBulletsInMagazine:new(p, mag, 5))
	near("reload: server bullet period 500 ms / (vanilla x20)", per.InsertBullet, 500 / (v * 20))
	near("reload: server loadFinished period 550 ms / (vanilla x20)", per.loadFinished, 550 / (v * 20))
	per = serverPeriods(ISInsertMagazine:new(p, pistol, mag))
	near("reload: server insert magazine 1500 ms / (vanilla x20)", per.loadFinished, 1500 / (v * 20))
	per = serverPeriods(ISEjectMagazine:new(p, pistol))
	near("reload: server eject magazine 1200 ms / (vanilla x20)", per.unloadFinished, 1200 / (v * 20))
	per = serverPeriods(ISRackFirearm:new(p, pistol))
	near("reload: server rack (handgun) 1200 ms / (vanilla rack x20)", per.rackingFinished, 1200 / (vr * 20))
	setActionMultiplier(1)
	per = serverPeriods(ISLoadBulletsInMagazine:new(p, mag, 5))
	near("reload: server bullet period x1 = vanilla 500 ms / vanilla", per.InsertBullet, 500 / v)

	-- loop clock: one frame covering a whole loop must clear loadedThisLoop (vanilla misses it)
	local delta = p:getAnimationTimeDelta()
	if delta > 0 then
		local a = ISLoadBulletsInMagazine:new(p, mag, 5)
		a.updateLoadBulletsTime, a.loadedThisLoop = 0.3, true
		p:setVariable("ReloadSpeed", 1.0 / delta + 0.2 / delta) -- step 1.2: lands at 0.5, past 0.3
		a:updateLoadingTime()
		check("reload: a step over a whole loop clears loadedThisLoop", a.loadedThisLoop == false, "time " .. tostring(a.updateLoadBulletsTime))
		a.updateLoadBulletsTime, a.loadedThisLoop = 0.3, true
		p:setVariable("ReloadSpeed", 0.1 / delta) -- step 0.1: same loop
		a:updateLoadingTime()
		check("reload: a small step keeps loadedThisLoop", a.loadedThisLoop == true)
		local u = ISUnloadBulletsFromMagazine:new(p, mag)
		u.updateLoadBulletsTime, u.unloadedThisLoop = 0.3, true
		p:setVariable("ReloadSpeed", 1.2 / delta)
		u:updateLoadingTime()
		check("reload: unload loop clock too", u.unloadedThisLoop == false)
	else
		check("reload: animation time delta > 0 for the loop clock check", false, delta)
	end
	vanillaReloadSpeed(false)
	setActionMultiplier(20)
	reloadClear()
end

-- kind: "mag" (n bullets into an empty 9mm magazine), "insert" (full magazine into an empty pistol),
-- "shells" (n shells into an empty shotgun), "rkey" (R key on a pistol holding an empty magazine, a full one in
-- the inventory: eject, insert, rack). done = the rounds are in (rkey: also chambered); ended = the queue is
-- empty (insert and shells are followed by a rack).
function T.reloadStart(kind, m, n)
	protect(true)
	reloadClear()
	local p = getPlayer()
	setActionMultiplier(m)
	local a, doneFn
	if kind == "mag" then
		local mag = p:getInventory():AddItem("Base.9mmClip")
		mag:setCurrentAmmoCount(0)
		addRounds("Base.Bullets9mm", n)
		a = ISLoadBulletsInMagazine:new(p, mag, n)
		doneFn = function() return mag:getCurrentAmmoCount() >= n end
		T.reloadMag = mag
	elseif kind == "insert" then
		local gun = emptyGun("Base.Pistol")
		local mag = p:getInventory():AddItem("Base.9mmClip")
		mag:setCurrentAmmoCount(n)
		a = ISInsertMagazine:new(p, gun, mag)
		doneFn = function() return gun:isContainsClip() end
		T.reloadGun = gun
	elseif kind == "rkey" then
		-- R key (BeginAutomaticReload): eject the empty magazine, insert the full one, rack; measured to the end
		local gun = emptyGun("Base.Pistol")
		gun:setContainsClip(true)
		local mag = p:getInventory():AddItem("Base.9mmClip")
		mag:setCurrentAmmoCount(n)
		T.reloadGun = gun
		doneFn = function() return gun:isContainsClip() and gun:isRoundChambered() and gun:getCurrentAmmoCount() >= n - 1 end
	else
		local gun = emptyGun("Base.Shotgun")
		addRounds("Base.ShotgunShells", n)
		a = ISReloadWeaponAction:new(p, gun)
		doneFn = function() return gun:getCurrentAmmoCount() >= n end
		T.reloadGun = gun
	end
	T.reloadRuns = T.reloadRuns or {}
	local key = kind .. m
	local run = { kind = kind, m = m, n = n, start = getTimestampMs() }
	T.reloadRuns[key] = run
	if a then
		ISTimedActionQueue.add(a)
	else
		ISReloadWeaponAction.BeginAutomaticReload(p, T.reloadGun)
	end
	T.reloadWatch = function()
		protect(true)
		if not run.done and doneFn() then run.done = getTimestampMs() end
		local q = ISTimedActionQueue.getTimedActionQueue(p)
		if not run.ended and (not q or not q.queue or #q.queue == 0) then run.ended = getTimestampMs() end
		if run.ended and not run.speed then run.speed = reloadSpeedNow() end
	end
	log("reload queued", key, "rounds", n)
end

function T.reloadCheck(kind, m)
	T.reloadWatch = nil
	local key = kind .. m
	local run = T.reloadRuns and T.reloadRuns[key]
	if not run then check("reload run " .. key .. " started", false) return end
	check("reload " .. key .. ": rounds in", run.done ~= nil)
	check("reload " .. key .. ": queue empty (action ended, no stall)", run.ended ~= nil)
	if run.done then
		run.ms = run.done - run.start
		log("reload took ms", key, run.ms, "rounds", run.n, "queue empty after ms", run.ended and (run.ended - run.start))
	end
	ISTimedActionQueue.clear(getPlayer())
	reloadClear()
	setActionMultiplier(20)
end

function T.reloadCompare(kind, minRatio, toEnd)
	local slow, fast = T.reloadRuns and T.reloadRuns[kind .. 1], T.reloadRuns and T.reloadRuns[kind .. 20]
	if toEnd and slow and fast and slow.ended and fast.ended then
		-- the whole queue (with its rack)
		local ratio = (slow.ended - slow.start) / math.max(1, fast.ended - fast.start)
		log("reload real time ratio to queue end", kind, "m=1 / m=20", ratio, "ms", slow.ended - slow.start, fast.ended - fast.start)
		check("reload " .. kind .. ": whole queue m=20 at least " .. minRatio .. "x faster", ratio >= minRatio, ratio)
	elseif slow and fast and slow.ms and fast.ms then
		local ratio = slow.ms / math.max(1, fast.ms)
		log("reload real time ratio", kind, "m=1 / m=20", ratio, "ms", slow.ms, fast.ms)
		check("reload " .. kind .. ": m=20 at least " .. minRatio .. "x faster in real time", ratio >= minRatio, ratio)
	else
		check("reload " .. kind .. ": both runs finished", false)
	end
end

function T.reloadCleanup()
	T.reloadWatch = nil
	ISTimedActionQueue.clear(getPlayer())
	reloadClear()
	setActionMultiplier(20)
	vanillaReloadSpeed(false)
	protect(false)
	check("reload: protection off", not getPlayer():isGodMod())
end

Events.OnTick.Add(function()
	if T.reloadWatch then
		local ok, err = pcall(T.reloadWatch)
		if not ok then log("reload watch failed", err); T.reloadWatch = nil end
	end
end)

-- Other actions (1.3.2, ActionSpeedMultiplier_Actions.lua and the BuildAction patch). Unit checks call the
-- wrapped functions with stubs where the vanilla code would need a real tree, door, vehicle or server; real
-- queued runs: towel drying and hutch floor cleaning at 1x / 20x (and 20x without the clock fix, the cause).
function T.otherUnit()
	protect(true)
	local p = getPlayer()
	local inv = p:getInventory()
	local A = ActionSpeedMultiplierLua

	-- Java: server build time (BuildAction.getDuration) divided by ActionSpeed
	setActionMultiplier(20)
	local item = setmetatable({}, { Type = "ISWoodenWall" })
	local vanillaMs = ActionSpeedMultiplier.buildDuration(p, item, true)
	local patchedMs = ActionSpeedMultiplier.buildDuration(p, item, false)
	check("build: vanilla server build time read", vanillaMs > 20, vanillaMs)
	near("build: server build time / 20", patchedMs, math.max(20, vanillaMs / 20))
	setActionMultiplier(1)
	near("build: x1 = vanilla", ActionSpeedMultiplier.buildDuration(p, item, false), vanillaMs)
	setActionMultiplier(20)
	log("build ms vanilla", vanillaMs, "patched", patchedMs, "applied", ActionSpeedMultiplier.buildApplied())

	-- towel clock (useDelay) divided with the time
	local towel = inv:AddItem("Base.BathTowel")
	local d = ISDryMyself:new(p, towel)
	local delay = d.useDelay
	d:adjustMaxTime(d.maxTime)
	near("towel: useDelay / 20", d.useDelay, delay / 20)
	inv:Remove(towel)

	-- repeats: m per event, fractions carried
	local seq = {}
	setActionMultiplier(2.5)
	local o = {}
	for i = 1, 4 do seq[i] = A.repeats(o) end
	check("repeats x2.5 = 2,3,2,3", table.concat(seq, ",") == "2,3,2,3", table.concat(seq, ","))
	setActionMultiplier(0.5)
	o = {}
	for i = 1, 4 do seq[i] = A.repeats(o) end
	check("repeats x0.5 = 0,1,0,1", table.concat(seq, ",") == "0,1,0,1", table.concat(seq, ","))

	-- kindling: the campfire is left to vanilla (it queues its own next attempt); a BBQ attempt that ends unlit
	-- queues the next one when the time was divided
	setActionMultiplier(20)
	check("kindling: campfire not wrapped (no roll change)", ISLightFromKindle == nil or ISLightFromKindle._ASM_w_rolls == nil)
	check("kindling: BBQ retry wrapped", ISBBQLightFromKindle._ASM_w_retry == true)
	local plank = inv:AddItem("Base.Plank")
	local stick = inv:AddItem("Base.TreeBranch2")
	local bbqState = { lit = false, fuel = true }
	local bbq = { getObjectIndex = function() return 3 end, isLit = function() return bbqState.lit end,
		hasFuel = function() return bbqState.fuel end }
	local function bbqPerform(scaled, item)
		local queued = {}
		local savedPerform, savedAdd = ISBaseTimedAction.perform, ISTimedActionQueue.add
		ISBaseTimedAction.perform = function() end
		ISTimedActionQueue.add = function(x) queued[#queued + 1] = x end
		local a = ISBBQLightFromKindle:new(p, plank, item, bbq)
		a._ASM_clocksScaled = scaled or nil
		local ok, err = pcall(function() a:perform() end)
		ISBaseTimedAction.perform, ISTimedActionQueue.add = savedPerform, savedAdd
		if not ok then log("bbq perform failed", err) end
		return queued
	end
	local q = bbqPerform(true, stick)
	check("kindling: BBQ unlit, sped up -> next attempt queued", #q == 1 and q[1].Type == "ISBBQLightFromKindle"
		and q[1].item == stick and q[1].plank == plank and q[1].bbq == bbq, #q)
	check("kindling: BBQ vanilla speed -> nothing queued (vanilla)", #bbqPerform(false, stick) == 0)
	bbqState.lit = true
	check("kindling: BBQ lit -> nothing queued", #bbqPerform(true, stick) == 0)
	bbqState.lit, bbqState.fuel = false, false
	check("kindling: BBQ without fuel -> nothing queued", #bbqPerform(true, stick) == 0)
	bbqState.fuel = true
	inv:Remove(stick)
	inv:Remove(plank)

	-- crowbar: m attempts per event while "struggle", stops at success
	local stub = { forceSucceeded = function() end, forceStopped = function() end }
	local savedState = ForceOpenState
	ForceOpenState = { instance = function() return stub end }
	-- ISBaseTimedAction.new sets cls.__index; these stubs skip new
	local function inst(cls, fields) cls.__index = cls; return setmetatable(fields, cls) end
	local fo = inst(ISForceOpen, { character = p })
	fo.forceComplete = function() end
	fo.forceStop = function() end
	local attempts = 0
	fo.attempt = function() attempts = attempts + 1; return "struggle" end
	fo:animEvent("ForceOpenAttempt")
	check("crowbar x20: 20 attempts in one event", attempts == 20, attempts)
	attempts = 0
	fo.attempt = function() attempts = attempts + 1; return attempts >= 3 and "success" or "struggle" end
	fo:animEvent("ForceOpenAttempt")
	check("crowbar x20: stops at the success", attempts == 3, attempts)
	setActionMultiplier(1)
	attempts = 0
	fo.attempt = function() attempts = attempts + 1; return "struggle" end
	fo:animEvent("ForceOpenAttempt")
	check("crowbar x1: one attempt", attempts == 1, attempts)
	ForceOpenState = savedState
	setActionMultiplier(20)

	-- tree: m hits per event, stops when the tree is down
	local axe = inv:AddItem("Base.Axe")
	local hitsOnTree = 0
	local tree = {
		WeaponHit = function() hitsOnTree = hitsOnTree + 1 end,
		getObjectIndex = function() return hitsOnTree >= 7 and -1 or 3 end,
		getHealth = function() return 100 - hitsOnTree end,
	}
	local ct = inst(ISChopTreeAction, { character = p, axe = axe, tree = tree })
	ct.forceComplete = function() end
	local ok, err = pcall(function() ct:animEvent("ChopTree") end)
	check("tree x20: one event ran", ok, tostring(err))
	check("tree x20: hits until down (7)", hitsOnTree == 7, hitsOnTree)
	hitsOnTree = -100 -- standing for a while
	local before = hitsOnTree
	setActionMultiplier(1)
	pcall(function() ct:animEvent("ChopTree") end)
	check("tree x1: one hit per event", hitsOnTree - before == 1, hitsOnTree - before)
	setActionMultiplier(20)
	inv:Remove(axe)

	-- vehicle washing: the accumulator gets m frames' worth
	local wv = inst(ISWashVehicle, { character = p, accumulator = 0, id = 0,
		vehicle = { getBloodIntensity = function() return 0 end } })
	wv.forceComplete = function() end
	local mult = getGameTime():getMultiplier()
	wv:updateWashing()
	near("wash: accumulator + multiplier x 19 before the original", wv.accumulator, mult * 19, 0.02)

	-- book you cannot learn from: pageTimer gets m frames' worth
	local book = inv:AddItem("Base.BookCarpentry5")
	local rb = ISReadABook:new(p, book)
	rb:adjustMaxTime(rb.maxTime)
	rb.forceStop = function() end
	rb.getJobDelta = function() return 0 end -- no Java action behind this one (not queued)
	rb.pageTimer = 0
	ok, err = pcall(function() rb:update() end)
	check("book: update ran", ok, tostring(err))
	near("book: pageTimer = 20 frames' worth", rb.pageTimer, 20 * getGameTime():getMultiplier(), 0.05)
	inv:Remove(book)

	-- fish pickup: added at complete when the update never got there
	local rod = inv:AddItem("Base.FishingRod")
	local fish = instanceItem("Base.LargemouthBass")
	local pf = ISPickupFishAction:new(p, rod, fish)
	pf:complete()
	check("fish: added at complete", inv:contains(fish))
	local fish2 = instanceItem("Base.LargemouthBass")
	local pf2 = ISPickupFishAction:new(p, rod, fish2)
	pf2.fishInInv = true
	pf2:complete()
	check("fish: not added twice", not inv:contains(fish2))
	inv:Remove(fish)
	inv:Remove(rod)

	-- pouring drainables together: finished at complete
	local tapeA = inv:AddItem("Base.DuctTape")
	local tapeB = inv:AddItem("Base.DuctTape")
	tapeA:setUsedDelta(0.5)
	tapeB:setUsedDelta(0.25)
	local cd = ISConsolidateDrainable:new(p, tapeA, tapeB, nil)
	local intoTarget = cd.intoTarget
	cd:complete()
	near("pour: into item at its target", tapeB:getCurrentUsesFloat(), intoTarget, 0.02)
	removeAll("Base.DuctTape")

	check("clock: catch-up wrapped on 7 classes", #A.CLOCK_TYPES == 7 and ISShearAnimal._ASM_w_clockUpdate == true
		and ISAddWaterToTrough._ASM_w_clockPerform == true)
	setActionMultiplier(20)
end

-- soaked as vanilla does it (Challenge/AReallyCDDAy.lua:76): every body part, then the stat; a step of its own,
-- some frames before the towel run
function T.wetMe()
	local p = getPlayer()
	-- god mode keeps the character dry: off for the towel runs (the harness still keeps invisible, ghost and
	-- zombies-don't-attack on every tick)
	p:setGodMod(false)
	local parts = p:getBodyDamage():getBodyParts()
	local mx = CharacterStat.WETNESS:getMaximumValue()
	for i = 0, parts:size() - 1 do parts:get(i):setWetness(mx) end
	p:getStats():set(CharacterStat.WETNESS, mx)
end

-- Towel: n uses; Hutch floor: dirt cleaned. kind "dry" or "hutch"; fixOff runs without the clock catch-up.
function T.otherStart(kind, m, fixOff)
	protect(true)
	local p = getPlayer()
	if kind == "dry" then p:setGodMod(false) end
	local inv = p:getInventory()
	setActionMultiplier(m)
	ActionSpeedMultiplierLua.clockFixOff = fixOff and true or nil
	T.otherRuns = T.otherRuns or {}
	local key = kind .. m .. (fixOff and "off" or "")
	local run = { kind = kind, m = m, start = getTimestampMs() }
	T.otherRuns[key] = run
	local a
	if kind == "dry" then
		removeAll("Base.BathTowel")
		local towel = inv:AddItem("Base.BathTowel")
		-- wetted by T.wetMe() at least a few frames before (used in the same frame, one towel use took the stat to 0)
		run.wetBefore = p:getStats():get(CharacterStat.WETNESS)
		run.usesBefore = towel:getCurrentUsesFloat()
		run.towel = towel
		a = ISDryMyself:new(p, towel)
	else
		local hutch = eggHutch()
		hutch:setHutchDirt(10)
		waterBucket()
		run.hutch = hutch
		run.dirtBefore = hutch:getHutchDirt()
		a = ISHutchCleanFloor:new(p, hutch, T.waterItem, nil, nil)
	end
	ISTimedActionQueue.add(a)
	run.ticks = 0
	if kind == "dry" then p:setGodMod(false) end
	T.otherWatch = function()
		protect(true)
		if kind == "dry" then p:setGodMod(false) end
		local q = ISTimedActionQueue.getTimedActionQueue(p)
		if kind == "dry" and run.ticks < 8 and not run.ended then
			run.ticks = run.ticks + 1
			log("dry tick", run.ticks, "wet", p:getStats():get(CharacterStat.WETNESS), "uses", run.towel:getCurrentUsesFloat(),
				"in inv", tostring(inv:contains(run.towel)), "queue", q and q.queue and #q.queue)
		end
		if not run.ended and (not q or not q.queue or #q.queue == 0) then run.ended = getTimestampMs() end
	end
	log("other queued", key)
end

function T.otherCheck(kind, m, fixOff)
	T.otherWatch = nil
	ActionSpeedMultiplierLua.clockFixOff = nil
	local key = kind .. m .. (fixOff and "off" or "")
	local run = T.otherRuns and T.otherRuns[key]
	if not run then check("other run " .. key .. " started", false) return end
	check(key .. ": action ended", run.ended ~= nil)
	run.ms = run.ended and (run.ended - run.start)
	if kind == "dry" then
		run.used = run.usesBefore - run.towel:getCurrentUsesFloat()
		run.wetAfter = getPlayer():getStats():get(CharacterStat.WETNESS)
		log(key, "ms", run.ms, "towel used", run.used, "wetness", run.wetBefore, "->", run.wetAfter)
		removeAll("Base.BathTowel")
	else
		run.dirtAfter = run.hutch:getHutchDirt()
		log(key, "ms", run.ms, "dirt", run.dirtBefore, "->", run.dirtAfter)
		if not fixOff then check(key .. ": floor clean (dirt 0)", run.dirtAfter == 0, run.dirtAfter) end
		run.hutch:setHutchDirt(0)
		removeAll("Base.Bucket")
	end
	setActionMultiplier(20)
end

function T.otherCompare(kind, minRatio)
	local slow, fast = T.otherRuns and T.otherRuns[kind .. 1], T.otherRuns and T.otherRuns[kind .. 20]
	if not (slow and fast and slow.ms and fast.ms) then check(kind .. ": both runs ended", false) return end
	local ratio = slow.ms / math.max(1, fast.ms)
	log(kind, "real time ratio m=1 / m=20", ratio)
	check(kind .. ": m=20 at least " .. minRatio .. "x faster", ratio >= minRatio, ratio)
	if kind == "dry" then
		check("dry: m=20 uses the towel as much as m=1 (+-0.1)", math.abs(fast.used - slow.used) <= 0.1001, slow.used .. " vs " .. fast.used)
	end
	local off = T.otherRuns[kind .. "20off"]
	if kind == "hutch" and off then
		log("hutch without the clock fix: dirt left", off.dirtAfter)
	end
end

function T.otherCleanup()
	T.otherWatch = nil
	ActionSpeedMultiplierLua.clockFixOff = nil
	ISTimedActionQueue.clear(getPlayer())
	removeAll("Base.BathTowel")
	removeAll("Base.Bucket")
	if T.hutch and T.realHutch then pcall(function() T.hutch:removeHutch() end) end
	T.hutch, T.nest, T.realHutch = nil, nil, nil
	setActionMultiplier(20)
	protect(false)
	check("other: protection off", not getPlayer():isGodMod())
end

Events.OnTick.Add(function()
	if T.otherWatch then
		local ok, err = pcall(T.otherWatch)
		if not ok then log("other watch failed", err); T.otherWatch = nil end
	end
end)

function T.summary()
	log("summary pass", T.pass, "fail", T.fail)
end
