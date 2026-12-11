@tool
extends RefCounted
## Lighting and environment presets of setup_lighting and setup_environment.
##
## A preset is plain data in the tools' own input format, so it goes through
## the same code as the caller's overrides (which are merged over it). Every
## environment preset says explicitly which effect groups are on and off, so
## applying one preset after another gives the second preset's look, not a
## mix of both.

## setup_lighting presets: {"sun": <sun input or null>, "lights": [<light
## input>]}. A sun points along -Z of its rotation (rotation_degrees x is the
## elevation below the horizon, negative points down).
const LIGHTING: Dictionary = {
	"sunny_day": {
		"sun": {"rotation_degrees": [-50.0, -30.0, 0.0], "color": "#fff3dc", "energy": 1.2, "shadows": true},
		"lights": [],
	},
	"overcast": {
		"sun": {"rotation_degrees": [-70.0, -20.0, 0.0], "color": "#d6dde8", "energy": 0.45, "shadows": true, "light_angular_distance": 8.0},
		"lights": [],
	},
	"sunset": {
		"sun": {"rotation_degrees": [-10.0, -60.0, 0.0], "color": "#ff9c5a", "energy": 0.9, "shadows": true},
		"lights": [],
	},
	"night": {
		"sun": {"rotation_degrees": [-40.0, 30.0, 0.0], "color": "#8ca6ff", "energy": 0.12, "shadows": true},
		"lights": [],
	},
	"indoor_warm": {
		"sun": null,
		"lights": [
			{"type": "omni", "name": "Lamp", "position": [0.0, 2.5, 0.0], "color": "#ffc98c", "energy": 1.6, "range": 8.0, "shadows": true},
			{"type": "omni", "name": "Fill", "position": [-3.0, 1.5, 2.0], "color": "#ffd9b3", "energy": 0.4, "range": 6.0, "shadows": false},
		],
	},
	"studio_three_point": {
		"sun": null,
		"lights": [
			{"type": "spot", "name": "Key", "position": [3.0, 3.0, 3.0], "look_at": [0.0, 0.5, 0.0], "color": "#fff1e0", "energy": 4.0, "range": 12.0, "angle": 35.0, "shadows": true},
			{"type": "spot", "name": "Fill", "position": [-3.5, 2.0, 2.5], "look_at": [0.0, 0.5, 0.0], "color": "#e0ecff", "energy": 1.2, "range": 12.0, "angle": 45.0, "shadows": false},
			{"type": "spot", "name": "Rim", "position": [0.0, 3.0, -3.5], "look_at": [0.0, 0.8, 0.0], "color": "#ffffff", "energy": 3.0, "range": 12.0, "angle": 35.0, "shadows": false},
		],
	},
}

## The effect groups every environment preset sets explicitly.
const ENVIRONMENT_GROUPS_OFF: Dictionary = {
	"glow": {"enabled": false},
	"fog": {"enabled": false},
	"volumetric_fog": {"enabled": false},
	"ssao": {"enabled": false},
	"ssil": {"enabled": false},
	"ssr": {"enabled": false},
	"sdfgi": {"enabled": false},
	"adjustments": {"enabled": false},
}

## setup_environment presets, in the tool's grouped input format. Groups not
## listed are switched off (ENVIRONMENT_GROUPS_OFF).
const ENVIRONMENT: Dictionary = {
	"clear_day": {
		"sky": {"type": "procedural", "sky_top_color": "#2f6fce", "sky_horizon_color": "#a9c6e6", "ground_bottom_color": "#2e2a26", "ground_horizon_color": "#a9c6e6", "sun_angle_max": 30.0},
		"ambient": {"source": "sky", "energy": 1.0},
		"tonemap": {"mode": "filmic", "exposure": 1.0},
		"ssao": {"enabled": true, "radius": 1.0, "intensity": 1.5},
	},
	"sunset": {
		"sky": {"type": "procedural", "sky_top_color": "#3a4a8c", "sky_horizon_color": "#ff9a5c", "ground_bottom_color": "#1f1712", "ground_horizon_color": "#e07a4a", "sun_angle_max": 15.0},
		"ambient": {"source": "sky", "energy": 0.8},
		"tonemap": {"mode": "filmic", "exposure": 1.1},
		"glow": {"enabled": true, "intensity": 0.6, "bloom": 0.05},
	},
	"night": {
		"sky": {"type": "procedural", "sky_top_color": "#03050c", "sky_horizon_color": "#101a33", "ground_bottom_color": "#020203", "ground_horizon_color": "#101a33", "sky_energy_multiplier": 0.5},
		"ambient": {"source": "color", "color": "#1a2440", "energy": 0.4},
		"tonemap": {"mode": "filmic", "exposure": 1.0},
		"glow": {"enabled": true, "intensity": 0.8, "bloom": 0.1},
	},
	"overcast": {
		"sky": {"type": "procedural", "sky_top_color": "#8a929c", "sky_horizon_color": "#b4b9bf", "ground_bottom_color": "#3a3a3a", "ground_horizon_color": "#b4b9bf"},
		"ambient": {"source": "sky", "energy": 1.1},
		"tonemap": {"mode": "filmic", "exposure": 1.0},
		"fog": {"enabled": true, "color": "#b4b9bf", "density": 0.01, "sky_affect": 0.3},
		"ssao": {"enabled": true, "radius": 1.5, "intensity": 2.0},
	},
	"space": {
		"sky": {"type": "color", "color": "#000000"},
		"ambient": {"source": "color", "color": "#0a0a14", "energy": 0.2},
		"tonemap": {"mode": "aces", "exposure": 1.0},
		"glow": {"enabled": true, "intensity": 1.0, "bloom": 0.15},
	},
	"indoor_neutral": {
		"sky": {"type": "color", "color": "#2b2b2e"},
		"ambient": {"source": "color", "color": "#8c8c8c", "energy": 0.5},
		"tonemap": {"mode": "filmic", "exposure": 1.0},
		"ssao": {"enabled": true, "radius": 0.8, "intensity": 1.5},
	},
}
