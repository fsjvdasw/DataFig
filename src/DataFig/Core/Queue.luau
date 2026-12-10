--!strict

local SignalModule = require(script.Parent.Parent.Util.Signal)

local Signal = SignalModule

--[=[
	@class Queue
	Keeps requests inside the DataStore budget.

	Roblox gives each server a small budget for each kind of request. When the budget is
	close to empty, DataFig waits before it sends the next request. Saves get a higher
	priority than background reads, so a save does not wait behind a leaderboard query.

	This cannot make a request free. It makes throttling much less likely, and the retry
	layer covers the rest.
]=]
local Queue = {} :: any
Queue.__index = Queue

export type RequestType = "get" | "set" | "update" | "remove" | "sortedGet" | "sortedSet" | "listVersions" | "getVersion"

export type Options = {
	maxConcurrent: number?,
	budgetReserve: number?,
	pollInterval: number?,
	getBudget: ((requestType: string) -> number)?,
}

type Job = {
	requestType: string,
	priority: number,
	callback: () -> (boolean, any),
	label: string,
	done: boolean,
	ok: boolean,
	result: any,
	signal: any,
}

export type QueueObject = {
	_pending: { Job },
	_active: number,
	_running: boolean,
	_maxConcurrent: number,
	_budgetReserve: number,
	_pollInterval: number,
	_getBudget: ((requestType: string) -> number)?,
	_destroyed: boolean,
	Push: (QueueObject, string, number, () -> (boolean, any), string?) -> (boolean, any),
	Length: (QueueObject) -> number,
	Active: (QueueObject) -> number,
	Destroy: (QueueObject) -> (),
}

--[=[
	Creates a queue.

	@param options Options
	@return Queue
]=]
function Queue.new(options: Options?): QueueObject
	local self = setmetatable({}, Queue)
	local settings: Options = options or {}
	self._pending = {}
	self._active = 0
	self._running = false
	self._destroyed = false
	self._maxConcurrent = math.max(1, settings.maxConcurrent or 3)
	self._budgetReserve = math.max(0, settings.budgetReserve or 10)
	self._pollInterval = math.max(0.01, settings.pollInterval or 0.1)
	self._getBudget = settings.getBudget
	return (self :: any) :: QueueObject
end

local function priorityOf(job: Job): number
	return job.priority
end

function Queue:_insert(job: Job)
	local pending = self._pending
	local index = #pending + 1
	while index > 1 and priorityOf(pending[index - 1]) < priorityOf(job) do
		index -= 1
	end
	table.insert(pending, index, job)
end

function Queue:_hasBudget(requestType: string): boolean
	if self._getBudget == nil then
		return true
	end
	local ok, budget = pcall(self._getBudget, requestType)
	if not ok or type(budget) ~= "number" then
		return true
	end
	return budget > self._budgetReserve
end

function Queue:_runJob(job: Job)
	self._active += 1

	task.spawn(function()
		local results = table.pack(pcall(job.callback))
		if results[1] then
			job.ok = results[2] == true
			job.result = results[3]
		else
			job.ok = false
			job.result = tostring(results[2])
		end

		self._active -= 1
		job.done = true
		job.signal:Fire(job.ok, job.result)
	end)
end

function Queue:_step(): boolean
	if #self._pending == 0 then
		return false
	end

	if self._active >= self._maxConcurrent then
		return false
	end

	for index, job in self._pending do
		if self:_hasBudget(job.requestType) then
			table.remove(self._pending, index)
			self:_runJob(job)
			return true
		end
	end

	return false
end

function Queue:_start()
	if self._running then
		return
	end

	self._running = true

	task.spawn(function()
		while self._running and not self._destroyed do
			local started = self:_step()
			if not started then
				task.wait(self._pollInterval)
			else
				task.wait()
			end
		end
	end)
end

--[=[
	Adds a request to the queue and waits for its result. A higher `priority` number
	means the request runs earlier.

	@param requestType string
	@param priority number
	@param callback () -> (boolean, any)
	@param label string?
	@return (boolean, any)
]=]
function Queue:Push(requestType: string, priority: number, callback: () -> (boolean, any), label: string?): (boolean, any)
	if self._destroyed then
		return false, "DataFig.RequestQueue: the queue was destroyed"
	end

	local job: Job = {
		requestType = requestType,
		priority = priority,
		callback = callback,
		label = label or requestType,
		done = false,
		ok = false,
		result = nil,
		signal = Signal.new(),
	}

	self:_insert(job)
	self:_start()
	job.signal:Wait()

	return job.ok, job.result
end

--[=[
	Returns the number of requests that wait in the queue.

	@return number
]=]
function Queue:Length(): number
	return #self._pending
end

--[=[
	Returns the number of requests that run now.

	@return number
]=]
function Queue:Active(): number
	return self._active
end

--[=[
	Stops the queue. Waiting requests fail with a clear error.

	@return ()
]=]
function Queue:Destroy()
	self._destroyed = true
	self._running = false

	for _, job in self._pending do
		job.ok = false
		job.result = "DataFig.RequestQueue: the queue was destroyed"
		job.done = true
		job.signal:Fire(false, job.result)
	end

	table.clear(self._pending)
end

return Queue
