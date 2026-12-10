--!strict

local PromiseModule = require(script.Parent.Parent.Util.Promise)

local Promise = PromiseModule

--[=[
	@class Leaderboard
	A cached view of an OrderedDataStore.

	Reads ask for the top N entries and keep the result in memory for
	`refreshInterval` seconds, so a busy game does not spend its budget on the same
	query. Writes go straight to the ordered store, so a score is never stale.

	OrderedDataStores are global, not per server. They are eventually consistent, so a
	new score can take a short time to show up.
]=]
local Leaderboard = {} :: any
Leaderboard.__index = Leaderboard

export type Entry = {
	key: string,
	value: number,
	rank: number,
	userId: number,
}

export type Options = {
	store: any,
	name: string,
	orderedDataStoreName: string?,
	pageSize: number?,
	refreshInterval: number?,
	logger: any?,
}

export type LeaderboardObject = {
	Name: string,
	_entries: { Entry },
	_lastRefresh: number,
	_options: Options,
	IsCached: (LeaderboardObject) -> boolean,
	GetTopAsync: (LeaderboardObject, boolean?) -> (boolean, any),
	GetTop: (LeaderboardObject, boolean?) -> any,
	GetRankAsync: (LeaderboardObject, number) -> (boolean, any),
	GetRank: (LeaderboardObject, number) -> any,
	SetScoreAsync: (LeaderboardObject, number, number) -> (boolean, any),
	SetScore: (LeaderboardObject, number, number) -> any,
	RemoveEntryAsync: (LeaderboardObject, number) -> (boolean, any),
	TrackProfile: (LeaderboardObject, any, string) -> any,
	Invalidate: (LeaderboardObject) -> (),
	StartAutoRefresh: (LeaderboardObject) -> (),
	StopAutoRefresh: (LeaderboardObject) -> (),
	Destroy: (LeaderboardObject) -> (),
}

--[=[
	Creates a Leaderboard. Use `store:GetLeaderboard` instead of this constructor.

	@param options Options
	@return Leaderboard
]=]
function Leaderboard.new(options: Options): LeaderboardObject
	local self = setmetatable({}, Leaderboard)
	self.Name = options.name
	self._options = options
	self._entries = {}
	self._lastRefresh = 0
	self._refreshThread = nil
	self._tracked = {}
	return (self :: any) :: LeaderboardObject
end

function Leaderboard:_orderedName(): string
	return self._options.orderedDataStoreName or self.Name
end

function Leaderboard:_pageSize(): number
	return self._options.pageSize or 10
end

--[=[
	Returns true when the cache is still fresh.

	@return boolean
]=]
function Leaderboard:IsCached(): boolean
	local interval = self._options.refreshInterval or 60
	return os.clock() - self._lastRefresh < interval
end

--[=[
	Returns the top entries. Uses the cache unless `force` is true.

	@param force boolean?
	@return (boolean, { Entry })
	@yields
]=]
function Leaderboard:GetTopAsync(force: boolean?): (boolean, any)
	if not force and self:IsCached() and #self._entries > 0 then
		return true, table.clone(self._entries)
	end

	local ok, entries = self._options.store:OrderedGetAsync(self:_orderedName(), false, self:_pageSize())
	if not ok then
		return false, entries
	end

	local results: { Entry } = {}
	for index, entry in entries do
		table.insert(results, {
			key = entry.key,
			value = entry.value,
			rank = index,
			userId = tonumber(entry.key) or 0,
		})
	end

	self._entries = results
	self._lastRefresh = os.clock()
	return true, table.clone(results)
end

--[=[
	Returns the top entries as a Promise.

	@param force boolean?
	@return Promise
]=]
function Leaderboard:GetTop(force: boolean?): any
	return Promise.try(function()
		return self:GetTopAsync(force)
	end)
end

--[=[
	Returns the rank of a user inside the cached top list. Returns nil when the user is
	not in the top list.

	@param userId number
	@return (boolean, number?)
	@yields
]=]
function Leaderboard:GetRankAsync(userId: number): (boolean, any)
	local ok, entries = self:GetTopAsync()
	if not ok then
		return false, entries
	end

	for _, entry in entries do
		if entry.userId == userId then
			return true, entry.rank
		end
	end

	return true, nil
end

--[=[
	Returns the rank as a Promise.

	@param userId number
	@return Promise
]=]
function Leaderboard:GetRank(userId: number): any
	return Promise.try(function()
		return self:GetRankAsync(userId)
	end)
end

--[=[
	Writes a score for a user.

	@param userId number
	@param score number
	@return (boolean, any)
	@yields
]=]
function Leaderboard:SetScoreAsync(userId: number, score: number): (boolean, any)
	local ok, err = self._options.store:OrderedSetAsync(self:_orderedName(), tostring(userId), score)
	if ok then
		self._lastRefresh = 0
	elseif self._options.logger then
		self._options.logger:warn(`leaderboard {self.Name} could not save a score: {tostring(err)}`)
	end
	return ok, err
end

--[=[
	Writes a score as a Promise.

	@param userId number
	@param score number
	@return Promise
]=]
function Leaderboard:SetScore(userId: number, score: number): any
	return Promise.try(function()
		return self:SetScoreAsync(userId, score)
	end)
end

--[=[
	Removes a user from the leaderboard.

	@param userId number
	@return (boolean, any)
	@yields
]=]
function Leaderboard:RemoveEntryAsync(userId: number): (boolean, any)
	return self._options.store:OrderedRemoveAsync(self:_orderedName(), tostring(userId))
end

--[=[
	Writes the score from a profile key every time the profile saves.

	```lua
	leaderboard:TrackProfile(profile, "Coins")
	```

	@param profile any
	@param key string
	@return Connection
]=]
function Leaderboard:TrackProfile(profile: any, key: string): any
	local existing = self._tracked[profile.UserId]
	if existing then
		existing:Disconnect()
		self._tracked[profile.UserId] = nil
	end

	local selfLeaderboard = self
	local connection = profile:OnSave(function()
		local value = profile:Get(key)
		if type(value) == "number" then
			selfLeaderboard:SetScoreAsync(profile.UserId, value)
		end
	end)

	self._tracked[profile.UserId] = connection
	return connection
end

--[=[
	Marks the cache as old so the next read asks Roblox again.

	@return ()
]=]
function Leaderboard:Invalidate()
	self._lastRefresh = 0
end

--[=[
	Refreshes the cache in the background at the configured interval.

	@return ()
]=]
function Leaderboard:StartAutoRefresh()
	if self._refreshThread then
		return
	end

	self._refreshThread = true
	task.spawn(function()
		while self._refreshThread do
			local interval = self._options.refreshInterval or 60
			task.wait(interval)
			if not self._refreshThread then
				break
			end
			self:GetTopAsync(true)
		end
	end)
end

--[=[
	Stops the background refresh.

	@return ()
]=]
function Leaderboard:StopAutoRefresh()
	self._refreshThread = nil
end

--[=[
	Stops tracking and clears the cache.

	@return ()
]=]
function Leaderboard:Destroy()
	self:StopAutoRefresh()
	for _, connection in self._tracked do
		connection:Disconnect()
	end
	table.clear(self._tracked)
	table.clear(self._entries)
end

return Leaderboard
