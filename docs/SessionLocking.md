---
sidebar_position: 2
---

# Session locking

A session lock stops two servers from owning the same profile at the same time. That
is what prevents the classic duplication exploit: a player joins two servers, both
servers load the same items, and each one saves its own copy.

## How the lock works

DataFig writes a lock record to a second key:

```lua
{
	serverId = "the server that owns the profile",
	time = 1720000000,
	userId = 123,
}
```

A load asks for the lock with `UpdateAsync`:

1. No lock, or a released lock: this server takes the lock.
2. This server already holds the lock: refresh the time.
3. Another server holds the lock and the lock is young: the load fails with a clear
   message.
4. Another server holds the lock and the lock is older than `lockTimeout`: this
   server steals the lock and reports the steal.

While a profile is active, DataFig refreshes the lock every `lockHeartbeat` seconds.
If the refresh fails, the profile turns read only, and these events fire:

```lua
store.OnLockLost:Connect(function(profile, reason)
	warn(`lock lost for {profile.UserId}: {reason}`)
	player:Kick("Your data is open on another server.")
end)

profile:OnLockLost(function(reason)
	warn(`this profile no longer saves: {reason}`)
end)
```

A read only profile still plays, but every save returns `false` and writes nothing.

## Settings

```lua
local store = DataFig.new({
	name = "PlayerData",
	lockTimeout = 60,
	lockHeartbeat = 20,
})
```

Keep `lockHeartbeat` well below `lockTimeout`. DataFig corrects the value when it is
too high.

## Limits

- A lock only protects data that is written through DataFig.
- If a server freezes for longer than `lockTimeout`, another server can steal the
  lock and save over the older data. Keep the timeout long enough for your worst
  server hitch.
- Roblox can stop a server at any time. The shutdown save covers the normal case, not
  a hard crash.
