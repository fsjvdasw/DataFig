--!strict

--[=[
	@class MockStore
	An in-memory DataStore that works in Studio with API access turned off.

	DataFig uses this store in Studio by default. Data lives only while the play session
	runs, and each server has its own memory. Use `config.mock = false` to test against
	the real DataStores in Studio when API access is on.
]=]
local MockStore = {}

type Version = {
	Version: number,
	CreatedTime: number,
	IsDeleted: boolean,
}

local memory: { [string]: any } = {}

local function storeMemory(name: string)
	if memory[name] == nil then
		memory[name] = {
			values = {},
			versions = {},
			ordered = {},
		}
	end
	return memory[name]
end

export type Options = {
	latency: number?,
	failureRate: number?,
}

local MockDataStore = {}
MockDataStore.__index = MockDataStore

local MockVersionPages = {}
MockVersionPages.__index = MockVersionPages

local MockPages = {}
MockPages.__index = MockPages

local MockOrderedDataStore = {}
MockOrderedDataStore.__index = MockOrderedDataStore

function MockVersionPages.new(versions: { Version }): any
	return setmetatable({ _versions = versions }, MockVersionPages) :: any
end

function MockVersionPages:GetCurrentPage(): { Version }
	return self._versions
end

function MockPages.new(items: { any }, cursor: string?): any
	return setmetatable({ _items = items, _cursor = cursor }, MockPages) :: any
end

function MockPages:GetCurrentPage(): { any }
	return self._items
end

function MockPages:AdvanceToNextPageAsync()
	return nil
end

function MockPages:IsFinished(): boolean
	return true
end

local function waitLatency(self: any)
	local latency = self._options.latency or 0
	if latency > 0 then
		task.wait(latency * (0.5 + math.random()))
	end
	if self._options.failureRate and self._options.failureRate > 0 then
		if math.random() < self._options.failureRate then
			error("DataFig.MockStore: simulated request failure", 0)
		end
	end
end

function MockDataStore.new(name: string, options: Options): any
	local self = setmetatable({}, MockDataStore)
	self._name = name
	self._options = options
	return self
end

function MockDataStore:GetAsync(key: string): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local value = store.values[key]
	if value == nil then
		return nil
	end
	return value
end

function MockDataStore:SetAsync(key: string, value: any): string
	waitLatency(self)
	local store = storeMemory(self._name)
	store.values[key] = value
	table.insert(store.versions, {
		key = key,
		version = os.time() + #store.versions,
		createdTime = os.time(),
		value = value,
	})
	local versions = store.versions
	if #versions > 200 then
		table.remove(versions, 1)
	end
	return key
end

function MockDataStore:UpdateAsync(key: string, transform: (any) -> any): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local current = store.values[key]
	local updated = transform(current)
	if updated == nil then
		return current
	end
	store.values[key] = updated
	table.insert(store.versions, {
		key = key,
		version = os.time() + #store.versions,
		createdTime = os.time(),
		value = updated,
	})
	return updated
end

function MockDataStore:RemoveAsync(key: string): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local current = store.values[key]
	store.values[key] = nil
	table.insert(store.versions, {
		key = key,
		version = os.time() + #store.versions,
		createdTime = os.time(),
		value = nil,
	})
	return current
end

function MockDataStore:ListVersionsAsync(key: string, _sortDirection: any, minDate: number?, maxDate: number?, pageSize: number?): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local versions: { Version } = {}
	for _, entry in store.versions do
		if entry.key == key then
			if minDate and entry.createdTime < minDate then
				continue
			end
			if maxDate and entry.createdTime > maxDate then
				continue
			end
			table.insert(versions, {
				Version = entry.version,
				CreatedTime = entry.createdTime,
				IsDeleted = false,
			})
		end
	end
	table.sort(versions, function(left, right)
		return left.CreatedTime > right.CreatedTime
	end)
	local limit = pageSize or 25
	while #versions > limit do
		table.remove(versions)
	end
	return MockVersionPages.new(versions)
end

function MockDataStore:GetVersionAsync(key: string, version: number): any
	waitLatency(self)
	local store = storeMemory(self._name)
	for _, entry in store.versions do
		if entry.key == key and entry.version == version then
			return entry.value
		end
	end
	return nil
end

function MockDataStore:RemoveVersionAsync(_key: string, _version: string): ()
	return nil
end

function MockOrderedDataStore.new(name: string, options: Options): any
	local self = setmetatable({}, MockOrderedDataStore)
	self._name = name
	self._options = options
	return self
end

function MockOrderedDataStore:SetAsync(key: string, value: number): string
	waitLatency(self)
	local store = storeMemory(self._name)
	store.ordered[key] = value
	return key
end

function MockOrderedDataStore:GetAsync(key: string): number?
	waitLatency(self)
	local store = storeMemory(self._name)
	return store.ordered[key]
end

function MockOrderedDataStore:RemoveAsync(key: string): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local current = store.ordered[key]
	store.ordered[key] = nil
	return current
end

function MockOrderedDataStore:GetSortedAsync(ascending: boolean, pageSize: number): any
	waitLatency(self)
	local store = storeMemory(self._name)
	local entries: { { key: string, value: number } } = {}
	for key, value in store.ordered do
		table.insert(entries, { key = key, value = value })
	end
	table.sort(entries, function(left, right)
		if ascending then
			return left.value < right.value
		end
		return left.value > right.value
	end)
	local page: { any } = {}
	for index = 1, math.min(pageSize, #entries) do
		page[index] = entries[index]
	end
	return MockPages.new(page)
end

--[=[
	Creates an in-memory data store.

	@param name string
	@param options Options?
	@return any
]=]
function MockStore.newDataStore(name: string, options: Options?): any
	return MockDataStore.new(`mock/{name}`, options or {})
end

--[=[
	Creates an in-memory ordered data store.

	@param name string
	@param options Options?
	@return any
]=]
function MockStore.newOrderedDataStore(name: string, options: Options?): any
	return MockOrderedDataStore.new(`mock-ordered/{name}`, options or {})
end

--[=[
	Clears every mock store in this server. Useful between tests.

	@return ()
]=]
function MockStore.clear()
	table.clear(memory)
end

return MockStore
