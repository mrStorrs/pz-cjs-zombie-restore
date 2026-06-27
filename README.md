# CJS Zombie Restore

Lua-console helper for restoring indoor zombies in the building the player is standing in.

## Commands

```lua
CJSZombieRestore.previewHere()
CJSZombieRestore.spawnHere()
CJSZombieRestore.spawnHere(200)
CJSZombieRestore.status()
CJSZombieRestore.stop()
```

The default restore pass uses the current sandbox zombie population curve, scales it down for a lighter restore, caps the result at 200 zombies, excludes the player's current floor, and spawns in small batches.
