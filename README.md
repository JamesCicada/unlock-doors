# Unlock Doors

A GTA VI script mod for VISE. Walk up to a locked door and the game's own
prompt appears on it. Press it, and that one door unlocks and swings open.

## Controls

| Input | What it does |
|---|---|
| **Y** (controller) | Unlock the door you're at |
| The prompt's key, or **E** (keyboard) | Same |
| **F2** | Write a report about nearby doors to `vise.log` |

## Install

You need game version **1.0.2.1** and **VISE 0.9.7** (the version it was made
with), including its `scripts/lib` folder.

1. Copy `scripts/unlock_doors.luau` into the `scripts` folder next to your game runner.
2. Start the game. If it's already running, the script loads by itself.

To remove it, delete the file.

## Good to know

- Only the door you're standing at is unlocked, never the whole map.
- During missions there are no prompts, and doors you unlocked are locked again.
  Reloading the script locks them again too.
- Some doors have nothing behind them. The mod opens the door; it can't add a room.
- Many house doors are part of the building's model, even with curtains and a room
  showing behind the glass. They can't be opened, so they never get a prompt.
- Pressing **F2** can make the game stutter for a moment while it looks around.
- On another game version the mod stops with a message instead of guessing.

## Settings

At the top of `unlock_doors.luau`: the keys, how close you need to be, and
`PAUSE_IN_MISSIONS`.

## Reporting a door

Stand at the door, press **F2**, and wait for "DOOR REPORT SAVED". Then post the
`unlock_doors:` lines from `vise.log` and say where the door is.

## Development

The tests run without the game, using [Lune](https://github.com/lune-org/lune):

```
lune run tests/unlock_doors.test.luau
```

`package.ps1` runs them and builds the zip in `dist`.

## License

[MIT](LICENSE)
