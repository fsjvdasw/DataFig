--!strict

local Services = require(script.Parent.Util.Services)
local SignalModule = require(script.Parent.Util.Signal)
local DebugOverlay = require(script.Parent.Core.DebugOverlay)

--[=[
	@class Client
	The client side of DataFig replication.

	```lua
	local DataFig = require(ReplicatedStorage.Packages.DataFig)
	local client = DataFig.Client.new()

	print(client:Get("Coins"))

	client:OnChanged(function(data)
		print("new coins", data.Coins)
	end)
	```

	The client only receives the keys that the server chose with
	`profile:Replicate({ ... })`.
]=]
local Client = {} :: any
Client.__index = Client

export type ClientObject = {
	Data: { [string]: any },
	Get: (ClientObject, string) -> any,
	GetData: (ClientObject) -> { [string]: any },
	OnChanged: (ClientObject, ((data: { [string]: any }) -> ())?) -> any,
	OnChange: (ClientObject, ((data: { [string]: any }) -> ())?) -> any,
	Destroy: (ClientObject) -> (),
}

--[=[
	Creates the client watcher. Use it in a LocalScript.

	@param options { remoteName: string? }?
	@return Client
]=]
function Client.new(options: any?): ClientObject
	local self = setmetatable({}, Client)
	self.Data = {}
	self._signal = SignalModule.new()
	self._connections = {}
	self._remote = nil

	local players = Services.get("Players")
	local replicatedStorage = Services.get("ReplicatedStorage")
	if players == nil or replicatedStorage == nil then
		return (self :: any) :: ClientObject
	end

	local remoteName = if type(options) == "table" and options.remoteName then options.remoteName else "DataFigReplication"
	local remote = replicatedStorage:WaitForChild(remoteName, 10)

	if remote == nil then
		warn(`[DataFig] the client did not find {remoteName}. Call profile:Replicate() on the server.`)
		return (self :: any) :: ClientObject
	end

	local player = players.LocalPlayer
	if player == nil then
		return (self :: any) :: ClientObject
	end

	self._remote = remote
	table.insert(self._connections, remote.OnClientEvent:Connect(function(payload: any)
		if type(payload) ~= "table" or payload.userId ~= player.UserId then
			return
		end

		self.Data = if type(payload.data) == "table" then payload.data else {}
		self._signal:Fire(self.Data)
	end))

	return (self :: any) :: ClientObject
end

--[=[
	Returns one replicated value.

	@param key string
	@return any
]=]
function Client:Get(key: string): any
	return self.Data[key]
end

--[=[
	Returns every replicated value.

	@return { [string]: any }
]=]
function Client:GetData(): { [string]: any }
	return self.Data
end

--[=[
	Connects a callback that runs when new data arrives.

	@param callback (data: { [string]: any }) -> ()
	@return Connection
]=]
function Client:OnChanged(callback: (({ [string]: any }) -> ())?): any
	return self._signal:Connect(callback or function() end)
end

--[=[
	Alias of `OnChanged`.

	@param callback (data: { [string]: any }) -> ()
	@return Connection
]=]
function Client:OnChange(callback: (({ [string]: any }) -> ())?): any
	return self:OnChanged(callback)
end

--[=[
	Shows the DataFig debug panel. The server must publish the counters first with
	`store:EnableDebugOverlay()`.

	@return any
]=]
function Client.enableDebugOverlay(): any
	return DebugOverlay.show()
end

--[=[
	Stops watching for data.

	@return ()
]=]
function Client:Destroy()
	for _, connection in self._connections do
		connection:Disconnect()
	end
	table.clear(self._connections)
	self._signal:DisconnectAll()
	self._remote = nil
end

return Client
