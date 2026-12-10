--!strict

local Services = require(script.Parent.Parent.Util.Services)
local SignalModule = require(script.Parent.Parent.Util.Signal)

--[=[
	@class Messaging
	A thin layer over `MessagingService` for live cross server messages: trades, party
	invites, refunds and similar.

	Messages are best effort. Roblox can drop them, and delivery takes a moment. Use a
	DataStore when a message must never be lost.
]=]
local Messaging = {} :: any
Messaging.__index = Messaging

local mockTopics: { [string]: { { callback: (any, number) -> () } } } = {}

export type Options = {
	mock: boolean?,
	logger: any?,
}

export type MessagingObject = {
	Topic: string,
	Subscribe: (MessagingObject, (message: any, sentAt: number) -> ()) -> any,
	Post: (MessagingObject, any) -> (boolean, any),
	Message: any,
	Destroy: (MessagingObject) -> (),
}

--[=[
	Creates a channel.

	@param topic string
	@param options Options?
	@return Messaging
]=]
function Messaging.new(topic: string, options: Options?): MessagingObject
	local self = setmetatable({}, Messaging)
	self.Topic = topic
	self._options = options or {}
	self._connections = {}
	self._subscription = nil
	self.Message = SignalModule.new()
	return (self :: any) :: MessagingObject
end

--[=[
	Subscribes a callback to the channel.

	@param callback (message: any, sentAt: number) -> ()
	@return Connection
]=]
function Messaging:Subscribe(callback: (any, number) -> ()): any
	local connection = self.Message:Connect(callback)

	if self._options.mock then
		local listeners = mockTopics[self.Topic]
		if listeners == nil then
			local created: { { callback: (any, number) -> () } } = {}
			mockTopics[self.Topic] = created
			listeners = created
		end
		table.insert(listeners, {
			callback = function(message: any, sentAt: number)
				self.Message:Fire(message, sentAt)
			end,
		})
		return connection
	end

	if self._subscription == nil then
		local messagingService = Services.get("MessagingService")
		if messagingService == nil then
			if self._options.logger then
				self._options.logger:warn("MessagingService is not available here")
			end
			return connection
		end

		local ok, result = pcall(function()
			return messagingService:SubscribeAsync(self.Topic, function(message: any)
				self.Message:Fire(message.Data, message.Sent)
			end)
		end)

		if ok then
			self._subscription = result
		elseif self._options.logger then
			self._options.logger:warn(`could not subscribe to "{self.Topic}": {tostring(result)}`)
		end
	end

	return connection
end

--[=[
	Sends a message to every server on the channel.

	@param message any
	@return (boolean, any)
]=]
function Messaging:Post(message: any): (boolean, any)
	if self._options.mock then
		local listeners: { { callback: (any, number) -> () } } = mockTopics[self.Topic] or {}
		local sentAt = os.time()
		for _, listener in table.clone(listeners) do
			task.defer(listener.callback, message, sentAt)
		end
		return true, nil
	end

	local messagingService = Services.get("MessagingService")
	if messagingService == nil then
		return false, "DataFig: MessagingService is not available here"
	end

	local ok, result = pcall(function()
		return messagingService:PublishAsync(self.Topic, message)
	end)

	if ok then
		return true, nil
	end

	return false, tostring(result)
end

--[=[
	Leaves the channel.

	@return ()
]=]
function Messaging:Destroy()
	if self._subscription then
		pcall(function()
			self._subscription:Disconnect()
		end)
		self._subscription = nil
	end

	if self._options.mock then
		mockTopics[self.Topic] = nil
	end

	self.Message:DisconnectAll()
end

return Messaging
