--!strict

--[=[
	@class Signal
	A small event object. DataFig uses it for every event it exposes.

	Connections do not need to be tracked manually. Calling `Disconnect` twice is safe.
]=]
local Signal = {} :: any
Signal.__index = Signal

export type Callback = (...any) -> ()

export type Connection = {
	Connected: boolean,
	Disconnect: (Connection, ...any) -> (),
}

type Entry = {
	callback: Callback,
	connection: Connection,
	once: boolean,
}

export type SignalObject = {
	_entries: { Entry },
	Connect: (SignalObject, Callback) -> Connection,
	Once: (SignalObject, Callback) -> Connection,
	Fire: (SignalObject, ...any) -> (),
	Wait: (SignalObject) -> ...any,
	DisconnectAll: (SignalObject) -> (),
	Destroy: (SignalObject) -> (),
}

--[=[
	Creates a new Signal.

	@return Signal
]=]
function Signal.new(): SignalObject
	local self = setmetatable({}, Signal)
	self._entries = {}
	return (self :: any) :: SignalObject
end

function Signal:_remove(entry: Entry)
	local entries = self._entries
	for index = #entries, 1, -1 do
		if entries[index] == entry then
			table.remove(entries, index)
			break
		end
	end
	entry.connection.Connected = false
end

--[=[
	Connects a callback to the signal.

	@param callback Callback
	@return Connection
]=]
function Signal:Connect(callback: Callback): Connection
	local entry: Entry = nil :: any
	local connection = {
		Connected = true,
		Disconnect = function(_self: Connection)
			self:_remove(entry)
		end,
	} :: Connection
	entry = {
		callback = callback,
		connection = connection,
		once = false,
	}
	table.insert(self._entries, entry)
	return connection
end

--[=[
	Connects a callback that runs one time.

	@param callback Callback
	@return Connection
]=]
function Signal:Once(callback: Callback): Connection
	local connection = self:Connect(callback)
	local selfSignal = (self :: any) :: SignalObject
	for _, entry in selfSignal._entries do
		if entry.connection == connection then
			entry.once = true
			break
		end
	end
	return connection
end

--[=[
	Fires the signal. Errors inside a callback are caught and reported, so one bad
	callback does not stop the others.

	@param ... any
]=]
function Signal:Fire(...: any)
	local entries: { Entry } = table.clone(self._entries)
	for _, entry in entries do
		if not entry.connection.Connected then
			continue
		end
		if entry.once then
			self:_remove(entry)
		end
		local results = table.pack(pcall(entry.callback, ...))
		if not results[1] then
			warn(`[DataFig] signal callback error: {tostring(results[2])}`)
		end
	end
end

--[=[
	Waits for the next fire of the signal.

	@return ... any
]=]
function Signal:Wait(): ...any
	local values = nil

	local connection = self:Connect(function(...: any)
		values = table.pack(...)
	end)

	while values == nil do
		task.wait(0.01)
	end

	connection:Disconnect()

	local packed = values :: { [number]: any, n: number }
	return table.unpack(packed, 1, packed.n)
end

function Signal:DisconnectAll()
	for _, entry in table.clone(self._entries) do
		self:_remove(entry)
	end
end

function Signal:Destroy()
	self:DisconnectAll()
end

return Signal
