@tool
extends RefCounted
## Light rigs of setup_light_rig and the look presets of apply_look_preset.
##
## A rig light is placed around the target's bounds: yaw and pitch (degrees)
## give the direction from the target's centre to the light, as the capture
## views do (yaw 0 is the target's front, +Z; yaw 90 its right side, +X;
## pitch 90 straight above), and distance is in multiples of the bounds'
## radius, so a rig fits a small prop and a large room alike. energy is the
## energy at a distance of REFERENCE_DISTANCE metres; omni and spot lights
## further away get more, by the light's own attenuation curve, so the
## target receives the same light at any size. Directional lights (sun,
## moon) keep their energy.
##
## A look preset names a setup_environment preset (core/visual_presets.gd,
## which holds the environment values) and the sun it pairs with.

const REFERENCE_DISTANCE: float = 3.0

const RIGS: Dictionary = {
	"three_point": [
		{"role": "key", "name": "Key", "type": "spot", "yaw": 45.0, "pitch": 35.0, "distance": 3.0, "energy": 3.0, "color": "#fff1e0", "shadows": true},
		{"role": "fill", "name": "Fill", "type": "spot", "yaw": -50.0, "pitch": 15.0, "distance": 3.5, "energy": 1.0, "color": "#e0ecff", "shadows": false},
		{"role": "rim", "name": "Rim", "type": "spot", "yaw": 165.0, "pitch": 40.0, "distance": 3.0, "energy": 2.5, "color": "#ffffff", "shadows": false},
	],
	"studio_soft": [
		{"role": "key", "name": "Key", "type": "spot", "yaw": 35.0, "pitch": 30.0, "distance": 3.5, "energy": 2.2, "color": "#fff6ec", "shadows": true, "size": 1.0},
		{"role": "fill", "name": "Fill", "type": "omni", "yaw": -60.0, "pitch": 10.0, "distance": 3.5, "energy": 1.0, "color": "#eef2ff", "shadows": false},
		{"role": "bounce", "name": "Bounce", "type": "omni", "yaw": 0.0, "pitch": -50.0, "distance": 2.5, "energy": 0.35, "color": "#fff0dc", "shadows": false},
	],
	"outdoor_sun": [
		{"role": "sun", "name": "Sun", "type": "directional", "yaw": 30.0, "pitch": 50.0, "energy": 1.3, "color": "#fff3dc", "shadows": true},
		{"role": "fill", "name": "SkyFill", "type": "omni", "yaw": -150.0, "pitch": 30.0, "distance": 3.5, "energy": 0.5, "color": "#c8d8ff", "shadows": false},
		{"role": "bounce", "name": "Bounce", "type": "omni", "yaw": 30.0, "pitch": -40.0, "distance": 2.5, "energy": 0.3, "color": "#e8d8c0", "shadows": false},
	],
	"dramatic_rim": [
		{"role": "key", "name": "Key", "type": "spot", "yaw": 75.0, "pitch": 20.0, "distance": 3.0, "energy": 1.6, "color": "#ffd2a0", "shadows": true},
		{"role": "rim", "name": "RimLeft", "type": "spot", "yaw": -150.0, "pitch": 30.0, "distance": 3.0, "energy": 5.0, "color": "#a0c8ff", "shadows": false},
		{"role": "rim", "name": "RimRight", "type": "spot", "yaw": 150.0, "pitch": 30.0, "distance": 3.0, "energy": 4.0, "color": "#a0c8ff", "shadows": false},
	],
	"night_moon": [
		{"role": "key", "name": "Moon", "type": "directional", "yaw": -30.0, "pitch": 40.0, "energy": 0.3, "color": "#8ca6ff", "shadows": true},
		{"role": "fill", "name": "Fill", "type": "omni", "yaw": 60.0, "pitch": 15.0, "distance": 3.5, "energy": 0.25, "color": "#4060a0", "shadows": false},
		{"role": "rim", "name": "Rim", "type": "spot", "yaw": 180.0, "pitch": 30.0, "distance": 3.0, "energy": 1.5, "color": "#a0b8ff", "shadows": false},
	],
}

## Look presets: the environment preset and the sun ({rotation_degrees,
## color, energy, shadows, ...}, a setup_lighting sun input; null for none).
const LOOKS: Dictionary = {
	"filmic_day": {
		"environment": "filmic_day",
		"sun": {"rotation_degrees": [-50.0, -30.0, 0.0], "color": "#fff3dc", "energy": 1.2, "shadows": true},
	},
	"golden_hour": {
		"environment": "golden_hour",
		"sun": {"rotation_degrees": [-12.0, -60.0, 0.0], "color": "#ffb070", "energy": 1.1, "shadows": true},
	},
	"overcast": {
		"environment": "overcast",
		"sun": {"rotation_degrees": [-70.0, -20.0, 0.0], "color": "#d6dde8", "energy": 0.45, "shadows": true},
	},
	"night": {
		"environment": "night",
		"sun": {"rotation_degrees": [-40.0, 30.0, 0.0], "color": "#8ca6ff", "energy": 0.12, "shadows": true},
	},
	"stylized_bright": {
		"environment": "stylized_bright",
		"sun": {"rotation_degrees": [-55.0, -35.0, 0.0], "color": "#ffffff", "energy": 1.4, "shadows": true},
	},
	"moody_interior": {
		"environment": "moody_interior",
		"sun": null,
	},
	"neutral_studio": {
		"environment": "neutral_studio",
		"sun": {"rotation_degrees": [-45.0, -40.0, 0.0], "color": "#ffffff", "energy": 1.0, "shadows": true},
	},
}

## apply_look_preset features and the setup_environment groups each covers.
const FEATURE_GROUPS: Dictionary[String, Array] = {
	"tonemap": ["tonemap"],
	"glow": ["glow"],
	"ssao": ["ssao"],
	"ssil": ["ssil"],
	"sdfgi": ["sdfgi"],
	"fog": ["fog"],
	"volumetric_fog": ["volumetric_fog"],
	"adjustments": ["adjustments"],
	"sky": ["sky", "ambient"],
	"sun": [],
}
