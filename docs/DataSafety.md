---
sidebar_position: 3
---

# Schemas, migrations and backups

Data changes shape as a game grows. DataFig gives you three tools for that: a schema,
ordered migrations and rolling backups.

## Schema

```lua
local types = DataFig.types

local store = DataFig.new({
	name = "PlayerData",
	template = {
		Coins = 0,
		Level = 1,
		Inventory = {},
		Settings = { Music = true },
	},
	schema = {
		Coins = types.number,
		Level = types.number,
		Inventory = types.dictionary(types.number),
		Settings = types.record({
			Music = types.boolean,
			Volume = types.optional(types.number),
		}),
	},
})
```

DataFig checks the schema on load and before every save.
`onInvalidData` controls what happens:

- `"repair"` fills missing keys from the template and checks again. Bad values still
  stop the load or save.
- `"reject"` returns an error and does not touch the data.
- `"ignore"` logs the problem and continues.

The schema is a guard, not a full repair engine. It can add missing keys. It does not
guess a replacement for a number that became a table.

## Migrations

```lua
local store = DataFig.new({
	name = "PlayerData",
	schemaVersion = 2,
	migrations = {
		[2] = function(data, context)
			data.Gems = math.floor((data.Coins or 0) / 100)
			return data
		end,
	},
})
```

DataFig stores the version with the payload. On load it runs every migration between
the stored version and `schemaVersion`, in order. A migration that errors stops the
load with a message that names the version.

## Reconciliation

`template` is the source of truth for default keys. DataFig walks nested tables and
adds missing keys without touching values that already exist. An old save with only
`Coins` gets `Level`, `Inventory` and `Settings` back, and keeps its coin count.

## Backups

DataFig writes a copy of each save into a second key and keeps the newest
`config.backups` entries.

```lua
profile:RollbackAsync()
profile:RollbackAsync({ backup = 2 })
```

A rollback loads the backup, runs any migrations, checks the schema, writes the result
and replaces the live data. It does not change the player's client until the next
replication.

Roblox versions also work:

```lua
local ok, versions = profile:GetVersionsAsync()
profile:RollbackAsync({ version = versions[2].version })
```

## Honest notes

- Backup writes happen after the main save and are not awaited. A server that dies in
  that short window can miss the newest backup, but the main save is already safe.
- Backups are stored in the same DataStore name, so they count against your data
  quota. Keep `backups` small, or set it to `0`.
- `backups = 0` turns the ring off. Version rollback still works.
