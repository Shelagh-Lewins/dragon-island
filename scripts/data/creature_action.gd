# Ids of the reusable actions a creature can perform. Any creature type can be given
# any of them, and per-terrain rules (CreatureStats.actions_allowed_in_water) refer to them.
class_name CreatureAction
extends RefCounted

const DIG := &"dig"
const MELEE := &"melee"
const RANGED := &"ranged"
const CAST_SPELL := &"cast_spell"

const ALL: Array[StringName] = [DIG, MELEE, RANGED, CAST_SPELL]
