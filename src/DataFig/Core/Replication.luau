--!strict

local Services = require(script.Parent.Parent.Util.Services)

--[=[
	@class Replication
	Sends a safe part of a player's data to that player's client, so the client does not
	need its own RemoteEvent code.

	The server decides what to send with `profile:Replicate({ "Coins" })`. Only the
	player who owns the data receives it. Reads on the client use `DataFig.Client`.
]=]
local Replication = {} :: any
Replication.__index = Replication

export type Options = {
	remoteName: string?,
	logger: any?,
	throttle: number?,
}

export type ReplicationObject = {
	Send: (ReplicationObject, number, any) -> (),
	Destroy: (ReplicationObject) -> (),
}

--[=[
	Creates the replication channel.

	@param options Options?
	@return Replication
]=]
function Replication.new(options: Options?): ReplicationObject
	local self = setmetatable({}, Replication)
	local settings: Options = options or {}
	self._options = settings
	self._logger = self._options.logger
	self._pending = {}
	self._remote = nil :: any

	local replicatedStorage = Services.get("ReplicatedStorage")
	if replicatedStorage == nil then
		error("DataFig: ReplicatedStorage is not available here", 0)
	end

	local remoteName = self._options.remoteName or "DataFigReplication"
	local existing = replicatedStorage:FindFirstChild(remoteName)
	if existing and existing:IsA("RemoteEvent") then
		self._remote = existing
		return (self :: any) :: ReplicationObject
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = remoteName
	remote.Parent = replicatedStorage
	self._remote = remote

	return (self :: any) :: ReplicationObject
end

--[=[
	Sends data to one player. Sends are grouped inside a short window so a loop of
	changes does not flood the network.

	@param userId number
	@param data any
	@return ()
]=]
function Replication:Send(userId: number, data: any)
	local players = Services.get("Players")
	if players == nil or self._remote == nil then
		return
	end

	local player = players:GetPlayerByUserId(userId)
	if player == nil then
		return
	end

	if self._pending[userId] then
		self._pending[userId].data = data
		return
	end

	local entry = { data = data }
	self._pending[userId] = entry

	task.delay(self._options.throttle or 0.1, function()
		self._pending[userId] = nil
		local target = players:GetPlayerByUserId(userId)
		if target == nil then
			return
		end
		local ok, err = pcall(function()
			self._remote:FireClient(target, {
				userId = userId,
				data = entry.data,
			})
		end)
		if not ok and self._logger then
			self._logger:warn(`replication to {userId} failed: {tostring(err)}`)
		end
	end)
end

--[=[
	Removes the RemoteEvent and clears pending sends.

	@return ()
]=]
function Replication:Destroy()
	table.clear(self._pending)
	if self._remote and self._remote.Parent then
		self._remote:Destroy()
	end
	self._remote = nil :: any
end

return Replication
