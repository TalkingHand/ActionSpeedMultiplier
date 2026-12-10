-- Action Speed Multiplier: repeated actions in batches (sandbox option ActionBatchSize, default 10).
--
-- "Clean all bandages", "wash all", batch crafting and the like queue one timed action per item. At a high
-- action speed each one is a few ticks long, and the start of every action (turning, animation, sound,
-- and in multiplayer a round trip to the server) makes the run stutter. Here, when such an action reaches
-- the head of the queue, it begins as an ISASMBatchAction, and the same kind of actions right behind it
-- (same character, same fixed arguments; also those queued within 10 ms after it) are taken out of the
-- queue into it, up to N:
--   * its time is the sum of their times, so the whole run still takes the vanilla time / action speed;
--   * each inner action is completed with its own vanilla complete(), in order, when the batch's progress
--     passes its share (single player), or all at the end (server); one whose isValid() fails is skipped;
--   * the first inner action's start/stop/perform give the animation and sound.
--
-- Multiplayer: the server rebuilds the batch from ISASMBatchAction:new's parameters (NetTimedAction sends
-- new's parameter names). Arguments that differ between the inner actions (the item, ...) go as an
-- ArrayList, the others as one value; the server calls the inner class's own new() for each, as vanilla does
-- for each single action. Only classes listed in ASMBatch.types are batched, on both sides.

require "TimedActions/ISBaseTimedAction"

local MAX_PARAMS = 10
local DEFAULT_SIZE = 10

ASMBatch = ASMBatch or {}
local B = ASMBatch

-- Batchable classes: new()'s parameter names after character, in order, and which of them may differ
-- between the actions of one batch (all others must be the same object). Values are read like
-- NetTimedAction.set does, rawget(action, parameter name), so the server gets what vanilla sends it.
-- A parameter that differs must be nil in all of them or in none (an ArrayList cannot hold nil).
-- Left out: ISTakeWaterAction, ISTakeFuel, ISReadABook (their work runs in update/serverStart over time, and
-- a transfer is queued between them), ISAddFuel (an equip between them), ISSeedActionNew (walks between).
B.types = B.types or {}
local function T(params, vary)
	local v = {}
	for _, p in ipairs(vary) do v[p] = true end
	return { params = params, vary = v }
end
B.types.ISCleanBandage = T({ "item", "waterObject", "recipe" }, { "item", "recipe" })
B.types.ISWashClothing = T({ "sink", "item", "bloodAmount", "dirtAmount", "noSoap" },
	{ "item", "bloodAmount", "dirtAmount", "noSoap" })
B.types.ISWringClothing = T({ "item" }, { "item" })
B.types.ISAddFuelAction = T({ "campfire", "item", "fuelAmt" }, { "item", "fuelAmt" })
B.types.ISBBQAddFuel = T({ "fireplace", "item", "fuelAmt" }, { "item", "fuelAmt" })
B.types.ISItemSlotAddAction = T({ "entity", "item", "resource", "internalItemSlot" }, { "item" })
B.types.ISItemSlotRemoveAction = T({ "entity", "resource", "internalItemSlot", "targetItem" }, { "targetItem" })
B.types.ISRemovePatch = T({ "clothing", "part", "needle" }, { "part" })
B.types.ISRepairClothing = T({ "clothing", "part", "fabric", "thread", "needle" }, { "part", "fabric", "thread" })
B.types.ISDropWorldItemAction = T({ "item", "sq", "xoffset", "yoffset", "zoffset", "rotation", "isMultiple" },
	{ "item", "sq", "xoffset", "yoffset", "zoffset", "rotation" })
B.types.ISHandcraftAction = T({ "craftRecipe", "containers", "isoObject", "craftBench", "manualInputs", "items",
	"recipeItem", "variableInputRatio", "eatPercentage" }, { "containers", "manualInputs", "items" })

function B.size()
	local vars = SandboxVars and SandboxVars.ActionSpeedMultiplier
	local n = vars and tonumber(vars.ActionBatchSize)
	if n == nil then return DEFAULT_SIZE end
	return math.floor(n)
end

local function noop() end

-- Calls fn with ISBaseTimedAction.perform/stop silenced: an inner action's perform/stop ends with
-- ISBaseTimedAction.perform(self)/stop(self), which would tell the queue that the inner action (not in the
-- queue) finished, and begin the batch again.
local function quietly(what, fn, ...)
	local perform, stop = ISBaseTimedAction.perform, ISBaseTimedAction.stop
	ISBaseTimedAction.perform, ISBaseTimedAction.stop = noop, noop
	local ok, err = pcall(fn, ...)
	ISBaseTimedAction.perform, ISBaseTimedAction.stop = perform, stop
	if not ok then print("[ActionSpeedMultiplier] batch " .. what .. " failed: " .. tostring(err)) end
	return ok, err
end

local function canJoin(head, other, cfg)
	if other == nil or other.Type ~= head.Type or other.character ~= head.character then return false end
	if other.action ~= nil or other._ASM_inBatch or other.retriggerLastAction or other._isAddingActions then return false end
	if getmetatable(other) ~= getmetatable(head) then return false end
	for _, p in ipairs(cfg.params) do
		local a, b = rawget(head, p), rawget(other, p)
		if cfg.vary[p] then
			-- nil in all of them goes as one value; nil in some only cannot go in an ArrayList
			if (a == nil) ~= (b == nil) or type(a) ~= type(b) then return false end
		elseif not rawequal(a, b) then
			return false
		end
	end
	return true
end

-- Why `other` cannot join `head` (nil if it can): for tests and logs.
function B.whyNot(head, other)
	local cfg = B.types[head.Type]
	if not cfg then return "type not listed" end
	if other == nil then return "nothing" end
	if other.Type ~= head.Type then return "type " .. tostring(other.Type) end
	if other.character ~= head.character then return "character" end
	if other.action ~= nil then return "started" end
	for _, p in ipairs(cfg.params) do
		local a, b = rawget(head, p), rawget(other, p)
		if cfg.vary[p] then
			if (a == nil) ~= (b == nil) or type(a) ~= type(b) then return p .. " nil/type " .. type(a) .. "/" .. type(b) end
		elseif not rawequal(a, b) then
			return p .. " differs " .. tostring(a) .. " / " .. tostring(b)
		end
	end
	if not canJoin(head, other, cfg) then return "flags" end
	return nil
end

-- The queue entries that would join `head` (head first), without changing the queue.
function B.collect(queue, head, cfg, n)
	local subs = { head }
	local i = 2
	while #subs < n do
		local other = queue.queue[i]
		if not canJoin(head, other, cfg) then break end
		table.insert(subs, other)
		i = i + 1
	end
	return subs
end

-- Sets the batch's new() arguments from its inner actions: a parameter that is the same object in all of
-- them goes as that value ("C"), one that differs as an ArrayList in order ("L").
function B.setArgs(batch)
	local subs = batch.subs
	local head = subs[1]
	local cfg = B.types[head.Type]
	local mask = ""
	for k = 1, MAX_PARAMS do batch["a" .. k] = nil end
	for k, p in ipairs(cfg.params) do
		local same = true
		for i = 2, #subs do
			if not rawequal(rawget(subs[i], p), rawget(head, p)) then same = false break end
		end
		if same then
			batch["a" .. k] = rawget(head, p)
			mask = mask .. "C"
		else
			local list = ArrayList.new()
			for i = 1, #subs do list:add(rawget(subs[i], p)) end
			batch["a" .. k] = list
			mask = mask .. "L"
		end
	end
	batch.innerType, batch.count, batch.mask = head.Type, #subs, mask
	batch._cum = nil
end

-- Builds the batch for client-side inner actions (they stay its inner actions, extra fields included).
function B.build(subs)
	local head = subs[1]
	local batch = ISASMBatchAction:new(head.character, head.Type, #subs, "")
	batch.subs = subs
	for _, s in ipairs(subs) do s._ASM_inBatch = true end
	B.setArgs(batch)
	batch:copyFlags()
	batch.maxTime = batch:getDuration()
	return batch
end

-- The first action of a loop begins the moment it is queued, before the loop queues the others. Its batch
-- waits 10 ms in waitToStart (as vanilla transfers do) and then takes in the same actions queued behind it;
-- its time is set again. Arguments go to the server at start, after this.
function B.absorb(batch)
	local queue = ISTimedActionQueue.queues and ISTimedActionQueue.queues[batch.character]
	if not queue or queue.queue[1] ~= batch then return end
	local head = batch.subs[1]
	local cfg = B.types[head.Type]
	local n = B.size()
	local added = 0
	while #batch.subs < n do
		local other = queue.queue[2]
		if not canJoin(head, other, cfg) then break end
		table.remove(queue.queue, 2)
		other._ASM_inBatch = true
		table.insert(batch.subs, other)
		added = added + 1
	end
	if added == 0 then return end
	B.setArgs(batch)
	batch:copyFlags()
	batch.maxTime = batch:adjustMaxTime(batch:getDuration())
	if batch.action then batch.action:setTime(math.max(1, math.floor(batch.maxTime))) end
end

-- Called when `action` is about to begin at the head of its queue. Returns the batch that replaced it, or nil.
function B.tryBatch(action)
	local cfg = B.types[action.Type]
	if not cfg or action._ASM_inBatch or action.retriggerLastAction or action._isAddingActions then return nil end
	local n = B.size()
	if n <= 1 then return nil end
	local queue = ISTimedActionQueue.queues and ISTimedActionQueue.queues[action.character]
	if not queue or queue.queue[1] ~= action then return nil end
	local subs = B.collect(queue, action, cfg, n)
	local ok, batch = pcall(B.build, subs)
	if not ok then
		print("[ActionSpeedMultiplier] batch build failed, running one by one: " .. tostring(batch))
		for _, s in ipairs(subs) do s._ASM_inBatch = nil end
		return nil
	end
	for _ = 2, #subs do table.remove(queue.queue, 2) end
	queue.queue[1] = batch
	if queue.current == action then queue.current = batch end
	if #subs < n then batch._absorbPending = true end
	return batch
end

local originalBegin = ISBaseTimedAction.begin
function ISBaseTimedAction:begin(...)
	if B.types[self.Type] and not self._ASM_inBatch then
		local batch = B.tryBatch(self)
		if batch then return batch:begin(...) end
	end
	return originalBegin(self, ...)
end

-- ---------------------------------------------------------------------------------------------------------
ISASMBatchAction = ISBaseTimedAction:derive("ISASMBatchAction")

-- Inner actions; on a server (or a batch made from parameters) rebuilt with the inner class's new().
function ISASMBatchAction:getSubs()
	if self.subs then return self.subs end
	local cfg = B.types[self.innerType]
	local cls = cfg and _G[self.innerType]
	local subs = {}
	if cls and type(self.count) == "number" and self.count >= 1 and self.count <= 100 and type(self.mask) == "string" then
		for i = 1, self.count do
			local v = {}
			for k = 1, MAX_PARAMS do
				local a = self["a" .. k]
				if self.mask:sub(k, k) == "L" then a = a and a:get(i - 1) or nil end
				v[k] = a
			end
			local s = cls:new(self.character, v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10])
			s._ASM_inBatch = true
			table.insert(subs, s)
		end
	else
		print("[ActionSpeedMultiplier] batch of unknown type refused: " .. tostring(self.innerType))
	end
	self.subs = subs
	self:copyFlags()
	return subs
end

function ISASMBatchAction:copyFlags()
	local head = self.subs and self.subs[1]
	if not head then return end
	for _, f in ipairs({ "stopOnWalk", "stopOnRun", "stopOnAim", "caloriesModifier", "ignoreHandsWounds",
		"loopedAction", "allowedWhileDraggingCorpses", "useProgressBar", "forceProgressBar" }) do
		if head[f] ~= nil then self[f] = head[f] end
	end
end

local function link(self)
	local subs = self:getSubs()
	for _, s in ipairs(subs) do s.action = self.action end
	return subs
end

-- Each inner action's share of the batch's time, as cumulative fractions.
function ISASMBatchAction:shares()
	if self._cum then return self._cum end
	local subs = self:getSubs()
	local durs, total = {}, 0
	for i, s in ipairs(subs) do
		local ok, d = pcall(s.getDuration, s)
		d = (ok and tonumber(d)) or tonumber(s.maxTime) or 1
		if d < 1 then d = 1 end
		durs[i] = d
		total = total + d
	end
	local cum, acc = {}, 0
	for i = 1, #subs do
		acc = acc + durs[i]
		cum[i] = acc / total
	end
	self._durs, self._total, self._cum = durs, total, cum
	return cum
end

function ISASMBatchAction:getDuration()
	if self.character and self.character:isTimedActionInstant() then return 1 end
	self._cum = nil
	self:shares()
	return self._total or 1
end

function ISASMBatchAction:isValidStart()
	local s = self:getSubs()[1]
	return s ~= nil and s:isValidStart()
end

function ISASMBatchAction:isValid()
	local subs = link(self)
	local s = subs[self.cur or 1]
	if s == nil then return false end
	return s:isValid() == true
end

function ISASMBatchAction:isUsingTimeout()
	local s = self:getSubs()[1]
	if s and s.isUsingTimeout then return s:isUsingTimeout() end
	return true
end

function ISASMBatchAction:waitToStart()
	if self._absorbPending and not isServer() then
		self._t0 = self._t0 or getTimestampMs()
		if getTimestampMs() - self._t0 < 10 then return true end
		self._absorbPending = nil
		local ok, err = pcall(B.absorb, self)
		if not ok then print("[ActionSpeedMultiplier] batch absorb failed: " .. tostring(err)) end
	end
	local s = link(self)[1]
	return s ~= nil and s:waitToStart()
end

-- One gauge for the whole batch: vanilla raises each item's inventory progress bar only while its own action
-- runs, so the bars of a batch fill one after another. Here every item of the batch that is not done yet
-- shows the batch's progress, from the start. Display only: each inner action's own getJobDelta (its share)
-- is unchanged. Items are read from the inner action's new() parameters: an item, a list of items, or a
-- table of lists (ISHandcraftAction.manualInputs: a craft queued from the craft window has no `items` until
-- its own start()).
local function visitItems(v, fn, depth)
	local t = type(v)
	if v == nil or t == "number" or t == "string" or t == "boolean" or t == "function" then return end
	if t == "table" then
		if depth > 0 then
			for _, x in pairs(v) do visitItems(x, fn, depth - 1) end
		end
	elseif instanceof(v, "InventoryItem") then
		fn(v)
	elseif instanceof(v, "ArrayList") then
		for i = 0, v:size() - 1 do
			local it = v:get(i)
			if it ~= nil and instanceof(it, "InventoryItem") then fn(it) end
		end
	end
end

local function eachItem(s, cfg, fn)
	for _, p in ipairs(cfg.params) do visitItems(rawget(s, p), fn, 1) end
end

-- Sets the gauge of every inner action's items that has not ended to `delta` (nil: the batch's progress).
local function showProgress(self, delta)
	if isServer() or not self.subs then return end
	local cfg = B.types[self.subs[1] and self.subs[1].Type]
	if not cfg then return end
	local d = delta or (self.action and self.action:getJobDelta()) or 0
	local ended = self.ended or {}
	local begun = self.begun or {}
	local ok, err = pcall(function()
		for k, s in ipairs(self.subs) do
			if not ended[k] and not s._ASM_skipped then
				local typed = begun[k] or s._ASM_typed
				eachItem(s, cfg, function(it)
					-- an action that has not begun has not named its job yet: the first one's name
					if not typed and self._jobType then it:setJobType(self._jobType) end
					it:setJobDelta(d)
				end)
				s._ASM_typed = true
			end
		end
	end)
	if not ok then print("[ActionSpeedMultiplier] batch gauge failed: " .. tostring(err)) end
end
B.showProgress = showProgress

-- The batch is over (done or cancelled): no item of it keeps a raised gauge. Covers actions that never ran,
-- skipped ones, and classes whose vanilla perform does not touch the gauge (clothing repair: needle, thread).
local function clearGauges(self)
	if isServer() or not self.subs then return end
	local cfg = B.types[self.subs[1] and self.subs[1].Type]
	if not cfg then return end
	for _, s in ipairs(self.subs) do
		pcall(eachItem, s, cfg, function(it) it:setJobDelta(0.0) end)
	end
end

-- Inner action k begins (client / single player): its own progress, then its vanilla start(). A start()
-- that calls stop() (nothing to do) marks the inner action as skipped instead of ending the batch.
local function beginSub(self, k)
	local s = self.subs[k]
	if not s or self.begun[k] then return end
	self.begun[k] = true
	local batch = self
	s.action = self.action
	s.getJobDelta = function()
		local d = batch.action and batch.action:getJobDelta() or 0
		local cum = batch:shares()
		local lo = (k > 1) and cum[k - 1] or 0
		local hi = cum[k]
		if d <= lo then return 0 end
		if d >= hi or hi <= lo then return 1 end
		return (d - lo) / (hi - lo)
	end
	local stop = ISBaseTimedAction.stop
	local ok, err
	ISBaseTimedAction.stop = function(a) if a == s then s._ASM_skipped = true end end
	ok, err = pcall(s.start, s)
	ISBaseTimedAction.stop = stop
	if not ok then
		s._ASM_skipped = true
		print("[ActionSpeedMultiplier] batch start failed: " .. tostring(err))
	end
end

-- Inner action k ends (client / single player): vanilla perform(), and in single player complete().
local function endSub(self, k)
	local s = self.subs[k]
	if not s or self.ended[k] then return end
	self.ended[k] = true
	if s._ASM_skipped then return end
	quietly("perform", s.perform, s)
	if not isClient() then quietly("complete", s.complete, s) end
end

function ISASMBatchAction:start()
	link(self)
	self.cur, self.begun, self.ended = 1, {}, {}
	self:shares()
	beginSub(self, 1)
	-- the job name the first action gave its item, for the items of the actions still waiting
	self._jobType = nil
	local head = self.subs[1]
	local cfg = head and B.types[head.Type]
	if cfg and not isServer() then
		pcall(eachItem, head, cfg, function(it)
			if not self._jobType then self._jobType = it:getJobType() end
		end)
	end
	showProgress(self)
end

function ISASMBatchAction:update()
	if not self.action or isServer() then return end
	local subs = link(self)
	local cum = self:shares()
	local d = self.action:getJobDelta()
	while self.cur < #subs and d >= cum[self.cur] do
		endSub(self, self.cur)
		self.cur = self.cur + 1
		beginSub(self, self.cur)
	end
	local s = subs[self.cur]
	if s and not s._ASM_skipped then quietly("update", s.update, s) end
	showProgress(self, d)
end

function ISASMBatchAction:animEvent(event, parameter)
	local subs = link(self)
	local s = subs[self.cur or 1]
	if s and s.animEvent and not s._ASM_skipped then quietly("animEvent", s.animEvent, s, event, parameter) end
end

-- Server: the first inner action's serverStart now, the others' just before their complete().
function ISASMBatchAction:serverStart()
	local s = link(self)[1]
	self._serverStarted = { [1] = true }
	if s and s.serverStart then quietly("serverStart", s.serverStart, s) end
end

function ISASMBatchAction:stop()
	local subs = link(self)
	local s = self.begun and subs[self.cur or 1]
	if s and not (self.ended and self.ended[self.cur]) then quietly("stop", s.stop, s) end
	clearGauges(self)
	ISBaseTimedAction.stop(self)
end

-- Client / single player, at the end of the batch's time: the inner actions not ended yet, in order.
function ISASMBatchAction:perform()
	local subs = link(self)
	self.cur, self.begun, self.ended = self.cur or 1, self.begun or {}, self.ended or {}
	for k = self.cur, #subs do
		beginSub(self, k)
		endSub(self, k)
	end
	clearGauges(self)
	ISBaseTimedAction.perform(self)
end

-- Server (single player completes in perform): each inner action's serverStart and complete, in order.
function ISASMBatchAction:complete()
	if not isServer() then return true end
	local subs = link(self)
	self._serverStarted = self._serverStarted or {}
	for k, s in ipairs(subs) do
		if not self._serverStarted[k] and s.serverStart then
			self._serverStarted[k] = true
			quietly("serverStart", s.serverStart, s)
		end
		local okValid, valid = pcall(s.isValid, s)
		if okValid and valid then quietly("complete", s.complete, s) end
	end
	return true
end

function ISASMBatchAction:new(character, innerType, count, mask, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10)
	local o = ISBaseTimedAction.new(self, character)
	o.innerType = innerType
	o.count = count
	o.mask = mask
	o.a1, o.a2, o.a3, o.a4, o.a5, o.a6, o.a7, o.a8, o.a9, o.a10 = a1, a2, a3, a4, a5, a6, a7, a8, a9, a10
	if character and character:isTimedActionInstant() then o.maxTime = 1 end
	return o
end

print("[ActionSpeedMultiplier] batches: ISBaseTimedAction.begin wrapped")
