# Working Notes 01: Engine and First Slice

**Status:** Planning note, 31 December 2026. Godot 4.8 is the prototype engine; the production engine choice is deferred until the basic prototype is playable and reviewed.

**Initial release target:** itch.io, with a browser-playable HTML5 build. Also consider offering downloadable builds from the same project page.

## Project constraints from the overview

- Dragon Island is a browser based, 2D isometric dungeon management game.
- The player digs through a persistent dungeon, uncovers resources, develops rooms, and attracts denizens.
- Denizens have individual needs and abilities and must navigate the changing dungeon.
- The first prototype starts with one worker, a Magic Mole that can dig rock.
- Magic Moles only dig rock tiles selected by the player. The player can pick up and drop Denizens, or use a summoning spell to direct all Denizens toward a chosen tile. Aggressive Denizens pursue enemies they see or hear; Non-Aggressive Denizens flee from them.
- Dungeon areas currently visible to Denizens or a Denizen Gate are shown at full brightness. Previously explored areas remain visible but dimmed, showing their last observed state. Unexplored areas are concealed. Patrol orders help explore and maintain visibility.
- Content should be data driven, with room for future player made maps and mods.
- The first version should use an engine that could also support production. It is a technology exploration as much as a gameplay exploration.
- Gameplay should emphasize exploration and development, rather than conquest or defeat.

This note does not settle art direction, the exact gameplay loop, long-term loss/recovery conditions, or multiplayer. For the first prototype, all Denizens dead means an Adventurer victory. Later loss and recovery conditions may differ by Island. Movement and simulation run continuously in real time with pause and speed controls; only the explicit pause control stops time, and in-game menus do not pause. No individual character names have been established.

## Current level-authoring system

Build levels as organized Godot scenes. Terrain cells live in one or more `TileMapLayer` nodes; decorations use separate visual-only layers; cell-aligned objects are paintable scenes in an Objects TileMapLayer; mobile creatures are scene nodes under `Creatures`; markers and zones store level-specific setup. Shared definitions are typed Godot Resources with stable keys, and scene nodes or TileMap cells are their placements. The catalog has categories for Terrain, Objects, Creatures, Traps, Decorations, and Markers. The initial content defines Rock, Open Ground, Adamant, both Gates, and the Magic Mole, Goblin, and Halfling; unused categories can gain entries as the level design needs them.

Gates are objects placed on open terrain, not terrain types. The terrain cell stays walkable; each Gate object supplies its faction, arrival point, and (for the Denizen Gate) vision. When a creature appears from a Gate, it moves into an unoccupied adjacent open cell so it does not stay hidden beneath the Gate graphic. Prefer orthogonal exits, using a diagonal only when the sides are blocked. Terrain definitions hold walkability, diggability, vision blocking, and atlas coordinates. Object definitions point to reusable scenes and hold object behavior such as faction and sight. Creature definitions can hold a reusable scene and creature capabilities; the starting Magic Mole's dig, movement, and sight values come from its definition. TileSet Terrain Sets are reserved for connected visual transitions, not used as the master list of element types.

### Where the level data lives

- `scripts/data/` contains the shared definition schemas. All definitions inherit a stable `id`; it is the key shown to the designer and used by game logic.
- `resources/elements/<category>/` contains one Resource per reusable type. The initial catalog defines `rock`, `open`, `adamant`, `denizen_gate`, `adventurer_gate`, and `magic_mole`.
- `resources/level_element_catalog.tres` groups definitions for the editor's **Level Palette**. It has Terrain, Objects, Creatures, Traps, Decorations, and Markers collections. Adding a definition to a collection makes it appear in that palette category.
- Creature type resources reference default `CreatureStats` and an optional `AttackDefinition`. Each live creature keeps its own copied stats and current health, so damage to one creature does not alter the shared type defaults.
- `CreatureStats` currently holds maximum health, attack damage, defence (damage reduction), walk speed, and run speed. `AttackDefinition` currently identifies a dagger's hand-to-hand method, reach, and cooldown. The Goblin and Halfling numbers are balancing placeholders and can be edited in their individual Resources.
- `resources/dungeon_tileset.tres` contains the terrain atlas and a `tile_type` custom-data field. Each painted cell stores a stable key such as `rock` or `open`; terrain definitions connect that key to gameplay rules and the matching atlas coordinate.
- `resources/object_tileset.tres` is a separate TileSet with a Scenes Collection source for the Denizen and Adventurer Gate scenes.
- `scenes/underhill.tscn` stores the level layout: terrain cells under `Terrain/LevelTiles`, Gate scene cells under the `Objects` TileMapLayer, and groups for `Decorations`, `Creatures`, and `Markers`. The `Creatures` group renders above `Objects`; creature instances placed there inherit that ordering. Gate placements are cells in their own TileMapLayer and therefore paint and erase like tiles.
- The **Level Palette** is a labeled catalog; placement happens in the TileMap panel. Paint terrain on `Terrain/LevelTiles` and Gates on `Objects`. Save the active level scene to save its layout.

The Magic Mole's creature Resource supplies its movement, digging, and sight values; its token uses the same creature preview artwork shown in the Level Palette. The player can select either the Mole or Goblin; the Goblin takes move orders on open ground, then resumes automatic combat behavior. Goblin and Halfling definitions are in the catalog with editable stats and dagger attacks. In the first playable pass, the Mole arrives after five seconds and the Goblin after ten more. The Halfling's twenty-second arrival timer starts only after the Adventurer Gate is explored. A creature can leave a Gate only when an adjacent open tile is available; the HUD indicates when the Halfling is waiting at a blocked Gate. The Goblin and Halfling automatically pursue and attack opposing creatures; the Halfling prioritizes the Mole, while a Goblin can defeat the Halfling. Friendly fire is blocked. Attacks show a brief dagger swipe; successful damage adds green blood droplets and the health bar updates. Defence subtracts from incoming damage. The Gate icons are reusable scenes placed through the Objects TileMapLayer's Scenes Collection. Traps and additional creatures can use the same definition-and-placement pattern when they enter the playable slice. See [the first prototype plan](02_FIRST_PROTOTYPE) for category responsibilities.

Current editable combat placeholders:

| Creature | Health | Attack | Defence | Walk speed | Run speed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Magic Mole | 10 | 0 | 0 | 112 | 168 |
| Goblin | 16 | 5 | 1 | 104 | 156 |
| Halfling | 12 | 4 | 0 | 112 | 168 |

The shared dagger has a 42-pixel reach and a one-second cooldown. Creature values live in `resources/elements/creatures/*_stats.tres`; the attack lives in `resources/elements/attacks/dagger.tres`. Each spawned creature gets a private stats copy and current health.

## Project structure and scene responsibilities

- `project.godot` sets `scenes/main.tscn` as the project start scene.
- `scenes/main.tscn` is the start screen. It offers the available level scenes; selecting one loads `scenes/game.tscn` with that level and its display name.
- `scenes/game.tscn` contains the gameplay root and uses `scripts/main.gd` for the prototype's runtime logic, input, and display. The selected level is instanced under the `Level` node path.
- `scenes/underhill.tscn` and `scenes/deeper.tscn` are separate level layouts. Each stores its own terrain and Gate placements, plus the `Decorations`, `Creatures`, and `Markers` groups. They reuse shared definitions and TileSets. “Underhill” is a working name for the first level, not an established setting term.
- `resources/elements/` stores reusable type definitions. `resources/level_element_catalog.tres` groups them for the editor palette; `resources/dungeon_tileset.tres` and `resources/object_tileset.tres` provide the paintable terrain and Gate tiles.
- `scenes/objects/` contains reusable Gate scenes. `assets/` contains their artwork and other shared images. `scripts/` contains gameplay and data logic; `addons/` contains the Level Palette editor helper; `docs/` contains these notes and the prototype plan.

Each level is its own scene with its own placements while reusing shared definitions, artwork, and TileSets. The start screen currently offers Underhill and Deeper; campaign progression, portals, and unlocking levels remain future work.

## Godot and Defold against the first slice

| Requirement | Godot | Defold |
| --- | --- | --- |
| **Author an isometric level** | Strong fit. Godot's 2D TileSet supports isometric tile shapes in the editor. [TileSets](https://docs.godotengine.org/en/4.5/tutorials/2d/using_tilesets.html) | Possible, but higher risk. Defold has editable tilemaps and a Tiled exporter; its tilemap manual does not document an isometric layout. Treat Tiled import, rendering order, and level editing as items to prove in a spike. [Tile Maps](https://defold.com/manuals/tilemap/) · [Defold community discussion](https://forum.defold.com/t/how-can-2d-isometric-artstyles-be-used-in-defold/80942) |
| **Dig rock during play** | Map cells can be changed at runtime. | `tilemap.set_tile()` changes tiles at runtime, within the map's defined bounds. [Tile Maps](https://defold.com/manuals/tilemap/) |
| **Navigate a changing grid** | `AStarGrid2D` is built for grid pathfinding and supports marking cells as solid. This fits a dungeon whose walkable cells change when the player digs. [AStarGrid2D](https://docs.godotengine.org/en/4.5/classes/class_astargrid2d.html) | Grid pathfinding will likely need a library or project code. It is feasible, but must stay in sync with the custom isometric map representation. |
| **Author data driven content** | Built in JSON parsing and engine Resources support external definitions and editor-authored content. [JSON](https://docs.godotengine.org/en/4.5/classes/class_json.html) | Lua tables and custom resource files are viable. Browser builds do not have ordinary local filesystem access, so user mod loading needs an explicit design in either engine. [File access](https://defold.com/llms/manuals/file-access/) |
| **Run in browsers** | Web export uses WebAssembly and WebGL 2. Thread support has extra hosting requirements; it can be left off for an initial browser build. [Web export](https://docs.godotengine.org/en/4.5/tutorials/export/exporting_for_web.html) | HTML5 export uses WebAssembly. A non-threaded build works without cross-origin isolation; threaded builds need secure hosting and appropriate headers, and can include a non-threaded fallback. [HTML5](https://defold.com/manuals/html5/) |
| **Engine footprint and delivery** | Larger default web runtime, but the project can use custom export templates to strip unused features. | Much smaller default HTML5 runtime. Defold also supports shipping a small base build and loading additional content later. [Product overview and measurements](https://defold.com/product/) |

## Browser load time: evidence and limits

The Godot concern is real, especially for cold loads on mobile connections. Defold's published empty-project comparison lists compressed HTML5 download sizes of **6.68 MB for Godot 4.7.1** and **0.83 MB for Defold 1.13.0**, using default release settings with no extra optimizations and an empty cache. These are engine-baseline figures, not Dragon Island build sizes or load-time measurements. [Defold's comparison and methodology](https://defold.com/product/)

A community article demonstrates how a custom Godot 4.5 build can get substantially smaller: its example ends at **15.6 MB uncompressed and 3.69 MB as a compressed ZIP** after compiling custom templates and removing unused features. The author's earlier 4.4 example reached 2.7 MB with Brotli. These results come from a small sample project with a particular feature set; they do not establish mobile time-to-first-frame for Dragon Island. The author also reports that build-profile auto-detection needed manual fixes. [How to Minify Godot's Build Size](https://popcar.bearblog.dev/how-to-minify-godots-build-size/)

Godot's own guidance recommends compression and optimized templates for reducing web download and initialization time. Custom templates require build configuration and careful checks: a trimmed engine must retain every feature the game actually uses. [Godot size optimization](https://docs.godotengine.org/en/4.5/engine_details/development/compiling/optimizing_for_size.html) · [Godot web export](https://docs.godotengine.org/en/4.5/tutorials/export/exporting_for_web.html)

**Conclusion:** Optimization makes Godot a credible browser option, but the size figures alone do not show whether it will meet the game's mobile startup target. Defold retains a substantial default-size advantage; Godot retains a substantial isometric authoring and grid navigation advantage.

## Current plan

1. **Use Godot 4.8 to build and play the basic prototype.** Its isometric level tools and grid pathfinding make it a practical place to explore the game's core map and movement. This does not decide the production engine.
2. **Build the gameplay prototype before testing web delivery.** Start with the isometric map, player-selected digging, and the Magic Mole's continuous movement. Add the other agreed prototype systems in small playable steps.
3. **Review the gameplay and development workflow before choosing an engine.** Compare Godot with Defold against what the prototype actually needs, including map authoring, navigation, iteration speed, and browser requirements.
4. **Prove the itch.io browser delivery path after the basic prototype is playable.** Package the HTML5 export as a ZIP with `index.html` at its root. Use relative paths for packaged assets because itch hosts the game under a project subdirectory. Test the embedded build, not just the local export. [itch.io HTML5 upload guide](https://itch.io/docs/creators/html5)
5. **Measure web loading on agreed target devices before making the production-engine decision.** On the itch.io embed, record cold-cache download size and time to first interaction, then test a warm/cached visit. Use at least one representative mobile device and browser. The acceptable budget is still to be agreed; do not infer one from engine-only package sizes. Check itch.io's Mobile Friendly setting and fullscreen launch behavior as part of the mobile test.
6. **Choose the production engine using both gameplay and delivery evidence.** If Godot misses the agreed load budget after reasonable optimization, make a small Defold spike or port and compare measured load and development effort. Defold remains a production candidate, but its isometric authoring/rendering workflow needs proof too.

itch.io's HTML5 payment model currently uses donations. If paid access is needed, assess a downloadable build/listing alongside the browser build. [itch.io HTML5 payment details](https://itch.io/docs/creators/html5#can-i-take-payments-with-my-html5-game)

Keep content schemas and game rules clear enough to reimplement, but do not build a generic cross-engine abstraction layer. Map editor assets, scene structure, rendering, input, and engine APIs will be engine-specific; a Defold port would require real rework, not an automatic conversion.

## Decisions to revisit after the basic slice is playable

Use temporary defaults while establishing the core map, movement, digging, visibility, and commands. Resolve these questions using playtests and the Godot/itch.io workflow rather than trying to settle every detail upfront.

- Which mobile devices, browsers, and connection conditions define the target?
- What cold-load and time-to-interactive budget is acceptable?
- Is the isometric view a strict diamond-grid projection, or a broader visual style?
- How does the player define a patrol route, and how is it interrupted or resumed?
- How do pickup/drop, summoning, and threat responses take priority when they conflict?
- How should user-made content be imported and distributed in browser builds?
- Can a player permanently lose the dungeon, or should setbacks always allow recovery?
