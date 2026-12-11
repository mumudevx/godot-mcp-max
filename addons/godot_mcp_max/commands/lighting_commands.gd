@tool
extends RefCounted
## Lighting and environment helpers: setup_lighting, setup_environment.
##
## setup_lighting keeps the lights it makes under one Node3D named Lighting
## and finds them there again by name, so a second call updates them instead
## of adding more; lights elsewhere in the scene are never touched and are
## listed. setup_environment works on the scene's one WorldEnvironment
## (created when missing). Presets (core/visual_presets.gd) are data in the
## same input format as the overrides. Each call is one undo step.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const RendererInfo := preload("res://addons/godot_mcp_max/core/renderer_info.gd")
const VisualPresets := preload("res://addons/godot_mcp_max/core/visual_presets.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")

const LIGHTING_NODE: String = "Lighting"
const SUN_NAME: String = "Sun"
const LIGHT_TYPES: Dictionary[String, String] = {
	"omni": "OmniLight3D", "spot": "SpotLight3D", "directional": "DirectionalLight3D",
}
## Light input keys and the property each sets; other keys are property names.
const LIGHT_KEYS: Dictionary[String, String] = {
	"color": "light_color", "energy": "light_energy", "shadows": "shadow_enabled",
	"indirect_energy": "light_indirect_energy", "specular": "light_specular", "size": "light_size",
}
## Keys a light input handles itself.
const LIGHT_PLACEMENT: PackedStringArray = ["type", "name", "position", "rotation_degrees", "direction", "look_at", "range", "angle"]
const MAX_LIGHTS: int = 32
## Environment groups and the prefix of their properties.
const GROUP_PREFIX: Dictionary[String, String] = {
	"ambient": "ambient_light_", "tonemap": "tonemap_", "glow": "glow_", "fog": "fog_",
	"volumetric_fog": "volumetric_fog_", "ssao": "ssao_", "ssil": "ssil_", "ssr": "ssr_",
	"sdfgi": "sdfgi_", "adjustments": "adjustment_",
}
## Group keys whose property is not prefix + key.
const GROUP_ALIASES: Dictionary[String, String] = {
	"fog.color": "fog_light_color", "fog.energy": "fog_light_energy",
}
## Groups with an <prefix>enabled switch.
const SWITCHED_GROUPS: PackedStringArray = ["glow", "fog", "volumetric_fog", "ssao", "ssil", "ssr", "sdfgi", "adjustments"]
const SKY_TYPES: Dictionary[String, String] = {
	"procedural": "ProceduralSkyMaterial", "physical": "PhysicalSkyMaterial", "panorama": "PanoramaSkyMaterial", "color": "",
}

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("setup_lighting", setup_lighting)
	router.register("setup_environment", setup_environment)


static func _merge(base_value: Variant, over: Dictionary) -> Dictionary:
	var base: Dictionary = base_value if base_value is Dictionary else {}
	var out: Dictionary = base.duplicate(true)
	for key: Variant in over:
		out[key] = over[key]
	return out


# --- setup_lighting --------------------------------------------------------------


## Returns {"parent", "lights": [{"path", "type", "status"}], "removed",
## "other_lights", "renderer", "warnings", "changes"} plus the edit fields.
func setup_lighting(params: Dictionary) -> Variant:
	var preset: Variant = Params.optional_enum(params, "preset", "", PackedStringArray(VisualPresets.LIGHTING.keys()))
	if preset is Errors.McpError:
		return preset
	var replace: Variant = Params.optional_bool(params, "replace", true)
	if replace is Errors.McpError:
		return replace
	var sun_param: Variant = params.get("sun")
	if sun_param != null and not sun_param is Dictionary:
		return Errors.invalid_params("sun must be an object such as {\"rotation_degrees\": [-45, 30, 0], \"energy\": 1.2}.")
	var lights_param: Variant = params.get("lights")
	if lights_param != null and not lights_param is Array:
		return Errors.invalid_params("lights must be an array of light objects such as {\"type\": \"omni\", \"position\": [0, 2, 0]}.")
	if str(preset).is_empty() and sun_param == null and lights_param == null:
		return Errors.invalid_params(
			"Pass a preset (%s), sun or lights." % ", ".join(PackedStringArray(VisualPresets.LIGHTING.keys())),
			"For example {\"preset\": \"sunny_day\"}.",
			{"presets": VisualPresets.LIGHTING.keys()}
		)
	var wanted: Variant = _wanted_lights(str(preset), sun_param, lights_param)
	if wanted is Errors.McpError:
		return wanted
	var lights: Array = wanted
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var batch: VisualBatch = VisualBatch.new(root)
	var holder: Node = parent.get_node_or_null(NodePath(LIGHTING_NODE))
	var holder_live: bool = true
	if holder != null and not holder is Node3D:
		return Errors.invalid_params(
			"%s already has a child %s that is a %s, not a Node3D." % [SceneAccess.node_path(root, parent), LIGHTING_NODE, holder.get_class()],
			"Rename that node, or pass another parent."
		)
	if holder == null:
		holder = Node3D.new()
		holder.name = LIGHTING_NODE
		holder_live = false
		batch.add_node(parent, holder)
	var report: Array = []
	var kept: Array[Node] = []
	for light: Dictionary in lights:
		var type_name: String = light["type"]
		var cls: String = LIGHT_TYPES[type_name]
		var name: String = light["name"]
		var existing: Node = holder.get_node_or_null(NodePath(name)) if holder_live else null
		var node: Light3D = null
		var status: String = "created"
		if replace == true and existing != null and existing.get_class() == cls:
			node = existing
			status = "updated"
			kept.append(existing)
		else:
			if replace == true and existing != null:
				batch.remove_node(existing)
				kept.append(existing)
			node = ClassDB.instantiate(cls)
			node.name = name if replace == true or existing == null else VisualBatch.unique_name(holder, name)
			if holder_live:
				batch.add_node(holder, node)
			else:
				holder.add_child(node)
		var err: Errors.McpError = _plan_light(batch, node, status == "updated", light)
		if err != null:
			batch.discard()
			_free_unadded(holder, holder_live)
			return err
		report.append({"node": node, "type": type_name, "status": status})
	var removed: Array = []
	if replace == true and holder_live:
		for child: Node in holder.get_children():
			if child is Light3D and not kept.has(child) and child.owner == root:
				batch.remove_node(child)
				removed.append(SceneAccess.node_path(root, child))
	var action: String = "Set up lighting%s" % (" (%s)" % preset if not str(preset).is_empty() else "")
	var fields: Variant = batch.commit(action)
	if fields is Errors.McpError:
		return fields
	var out_lights: Array = []
	for entry: Dictionary in report:
		var node: Node = entry["node"]
		var status: String = entry["status"]
		var changed: bool = status == "created" or _light_changed(batch, node)
		out_lights.append({"path": SceneAccess.node_path(root, node), "type": entry["type"], "status": status, "changed": changed})
	var others: Array = []
	var other_suns: int = 0
	for light: Node in root.find_children("*", "Light3D", true, false):
		if light.get_parent() == holder or not (light.owner == root):
			continue
		others.append({"path": SceneAccess.node_path(root, light), "type": light.get_class()})
		if light is DirectionalLight3D and (light as DirectionalLight3D).visible:
			other_suns += 1
	var warnings: Array = []
	var has_sun: bool = false
	var local_lights: int = 0
	for light: Dictionary in lights:
		if light["type"] == "directional":
			has_sun = true
		else:
			local_lights += 1
	if has_sun and other_suns > 0:
		warnings.append("The scene has %d other DirectionalLight3D (listed in other_lights); with the sun made here the scene is lit by more than one sun." % other_suns)
	if not has_sun and other_suns == 0:
		warnings.append("The scene has no DirectionalLight3D: the editor's 3D view adds its preview sun (and preview environment, without a WorldEnvironment), which the running game does not have.")
	if RendererInfo.method() == "gl_compatibility" and local_lights > RendererInfo.COMPATIBILITY_LIGHTS_PER_MESH:
		warnings.append("The Compatibility renderer draws at most %d omni and spot lights per mesh by default; %d were set up." % [RendererInfo.COMPATIBILITY_LIGHTS_PER_MESH, local_lights])
	var result: Dictionary = {
		"parent": SceneAccess.node_path(root, holder),
		"lights": out_lights,
		"removed": removed,
		"other_lights": others,
		"renderer": RendererInfo.describe(),
		"warnings": warnings,
		"changes": batch.changes(),
	}
	return VisualSceneCommands.finish(result, fields, info["flags"])


static func _free_unadded(holder: Node, holder_live: bool) -> void:
	if not holder_live and is_instance_valid(holder) and not holder.is_inside_tree():
		holder.free()


static func _light_changed(batch: VisualBatch, node: Node) -> bool:
	for plan: Dictionary in batch.plans:
		if plan["object"] == node and not plan["unchanged"]:
			return true
	return false


## The lights a call wants: the preset's merged with the overrides, each a
## light input with "type" and "name". Returns the list or an error.
static func _wanted_lights(preset: String, sun_param: Variant, lights_param: Variant) -> Variant:
	var sun: Variant = null
	var lights: Array = []
	if not preset.is_empty():
		var data: Dictionary = VisualPresets.LIGHTING[preset]
		if data["sun"] != null:
			var preset_sun: Dictionary = data["sun"]
			sun = preset_sun.duplicate(true)
		var preset_lights: Array = data["lights"]
		lights = preset_lights.duplicate(true)
	if sun_param is Dictionary:
		var over: Dictionary = sun_param
		for key: String in ["type", "name"]:
			if over.has(key):
				return Errors.invalid_params("sun.%s cannot be set: the sun is a DirectionalLight3D named %s." % [key, SUN_NAME])
		sun = _merge(sun, over)
	var out: Array = []
	if sun is Dictionary:
		var sun_input: Dictionary = sun
		sun_input["type"] = "directional"
		sun_input["name"] = SUN_NAME
		out.append(sun_input)
	if lights_param is Array:
		var given: Array = lights_param
		if given.size() > MAX_LIGHTS:
			return Errors.invalid_params("lights may hold at most %d lights." % MAX_LIGHTS)
		var given_names: Dictionary = {}
		for i: int in given.size():
			if not given[i] is Dictionary:
				return Errors.invalid_params("lights[%d] must be an object." % i)
			var light: Dictionary = given[i]
			var name: String = str(light.get("name", ""))
			if not name.is_empty():
				if given_names.has(name):
					return Errors.invalid_params("Two lights are named %s; light names must be unique." % name)
				given_names[name] = true
			var merged: bool = false
			if not name.is_empty():
				for j: int in lights.size():
					var preset_light: Dictionary = lights[j]
					if preset_light["name"] == name:
						lights[j] = _merge(preset_light, light)
						merged = true
						break
			if not merged:
				lights.append(light.duplicate(true))
	var names: Dictionary = {SUN_NAME: true} if sun is Dictionary else {}
	for i: int in lights.size():
		var light: Dictionary = lights[i]
		var type_name: String = str(light.get("type", ""))
		if not LIGHT_TYPES.has(type_name):
			return Errors.invalid_params("lights[%d].type must be one of: %s." % [i, ", ".join(LIGHT_TYPES.keys())], "", {"allowed": LIGHT_TYPES.keys()})
		var name: String = str(light.get("name", ""))
		if name.is_empty():
			var base: String = type_name.capitalize() + "Light"
			name = base
			var n: int = 2
			while names.has(name):
				name = "%s%d" % [base, n]
				n += 1
		var bad: Errors.McpError = NodeRules.check_node_name(name, "lights[%d].name" % i)
		if bad != null:
			return bad
		if names.has(name):
			return Errors.invalid_params("Two lights are named %s; light names must be unique (the sun is %s)." % [name, SUN_NAME])
		names[name] = true
		light["name"] = name
		out.append(light)
	return out


## Plans the properties of one light from its input.
static func _plan_light(batch: VisualBatch, node: Light3D, live: bool, light: Dictionary) -> Errors.McpError:
	var name: String = light["name"]
	var type_name: String = light["type"]
	var orient_keys: int = 0
	for key: String in ["rotation_degrees", "direction", "look_at"]:
		if light.has(key):
			orient_keys += 1
	if orient_keys > 1:
		return Errors.invalid_params("%s: pass only one of rotation_degrees, direction and look_at." % name)
	var values: Array = []
	if light.has("position"):
		values.append(["position", light["position"], "position"])
	if light.has("rotation_degrees"):
		var rotation: Variant = VisualSceneCommands.rotation_from_degrees(light["rotation_degrees"], "%s.rotation_degrees" % name)
		if rotation is Errors.McpError:
			return rotation
		values.append(["rotation", rotation, "rotation_degrees"])
	elif light.has("direction"):
		var direction: Variant = VisualSceneCommands.parse_vector3(light["direction"], "%s.direction" % name)
		if direction is Errors.McpError:
			return direction
		var vector: Vector3 = direction
		if vector.length() < 1e-6:
			return Errors.invalid_params("%s.direction must not be zero." % name)
		values.append(["rotation", VisualSceneCommands.look_rotation(vector), "direction"])
	elif light.has("look_at"):
		var point: Variant = VisualSceneCommands.parse_vector3(light["look_at"], "%s.look_at" % name)
		if point is Errors.McpError:
			return point
		var eye: Vector3 = node.position
		if light.has("position"):
			var parsed: Variant = VisualSceneCommands.parse_vector3(light["position"], "%s.position" % name)
			if parsed is Errors.McpError:
				return parsed
			eye = parsed
		var target: Vector3 = point
		if (target - eye).length() < 1e-6:
			return Errors.invalid_params("%s.look_at is where the light is." % name)
		values.append(["rotation", VisualSceneCommands.look_rotation(target - eye), "look_at"])
	if light.has("range"):
		if type_name == "directional":
			return Errors.invalid_params("%s: a directional light has no range." % name)
		values.append(["omni_range" if type_name == "omni" else "spot_range", light["range"], "range"])
	if light.has("angle"):
		if type_name != "spot":
			return Errors.invalid_params("%s: only spot lights have an angle." % name)
		values.append(["spot_angle", light["angle"], "angle"])
	for key: Variant in light:
		var key_text: String = str(key)
		if LIGHT_PLACEMENT.has(key_text):
			continue
		values.append([LIGHT_KEYS.get(key_text, key_text), light[key], key_text])
	for item: Array in values:
		var property: String = item[0]
		var err: Errors.McpError = batch.set_value(node, live, property, item[1], "%s.%s" % [name, property], "%s.%s" % [name, item[2]])
		if err != null:
			return err
	return null


# --- setup_environment -----------------------------------------------------------


## Returns {"path", "created", "environment": {"class", "path"?}, "changes",
## "renderer", "warnings"} plus the edit fields.
func setup_environment(params: Dictionary) -> Variant:
	var preset: Variant = Params.optional_enum(params, "preset", "", PackedStringArray(VisualPresets.ENVIRONMENT.keys()))
	if preset is Errors.McpError:
		return preset
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var save_as_param: Variant = Params.optional_string(params, "save_as", "")
	if save_as_param is Errors.McpError:
		return save_as_param
	var groups: Dictionary = {}
	if not str(preset).is_empty():
		groups = VisualPresets.ENVIRONMENT_GROUPS_OFF.duplicate(true)
		var preset_groups: Dictionary = VisualPresets.ENVIRONMENT[preset]
		for key: Variant in preset_groups:
			var preset_group: Dictionary = preset_groups[key]
			groups[key] = preset_group.duplicate(true)
	for key: String in ["sky"] + GROUP_PREFIX.keys():
		var given: Variant = params.get(key)
		if given == null:
			continue
		if not given is Dictionary:
			return Errors.invalid_params("%s must be an object." % key)
		var given_group: Dictionary = given
		if key == "sky" and groups.has("sky") and given_group.has("type") and given_group["type"] != _sky_type(groups["sky"]):
			groups["sky"] = given_group.duplicate(true)
		elif groups.has(key):
			groups[key] = _merge(groups[key], given_group)
		else:
			groups[key] = given_group.duplicate(true)
		# Values for a group switch it on, also over a preset that turns it off.
		if SWITCHED_GROUPS.has(key) and not given_group.is_empty() and not given_group.has("enabled"):
			var merged: Dictionary = groups[key]
			merged["enabled"] = true
	if groups.is_empty():
		return Errors.invalid_params(
			"Pass a preset (%s) or at least one group: sky, %s." % [", ".join(PackedStringArray(VisualPresets.ENVIRONMENT.keys())), ", ".join(GROUP_PREFIX.keys())],
			"For example {\"preset\": \"clear_day\", \"fog\": {\"density\": 0.02}}.",
			{"presets": VisualPresets.ENVIRONMENT.keys()}
		)
	var save_as: String = ""
	if not str(save_as_param).is_empty():
		var writable: Variant = Paths.check_writable(str(save_as_param))
		if writable is Errors.McpError:
			return writable
		save_as = writable
		if save_as.get_extension().is_empty():
			save_as += ".tres"
		if not ["tres", "res"].has(save_as.get_extension().to_lower()):
			return Errors.invalid_params("save_as must name a .tres or .res file.")
		if Paths.file_exists(save_as):
			return Errors.already_exists("%s already exists." % save_as, "Pick another save_as path, or change that file with edit_resource.", {"path": save_as})
	var values: Variant = _environment_values(groups)
	if values is Errors.McpError:
		return values
	var value_list: Array = values
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var all: Array[Node] = []
	for found: Node in [root] + root.find_children("*", "WorldEnvironment", true, false):
		if found is WorldEnvironment and (found == root or found.owner == root) and not all.has(found):
			all.append(found)
	var warnings: Array = []
	var holder: WorldEnvironment = null
	var created: bool = false
	var batch: VisualBatch = VisualBatch.new(root)
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		if not resolved is WorldEnvironment:
			var other: Node = resolved
			return Errors.invalid_params("%s is a %s, not a WorldEnvironment." % [SceneAccess.node_path(root, other), other.get_class()])
		holder = resolved
		if all.size() > 1:
			warnings.append("The scene has %d WorldEnvironment nodes (%s); only one is used at a time." % [all.size(), ", ".join(PackedStringArray(_paths(root, all)))])
	elif all.size() > 1:
		return Errors.invalid_params(
			"The scene has %d WorldEnvironment nodes: %s. Only one is used at a time." % [all.size(), ", ".join(PackedStringArray(_paths(root, all)))],
			"Pass path to pick one (and delete the others with delete_node).",
			{"world_environments": _paths(root, all)}
		)
	elif all.size() == 1:
		holder = all[0] as WorldEnvironment
	else:
		holder = WorldEnvironment.new()
		holder.name = VisualBatch.unique_name(root, "WorldEnvironment")
		created = true
		batch.add_node(root, holder)
	var environment: Environment = holder.environment
	var env_file: String = ResourceFiles.own_file(environment, root) if environment != null else ""
	if environment != null and not env_file.is_empty() and save_as.is_empty():
		batch.discard()
		return Errors.invalid_params(
			"The environment of %s is saved in its own file (%s); changing it here would change every scene that uses the file." % [SceneAccess.node_path(root, holder) if not created else str(holder.name), env_file],
			"Change the file with edit_resource, or pass save_as to give the scene its own copy saved to a new file.",
			{"resource": env_file}
		)
	var live: bool = environment != null and env_file.is_empty() and not created and save_as.is_empty()
	var err: Errors.McpError = null
	if live:
		err = _plan_environment(batch, holder, environment, true, value_list)
	else:
		var working: Environment = environment.duplicate(true) as Environment if environment != null else Environment.new()
		err = _plan_environment(batch, holder, working, false, value_list)
		if err == null:
			var final_env: Resource = working
			if not save_as.is_empty():
				var saved: Variant = await VisualSceneCommands._save_new(working, save_as)
				if saved is Errors.McpError:
					batch.discard()
					return saved
				final_env = saved
			if created:
				holder.environment = final_env as Environment
			else:
				VisualSceneCommands._assign_object(batch, holder, "environment", final_env, "environment")
	if err != null:
		batch.discard()
		return err
	var label: String = str(preset) if not str(preset).is_empty() else "custom"
	var fields: Variant = batch.commit("Set up environment (%s)" % label)
	if fields is Errors.McpError:
		return fields
	var requested: Array = []
	var final_environment: Environment = holder.environment
	for group: String in SWITCHED_GROUPS:
		if groups.has(group) and final_environment != null and final_environment.get("%senabled" % GROUP_PREFIX[group]) == true:
			requested.append(group)
	warnings.append_array(RendererInfo.ignored_groups(requested))
	var result: Dictionary = {
		"path": SceneAccess.node_path(root, holder),
		"created": created,
		"environment": VisualSceneCommands.summary_or_null(final_environment),
		"changes": batch.changes(),
		"renderer": RendererInfo.describe(),
		"warnings": warnings,
	}
	if not str(preset).is_empty():
		result["preset"] = preset
	return VisualSceneCommands.finish(result, fields, info["flags"])


static func _sky_type(value: Variant) -> String:
	var sky: Dictionary = value
	return str(sky.get("type", ""))


static func _paths(root: Node, nodes: Array[Node]) -> Array:
	var out: Array = []
	for node: Node in nodes:
		out.append(SceneAccess.node_path(root, node))
	return out


## Turns grouped input into [[property, raw value, label]] in a fixed order
## (switches first), or an error. The sky group becomes ["$sky", input].
static func _environment_values(groups: Dictionary) -> Variant:
	var out: Array = []
	if groups.has("sky"):
		var sky: Dictionary = groups["sky"]
		var sky_type: String = str(sky.get("type", "procedural"))
		if not SKY_TYPES.has(sky_type):
			return Errors.invalid_params("sky.type must be one of: %s." % ", ".join(SKY_TYPES.keys()), "", {"allowed": SKY_TYPES.keys()})
		out.append(["$sky", sky, "sky"])
	for group: String in GROUP_PREFIX:
		if not groups.has(group):
			continue
		var values: Dictionary = groups[group]
		var prefix: String = GROUP_PREFIX[group]
		if SWITCHED_GROUPS.has(group):
			var enabled: Variant = values.get("enabled")
			if enabled == null and not values.is_empty():
				enabled = true
			if enabled != null:
				out.append([prefix + "enabled", enabled, "%s.enabled" % group])
		for key: Variant in values:
			var name: String = str(key)
			if name == "enabled" and SWITCHED_GROUPS.has(group):
				continue
			var property: String = GROUP_ALIASES.get("%s.%s" % [group, name], prefix + name)
			if group == "ambient" and name == "source":
				property = "ambient_light_source"
			out.append([property, values[key], "%s.%s" % [group, name]])
	return out


static func _plan_environment(batch: VisualBatch, holder: WorldEnvironment, environment: Environment, live: bool, values: Array) -> Errors.McpError:
	for item: Array in values:
		var property: String = item[0]
		var err: Errors.McpError = null
		if property == "$sky":
			var sky_input: Dictionary = item[1]
			err = _plan_sky(batch, holder, environment, live, sky_input)
		elif live:
			err = batch.set_live(holder, "environment:%s" % property, item[1], property, str(item[2]))
		else:
			err = batch.set_new(environment, property, item[1], property, str(item[2]))
		if err != null:
			return err
	return null


static func _plan_sky(batch: VisualBatch, holder: WorldEnvironment, environment: Environment, live: bool, sky_input: Dictionary) -> Errors.McpError:
	var sky_type: String = str(sky_input.get("type", "procedural"))
	var props: Dictionary = sky_input.duplicate()
	props.erase("type")
	var set_env: Callable = func(property: String, raw: Variant, label: String) -> Errors.McpError:
		if live:
			return batch.set_live(holder, "environment:%s" % property, raw, property, label)
		return batch.set_new(environment, property, raw, property, label)
	if sky_type == "color":
		for key: Variant in props:
			if str(key) != "color" and str(key) != "energy":
				return Errors.invalid_params("sky with type color takes color and energy; got %s." % key)
		var err: Errors.McpError = set_env.call("background_mode", "custom_color", "sky.type")
		if err == null and props.has("color"):
			err = set_env.call("background_color", props["color"], "sky.color")
		if err == null and props.has("energy"):
			err = set_env.call("background_energy_multiplier", props["energy"], "sky.energy")
		return err
	var material_class: String = SKY_TYPES[sky_type]
	var mode_err: Errors.McpError = set_env.call("background_mode", "sky", "sky.type")
	if mode_err != null:
		return mode_err
	var energy: Variant = props.get("energy")
	props.erase("energy")
	if energy != null:
		var energy_err: Errors.McpError = set_env.call("background_energy_multiplier", energy, "sky.energy")
		if energy_err != null:
			return energy_err
	var sky: Sky = environment.sky
	var material: Material = sky.sky_material if sky != null else null
	var reuse: bool = sky != null and material != null and material.get_class() == material_class \
		and ResourceFiles.own_file(sky, batch.root).is_empty() and ResourceFiles.own_file(material, batch.root).is_empty()
	if reuse:
		for key: Variant in props:
			var property: String = str(key)
			var err: Errors.McpError = null
			if live:
				err = batch.set_live(holder, "environment:sky:sky_material:%s" % property, props[key], "sky:sky_material:%s" % property, "sky.%s" % property)
			else:
				err = batch.set_new(material, property, props[key], "sky:sky_material:%s" % property, "sky.%s" % property)
			if err != null:
				return err
		return null
	var new_sky: Dictionary = {"$new": "Sky", "properties": {"sky_material": {"$new": material_class, "properties": props}}}
	return set_env.call("sky", new_sky, "sky")
