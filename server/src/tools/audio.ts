import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Audio tools: the bus layout (buses, sends, effects) and audio players.
 * A bus edit changes the editor's layout, saves the layout file the game
 * loads (audio/buses/default_bus_layout) and is one step in the editor's
 * global undo history. Players are scene nodes: one undo step in the scene.
 */

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const busRef = z.union([z.string().min(1), z.number().int().min(0)]).describe("A bus name or index (0 is Master).");

const LAYOUT_RESULT =
  "Each call is one step in the editor's global undo history; the result carries layout_file, saved and " +
  "undo_action. A call that fails changes nothing.";

const EFFECT_NAMES =
  "reverb, delay, chorus, compressor, limiter, eq (10 bands; eq6, eq10, eq21, or bands), low_pass, high_pass, " +
  "band_pass, notch, low_shelf, high_shelf, distortion, phaser, pitch_shift, amplify, panner, stereo_enhance, " +
  "spectrum_analyzer, capture, record, or an AudioEffect class name";

const PRESETS =
  "Presets: reverb room (room_size 0.3, damping 0.6, wet 0.2, predelay_msec 20), hall (room_size 0.8, damping " +
  "0.35, wet 0.35, predelay_msec 60, hipass 0.1), cave (room_size 1.0, damping 0.1, wet 0.5, dry 0.9, " +
  "predelay_msec 120, predelay_feedback 0.6); delay slapback (one 90 ms tap), echo (taps at 250 and 500 ms " +
  "with feedback); compressor gentle (threshold -18, ratio 2.5), strong (threshold -24, ratio 8); limiter " +
  "master (ceiling_db -0.3). properties override the preset.";

const effectSpec = z
  .union([z.string().min(1), z.record(z.string(), z.unknown())])
  .describe("An effect name, or {effect, preset?, properties?, enabled?, bands?}.");

const gameInstance = z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first).");

export const getAudioBusLayout = defineTool({
  name: "get_audio_bus_layout",
  toolset: "audio",
  status: "stable",
  title: "Get the audio bus layout",
  description:
    "Lists the audio buses of the editor's layout: {layout_file, layout_file_exists, buses: [{index, name, " +
    "volume_db, send, mute, solo, bypass_effects, effects: [{index, class, enabled, properties}]}], used_by: " +
    "{bus: [players of the edited scene]}, problems: [a player on a bus that does not exist, a send to a " +
    "missing bus or to a later bus], scene}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_audio_bus_layout"),
});

export const addAudioBus = defineTool({
  name: "add_audio_bus",
  toolset: "audio",
  status: "stable",
  title: "Add an audio bus",
  description:
    "Adds a bus to the layout and saves the layout file so the game uses it. A bus can only send to a bus " +
    "before it (Godot mixes from last to first). An existing name is already_exists. Result: {bus: {index, " +
    "name, volume_db, send, mute, solo, bypass_effects, effects}, created} plus the layout fields. " +
    LAYOUT_RESULT,
  input: z.object({
    name: z.string().min(1).describe("Bus name."),
    send: z.string().min(1).optional().describe("Bus it sends to. Default Master."),
    volume_db: z.number().min(-80).max(24).optional(),
    index: z.number().int().min(1).optional().describe("Position. Default the end."),
    mute: z.boolean().optional(),
    solo: z.boolean().optional(),
    bypass_effects: z.boolean().optional(),
    effects: z.array(effectSpec).max(32).optional().describe(`Effects to add, in order: ${EFFECT_NAMES}.`),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_audio_bus"),
});

export const setAudioBus = defineTool({
  name: "set_audio_bus",
  toolset: "audio",
  status: "stable",
  title: "Change an audio bus",
  description:
    "Changes a bus: name (rename: the players of open scenes on the old name are moved to the new one in the " +
    "same step and listed in updated_players; players in other scene files are listed in stale_players), " +
    "volume_db, send, mute, solo, bypass_effects, index (move), set_effect {index, enabled?, properties?}, " +
    "remove_effect (an effect index), or remove: true (needs confirm: true when players use the bus; buses " +
    "that sent to it then send to Master). Master cannot be removed, renamed or moved; a send to the bus " +
    "itself or a later bus is refused. Result: {bus (null after remove), changes: [{property, old_value, " +
    "value}], updated_players, stale_players} plus the layout fields. " +
    LAYOUT_RESULT,
  input: z
    .object({
      bus: busRef,
      name: z.string().min(1).optional(),
      volume_db: z.number().min(-80).max(24).optional(),
      send: z.string().min(1).optional(),
      mute: z.boolean().optional(),
      solo: z.boolean().optional(),
      bypass_effects: z.boolean().optional(),
      index: z.number().int().min(1).optional().describe("Move the bus to this position."),
      remove: z.boolean().optional(),
      confirm: z.boolean().optional().describe("With remove: remove even when players use the bus."),
      remove_effect: z.number().int().min(0).optional(),
      set_effect: z.record(z.string(), z.unknown()).optional().describe("{index, enabled?, properties?}."),
    })
    .passthrough(),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_audio_bus"),
});

export const addAudioBusEffect = defineTool({
  name: "add_audio_bus_effect",
  toolset: "audio",
  status: "stable",
  title: "Add an audio bus effect",
  description:
    `Adds an effect to a bus: ${EFFECT_NAMES}. ${PRESETS} Unknown properties are refused with the effect's ` +
    "property list. Result: {bus, effect: {index, class, enabled, properties}} plus the layout fields. " +
    LAYOUT_RESULT,
  input: z.object({
    bus: busRef,
    effect: z.string().min(1).describe("Effect short name or class name."),
    bands: z.union([z.literal(6), z.literal(10), z.literal(21)]).optional().describe("For eq: the number of bands."),
    preset: z.string().min(1).optional(),
    properties: z.record(z.string(), z.unknown()).optional(),
    index: z.number().int().min(0).optional().describe("Position in the bus's effects. Default the end."),
    enabled: z.boolean().optional().describe("Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_audio_bus_effect"),
});

export const addAudioPlayer = defineTool({
  name: "add_audio_player",
  toolset: "audio",
  status: "stable",
  title: "Add an audio player",
  description:
    "Adds an AudioStreamPlayer, AudioStreamPlayer2D or AudioStreamPlayer3D (kind auto: from the parent). stream " +
    'is an imported audio file, {"randomizer": [paths], "pitch_variation"?: 0-1, "volume_variation"?: dB} or ' +
    '{"playlist": [paths], "loop"?, "shuffle"?, "fade_time"?}. A file that is not an imported audio stream is ' +
    "refused (call wait_for_import after copying files in). loop belongs to the stream: a playlist's loop is " +
    "set; a .wav/.ogg/.mp3 loops by its import settings, so a different loop value is refused with how to " +
    "change the import. bus must exist. Positional settings (2D/3D): max_distance, attenuation (2D: the " +
    "exponent; 3D: inverse, inverse_square, logarithmic, disabled), panning_strength, area_mask, and 3D " +
    "unit_size and max_db. Result: {path, class, created, stream: {path?, class, length, loops, streams?}, bus, " +
    "warnings}. Every call is one undo step and the result carries scene, unsaved and undo_action.",
  input: z.object({
    scene: sceneTarget,
    parent: z.string().min(1).describe('Parent node, relative to the scene root ("." is the root).'),
    name: z.string().min(1).optional().describe("Name. Default the class name, made unique."),
    kind: z.enum(["auto", "plain", "2d", "3d"]).optional().describe("Default auto."),
    stream: z.union([z.string().min(1), z.record(z.string(), z.unknown())]).optional(),
    bus: z.string().min(1).optional().describe("Default Master."),
    volume_db: z.number().optional(),
    pitch_scale: z.number().positive().optional(),
    autoplay: z.boolean().optional().describe("Play when the game starts (the editor stays silent)."),
    max_polyphony: z.number().int().min(1).optional(),
    loop: z.boolean().optional(),
    max_distance: z.number().min(0).optional(),
    attenuation: z.union([z.number(), z.string()]).optional(),
    unit_size: z.number().positive().optional(),
    max_db: z.number().optional(),
    panning_strength: z.number().min(0).optional(),
    area_mask: z.unknown().optional().describe("Physics layers of areas that can reroute the sound (layer list)."),
    properties: z.record(z.string(), z.unknown()).optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_audio_player"),
});

export const getAudioInfo = defineTool({
  name: "get_audio_info",
  toolset: "audio",
  status: "stable",
  title: "Get audio info",
  description:
    "Reports the audio players and listeners of a scene: players {path, class, stream, bus, bus_exists, " +
    "volume_db, pitch_scale, autoplay, max_polyphony, positional?}, listeners {path, class, current}, problems " +
    "(missing bus, no stream). With game: true it reads the running game: players {path, playing, position, " +
    "stream_paused, stream, bus, volume_db}, buses {index, name, volume_db, mute, solo, send, peak_db, effects} " +
    "and the driver {name, mix_rate}. A headless game uses the Dummy driver, which still mixes: playing, " +
    "position and peaks are real.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("A node; default the whole scene."),
    game: z.boolean().optional().describe("Read the running game. Default false."),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_audio_info"),
});

export const AUDIO_TOOLS = [
  getAudioBusLayout,
  addAudioBus,
  setAudioBus,
  addAudioBusEffect,
  addAudioPlayer,
  getAudioInfo,
];
