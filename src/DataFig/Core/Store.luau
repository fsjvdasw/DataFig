--!strict

local Services = require(script.Parent.Parent.Util.Services)

local CodecModule = require(script.Parent.Codec)
local MockStore = require(script.Parent.MockStore)
local QueueModule = require(script.Parent.Queue)
local RetryModule = require(script.Parent.Retry)
local Serializer = require(script.Parent.Serializer)

local REQUEST_TYPES: { [string]: string } = {
	get = "GetAsync",
	set = "SetIncrementAsync",
	update = "UpdateAsync",
	remove = "RemoveAsync",
	sortedGet = "GetSortedAsync",
	sortedSet = "SetIncrementSortedAsync",
	listVersions = "ListVersionsAsync",
	getVersion = "GetVersionAsync",
}

local DECODE_ERROR = "DataFigDecodeError"

--[=[
	@class Store
	The data store behind a DataFig instance. It wraps `DataStoreService` with the
	request queue, retries, serialization and compression. Most developers use
	`DataFig.new` and never touch this class.
]=]
local Store = {} :: any
Store.__index = Store

export type Metrics = {
	requests: number,
	failures: number,
	retries: number,
	loads: number,
	saves: number,
	saveFailures: number,
	skippedSaves: number,
	queueLength: number,
	locksStolen: number,
}

export type Config = {
	name: string,
	scope: string?,
	mock: boolean?,
	mockLatency: number?,
	mockFailureRate: number?,
	compression: string?,
	retries: RetryModule.Options?,
	budgetReserve: number?,
	maxConcurrentRequests: number?,
}

export type Version = {
	version: number,
	createdTime: number,
}

export type OrderedEntry = {
	key: string,
	value: number,
}

export type StoreObject = {
	_config: Config,
	_metrics: Metrics,
	_mock: boolean,
	_codec: any,
	_queue: any,
	_dataStore: any,
	_orderedStores: { [string]: any },
	_destroyed: boolean,
	IsMock: (StoreObject) -> boolean,
	Encode: (StoreObject, any) -> string,
	Decode: (StoreObject, string) -> (boolean, any),
	GetAsync: (StoreObject, string, number?) -> (boolean, any),
	SetAsync: (StoreObject, string, any, number?) -> (boolean, any),
	UpdateAsync: (StoreObject, string, (any) -> any, number?, number?) -> (boolean, any),
	RemoveAsync: (StoreObject, string) -> (boolean, any),
	ListVersionsAsync: (StoreObject, string, any?) -> (boolean, any),
	GetVersionAsync: (StoreObject, string, number) -> (boolean, any),
	RemoveVersionAsync: (StoreObject, string, number) -> (boolean, any),
	OrderedGetAsync: (StoreObject, string, boolean, number) -> (boolean, any),
	OrderedSetAsync: (StoreObject, string, string, number) -> (boolean, any),
	OrderedRemoveAsync: (StoreObject, string, string) -> (boolean, any),
	GetBudget: (StoreObject, string) -> number,
	Destroy: (StoreObject) -> (),
}

local function resolveMock(config: Config): boolean
	if config.mock == true then
		return true
	end

	if config.mock == false then
		return false
	end

	local runService = Services.get("RunService")
	return runService ~= nil and runService:IsStudio()
end

--[=[
	Creates the data store wrapper.

	@param config Config
	@param metrics Metrics
	@return Store
]=]
function Store.new(config: Config, metrics: Metrics): StoreObject
	local self = setmetatable({}, Store)
	self._config = config
	self._metrics = metrics
	self._mock = resolveMock(config)
	self._codec = CodecModule.new(config.compression)
	self._orderedStores = {}
	self._destroyed = false

	if self._mock then
		self._dataStore = MockStore.newDataStore(config.name, {
			latency = config.mockLatency,
			failureRate = config.mockFailureRate,
		})
	else
		local dataStoreService = Services.get("DataStoreService")
		if dataStoreService == nil then
			error("DataFig: DataStoreService is not available here. Create DataFig on the server.", 0)
		end
		self._dataStore = dataStoreService:GetDataStore(config.name, config.scope)
	end

	local getBudget: (requestType: string) -> number
	if self._mock then
		getBudget = function()
			return math.huge
		end
	else
		getBudget = function(requestType: string): number
			return self:GetBudget(requestType)
		end
	end

	self._queue = QueueModule.new({
		maxConcurrent = config.maxConcurrentRequests,
		budgetReserve = config.budgetReserve,
		getBudget = getBudget,
	})

	return (self :: any) :: StoreObject
end

function Store:IsMock(): boolean
	return self._mock
end

--[=[
	Turns a data table into the text that goes to the DataStore.

	@param value any
	@return string
]=]
function Store:Encode(value: any): string
	return self._codec:encode(Serializer.serialize(value))
end

--[=[
	Turns stored text back into a data table.

	@param payload string
	@return (boolean, any)
]=]
function Store:Decode(payload: string): (boolean, any)
	local ok, result = pcall(function()
		return Serializer.deserialize(self._codec:decode(payload))
	end)

	if ok then
		return true, result
	end

	return false, tostring(result)
end

function Store:_retrySettings(attempts: number?): RetryModule.Options
	local settings: RetryModule.Options = table.clone(self._config.retries or {})
	if attempts then
		settings.attempts = attempts
	end
	return settings
end

function Store:_run(requestType: string, priority: number, label: string, callback: () -> any, attempts: number?): (boolean, any)
	if self._destroyed then
		return false, "DataFig: the store was destroyed"
	end

	local settings = self:_retrySettings(attempts)
	local baseShouldRetry = settings.shouldRetry
	settings.shouldRetry = function(failure: any): boolean
		local message = tostring(failure)
		if string.find(message, DECODE_ERROR, 1, true) or string.find(message, "DataFigValidationError", 1, true) then
			return false
		end
		if baseShouldRetry then
			return baseShouldRetry(failure)
		end
		return true
	end

	local retry = RetryModule.new(settings, function(_attempt: number, _delay: number, _failure: any, _label: string?)
		self._metrics.retries += 1
	end)

	local ok, result = self._queue:Push(requestType, priority, function()
		return retry:Run(function()
			local success, value = pcall(callback)
			if success then
				return true, value
			end
			return false, tostring(value)
		end, label)
	end, label)

	self._metrics.queueLength = self._queue:Length()

	if ok then
		self._metrics.requests += 1
		return true, result
	end

	self._metrics.failures += 1
	return false, result
end

--[=[
	Reads a key and rebuilds its data.

	@param key string
	@param priority number?
	@return (boolean, any)
]=]
function Store:GetAsync(key: string, priority: number?): (boolean, any)
	local ok, raw = self:_run("get", priority or 10, `GetAsync({key})`, function()
		return self._dataStore:GetAsync(key)
	end)

	if not ok then
		return false, raw
	end

	if raw == nil or type(raw) ~= "string" then
		return true, raw
	end

	local decoded, value = self:Decode(raw)
	if not decoded then
		return false, `DataFig: the data for "{key}" is damaged: {tostring(value)}`
	end

	return true, value
end

--[=[
	Writes a key.

	@param key string
	@param value any
	@param priority number?
	@return (boolean, any)
]=]
function Store:SetAsync(key: string, value: any, priority: number?): (boolean, any)
	local encodedOk, encoded = pcall(function()
		return self:Encode(value)
	end)

	if not encodedOk then
		return false, tostring(encoded)
	end

	return self:_run("set", priority or 100, `SetAsync({key})`, function()
		return self._dataStore:SetAsync(key, encoded)
	end)
end

--[=[
	Changes a key in one atomic step. The transform gets the stored data, and the key
	is only written when the transform returns a value.

	@param key string
	@param transform (data: any) -> any
	@param priority number?
	@param attempts number?
	@return (boolean, any)
]=]
function Store:UpdateAsync(key: string, transform: (any) -> any, priority: number?, attempts: number?): (boolean, any)
	local ok, raw = self:_run("update", priority or 100, `UpdateAsync({key})`, function()
		local updated = self._dataStore:UpdateAsync(key, function(stored: any)
			local current = nil

			if type(stored) == "string" then
				local decodedOk, decoded = pcall(function()
					return Serializer.deserialize(self._codec:decode(stored))
				end)
				if not decodedOk then
					error(`{DECODE_ERROR}: {tostring(decoded)}`, 0)
				end
				current = decoded
			else
				current = stored
			end

			local nextValue = transform(current)
			if nextValue == nil then
				return nil
			end

			local encodedOk, encoded = pcall(function()
				return self._codec:encode(Serializer.serialize(nextValue))
			end)

			if not encodedOk then
				error(`DataFigValidationError: {tostring(encoded)}`, 0)
			end

			return encoded
		end)

		return updated
	end, attempts)

	if not ok then
		return false, raw
	end

	if raw == nil or type(raw) ~= "string" then
		return true, raw
	end

	local decoded, value = self:Decode(raw)
	if not decoded then
		return false, `DataFig: the data for "{key}" is damaged: {tostring(value)}`
	end

	return true, value
end

--[=[
	Removes a key.

	@param key string
	@return (boolean, any)
]=]
function Store:RemoveAsync(key: string): (boolean, any)
	return self:_run("remove", 100, `RemoveAsync({key})`, function()
		return self._dataStore:RemoveAsync(key)
	end)
end

--[=[
	Lists the saved versions of a key.

	@param key string
	@param options { sortDirection: string?, minDate: number?, maxDate: number?, pageSize: number? }?
	@return (boolean, { Version })
]=]
function Store:ListVersionsAsync(key: string, options: any?): (boolean, any)
	local settings = options or {}

	return self:_run("listVersions", 5, `ListVersionsAsync({key})`, function()
		local sortDirection = nil
		if settings.sortDirection == "ascending" then
			sortDirection = Enum.SortDirection.Ascending
		elseif settings.sortDirection == "descending" then
			sortDirection = Enum.SortDirection.Descending
		end

		local pages = self._dataStore:ListVersionsAsync(key, sortDirection, settings.minDate, settings.maxDate, settings.pageSize)
		local versions: { Version } = {}

		for _, entry in pages:GetCurrentPage() do
			table.insert(versions, {
				version = entry.Version,
				createdTime = entry.CreatedTime,
			})
		end

		return versions
	end)
end

--[=[
	Reads one saved version of a key.

	@param key string
	@param version number
	@return (boolean, any)
]=]
function Store:GetVersionAsync(key: string, version: number): (boolean, any)
	local ok, raw = self:_run("getVersion", 5, `GetVersionAsync({key}, {version})`, function()
		return self._dataStore:GetVersionAsync(key, version)
	end)

	if not ok then
		return false, raw
	end

	if raw == nil or type(raw) ~= "string" then
		return true, raw
	end

	local decoded, value = self:Decode(raw)
	if not decoded then
		return false, `DataFig: the data for version {version} is damaged: {tostring(value)}`
	end

	return true, value
end

--[=[
	Removes one saved version of a key when Roblox supports it.

	@param key string
	@param version number
	@return (boolean, any)
]=]
function Store:RemoveVersionAsync(key: string, version: number): (boolean, any)
	if self._mock then
		return true, nil
	end

	local method = (self._dataStore :: any).RemoveVersionAsync
	if method == nil then
		return false, "DataFig: this Roblox version cannot remove single versions"
	end

	return self:_run("remove", 100, `RemoveVersionAsync({key}, {version})`, function()
		return method(self._dataStore, key, version)
	end)
end

function Store:_orderedStore(name: string): any
	local existing = self._orderedStores[name]
	if existing then
		return existing
	end

	local ordered: any
	if self._mock then
		ordered = MockStore.newOrderedDataStore(`{self._config.name}/{name}`, {
			latency = self._config.mockLatency,
			failureRate = self._config.mockFailureRate,
		})
	else
		local dataStoreService = Services.get("DataStoreService")
		if dataStoreService == nil then
			error("DataFig: DataStoreService is not available here.", 0)
		end
		ordered = dataStoreService:GetOrderedDataStore(name, self._config.scope)
	end

	self._orderedStores[name] = ordered
	return ordered
end

--[=[
	Reads the first page of an ordered data store.

	@param name string
	@param ascending boolean
	@param pageSize number
	@return (boolean, { OrderedEntry })
]=]
function Store:OrderedGetAsync(name: string, ascending: boolean, pageSize: number): (boolean, any)
	return self:_run("sortedGet", 5, `GetSortedAsync({name})`, function()
		local pages = self:_orderedStore(name):GetSortedAsync(ascending, pageSize)
		local entries: { OrderedEntry } = {}

		for _, entry in pages:GetCurrentPage() do
			table.insert(entries, {
				key = tostring(entry.key),
				value = tonumber(entry.value) or 0,
			})
		end

		return entries
	end)
end

--[=[
	Writes a score to an ordered data store.

	@param name string
	@param key string
	@param value number
	@return (boolean, any)
]=]
function Store:OrderedSetAsync(name: string, key: string, value: number): (boolean, any)
	return self:_run("sortedSet", 50, `OrderedSetAsync({name}, {key})`, function()
		return self:_orderedStore(name):SetAsync(key, value)
	end)
end

--[=[
	Removes a score from an ordered data store.

	@param name string
	@param key string
	@return (boolean, any)
]=]
function Store:OrderedRemoveAsync(name: string, key: string): (boolean, any)
	return self:_run("sortedSet", 50, `OrderedRemoveAsync({name}, {key})`, function()
		return self:_orderedStore(name):RemoveAsync(key)
	end)
end

--[=[
	Returns the current DataStore budget for a request type.

	@param requestType string
	@return number
]=]
function Store:GetBudget(requestType: string): number
	if self._mock then
		return math.huge
	end

	local enumName = REQUEST_TYPES[requestType]
	if enumName == nil then
		return math.huge
	end

	local ok, enumItem = pcall(function()
		return (Enum.DataStoreRequestType :: any)[enumName]
	end)

	if not ok or enumItem == nil then
		return math.huge
	end

	local budgetOk, budget = pcall(function()
		local dataStoreService = Services.get("DataStoreService")
		if dataStoreService == nil then
			return math.huge
		end
		return dataStoreService:GetRequestBudgetForRequestType(enumItem)
	end)

	if not budgetOk or type(budget) ~= "number" then
		return math.huge
	end

	return budget
end

--[=[
	Stops the request queue.

	@return ()
]=]
function Store:Destroy()
	self._destroyed = true
	self._queue:Destroy()
end

return Store
