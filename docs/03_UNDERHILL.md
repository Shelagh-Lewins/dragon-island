# Underhill: Current Prototype Status

**Updated:** 1 January 2027
**Purpose:** Pick up the Godot prototype quickly in the next work session.

## Where to open the project

- Open the project folder `/home/shelagh/Repositories/dragon-island` in Godot 4.8 Stable.
- Run the project to open the level chooser. Select **Underhill** for the current level or **Deeper** for the second layout.
- To edit Underhill, open `scenes/underhill.tscn`. Terrain is painted on `Terrain/LevelTiles`; Gate objects are painted on `Objects`; mobile creature nodes are under `Creatures`.
- Save the level scene after editing its layout. Shared tile art, definitions, and rules are separate resources, so editing one level does not change the other.

For the overall engine and project plan, see [01_WORKING_NOTES.md](01_WORKING_NOTES.md). For the first-slice scope and open design decisions, see [02_FIRST_PROTOTYPE](02_FIRST_PROTOTYPE).

## What works now

- The start screen launches Underhill or Deeper through the shared gameplay scene.
- The isometric dungeon has Rock, Open Ground, Adamant, a Denizen Gate, and an Adventurer Gate. Gates are objects placed on open terrain. The Denizen Gate provides vision; unseen areas stay hidden, and explored areas outside current vision are dimmed with their remembered terrain.
- The game begins without creatures. A Magic Mole emerges from the Denizen Gate after five seconds, then clears the Gate into an adjacent open cell.
- The Mole is selectable. Clicking selected rock queues a dig; clicking open ground orders movement. The Mole only digs the player-selected rock.
- A Goblin emerges from the Denizen Gate ten seconds after the Mole. The player can select the Goblin and order it to move to open ground. It cannot dig. After reaching its order, it resumes automatic combat behavior.
- The Halfling is an Adventurer. Its 20-second arrival timer starts only after the player explores the Adventurer Gate. The Halfling emerges only if there is an unoccupied adjacent open cell; if the tile is blocked, it waits and the HUD says why. In Underhill, dig open a tile beside the Adventurer Gate to give it an exit.
- Goblin and Halfling automatically pursue opposing creatures and attack with daggers. The Halfling prioritizes the Mole, but fights back when a Goblin reaches dagger range. Goblin and Mole are both Denizens; friendly fire is explicitly blocked.
- Combat range is checked continuously. Pursuit paths are recalculated every 0.05 simulation seconds toward the target's latest cell. The user confirmed this fixed the Goblin running past the Halfling.
- Creature health, attack damage, defence, walk speed, and run speed come from editable stat Resources. Defence subtracts from incoming damage. Health bars appear when a creature is hurt. Attacks have a brief slash effect; successful damage shows green droplets.
- Pause and simulation-speed controls are available. Only the explicit pause button stops time.

## Creature artwork and tuning data

The in-game Mole, Goblin, and Halfling now use the same artwork as the Level Palette previews. Their reusable preview textures are assigned by [creature_token.gd](../scripts/creatures/creature_token.gd).

Edit the current placeholder values in these Godot Resources:

| Creature | Resource | HP | Attack | Defence | Walk | Run |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Magic Mole | `resources/elements/creatures/magic_mole_stats.tres` | 10 | 0 | 0 | 112 | 168 |
| Goblin | `resources/elements/creatures/goblin_stats.tres` | 16 | 5 | 1 | 104 | 156 |
| Halfling | `resources/elements/creatures/halfling_stats.tres` | 12 | 4 | 0 | 112 | 168 |

All three use the shared dagger definition in `resources/elements/attacks/dagger.tres`: 42-pixel reach and one-second cooldown. Live creatures get a private copy of their stats, so taking damage does not edit the shared default.

## Main implementation files

- `scripts/main.gd` loads the selected level, reads the terrain and Gates, handles vision and digging, dispatches creature orders, and runs combat and Gate arrivals.
- `scripts/creatures/creature_token.gd` holds each creature's identity, current stats and health, movement state, Sprite2D, and health bar.
- `scripts/creatures/combat_effect.gd` draws the temporary dagger swipe and green damage particles.
- `scripts/data/creature_definition.gd`, `creature_stats.gd`, and `attack_definition.gd` define reusable data shapes.
- `resources/level_element_catalog.tres` populates the Level Palette. Individual creature definitions and stat Resources live in `resources/elements/creatures/`.
- `scenes/underhill.tscn` and `scenes/deeper.tscn` are separate editable map layouts. Shared terrain and Gate TileSets are in `resources/dungeon_tileset.tres` and `resources/object_tileset.tres`.

## Controls in the current prototype

1. Click the Magic Mole or Goblin to select it; click the same creature again to deselect.
2. With the Mole selected, click Rock to place or remove a dig order, or click Open Ground to move it.
3. With the Goblin selected, click Open Ground to move it. It cannot dig.
4. Use **PAUSE** to stop time explicitly; use **Speed** to cycle simulation speeds.

## Next useful checks

- In Underhill, reveal the Adventurer Gate and make an adjacent tile open. Confirm the timer starts on reveal, the Halfling appears only after the delay and with an exit available, then observe the duel and green damage effects.
- Test Goblin selection and movement while the Halfling is already pursuing the Mole. Check that the Goblin follows changing target positions and interrupts pursuit to attack within range.
- Tune the editable placeholder stats and the 0.05-second combat repath interval through play. Current values are for exploration, not balance.
- Save any map edits to `scenes/underhill.tscn` and confirm Deeper remains independent.
- Browser export and load-time evaluation are deliberately later work; the current focus is the local playable prototype.

## Validation so far

Godot 4.8 headless editor parsing and startup loads of the gameplay scene and Deeper scene have completed without script errors. The user has interactively confirmed that the Goblin pursuit response now works. The full encounter still needs a focused play-through after exposing the Adventurer Gate and providing an exit tile.
