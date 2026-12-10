# DataFig

DataFig is a player data library for Roblox. It replaces `DataStoreService` with a
safer layer: session locks, retries, a request budget queue, schema checks,
migrations, backups, global updates, leaderboards and a deletion helper.

DataFig uses the same Roblox DataStores as your own code. It does not make requests
free, and it does not keep data that Roblox failed to write. What it does is make the
risky parts hard to get wrong.

## Install

### Wally

```toml
[dependencies]
DataFig = "fsjvdasw/datafig@0.1.0"
```

Require it from `ReplicatedStorage.Packages`:

```lua
local DataFig = require(ReplicatedStorage.Packages.DataFig)
```

### rbxm

Download `DataFig.rbxm` from the latest release and put it in
`ReplicatedStorage.Packages`. Rename it to `DataFig` if your tools changed the name.

## Quick start

```lua
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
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

Players.PlayerAdded:Connect(function(player)
	local profile, err = store:LoadAsync(player.UserId)

	if profile == nil then
		player:Kick(`Your data could not load: {err}`)
		return
	end

	print(profile:Get("Coins"))

	profile:OnChanged("Coins", function(_key, value)
		print("new coin count", value)
	end)

	player.AncestryChanged:Connect(function()
		if not player:IsDescendantOf(game) then
			profile:Release()
		end
	end)
end)
```

DataFig saves on release, on a staggered auto-save timer, and through `BindToClose`
on shutdown. You do not need extra save code.

## What DataFig adds

| Need | DataFig |
| --- | --- |
| Two servers loading one profile | Session lock with timeout, steal and `OnLockLost` |
| Roblox outages | Retry with exponential backoff and jitter |
| Throttling | Budget aware request queue with priority |
| Bad data in a save | Schema checks that reject or repair |
| Old data after an update | Versioned migrations |
| Missing default keys | Deep reconcile from `template` |
| `Vector3`, `CFrame`, `Color3`, `Enum`, `DateTime`, `UDim2` | Type serialization built in |
| The 4MB key limit | LZW compression and base64 text |
| Corrupt data | Rolling backups and one call rollback |
| Idle players | Dirty check, so idle profiles skip writes |
| Gifts, bans, refunds for offline players | Global updates |
| Trading and party data between servers | Messaging channels |
| Leaderboards | Cached `OrderedDataStore` wrapper |
| Deletion requests | `WipeUserAsync`, including backups and versions |
| Studio without API access | In-memory mock store |

## Loading and releasing

```lua
local profile, err = store:LoadAsync(player.UserId)

if profile == nil then
	warn(err)
end

local ok, saveError = profile:SaveAsync()

profile:Release()
```

Every call has a Promise version without the `Async` suffix:

```lua
store:Load(player.UserId)
	:andThen(function(profile)
		return profile:Save()
	end)
	:catch(function(err)
		warn(err)
	end)
```

## Transactions

Change several keys together or not at all:

```lua
local ok, err = profile:TransactionAsync(function(data)
	if data.Coins < 100 then
		return nil
	end

	data.Coins -= 100
	data.Inventory[`Sword-{os.time()}`] = 1
	return data
end)
```

The change runs in `UpdateAsync`, so the server writes it once. Returning `nil`
cancels the transaction.

## Backups and rollback

DataFig keeps the last `config.backups` payloads for every player in a second key.
Restore the newest backup, or pick an older one:

```lua
profile:RollbackAsync()
profile:RollbackAsync({ backup = 2 })
```

Roblox also keeps its own versions. To use one:

```lua
local ok, versions = profile:GetVersionsAsync()
profile:RollbackAsync({ version = versions[1].version })
```

## Schema and migrations

```lua
local store = DataFig.new({
	name = "PlayerData",
	schemaVersion = 2,
	template = { Coins = 0, Gems = 0 },
	schema = {
		Coins = DataFig.types.number,
		Gems = DataFig.types.number,
	},
	migrations = {
		[2] = function(data, context)
			data.Gems = math.floor((data.Coins or 0) / 100)
			return data
		end,
	},
})
```

Migrations run in order. DataFig runs only the steps between the saved version and
`config.schemaVersion`. `config.onInvalidData` is `"repair"` by default, which fills
missing keys from the template and then checks again. Set it to `"reject"` to refuse
bad data on load and save, or `"ignore"` to log it and continue.

## Global updates

Updates for offline players:

```lua
store:AddGlobalUpdateAsync(userId, "Gift", { item = "Sword", amount = 1 })
```

On the next load, the profile fires `OnGlobalUpdate`:

```lua
profile:OnGlobalUpdate(function(updateType, data, update)
	if updateType == "Gift" then
		profile:Increment("Coins", data.amount)
		profile:MarkGlobalUpdateAppliedAsync(update.id)
	end
end)
```

## Leaderboards

```lua
local leaderboard = store:GetLeaderboard("Coins", {
	pageSize = 10,
	refreshInterval = 60,
})

leaderboard:TrackProfile(profile, "Coins")

local ok, top = leaderboard:GetTopAsync()

for _, entry in top do
	print(entry.rank, entry.userId, entry.value)
end
```

Reads use a cache for `refreshInterval` seconds. Writes go straight to the
`OrderedDataStore`.

## Cross server channels

```lua
local channel = store:GetChannel("trade")

channel:Subscribe(function(message)
	print("trade", message)
end)

channel:Post({ from = 1, to = 2, item = "Sword" })
```

This uses `MessagingService`. Delivery is best effort, and it needs a live server.

## Client replication

Server:

```lua
profile:Replicate({ "Coins", "Level" })
```

LocalScript:

```lua
local client = DataFig.Client.new()

print(client:Get("Coins"))

client:OnChanged(function(data)
	updateUI(data.Coins)
end)
```

Only the keys you list are sent, and only to the player who owns them.

## Debug overlay

```lua
local store = DataFig.new({
	name = "PlayerData",
	debugOverlay = true,
})
```

LocalScript:

```lua
DataFig.Client.enableDebugOverlay()
```

The panel shows saves, failures, retries, queue length and lock steals. Turn it off
in a live game.

## Mock store in Studio

DataFig uses an in-memory store in Studio by default, so it works with API access
off. Data lives while the play session runs. Set `mock = false` to test against the
real DataStores in Studio.

## Deletion requests

```lua
store:WipeUserAsync(userId)
```

This removes the main data, DataFig backups, global updates, the session lock and
leaderboard entries. It also tries to remove Roblox versions when the engine supports
`RemoveVersionAsync`.

## Config

| Option | Default | Meaning |
| --- | --- | --- |
| `name` | required | DataStore name |
| `scope` | `"global"` | DataStore scope |
| `template` | `{}` | Defaults for new data |
| `schema` | `nil` | `DataFig.types` checks |
| `schemaVersion` | `1` | Current data version |
| `migrations` | `{}` | `[version] = function(data, context)` |
| `onInvalidData` | `"repair"` | `"repair"`, `"reject"` or `"ignore"` |
| `mock` | `nil` | `nil` is Studio only, `true` forces mock |
| `compression` | `"auto"` | `"auto"`, `"lzw"` or `"none"` |
| `autosaveInterval` | `60` | Seconds between auto-saves |
| `sessionLock` | `true` | Lock profiles to one server |
| `lockTimeout` | `60` | Seconds before another server may steal a lock |
| `lockHeartbeat` | `20` | Seconds between lock refreshes |
| `readOnlyFallback` | `true` | Load a read only profile when DataStores fail |
| `backups` | `3` | Rolling backup count, `0` turns backups off |
| `budgetReserve` | `10` | Budget that DataFig leaves untouched |
| `maxConcurrentRequests` | `3` | Requests that may run together |
| `retries` | `{ attempts = 5, baseDelay = 0.5, maxDelay = 8, jitter = 0.25 }` | Retry settings |
| `bindToCloseTimeout` | `25` | Seconds to finish saves on shutdown |
| `keyPrefix` | `"user"` | Key prefix in the DataStore |
| `logLevel` | `"none"` | `"debug"`, `"info"`, `"warn"`, `"error"` |
| `debugOverlay` | `false` | Publish counters for the client panel |

## Events

On the store:

- `OnLoad(profile)`
- `OnSave(profile)`
- `OnRelease(profile)`
- `OnError(message, stage, profile)`
- `OnLockLost(profile, reason)`
- `OnGlobalUpdate(profile, update)`

On a profile, use the connect methods:

- `profile:OnChanged(key, callback)`
- `profile:OnSave(callback)`
- `profile:OnRelease(callback)`
- `profile:OnGlobalUpdate(callback)`
- `profile:OnLockLost(callback)`

## Honest limits

- DataFig uses the same DataStore limits as your own code. The queue makes
  throttling unlikely. It cannot remove the limit.
- A key must stay below 4MB. Compression helps with large tables, but a huge table
  can still be too big.
- Session locks are a second DataStore key. They only protect data that is written
  through DataFig.
- `MessagingService` messages can be lost. Use global updates or a DataStore for
  anything that must not be lost.
- `OrderedDataStore` is eventually consistent. A new score can take a moment to show.
- A wipe removes what DataFig and the Roblox API can reach. Roblox keeps internal
  copies for a time, and old versions may stay until their retention period ends.
- The mock store is memory only. It is not shared between servers or sessions.
- The built in Promise is small and follows the usual `andThen`, `catch`, `finally`,
  `await` shape. It is not the `evaera/promise` package.
- No library can save data after the server process is gone. `BindToClose` gives you
  the standard 30 second window, and DataFig uses it.

## Tested

During development, the core modules were tested with a Lune harness that checks
serialization round trips, compression, schema checks, reconcile, signals, promises,
retries, the budget queue and the mock store. The library type checks with `luau-lsp`
against the Roblox type definitions, and builds to `DataFig.rbxm` with Rojo. The
documentation site builds with Moonwave.

## License

MIT
