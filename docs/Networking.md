---
sidebar_position: 4
---

# Global updates, leaderboards and replication

## Global updates

A global update is a message for a profile that is not loaded. It waits in the
DataStore and arrives the next time the player loads.

```lua
store:AddGlobalUpdateAsync(userId, "Refund", { coins = 250 })
```

The load reads pending updates and fires the profile event:

```lua
profile:OnGlobalUpdate(function(updateType, data, update)
	if updateType == "Refund" then
		profile:Increment("Coins", data.coins)
		profile:MarkGlobalUpdateAppliedAsync(update.id)
	end
end)
```

A short delay before `MarkGlobalUpdateAppliedAsync` runs the same update twice on the
next load. Write the handler so a second run is safe, or mark the update applied
first if the change is not repeatable.

You can read pending updates without a load:

```lua
local ok, updates = store:GetGlobalUpdatesAsync(userId)
```

The list is capped at `maxGlobalUpdates` (default 50). The oldest entries are dropped
first.

## Leaderboards

```lua
local leaderboard = store:GetLeaderboard("Coins", {
	pageSize = 10,
	refreshInterval = 60,
})

leaderboard:TrackProfile(profile, "Coins")

local ok, top = leaderboard:GetTopAsync()
```

`GetTopAsync` returns `{ key, value, rank, userId }` entries. Reads use a cache for
`refreshInterval` seconds; pass `true` to force a fresh read. Writes go straight to the
ordered store and clear the cache.

The ordered data store name defaults to the leaderboard name. Set
`orderedDataStoreName` when you need a different global key.

`OrderedDataStore` is eventually consistent. A player can see a score a moment after
it is written.

## Cross server channels

```lua
local channel = store:GetChannel("trade")

channel:Subscribe(function(message)
	print(message)
end)

channel:Post({ from = 1, to = 2, item = "Sword" })
```

Channels use `MessagingService`, which is best effort and needs a live server. In
Studio with the mock store, DataFig uses an in-memory channel so the code still runs.

Use a global update when a message must not be lost.

## Client replication

Replication sends a subset of the data to the player's own client. You do not need a
RemoteEvent of your own.

Server:

```lua
profile:Replicate({ "Coins", "Level" })

profile:Set("Coins", 50)
```

LocalScript:

```lua
local client = DataFig.Client.new()

print(client:Get("Coins"))

client:OnChanged(function(data)
	label.Text = tostring(data.Coins)
end)
```

DataFig groups changes inside a 0.1 second window, so a loop of changes does not flood
the network. Only keys in the list are sent, and only to the owner of the profile.
This is for display. The server must still check every purchase and every award.
