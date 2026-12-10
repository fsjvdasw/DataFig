---
sidebar_position: 1
---

# Getting started

DataFig keeps player data in order on the server.

## Create one store

```lua
local DataFig = require(ReplicatedStorage.Packages.DataFig)

local store = DataFig.new({
	name = "PlayerData",
	template = {
		Coins = 0,
		Level = 1,
	},
})
```

Keep this store in one module. Each call to `DataFig.new` makes its own store, its own
sessions and its own auto-save loop.

## Load a profile

```lua
Players.PlayerAdded:Connect(function(player)
	local profile, err = store:LoadAsync(player.UserId)

	if profile == nil then
		player:Kick(err)
		return
	end
end)
```

`LoadAsync` returns `nil` and a message when the profile is locked by another server
or the data cannot load. It does not throw for a normal lock conflict.

## Change data

```lua
profile:Set("Coins", 10)
profile:Increment("Coins", 5)
print(profile:Get("Coins"))
```

`Set` and `Increment` fire `Changed`. A direct change inside a nested table does not,
because DataFig cannot see it. Call `profile:MarkDirty()` after that kind of change.

## Release the profile

```lua
Players.PlayerRemoving:Connect(function(player)
	local profile = store:GetProfile(player.UserId)
	if profile then
		profile:Release()
	end
end)
```

`Release` saves and gives the lock back. DataFig also saves on a timer and on
`BindToClose`, so a player who leaves without a release still keeps their data in most
cases.

## Next

- [Session locking](SessionLocking)
- [Schemas, migrations and backups](DataSafety)
- [Global updates, leaderboards and replication](Networking)
