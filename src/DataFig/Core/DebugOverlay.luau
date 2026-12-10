--!strict

local Services = require(script.Parent.Parent.Util.Services)

--[=[
	@class DebugOverlay
	An optional in-game panel with live DataFig counters.

	The server writes the counters to a folder in `ReplicatedStorage`. A LocalScript
	calls `DataFig.Client.enableDebugOverlay()` to show them. The panel is meant for
	testing. Turn `config.debugOverlay` off in a live game.
]=]
local DebugOverlay = {}

local FOLDER_NAME = "DataFigStats"

--[=[
	Writes the current counters for the client overlay. Server only.

	@param metrics any
	@param serverId string
	@param isMock boolean
	@param activeProfiles number
	@return ()
]=]
function DebugOverlay.publish(metrics: any, serverId: string, isMock: boolean, activeProfiles: number)
	local replicatedStorage = Services.get("ReplicatedStorage")
	if replicatedStorage == nil then
		return
	end

	local folder = replicatedStorage:FindFirstChild(FOLDER_NAME)
	if folder == nil then
		local created = Instance.new("Folder")
		created.Name = FOLDER_NAME
		created.Parent = replicatedStorage
		folder = created
	end

	local values: { [string]: any } = {
		loads = metrics.loads,
		saves = metrics.saves,
		saveFailures = metrics.saveFailures,
		skippedSaves = metrics.skippedSaves,
		requests = metrics.requests,
		failures = metrics.failures,
		retries = metrics.retries,
		queueLength = metrics.queueLength,
		locksStolen = metrics.locksStolen,
		activeProfiles = activeProfiles,
		isMock = isMock,
		serverId = serverId,
	}

	for name, value in values do
		(folder :: any):SetAttribute(name, value)
	end
end

--[=[
	Shows the panel on this client. Call it from a LocalScript.

	@return any
]=]
function DebugOverlay.show(): any
	local players = Services.get("Players")
	local replicatedStorage = Services.get("ReplicatedStorage")
	if players == nil or replicatedStorage == nil then
		return nil
	end

	local player = players.LocalPlayer
	if player == nil then
		return nil
	end

	local playerGui = player:WaitForChild("PlayerGui", 10) :: any
	if playerGui == nil then
		return nil
	end

	local existing = playerGui:FindFirstChild("DataFigOverlay")
	if existing then
		existing:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "DataFigOverlay"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.Parent = playerGui

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(1, 0)
	frame.Position = UDim2.new(1, -12, 0, 12)
	frame.Size = UDim2.new(0, 280, 0, 200)
	frame.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	frame.BackgroundTransparency = 0.15
	frame.BorderSizePixel = 0
	frame.Parent = screenGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 10, 0, 8)
	title.Size = UDim2.new(1, -20, 0, 18)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 13
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "DataFig"
	title.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "Lines"
	label.BackgroundTransparency = 1
	label.Position = UDim2.new(0, 10, 0, 30)
	label.Size = UDim2.new(1, -20, 1, -40)
	label.Font = Enum.Font.Code
	label.TextSize = 12
	label.TextColor3 = Color3.fromRGB(190, 190, 200)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.Text = "waiting for the server"
	label.Parent = frame

	task.spawn(function()
		while screenGui.Parent do
			local folder = replicatedStorage:FindFirstChild(FOLDER_NAME)
			if folder and folder:IsA("Folder") then
				local mode = if folder:GetAttribute("isMock") then "mock" else "live"
				label.Text = table.concat({
					`mode          {mode}`,
					`server        {tostring(folder:GetAttribute("serverId"))}`,
					`players       {tostring(folder:GetAttribute("activeProfiles"))}`,
					`loads         {tostring(folder:GetAttribute("loads"))}`,
					`saves         {tostring(folder:GetAttribute("saves"))}`,
					`save failures {tostring(folder:GetAttribute("saveFailures"))}`,
					`skipped saves {tostring(folder:GetAttribute("skippedSaves"))}`,
					`requests      {tostring(folder:GetAttribute("requests"))}`,
					`failures      {tostring(folder:GetAttribute("failures"))}`,
					`retries       {tostring(folder:GetAttribute("retries"))}`,
					`queue         {tostring(folder:GetAttribute("queueLength"))}`,
					`lock steals   {tostring(folder:GetAttribute("locksStolen"))}`,
				}, "\n")
			else
				label.Text = "waiting for the server"
			end
			task.wait(1)
		end
	end)

	return screenGui
end

return DebugOverlay
