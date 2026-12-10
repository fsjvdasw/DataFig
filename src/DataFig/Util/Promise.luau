--!strict

--[=[
	@class Promise
	A small Promise implementation for data requests.

	DataFig has two versions of every data call. The version that ends with `Async`
	yields. The version without `Async` returns a Promise. Both do the same work.
]=]
local Promise = {} :: any
Promise.__index = Promise

export type Status = "Pending" | "Resolved" | "Rejected"

type Resolver = (...any) -> ()
type Rejecter = (any) -> ()
type ThenCallback = (...any) -> ...any

type CallbackEntry = {
	onResolved: ThenCallback?,
	onRejected: ThenCallback?,
	chained: PromiseObject,
}

export type PromiseObject = {
	_status: Status,
	_values: { [number]: any, n: number },
	_callbacks: { CallbackEntry },
	_resolve: (PromiseObject, ...any) -> (),
	_reject: (PromiseObject, any) -> (),
	andThen: (self: PromiseObject, onResolved: ThenCallback?, onRejected: ThenCallback?) -> PromiseObject,
	catch: (self: PromiseObject, onRejected: ThenCallback) -> PromiseObject,
	finally: (self: PromiseObject, onFinally: () -> ()) -> PromiseObject,
	await: (self: PromiseObject) -> ...any,
	getStatus: (self: PromiseObject) -> Status,
	now: (self: PromiseObject, onResolved: ThenCallback?) -> (),
}

local function newPending(): PromiseObject
	local self = setmetatable({}, Promise)
	self._status = "Pending"
	self._values = table.pack()
	self._callbacks = {}
	return (self :: any) :: PromiseObject
end

function Promise:_resolve(...: any)
	self:_settle("Resolved", table.pack(...))
end

function Promise:_reject(reason: any)
	self:_settle("Rejected", table.pack(reason))
end

function Promise:_dispatch(entry: CallbackEntry, status: Status, values: { [number]: any, n: number })
	local callback = if status == "Resolved" then entry.onResolved else entry.onRejected
	local chained = entry.chained

	if callback == nil then
		if status == "Resolved" then
			chained:_resolve(table.unpack(values, 1, values.n))
		else
			chained:_reject(values[1])
		end
		return
	end

	local results = table.pack(pcall(callback, table.unpack(values, 1, values.n)))
	if results[1] then
		chained:_resolve(table.unpack(results, 2, results.n))
	else
		chained:_reject(results[2])
	end
end

function Promise:_settle(status: Status, values: { [number]: any, n: number })
	if self._status ~= "Pending" then
		return
	end

	self._status = status
	self._values = values

	local callbacks = self._callbacks
	self._callbacks = {}

	for _, entry in callbacks do
		task.defer(function()
			self:_dispatch(entry, status, values)
		end)
	end
end

function Promise:_chain(onResolved: ThenCallback?, onRejected: ThenCallback?): PromiseObject
	local chained = newPending()
	local entry: CallbackEntry = {
		onResolved = onResolved,
		onRejected = onRejected,
		chained = chained,
	}

	if self._status == "Pending" then
		table.insert(self._callbacks, entry)
	else
		local status = self._status
		local values = self._values
		task.defer(function()
			self:_dispatch(entry, status, values)
		end)
	end

	return chained
end

--[=[
	Creates a new Promise.

	@param executor (resolve: (...any) -> (), reject: (any) -> ()) -> ()
	@return Promise
]=]
function Promise.new(executor: (Resolver, Rejecter) -> ()): PromiseObject
	local self = newPending()

	local ok, err = pcall(function()
		executor(function(...: any)
			self:_resolve(...)
		end, function(reason: any)
			self:_reject(reason)
		end)
	end)

	if not ok then
		self:_reject(err)
	end

	return self
end

function Promise.resolve(...: any): PromiseObject
	local self = newPending()
	self:_resolve(...)
	return self
end

function Promise.reject(reason: any): PromiseObject
	local self = newPending()
	self:_reject(reason)
	return self
end

--[=[
	Runs a function in a new thread and wraps the result in a Promise. Use this
	with the yielding `Async` methods of DataFig.

	@param callback (...any) -> ...any
	@param ... any
	@return Promise
]=]
function Promise.try(callback: (...any) -> ...any, ...: any): PromiseObject
	local arguments = table.pack(...)
	local self = newPending()

	task.spawn(function()
		local results = table.pack(pcall(callback, table.unpack(arguments, 1, arguments.n)))
		if results[1] then
			self:_resolve(table.unpack(results, 2, results.n))
		else
			self:_reject(results[2])
		end
	end)

	return self
end

--[=[
	Waits for every Promise in the list.

	@param promises { Promise }
	@return Promise
]=]
function Promise.all(promises: { PromiseObject }): PromiseObject
	local total = #promises

	if total == 0 then
		return Promise.resolve({})
	end

	return Promise.new(function(resolve, reject)
		local results: { [number]: any } = {}
		local remaining = total
		local failed = false

		for index, promise in promises do
			promise:andThen(function(...: any)
				if failed then
					return
				end
				results[index] = table.pack(...)
				remaining -= 1
				if remaining == 0 then
					resolve(results)
				end
			end, function(reason: any)
				if failed then
					return
				end
				failed = true
				reject(reason)
			end)
		end
	end)
end

--[=[
	Waits for the first Promise that settles.

	@param promises { Promise }
	@return Promise
]=]
function Promise.race(promises: { PromiseObject }): PromiseObject
	return Promise.new(function(resolve, reject)
		for _, promise in promises do
			promise:andThen(resolve, reject)
		end
	end)
end

--[=[
	Returns true when the value is a Promise.

	@param value any
	@return boolean
]=]
function Promise.is(value: any): boolean
	return typeof(value) == "table" and getmetatable(value) == Promise
end

--[=[
	Chains a callback for a resolved Promise.

	@param onResolved ((...any) -> ...any)?
	@param onRejected ((...any) -> ...any)?
	@return Promise
]=]
function Promise:andThen(onResolved: ThenCallback?, onRejected: ThenCallback?): PromiseObject
	return self:_chain(onResolved, onRejected)
end

--[=[
	Chains a callback for a rejected Promise.

	@param onRejected (...any) -> ...any
	@return Promise
]=]
function Promise:catch(onRejected: ThenCallback): PromiseObject
	return self:_chain(nil, onRejected)
end

--[=[
	Runs a callback after the Promise settles, in both cases.

	@param onFinally () -> ()
	@return Promise
]=]
function Promise:finally(onFinally: () -> ()): PromiseObject
	return self:_chain(function(...: any)
		onFinally()
		return ...
	end, function(...: any)
		onFinally()
		return Promise.reject(...)
	end)
end

--[=[
	Returns the status of the Promise.

	@return Status
]=]
function Promise:getStatus(): Status
	return self._status
end

--[=[
	Runs a callback now when the Promise is already resolved. Does nothing while pending.

	@param onResolved ((...any) -> ...any)?
]=]
function Promise:now(onResolved: ThenCallback?)
	if self._status == "Resolved" and onResolved ~= nil then
		task.defer(onResolved, table.unpack(self._values, 1, self._values.n))
	end
end

--[=[
	Waits for the Promise and returns its values. Throws when the Promise is rejected.
	Must run inside a thread that can yield.

	@return ... any
]=]
function Promise:await(): ...any
	local selfType = self :: any
	while selfType._status == "Pending" do
		task.wait(0.01)
	end

	if selfType._status == "Rejected" then
		error(selfType._values[1], 0)
	end

	return table.unpack(selfType._values, 1, selfType._values.n)
end

return Promise
