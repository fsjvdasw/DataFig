--!nonstrict

local LoggerModule = require(script.Util.Logger)
local PromiseModule = require(script.Util.Promise)
local SignalModule = require(script.Util.Signal)
local TableUtil = require(script.Util.Table)
local Schema = require(script.Core.Schema)
local StoreModule = require(script.Core.Store)
local ProfileModule = require(script.Core.Profile)
local LeaderboardModule = require(script.Core.Leaderboard)
local MessagingModule = require(script.Core.Messaging)
local ReplicationModule = require(script.Core.Replication)
local DebugOverlay = require(script.Core.DebugOverlay)
local MockStore = require(script.Core.MockStore)
local ClientModule = require(script.Client)

--[=[
	@class DataFig
	DataFig holds every player profile for one server. Create one instance on the server
	and keep it in a module so every script uses the same one.

	```lua
	local DataFig = require(ReplicatedStorage.Packages.DataFig)

	local store = DataFig.new({
		name = "PlayerData",
		template = {
			Coins = 0,
			Level = 1,
			Inventory = {},
		},
		schema = {
			Coins = DataFig.types.number,
			Level = DataFig.types.number,
			Inventory = DataFig.types.dictionary(DataFig.types.number),
		},
	})

	local profile, err = store:LoadAsync(player.UserId)
	```

	DataFig is not a magic layer over DataStores. It uses the same DataStoreService
	limits, and it cannot recover data that Roblox did not store. It does make the hard
	parts safe: locks, retries, the budget, migrations, validation and shutdown.
]=]
local DataFig = {}

DataFig.Version = "0.1.0"
DataFig.types = Schema.types
DataFig.Schema = Schema
DataFig.Promise = PromiseModule
DataFig.Signal = SignalModule
DataFig.Logger = LoggerModule
DataFig.MockStore = MockStore
DataFig.Profile = ProfileModule
DataFig.Leaderboard = LeaderboardModule
DataFig.Client = ClientModule

export type Profile = ProfileModule.ProfileObject
export type DataType = Schema.DataType
export type Connection = SignalModule.Connection

export type Config = {
	name: string,
	scope: string?,
	template: { [string]: any }?,
	schema: DataType?,
	schemaVersion: number?,
	migrations: { [number]: (data: any, context: any) -> any }?,
	onInvalidData: string?,
	mock: boolean?,
	mockLatency: number?,
	mockFailureRate: number?,
	compression: string?,
	retries: { attempts: number?, baseDelay: number?, maxDelay: number?, jitter: number? }?,
	autosaveInterval: number?,
	budgetReserve: number?,
	maxConcurrentRequests: number?,
	sessionLock: boolean?,
	lockTimeout: number?,
	lockHeartbeat: number?,
	readOnlyFallback: boolean?,
	backups: number?,
	maxGlobalUpdates: number?,
	bindToClose: boolean?,
	bindToCloseTimeout: number?,
	keyPrefix: string?,
	logLevel: string?,
	logSink: ((message: string, level: string) -> ())?,
	logger: any?,
	beforeSave: any?,
	afterLoad: any?,
	afterSave: any?,
	onError: ((message: string, stage: string, profile: any) -> ())?,
	remoteName: string?,
	debugOverlay: boolean?,
}

export type DataStore = {
	config: Config,
	serverId: string,
	profiles: { [number]: Profile },
	OnLoad: any,
	OnSave: any,
	OnRelease: any,
	OnError: any,
	OnLockLost: any,
	OnGlobalUpdate: any,
	IsMock: (DataStore) -> boolean,
	LoadAsync: (DataStore, number, any?) -> (Profile?, string?),
	Load: (DataStore, number, any?) -> any,
	GetProfile: (DataStore, number) -> Profile?,
	SaveAllAsync: (DataStore, any?) -> (boolean, any),
	SaveAll: (DataStore, any?) -> any,
	WipeUserAsync: (DataStore, number) -> (boolean, any),
	WipeUser: (DataStore, number) -> any,
	AddGlobalUpdateAsync: (DataStore, number, string, any) -> (boolean, any),
	AddGlobalUpdate: (DataStore, number, string, any) -> any,
	GetGlobalUpdatesAsync: (DataStore, number) -> (boolean, any),
	GetLeaderboard: (DataStore, string, any?) -> any,
	GetChannel: (DataStore, string) -> any,
	GetMetrics: (DataStore) -> any,
	EnableDebugOverlay: (DataStore) -> (),
	Shutdown: (DataStore, number?) -> (),
	Destroy: (DataStore) -> (),
}

local DEFAULT_RETRIES = {
	attempts = 5,
	baseDelay = 0.5,
	maxDelay = 8,
	jitter = 0.25,
}

local DEFAULT_CONFIG = {
	scope = "global",
	schemaVersion = 1,
	onInvalidData = "repair",
	mockLatency = 0.01,
	mockFailureRate = 0,
	compression = "auto",
	autosaveInterval = 60,
	budgetReserve = 10,
	maxConcurrentRequests = 3,
	sessionLock = true,
	lockTimeout = 60,
	lockHeartbeat = 20,
	readOnlyFallback = true,
	backups = 3,
	maxGlobalUpdates = 50,
	bindToClose = true,
	bindToCloseTimeout = 25,
	keyPrefix = "user",
	logLevel = "none",
	remoteName = "DataFigReplication",
	debugOverlay = false,
}

local function toList(value: any): { any }
	if value == nil then
		return {}
	end
	if type(value) == "function" then
		return { value }
	end
	if type(value) == "table" then
		return table.clone(value)
	end
	return {}
end

local function normalizeConfig(config: any): any
	if type(config) ~= "table" then
		error("DataFig.new needs a config table", 2)
	end

	if type(config.name) ~= "string" or config.name == "" then
		error("DataFig.new needs config.name as a non empty string", 2)
	end

	if config.template ~= nil and type(config.template) ~= "table" then
		error("DataFig.new needs config.template to be a table", 2)
	end

	local settings = table.clone(DEFAULT_CONFIG)
	for key, value in config do
		settings[key] = value
	end

	local retries = table.clone(DEFAULT_RETRIES)
	if type(settings.retries) == "table" then
		for key, value in settings.retries do
			retries[key] = value
		end
	end
	settings.retries = retries

	settings.template = config.template or {}
	settings.schemaVersion = math.max(1, math.floor(tonumber(settings.schemaVersion) or 1))
	settings.autosaveInterval = math.max(5, tonumber(settings.autosaveInterval) or 60)
	settings.lockTimeout = math.max(5, tonumber(settings.lockTimeout) or 60)
	settings.lockHeartbeat = math.max(1, tonumber(settings.lockHeartbeat) or 20)
	settings.backups = math.max(0, math.floor(tonumber(settings.backups) or 3))
	settings.maxGlobalUpdates = math.max(1, math.floor(tonumber(settings.maxGlobalUpdates) or 50))
	settings.budgetReserve = math.max(0, tonumber(settings.budgetReserve) or 10)
	settings.maxConcurrentRequests = math.max(1, math.floor(tonumber(settings.maxConcurrentRequests) or 3))

	if settings.lockHeartbeat >= settings.lockTimeout then
		settings.lockHeartbeat = math.max(1, math.floor(settings.lockTimeout / 3))
	end

	return settings
end

local function resolveServerId(): string
	local jobId = game.JobId
	if type(jobId) == "string" and jobId ~= "" then
		return jobId
	end
	return `studio-{math.random(100000, 999999)}-{math.floor(os.clock() * 1000)}`
end

--[=[
	Creates a DataFig instance.

	@param config Config
	@return DataStore
]=]
function DataFig.new(config: any?): any
	local settings = normalizeConfig(config)
	local self = setmetatable({}, DataFig)

	self.config = settings
	self.serverId = resolveServerId()
	self.profiles = {}
	self._leaderboards = {}
	self._channels = {}
	self._destroyed = false
	self._autosaveRunning = true
	self._shuttingDown = false
	self._shutdownFinished = false
	self._backupWrites = {}
	self._beforeSave = toList(settings.beforeSave)
	self._afterLoad = toList(settings.afterLoad)
	self._afterSave = toList(settings.afterSave)
	self._logger = settings.logger or LoggerModule.new(settings.name, settings.logLevel, settings.logSink)
	self._replication = nil
	self._overlayStarted = false

	self._metrics = {
		loads = 0,
		saves = 0,
		saveFailures = 0,
		skippedSaves = 0,
		requests = 0,
		failures = 0,
		retries = 0,
		queueLength = 0,
		locksStolen = 0,
	}

	self.store = StoreModule.new({
		name = settings.name,
		scope = settings.scope,
		mock = settings.mock,
		mockLatency = settings.mockLatency,
		mockFailureRate = settings.mockFailureRate,
		compression = settings.compression,
		retries = settings.retries,
		budgetReserve = settings.budgetReserve,
		maxConcurrentRequests = settings.maxConcurrentRequests,
	}, self._metrics)

	self.OnLoad = SignalModule.new()
	self.OnSave = SignalModule.new()
	self.OnRelease = SignalModule.new()
	self.OnError = SignalModule.new()
	self.OnLockLost = SignalModule.new()
	self.OnGlobalUpdate = SignalModule.new()

	if settings.bindToClose then
		self._bindConnection = game:BindToClose(function()
			self:Shutdown()
		end)
	end

	self:_startAutosave()

	if settings.sessionLock then
		self:_startLockHeartbeat()
	end

	if settings.debugOverlay then
		self:EnableDebugOverlay()
	end

	return (self :: any) :: any
end

function DataFig:_key(userId: number): string
	return `{self.config.keyPrefix}/{userId}`
end

function DataFig:_lockKey(userId: number): string
	return `{self.config.keyPrefix}/{userId}:lock`
end

function DataFig:_backupKey(userId: number): string
	return `{self.config.keyPrefix}/{userId}:backups`
end

function DataFig:_globalKey(userId: number): string
	return `{self.config.keyPrefix}/{userId}:global`
end

function DataFig:_reportError(message: string, stage: string, profile: any)
	self._metrics.failures += 1
	self._logger:error(message)
	self.OnError:Fire(message, stage, profile)

	if self.config.onError then
		local ok, err = pcall(self.config.onError, message, stage, profile)
		if not ok then
			self._logger:error(`onError callback failed: {tostring(err)}`)
		end
	end
end

function DataFig:_validate(data: any): (boolean, string?)
	if not self.config.schema then
		return true, nil
	end

	return Schema.validate(data, self.config.schema)
end

function DataFig:_migrate(data: any, fromVersion: number, userId: number): (boolean, any)
	local targetVersion = self.config.schemaVersion

	if fromVersion >= targetVersion then
		return true, data
	end

	local current = data

	for version = fromVersion + 1, targetVersion do
		local migration = self.config.migrations[version]
		if migration then
			local ok, result = pcall(migration, current, {
				userId = userId,
				fromVersion = fromVersion,
				toVersion = version,
				store = self,
			})

			if not ok then
				return false, `DataFig: migration {version} failed for {userId}: {tostring(result)}`
			end

			if type(result) ~= "table" then
				return false, `DataFig: migration {version} for {userId} returned no data`
			end

			current = result
		end
	end

	self._logger:debug(`migrated {userId} from version {fromVersion} to {targetVersion}`)
	return true, current
end

function DataFig:_acquireLock(userId: number): (boolean, string?)
	local now = os.time()
	local outcome = "blocked"
	local owner = "unknown"

	local ok, result = self.store:UpdateAsync(self:_lockKey(userId), function(current: any)
		if type(current) ~= "table" or current.released == true then
			outcome = "acquired"
			return { serverId = self.serverId, time = now, userId = userId }
		end

		if current.serverId == self.serverId then
			outcome = "refreshed"
			return { serverId = self.serverId, time = now, userId = userId }
		end

		local lockTime = tonumber(current.time) or 0
		if now - lockTime > self.config.lockTimeout then
			outcome = "stolen"
			owner = tostring(current.serverId)
			return { serverId = self.serverId, time = now, userId = userId }
		end

		owner = tostring(current.serverId)
		return nil
	end, 200, 3)

	if not ok then
		return false, `DataFig: the lock request for {userId} failed: {tostring(result)}`
	end

	if outcome == "stolen" then
		self._metrics.locksStolen += 1
		self._logger:warn(`stole an expired lock for {userId} from {owner}`)
	end

	if type(result) == "table" and result.serverId == self.serverId then
		return true, nil
	end

	return false, `DataFig: {userId} is locked by another server ({owner})`
end

function DataFig:_releaseLock(userId: number): (boolean, any)
	if not self.config.sessionLock then
		return true, nil
	end

	return self.store:UpdateAsync(self:_lockKey(userId), function(current: any)
		if type(current) == "table" and current.serverId == self.serverId then
			return { serverId = "", time = 0, released = true }
		end
		return nil
	end, 200, 2)
end

function DataFig:_readGlobalUpdates(userId: number): (boolean, any)
	local ok, stored = self.store:GetAsync(self:_globalKey(userId), 30)
	if not ok then
		return false, stored
	end

	if type(stored) ~= "table" or type(stored.entries) ~= "table" then
		return true, {}
	end

	local pending = {}
	for _, entry in stored.entries do
		if type(entry) == "table" and entry.applied ~= true then
			table.insert(pending, entry)
		end
	end

	return true, pending
end

function DataFig:_markGlobalUpdate(userId: number, id: string): (boolean, any)
	return self.store:UpdateAsync(self:_globalKey(userId), function(current: any)
		if type(current) ~= "table" or type(current.entries) ~= "table" then
			return nil
		end

		local changed = false
		for _, entry in current.entries do
			if type(entry) == "table" and entry.id == id then
				entry.applied = true
				changed = true
			end
		end

		if not changed then
			return nil
		end

		return { entries = current.entries }
	end, 50, 4)
end

function DataFig:_scheduleNextSave(profile: any)
	local interval = self.config.autosaveInterval
	profile._nextSaveAt = os.clock() + interval + math.random() * interval * 0.5
end

function DataFig:_startAutosave()
	task.spawn(function()
		while self._autosaveRunning and not self._destroyed do
			task.wait(1)
			local now = os.clock()
			for _, profile in self.profiles do
				if profile.IsActive and profile._nextSaveAt <= now then
					self:_scheduleNextSave(profile)
					if profile:IsDirty() and not profile.IsReadOnly then
						task.spawn(function()
							self:_save(profile, { automatic = true })
						end)
					end
				end
			end
		end
	end)
end

function DataFig:_startLockHeartbeat()
	task.spawn(function()
		while not self._destroyed do
			task.wait(self.config.lockHeartbeat)

			if self._destroyed then
				break
			end

			for userId, profile in self.profiles do
				if profile.IsActive and not profile.IsReadOnly then
					local ok, err = self:_acquireLock(userId)
					if not ok then
						profile.IsActive = false
						self.profiles[userId] = nil
						profile:SetReadOnly(true, tostring(err))
						self.OnLockLost:Fire(profile, tostring(err))
						self:_reportError(tostring(err), "lock", profile)
					end
				end
			end
		end
	end)
end

--[=[
	Returns true when DataFig uses the in-memory mock store.

	@return boolean
]=]
function DataFig:IsMock(): boolean
	return self.store:IsMock()
end

--[=[
	Loads a profile and yields. Returns the profile, or nil and an error string when the
	profile is locked by another server or the data cannot load.

	@param userId number
	@param options { readOnly: boolean? }?
	@return (Profile?, string?)
	@yields
]=]
function DataFig:LoadAsync(userId: number, options: any?): (any, any)
	if type(userId) ~= "number" then
		return nil, "DataFig: LoadAsync needs a number userId"
	end

	if self._destroyed then
		return nil, "DataFig: the store is destroyed"
	end

	local existing = self.profiles[userId]
	if existing and existing.IsActive then
		return existing, nil
	end

	local settings = self.config
	local requestedReadOnly = type(options) == "table" and options.readOnly == true

	if settings.sessionLock and not requestedReadOnly then
		local lockOk, lockError = self:_acquireLock(userId)
		if not lockOk then
			self:_reportError(tostring(lockError), "lock", nil)
			return nil, lockError
		end
	end

	local dataOk, stored = self.store:GetAsync(self:_key(userId), 30)
	local readOnly = requestedReadOnly
	local storedPayload = nil

	if not dataOk then
		if settings.readOnlyFallback then
			readOnly = true
			self._logger:warn(`could not load {userId}, the session is read only: {tostring(stored)}`)
			self:_reportError(tostring(stored), "load", nil)
		else
			if settings.sessionLock and not requestedReadOnly then
				self:_releaseLock(userId)
			end
			local message = `DataFig: could not load {userId}: {tostring(stored)}`
			self:_reportError(message, "load", nil)
			return nil, message
		end
	end

	if dataOk and type(stored) == "table" then
		storedPayload = stored
	end

	local fromVersion = 0
	local playerData = {}

	if storedPayload then
		fromVersion = tonumber(storedPayload.v) or 0
		if type(storedPayload.d) == "table" then
			playerData = storedPayload.d
		end
	else
		playerData = TableUtil.deepClone(settings.template)
	end

	if storedPayload then
		local migratedOk, migratedData = self:_migrate(playerData, fromVersion, userId)
		if not migratedOk then
			if settings.sessionLock and not requestedReadOnly then
				self:_releaseLock(userId)
			end
			self:_reportError(tostring(migratedData), "migration", nil)
			return nil, migratedData
		end
		playerData = migratedData
	end

	TableUtil.reconcile(playerData, settings.template)

	local valid, validationError = self:_validate(playerData)
	if not valid and settings.onInvalidData == "repair" then
		TableUtil.reconcile(playerData, settings.template)
		valid, validationError = self:_validate(playerData)
	end

	if not valid and settings.onInvalidData ~= "ignore" then
		local message = `DataFig: the data for {userId} is not valid: {validationError}`
		if settings.sessionLock and not requestedReadOnly then
			self:_releaseLock(userId)
		end
		self:_reportError(message, "schema", nil)
		return nil, message
	end

	if not valid then
		self._logger:warn(`the data for {userId} is not valid: {validationError}`)
	end

	local context = {
		userId = userId,
		key = self:_key(userId),
		isMock = self.store:IsMock(),
		serverId = self.serverId,
		schemaVersion = settings.schemaVersion,
		readOnly = readOnly,
		save = function(profile: any, saveOptions: any?)
			return self:_save(profile, saveOptions)
		end,
		release = function(profile: any, releaseOptions: any?)
			return self:_release(profile, releaseOptions)
		end,
		transaction = function(profile: any, transform: any)
			return self:_transaction(profile, transform)
		end,
		rollback = function(profile: any, rollbackOptions: any?)
			return self:_rollback(profile, rollbackOptions)
		end,
		versions = function(profile: any)
			return self.store:ListVersionsAsync(profile.Key, { pageSize = 50 })
		end,
		globalUpdates = function(_profile: any)
			return self:GetGlobalUpdatesAsync(userId)
		end,
		markGlobalUpdate = function(_profile: any, id: string)
			return self:_markGlobalUpdate(userId, id)
		end,
		replicate = function(profile: any, keys: any)
			self:_replicate(profile, keys)
		end,
		publish = function(profile: any)
			self:_replicate(profile, profile._replicatedKeys)
		end,
	}

	local profile = ProfileModule.new(context)
	profile.Data = playerData
	profile.IsNew = storedPayload == nil

	if readOnly then
		profile.IsReadOnly = true
	end

	for _, hook in self._afterLoad do
		local hookOk, result, hookError = pcall(hook, profile, profile.Data)
		if not hookOk then
			self:_reportError(`DataFig: afterLoad hook failed: {tostring(result)}`, "afterLoad", profile)
		elseif result == false then
			self:_reportError(tostring(hookError or "DataFig: afterLoad hook rejected the data"), "afterLoad", profile)
		elseif type(result) == "table" then
			profile.Data = result
		end
	end

	local updatesOk, updates = self:_readGlobalUpdates(userId)
	if updatesOk and type(updates) == "table" and #updates > 0 then
		for _, update in updates do
			profile.GlobalUpdateSignal:Fire(update.type, update.data, update)
			self.OnGlobalUpdate:Fire(profile, update)
		end
	end

	if not updatesOk then
		self._logger:warn(`could not read global updates for {userId}: {tostring(updates)}`)
	end

	self.profiles[userId] = profile
	self:_scheduleNextSave(profile)
	self._metrics.loads += 1
	self._logger:debug(`loaded {userId} in read only mode: {readOnly}`)

	self.OnLoad:Fire(profile)
	return profile, nil
end

--[=[
	Loads a profile and returns a Promise.

	@param userId number
	@param options { readOnly: boolean? }?
	@return Promise
]=]
function DataFig:Load(userId: number, options: any?): any
	return PromiseModule.try(function()
		return self:LoadAsync(userId, options)
	end)
end

--[=[
	Returns the active profile for a user, or nil.

	@param userId number
	@return Profile?
]=]
function DataFig:GetProfile(userId: number): any
	return self.profiles[userId]
end

function DataFig:_save(profile: any, options: any?): (boolean, any)
	if self._destroyed then
		return false, "DataFig: the store is destroyed"
	end

	if profile._saving then
		return false, "DataFig: a save is already running"
	end

	profile._saving = true
	local results = table.pack(pcall(self._saveInner, self, profile, options))
	profile._saving = false

	if not results[1] then
		local message = `DataFig: save failed: {tostring(results[2])}`
		self:_reportError(message, "save", profile)
		return false, message
	end

	return results[2], results[3]
end

function DataFig:_saveInner(profile: any, options: any?): (boolean, any)
	local settings = self.config
	local saveOptions = options or {}

	if not profile.IsActive then
		return false, "DataFig: the profile is not active"
	end

	if profile.IsReadOnly then
		return false, "DataFig: the profile is read only and cannot save"
	end

	if settings.sessionLock and profile.LockedBy ~= self.serverId then
		return false, "DataFig: this server does not own the session lock"
	end

	if not saveOptions.force and not profile:IsDirty() and profile.LastSavedAt > 0 then
		self._metrics.skippedSaves += 1
		return true, nil
	end

	local data = profile:Snapshot()

	for _, hook in self._beforeSave do
		local ok, result, failure = pcall(hook, profile, data)
		if not ok then
			local message = `DataFig: beforeSave hook failed: {tostring(result)}`
			self:_reportError(message, "beforeSave", profile)
			return false, message
		end

		if result == false then
			local message = tostring(failure or "DataFig: a beforeSave hook stopped the save")
			self:_reportError(message, "beforeSave", profile)
			return false, message
		end

		if type(result) == "table" then
			data = result
		end
	end

	TableUtil.reconcile(data, settings.template)

	local valid, validationError = self:_validate(data)
	if not valid then
		local message = `DataFig: refused to save {profile.UserId}: {validationError}`
		self:_reportError(message, "schema", profile)
		return false, message
	end

	local payload = {
		v = settings.schemaVersion,
		t = os.time(),
		d = data,
	}

	local ok, err = self.store:SetAsync(profile.Key, payload, 100)
	if not ok then
		self._metrics.saveFailures += 1
		local message = `DataFig: could not save {profile.UserId}: {tostring(err)}`
		self:_reportError(message, "save", profile)
		return false, message
	end

	profile.Data = data
	profile.LastSavedAt = os.time()
	self._metrics.saves += 1
	self._logger:debug(`saved {profile.UserId}`)

	for _, hook in self._afterSave do
		local hookOk, hookError = pcall(hook, profile, data)
		if not hookOk then
			self:_reportError(`DataFig: afterSave hook failed: {tostring(hookError)}`, "afterSave", profile)
		end
	end

	self:_writeBackup(profile, payload)
	self.OnSave:Fire(profile)
	return true, nil
end

function DataFig:_writeBackup(profile: any, payload: any)
	local count = self.config.backups
	if count <= 0 then
		return
	end

	if profile._backupWrite then
		return
	end

	profile._backupWrite = true
	local backupKey = self:_backupKey(profile.UserId)

	task.spawn(function()
		local ok, err = self.store:UpdateAsync(backupKey, function(current: any)
			local entries = if type(current) == "table" and type(current.entries) == "table" then current.entries else {}
			table.insert(entries, 1, {
				t = payload.t,
				v = payload.v,
				d = payload.d,
			})

			while #entries > count do
				table.remove(entries)
			end

			return { entries = entries }
		end, 5, 4)

		if not ok then
			self._logger:warn(`the backup for {profile.UserId} failed: {tostring(err)}`)
		end

		profile._backupWrite = false
	end)
end

function DataFig:_release(profile: any, options: any?): (boolean, any)
	if profile.IsReadOnly then
		self.profiles[profile.UserId] = nil
		self:_releaseLock(profile.UserId)
		self.OnRelease:Fire(profile)
		return true, nil
	end

	local ok, err = self:_save(profile, { force = true, automatic = false })

	if not ok then
		return false, err
	end

	self.profiles[profile.UserId] = nil
	self:_releaseLock(profile.UserId)
	self._logger:debug(`released {profile.UserId}`)
	self.OnRelease:Fire(profile)
	return true, nil
end

function DataFig:_transaction(profile: any, transform: any): (boolean, any)
	if profile.IsReadOnly then
		return false, "DataFig: the profile is read only and cannot run a transaction"
	end

	if self.config.sessionLock and profile.LockedBy ~= self.serverId then
		return false, "DataFig: this server does not own the session lock"
	end

	local ok, result = self.store:UpdateAsync(profile.Key, function(current: any)
		local stored: any
		if type(current) == "table" and type(current.d) == "table" then
			stored = current.d
		else
			stored = TableUtil.deepClone(self.config.template)
		end

		local draft = TableUtil.deepClone(stored)
		local nextData = transform(draft)

		if nextData == nil then
			return nil
		end

		if type(nextData) ~= "table" then
			error("DataFigValidationError: the transaction returned no table", 0)
		end

		TableUtil.reconcile(nextData, self.config.template)

		local valid, validationError = self:_validate(nextData)
		if not valid then
			error(`DataFigValidationError: {validationError}`, 0)
		end

		return {
			v = self.config.schemaVersion,
			t = os.time(),
			d = nextData,
		}
	end, 150, 3)

	if not ok then
		return false, result
	end

	if type(result) == "table" and type(result.d) == "table" then
		profile:Replace(result.d)
		profile._savedRevision = profile._revision
		self._metrics.saves += 1
	end

	return true, result
end

function DataFig:_rollback(profile: any, options: any?): (boolean, any)
	local settings = options or {}
	local payload = nil

	if type(settings.version) == "number" then
		local ok, value = self.store:GetVersionAsync(profile.Key, settings.version)
		if not ok then
			return false, value
		end
		if type(value) ~= "table" or type(value.d) ~= "table" then
			return false, `DataFig: version {settings.version} has no data`
		end
		payload = value
	else
		local ok, stored = self.store:GetAsync(self:_backupKey(profile.UserId), 60)
		if not ok then
			return false, stored
		end
		if type(stored) ~= "table" or type(stored.entries) ~= "table" or #stored.entries == 0 then
			return false, "DataFig: this profile has no backups"
		end
		local index = math.clamp(tonumber(settings.backup) or 1, 1, #stored.entries)
		payload = stored.entries[index]
	end

	local data = TableUtil.deepClone(payload.d)
	local migratedOk, migrated = self:_migrate(data, tonumber(payload.v) or 0, profile.UserId)
	if not migratedOk then
		return false, migrated
	end
	data = migrated

	TableUtil.reconcile(data, self.config.template)

	local valid, validationError = self:_validate(data)
	if not valid then
		return false, `DataFig: the backup is not valid: {validationError}`
	end

	local saveOk, saveError = self.store:SetAsync(profile.Key, {
		v = self.config.schemaVersion,
		t = os.time(),
		d = data,
	}, 150)

	if not saveOk then
		return false, saveError
	end

	profile:Replace(data)
	profile._savedRevision = profile._revision
	self._metrics.saves += 1
	self.OnSave:Fire(profile)
	return true, data
end

--[=[
	Saves every active profile in parallel and yields.

	@param options { force: boolean }?
	@return (boolean, any)
	@yields
]=]
function DataFig:SaveAllAsync(options: any?): (boolean, any)
	local promises = {}

	for _, profile in self.profiles do
		if profile.IsActive and not profile.IsReadOnly then
			table.insert(promises, PromiseModule.try(function()
				return self:_save(profile, {
					force = type(options) == "table" and options.force ~= false,
					automatic = true,
				})
			end))
		end
	end

	if #promises == 0 then
		return true, 0
	end

	local results = PromiseModule.all(promises):await()

	for _, result in results do
		if result[1] ~= true then
			return false, "DataFig: one or more profiles did not save"
		end
	end

	return true, #promises
end

--[=[
	Saves every active profile and returns a Promise.

	@param options { force: boolean }?
	@return Promise
]=]
function DataFig:SaveAll(options: any?): any
	return PromiseModule.try(function()
		return self:SaveAllAsync(options)
	end)
end

--[=[
	Wipes every DataFig record for a user: data, backups, global updates, the session
	lock, ordered leaderboard entries and the saved versions that Roblox lets DataFig
	remove.

	Use this for a Roblox data deletion request. Roblox keeps its own internal copies for
	a time, and DataFig cannot reach those.

	@param userId number
	@return (boolean, any)
	@yields
]=]
function DataFig:WipeUserAsync(userId: number): (boolean, any)
	if type(userId) ~= "number" then
		return false, "DataFig: WipeUserAsync needs a number userId"
	end

	local profile = self.profiles[userId]
	if profile then
		profile.IsActive = false
		profile.IsReadOnly = true
		profile:SetReadOnly(true, "the profile was wiped")
		self.profiles[userId] = nil
		profile:Destroy()
	end

	local failures = {}
	local keys = {
		self:_key(userId),
		self:_backupKey(userId),
		self:_globalKey(userId),
		self:_lockKey(userId),
	}

	for _, key in keys do
		local ok, err = self.store:RemoveAsync(key)
		if not ok then
			table.insert(failures, tostring(err))
		end
	end

	local versionsOk, versions = self.store:ListVersionsAsync(self:_key(userId), { pageSize = 100 })
	if versionsOk and type(versions) == "table" then
		for _, version in versions do
			self.store:RemoveVersionAsync(self:_key(userId), version.version)
		end
	end

	for _, leaderboard in self._leaderboards do
		leaderboard:RemoveEntryAsync(userId)
	end

	self._logger:info(`wiped every record for {userId}`)

	if #failures > 0 then
		return false, table.concat(failures, "; ")
	end

	return true, nil
end

--[=[
	Wipes every record for a user and returns a Promise.

	@param userId number
	@return Promise
]=]
function DataFig:WipeUser(userId: number): any
	return PromiseModule.try(function()
		return self:WipeUserAsync(userId)
	end)
end

--[=[
	Adds a global update for a user. The update is stored and arrives on the next load,
	even when the player is offline.

	```lua
	store:AddGlobalUpdateAsync(userId, "Gift", { item = "Sword", amount = 1 })
	```

	@param userId number
	@param updateType string
	@param data any
	@return (boolean, any)
	@yields
]=]
function DataFig:AddGlobalUpdateAsync(userId: number, updateType: string, data: any): (boolean, any)
	if type(userId) ~= "number" then
		return false, "DataFig: AddGlobalUpdateAsync needs a number userId"
	end

	if type(updateType) ~= "string" then
		return false, "DataFig: AddGlobalUpdateAsync needs a string update type"
	end

	local id = `{os.time()}-{math.random(100000, 999999)}`

	local ok, result = self.store:UpdateAsync(self:_globalKey(userId), function(current: any)
		local entries = if type(current) == "table" and type(current.entries) == "table" then current.entries else {}

		table.insert(entries, {
			id = id,
			type = updateType,
			data = data,
			time = os.time(),
			applied = false,
		})

		while #entries > self.config.maxGlobalUpdates do
			table.remove(entries, 1)
		end

		return { entries = entries }
	end, 50, 4)

	if not ok then
		return false, result
	end

	return true, id
end

--[=[
	Adds a global update and returns a Promise.

	@param userId number
	@param updateType string
	@param data any
	@return Promise
]=]
function DataFig:AddGlobalUpdate(userId: number, updateType: string, data: any): any
	return PromiseModule.try(function()
		return self:AddGlobalUpdateAsync(userId, updateType, data)
	end)
end

--[=[
	Returns the pending global updates for a user, online or offline.

	@param userId number
	@return (boolean, any)
	@yields
]=]
function DataFig:GetGlobalUpdatesAsync(userId: number): (boolean, any)
	return self:_readGlobalUpdates(userId)
end

--[=[
	Returns a cached leaderboard for this game.

	@param name string
	@param options { pageSize: number?, refreshInterval: number?, orderedDataStoreName: string? }?
	@return Leaderboard
]=]
function DataFig:GetLeaderboard(name: string, options: any?): any
	local existing = self._leaderboards[name]
	if existing then
		return existing
	end

	local settings = options or {}
	local leaderboard = LeaderboardModule.new({
		store = self.store,
		name = name,
		orderedDataStoreName = settings.orderedDataStoreName,
		pageSize = settings.pageSize,
		refreshInterval = settings.refreshInterval,
		logger = self._logger,
	})

	self._leaderboards[name] = leaderboard
	return leaderboard
end

--[=[
	Returns a cross server channel. Use it for live sync between servers, such as trades
	or party data.

	@param name string
	@return Messaging
]=]
function DataFig:GetChannel(name: string): any
	local topic = `{self.config.name}/channel/{name}`
	local existing = self._channels[topic]
	if existing then
		return existing
	end

	local channel = MessagingModule.new(topic, {
		mock = self.store:IsMock(),
		logger = self._logger,
	})

	self._channels[topic] = channel
	return channel
end

function DataFig:_replicate(profile: any, keys: any)
	if type(keys) ~= "table" or #keys == 0 then
		return
	end

	if self._replication == nil then
		local ok, replication = pcall(ReplicationModule.new, {
			remoteName = self.config.remoteName,
			logger = self._logger,
		})

		if not ok then
			self._logger:warn(`replication is not available: {tostring(replication)}`)
			return
		end

		self._replication = replication
	end

	local data = {}
	for _, key in keys do
		if type(key) == "string" then
			data[key] = profile.Data[key]
		end
	end

	self._replication:Send(profile.UserId, data)
end

--[=[
	Returns the live counters of this instance.

	@return { [string]: any }
]=]
function DataFig:GetMetrics(): any
	local activeProfiles = 0
	for _, profile in self.profiles do
		if profile.IsActive then
			activeProfiles += 1
		end
	end

	local metrics = table.clone(self._metrics)
	metrics.queueLength = self.store._queue:Length()
	metrics.activeProfiles = activeProfiles
	metrics.isMock = self.store:IsMock()
	metrics.serverId = self.serverId
	return metrics
end

--[=[
	Publishes the counters for the client debug panel. Turn `config.debugOverlay` on in
	a test place, not in a live game.

	@return ()
]=]
function DataFig:EnableDebugOverlay()
	if self._overlayStarted then
		return
	end

	self._overlayStarted = true

	task.spawn(function()
		while not self._destroyed do
			local metrics = self:GetMetrics()
			DebugOverlay.publish(metrics, self.serverId, self.store:IsMock(), metrics.activeProfiles)
			task.wait(2)
		end
	end)
end

--[=[
	Saves every active profile in parallel and releases the session locks. DataFig calls
	this from `BindToClose`.

	@param timeout number?
	@return ()
	@yields
]=]
function DataFig:Shutdown(timeout: number?)
	if self._shuttingDown then
		while not self._shutdownFinished and not self._destroyed do
			task.wait(0.05)
		end
		return
	end

	self._shuttingDown = true
	self._autosaveRunning = false

	local deadline = os.clock() + (timeout or self.config.bindToCloseTimeout)
	self._logger:info("shutting down and saving every profile")

	task.spawn(function()
		local promises = {}

		for _, profile in self.profiles do
			if profile.IsActive then
				table.insert(promises, PromiseModule.try(function()
					return self:_save(profile, { force = true, automatic = true })
				end))
			end
		end

		if #promises > 0 then
			PromiseModule.all(promises):await()
		end

		for _, profile in self.profiles do
			self:_releaseLock(profile.UserId)
		end

		self._shutdownFinished = true
	end)

	while not self._shutdownFinished and os.clock() < deadline do
		task.wait(0.1)
	end

	if not self._shutdownFinished then
		self._logger:warn("shutdown reached its time limit before every profile saved")
		self._shutdownFinished = true
	end

	self._destroyed = true
	self.store:Destroy()
end

--[=[
	Stops the loops and releases every resource. Profiles are not saved. Call
	`Shutdown` or release each profile first.

	@return ()
]=]
function DataFig:Destroy()
	if self._destroyed and self._shutdownFinished then
		return
	end

	self._destroyed = true
	self._autosaveRunning = false

	if self._bindConnection then
		self._bindConnection:Disconnect()
		self._bindConnection = nil
	end

	for _, profile in self.profiles do
		profile:Destroy()
	end
	table.clear(self.profiles)

	for _, leaderboard in self._leaderboards do
		leaderboard:Destroy()
	end
	table.clear(self._leaderboards)

	for _, channel in self._channels do
		channel:Destroy()
	end
	table.clear(self._channels)

	if self._replication then
		self._replication:Destroy()
		self._replication = nil
	end

	self.store:Destroy()

	for _, signal in { self.OnLoad, self.OnSave, self.OnRelease, self.OnError, self.OnLockLost, self.OnGlobalUpdate } do
		signal:DisconnectAll()
	end
end

return DataFig
