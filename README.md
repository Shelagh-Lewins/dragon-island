# Dragon Island

Dragon Island is a 2D isometric dungeon management game. The project is being started in Godot 4.8 Stable, with an itch.io HTML5 build as the initial release target. Godot is still a provisional engine choice; browser startup will be measured on the first playable slice.

## Open the project

Open this folder in Godot 4.8 Stable and press **F5**. The start screen lets you choose **Underhill** or **Deeper**. The first playable prototype is being built in Godot; the production engine choice and web export evaluation will follow gameplay prototyping.

## Current prototype

Choose **Underhill** or **Deeper** on the start screen. The game starts without a Mole, but the Denizen Gate reveals nearby tiles using the same sight as a Denizen. Unexplored tiles stay hidden; explored tiles outside current sight are dim and show their last observed state. After about five seconds, a Mole arrives at the Gate and moves into adjacent open ground. Click it to select it, then click known rock to order a dig or known open ground to move it. Click the Mole again to deselect it. It follows a smoothed route across open ground; rock still blocks its path. The **Pause** button stops simulation time, and **Speed** cycles through faster simulation rates.

## Edit the level

Open either [`scenes/underhill.tscn`](scenes/underhill.tscn) or [`scenes/deeper.tscn`](scenes/deeper.tscn). Select `Terrain/LevelTiles` in the Scene tree, then use the **TileMap** panel's **Paint** mode and **Base Tiles** to paint rock, open ground, or Adamant. To paint Gates, select the separate `Objects` TileMapLayer, switch to the **TileMap** panel, choose a Gate under its scene collection, and click an open-ground cell. Erase a Gate with the TileMap eraser or right-click. The **Level Palette** dock lists stable keys; it is a reference, while the TileMap panel is what places the elements. Denizen Gates provide starting sight and the Mole's arrival point; Adventurer Gates mark an entry point. Save with **Ctrl+S**. The game reads the authored layout from the chosen level scene.

## Planning documents

- [`01_OVERVIEW.md`](01_OVERVIEW.md) — original concept and scope.
- [`docs/01_WORKING_NOTES.md`](docs/01_WORKING_NOTES.md) — engine comparison, project structure, and current direction.
- [`docs/02_FIRST_PROTOTYPE`](docs/02_FIRST_PROTOTYPE) — first playable prototype plan.
