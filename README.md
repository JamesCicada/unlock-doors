# Unlock Doors

A GTA VI script mod for VISE. Walk up to a locked door and the game's own
prompt appears on it. Press it, and that one door unlocks and swings open.

![Jason at a locked house door with the prompt "Y Unlock Door"](images/prompt-controller.webp)

| Keyboard prompt | Unlocked | Inside |
|---|---|---|
| ![The same door with the prompt "F Unlock Door"](images/prompt-keyboard.webp) | ![Jason in the open doorway](images/door-open.webp) | ![A furnished room behind an open door](images/inside.webp) |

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

## What we found

Notes from working out how doors behave in game version 1.0.2.1.

### How many doors are locked

We loaded the built-up parts of the map piece by piece and wrote down every door
the game reported:

| | Doors |
|---|---|
| Found | 2409 |
| Locked | 528 |
| Locked and the size of a normal door, not a garage or gate | about 365 |

This was one pass in one save. Remote areas were skipped, and what is locked can
change with the story, so treat the numbers as a snapshot.

### What is behind them

Mostly, not much. We jumped between 10 places with the most locked doors and
opened 31 doors with the mod. All of them swung open, but many had no interior,
and the interiors that do exist were plain or looked tied to missions and cutscenes.
Don't expect a hidden city.

The biggest group is a good example: the tennis complex on Catalan Key has 36 locked
doors, and nearly all of them have no interior. The game does link those doors to
an interior in its data, so that link doesn't prove there's a room.

### Fake doors

![A shop door with shelves visible through the glass and no prompt](images/fake-shop-door.webp)

*Looks like a shop you could walk into. There's no door here, so there's no prompt.*

Some houses and shops look as if they have a room behind the door or window, but
it's a low-poly copy made to be seen from outside. At the ones we checked:

- The game had no door there, and no door-shaped object either.
- Hiding the building's pieces one by one never exposed a separate door.
- Going through the wall led to an empty shell, or to a shop without a floor.

There is nothing to unlock on those, so the mod shows no prompt.

### How a lock works

- A door has a record with several layers of flags. For each flag, the highest
  layer that sets it wins.
- Being locked is only one of the things that hold a door shut. It can also be
  barred, frozen or stuck, so clearing the lock alone isn't always enough.
- The mod clears all four on a layer meant for scripts and leaves the layers below
  alone. That's how it can give a door its old state back.
- The game only says where a door is while that part of the map is loaded.
- A door's position is its hinge. The mod uses the model's size to put the prompt
  on the handle side.

The places to scan came from "GTA VI Landmarks Data" by
[gtadb.org](https://map.gtadb.org) and contributors (CC BY 4.0).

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
