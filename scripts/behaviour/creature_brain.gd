class_name CreatureBrain
extends RefCounted

# Chooses what a creature does next from its stats and what it can see. It decides
# only; main.gd carries the decision out (attacks, routes, effects).
#
# Rules, in priority order:
# 1. A creature with no attack, below its self-preservation health, or too tired (below its
#    rest energy threshold) flees visible enemies.
# 2. Otherwise it picks a target among enemies it is willing to fight: one in reach first,
#    then its definition's preferred targets, then the nearest.
# 3. Willingness compares power (health x damage) with the enemy's: stronger enemies need
#    more aggression (see willing_to_fight).
# 4. With no enemy in sight, a creature that needs rest (low energy or health) goes to a
#    lair and sleeps until restored, unless it is about to starve; otherwise a creature whose
#    hunger has reached its threshold goes to the nearest food it eats; otherwise it idles.
# 5. An enemy it will not fight makes it flee when close; after losing a target, it
#    briefly follows the last-seen position before idling.

enum Action { IDLE, ATTACK, CHASE, FLEE, EAT, REST }

const FLEE_TRIGGER_DISTANCE := 3.0 * NavigationGrid.TILE_WIDTH
const STARVING_HUNGER := 0.9
const FLEE_RECHECK_SECONDS := 1.0
const LAST_SEEN_TARGET_SECONDS := 3.0
const FLEE_CELL_RINGS: Array[int] = [3, 5, 7]
const FLEE_DIRECTIONS := 16

var grid: NavigationGrid
var navigator: CreatureNavigator
# Callable(token: CreatureToken) -> Array[CreatureToken]: hostile creatures it can detect.
var detect_enemies: Callable
# Callable(token: CreatureToken) -> FoodObject: the nearest reachable food it eats, or null.
var find_food: Callable


class Decision:
	var action := Action.IDLE
	var target: CreatureToken
	# Set when the creature should start a route (flee, wander, or last-seen pursuit).
	var destination := NavigationGrid.NO_CELL
	var stop_movement := false
	var food: FoodObject


func decide(token: CreatureToken, time_step: float) -> Decision:
	var decision := Decision.new()
	token.behaviour_timer -= time_step
	var enemies: Array[CreatureToken] = detect_enemies.call(token)
	if enemies.is_empty():
		if continue_to_last_seen_target(token, time_step, decision):
			reset_idle_behavior(token)
			return decision
		if decide_rest(token, decision):
			reset_idle_behavior(token)
			return decision
		if decide_food(token, decision, time_step):
			reset_idle_behavior(token)
			return decision
		decide_idle(token, decision, time_step)
		return decision

	var attack := token.definition.attack
	var nearest := nearest_of(token, enemies)
	var health_fraction := token.current_health / token.stats.max_health
	# A creature that needs sleep too badly to fight also runs, like one that is badly hurt.
	var exhausted := token.stats.lair_type != &"" and token.needs_energy_rest()
	var must_flee := (
		attack == null
		or exhausted
		or (token.stats.self_preservation > 0.0 and health_fraction < token.stats.self_preservation)
	)
	if must_flee:
		reset_idle_behavior(token)
		clear_target_memory(token)
		decide_flee(token, nearest, decision)
		return decision

	var target := choose_target(token, enemies)
	if target == null:
		clear_target_memory(token)
		if token.global_position.distance_to(nearest.global_position) < FLEE_TRIGGER_DISTANCE:
			reset_idle_behavior(token)
			decide_flee(token, nearest, decision)
		else:
			decide_idle(token, decision, time_step)
		return decision

	reset_idle_behavior(token)
	decision.target = target
	token.target_memory_remaining = LAST_SEEN_TARGET_SECONDS
	decision.action = Action.ATTACK if is_within_attack_range(token, target) else Action.CHASE
	return decision


func decide_rest(token: CreatureToken, decision: Decision) -> bool:
	if (
		token.stats.lair_type == &""
		or token.hunger >= STARVING_HUNGER
		or token.lair_retry_remaining > 0.0
	):
		return false
	if token.rest_active:
		if token.is_fully_rested():
			return false
	elif not (token.needs_energy_rest() or token.needs_health_rest()):
		return false
	decision.action = Action.REST
	return true


func decide_food(token: CreatureToken, decision: Decision, time_step: float) -> bool:
	token.food_retry_remaining = maxf(0.0, token.food_retry_remaining - time_step)
	if (
		token.stats.diet.is_empty()
		or token.hunger < token.stats.hunger_seek_threshold
		or token.food_retry_remaining > 0.0
		or not find_food.is_valid()
	):
		return false
	var food := find_food.call(token) as FoodObject
	if food == null:
		return false
	decision.action = Action.EAT
	decision.food = food
	return true


func continue_to_last_seen_target(
	token: CreatureToken, time_step: float, decision: Decision
) -> bool:
	if (
		token.behaviour_action not in [Action.CHASE, Action.ATTACK]
		or token.target_memory_remaining <= 0.0
	):
		clear_target_memory(token)
		return false
	var target := instance_from_id(token.combat_target_id) as CreatureToken
	if target == null or not is_instance_valid(target) or target.is_dead:
		clear_target_memory(token)
		return false
	token.target_memory_remaining = maxf(0.0, token.target_memory_remaining - time_step)
	if (
		token.target_memory_remaining <= 0.0
		or token.combat_target_cell == NavigationGrid.NO_CELL
		or token.cell == token.combat_target_cell
	):
		clear_target_memory(token)
		return false
	decision.action = Action.CHASE
	decision.destination = token.combat_target_cell
	return true


func clear_target_memory(token: CreatureToken) -> void:
	token.combat_target_id = 0
	token.combat_target_cell = NavigationGrid.NO_CELL
	token.last_known_route_cell = NavigationGrid.NO_CELL
	token.target_memory_remaining = 0.0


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
		decision.stop_movement = true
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
			if not grid.grid_for(token.stats.can_traverse_water).may_be_reachable(token.cell, cell, token.physical_radius_pixels):
				continue
			var score := distance_from_threat - 0.25 * ring
			if score > best_score:
				best_score = score
				best_cell = cell
	return best_cell


func decide_idle(token: CreatureToken, decision: Decision, time_step: float) -> void:
	decision.action = Action.IDLE
	if token.stats.idle_behaviour != &"wander":
		decision.stop_movement = token.idle_wandering
		reset_idle_behavior(token)
		return
	if not token.idle_behavior_initialized:
		token.idle_behavior_initialized = true
		token.idle_wandering = false
		token.idle_state_remaining = _random_idle_time(token, false)
		return
	token.idle_state_remaining = maxf(0.0, token.idle_state_remaining - time_step)
	var has_route := not token.waypoints.is_empty() or navigator.has_route_request(token)
	if token.idle_wandering:
		if token.idle_state_remaining <= 0.0:
			token.idle_wandering = false
			token.idle_state_remaining = _random_idle_time(token, false)
			decision.stop_movement = true
			return
		if has_route:
			return
	else:
		if token.idle_state_remaining > 0.0:
			return
		token.idle_wandering = true
		token.idle_state_remaining = _random_idle_time(token, true)
	if has_route:
		return
	decision.destination = _pick_wander_destination(token)


func reset_idle_behavior(token: CreatureToken) -> void:
	token.idle_behavior_initialized = false
	token.idle_state_remaining = 0.0
	token.idle_wandering = false


func _random_idle_time(token: CreatureToken, wandering: bool) -> float:
	var minimum := (
		token.stats.wander_time_min_seconds
		if wandering
		else token.stats.idle_time_min_seconds
	)
	var maximum := (
		token.stats.wander_time_max_seconds
		if wandering
		else token.stats.idle_time_max_seconds
	)
	return randf_range(minf(minimum, maximum), maxf(minimum, maximum))


func _pick_wander_destination(token: CreatureToken) -> Vector2i:
	var radius := token.stats.wander_radius_cells
	for attempt in 8:
		var cell := token.cell + Vector2i(
			randi_range(-radius, radius), randi_range(-radius, radius)
		)
		if (
			cell != token.cell
			and grid.inside_map(cell)
			and grid.is_walkable(cell)
			and grid.grid_for(token.stats.can_traverse_water).may_be_reachable(token.cell, cell, token.physical_radius_pixels)
		):
			return cell
	return NavigationGrid.NO_CELL
