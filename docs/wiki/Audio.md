# Audio

The audio bus layout (buses, sends, effects), audio players with their streams, and what plays in the running game. All are in the `audio` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`get_audio_bus_layout`](#get_audio_bus_layout) | stable | Buses, effects, which players use each, and problems. |
| [`add_audio_bus`](#add_audio_bus) | stable | A bus with volume, send and effects. |
| [`set_audio_bus`](#set_audio_bus) | stable | Rename, move, remove or change a bus and its effects. |
| [`add_audio_bus_effect`](#add_audio_bus_effect) | stable | An effect by short name or class, with presets. |
| [`add_audio_player`](#add_audio_player) | stable | A plain, 2D or 3D player with a file, a randomizer or a playlist. |
| [`get_audio_info`](#get_audio_info) | stable | Players, listeners and problems, or what plays in the game. |

Examples are real results from a headless Godot 4.7.2 editor: the audio fixture (`test/fixtures/audio/`, copied to `res://audio/`: `stage.tscn` with an `Ambience` player, a `Music` player saved on a bus `Music` that does not exist, an `AudioListener3D` and a `Node2D`; `other.tscn` with a player on bus `Old`; short generated `.wav` files) and the level of the [worked example](#worked-example).

## The bus layout

- **One layout for the project.** The editor's Audio panel edits the layout in `AudioServer`; the game loads the file named by `audio/buses/default_bus_layout` (default `res://default_bus_layout.tres`) when it starts. The bus tools change the editor's layout and save that file in the same call, so the next game run uses it. The result carries `layout_file`, `saved` and `undo_action`.
- **Undo is in the global history.** A bus change belongs to the project, not to a scene, so it is a step of the editor's global history (as the Audio panel's own changes are); undo and redo put the layout back and save the file again. A call that fails changes neither the layout nor the file.
- **Sends go forward.** Godot mixes buses from last to first, so a bus can only send to a bus before it. A send to the bus itself or to a later bus is refused, and so is a move that would leave some bus sending to a later one. `Master` (index 0) cannot be renamed, moved or removed.
- **Bus names live in scenes.** A player stores its bus by name. A player whose bus does not exist plays on `Master`, and saving its scene drops the name. `get_audio_bus_layout` and `get_audio_info` read the name saved in the scene file and report such players in `problems`.
- **Renaming a bus** moves the players of open scenes from the old name to the new one in the same step (`updated_players`; those scenes are marked unsaved, save them to keep it). Players in scene files that are not open are listed in `stale_players`, to fix with [`update_property`](Node.md#update_property) after opening them. Removing a bus that players use needs `confirm: true`; buses that sent to it then send to `Master`.

## get_audio_bus_layout

```json
{
  "layout_file": "res://default_bus_layout.tres", "layout_file_exists": false,
  "buses": [{"index": 0, "name": "Master", "volume_db": 0, "send": "", "mute": false, "solo": false, "bypass_effects": false, "effects": []}],
  "used_by": {"Music": ["Music"], "Master": ["Ambience"]},
  "problems": [{"path": "Music", "problem": "is saved on bus Music, which does not exist: it plays on Master, and saving the scene drops the bus name"}],
  "scene": "res://audio/stage.tscn"
}
```

`used_by` lists the players of the edited scene per bus. `problems` also names sends to a missing or later bus.

## add_audio_bus

Inputs: `name`, `index` (default last), `volume_db`, `send` (default `Master`), `mute`, `solo`, `bypass_effects`, `effects` (a list of effect names or `{effect, preset?, properties?, enabled?}`, as in [`add_audio_bus_effect`](#add_audio_bus_effect)). An existing name is `already_exists`.

```json
{"name": "SFX", "volume_db": -3, "effects": [{"effect": "reverb", "preset": "hall"}, "limiter"]}
```

```json
{
  "bus": {"index": 1, "name": "SFX", "volume_db": -3, "send": "Master", "mute": false, "solo": false, "bypass_effects": false,
          "effects": [{"index": 0, "class": "AudioEffectReverb", "enabled": true, "properties": {"room_size": 0.8, "damping": 0.35, "...": "..."}},
                      {"index": 1, "class": "AudioEffectHardLimiter", "enabled": true, "properties": {"...": "..."}}]},
  "created": true, "layout_file": "res://default_bus_layout.tres", "saved": true, "undo_action": "Add audio bus SFX"
}
```

## set_audio_bus

Changes the bus `bus` (a name or an index): `name`, `volume_db` (-80 to 24), `send`, `mute`, `solo`, `bypass_effects`, `index` (move), `set_effect` (`{index, enabled?, properties?}`), `remove_effect` (an effect index), or `remove: true` (alone; with `confirm: true` when players use the bus). Result: `bus` (null after remove), `changes` (`{property, old_value, value}`), `updated_players`, `stale_players` and the layout fields.

```json
{"bus": "Old", "name": "Older"}
```

```json
{
  "bus": {"index": 4, "name": "Older", "...": "..."},
  "changes": [{"property": "name", "old_value": "Old", "value": "Older"}],
  "updated_players": [{"scene": "res://audio/stage.tscn", "path": "Beeper", "old_bus": "Old", "bus": "Older", "marked_unsaved": true}],
  "stale_players": [{"scene": "res://audio/other.tscn", "bus": "Old"}],
  "layout_file": "res://default_bus_layout.tres", "saved": true, "undo_action": "Set audio bus Old"
}
```

A changed effect is replaced by a changed copy, so undo brings back the old settings even though effects are shared resources.

## add_audio_bus_effect

Inputs: `bus`, `effect`, `preset`, `properties`, `index` (default last), `enabled` (default true), `bands` (`eq`: 6, 10 or 21; default 10). A setting the effect does not have is refused with its property list in the hint.

Short names: `reverb`, `delay`, `chorus`, `compressor`, `limiter` (`AudioEffectHardLimiter`), `eq` (`eq6`, `eq10`, `eq21`), `low_pass`, `high_pass`, `band_pass`, `notch`, `low_shelf`, `high_shelf`, `distortion`, `phaser`, `pitch_shift`, `amplify`, `panner`, `stereo_enhance`, `spectrum_analyzer`, `capture`, `record`. Any `AudioEffect` class name works too.

Presets (starting points; `properties` given with a preset win over it):

| Effect | Preset | Values |
|---|---|---|
| reverb | `room` | room_size 0.3, damping 0.6, spread 1, wet 0.2, dry 1, predelay_msec 20, predelay_feedback 0.2, hipass 0 |
| reverb | `hall` | room_size 0.8, damping 0.35, spread 1, wet 0.35, dry 1, predelay_msec 60, predelay_feedback 0.3, hipass 0.1 |
| reverb | `cave` | room_size 1, damping 0.1, spread 1, wet 0.5, dry 0.9, predelay_msec 120, predelay_feedback 0.6, hipass 0 |
| delay | `slapback` | tap1 on at 90 ms, -6 dB; tap2 off; no feedback; dry 1 |
| delay | `echo` | tap1 250 ms -6 dB, tap2 500 ms -12 dB, feedback 340 ms -9 dB, dry 1 |
| compressor | `gentle` | threshold -18, ratio 2.5, attack_us 20000, release_ms 250, gain 2 |
| compressor | `strong` | threshold -24, ratio 8, attack_us 5000, release_ms 120, gain 6 |
| limiter | `master` | ceiling_db -0.3, pre_gain_db 0, release 0.1 |

```json
{"bus": "SFX", "effect": "compressor", "preset": "gentle"}
```

gives an `AudioEffectCompressor` with `{"threshold": -18, "ratio": 2.5, ...}` at the end of the bus.

## add_audio_player

Adds an `AudioStreamPlayer`, `AudioStreamPlayer2D` or `AudioStreamPlayer3D` under `parent`: `kind` `auto` (default) picks by the parent (a `Node2D` gives 2D, a `Node3D` 3D, anything else plain), or `plain`, `2d`, `3d`. Inputs: `name`, `stream`, `bus` (must exist), `volume_db`, `pitch_scale`, `autoplay`, `max_polyphony`, `loop`, `properties` (other player properties), and for positional players `max_distance`, `attenuation` (2D: the exponent; 3D: `inverse`, `inverse_square`, `logarithmic`, `disabled`), `panning_strength`, `area_mask`, and in 3D `unit_size` and `max_db`. A positional setting on a plain player is refused.

`stream` is one of:

- an imported audio file (`res://...wav`, `.ogg`, `.mp3`); a file that is not an imported audio stream is refused (after copying files in, call [`wait_for_import`](Resource.md#wait_for_import));
- `{"randomizer": [paths], "pitch_variation"?: 0 to 1, "volume_variation"?: dB}`: an `AudioStreamRandomizer` that plays one of the files at random;
- `{"playlist": [paths], "loop"?, "shuffle"?, "fade_time"?}`: an `AudioStreamPlaylist`.

**Looping belongs to the stream.** A playlist's `loop` is set on it. A `.wav`, `.ogg` or `.mp3` loops by its import settings, so a `loop` that differs from the file's is refused with how to change the import (`edit/loop_mode` for WAV, `loop` for Ogg and MP3, then reimport), and a `loop` that matches is fine.

```json
{"parent": "World", "name": "Steps", "stream": "res://audio/step.wav", "bus": "SFX", "volume_db": -4, "max_distance": 30, "attenuation": "logarithmic", "unit_size": 5}
```

```json
{"path": "World/Steps", "class": "AudioStreamPlayer3D", "created": true, "stream": {"path": "res://audio/step.wav", "class": "AudioStreamWAV", "length": 0.25, "loops": false}, "bus": "SFX", "warnings": [], "scene": "res://audio/players.tscn", "unsaved": true, "undo_action": "Add Steps"}
```

## get_audio_info

In the editor: `players` (path, class, stream, bus, bus_exists, volume_db, pitch_scale, autoplay, max_polyphony, and `positional` for 2D and 3D players), `listeners` (`AudioListener2D`/`3D` with `current`), and `problems` (a bus that does not exist, no stream). `path` limits it to a subtree.

With `game: true` it reads the running game: `players` (playing, playback position, stream_paused, stream, bus, volume_db), `buses` (volume, mute, solo, send, `peak_db` of the louder channel, effects) and `driver` (name, mix rate). A headless game uses the `Dummy` audio driver, which still mixes: `playing`, `position` and `peak_db` are real, and nothing comes out of the speakers. A 3D player needs a current `Camera3D` or `AudioListener3D` to be heard; without one it plays (`playing`, `position` move) but its bus stays at `peak_db` -200.

```json
{
  "players": [
    {"path": "Player/Footsteps", "class": "AudioStreamPlayer3D", "playing": true, "position": 0.25, "stream_paused": false, "stream": {"class": "AudioStreamPlaylist", "path": "res://m6b/level3d.tscn::AudioStreamPlaylist_2m3t2"}, "bus": "SFX", "volume_db": 0},
    {"path": "Pickup/PickupSound", "class": "AudioStreamPlayer3D", "playing": false, "position": 0, "stream_paused": false, "stream": {"class": "AudioStreamWAV", "path": "res://audio/pickup.wav"}, "bus": "SFX", "volume_db": 0}
  ],
  "buses": [
    {"index": 0, "name": "Master", "volume_db": 0, "mute": false, "solo": false, "send": "", "peak_db": -200, "effects": []},
    {"index": 1, "name": "SFX", "volume_db": 0, "mute": false, "solo": false, "send": "Master", "peak_db": -200, "effects": [{"index": 0, "class": "AudioEffectReverb", "enabled": true}]}
  ],
  "driver": {"name": "Dummy", "mix_rate": 44100, "output_latency": 0},
  "game": true
}
```

(The worked example's level has no camera, so its 3D players are not heard: `peak_db` stays at -200. A plain `AudioStreamPlayer` on a bus shows a level, which the audio test checks.)

## Worked example

Footsteps and a pickup sound on an SFX bus with a reverb, with the tools only (the [M6b acceptance test](../../server/test/integration/m6b-acceptance.test.ts); the level is built in the [physics example](Physics.md#worked-example)):

1. `add_audio_bus {"name": "SFX", "effects": [{"effect": "reverb", "preset": "room"}]}`: the layout file is written and the game will have the bus.
2. `add_audio_player {"parent": "Player", "name": "Footsteps", "stream": {"playlist": ["res://audio/step.wav", "res://audio/step2.wav"], "loop": true}, "bus": "SFX", "autoplay": true}`: an `AudioStreamPlayer3D`, since `Player` is a 3D body.
3. `add_audio_player {"parent": "Pickup", "name": "PickupSound", "stream": "res://audio/pickup.wav", "bus": "SFX"}`; the pickup's script calls `$PickupSound.play()` on `body_entered`.
4. `get_audio_info {}` reports no problems.
5. Play the scene: `get_audio_info {"game": true}` shows `Player/Footsteps` playing on `SFX`, and `SFX` with its `AudioEffectReverb`. After the player is moved onto the pickup, `Pickup/PickupSound` is playing too.

## Tests

`audio` (audio fixture, headless) checks the layout tools against the layout file, the open editor and a fresh editor, with undo and redo in the global history and the file restored: a bus with effects, effects by short name, class and preset, every bus change and every refusal (Master, send loops, moves that break a send, duplicate names, unknown settings), a rename that moves the players of an open scene and lists the other scene's player, and a removal that needs `confirm`. Players go through the edit cycle (one undo step, redo, save and reload): a positional 3D player, randomizer and playlist streams, the player kind from the parent, the loop rules, and refusals. In the game, a looping player made by the tools plays on a bus made by the tools, the bus has its volume and reverb, and its level rises above -60 dB. `m6b-acceptance` is the worked example in 3D and in 2D.
