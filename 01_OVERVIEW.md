# Dragon Island - a small indie game project
## Concept
A tongue-in-cheek 2D isometric projection web-based video game, in which the player takes the part of the manager of a Dungeon. They will develop their underground realm, attract and develop Dungeon Denizens.

A successful Dungeon will attract the rarest and most characterful type of Denizen, the Dragon. While cretures such as Gnomes, Magic Moles, Bats, and so on are largely interchangeable, each Dragon is a unique entity with its own personality and special characteristics.

The player selects individual rock tiles for digging; Magic Moles only dig tiles the player has selected. The player can pick up a Denizen and drop it elsewhere. A summoning spell can direct all Denizens toward a designated tile. When Denizens see or hear an enemy, Aggressive Denizens move toward it while Non-Aggressive Denizens move away.

The player sees Dungeon areas currently visible to Denizens at full brightness. Previously explored areas remain visible but dimmed when no Denizen can currently see them. Patrol orders will be valuable for exploring the Dungeon and keeping areas in view.

The player's Dungeon must be defended from the depredations of self-styled "Adventurers", who are regarded by Dungeon Denizens as "murder hobos". Furnishings such as Gates and Traps will help with defence.

Each type of Denizen has characteristic abilities, and each individual has properties such as:
- health
- mood
- tiredness
- hunger
- attack strength
- defence strength
- special abilities such as fireball, ranged weapon, move unseen, disarm trap

A Dungeon is built within a mountainous island. It comprises a series of 2D levels, each with one or more portals connecting to other levels above or below. The player will dig out rock in the level to create passageways and rooms, and will discover resources within the rock. Levels above sea level can break through to the outside world, allowing the player to build open platforms that can be reached by air or sea. Game action is contained within the Dungeon, however other Islands containing other Dungeons can potentially be reached.

Unlike a standard level-based game, a level is not completed and abandoned when the player opens a portal to another level. Instead, their Dungeon will grow, level by level. Player interaction may be practically limited to one level at a time, but they can visit any level in their Dungeon, and move denizens and resources between them.

Although there is combat between Denizens and Murder Hobos, the focus of gameplay should be exploration and development, rather than conquest or defeat.

## Multiplayer
Multiplayer aspects could include:
- compete to take over or destroy dungeons belonging to other players
- compare dragons with other players
- interbreed dragons with other players
- collaborative play

## Customisation
The game should be data driven so that new maps, denizens, devices and art can be created as new releases and as player mods.

The game architecture must be highly flexible so that the design details can evolve rapidly and easily.

## Inspirations
### Setting
- Dungeons & Dragons
- Terry Pratchett
- Delicious in Dungeon
- Dungeon Keeper
- Viva La Dirt League

#### Visual style
- Roger Dean
- Alan Lee
- Aubrey Beardsley
- JRR Tolkien

## Questions
- Can a player lose? Can their Dungeon be destroyed or taken over?

## Development steps
1. Choose a technology. "Godot" is an early contender because it is open source, 2D first
2. Proof of concept playable prototype including Denizens, navigation routines, user interface, diggable rock in levels, combat.
3. Define architecture and data structure
4. Build real game
