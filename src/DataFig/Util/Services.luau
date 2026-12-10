--!strict

--[=[
	@class Services
	Returns a Roblox service when it exists on this client or server. DataFig uses it so
	the same module can load on the server and on the client.
]=]
local Services = {}

--[=[
	Returns a service, or nil when it is not available.

	@param name string
	@return any
]=]
function Services.get(name: string): any
	local ok, service = pcall(function()
		return game:GetService(name)
	end)

	if ok then
		return service
	end

	return game:FindService(name)
end

return Services
