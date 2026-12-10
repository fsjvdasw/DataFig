--!strict

local PromiseModule = require(script.Parent.Parent.Util.Promise)
local SignalModule = require(script.Parent.Parent.Util.Signal)
local TableUtil = require(script.Parent.Parent.Util.Table)

local Signal = SignalModule
local Promise = PromiseModule

--[=[
	@class Profile
	One player's data. A Profile belongs to one server until it is released.

	Data changes fire `Changed`, so user interfaces and leaderstats can follow the data.
	Saving, releasing and transactions have a yielding version (`SaveAsync`) and a
	Promise version (`Save`).

]=]
local Profile = {} :: any
Profile.__index = Profile

--[=[
	@prop UserId number
	@within Profile
	The Roblox UserId of this profile.
]=]

--[=[
	@prop Data {[string]: any}
	@within Profile
	The live data table. Change it through the methods.
]=]

--[=[
	@prop SchemaVersion number
	@within Profile
	The version stored with the data.
]=]

--[=[
	@prop IsActive boolean
	@within Profile
	False after a release.
]=]

--[=[
	@prop IsReadOnly boolean
	@within Profile
	True when the profile does not save.
]=]

--[=[
	@prop IsMock boolean
	@within Profile
	True when the mock store is in use.
]=]

--[=[
	@prop IsNew boolean
	@within Profile
	True when the player had no data before this load.
]=]

--[=[
	@prop LastSavedAt number
	@within Profile
	Unix time of the last good save, or 0.
]=]

--[=[
	@prop SaveCount number
	@within Profile
	Saves made in this session.
]=]

--[=[
	@prop LockedBy string
	@within Profile
	The server that held the lock at load.
]=]

export type Context = {
	userId: number,
	key: string,
	isMock: boolean,
	serverId: string,
	schemaVersion: number,
	readOnly: boolean,
	save: (profile: any, options: any?) -> (boolean, any),
	release: (profile: any, options: any?) -> (boolean, any),
	transaction: (profile: any, transform: (any) -> any) -> (boolean, any),
	rollback: (profile: any, options: any?) -> (boolean, any),
	versions: (profile: any) -> (boolean, any),
	globalUpdates: (profile: any) -> (boolean, any),
	markGlobalUpdate: (profile: any, id: string) -> (boolean, any),
	replicate: (profile: any, keys: { string }?) -> (),
	publish: (profile: any) -> (),
}

export type ProfileObject = {
	UserId: number,
	Key: string,
	Data: { [string]: any },
	SchemaVersion: number,
	IsMock: boolean,
	IsReadOnly: boolean,
	IsActive: boolean,
	IsNew: boolean,
	LoadedAt: number,
	LastSavedAt: number,
	SaveCount: number,
	LockedBy: string,
	Changed: any,
	Saved: any,
	Released: any,
	GlobalUpdateSignal: any,
	LockLost: any,
	Get: (ProfileObject, string) -> any,
	Set: (ProfileObject, string, any) -> (),
	Increment: (ProfileObject, string, number?) -> number,
	Has: (ProfileObject, string) -> boolean,
	Remove: (ProfileObject, string) -> (),
	Replace: (ProfileObject, { [string]: any }) -> (),
	Snapshot: (ProfileObject) -> { [string]: any },
	MarkDirty: (ProfileObject) -> (),
	IsDirty: (ProfileObject) -> boolean,
	OnChanged: (ProfileObject, string?, (any, any) -> ()) -> any,
	OnSave: (ProfileObject, (ProfileObject) -> ()) -> any,
	OnRelease: (ProfileObject, (ProfileObject) -> ()) -> any,
	OnGlobalUpdate: (ProfileObject, (string, any, any) -> ()) -> any,
	OnLockLost: (ProfileObject, (string) -> ()) -> any,
	SaveAsync: (ProfileObject, any?) -> (boolean, any),
	Save: (ProfileObject, any?) -> any,
	ReleaseAsync: (ProfileObject, any?) -> (boolean, any),
	Release: (ProfileObject, any?) -> any,
	TransactionAsync: (ProfileObject, (any) -> any) -> (boolean, any),
	Transaction: (ProfileObject, (any) -> any) -> any,
	RollbackAsync: (ProfileObject, any?) -> (boolean, any),
	Rollback: (ProfileObject, any?) -> any,
	GetVersionsAsync: (ProfileObject) -> (boolean, any),
	GetGlobalUpdatesAsync: (ProfileObject) -> (boolean, any),
	MarkGlobalUpdateAppliedAsync: (ProfileObject, string) -> (boolean, any),
	Replicate: (ProfileObject, { string }?) -> (),
	Publish: (ProfileObject) -> (),
	SetReadOnly: (ProfileObject, boolean, string?) -> (),
	Clear: (ProfileObject) -> (),
	Destroy: (ProfileObject) -> (),
}

function Profile.new(context: Context): ProfileObject
	local self = setmetatable({}, Profile)

	self.UserId = context.userId
	self.Key = context.key
	self.Data = {}
	self.SchemaVersion = context.schemaVersion
	self.IsMock = context.isMock
	self.IsReadOnly = context.readOnly
	self.IsActive = true
	self.IsNew = false
	self.LoadedAt = os.time()
	self.LastSavedAt = 0
	self.SaveCount = 0
	self.LockedBy = context.serverId

	self.Changed = Signal.new()
	self.Saved = Signal.new()
	self.Released = Signal.new()
	self.GlobalUpdateSignal = Signal.new()
	self.LockLost = Signal.new()

	self._context = context
	self._revision = 0
	self._savedRevision = 0
	self._nextSaveAt = 0
	self._globalUpdates = {}
	self._replicatedKeys = nil

	return (self :: any) :: ProfileObject
end

--[=[
	Returns a top level value.

	@param key string
	@return any
]=]
function Profile:Get(key: string): any
	return self.Data[key]
end

--[=[
	Sets a top level value and fires `Changed`.

	@param key string
	@param value any
]=]
function Profile:Set(key: string, value: any)
	self.Data[key] = value
	self._revision += 1
	self.Changed:Fire(key, value)

	if self._replicatedKeys then
		self._context.replicate(self, self._replicatedKeys)
	end
end

--[=[
	Adds to a number and returns the new value.

	@param key string
	@param amount number?
	@return number
]=]
function Profile:Increment(key: string, amount: number?): number
	local current = self.Data[key]
	local base = if type(current) == "number" then current else 0
	local nextValue = base + (amount or 1)
	self:Set(key, nextValue)
	return nextValue
end

--[=[
	Returns true when the key has a value.

	@param key string
	@return boolean
]=]
function Profile:Has(key: string): boolean
	return self.Data[key] ~= nil
end

--[=[
	Removes a top level value and fires `Changed`.

	@param key string
]=]
function Profile:Remove(key: string)
	self.Data[key] = nil
	self._revision += 1
	self.Changed:Fire(key, nil)
end

--[=[
	Replaces all data and fires `Changed` with a nil key.

	@param data { [string]: any }
]=]
function Profile:Replace(data: { [string]: any })
	self.Data = data
	self._revision += 1
	self.Changed:Fire(nil, data)

	if self._replicatedKeys then
		self._context.replicate(self, self._replicatedKeys)
	end
end

--[=[
	Returns a deep copy of the data.

	@return { [string]: any }
]=]
function Profile:Snapshot(): { [string]: any }
	return TableUtil.deepClone(self.Data)
end

--[=[
	Tells DataFig that the data changed. Use this after a direct change inside a nested
	table, since DataFig cannot see that change on its own.

	@return ()
]=]
function Profile:MarkDirty()
	self._revision += 1
end

--[=[
	Returns true when the data changed after the last save.

	@return boolean
]=]
function Profile:IsDirty(): boolean
	return self._revision > self._savedRevision
end

--[=[
	Connects a callback to one key, or to every key when `key` is nil.

	@param key string?
	@param callback (key: any, value: any) -> ()
	@return Connection
]=]
function Profile:OnChanged(key: string?, callback: (any, any) -> ()): any
	if key == nil then
		return self.Changed:Connect(callback)
	end

	return self.Changed:Connect(function(changedKey: any, value: any)
		if changedKey == key then
			callback(changedKey, value)
		end
	end)
end

--[=[
	Alias of `OnChanged`.

	@param key string?
	@param callback (key: any, value: any) -> ()
	@return Connection
]=]
function Profile:OnChange(key: string?, callback: (any, any) -> ()): any
	return self:OnChanged(key, callback)
end

--[=[
	Connects a callback that runs after a successful save.

	@param callback (profile: ProfileObject) -> ()
	@return Connection
]=]
function Profile:OnSave(callback: (ProfileObject) -> ()): any
	return self.Saved:Connect(callback)
end

--[=[
	Connects a callback that runs when the profile is released.

	@param callback (profile: ProfileObject) -> ()
	@return Connection
]=]
function Profile:OnRelease(callback: (ProfileObject) -> ()): any
	return self.Released:Connect(callback)
end

--[=[
	Connects a callback for a global update that arrives on load.

	@param callback (updateType: string, data: any, update: any) -> ()
	@return Connection
]=]
function Profile:OnGlobalUpdate(callback: (string, any, any) -> ()): any
	return self.GlobalUpdateSignal:Connect(callback)
end

--[=[
	Connects a callback for the case where the session lock is lost.

	@param callback (reason: string) -> ()
	@return Connection
]=]
function Profile:OnLockLost(callback: (string) -> ()): any
	return self.LockLost:Connect(callback)
end

--[=[
	Saves the profile and yields. Returns `true` on success, or `false` and an error.

	@param options any?
	@return (boolean, any)
	@yields
]=]
function Profile:SaveAsync(options: any?): (boolean, any)
	if not self.IsActive then
		return false, "DataFig: the profile is not active"
	end

	if self.IsReadOnly then
		return false, "DataFig: the profile is read only and cannot save"
	end

	local ok, err = self._context.save(self, options)
	if ok then
		self.LastSavedAt = os.time()
		self.SaveCount += 1
		self._savedRevision = self._revision
		self.Saved:Fire(self)
	end

	return ok, err
end

--[=[
	Saves the profile and returns a Promise.

	@param options any?
	@return Promise
]=]
function Profile:Save(options: any?): any
	return Promise.try(function()
		return self:SaveAsync(options)
	end)
end

--[=[
	Saves the profile and releases the session lock, then fires `Released`.
	The profile cannot be used after this call.

	@param options any?
	@return (boolean, any)
	@yields
]=]
function Profile:ReleaseAsync(options: any?): (boolean, any)
	if not self.IsActive then
		return true, nil
	end

	local ok, err = self._context.release(self, options)
	if not ok then
		return false, err
	end

	self.IsActive = false
	self.Released:Fire(self)
	return true, nil
end

--[=[
	Releases the profile and returns a Promise.

	@param options any?
	@return Promise
]=]
function Profile:Release(options: any?): any
	return Promise.try(function()
		return self:ReleaseAsync(options)
	end)
end

--[=[
	Changes the stored data in one atomic step with `UpdateAsync`. The transform gets
	the saved data and returns the new data, or nil to cancel. When it returns a value,
	the change is all or nothing and the local data is replaced with the result.

	@param transform (data: any) -> any
	@return (boolean, any)
	@yields
]=]
function Profile:TransactionAsync(transform: (any) -> any): (boolean, any)
	if not self.IsActive then
		return false, "DataFig: the profile is not active"
	end

	local ok, err = self._context.transaction(self, transform)
	if ok then
		self.Saved:Fire(self)
	end

	return ok, err
end

--[=[
	Runs a transaction and returns a Promise.

	@param transform (data: any) -> any
	@return Promise
]=]
function Profile:Transaction(transform: (any) -> any): any
	return Promise.try(function()
		return self:TransactionAsync(transform)
	end)
end

--[=[
	Restores the latest DataFig backup, or a Roblox version when `options.version` is set.

	@param options { version: number? }?
	@return (boolean, any)
	@yields
]=]
function Profile:RollbackAsync(options: any?): (boolean, any)
	return self._context.rollback(self, options)
end

--[=[
	Rolls back and returns a Promise.

	@param options { version: number? }?
	@return Promise
]=]
function Profile:Rollback(options: any?): any
	return Promise.try(function()
		return self:RollbackAsync(options)
	end)
end

--[=[
	Returns the saved versions of this profile from Roblox.

	@return (boolean, any)
	@yields
]=]
function Profile:GetVersionsAsync(): (boolean, any)
	return self._context.versions(self)
end

--[=[
	Returns the pending global updates from the last load.

	@return (boolean, any)
	@yields
]=]
function Profile:GetGlobalUpdatesAsync(): (boolean, any)
	return self._context.globalUpdates(self)
end

--[=[
	Marks a global update as applied so it does not run again.

	@param id string
	@return (boolean, any)
	@yields
]=]
function Profile:MarkGlobalUpdateAppliedAsync(id: string): (boolean, any)
	return self._context.markGlobalUpdate(self, id)
end

--[=[
	Replicates a safe part of the data to this player's client. Pass nil to stop.

	```lua
	profile:Replicate({ "Coins", "Level" })
	```

	@param keys { string }?
]=]
function Profile:Replicate(keys: { string }?)
	self._replicatedKeys = keys
	if keys then
		self._context.replicate(self, keys)
	end
end

--[=[
	Sends the profile data to the client again.

	@return ()
]=]
function Profile:Publish()
	self._context.publish(self)
end

--[=[
	Turns read only mode on or off. A read only profile loads and plays, but it never
	writes to the DataStore.

	@param value boolean
	@param reason string?
]=]
function Profile:SetReadOnly(value: boolean, reason: string?)
	self.IsReadOnly = value
	if value then
		self.LockLost:Fire(reason or "read only mode")
	end
end

--[=[
	Removes every value from the data. The next save writes this empty table.

	@return ()
]=]
function Profile:Clear()
	self:Replace({})
end

function Profile:Destroy()
	self.IsActive = false
	self.Changed:DisconnectAll()
	self.Saved:DisconnectAll()
	self.Released:DisconnectAll()
	self.GlobalUpdateSignal:DisconnectAll()
	self.LockLost:DisconnectAll()
end

return Profile
