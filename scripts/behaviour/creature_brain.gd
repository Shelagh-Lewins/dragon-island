class_name CreatureBrain
extends RefCounted

# Chooses what a creature does next from its stats and what it can see. It decides
# only; main.gd carries the decision out (attacks, routes, effects).
#
# Rules, in priority order:
# 1. A creature with no attack, or below its self-preservation health, flees visible enemies.
# 2. Otherwise it picks a target among enemies it is willing to fight: one in reach first,
#    then its definition's preferred targets, then the nearest.
# 3. Willingness compares power (health x damage) with the enemy's: stronger enemies need
#    more aggression (see willing_to_fight).
# 4. An enemy it will not fight makes it flee when close; with no enemies it idles.

enum Action { IDLE, ATTACK, CHASE, FLEE }

const FLEE_TRIGGER_DISTANCE := 3.0 * NavigationGrid.TILE_WIDTH
const FLEE_RECHECK_SECONDS := 1.0
const FLEE_CELL_RINGS: Array[int] = [3, 5, 7]
const FLEE_DIRECTIONS := 16
const WANDER_PAUSE_RANGE := Vector2(2.0, 6.0)

var grid: NavigationGrid
var navigator: CreatureNavigator
# Callable(token: CreatureToken) -> Array[CreatureToken]: hostile creatures it can detect.
var detect_enemies: Callable


class Decision:
	var action := Action.IDLE
	var target: CreatureToken
	# Set when the creature should start a new route to this cell (flee or wander).
	var destination := NavigationGrid.NO_CELL


func decide(token: CreatureToken, time_step: float) -> Decision:
	var decision := Decision.new()
	token.behaviour_timer -= time_step
	var enemies: Array[CreatureToken] = detect_enemies.call(token)
	if enemies.is_empty():
		decide_idle(token, decision)
		return decision

	var attack := token.definition.attack
	var nearest := nearest_of(token, enemies)
	var health_fraction := token.current_health / token.stats.max_health
	var must_flee := (
		attack == null
		or (token.stats.self_preservation > 0.0 and health_fraction < token.stats.self_preservation)
	)
	if must_flee:
		decide_flee(token, nearest, decision)
		return decision

	var target := choose_target(token, enemies)
	if target == null:
		if token.global_position.distance_to(nearest.global_position) < FLEE_TRIGGER_DISTANCE:
			decide_flee(token, nearest, decision)
		else:
			decide_idle(token, decision)
		return decision

	decision.target = target
	decision.action = Action.ATTACK if is_within_attack_range(token, target) else Action.CHASE
	return decision


func choose_target(token: CreatureToken, enemies: Array[CreatureToken]) -> CreatureToken:
	var willing: Array[CreatureToken] = []
	for enemy in enemies:
		if willing_to_fight(token, enemy):
			willing.append(enemy)
	if willing.is_empty():
		return null
	# Something already in reach is dealt with first, even if a preferred target is near.
	var in_reach: Array[CreatureToken] = []
	for enemy in willing:
		if is_within_attack_range(token, enemy):
			in_reach.append(enemy)
	if not in_reach.is_empty():
		return nearest_of(token, in_reach)
	var preferred: Array[CreatureToken] = []
	for enemy in willing:
		if token.definition.preferred_target_ids.has(enemy.definition.id):
			preferred.append(enemy)
	return nearest_of(token, preferred if not preferred.is_empty() else willing)


# Weaker or equal enemies are always fair game. An enemy `threat` times stronger needs
# aggression of at least 1 - 1/threat (twice as strong: 0.5).
static func willing_to_fight(token: CreatureToken, enemy: CreatureToken) -> bool:
	var threat := power_of(enemy) / maxf(power_of(token), 0.001)
	if threat <= 1.0:
		return token.stats.aggression > 0.0
	return token.stats.aggression >= 1.0 - 1.0 / threat


static func power_of(token: CreatureToken) -> float:
	return token.current_health * maxf(token.stats.attack_damage, 1.0)


static func is_within_attack_range(attacker: CreatureToken, target: CreatureToken) -> bool:
	var attack := attacker.definition.attack
	if attack == null:
		return false
	var reach := attack.range_pixels + attacker.physical_radius_pixels + target.physical_radius_pixels
	return attacker.global_position.distance_squared_to(target.global_position) <= reach * reach


static func nearest_of(token: CreatureToken, candidates: Array[CreatureToken]) -> CreatureToken:
	var nearest: CreatureToken
	var nearest_distance := INF
	for candidate in candidates:
		var distance := token.global_position.distance_squared_to(candidate.global_position)
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = candidate
	return nearest


func decide_flee(token: CreatureToken, threat: CreatureToken, decision: Decision) -> void:
	decision.action = Action.FLEE
	decision.target = threat
	var has_route := not token.waypoints.is_empty() or navigator.has_route_request(token)
	if token.behaviour_action == Action.FLEE and has_route and token.behaviour_timer > 0.0:
		return
	var cell := pick_flee_cell(token, threat)
	if cell == NavigationGrid.NO_CELL:
		# Cornered: fight back if something is in reach, otherwise stand still.
		if is_within_attack_range(token, threat):
			decision.action = Action.ATTACK
		else:
			decision.action = Action.IDLE
		return
	decision.destination = cell
	token.behaviour_timer = FLEE_RECHECK_SECONDS


func pick_flee_cell(token: CreatureToken, threat: CreatureToken) -> Vector2i:
	var best_cell := NavigationGrid.NO_CELL
	var best_score := -INF
	var current_distance := float((token.cell - threat.cell).length())
	for ring in FLEE_CELL_RINGS:
		for step in FLEE_DIRECTIONS:
			var direction := Vector2.RIGHT.rotated(TAU * step / FLEE_DIRECTIONS)
			var cell := token.cell + Vector2i((direction * ring).round())
			if not grid.inside_map(cell) or not grid.is_walkable(cell):
				continue
			var distance_from_threat := float((cell - threat.cell).length())
			if distance_from_threat <= current_distance:
				continue
			if not grid.may_be_reachable(token.cell, cell, token.physical_radius_pixels):
				continue
			var score := distance_from_threat - 0.25 * ring
			if score > best_score:
				best_score = score
				best_cell = cell
	return best_cell


func decide_idle(token: CreatureToken, decision: Decision) -> void:
	decision.action = Action.IDLE
	if token.stats.idle_behaviour != &"wander":
		return
	var has_route := not token.waypoints.is_empty() or navigator.has_route_request(token)
	if has_route or token.behaviour_timer > 0.0:
		return
	token.behaviour_timer = randf_range(WANDER_PAUSE_RANGE.x, WANDER_PAUSE_RANGE.y)
	var radius := token.stats.wander_radius_cells
	var cell := token.cell + Vector2i(randi_range(-radius, radius), randi_range(-radius, radius))
	if (
		cell != token.cell
		and grid.inside_map(cell)
		and grid.is_walkable(cell)
		and grid.may_be_reachable(token.cell, cell, token.physical_radius_pixels)
	):
		decision.destination = cell
