# Feature inventory

All user-visible features of the overlay, taken from the code on branch
`test/feature-checklist-smoke` (based on `main` @ 9a8cf29). "unknown" means
the code doesn't settle the question.

Columns:
- **Trigger**: how a viewer or the streamer fires it.
- **Entry point**: `file:function`.
- **Correct run**: what you should see or hear.
- **Headless**: whether `tests/smoke_all.gd` can check it. A smoke line name
  means it's covered. "no" gives the reason.
- **Platform**: Linux/Windows differences. "same" means plain Godot nodes with
  no OS-specific code.

How events reach `RSCustom`:
- Twitch EventSub → `RSTwitcher.on_event` → signals `followed`,
  `channel_points_redeemed`, `raided`, `cheered`, `subscribed`
  (`classes/RSTwitcher.gd`).
- Chat commands come from nivek: its bot reads chat and sends each one over
  the relay as a live `command` frame → `RSNivekRelay.command_received` →
  `RSCustom.on_relay_command` (2c). The chat Twitcher reads runs no command
  except `!help`.
- The nivek relay (`classes/RSNivekRelay.gd:_handle_event`) emits `cheered`,
  `channel_points_redeemed`, `power_up_redeemed`, `extension_interaction`,
  `slots_spun` and `roulette_spun`.
- Cheers and channel-point redemptions come from exactly one source: the
  relay when it is configured (device token and relay URL), else
  `RSTwitcher` (`RSMain.cheer_source` / `RSMain.redemption_source`). Changing
  the device token mid-stream re-points the consumers
  (`rebind_cheer_source` / `rebind_redemption_source`).
- The floating menu calls handlers in `instances/btn_floating_menu.gd`.

### Kevin channel extras (`kevin_channel_extras`, off by default)

Triggers that only make sense on Kevin's own channel are gated by one setting,
`RSSettings.kevin_channel_extras`. It defaults to **off**, so another
streamer's overlay only runs the generic effects. Rows below marked
**[extras]** do nothing while it is off. The code is still there.

Gated when off:
- **Chat text triggers** in `RSCustom.on_chat`: `kiwi`, `theyagich` saying
  `wb!`, `dawdle`. The chat notification burst is generic and still runs.
- **First chat message of the session** (`RSCustom.on_first_session_message`),
  which depends on OBS reporting the stream as live.
- **Channel-point rewards** with Kevin-specific titles
  (`RSCustom.kevin_reward_effects`): `open useless website`,
  `open browser history`, `remove the cig break overlay`,
  `Raid kani_dev`, `Impersonate iRadDev`, `Do it!`,
  `Toggle mute mic on stream`, `Change streamer colour`, `Beer Nye!`,
  `smoke chirp`.
- **Custom Power-up titles**: none any more. `A mullion beanz` and
  `jumpscare` moved out of the extras into their own toggles (config window,
  Interactions tab, "Power-ups"; see "Interactions toggles" below). An
  unmapped Power-up title is still ignored while the extras are off (the
  `power_up_effects` table's default gate is `GATE_KEVIN`).
- **Channel-specific Twitch Extension SKUs**: none today. A new one goes in
  `extension_effects` with gate `RSEffects.GATE_KEVIN` (the table's default
  gate is none, see below).
- **Channel-specific chat commands** (M2, `RSCustom.KEVIN_CHAT_COMMANDS`):
  `!c_source`, `!pandano`, `!toggle_music`, `!mika`, `!scawy`, `!irad`. They
  name other streamers or drive Kevin's OBS sources. nivek sends them for
  every channel; each handler refuses while the extras are off. `!help` lists
  them only while the extras are on (`RSCustom.sync_kevin_commands`, at connect
  and when the checkbox changes, no reconnect needed)
  (`RSCustom._kevin_refused`, counted in `kevin_extras_refused`).
- **Named `!b` presets** (`RSCustom.KEVIN_BEANS_VARIANTS`): `temptic`,
  `giganzo`, `jake`, `anihan`, `vex`, `mrwho` (other streamers' looks and
  chat shout-outs). With the extras off, `!b vex` does what any other word
  does: nothing. `!b <number>` is generic.
- **`!snow`'s shout-out**: the snow is generic; the chat line naming Manadono
  (and the command description naming him) only with the extras on.
- **Actions on Kevin's OBS scene/source names**, wherever they are
  triggered. The names are configurable (`RSSettings.OBS_NAME_DEFAULTS`,
  config window Advanced tab, "OBS scene & source names" drawer; blank = the
  default); the defaults, listed here, are the names that used to be
  hard-coded: `BRB_text` in `Overlay Stream` (`toggle_cig_overlay`,
  `suggest_no_ads`), `Mic/Aux` (`_toggle_mic_mute`, floating-menu mic),
  `Brave` (floating-menu browser sound), `Blur` on `main_desk` (floating-menu
  pixelate), `Mozilla` (`!toggle_music`), `Panda_no` (`!pandano`),
  `do_it_<1-3>.mp4` (`play_doit`), `Colour Correction` on `Cam-cutout` /
  `Cam-composite` (`change_streamer_colour`). `NoOBSWS.start_connection` reads
  the Mic/Aux, Brave and Blur state only with the extras on (the stream status
  is generic). The OBS module itself is still disabled; Turn Stream Off's
  `StopStream` is not affected.
- The `dawdle` username's small-text names in `destructibles_names`.

Still on for everyone (not behind the extras): the rewards `Give advice`,
`Get advice`, `Force raid a random streamer`, `Change Stream Title`; the
rewards `beans`, `Granades!`, `fart`, `Cheer!`, the Twitch Extension Bits
catalog (`beans`, `test_beans`, `grenades`, `jumpscare_woman`, see "Twitch
Extension Bits catalog" below) and `!b [n]` / `!fart`, each behind its own
Interactions toggle (below); the generic chat commands (`!add_me`,
`!discord` (link set in the config window, blank turns it off), `!knock`,
`!whostream`, `!d`, `!quack`, `!beginning`, `!yippee`, `!twist_it`, `!n`,
`!shake`, `!snow`, `!laser`, `!nuke`, `!zeroG`, `!g`); follows, raids,
cheers, subs; the slot machine widget (relay `slots`); the roulette wheel
widget (relay `roulette`); the floating menu's non-OBS buttons (its beans and
grenade buttons are the streamer's own and not gated).

### Interactions toggles (config window, Interactions tab)

The Interactions tab has three sections. Each toggle is an `RSSettings` bool
and the gate of the triggers listed (an `RSEffects` entry gate for rewards,
Power-ups and SKUs, checked by `on_channel_points_redeemed` /
`on_power_up` / `on_extension_interaction`; a call-time check for `!b` and
`!fart`, `RSCustom.chat_beans` / `chat_fart` → `_effect_refused`, counted in
`effect_toggle_refused`). A `settings.tres` from before these keys loads the
defaults below (no migration; the Power-up toggles start off even when
`kevin_channel_extras` is on).

| Section | Toggle | `RSSettings` key (default) | Gates |
|---|---|---|---|
| Power-ups | "Turn Stream Off" Power-up | `turn_stream_off_power_up_enabled` (off) | the `Turn Stream Off` Power-up (see "Turn Stream Off" below) |
| Power-ups | "A mullion beanz" | `mullion_beanz_power_up_enabled` (off) | the `A mullion beanz` Power-up (`RSCustom.MULLION_BEANZ_POWER_UP`) |
| Power-ups | Jumpscare | `jumpscare_enabled` (off) | the `jumpscare` Power-up (`RSCustom.JUMPSCARE_POWER_UP`) **and** the `jumpscare_woman` Extension Bits SKU, together |
| Effects | Beans | `beans_effect_enabled` (on) | the `beans` channel-point reward, the `beans` / `test_beans` SKUs, `!b [n]` (named presets also need the extras) |
| Effects | Grenades | `grenades_effect_enabled` (on) | the `Granades!` channel-point reward, the `grenades` SKU (`!g` is not gated) |
| Effects | Fart | `fart_effect_enabled` (on) | the `fart` channel-point reward, `!fart` |
| Effects | Cheer | `cheer_effect_enabled` (on) | the Cheer! channel-point reward (title `cheer_reward_title`) |
| Channel Extras | Kevin channel extras | `kevin_channel_extras` (off) | everything listed under "Kevin channel extras" above |

None of the Power-ups is a Kevin extra. A Power-up or SKU refused by its
toggle keeps its relay event id in `paid_seen` (a resend is refused the same
way), as before for gate-closed triggers. Smoke: `config_interactions_sections`,
`settings_interactions_defaults`, `interactions_toggle_mullion_beanz`,
`interactions_toggle_jumpscare` (the `jumpscare` Power-up and the
`jumpscare_woman` SKU, real scares, toggle off with the extras on / on with
the extras off), `interactions_toggle_beans`, `interactions_toggle_grenades`,
`interactions_toggle_fart`, `interactions_toggle_cheer`; upgrade
`interactions_toggles_default`, `interactions_toggles_saved`.

**How Kevin turns it back on** (either way works; the value is stored in
`settings.tres` in the user data dir and persists):
1. In the app: open the config window (it shows at boot, or floating menu →
   Settings) and switch on **Kevin channel extras**. Settings are written about
   0.75 s after the change, and when you press **Save & Start Overlay** /
   **Save & Return**.
2. Or with the app closed, edit `<data_dir>/settings.tres` and add
   `kevin_channel_extras = true` under `[resource]`. `<data_dir>` is the path
   in `user://settings.ini` (default: Godot's user data dir, e.g.
   `~/.local/share/godot/app_userdata/Ridiculous Stream` on Linux,
   `%APPDATA%\Godot\app_userdata\Ridiculous Stream` on Windows).

---

## 1. Floating menu (`instances/btn_floating_menu.tscn`, script `btn_floating_menu.gd`)

The round menu button opens sub-menus (`RSSubMenuButton`). You can drag it. On
release it slides to the nearest window edge (`calculate_anchored_pos`,
`_process`). It's hidden in config mode and shown in overlay mode.

| Button (node) | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| Physics → beans (`btn_beans`) | `btn_floating_menu.gd:_on_btn_beans_pressed` → `RSCustom.beans("")` | Can sprites (or a random known user's custom beans) drop from the center with can sfx. The body count on the nuke button goes up. | yes, `menu_beans` | same |
| Physics → laser (`btn_laser`) | `_on_btn_laser_pressed` → `RSCustom.laser` → `RSPhysicsScene.add_laser` | A laser emitter sits at the center and sweeps ±~63° five times over ~20 s. Bodies it hits shatter (`destroy`) or get pushed. The counter label rises. The emitter frees itself 1.5 s after returning to 0°. Holding left mouse pauses firing (`laser_emitter.gd:_physics_process`). | yes, `menu_laser` (also `tests/laser_stress.gd`) | same. Holding the left mouse only registers when the window gets mouse input. |
| Physics → nuke (`btn_nuke`) | `_on_btn_nuke_pressed` → `RSPhysicsScene.nuke` | Alert sfx (~1.3 s), then boom. A fire shader rises along the bottom for ~2.5 s. All bodies and the laser are removed. Re-trigger is blocked for ~10 s. | yes, `menu_nuke` | same |
| Physics → zero-G (`btn_zerog`) | `_on_btn_zerog_pressed` → `RSCustom.zero_g()` | Gravity drops to 0 and bodies get shaken. After 30 s (default) gravity tweens back over 5 s. | yes, `cmd_zero_g` + `cmd_zero_g_restore` (test uses `!zeroG 1` so it's short) | same |
| Physics → names (`btn_names`) | `_on_btn_names_pressed` → `RSCustom.destructibles_names("", 5, 48)` | 5 copies of a random known user's display name fall as physics text, in their chat colour (default green). Does nothing if there are no known users or "Names on screen" is off. | partial: `names_disabled_by_config` checks the toggle only. The text texture is read back from a SubViewport (`label_renderer.gd`), and the headless dummy renderer returns null ("Parameter t is null"). | same |
| Physics → grenade (`btn_granade`) | `_on_btn_granade_pressed` → `RSPhysicsScene.spawn_grenade` | A grenade spawns (max 69 alive). After a 4 s fuse it explodes, destroys bodies in range and pushes others. | yes, `menu_grenade` | same |
| Body count label (`lb_count`) | `update_obj_count` on `RSPhysicsScene.count_updated` | Shows the live body count. Hidden at 0. | indirectly (count used by every physics test) | same |
| OBS → cig break (`btn_cig`) **[extras]** | `_on_btn_cig_pressed` → `RSCustom.suggest_no_ads` + `toggle_cig_overlay` | Toggles OBS item `BRB_text` in scene `Overlay Stream`. May post a "don't watch the ads" chat message naming a live known streamer. | no: needs OBS WebSocket and Twitch. The noOBS module is disabled in `RSMain.start_everything` (start commented out), so today it only logs `WebSocket not initialized`. | same |
| OBS → mic (`btn_mic`) **[extras]** | `_on_btn_mic_pressed` → `NoOBSWS.toggle_mic_mute` | Toggles mute on OBS input `Mic/Aux`. The mic indicator turns salmon/green. | no: OBS (module disabled, see above) | same |
| OBS → browser sound (`btn_brave_sound`) **[extras]** | `_on_btn_brave_sound_pressed` → `NoOBSWS.toggle_brave_mute` | Toggles mute on OBS input `Brave` | no: OBS | same |
| OBS → pixelate (`btn_pixelate`) **[extras]** | `_on_btn_pixelate_pressed` | Toggles OBS filter `Blur` on source `main_desk` | no: OBS. With the extras off the four OBS buttons do nothing: `kevin_chat_commands_gated` (mic / browser sound / pixelate state unchanged, cig refused). | same |
| User list (`btn_user_list`) | `_on_btn_user_list_pressed` | Opens settings panel tab 1 and toggles it | yes, `menu_panel_toggles` | same |
| Settings (`btn_settings_v2`) | `_on_btn_settings_v2_pressed` → `RSMain.enter_config_mode` | Overlay goes away (menu hidden, full passthrough) and the config window appears | yes, `overlay_config_switch` | Wayland: see config mode in §5 |
| Settings → display → maximize (`btn_maximize`) | `_on_btn_maximize_pressed` → `RSDisplay.set_borderless_maximized` | Toggles a borderless window sized to the overlay output, at (0,0) | no: needs a real display server | Wayland layer-shell: position is output-relative (0,0). Windows: unknown beyond the code path. |
| Settings → display → debug (`btn_debug`) | `_on_btn_debug_pressed` | Toggles the debug view overlay | yes, `menu_panel_toggles` | same |
| Settings → panels (`btn_panels`) | `generate_panels_buttons` | One button per panel in `RS.pnls_to_start` (settings, summary). Each toggles its panel. | buttons listed: `chat_panel_removed`; not pressed separately | same |
| Settings → test (`btn_test`) | `_on_btn_test_pressed` | Dev tool: prints each user file's creation time | no: runs `powershell` | **Windows only** (shells out to PowerShell with `\` paths) |
| End → summary (`btn_summary`) | `_on_btn_summary_pressed` | Toggles the end-of-stream summary panel | yes, `menu_panel_toggles` | same |
| End → new summary (`btn_summary_start`) | `_on_btn_summary_start_pressed` → `RSSummaryMng.start_new_summary` | Archives the current summary and starts a new one stamped with the current time | yes, `menu_summary_start` | same |
| End → close (`btn_close`) | `_on_btn_close_pressed` → `RSMain.quit` | Saves settings, users and summary, then exits | no: it quits the process. Not worth testing headless. | same |
| OBS indicators (`indicators`) | `start_indicators` on `NoOBSWS.scenes_updated` | Four ring icons show mic/browser/stream/pixelate state | no: OBS | same |

## 2. Effects triggered by Twitch (`classes/RSCustom.gd`)

### 2a. Channel-point rewards: `RSCustom.on_channel_points_redeemed` (matched on `reward_title`)

Trigger: `RSMain.redemption_source().channel_points_redeemed`: the nivek
relay's `redemption` event when the relay is configured (live-only for
effects: replayed or stale ones run nothing but are still counted, see below
and 2d), otherwise EventSub `channel.channel_points_custom_reward_redemption.add`
→ `RSTwitcher.on_event`. Both give the same `RSTwitchEventData`; only one
source is bound, so a reward never runs twice. Every reward first looks up the redeemer with
`RSUserMng.get_any_user_from_username`. For users who aren't known, that's a
Twitch API call.

Relay redemptions are live-only for effects (checked first, before the
redeemer lookup; the direct-Twitch path is never refused):

- A repeated relay event id (nivek re-sending one, or re-delivering it after a
  crash) runs nothing: one "duplicate id … skipped" line,
  `RSCustom.redemption_duplicates`. The ids are in `RSCustom.redemption_seen`
  (last 256, its own set) and saved to the paid ledger
  (`user://paid_effects.json`, `"seen"` → `"redemption"`) before the effect
  runs, so the check survives a restart. An empty id (the direct-Twitch path)
  is never deduped.
- A replayed redemption (the reconnect backlog before `ready`, i.e. one made
  while the overlay was closed, or one nivek flags replay/backfill) or a stale
  one (live, but its server `ts` is more than 60 s,
  `RSCustom.REDEMPTION_MAX_AGE_S`, older than the newest relay event on the
  connection) runs nothing: one info line naming the reason,
  `RSCustom.redemptions_skipped` (`RSCustom.redemption_stale_reason`). So old
  redemptions never fire together at Start, including the ones that act on
  Twitch (`Force raid a random streamer`, `Change Stream Title`). The local
  clock is not used, so a PC clock that is off doesn't drop live redemptions;
  a live event without a `ts` runs.
- The redeem counts (`RSSummaryMng._on_channel_points_redeemed`) still count
  a skipped replayed or stale redemption, once: it is a real redemption, just
  not live. A relay id the summary already counted is not counted again
  (`RSSummaryMng.redemption_duplicates`; the ids are saved with the summary as
  `counted_redemption_ids`, an older summary file loads with none). Neither
  check stops the relay cursor: it advances past every frame.
- Outage: while a device token and relay URL are set, redemptions come only
  from the relay (`RSMain.redemption_source` checks that the relay is
  configured, not that it is connected). If the relay is disconnected or its
  token is rejected, there is no fallback to Twitch: no reward runs live
  during that outage. Redemptions made meanwhile arrive in the backlog at the
  next successful connect and are counted, but run no effect (replayed).

| Reward title | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| `beans` **[Beans toggle]** | `RSCustom.beans` | Redeemer's custom beans, or cans | yes, `reward_beans`, `interactions_toggle_beans` | same |
| `open useless website` **[extras]** | `open_useless_website` | Opens https://theuselessweb.com/ in the default browser | no: opens a browser | same (`OS.shell_open`) |
| `open browser history` **[extras]** | `open_browser_history` | Launches Brave at `brave://history` | no: external program | **Windows only**: hardcoded `C:/Program Files/BraveSoftware/...` |
| `remove the cig break overlay` **[extras]** | `toggle_cig_overlay` | Toggles OBS `BRB_text` | no: OBS. Gate (off silent, on reaches `RSCustom.obs_hook`): `kevin_chat_commands_gated` | same |
| `Give advice` | `RSVetting.custom_rewards_vetting(give_advice)` | After vetting, appends to `<data_dir>/advice_collection.json` | no: the vetting UI needs a human decision. Unknown users may queue a notification. | same |
| `Get advice` | `get_advice` | Posts a random saved advice line to chat | no: sends Twitch chat | same |
| `Raid kani_dev` **[extras]** | `raid_kani` → `RSAlertOverlay.initialize_raid` | An alert bar counts down, then starts a Twitch raid | no: Twitch API | same |
| `Force raid a random streamer` | `RSAlertOverlay.wheel_of_random_raid` | Currently only posts "Raid random wheel is broken!" to chat (early `return`) | no: sends chat | same |
| `Impersonate iRadDev` **[extras]** | vetting → `impersonate_iRad` | Sends the message as the named known user | no: Twitch | same |
| `Change Stream Title` | vetting → `change_stream_title` | Sets the stream title to `<input> - <user>` | no: Twitch API | same |
| `Do it!` **[extras]** | `play_doit` | Restarts OBS media `do_it_<1-3>.mp4` | no: OBS. Gate (reward and direct call): `kevin_chat_commands_gated` | same |
| `Toggle mute mic on stream` **[extras]** | `_toggle_mic_mute` | Toggles OBS `Mic/Aux`. Posts a teasing chat line if the redeemer is `trickylady`. | no: OBS. Gate: `kevin_chat_commands_gated` | same |
| `Granades!` **[Grenades toggle]** | `RSPhysicsScene.spawn_grenade` | One grenade | yes, `reward_grenade`, `interactions_toggle_grenades` | same |
| `Change streamer colour` **[extras]** | `change_streamer_colour` | Sets OBS filter `Colour Correction` on `Cam-cutout`/`Cam-composite` | no: OBS. Gate: `kevin_chat_commands_gated` | same |
| `Beer Nye!` **[extras]** | `beer_nye_the_science_guy` | Shows and plays `res://local_res/beer-nye.ogv`, hidden again when it finishes | yes, `reward_beer_nye` | same |
| `smoke chirp` **[extras]** | `play_smoke_chirp_sound` | Plays `local_res/smoke-detector-chirp.ogg` | yes, `sfx_commands` (`reward_smoke_chirp`) | same |
| `fart` **[Fart toggle]** | `play_fart` | Plays a random file from `local_res/farts/` | yes, `sfx_commands` (`reward_fart`), `interactions_toggle_fart` | same |
| `Cheer!` **[Cheer toggle]** (configurable: `cheer_reward_title` in `settings.tres`; empty or unset means the default `Cheer!`, `RSCustom.CHEER_REWARD_TITLE`) | `RSCheer.cheer` (forwarded by `RSCustom.cheer`) | Plays `local_res/cheer/applause.mp3` (player `sfx_cheer`, Effects bus via `RSSfx`, 0 dB) and shows five cheerleaders (`local_res/cheer/cheer_girl_*.png`, x from `layout.json`) on CanvasLayer 101 at the bottom of the screen. They rise from below the edge, bounce independently (random height, period, phase) and drop away when the applause ends (~5 s, from the stream length). The group is centered and scaled down to fit narrow screens. Click-through. A redemption during a run is queued (one at most) and plays afterwards; further ones are dropped and logged. | yes, `reward_cheer` | same |
| `Hydration Check` (exact title; not gated) | `RSCustom.hydration_check` → `RSHydration.play` (`RS.hydration`) | The screen fills with water from the bottom (4 s), stays full (2.5 s) and drains (3 s): a waving surface with foam, tint, light and rising bubbles, drawn by `shaders/water_fill.gdshader` on one full-screen rect on CanvasLayer 97, below the goal bar, alerts, slots, roulette and jumpscare. Semi-transparent, no sound, no refraction (the desktop behind the overlay can't be read). Click-through. One run at a time (its own `RSEffects.Queue`): two redemptions can wait, further ones are dropped with a warning. A custom media item named `Hydration Check` plays together with the water. | yes, `reward_hydration`, `hydration_stop` (nodes and shader parameters, no pixels), `custom_media_playback` | same |
| exactly the name of a custom media item (M5; config window "Custom sounds & videos") | `RSCustomMediaPlayer.play_reward` (only when no built-in, Cheer! or open Kevin title matched) | Plays the streamer's own sound (Effects bus) or `.ogv` video (overlay layer, aspect-fit) from the media folder (`custom_media/` in the data folder); a missing or damaged file plays nothing (warning line) | yes, `custom_media_playback` | same |
| any other title | none | Ignored silently | n/a | |

### 2b. Other EventSub notifications

| Event | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| `channel.follow` (unless the relay owns follows, see "Source" below) | `RSCustom.on_followed` → `show_event_alert(&"follow")` + `destructibles_names(username)` | Green "<name> just followed!" banner at the top with the discord sfx, gone after ~3.6 s (see the follow/raid/sub alert in §4). It shows even with "Names on screen" off and is gated by the "Follow / raid / sub alerts" toggle. The follower's name also drops as physics text when names are on. Each step (received, `on_followed`, `show_event_alert`, any skip or slot eviction, banner added, sfx play call with the `event_alert` player's `playing` state or the sfx skip, `destructibles_names` call) logs one info line naming the user (never ids) via the `RSTwitcher`, `RSCustom` and `RSEventAlerts` loggers (on in `project.godot`). | alert: yes, `event_alerts`; trace: `follow_alert_logging`. Names: partial, `eventsub_follow_raid_cheer_sub` checks dispatch with names disabled; text rendering isn't headless-testable (see names). | same |
| `channel.raid` (unless the relay owns raids, see "Source" below) | `RSCustom.on_raided` → `show_event_alert(&"raid")` + `destructibles_names(raider, viewers)` | Orange "<raider> is raiding with N viewers!" banner + discord sfx (as for follow). One name per raiding viewer when names are on. | alert: yes, `event_alerts`. Names: partial (as above) | same |
| `channel.cheer` (only when the relay is **not** configured, see `RSMain.cheer_source`) | `RSCustom.on_cheered` | Cheerer's name, `clamp(bits/100, 1, 20)` copies. Anonymous cheers do nothing. | partial (as above) | same |
| `channel.subscribe` (unless the relay owns subs, see "Source" below) | `RSCustom.on_subscribed` → `show_event_alert(&"sub")`, and `RSSummaryMng._on_subscribed` | Purple "<name> subscribed at Tier N!" (or "<name> got a gifted Tier N sub!") banner + discord sfx (as for follow). A gift-sub bomb shows at most 4 banners at once (newest replace oldest) and plays the sfx once. No falling names. Recorded in the summary. | yes, `event_alerts` and `event_alerts_gift_bomb` (alert) and `eventsub_follow_raid_cheer_sub` (summary tracks the user) | same |
| `channel.subscription.gift` (gift batch), `channel.subscription.message` (resub) | `RSTwitcher.sub_gifted` / `resubscribed` → `RSMain._route_sub_raid` → `RS.sub_gifted` / `RS.resubscribed` | Routed and deduped like subs, but **no alert and no summary count**, as before (a gifted sub's alert comes from each recipient's `channel.subscribe`). | yes, `relay_sub_raid` (`gift_resub_no_alert`) | same |
| First chat message of the session **[extras]** | `RSCustom.on_first_session_message` | Only if OBS reports the stream is live: refresh the user's colour, drop their name, queue an auto shoutout | no: needs OBS and Twitch | same |
| EventSub payload parsing | `classes/RSTwitchEventData.gd:create_from_event_body` | Fields map correctly for every type | yes, `event_payload_parse` | same |

Source: follows are routed by `RSMain` (`RSMain.follow_source()`). Both
EventSub through `RSTwitcher.on_event` and the nivek relay's `follow` events
stay wired to the router, which passes each follow on from the source that
owns follows at that moment and drops the other source's copy
(`RSMain.follow_routed` / `follow_dropped`, debug log only).
`RSCustom.on_followed` binds only to the router's `RS.followed`, so nothing
needs re-pointing when the relay comes up, drops or the device token changes.
Subs (gifted recipients included), gift batches, resubs and raids are routed
the same way, per kind (`RSMain.sub_raid_source(kind)`, `_route_sub_raid`):
the relay owns a kind while it is connected, `ready` and nivek's latest
`enabled_subscription_types` lists that kind's type (`channel.subscribe`,
`channel.subscription.gift`, `channel.subscription.message`, `channel.raid`;
`RSNivekRelay.handles_subscription`), else Twitcher. `RSCustom` and
`RSSummaryMng` bind only to `RS.subscribed` / `RS.raided`; nothing listens to
`RS.sub_gifted` / `RS.resubscribed` for an alert. With only a device token
(no Twitch application) nivek confirms the types it subscribed, so all seven
kinds (cheer, redemption, follow, sub, gift batch, resub, raid) come from the
relay. Cheers and channel-point redemptions bind to one source only
(`cheer_source` / `redemption_source`), so Twitcher's copy is never seen
while the relay is configured.

Repeated events and the switch between sources (`RSMain._route_sub_raid`):
- A relay copy whose envelope id (the EventSub message id) was seen before is
  dropped (`sub_raid_id_dupes`); two real events have two ids, so two gifted
  subs to one viewer or one raider twice both show.
- Twitcher and nivek get different message ids for one event (separate
  EventSub subscriptions), so their copies are paired on content only:
  `RSMain.sub_raid_dedupe_key` (kind, viewer or raider (id, else login,
  else name; "anonymous" for an anonymous gift), plus tier and `is_gift`
  (sub), tier and `total` (gift batch), tier and `cumulative_months`
  (resub), `viewers` (raid)). A copy pairs only with the oldest unpaired copy
  of the same key from the **other** source in the last 60 s
  (`SUB_RAID_DEDUPE_WINDOW_MS`, at most 512), never with copies from its own
  source. Paired with a copy that was passed on: dropped
  (`sub_raid_cross_dupes`). Paired with one that was dropped: passed on
  (`sub_raid_rescued` when not the owner), Twitcher's copy if the relay's is
  replayed or stale. No pair: the owner's live copy is passed on, anything
  else is dropped and remembered (`sub_raid_dropped`), and passed on once if
  the kind moves to its source and the other source never delivered it
  (`sub_raid_handed_over`).
- Relay copies are live-only: replayed (pre-`ready` backlog, or flagged
  replay/backfill) or more than 60 s older than the newest relay event
  (`RSCustom.sub_raid_stale_reason`) are never passed on (`sub_raid_refused`),
  so Start never shows a wall of old alerts (Twitcher never showed what
  happened while the overlay was closed either).
- Left over: if Twitcher misses its copy of an event the relay delivered, and
  within 60 s the kind moves to Twitcher and Twitcher sends a real event with
  the same key, that one is dropped.

Streamer identity: newer nivek names the streamer in its ready frame
(`broadcaster_user_id`, `broadcaster_user_login`;
`RSNivekRelay.parse_broadcaster_identity`, `broadcaster_identity_received`).
`RSMain.apply_relay_identity` fills a blank `broadcaster_id` (and a blank
`broadcaster_name` with it) and saves, like the Twitcher sign-in
(`RSTwitcher.ensure_broadcaster_id`); a saved value is never replaced, and
the name is never filled next to a different saved id
(`RSMain.fill_blank_broadcaster`). Missing, empty or invalid fields (older
nivek, failed lookup) change nothing and leave the connection alone. Logs the
login only. Smoke: `relay_identity`.

The relay owns follows only while it is configured (device token and relay
URL), connected and caught up (`ready`), and nivek's latest set on that
connection lists `channel.follow` in `enabled_subscription_types` (nivek
PR #315; `RSNivekRelay.handles_follows`; nivek needs the broadcaster's
`moderator:read:followers`): from the ready frame, or from a live
`{"type":"subscriptions","enabled_subscription_types":[...]}` frame that nivek
sends whenever the set changes mid-stream (a revocation, webhook verification
completing, its startup reconciliation finishing). Each frame is the complete
set and replaces the stored one at once, so a revocation hands follows back
to Twitcher and a new confirmation hands them to the relay from the next
follow on; it touches no seq, cursor or replay state. A `subscriptions` frame
before `ready` is stored but ownership still waits for `ready`; a ready frame
without the field keeps that set; a `subscriptions` frame without an array is
ignored (`subscriptions_invalid`). Otherwise Twitcher owns follows: before
`ready`, after the socket closes or the relay restarts (the set is cleared),
with no relay configured, when nivek leaves `channel.follow` out (e.g. a 403
because the broadcaster never granted the scope), and with an older nivek
(e.g. dbbad0e) that sends no `enabled_subscription_types` at all. At `ready`
and on each `subscriptions` frame the relay logs one line naming the source of
follows. The scope belongs to nivek's Twitch authorization of the
broadcaster: the overlay's own Twitcher sign-in, client ID, client secret,
`broadcaster_id` and OAuth files are unchanged.

Around an ownership switch both sources can deliver the same follow. The
router pairs the two copies (`RSMain._route_follow`, `follow_dedupe_key`:
`follow:<user>:<followed_at>`, Twitch's timestamp passed through verbatim by
both sources, so two follows never share a key; `follow:<user>` without it;
user = id, else login, else display name): each copy pairs with the oldest
not-yet-paired copy of the same key from the **other** source seen in the last
60 s (`FOLLOW_DEDUPE_WINDOW_MS`, at most 512 remembered). If that copy was
passed on, this one is dropped (`follow_cross_dupes`). If it was dropped and
never passed on (the other source was not the owner, or it was the relay's
replayed pre-ready backlog), this one is passed on, as Twitcher's copy when
there is one (`follow_rescued` when passed on by the non-owner), so a follow
that reached nivek while the relay was reconnecting is shown once from
Twitcher even when `ready` moved follows to the relay first. A copy dropped
as non-owner is passed on once if follows move to its source within the 60 s
and the other source never delivered it (`RSMain._hand_over_follows`,
`follow_handed_over`; never the relay's replayed backlog), and stays
remembered as delivered so the other source's late copy is dropped. When the
relay owns follows and its copy pairs with Twitcher's waiting copy but would
be refused (replayed / flagged backfill, or stale; see below), Twitcher's
live copy is passed on instead, carrying the relay envelope id so that id is
still recorded (`follow_swapped`); it stays remembered as delivered, so one
more relay copy of that follow inside the window is dropped. In the reverse
order (the relay owns follows and its replayed / stale copy arrives before
Twitcher's), the relay copy is passed on so `RSCustom` records its id (and
refuses it), but it is remembered as not delivered: Twitcher's later copy
pairs with it and is passed on (`follow_rescued`), then remembered as
delivered so one more relay copy inside the window is dropped. Copies from the
same source never pair.

Relay follows are live-only for alerts, like redemptions (2a; checked first;
the direct-Twitch path is never refused):

- A repeated relay event id shows nothing: one "duplicate id … skipped" line,
  `RSCustom.follow_duplicates`. The ids are in `RSCustom.follow_seen` (last
  256, own set, keyed `follow:` + id) and saved to the paid ledger (`"seen"` →
  `"follow"`) before the alert, so the check survives a restart.
- The reconnect backlog (before `ready`) is never shown from the relay: the
  router drops it, because Twitcher owned follows until `ready`. The relay's
  cursor still moves past it.
- A flagged replay/backfill or a stale one (live, more than 60 s,
  `RSCustom.FOLLOW_MAX_AGE_S`, older than the newest relay event) shows no
  alert and drops no name: one info line with the reason,
  `RSCustom.follow_skipped` (`RSCustom.follow_stale_reason`). So a long gap
  (nivek doesn't collapse follow-bot waves) never ends in a wall of old
  alerts at Start. Follows aren't counted in the summary on either path.
- Outage: when the relay disconnects or its token is rejected, follows fall
  back to Twitcher at once and go back to the relay at the next `ready` that
  confirms `channel.follow`.

### 2c. Chat commands: nivek `command` frames (`RSCustom.on_relay_command`)

nivek's bot reads chat, matches the command, resolves its aliases, applies the
cooldowns and sends `{"type":"command","command":"b","args":["20"],...}` over
the relay (nivek `docs/OVERLAY_RELAY.md`, "Chat commands").
`RSNivekRelay.command_parse` checks the frame and `command_received` hands it
to `RSCustom.on_relay_command`, which looks the canonical name up in
`RSCustom.relay_commands` and calls the handler with
`(user_login, TwitchCommandInfo, args)`. The handlers parse and clamp the
arguments and check their own toggles.

- Live only. The frame has no `seq` and no `id`: it never moves the cursor, is
  never acked, deduped or replayed. A command sent while the overlay is not
  connected is lost.
- **A device token is required**: without the relay there are no chat commands
  (except `!help`), even with Twitch signed in.
- An unknown command is ignored (`relay_commands_unknown`); so is a malformed
  frame (no `command`, or a field of the wrong type; `commands_invalid`).
- Twitcher runs none of these. After it connects, `RSCustom.add_commands`
  lists the commands with it (`TwitchCommand` nodes bound to a no-op) only so
  `!help`, which Twitcher still answers, and the summary's command counts keep
  working.
- Posting to chat and Twitch lookups still go through Twitcher. While it is
  not connected, `!add_me`, `!whostream` and `!n` by a viewer who isn't a known
  user do nothing, and the other commands run without their chat line.
- `!slots`, `!roulette` and `!goal` are not `command` frames; they arrive as
  their own events (2d).

Smoke: `relay_commands_dispatch`, `relay_commands_ignored`,
`relay_commands_cursor`, `relay_commands_no_double_fire`. Rows marked
**[extras]** refuse while `kevin_channel_extras` is off. Gate checks:
`kevin_chat_commands_gated` (off: silent, not listed; on: listed, chat lines
reach `RSCustom.chat_hook` and OBS actions `RSCustom.obs_hook`) and
`kevin_extras_generic_commands` (generic commands with the extras off).

| Command (aliases) | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| `!add_me` | `RSUserMng._on_user_request_add` | Adds the chatter to known users | no: Twitch API lookup | same |
| `!discord` | `RSCustom.discord` → `discord_reply` | Plays the discord sfx and posts "Join Discord: <link>", the link being `RSSettings.discord_url` ("Discord invite" in the config window; default `https://discord.gg/4YhKaHkcMb`, the link that used to be hard-coded, also for a `settings.tres` saved before the setting existed). Surrounding spaces are trimmed. Blank turns the command off: no chat reply, no sound. | yes, `discord_command` (default, configured, padded, blank; the reply goes to `RSCustom.chat_hook` instead of Twitch chat) | same |
| `!c_source` **[extras]** | `c_source` | Plays `sfx_scissors.ogg` and posts a link | off: `kevin_chat_commands_gated`. On: no, the sfx isn't in `local_res` (loaded from the user data dir). | same |
| `!knock` | `knock` | Plays `local_res/knock.mp3` | yes, `sfx_commands`, `kevin_extras_generic_commands` | same |
| `!pandano` **[extras]** | `pandano` | Restarts OBS media `Panda_no` | gate only: `kevin_chat_commands_gated` (no OBS) | same |
| `!whostream` | `whostream` | Posts which known users are live | no: Twitch API | same |
| `!d` | `play_discord_notification` | Plays the `sfx/discord` player (Effects bus) | yes, `sfx_commands` (`d`) | same |
| `!quack` | `RS.play_sfx.bind("quack")` | Plays `sfx_quack_01/02.ogg` | yes, `sfx_commands` (`quack`) | same |
| `!toggle_music` **[extras]** | `toggle_music` | Toggles mute on OBS input `Mozilla` (teasing line for `gingerc4t`) | gate only: `kevin_chat_commands_gated` (no OBS) | same |
| `!mika`, `!scawy`, `!irad` **[extras]** | `play_mika_system_of_a_down`, `play_scawy_dunkaccino`, `play_irad_being_irad` | Post chat. `!mika`/`!scawy` also play an sfx from the user data dir. | `kevin_chat_commands_gated`: all three silent with the extras off; `!irad` (chat only) checked with them on, also as a relay frame (`relay_commands_dispatch`). `!mika`/`!scawy` with the extras on: no, the sfx aren't in `local_res` | same |
| `!beginning`, `!yippee`, `!twist_it` | `play_beginning`, `play_yippee`, `play_twist_it` | Play an sfx | no: the files (`sfx_jacob_zuma_*`, `sfx_yippee.ogg`, `twist-it/dick-twist.mp3`) aren't in `local_res`. They come from `<data_dir>/sfx/`, which a clean test dir doesn't have. | same |
| `!fart` **[Fart toggle]** | `chat_fart` → `play_fart` | Random fart; refused while the Fart toggle is off | yes, `sfx_commands` (`fart`), `interactions_toggle_fart` | same |
| `!b [n]` **[Beans toggle]** | `chat_beans` → `spawn_fake_beans` | Refused while the Beans toggle is off. n cans (1 by default; if n > 100, a random 50–100). **[extras]** Named presets: `temptic`, `giganzo`, `jake`, `anihan`, `vex`, `mrwho`. Most of these post chat; `temptic` also triggers zero-G. With the extras off a preset does nothing. | yes, `cmd_fake_beans` and `kevin_extras_generic_commands` (numeric); presets: refused with the extras off (`kevin_chat_commands_gated`), not run with them on (the images aren't in `local_res`) | same |
| `!n` | `add_name_to_scene` | The chatter's name as physics text | no: text rendering (see names) | same |
| `!shake` | `shake_bodies` | 10 random impulses over 0.5 s | yes, `cmd_shake` | same |
| `!snow` | `let_it_snow` | The `manadono_snow` shader overlay shows for 10 s. **[extras]** Posts a line naming Manadono first. | yes, `kevin_extras_generic_commands` (snow, no line with the extras off) and `kevin_chat_commands_gated` (line with them on) | same |
| `!laser [angle]` | `laser` | See menu laser | yes, via `menu_laser` (same function) | same |
| `!nuke` | `nuke` | See menu nuke | yes, via `menu_nuke` (same function) | same |
| `!zerog [secs]` (`0g`) | `zero_g` | Gravity 0 for 1–180 s (default 30) | yes, `cmd_zero_g` | same |
| `!g [n]` (`grenade`, `granade`, `grandma`, `grenades`) | `spawn_grenade` | n grenades, n wrapped to 0–5 (69 allowed) | yes, via `menu_grenade` (same spawn) | same |
| TTS commands | none registered; `RSCustom.parse_tts_command` is kept but not called | n/a | n/a | `DisplayServer.tts_*` is OS-dependent |

Chat text triggers in `RSCustom.on_chat` (any chat message):
- A message not starting with `!` → `add_notification_scene`. Generic, always on.
- **[extras]** A message containing `kiwi` → opens a hardcoded Discord CDN
  image in the browser.
- **[extras]** `theyagich` saying `wb!` → `yag_welcome_back`: 10× beans, then TTS.
- **[extras]** A message containing `dawdle` → 10× small "dawdle" names.

With the extras on, these aren't headless-tested (`kiwi` opens a browser,
`wb!` looks up `theyagich` through the Twitch API, `dawdle` renders names).
`kevin_extras_off` checks that `wb!` does nothing with the extras off. The
notification itself is covered by `chat_notification`.

### 2d. nivek relay events (`classes/RSNivekRelay.gd`)

Websocket to `NIVEK_RELAY_URL` (default
`wss://peanutbudderbot.com/api/overlay/connect`). Sends
`hello {token, since}`, replays events after the cursor, then gets `ready`.

| Event kind | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| `cheer` | `_handle_event` → `cheered` → `RSCustom.on_cheered` (only when the relay is enabled, via `RSMain.cheer_source`) | Same as the EventSub cheer, with durable replay | partial: cursor and frame parsing are covered by `relay_ready_and_cursor`. The names output isn't renderable headless. | same |
| `power_up` `A mullion beanz` **[opt-in: "A mullion beanz" toggle]** | `RSCustom.on_power_up` | 11 × 69 fake beans (capped at 2500 bodies). Own toggle (`mullion_beanz_power_up_enabled`, default off), not a Kevin extra. | gate only: `interactions_toggle_mullion_beanz` (entry probed); the spawn itself is too heavy for the 60 s budget and is covered by `cmd_fake_beans`. | same |
| `power_up` `jumpscare` **[opt-in: Jumpscare toggle]** | `on_power_up` → `jumpscare_woman` | Behind the Jumpscare toggle (`jumpscare_enabled`, default off, shared with the `jumpscare_woman` SKU), not a Kevin extra. Scream starts, then after 0.05 s the scary face covers the screen (CanvasLayer 128). Both cut after 1 s. Paid jumpscares (this power-up and the `jumpscare_woman` SKU) share one queue (`RSCustom.jumpscare_queue`): a purchase while one is showing waits and plays after it hides, with a 0.3 s gap (`JUMPSCARE_GAP_S`), so the two never overlap. The queue cap of 5 (`JUMPSCARE_QUEUE_CAP`) applies to cosmetic triggers only: a paid scare past it is still queued, never dropped (info log, `jumpscare_queue.over_cap`), so every scare bought plays, ~1.35 s apart. Waiting scares are saved in the paid ledger (`user://paid_effects.json`, see "Paid ledger file" below) and survive a quit or crash: at the next Start they are put back into the queue in their old order and play. A restored scare plays even if the Jumpscare toggle (`jumpscare_enabled`) was turned off since (the purchase was accepted while it was on). A scare leaves the file when it starts, so one that crashes the app is not replayed at every launch. A scare that never returns is abandoned after 10 s (`jumpscare_queue.timeouts`); its abort hook (`RSCustom.abort_jumpscare`, warning, `jumpscare_aborts`) then stops the scream and hides the face so the next queued scare plays, and a generation counter keeps the abandoned scare's coroutine from re-showing the face or hiding a newer scare when it resumes. No age limit: a replayed purchase still plays. A direct call while showing is still ignored. | yes, `relay_power_up_jumpscare`, `paid_jumpscare_queue`, `paid_over_cap_kept`, `paid_ledger_restart`, `watchdog_abort_jumpscare`, `interactions_toggle_jumpscare` | Linux: the audio device is primed at boot (`_prime_jumpscare`) to avoid a ~200 ms first-sound lag. Windows: same code. |
| `extension` `beans` / `test_beans` | `RSCustom.on_extension_interaction` | 69 fake beans (`RSCustom.EXTENSION_BEANS`, same as `!b 69`). Generic Bits catalog, works with `kevin_channel_extras` off; behind the Beans toggle (default on). `test_beans` is the existing "In Development" console product. | yes, `relay_extension_test_beans`, `extension_sku_extras_off`, `interactions_toggle_beans` | same |
| `extension` `grenades` | `on_extension_interaction` → `spawn_grenade` | 5 grenades (`RSCustom.EXTENSION_GRENADES`), 4 s fuse then boom. Generic Bits catalog. The physics scene caps live grenades at 69 (`MAX_GRANADES`): grenades over that cap are not spawned, but the purchase still counts and is credited. | yes, `extension_sku_extras_off` | same |
| `power_up` `Turn Stream Off` **[opt-in: "\"Turn Stream Off\" Power-up" toggle]** | `on_power_up` → `turn_stream_off` → `RSAlertOverlay.initialize_stop_streaming` | Turn Stream Off (see below): the 10 s countdown banner naming the redeemer (fallback "A viewer") "because they redeemed the Turn Stream Off Power-up.", no cancel, then OBS `StopStream`. Wired like the other Power-ups (`power_up_effects`); there is no Extension SKU for it. Title matched exactly (`RSCustom.TURN_STREAM_OFF_POWER_UP`, case-sensitive, untrimmed). Fresh live events only (`RSCustom.turn_stream_off_stale_reason`). The event time is the envelope `ts` (nivek's stored `created_at`, the same value live and on replay; the payload has no `created_at`). Refused when replayed with the reconnect backlog (before `ready`), flagged replay/backfill, without a usable `ts`, more than 60 s older than the newest relay event, more than 60 s old by the local clock, or more than 300 s in the future (a payload `created_at`, if nivek ever sends one, is used instead and must parse). Deduped by EventSub message id (`paid_seen`). | yes, `turn_stream_off_alert` (bar shown without cancel, 10 s, cancelled in code before the OBS call), `turn_stream_off_power_up_stop_stream`, `turn_stream_off_power_up_extras_off`, `turn_stream_off_replay_stale_skipped`, `turn_stream_off_no_extension_sku`, `turn_stream_off_off_no_obs`, `turn_stream_off_overlap_one_countdown` | same |
| `extension` `jumpscare_woman` | `on_extension_interaction` → `jumpscare_woman` | As above (same queue as the power-up). Generic Bits catalog, works with `kevin_channel_extras` off; behind the Jumpscare toggle (`jumpscare_enabled`, default **off**, the same toggle as the `jumpscare` Power-up). | yes, `relay_extension_jumpscare_woman`, `paid_jumpscare_queue`, `extension_sku_extras_off`, `interactions_toggle_jumpscare` | same |
| `slots` | `_handle_event` → `slots_spun` → `RSSlots.on_slots_spun` → `slots_spin` | Slot machine widget in the top-right corner showing a spin nivek has already decided and paid (nivek PR #287). See "Slot machine widget" in §4. Invalid, duplicate (`spin_id`), stale (> 30 s; live spins judged by server timestamps only, replayed ones held until `ready`) spins and spins while the widget is off are dropped and logged. The cursor always advances. | yes, `slots_win`, `slots_lose`, `slots_dedupe`, `slots_stale`, `slots_queue`, `slots_disabled`, `slots_malformed`, `slots_cursor` | same |
| `roulette` | `_handle_event` → `roulette_spun` → `RSRoulette.on_roulette_spun` → `roulette_spin` | Roulette wheel widget on the right edge showing a spin nivek has already decided and paid. Payload `{spin_id, user, bet_type, bet_value, pocket, color, result, bet, payout, new_balance, unit_name, created_at}`. See "Roulette wheel widget" in §4. Invalid (no `spin_id`, pocket not a whole number 0..36, result not `win`/`loss`), duplicate (`spin_id`), stale (> 30 s, same rules as slots; replayed ones held until `ready`) spins and spins while the widget is off are dropped and logged; other fields are clamped (colour from the pocket, unknown `bet_type` blank, negative amounts 0). A non-object payload is ignored. The cursor always advances. | yes, `roulette_lands`, `roulette_dedupe`, `roulette_queue`, `roulette_stale`, `roulette_disabled`, `roulette_malformed` | same |
| `redemption` | `_handle_event` → `channel_points_redeemed` → `RSCustom.on_channel_points_redeemed` and `RSSummaryMng._on_channel_points_redeemed` (only when the relay is enabled, via `RSMain.redemption_source`) | Same as the EventSub channel-point reward (2a), but live-only for effects: a replayed (made while the overlay was closed, or flagged replay/backfill) or stale (> 60 s older than the newest relay event) redemption runs nothing and a repeated id runs nothing (persisted in the paid ledger); the redeem counts still count a replayed one once (see 2a). No live redemptions while the relay is configured but disconnected or rejected (see 2a, "Outage"). nivek's flat payload (`user_id`, `user_login`, `user_name`, `reward_id`, `reward_title`, `reward_cost`, `user_input`, `status`) is rebuilt into the Twitch body shape (`RSNivekRelay.redemption_event_body`), so the event matches the Twitch one; there is no reward prompt and the envelope `ts` stands in for `redeemed_at`. Missing, null or wrongly typed fields read `""` / 0; a non-object payload is ignored with a warning. The cursor always advances, also past a skipped one. | yes, `relay_redemption` (source selection and rebind, exact nivek shape, same fields as the Twitch path, run and counted once, no double firing, missing fields, replayed / flagged / stale skipped but counted once, id dedupe across a restart, Twitch fallback) | same |
| `follow` | `_handle_event` → `follow_event_body` (nivek's flat payload rebuilt as the Twitch body) → `followed` → `RSMain._route_follow` → `RSCustom.on_followed` (only while the relay owns follows: `enabled_subscription_types` from the ready frame or a later `subscriptions` frame lists `channel.follow`, `RSMain.follow_source()`; otherwise Twitcher's copy is used and this one dropped; the two copies of one follow are paired, 2b) | Same as the EventSub follow (2b), but live-only for alerts: the pre-ready backlog is dropped by the router; duplicate ids, flagged replay and stale (> 60 s) ones show nothing (2b). A payload that is not an object or names nobody (no `user_login` / `user_name`) is dropped with a warning (`follow_invalid`); other missing or wrongly typed fields read `""`. | yes, `relay_follow`, `relay_follow_gating` (all types / only `channel.follow` / without it / field absent / close and reconnect), `relay_subscriptions_frame`, `relay_follow_handover`, `relay_follow_key` | same |
| `subscribe`, `sub_gift`, `resub`, `raid` | `_handle_event` → `sub_raid_event_body` (nivek's flat payload rebuilt as the Twitch body) → `subscribed` / `sub_gifted` / `resubscribed` / `raided` → `RSMain._route_sub_raid` → `RS.subscribed` / `RS.raided` (`RSCustom.on_subscribed` / `on_raided`, `RSSummaryMng`) and `RS.sub_gifted` / `RS.resubscribed` (no consumer) | Same as the EventSub sub and raid (2b): sub and raid alerts and summary counts; gift batch and resub routed with no alert, as on the Twitcher path. Only while the relay owns the kind (2b, "Source"), live-only, deduped on the envelope id and paired with Twitcher's copy. A payload that is not an object or names nobody (raid: no raider name; gift batch: no gifter name unless anonymous) is dropped with a warning (`sub_raid_invalid`); other missing or wrongly typed fields read `""` / 0. The cursor still advances. | yes, `relay_sub_raid`, `relay_follow`, `relay_follow_gating` | same |
| old durable `command` event, any unknown kind (chat commands are `command` frames, 2c) | `_handle_event` | Ignored (unknown kinds are logged). The cursor still advances. | yes, `relay_ready_and_cursor`, `slots_cursor`, `relay_unknown_kinds` (several unknown kinds and data shapes, live and replayed: no signal, no widget, no error) | same |
| Paid-event dedupe (`power_up`, `extension`, `cheer`) | `_handle_event` puts the envelope `id`/`seq` on `RSTwitchEventData.relay_event_id`/`relay_seq` → `RSCustom.on_power_up` / `on_extension_interaction` / `on_cheered` check `RSCustom.paid_seen` (power-ups, SKUs) or `RSCustom.cheer_seen` (cheers) first | A second event with the same kind and `id` (EventSub message id for power-ups and cheers, Bits transaction id for SKUs) logs one "duplicate id … skipped" line and doesn't run (`RSCustom.paid_duplicates`, all three kinds). An empty id (e.g. the direct-Twitch cheer path) is never deduped. The last 256 ids are remembered per set (`RSEffects.PAID_SEEN_CAP`): cheers have their own set, so a busy cheer stream can't evict power-up or SKU ids. A new paid id is saved to the paid ledger (`user://paid_effects.json`) before its effect runs, so an event nivek re-delivers after a crash (the relay cursor is saved after the event is handled) is skipped as a duplicate instead of running twice. Relay channel-point redemptions are deduped the same way in their own set (`RSCustom.redemption_seen`, `redemption_duplicates`, see 2a); the direct-Twitch path isn't (twitcher drops repeated EventSub ids). `RSSummaryMng._on_cheered` counts a relay cheer's bits once per envelope id (`cheer_duplicates`); the counted ids are saved with the summary. | yes, `paid_dedupe`, `paid_dedupe_cheer`, `paid_ledger_restart`, `summary_cheer_dedupe` | same |
| Paid ledger file | `RSCustom._load_paid_ledger` / `_save_paid_ledger` (`RSPaidLedger.read_file` / `write_file`) | `user://paid_effects.json` (JSON, next to the relay cursor, never in `settings.tres`) holds the seen paid, cheer, relay redemption and relay follow ids (`"seen"`: `"paid"`, `"cheer"`, `"redemption"`, `"follow"`; a file from before `"redemption"` or `"follow"` loads with none of them, still version 1) and the paid scares still waiting in `jumpscare_queue`. Read once at Start, before the relay connects; written when a paid, redemption or follow id is recorded (before its effect runs), when one is released, and on every `jumpscare_queue` change. Written to `….json.tmp` and renamed over it (same Windows remove-then-rename fallback as the cursor); a complete tmp (parses as a JSON object) wins over the main file. A missing file reads as empty. A main file that exists but can't be opened or parsed (and no complete tmp was used) reads as empty and is first renamed to `paid_effects.json.bad` (or `.bad.1`, `.bad.2`, ... if that exists; an existing `.bad` is never overwritten), with a warning naming the new file, so the next save doesn't write over the saved ids and waiting scares. If it can't be moved (no free name, or the rename fails, e.g. the file is locked on Windows) that is logged and no ledger is written for the rest of the session (`RSCustom._paid_ledger_save_blocked`; dedupe still works in memory), so its saved ids are never replaced. | yes, `paid_ledger_file`, `paid_ledger_bad_preserved`, `paid_ledger_save_blocked`, `paid_ledger_restart` | Windows: the remove-then-rename fallback isn't exercised on Linux; the unopenable-file case is tested on Linux/macOS only. |
| Cursor skip | `_handle_event` | With `seq` > 0: a seq at or below the highest seq already seen on this connection is a re-sent frame and is skipped. Before `ready` (replay), a seq at or below the cursor (> 0) was already handled and is skipped. Both log an info line (`events_skipped`), no emit, the cursor doesn't move. After `ready`, a seq at or below the cursor can only be a live event from a server that is behind (DB restore, other nivek): it logs a warning, resets the cursor to that seq (`cursor_resets`) and is delivered. With no cursor or no seq nothing is skipped except a re-sent frame. | yes, `relay_cursor_skip`, `relay_cursor_ahead` | same |
| Cursor file | `_persist_cursor` / `_load_cursor` (`write_cursor_file` / `read_cursor_file`) | `user://nivek_relay_cursor.txt` holds `"<seq>\n"`, written to `….txt.tmp` and renamed over it (on Windows, if the rename fails, the old file is removed and the rename retried). Loading uses the main file; if it is missing or invalid, a complete tmp (ends with a newline) is used; a complete tmp larger than the main wins. A leftover tmp is folded back into the main file at load. | yes, `relay_cursor_tmp` | Windows: the remove-then-rename fallback isn't exercised on Linux. |
| Effect cooldown and queue policy (`RSEffects`) | `RSEffects.run` (rewards, power-ups, SKUs; never chat commands) | `Entry.cooldown_s` (0 on every shipped entry, refused on paid entries): a trigger within that many seconds of the last accepted one (run or queued, i.e. measured from the start) is skipped with an info log (`Entry.cooldown_skips`). `run()` returns a `RunResult` (`STARTED`, `QUEUED`, `ON_COOLDOWN`, `DROPPED`). Opt-in FIFO (`RSEffects.Queue` via `use_queue`; among rewards, Power-ups and SKUs only the paid jumpscares and `Hydration Check` use it): one run at a time, awaited to the end with a watchdog (`watchdog_s`, 10 s; abandoned runs counted in `timeouts`; an entry's optional abort hook, `Entry.abort` via `set_abort`, is called only then, with a warning, `aborts`), a cap on waiting cosmetic triggers (the newest dropped with a warning, `dropped`, `last_dropped_desc`; paid triggers are never dropped and queue past the cap, `over_cap`), a gap between runs, and an optional `max_age_s` measured from enqueue (`stale`), refused on paid entries (power-up and SKU tables). The queue writes nothing itself: `RSCustom` saves the waiting paid triggers in the paid ledger and restores them at Start; cosmetic triggers are not saved. Cheer!, slots, event alerts and nuke keep their own logic. | yes, `effect_cooldown`, `effect_fifo_policy`, `paid_over_cap_kept`, `effect_queue_watchdog`, `watchdog_abort_jumpscare`, `paid_cooldown_refused` | same |
| `ready` | `_on_message` | `is_ready()` becomes true. The config window shows "Connected." when the token comes from settings. | yes, `relay_ready_and_cursor` | same |
| Connection, replay, reconnect | `start`, `_on_open`, `_on_closed`, `restart` | hello sent, events replayed after `user://nivek_relay_cursor.txt`, auto-reconnect | no: network | same |

### Twitch Extension Bits catalog (M4)

The public Bits products of the Twitch Extension, by SKU
(`RSCustom.GENERIC_EXTENSION_SKUS`, built in `RSCustom._build_effects()`,
table `extension_effects`). All of them are generic: the table's default gate
is none, so none needs `kevin_channel_extras`. Each SKU is behind its
Interactions toggle (`RSCustom.GENERIC_EXTENSION_SKU_GATES`): `beans` /
`test_beans` the Beans toggle and `grenades` the Grenades toggle (both on by
default, so they work out of the box), `jumpscare_woman` the Jumpscare toggle
(off by default; it also gates the `jumpscare` Power-up). Each one is:

- paid: deduped by the relay event id (the Bits transaction id) in
  `RSCustom.paid_seen`, saved to `user://paid_effects.json` before the effect
  runs, so one purchase runs once, also across a crash; never skipped by a
  cooldown or an age limit, also when replayed after a restart;
- credited through `RSThanks` as `A viewer unleashed <label>!` when its effect
  starts (labels never say buy / spend / purchase / donate, and no banner shows
  the Bits amount);
- a scare runs through the paid jumpscare queue (`RSCustom.jumpscare_queue`,
  shared with the `jumpscare` Power-up), so paid scares wait their turn instead
  of being swallowed; past the queue cap of 5 they still queue (never
  dropped), and waiting scares are saved and played after a quit or crash.

| SKU | Effect | Banner label | Suggested Bits |
|---|---|---|---|
| `beans` | 69 fake beans (`!b 69`) | `beans` | 30 |
| `test_beans` | same as `beans` (the existing "In Development" test product, kept as an alias) | `beans` | 30 |
| `grenades` | 5 grenades (live total capped at 69) | `grenades` | 40 |
| `jumpscare_woman` | scary face + scream, 1 s, through the paid jumpscare queue | `a jumpscare` | 50 |

- Prices are set on the products in the Twitch developer console, not in the
  overlay; the column is the suggested 30-50 Bits product list (about
  $0.30-$0.50). SKU strings must match the console products exactly; an
  unknown SKU is logged as unmapped and does nothing.
- Not in the catalog, on purpose: Turn Stream Off (Power-up only, never an
  Extension SKU); the snow (`!snow` names another channel in chat and ignores a
  trigger while snowing); the nuke (busy for ~10 s after each nuke, so a paid
  one could be swallowed); zero-G and the laser (a second trigger cuts the
  running one short); the `A mullion beanz` and `jumpscare` Power-ups (own
  toggles, not catalog SKUs).
- A channel-specific product goes in `extension_effects` with gate
  `RSEffects.GATE_KEVIN`; anything outside the catalog without that gate fails
  the smoke check `extension_catalog_generic`.
- Smoke: `extension_catalog_generic`, `extension_sku_extras_off`,
  `kevin_extras_gated_skus` (also required by `tests/verify_isolation.sh`).
- M5 still applies: the jumpscare image and scream and the bean/grenade art
  and sounds are part of the `local_res/` copyright audit.

## 3. Chat notifications (`instances/msg_notification.gd`)

There is no on-screen chat panel. The chat Twitcher reads triggers notifications,
the summary counts and the **[extras]** text triggers; commands come from nivek (2c).

| Feature | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| Chat notification burst | `RSCustom.add_notification_scene` → `instances/msg_notification.gd:start` | Particles in the four corners plus a per-user notification sfx. Freed after 1.5 s. Suppressed when "Chat notifications" is off. | yes, `chat_notification` | same |

## 4. Other panels and alerts

| Feature | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| Alert bar overlay | `instances/alert_overlay.gd:instantiate_new_bar`, `alert_bar.gd` | Shaking pink text with a countdown bar. Runs its action when the time is up unless closed. The Turn Stream Off bar has no close button (`cancellable` false). | yes (via `turn_stream_off_alert`) | same |
| Follow / raid / sub alert | `RSCustom.show_event_alert(kind, text, color)` | A `CanvasLayer` named `EventAlert` (layer 100, below the jumpscare's 128; group `rs_event_alert`; meta `event_kind`) holding the Label `lb_event_alert`: 64 px outlined text centered across the top. It fades in over 0.3 s, holds 3 s, fades out over 0.3 s and frees itself. Alerts that overlap stack 90 px apart in at most 4 slots (`EVENT_ALERT_MAX_SLOTS`). A further alert, e.g. during a gift-sub bomb, replaces the oldest live one in its slot, so nothing goes off-screen. Overlong text is trimmed with an ellipsis. The label ignores the mouse and isn't in the `UI` group, so it stays click-through. Plays `sfx/event_alert` (the discord sound, on the Notifications bus, so the Effects volume slider never quiets it) through `RS.play_sfx`, but only when no other alert is live, so a burst plays the sound once. | yes, `event_alerts` (node spawned, kind and text, freed, suppressed when disabled) and `event_alerts_gift_bomb` (15 subs at once: ≤ 4 live, all inside the viewport, sfx once); no pixel checks | same |
| Slot machine widget (relay kind `slots`) | `RSSlots.on_slots_spun` → `slots_spin` → `RSSlots._slots_start` | A `CanvasLayer` named `SlotsLayer` (layer 102: above the event alerts' 100 and Cheer!'s 101, below the jumpscare's 128; group `rs_slots`; metas `slots_result`, `slots_symbols`, `slots_spin_id`, `slots_tier`) holding a small dark rounded panel (`Slots`, 480x216 px, anchored top-right; shrunk to fit a smaller viewport). The gap to the top and right edges is `RSCustom.slots_inset()`: per axis the larger of the 57.6 px margin and how far the win back-light reaches past the panel, i.e. 144 px from the right and 64.8 px from the top at 1080p. That keeps the whole glow on screen (with only the margin it would clip ~86 px on the right and ~7 px at the top). At 1080p the panel plus inset needs 768x345.6 px, so fit stays 1. Wins and losses use the same inset, so the panel never jumps, and the fit-to-viewport shrink includes it (`RSCustom.slots_layout`). Every size (panel, margin, reels, gaps, label offsets, fonts, outlines, borders, symbols, glow, sparkles) is a base value times `RSCustom.SLOTS_SCALE_UP` (2.4, i.e. 200x90 / 24 px before the enlargement; it was 1.2 until Kevin asked for twice the size), so that one constant tunes the whole widget. It slides and fades in from the right edge (0.3 s). Three reels scroll random symbols and stop left to right at 2.0, 2.4 and 2.8 s on the real symbols; the result is revealed at 2.85 s (Kevin asked for a spin ~1 s longer: it was 1.0/1.4/1.8 s and 1.85 s; only the spin got longer, everything after the reveal is unchanged). Symbols are drawn with primitives and the fallback font (cherry, lemon, bell, star, red 7, BAR), so there are no emoji or image assets. Loss: the reels dim, the panel shows the player's name and `-<bet> <unit>`, holds 1 s and fades out (~4.5 s, was ~3.5 s). Win: the gold border pulses three times while the reels flash, the panel shows `<name> won!` and the gross payout `+<payout> <unit>`, matching nivek's chat win line (e.g. `+200 coins` for a 200 payout on a 10 bet, `+2000` for a 2000 payout on a 100 bet; the bet is not subtracted; `+0` for a zero payout, `-N` should a payout ever be negative), holds 2 s and fades out (~6 s, was ~5 s). Win only, from the reveal: a warm gold radial back-light `slots_glow` (a `TextureRect` with a procedural `GradientTexture2D`, additive, 1.6x the panel, drawn behind it via `show_behind_parent`) pulses with the three flashes, breathes through the hold and fades with the panel; `slots_sparkles` (a `CPUParticles2D`, 40 gold/white dots from a panel-sized rectangle, additive, procedural texture, ~0.9 s lifetimes) emits through flash + hold (~2.75 s), stops before the fade-out, and is freed with the layer. A loss gets neither. Win tiers (`RSSlots.slots_tier`, by symbol; looks in `RSSlots.SLOTS_TIERS`): cherry, lemon, bell and star get the ordinary win above; **BAR-BAR-BAR** is a big win (blue lights, "BIG WIN!" banner `lb_slots_jackpot` under the panel, twice the sparkles, coins thrown from the panel `slots_coins`, jingle played twice, ~7.7 s); **7-7-7** is the jackpot (rainbow lights, "JACKPOT!" banner, more sparkles and coins, a coin rain over the whole screen `slots_coin_rain`, jingle three times, higher each time, ~10.7 s). The bigger tiers pulse slower (under three flashes a second). Sound: `local_res/slots/spin.ogg` (2.05 s reel whir with the three reel-stop clunks baked in at 1.0/1.4/1.8 s of the file; the file is unchanged) plays on every run. Its first 0.9 s (whir only, before the first clunk) plays as a lead-in from the start of the run (`RSSlots.SLOTS_SFX_LEAD_IN_S`), then, after a 0.1 s gap, the whole file starts at 1.0 s (`SLOTS_SFX_SPIN_AT`), so its clunks land on the reel stops at 2.0/2.4/2.8 s; on a win it is cut at the reveal (file time 1.85 s, as before) and `local_res/slots/win.ogg` (jackpot jingle) plays; a loss gets no further sound (the spin runs out). Both are original synthesized files provided by Kevin, played by `AudioStreamPlayer`s owned by the layer (`sfx_slots_spin`, `sfx_slots_win`) on the Effects bus (`RSSfx`, scaled by the "Effects volume" slider) at `RSCustom.SLOTS_SFX_VOLUME_DB` (about -8 dB, i.e. 40% amplitude, 60% quieter than the files; the Cheer! applause stays at 0 dB; the "Effects volume" slider scales both on top), times the slots volume setting (`RSSlots.slots_sfx_db`); with the slots sound off or at 0 % nothing is played and the sound counters stay put. The previous run's players are stopped before a queued run starts, so sounds never overlap; freeing the layer stops them too. A file that can't be loaded is logged as a warning and the run plays silently; when Godot hasn't imported the files yet (no `.import`), they are decoded straight from the `.ogg` like the Cheer! applause. Counters `slots_spin_sfx_plays` / `slots_win_sfx_plays` / `slots_encore_sfx_plays`. Names and unit are stripped of control/bidi characters and cut to 24 chars. Click-through: every Control ignores the mouse and none is in `UI`. The layer frees itself at the end of its tween. Dropped without animation (counters on `RS.custom`): invalid payloads (`slots_invalid`), a `spin_id` already seen (last 256 remembered, `slots_duplicates`), stale spins (`SLOTS_MAX_AGE_S` = 30 s, `slots_stale`, see `RSCustom.slots_stale_reason`), and spins while the toggle is off (`slots_suppressed`, still remembered for dedupe). Queue of one: a spin during a run waits; a newer spin replaces the waiting one (`slots_dropped`, logged), so the corner shows the latest result rather than a backlog. nivek has already settled every spin, so a drop only loses the animation. Staleness doesn't trust the PC clock for live spins: a spin arriving after the relay's `ready` is live and plays unless the relay event's own server `ts` is more than 30 s after its `created_at` (both nivek times). A spin replayed from the backlog (before `ready`, e.g. after a restart) is held by the relay until `ready` (or the socket closing) and dropped if it has no `ts`/`created_at`, is more than 30 s older than the newest server `ts` of that replay (or of the `ready` frame, if it carries one), or, as a last resort for a backlog with nothing newer, more than 30 s old by the local clock. Future timestamps never cause a drop. Gated by the "Slot machine widget" toggle (default on), not by Kevin channel extras. | yes, `slots_win`, `slots_lose` (layer, metas, click-through, top-right placement at the glow-safe inset, 2.4x size, result text incl. the gross payout, spin/win sound counters and -8 dB player volume, glow and sparkles on a win only, glow inside the viewport at the headless size and, from the layout maths, at 1080p/4K and shrunk sizes, nothing left after the run), `slots_jackpot_tiers`, `slots_sound_settings`, `slots_spin_duration` (reel stops / reveal / run length = old + 1 s, spin.ogg clunks aligned to the stops, one full-speed win timed from the run start), `slots_dedupe`, `slots_stale` (live vs replay, PC clock skew), `slots_queue` (also: one sound at a time), `slots_disabled` (also: no sound, no glow/sparkles), `slots_malformed`, `slots_cursor`; no pixel checks | same |
| Roulette wheel widget (relay kind `roulette`) | `RSRoulette.on_roulette_spun` → `roulette_spin` → `RSRoulette._start` | A `CanvasLayer` named `RouletteLayer` (layer 104: above slots 102 and the thanks banner 103, below the jumpscare's 128; group `rs_roulette`; metas `roulette_spin_id`, `roulette_pocket`, `roulette_result`) holding a dark rounded panel (`Roulette`, 340x470 px at 1080p, 58 px from the right edge, top at y 380: below the slots glow (y <= 346) and above the thanks banner (y >= 912); scaled down with the viewport below 1920x1080, `RSRoulette.layout`). Rows: viewer name, bet (`RSRoulette.bet_text`: "10 coins on red" / "on 17"), the wheel (300 px), "<pocket> <COLOR>", and the amount (`+<payout> <unit>` gold on a win, the gross payout like slots; `-<bet> <unit>` grey on a loss). The wheel (`RSRoulette.RouletteWheel._draw`) is drawn from primitives and the fallback font only: 37 sectors in the European single-zero order (`ROULETTE_ORDER`, 0 green, standard reds), pocket numbers, a hub with spokes and a fixed gold pointer at the top. It slides in (0.3 s), then turns 5 full turns plus the remainder clockwise for 4 s (quartic ease-out) to `RSRoulette.target_angle(pocket, start)`, which always puts the server's pocket under the pointer (`pocket_at_pointer`); the tween ends on exactly that angle, so frame timing can't change the landing. Then the pocket lights up (three gold pulses on a win), hold, fade out (win ~7.45 s, loss ~6.3 s). Sound: reuses `local_res/slots/spin.ogg` from the start of the spin (cut at the landing) and `local_res/slots/win.ogg` on a win, at the slots volume (about -8 dB); counters `roulette_spin_sfx_plays` / `roulette_win_sfx_plays`. Dedupe by `spin_id` (last 256), stale > 30 s (`RSSlots.slots_stale_reason`), queue of one (newest replaces the waiting spin, `roulette_dropped`), widget off (`roulette_suppressed`), invalid payloads (`roulette_invalid`), all as for slots. Click-through: every Control ignores the mouse and none is in `UI`. Gated by the "Roulette wheel widget" toggle (default on), not by Kevin channel extras. | yes, `roulette_lands` (every pocket from several start angles in the maths; live runs for pockets 0, 26 and 17: landed pocket, labels, metas, sounds, freed), `roulette_dedupe`, `roulette_queue`, `roulette_stale`, `roulette_disabled`, `roulette_malformed`; no pixel checks | same |
| Vetting notifications | `RSVetting.custom_rewards_vetting` → `pnl_notifications.append_vetting_reward` | Unknown or flagged users' reward requests wait for streamer approval | no: needs a human decision | same |
| Auto shoutout | `RSShoutoutMng.add_shoutout` / `_process` | Queued `/shoutout` with a cooldown | no: Twitch | same |
| Summary panel | `instances/pnl_summary.gd` | End-of-stream list of chatters, cheerers, subs, raiders | toggle only (`menu_panel_toggles`) | same |
| Settings panel (users, etc.) | `instances/settings/pnl_settings.gd:open_tab` | Tabbed settings and user management | toggle only | same |
| Wheel of random | `instances/the_wheel_of_random.gd` | Disabled (see the `Force raid` reward) | n/a | |

## 5. Config window (`instances/settings/win_config.gd`, `RSWinConfig`)

Shown at every boot (config mode). Its primary button **Save & Start
Overlay** saves the settings, closes it and enters overlay mode
(`RSWinConfig.save_and_start` → `RSMain.enter_overlay_mode`). The
floating-menu settings button brings it back.

Startup rule (`RSMain` STARTUP RULE notes, `overlay_active` /
`overlay_activated`): at launch the scene tree loads but nothing that receives
events or opens a connection is started: no nivek relay socket, no Twitch
EventSub or chat, and the event consumers (`RSCustom`, `RSSlots`,
`RSGoalBar`, `RSGoalUnlock`, `RSSummaryMng`, `RSShoutoutMng`) are not started.
The main window draws no 2D (root `canvas_cull_mask` 0, skipped when this
window is embedded) and is kept off screen until Start
(`RSMain._hold_main_window`, policy `RSMain.main_window_hold_for`): Godot 4.6
can't hide or unmap the main window, so on Windows/X11/macOS it is minimized
(re-minimized if restored from the taskbar before Start), on Wayland with the
patched engine the layer surface stays mapped but takes no input
(`RSMousePass.hold_no_input`, empty input region), and on stock Wayland
(capture window) or headless nothing is done. This window is a native window
(`embed_subwindows=false`), so it shows on its own. Start puts the main window
back (`_release_main_window`, then `RSDisplay.start`); reopening the config
mid-stream never hides it. The config window is created hidden
(`RSWinConfig._init`), sized to its content and centered by `fit_to_content()`
and only then shown, so it is never resized on screen at launch (a script
resize of the shown window left a see-through strip under its title bar on
Wayland). The shown window is never resized, with no exceptions: the Twitch
connect result shows inside the fixed-width button (see the button row
below). The config panel and scroll container draw the theme's own "panel"
styles (no override), and the window is explicitly opaque
(`transparent`/`transparent_bg` off, set in `_init`).
"Connect with Twitcher" ("Reconnect with Twitcher" once a sign-in is saved)
only signs in (`RSTwitcher.authorize`) and reports the result as the button's
own text ("Connected!" green / "Connect failed: ..." red), which fades back to
the normal label; EventSub and chat connect at Start (also without
"connect at startup" once you signed in). Save & Start Overlay starts all of it
once (`RSMain._start_sources`). The relay then sends `since` = its cursor and
nivek replays every event stored after it, so cheers, power-ups, extension
SKUs and slots spins that arrived before Start play once, after it. Once
started nothing is gated. The X of this first window quits the app
(`RSMain.quit_from_config`, which only flushes a pending debounced save).
Reopened mid-stream the overlay keeps running; the button reads **Save &
Return**, and X returns to the overlay without saving (the device token,
Discord invite, OBS and Twitch app credential fields are reset to the saved values; toggles save themselves when clicked, as before).
The thanks Preview button is disabled until the overlay is started.

Layout: five tabs (`RSWinConfig.tabs`, titles `RSWinConfig.TAB_TITLES`) above
the pinned primary button, which shows on every tab:

| Tab | Rows |
|---|---|
| Start | "+ Twitch app credentials & channel" drawer (Client ID, Secret, Redirect URL, Channel), Connect with Twitcher, Device token, Chat notifications, Names on screen, Follow / raid / sub alerts, Effects volume |
| Widgets & Banners | Slot machine widget (with Sound toggle and volume in the same row), Roulette wheel widget, Viewer thanks banner (Slots, Rewards, Position + Preview, Duration, Min Bits), Group goal bar (position), Goal unlock effects, Goal unlock thanks |
| Media & Chat | Discord invite, "+ Custom sounds & videos" drawer |
| Interactions | three sections, each under a caption (`RSConfigHeader` theme variation): **Power-ups** ("Turn Stream Off" Power-up + note: Power-up only, OBS settings on Advanced; "A mullion beanz" and Jumpscare side by side), **Effects** (Beans, Grenades, Fart, Cheer in two columns), **Channel Extras** (Kevin channel extras). See "Interactions toggles" in §2. |
| Advanced | "+ OBS WebSocket v5 connection" drawer (Host, Port, Password), "+ OBS scene & source names" drawer (one field per OBS name the Kevin channel extras OBS actions use, see below), Toggle Debug View, **Diagnostics** caption: Share diagnostics toggle + one-sentence note, Send diagnostics + status |

The window gets its size once, before it is first shown (`fit_to_content`):
728 x 573 at runtime, fitted (height: `CONFIG_WINDOW_HEIGHT` 560 is the
minimum target, and it is 573 because the tallest tab with every drawer
collapsed needs it; width from the tab titles: the scene's 600 or wider, and
with the bundled Rubik 20 px font the five tab titles with 8 px gaps
(`TAB_GAP`) need 728). Its height is then locked
(`lock_height`: `min_size.y == max_size.y == size.y`, `min_size.x` the fitted
width, `max_size.x` 16384), so the user can drag it wider (and back) but not
narrower than fitted, which would clip the tab bar, nor taller or shorter. The
window has its own dark theme (`instances/settings/win_config_theme.tres`, set
on the `WinConfig` window: slate `#20242c` panel, `#1a1e26` inset cards behind
the tab pages and open drawers, `#161920` text inputs, `#3b4252` 1 px borders
and separators, purple `#6c47ff` active tab and primary button,
`#2e3440` inactive tabs and secondary buttons, `#eceff4` / `#9aa5b8` text,
`#88c0d0` section captions (`RSConfigHeader`, the Interactions tab); disabled
buttons, tabs and the disabled primary button are solid colours pre-blended
over the surface they sit on (no alpha): buttons `#242933` with a `#2b303c`
border over the `#1a1e26` page, tabs `#272c36` / `#2e333f` and the primary
button `#42348b` / `#50448b` over the `#20242c` panel); it
styles only this window, never the overlay. Its `tabbar_background` top margin
(9 px) leaves 5 px more space above the tab buttons than the main theme's 4.
The tab bar
keeps equal gaps left of "Start", between adjacent tabs and right of
"Advanced" (`update_tab_gaps`, following the width; integer pixels can leave
the two outer gaps up to 2 px off). The old single page was about
1094 px tall. Switching tabs or opening a drawer never resizes it: each tab is
its own scroll area, and only an open drawer can make a tab scroll. A red
settings warning, when there is one, sits above the tabs.

| Option | Entry point | Correct run | Headless | Platform |
|---|---|---|---|---|
| Twitch channel label (`lb_twitch_login`, row "Channel" of the Twitch app credentials drawer on the Start tab) | `refresh_twitch_identity` | `<broadcaster_name>` or "(none yet: set by your first sign-in)" | covered indirectly by `config_window`; upgrade `ui_broadcaster` | same |
| Connect with Twitcher button | `_on_btn_connect_twitch_pressed` → before Start `RSTwitcher.authorize` (sign-in only), after Start `RSTwitcher.connect_to_twitch`; text from `refresh_twitch_button` (`RSTwitcher.has_saved_sign_in`: a token section in `user://auth.conf`, or a sign-in this session) | Reads "Connect with Twitcher", or "Reconnect with Twitcher" when a sign-in is saved (from launch) or after a successful connect. Disabled while connecting (normal label, theme's disabled look). No status line or note under it: the result is the button's own text, "Connected!" (green) or "Connect failed: <short reason>" (red, `RSTwitcher.last_connect_error` / `connect_failed`; full text in the tooltip; the tooltip also names the channel, "Channel: <broadcaster_name>", once one is known, `twitch_channel_tooltip_line`, smoke `config_twitch_channel_tooltip`), whose font colour (normal, hover, pressed, focus; never the disabled one) fades into the theme's font colour over 3 s (`show_twitch_result`, `TWITCH_RESULT_FADE_S`), then the normal label is back and the colour overrides are removed. The button's size doesn't depend on its text: one line, `clip_text` with an ellipsis (a long reason ends in "…"), and a fixed minimum width that fits "Reconnect with Twitcher" / "Connected!" (`twitch_button_min_width`), so the button, the rows around it and the window never move or resize. A new result replacing a showing one restarts the fade. Hiding the window or Save & Start drops the result; none shows while the window is hidden. | real sign-in no (OAuth/network); texts, colours, fade (stepped tween), fixed size, long-error clipping, constant window size and rects with a stubbed sign-in: `config_twitch_button`; no resize of the shown window at all: `config_shown_once`; on a real display `tests/run_capture.sh` states `fresh` / `saved` / `connected` / `error` / `settled` (window and button rect equal to fresh) | Colour of the fade on the real theme and on Windows/Wayland needs a look by eye |
| Twitch app credentials drawer (`btn_twitch_credentials_drawer` "+ Twitch app credentials & channel", first row of the Start tab, right above Connect with Twitcher; body `gc_twitch_credentials`: "Client ID" `ln_twitch_client_id`, "Secret" `ln_twitch_client_secret`, "Redirect" `ln_twitch_redirect_url` (read-only redirect URL), "Channel" `lb_twitch_login` (read-only), button "Forget saved") | `_build_twitch_credentials_controls`, `apply_twitch_credentials` / `_take_twitch_credentials` → `RSSettings.client_id` / `client_secret`, used by `RSTwitcher.apply_credentials` at every sign-in/connect | Replaces the removed welcome flow's only remaining job: a new streamer enters the Twitch application's client ID and secret (dev.twitch.tv/console) here instead of editing `settings.tres`. Collapsed by default and again whenever the window hides; it opens inside the scroll container, built before `fit_to_content`, so the window never resizes. The ID field shows the saved ID; the secret field is `secret` (dots, no copy) and is never filled with the saved secret: it stays blank, its placeholder says "Saved (hidden). Type to replace" when one is saved. Saved by Enter in a field, the primary button, or Connect with Twitcher (which signs in with what was typed). On save: text replaces the saved value (trimmed); **a blank field keeps the saved value** (so clearing a field, or the always-blank secret field, never wipes a credential); "Forget saved" is the only way to clear them: it blanks both fields and the next save clears both (text typed after it is saved instead). X while running drops unsaved edits and a pending Forget. Saved credentials are applied to Twitcher's OAuthSetting at once (`RSTwitcher.apply_credentials`; blank saved values clear it in memory, so "Forget saved" takes effect without a restart and the next sign-in fails with "no Twitch client ID in settings" instead of using the old application); nothing reconnects on save. A save that changes the client ID (another application, or Forget) first clears the saved Twitch sign-in (`RSTwitcher.forget_saved_sign_in`: the token section in `user://auth.conf` and the token in memory; a token only works with the application that issued it), so the next Connect signs in fresh; a secret-only change keeps the sign-in. While the overlay runs (`RS.overlay_active`) a client ID change is saved but not applied: the live sign-in (token in memory and in `auth.conf`, the in-memory application) stays so EventSub/chat keep working, and the reset runs at the next Reconnect with Twitcher or the next launch (`RSTwitcher.defer_sign_in_reset`, marker `user://twitch_sign_in_reset.pending`); changing the ID back cancels it; the client ID field's and drawer button's tooltips say so. A running connection is not torn down; press Reconnect. The account lookup after a sign-in times out after 15 s (`RSTwitcher.signed_in_user_timeout_s`): the connect then fails with "signed in, but could not read your Twitch account" and the button is free again; a late answer is ignored. Neither value is ever logged (`RSTwitcher.apply_credentials` no longer logs the client ID). The read-only "Redirect" row shows the OAuth redirect URL the sign-in listens on (`RSTwitcher.oauth_redirect_url`, the OAuthSetting in `rs_main.tscn`, = `RSSettings.TWITCH_REDIRECT_URL_DEFAULT` `http://localhost:18297`) to register in the Twitch application. Zero hand-editing (M3 Task 2): a blank `redirect_url` means that default (`RSSettings.effective_redirect_url`; the blank is kept, never written), and a blank `broadcaster_id` (plus `broadcaster_name` if blank) is filled from the signed-in account after the first sign-in and saved (`RSTwitcher.ensure_broadcaster_id`, Get Users with no filter); a saved value is never replaced. To change channel, edit `broadcaster_id` / `broadcaster_name` in `settings.tres` (no field for them). | yes, `config_twitch_credentials_drawer` (placement, collapsed, secret, open/close with no resize, save re-read from disk with every other stored setting unchanged, blank keeps, replace, discard, Forget, no dummy value in the log); `twitch_zero_setup` (redirect default, broadcaster fill/keep, Forget clears in memory, client ID change clears the saved sign-in before sign-in, start skip reasons, no resize, nothing logged); `twitch_user_lookup_timeout` (stalled lookup fails cleanly, late answer ignored); `twitch_client_id_mid_stream` (mid-stream client ID change keeps the live sign-in until reconnect/restart, no resize); upgrade `twitch_credentials_*` and `twitch_zero_setup_*` checks in `upgrade_preserve` / `upgrade_turn_stream_off`; real sign-in and Get Users lookup: no (network) | same |
| Device token (Start tab, field in the `gc_fields` grid with the caption "Device token" to its left; placeholder "Paste from peanutbudder.com"; Enter or the primary button applies it) | `apply_device_token` | Saves settings immediately. Once started it also restarts the relay and rebinds cheer consumers (`RSMain.rebind_cheer_source`); before Start the relay just picks the token up when it starts | yes with an empty token, `config_window` (save + relay not started + no consumer bound yet). A real token needs network. | same |
| Discord invite (Media & Chat tab, field `ln_discord_url` in the `gc_media_fields` grid with the caption "Discord invite" to its left; Enter or the primary button applies it) | `apply_discord_url` / `_take_discord_url` → `RSSettings.discord_url` | The link `!discord` posts. Trimmed and saved on Enter (or with the primary button's save). Blank is saved as blank and turns `!discord` off. X while running puts the saved link back. The window is sized before it is first shown and editing never resizes it. | yes, `discord_url_config` (default shown, trimmed save re-read from disk with the other values kept, blank, discard, same window size throughout), `discord_url_old_settings`; on a real display `tests/run_capture.sh` prints the field's rect | same |
| Primary button: Save & Start Overlay / Save & Return (`btn_primary`) | `_on_btn_primary_pressed` → `save_and_start` (takes the Discord invite, Twitch app credential and OBS fields, then `apply_device_token` if the token field changed, else `RS.save_settings`) → `RSMain.enter_overlay_mode` | First press: saves, closes the config, starts Twitch/relay/consumers once. Mid-stream: saves and returns, overlay keeps running | yes, `startup_after_start` / `startup_reopen` | same |
| Config window X (`close_requested`) | `RSMain._on_config_close_requested` | Before Start: quits the app (`quit_from_config`). After: back to the overlay without saving (`RSWinConfig.discard_unsaved`), no quit | yes, `startup_x_quits` / `startup_reopen` (quit intercepted with `RS.quit_hook`) | same |
| Relay status (device token field tooltip; no label under the field) | `refresh_relay_status` → `relay_status_text` | "No device token set…", "Using NIVEK_DEVICE_TOKEN from the environment…", "Using the token in nivek_relay.env…", "Device token for the peanutbudderbot relay." (before Start), "Relay connecting...", or "Relay connected." | yes, `config_window` (unset case) | same |
| Chat notifications toggle | `_on_ck_chat_notifications_toggled` | Turns the notification burst on/off | yes, `config_window` + `chat_notification` | same |
| Names on screen toggle | `_on_ck_names_on_screen_toggled` | Turns names on/off for follows, raids, cheers, `!n` and the names button. Doesn't affect the follow/raid/sub alerts. | yes, `config_window` + `names_disabled_by_config` | same |
| Follow / raid / sub alerts toggle (`ck_event_alerts`) | `_on_ck_event_alerts_toggled` → `RSSettings.event_alerts_enabled` (default on) | Turns the follow/raid/sub banner and its sound on/off | yes, `config_window` + `event_alerts` | same |
| Slot machine widget toggle (`ck_slots_widget`) | `_on_ck_slots_widget_toggled` → `RSSettings.slots_widget_enabled` (default on) | Shows or hides the slots widget for relay `slots` spins. Off only hides the animation; spins are still settled by nivek, deduped and the cursor advances. | yes, `slots_disabled` | same |
| Slots sound toggle and volume (`ck_slots_sound` "Sound", `sl_slots_volume` 0..100 %, readout `lb_slots_volume_value`; built in code in the slot machine toggle's own row `hb_slots`, so the window height doesn't change) | `_on_ck_slots_sound_toggled` / `_on_sl_slots_volume_changed` → `RSSettings.slots_sound_enabled` (default on) / `slots_volume_percent` (default 100; an older `settings.tres` without the keys loads both defaults) → `RSSlots.apply_sound_settings` | Mutes or scales the slots sounds only (100 % = the usual -8 dB level), live also for a spin that is playing. They stay on the Effects bus, so "Effects volume" scales them on top. The roulette wheel is not affected. | yes, `slots_sound_settings`; upgrade `slots_sound_default`, `slots_sound_saved`, `restart_slots_sound` | same |
| Roulette wheel widget toggle (`ck_roulette_widget`, in the scene right under the slots toggle, so it is measured before the window is first shown) | `_on_ck_roulette_widget_toggled` → `RSSettings.roulette_widget_enabled` (default on; an older `settings.tres` without the key loads it on) → `RSRoulette.apply_settings` | Off hides a running wheel at once and skips new `roulette` spins (still deduped; the cursor advances). | yes, `roulette_disabled`; upgrade `roulette_widget_default` | same |
| Effects volume slider (row `hb_effects_volume` built in code as the last row of the Start tab: caption "Effects volume", `sl_effects_volume` 0..100 %, readout `lb_effects_volume_value` with a fixed width) | `_on_sl_effects_volume_changed` → `RSSettings.effects_volume_percent` (default 100; an older `settings.tres` without the key loads 100) → `RSSfx.set_effects_volume`, applied at boot from `RSMain._ready` | Scales the **Effects** bus live (linear amplitude: 50 % ≈ -6 dB; 0 % mutes the bus). Every sound is on one of two buses (`default_bus_layout.tres`, also created at runtime by `RSSfx.ensure_buses`). **Notifications** (never scaled): chat notification burst (`msg_notification` `sfx`), notifications panel (`sfx_notif`), follow / raid / sub alert (`sfx/event_alert`). **Effects**: everything else (rewards, beans and names, physics / grenade / nuke, jumpscare, quack, `!d` / `!discord`, Cheer!, slots, roulette, wheel, alert overlay, Beer Nye's video, config sound previews). New players default to Effects (RSMain hooks `SceneTree.node_added`). TTS skips the buses, so `RSCustom.speak_tts` passes the slider % as the `tts_speak` volume (was 100) and speaks nothing at 0 %. Per-sound loudness (e.g. the slots' -8 dB) is unchanged. Saved by the debounced autosave like the toggles; the window keeps its size. Audible feedback: when a change is finished, `RSWinConfig.play_effects_volume_preview` plays the existing ~0.2 s `local_res/sfx_can_01.ogg` once on the Effects bus at the new level (player `sfx_effects_volume_preview`, a child of the config window, no Control): on mouse release after a drag (`drag_ended`; nothing while dragging), and for keyboard steps once they settle for 0.35 s (one sound per burst, held keys too). Same before Start and mid-stream. | yes, `effects_volume_config`, `effects_volume_preview`, `effects_volume_preview_mid_stream`, `effects_volume_tts`, `audio_buses`; upgrade `effects_volume_default`, `effects_volume_saved`, `effects_volume_release_preview`, `restart_effects_volume` | TTS volume scale differs per platform (Linux speech-dispatcher maps 0..100 to -100..100; Windows SAPI and macOS take it as 0..100) |
| Custom sounds & videos drawer (`btn_custom_media_drawer` "+ Custom sounds & videos", Media & Chat tab below the Discord invite; body `vb_custom_media`: checkbox `ck_custom_media_agree` "I won't breach copyright" + the agreement text, name field `ln_custom_media_name`, "Add sound" / "Add video", status `lb_custom_media_status`, formats note + ffmpeg command `ln_custom_media_ffmpeg`, the reward note, item rows with Preview / Remove) | `_build_custom_media_controls`, `open_custom_media_picker` → `FileDialog` (`ACCESS_FILESYSTEM`, open one file, OS dialog where available) → `import_custom_media` → `RS.custom_media.import_file_async` (copy on a background thread); `remove_custom_media`; `preview_custom_media` → `RS.custom_media_player.play_entry` | Collapsed by default and on every hide; opens inside its tab's scroll area, built before `fit_to_content`, so the window never resizes (adding / removing items too). Add buttons disabled with the gate hint until the agreement is ticked (`RSSettings.custom_media_copyright_agreed`, debounced save). Picked files are copied into the data folder's `custom_media/` in the background (status "Copying ...", Add buttons disabled until done; the window stays usable) and the settings saved (a pick that arrives after the window was closed is ignored, #78 low); the status line shows the result (green) or the reason it failed (red, e.g. the ffmpeg command or a failed save). Preview: sounds at once, videos once the overlay is started. Remove stops it and deletes the copy, never the original. See "Custom media (M5)" below. | yes, `config_custom_media_drawer` (gate, filters, dialog access, add / refuse / remove, no resize), `custom_media_persist_failure`, `custom_media_playback`, `custom_media_pick_ignored_hidden`; the real file dialog: no (manual) | Linux: the OS dialog needs the XDG desktop portal, else Godot's own dialog. Windows: an item is stopped before its copy is deleted (an open file can't be deleted) |
| Interactions toggles (built in code by `_build_interactions_controls`: `ck_mullion_beanz_power_up`, `ck_jumpscare` in `gc_interactions_power_ups`; `ck_beans_effect`, `ck_grenades_effect`, `ck_fart_effect`, `ck_cheer_effect` in `gc_interactions_effects`; captions `lb_interactions_*`) | `_on_interactions_toggle` → the `RSSettings` key (`interactions_toggles()`) | Turns the triggers listed in "Interactions toggles" (§2) on/off at once; read when a trigger arrives, no reconnect. Power-ups off by default, Effects on. | yes, `config_interactions_sections`, `interactions_toggle_*`; upgrade `interactions_toggles_default` | same |
| Kevin channel extras toggle (Interactions tab, "Channel Extras" section) | `_on_ck_kevin_channel_extras_toggled` | Turns `kevin_channel_extras` on/off (see "Kevin channel extras" above). Off by default. | yes, `config_window` (default off + toggle) + `kevin_extras_off` | same |
| Settings saved on change | `RSMain.mark_settings_dirty` (called by the toggles above, the pnl_settings scale slider and OBS fields, and "connect at startup"), flushed on window close (`NOTIFICATION_WM_CLOSE_REQUEST`) and on `RS.quit()`; `RSLoader.save_settings` writes `settings.tmp.tres` then renames it over `settings.tres` | A change is in `settings.tres` about 0.75 s later, without quitting. A leftover `settings.tmp.tres` is loaded if `settings.tres` is missing, unreadable or cut off; an existing unusable `settings.tres` is first copied to `settings.tres.unreadable-<UTC time>` (verified; written as a `.partial-*` file and renamed, never left half-written), and saving is blocked for the session if that copy fails (`RSLoader.backup_unusable_settings_before_recovery`). | yes, `settings_autosave`, `settings_recovery_backup` | Windows: if the rename onto an existing file fails, the old file is removed and the rename retried |
| OBS scene & source names drawer (Advanced tab, under the OBS WebSocket drawer, built in code by `_build_obs_names_controls`: `btn_obs_names_drawer`, grid `gc_obs_names`, fields `RSWinConfig.obs_name_edits`) | Enter in a field → `apply_obs_name_fields`; the primary button → `_take_obs_name_fields` | One field per `RSSettings.OBS_NAME_DEFAULTS` key: `obs_overlay_scene` ("Overlay Stream"), `obs_mute_icon_source` ("mute_icon"), `obs_brb_source` ("BRB_text"), `obs_mic_input` ("Mic/Aux"), `obs_browser_input` ("Brave"), `obs_music_input` ("Mozilla"), `obs_pixelate_source` ("main_desk"), `obs_pixelate_filter` ("Blur"), `obs_cam_cutout_source` ("Cam-cutout"), `obs_cam_composite_source` ("Cam-composite"), `obs_colour_filter` ("Colour Correction"), `obs_do_it_media` ("do_it_1.mp4, do_it_2.mp4, do_it_3.mp4", comma-separated, one picked at random; `\,` is a comma inside a name, `RSSettings.split_obs_name_list`, so a saved list without it reads as before), `obs_panda_no_media` ("Panda_no"). Trimmed; a blank field stores the default and shows it again. Changing the mic or browser input name while OBS is connected (extras on) reads the new input's mute state at once (`NoOBSWS.refresh_input_mute`). Collapsed by default and on every hide; X while running drops an unsaved edit. The actions using the names stay behind `kevin_channel_extras`. An older `settings.tres` has none of these keys and loads the defaults; nothing is written while a name holds its default. | yes, `config_obs_names_drawer`, `obs_names_configurable`, `obs_custom_names_fake_obs`; upgrade `obs_names_default`, `obs_names_not_written`, `obs_name_save_preserves`, `restart_obs_names` | same |
| Toggle Debug View (Advanced tab) | `_on_btn_debug_pressed` | Toggles the debug view | same toggle as the menu (`menu_panel_toggles`) | same |
| Share diagnostics toggle + Send diagnostics (Advanced tab, below Toggle Debug View, built in code by `_build_diagnostics_controls`: caption `lb_diagnostics_header`, `ck_share_diagnostics`, muted note `lb_diagnostics_note`, row `hb_diagnostics` = `btn_send_diagnostics` + status `lb_diagnostics_status`) | `_on_ck_share_diagnostics_toggled` → `RSSettings.share_diagnostics_enabled` (default off; debounced save); `send_diagnostics` → `RS.diagnostics.send_report("manual")` | Opt-in log upload, see "Diagnostics upload (opt-in)" below. Off: the button is disabled, the status reads "Turn on Share diagnostics first" and nothing is sent (the handler refuses too). On without a device token: the button is disabled and the status reads "Pair this overlay with a device token to send diagnostics" (nothing is sent, the startup report neither). On and paired: the button sends one sanitized report, also before Start; the status shows "Sending...", "Sent", "No log files to send", "Device token rejected, pair again", "Report too large", "Try again in N min" or "Failed: ...". The status label clips its text next to the taller button, so the window never resizes. | yes, `config_diagnostics`, `diagnostics_off_sends_nothing`, `diagnostics_manual_sanitized`, `diagnostics_no_token`; upgrade `share_diagnostics_default`, `share_diagnostics_saved_off` | same |
| Startup rule | `RSMain._activate_overlay` → `_start_sources` (from `enter_overlay_mode`, first time) | Only the config window shows at launch and nothing is connected or consuming events; Save & Start Overlay starts everything once; the relay backlog from before Start plays once after it (replayed channel-point redemptions are only counted, no effect; see 2a) | yes, `startup_before_start` / `startup_x_quits` / `startup_after_start` / `startup_reopen` / `main_window_hold_policy` (headless checks the hold state and policy, not the real window; `tests/config_capture.tscn` on a real display) | Render gate needs a native config window (`embed_subwindows=false`); embedded (headless) skips the cull. Main window before Start: minimized (Windows, X11, macOS), mapped but no input (Wayland layer shell), unchanged (stock Wayland, headless) |
| Config ↔ overlay mode | `RSMain.enter_config_mode` / `enter_overlay_mode`, `RSDisplay.start` / `exit_overlay` | Config: fully click-through, floating menu hidden, config window visible (at boot the overlay draws nothing and nothing is started; on reopen it keeps running). Overlay: transparent, always-on-top, click-through except UI. | state switch yes, `overlay_config_switch`. The visual result is manual (checklist below). | Wayland (patched engine): layer-shell surface, input regions. Wayland (stock engine): ordinary window for OBS capture (`RSDisplay.set_capture_window`). Windows: `always_on_top` plus the `rs_clickthrough` DLL (`WS_EX_TRANSPARENT`). |

## 6. Platform-specific plumbing (not effects, but user-visible)

| Feature | Entry point | Linux | Windows |
|---|---|---|---|
| Transparency | `RSDisplay.start`, `RSMain.enter_config_mode` | Needs a compositor. Wayland honours per-pixel alpha. | Can lose alpha after fullscreen apps or monitor changes. Re-asserted on resize/focus (`_reassert_overlay`). |
| Always-on-top | `RSDisplay.start` | Patched engine only (layer-shell layer 4 = Overlay). Stock Wayland ignores it silently. | `Window.always_on_top` |
| Click-through | `classes/RSMousePass.gd:set_click_through`, `RSMouseTracker` | Wayland (patched): input regions from the rects of `UI`-group controls. X11: `RSClickThrough` exists, but the Linux build is a no-op stub, so X11 click-through is **unknown/likely broken**. Stock Wayland: none. | `RSClickThrough` GDExtension (`addons/rs_clickthrough/bin/*.dll`). Without it, falls back to `FLAG_MOUSE_PASSTHROUGH`, which doesn't pass clicks through. |
| Window fit | `RSDisplay.set_borderless_maximized`, `overlay_screen_index` | Patched: the output picked by `display/window/wayland/layer_screen` (-1 = largest), position (0,0). GNOME has no layer-shell. | Borderless at screen size and (0,0). Multi-monitor: unknown. |

---

## Viewer thanks (RSThanks)

`classes/RSThanks.gd`, created in code under Modules by
`RSMain.start_everything` (`RS.thanks`). Generic (not behind
`kevin_channel_extras`, although the power-ups it credits are; the Extension
SKU catalog is generic too).

- What: a short banner, `<name> cheered!`, `<name> unleashed <label>!`,
  `<name> spun the slots!` or `<name> redeemed <reward>!`, with
  a second line `Thank you!`. Pops in (scale + fade) with a small one-shot burst
  of gold and white sparkles behind the text (28 CPU particles, under 1 s),
  holds, fades out. Text over 36 characters gets a smaller font (48 px down to
  28) before it is cut. No sound, never the Bits amount.
- Who is credited (hooks in `RSCustom`, after the relay-id dedupe, so a
  duplicate id never makes a second banner):
  - cheers (`on_cheered`, relay or direct Twitch path). Anonymous cheers read
    `Anonymous`. Cheers below `thanks_min_bits` get no banner.
  - power-ups (`on_power_up`) and extension SKUs (`on_extension_interaction`),
    credited when their effect starts: the entry's run callable credits first
    (`RSCustom._add_paid` / `_thanks_first`), so a queued jumpscare's banner
    comes when that scare starts, not while the earlier one shows. Unmapped or
    gate-closed purchases never run, so they get no banner. The label
    is the entry's `Entry.label`: `mullion beanz` ("A mullion beanz"),
    `a jumpscare` ("jumpscare" and "jumpscare_woman"), `beans` ("beans" and
    "test_beans"), `grenades` ("grenades"). Extension purchases always read
    `A viewer`. On-stream text never says buy / spend / purchase / donate.
  - slots spins (`RSSlots._slots_start`), when the spin starts on screen: a
    duplicate, stale, replaced or hidden spin (slots widget off) gets none. The
    text never gives away the result. Toggle `thanks_slots_enabled`.
  - channel-point redemptions (`on_channel_points_redeemed`), only when the
    reward does something on the overlay (a mapped effect with its gate open, or
    custom media named like it). A vetted reward is credited when it is
    accepted. Toggle `thanks_redemptions_enabled`.
  - Slots and redemptions are free and can come fast: the same viewer and
    trigger gets one banner per 30 s (`FREE_REPEAT_S`), and none is added while
    2 banners already wait (`FREE_WAITING_MAX`), so paid credits keep their room.
  - Replays after a restart are credited like live events.
- Names: `RSSlots.slots_clean_text` (control, zero-width and bidi characters
  dropped, trimmed, cut to 24 chars with an ellipsis); empty -> `A viewer`.
- Queue: its own `RSEffects.Queue` `"thanks"`, one banner at a time, at most 8
  waiting, 0.2 s gap, no age skip (at the default 3.5 s a full queue clears in
  about 33 s), the newest credit beyond the cap dropped (queue warning). It is
  separate from the paid jumpscare queue, so a banner never delays or skips a
  paid effect.
- Where: its own CanvasLayer (103: above event alerts 100, cheerleaders 101 and
  slots 102; below the jumpscare 128), a 900x120 box 48 px above the bottom edge.
  `bottom_center` (default) is centered, `lower_right` is 48 px from the right
  edge. At 1920x1080: (510, 912) and (972, 912), y 912..1032, clear of the
  event alerts (top band, y 80..440) and the slots corner (y 0..346). It draws
  over the cheerleaders when both show. It never evicts an event alert.
- Settings (config window, below "Kevin channel extras"; each change calls
  `RS.mark_settings_dirty()`): `thanks_enabled` (on),
  `thanks_slots_enabled` and `thanks_redemptions_enabled` (both on, both also
  need `thanks_enabled`; "Slots" and "Rewards" on the banner toggle's own row, so
  the window keeps its height), `thanks_position`
  (`bottom_center`), `thanks_duration_s` (3.5, clamped 2..8), `thanks_min_bits`
  (0), and a Preview button (`RS.thanks.preview()`, shows a sample banner even
  when the banner is off). The window content scrolls vertically (a
  `ScrollContainer` built in `win_config.gd`) when the boot fit makes the
  window shorter than its rows.
- Counters (read by tests): `shown`, `credited`, `suppressed` (off or below min
  Bits), `throttled` (free credits skipped), `dropped` (= `queue.dropped`).
- Headless: covered by `thanks_banner`, `thanks_queue`, `thanks_paid_hooks`,
  `thanks_slots`, `thanks_redemptions`, `thanks_free_throttle` and
  `thanks_settings` (see [TESTING.md](TESTING.md)); upgrade
  `thanks_credits_default`, `thanks_credits_saved`, `restart_thanks_credits`. By
  eye: the look of the pop, the sparkles
  and the text on a real overlay.

## Group goal bar (RSGoalBar)

`classes/RSGoalBar.gd`, created under Modules by `RSMain.start_everything`
(`RS.goal_bar`). Draws nivek's group goal (Feature B4). Generic, not behind
`kevin_channel_extras`.

- Source: relay kinds `goal` and `goal_unlocked` (`RSNivekRelay`). The relay
  checks the payload (`RSNivekRelay.goal_parse`: `id`, `current`, `target`
  numbers, a string `title`, `status` `active`/`unlocked`/`cancelled`,
  `target` > 0, negative `current` clamped to 0, `effect_key` "" when missing).
  A bad payload is logged (`... event (seq N) with a missing or invalid payload
  (...), ignored`), counted in `goal_frames_invalid`, and the cursor still
  advances. Good frames are emitted as `goal_updated(data, meta)` /
  `goal_unlocked(data, meta)`, meta `{replay, seq, id, ts}`.
- Full state, never deltas: the bar draws the latest frame. A lower `current`
  for the same goal is ignored; another goal id replaces the bar with a freshly
  built one (empty fill, nothing of the old bar's fade or flash carries over),
  and an unlocked goal replaced that way is finished; `cancelled` hides it at
  once. Envelope ids are not deduped (no paid-event dedupe).
- Replay: goal frames before `ready` are held and only the newest state is
  applied at `ready` (same goal: highest `current`; else highest seq). A
  replayed `goal_unlocked` marks the goal done without the unlock moment.
  A replayed unlock (unlocked `goal` / `goal_unlocked`, not stale) for a goal
  this run never saw on a live or seq-0 frame (e.g. right after an overlay
  restart) is stored and finishes the goal but is not drawn: no hold, no
  moment (counted in `replay_unlocked_skipped`). Replayed frames never mark a
  goal as seen, so a goal shown live before a reconnect still shows its
  replayed unlock (drawn and held, no moment). Active goals are drawn either
  way. A replayed frame whose server ts is older than 10 minutes
  (`REPLAY_STALE_S`, nivek's `GoalStateUnlockedWindow`) is stored but never
  drawn (no hold, no moment, counted in `stale_replays`) and hides whatever
  the bar showed; turning the bar on again does not show it, and nivek's seq-0
  state frame draws the goal if it is still active. Frames without a ts are
  never stale.
- nivek's post-ready state frame (`seq` 0, id `goal_state:<id>:<current>`):
  drawn like a live frame; it never moves or writes the cursor, never moves
  `_conn_seq`, and is never skipped by the seq rules. Exception (issue #59):
  nivek keeps naming a goal in that frame for 10 minutes after it unlocked, so
  a state frame for an unlocked goal the bar is not holding right now (e.g.
  after an overlay restart) is stored and finishes the goal but is never drawn
  (counted in `state_unlocked_skipped`).
- Look: title (cleaned with `RSSlots.slots_clean_text`, 40 chars) over a bar
  that tweens to `current / target`, text `current / target` on the bar. Its
  own CanvasLayer 99 (below every transient effect), built with `RSOnScreen`,
  click-through. Nothing is drawn before the first goal frame.
- Unlock: `unlocked` fills the bar (gold), holds it for at least 6 s
  (`UNLOCKED_HOLD_S`) and for as long as the unlock effect still plays
  (`RSGoalUnlock.is_busy()`, polled every `EFFECT_POLL_S`, at most
  `UNLOCKED_MAX_HOLD_S` 64 s, enough for one running and two waiting chaos
  bundles at their watchdog, plus the gaps), then slowly fades it out
  (`FADE_OUT_S` 2 s, sine ease in-out) and hides it, so the completed bar
  clears right after the celebration (chaos mode: about 18 s). Goals are
  one-and-done (Kevin's call): an unlocked goal never re-arms; a new goal comes
  from nivek under a new id and gets a fresh bar at full opacity. An update or
  unlock that reaches the bar cancels a running fade-out and restores full
  opacity. A live, fresh (ts at most 120 s old)
  `goal_unlocked` plays the unlock moment once per goal: a flash, a pulse and
  `UNLOCKED!`, and the signal `unlock_moment(effect_key)`. No sound and no
  effect here: `RSGoalUnlock` (below) listens to the signal. The stored goal
  (`current_goal()`) keeps a valid `top_contributor`. A finished goal (faded out or
  cancelled) is not shown again by a later frame, e.g. a reconnect's state
  frame.
- Positions (`goal_bar_position`), same at 1920x1080 and 1280x720:
  `top_left` (default) (24, 8, 460, 64), above the event alerts (y 80..440)
  and left of the slots glow (x >= 512 at 720p); `mid_left` (24, 456, 460, 64),
  between the event alerts and the thanks banner (y >= 552 at 720p).
- Settings (config window, below the thanks rows; each change calls
  `RS.mark_settings_dirty()`): `goal_bar_enabled` (on) and
  `goal_bar_position` (`top_left`). Off hides the bar and plays no unlock
  moment; frames still update the stored goal, so turning it on again shows
  the latest goal if it is still active.
- Counters (read by tests): `shown`, `updates`, `ignored`, `unlock_moments`,
  `suppressed` (frames while off), `stale_replays`, `state_unlocked_skipped`,
  `replay_unlocked_skipped`. Test hooks: `hold_override`, `hide_now()`,
  `preview(title, current, target, status)`, `is_showing()`,
  `current_title()`, `current_value()`, `current_target()`,
  `progress_ratio()`, `is_unlocked()`, `value_text()`.
- Headless: `goal_bar_frames`, `goal_bar_unlock`, `goal_bar_replay_seq0`,
  `goal_bar_settings`, `goal_bar_stale_replay`, `goal_bar_clear_on_unlock`,
  `goal_bar_hold_cap`, `goal_bar_queued_unlock`,
  `goal_bar_replay_unseen_unlocked`, `goal_bar_fade_out` (see [TESTING.md](TESTING.md)). By eye: the look on a
  real overlay.

## Goal unlock effects and thanks (RSGoalUnlock)

`classes/RSGoalUnlock.gd`, created in code under Modules by `RSMain`
(`RS.goal_unlock`), Feature B5. Generic, not behind the Kevin extras.

- Trigger: `RSGoalBar.unlock_moment(effect_key)` only, so it inherits the bar's
  rules: once per goal id, live and fresh (ts at most 120 s old), bar on and
  showing the goal. Replayed or stale unlocks never get here. Its own
  `SeenIds` on the goal id guards against a second run as well.
- Effects go through the effect registry: its own `RSEffects` table
  (`effects`), gate `goal_unlock_effects_enabled`, entries `chaos` (label
  "Chaos mode") and `celebration` (label "Goal celebration"). Both share a
  queue (`goal_unlock`: cap 2 waiting, 0.5 s gap, `max_age_s` 30, watchdog =
  bundle + 5 s, abort `stop_now()`). nivek only sends the `effect_key`
  string: `chaos` (case and spaces ignored) plays Chaos mode, and any other
  key or none plays the celebration. The key is logged and nothing crashes.
- Chaos mode, 16 s (`CHAOS_S`), all existing effects, timed by `CHAOS_PLAN`.
  At 0 %: the speed lines (`shaders/speed_lines.gdshader` with a material
  built in code: dense, fast, white semi-transparent lines (alpha 0.7) cut from
  a noise texture, reaching in close to a small clear center; the shipped
  `speed_lines.material` lacks its noise texture and colour and would draw a
  black vignette; on a click-through full-screen layer 98, below the goal bar)
  and the snow shader (`RS.manadono_snow`, shown directly because
  `let_it_snow` posts to chat; denser and faster for the bundle via
  `SNOW_BOOST` on its material: rows/columns 32/8, faster scroll and wave,
  restored at the end) both stay on until the end. 0-32 %: 840 fake beans
  (`CHAOS_BEANS`, the cans of `RSCustom.fake_beans_param`) in 9 waves of at
  most 100, one every 4 % (0.64 s), one bean per 0.03 s per wave; the total is
  cut to what is left under `SHARD_BODIES_CAP` (2500) and no bean is added at
  the cap. 840 is about 70 % of the 1200-bean ceiling measured with
  `tests/run_chaos_bench.sh`. 10-90 %: a shake every 10 % (10 impulses of 250,
  2.5x `!shake`). 15 %: zero-G until 70 %; 50 %: a second zero-G pulse whose
  gravity ramp lines up with the first (gravity back over the scene's own 5 s,
  about at the end). 45 %: the nuke's bottom fire
  (`RSPhysicsScene.start_bottom_fire`) for 25 % of the bundle. Beans, shakes,
  zero-G and fire are skipped (logged, `last_skipped`) while a nuke runs
  (`is_nuking`), while the scene is closing, or with no physics scene; waves
  and shakes already running stop on the same conditions, and so does the
  bundle's fire (during a nuke it is left to the nuke's own fire).
  `stop_now()` (end, watchdog) stops waves and shakes and removes speed lines,
  snow, snow boost and fire; zero-G finishes on its own schedule. End
  cleanup: when the bundle plays to its end, `clear_chaos_bodies()` frees
  every bean it spawned (group `CHAOS_BODY_GROUP`) through
  `RSPhysicsScene.clear_bodies`, the nuke's clearing part without its sounds,
  fire or 10 s `is_nuking` lockout. Beans, names, grenades and the laser that
  aren't chaos's stay, so repeated chaos runs don't pile up and nothing the
  stream already had is wiped. `stop_now()` alone (watchdog, queue abort) frees
  no beans; their tag stays, so the next chaos end frees them. If the snow
  is already on (`!snow`), the bundle leaves it alone (no boost). Not used:
  the laser (a 20 s sweep that shatters bodies into shards) and grenades
  (explosion sounds, destroy bodies). No screen shake, no sound of its own,
  nothing posted to chat.
- Celebration (unknown or empty key): the snow shader for 5 s
  (`CELEBRATION_S`).
- Thank-you (`RSThanks.credit_goal`, through the thanks queue): with nivek's
  optional `top_contributor` (`RSNivekRelay.top_contributor_parse`: `name`
  String, `bits` >= 0, `anonymous` bool; a malformed one is dropped and the
  frame still applies), the banner reads `<name> topped the <title> goal with
  <bits> Bits!` / `Thank you!`. An anonymous cheer reads `An anonymous
  cheerer`, and an empty name reads `A viewer`. Names and titles are cleaned
  like the other banners (title cut to 32). Without a top contributor (older
  nivek, or one below `thanks_min_bits`), it reads `Goal unlocked: <title>!` /
  `Thanks, chat!`. This is the only banner that shows a Bits amount. Long
  lines shrink the font (down to 28) before the ellipsis. It needs
  `thanks_enabled` and `goal_unlock_thanks_enabled`.
- Settings (config window, two toggles below the goal bar rows; each change
  calls `RS.mark_settings_dirty()`): `goal_unlock_effects_enabled` (on) and
  `goal_unlock_thanks_enabled` (on). Both apply from the next unlock.
- Counters (read by tests): `unlocks`, `duplicates`, `accepted`,
  `suppressed`, `unknown_keys`, `chaos_runs`, `celebrations`,
  `thanks_credited`, `thanks_suppressed`, `last_steps`, `last_skipped`,
  `last_wave_sizes`, `last_beans_spawned`, `last_shake_pulses`,
  `last_beans_cleared`; signal
  `effect_finished(key)`. Test hooks: `seconds_scale`, `beans_override`
  (replaces the bean total), `play(effect_key)` (no once-per-goal guard, still
  gated), `stop_now()`, `is_busy()`, `is_speed_lines_showing()`,
  `is_snow_boosted()`, `is_fire_showing()`.
- Headless: `goal_unlock_chaos`, `goal_unlock_chaos_stop`,
  `goal_unlock_chaos_cap`, `goal_unlock_chaos_cleanup`, `goal_unlock_generic`,
  `goal_unlock_thanks`, `goal_unlock_settings` (see [TESTING.md](TESTING.md)). By eye: the speed
  lines, snow and fire look, and the physics load of chaos mode on a weak PC
  (and on Windows).

## Manual by-eye checklist

Run the overlay for real (not headless), with a desktop and something busy
behind it (a browser, a video).

1. **Boot / config mode**
   - [ ] The app opens showing only the config window, as a normal movable
     window. No black full-screen rectangle, and no other window of the app on
     screen (Windows/X11: the overlay window is only a minimized taskbar entry;
     restoring it from the taskbar minimizes it again). Wayland (patched
     engine): nothing visible besides the config window, and clicks anywhere
     else reach the desktop.
   - [ ] After Save & Start Overlay the overlay window is on screen (full
     screen, transparent); reopening the config from the floating menu keeps
     it on screen.
   - [ ] The config window's bottom button reads "Save & Start Overlay". While
     it is open nothing of the overlay shows or plays and the log shows no
     relay or EventSub connection. "Connect with Twitcher" signs in: the
     button itself reads "Connected!" in green, its text colour fades to the
     normal button colour over about 3 s, and then it reads "Reconnect with
     Twitcher" (also on the next launch). A failed sign-in shows a red
     "Connect failed: ..." in the button the same way (a long reason ends in
     "…"; hover for the full text), then the normal label. The window keeps
     its size, the button keeps its width and no row moves while the result
     shows or fades (no strip, gap or shift anywhere, also on Wayland), there
     is no line under the button, and hover/press still look as before.
   - [ ] Fresh data dir (zero hand-editing): open "+ Twitch app credentials & channel",
     enter a client ID and secret, register the URL shown under "Redirect" on the
     Twitch application, press "Connect with Twitcher" and sign in. Without
     touching `settings.tres`: your login shows in the drawer's "Channel" row, and
     `settings.tres` now holds `broadcaster_id` / `broadcaster_name` (no
     `redirect_url` line). Save & Start Overlay: chat and events connect.
   - [ ] Enter a different client ID and press Connect: the browser asks to
     sign in again (the old sign-in was cleared). "Forget saved", Enter, then
     Connect right away: "Connect failed: no Twitch client ID in settings",
     no restart needed.
   - [ ] Fresh data dir with only a peanutbudder device token (no Twitch
     application): Save & Start Overlay starts the relay, the log has one
     "Twitch not started: ... (relay-only)" warning, no errors and no
     EventSub reconnects; cheers/extension events play.
   - [ ] Send a cheer / extension purchase / slots spin while the window is
     open (or while the app is closed). Press Save & Start Overlay: the relay
     connects and the event plays once, after the window closes.
   - [ ] Restart, then close the first config window with its X: the app
     quits.
   - [ ] No empty band between the title bar and the tabs in the config
     window (unless a red settings warning is shown there).
   - [ ] Click through all five tabs and open / close each drawer ("+ Twitch
     app credentials & channel", "+ Custom sounds & videos", "+ OBS WebSocket
     v5 connection"): the window never changes size, no see-through strip
     appears (Wayland and Windows), Save & Start Overlay stays at the bottom on
     every tab, and only a tab with an open drawer shows a scrollbar.
   - [ ] Interactions tab: three captions (Power-ups, Effects, Channel Extras)
     in the teal caption colour, the Power-up toggles ("Turn Stream Off" with
     its note, "A mullion beanz", Jumpscare) off and the Effects toggles
     (Beans, Grenades, Fart, Cheer) on in a fresh data dir, two tidy columns,
     no scrollbar, the window still 728 x 573. A disabled button (thanks
     Preview before Start) looks solid, with nothing showing through.
2. **Transparency** (Save & Start Overlay → overlay mode)
   - [ ] Everything outside the floating menu, panels and effects is fully see-through.
   - [ ] No black or grey bar at the top or edges (Windows: the startup
     "black bar" should clear within a few frames).
   - [ ] Windows: run a fullscreen game or change resolution, then come back.
     The overlay is still transparent.
3. **Always-on-top**
   - [ ] Focus another app and maximise it. The floating menu and effects
     (press beans) stay on top.
   - [ ] Linux: on stock Godot under Wayland this is expected to fail (ordinary
     window). Only the patched engine passes.
4. **Click-through**
   - [ ] Clicking and scrolling on transparent areas reaches the app underneath.
   - [ ] The floating menu, open panels and beans (left-drag, right-click to
     destroy) still take clicks.
   - [ ] Hover off the menu and back on several times. It never becomes
     permanently unclickable or permanently blocking.
   - [ ] Text fields in the settings panel (user search) accept typing (on Wayland, keyboard focus
     on the layer surface is a known risk; see `RSMousePass.PIN_INPUT_REGION_TO_WINDOW`).
5. **Window fit**
   - [ ] The overlay covers exactly the intended monitor, with no offset and no
     strip missing. Exception: a strip under a desktop panel on GNOME is
     expected (no layer-shell).
   - [ ] Multi-monitor: it sits on the largest output, or on
     `display/window/wayland/layer_screen`.
   - [ ] Beans land on the visible bottom edge, and the floating menu snaps to
     the real screen edges.
6. **Config round-trip**
   - [ ] Menu → settings brings back the config window with the floating menu
     hidden and everything click-through, its button reading "Save & Return".
     The overlay keeps running behind it (alerts and effects still play).
     Save & Return, or X, restores the overlay with the same transparency and
     click-through; X does not quit and does not save an edited device token.
7. **Audio/visual sync** (needs the relay, or a local trigger)
   - [ ] The jumpscare image and scream start together, and both stop after ~1 s.
   - [ ] `Cheer!` reward: the five cheerleaders rise at the bottom, bounce out
     of step, and drop away when the applause ends. Fully on screen and
     centered; clicks still pass through them. Redeeming twice quickly plays
     two runs back to back, never two groups at once.
   - [ ] `Hydration Check` reward: water rises from the bottom edge to the top,
     stays, and drains fully (no strip left at either edge). Waves, foam and
     bubbles look right, the desktop stays readable through it, clicks pass
     through the whole time, and an alert shown meanwhile is on top.
   - [ ] Slot machine widget (needs the relay and nivek's slots, PR #287): a
     losing spin shows a dark panel in the top-right corner (480x216 at 1080p,
     144 px from the right edge and about 65 px from the top, the same place
     for wins and losses, visibly twice as big as the 240x108 panel before) that slides
     in, spins three reels that stop left to right on the symbols from chat,
     dims and fades out after ~3.5 s. You hear the reel whir with three clunks
     that line up with the reels stopping (clearly quieter than before: 40%
     amplitude, about -8 dB, while the Cheer! applause is as loud as ever),
     and nothing after it on a loss: no
     glow, no sparkles. A winning spin pulses a gold border, shows
     `<name> won!` and the gross payout, `+200 <unit>` with nivek's defaults
     (payout 200 on a bet of 10; not `+190`), matching nivek's chat win line
     (`+2000` on a 100 bet / 2000 payout), the whir cuts and the jackpot jingle
     plays, a warm gold glow pulses behind the panel (fully visible: not cut
     off at the top or right screen edge) and gold/white sparkles
     drift off it until the fade-out; no sparkle or glow is left behind and
     the sound doesn't keep playing after the panel is gone. It is gone after
     ~5 s. Each symbol is recognisable (cherry, lemon, bell, star, red 7, BAR)
     on both Windows and Linux. Clicks pass through the panel and the glow. Two
     spins in quick succession play one after the other, never two panels or
     two sounds at once. On Windows, check the glow still looks right on the
     transparent overlay (additive blend; see the PR).
     BAR-BAR-BAR shows "BIG WIN!" with blue lights and coins, 7-7-7 "JACKPOT!"
     with rainbow lights and coins raining over the whole screen; the jingle
     repeats, higher each time, and ends before the fade-out. "Sound" off
     (Widgets & Banners) silences a spin at once, the slider next to it changes
     only the slots.
     After the overlay was closed for a while, old spins don't replay on
     startup.
   - [ ] Roulette wheel widget (needs the relay and nivek's roulette): a spin
     shows a dark panel on the right edge below the slots corner (340x470 at
     1080p, 58 px from the right edge, top at y 380) that slides in with the
     viewer's name and bet ("10 coins on red", "10 coins on 17"). A European
     wheel (0 green, red/black pockets in the casino order, numbers readable)
     turns about 5 times for 4 s and eases out with the server's pocket
     exactly under the gold pointer at the top, which lights up; then
     "<pocket> <COLOR>" and on a win the gold `+<payout> <unit>` (jingle), on
     a loss `-<bet> <unit>` in grey. The whir is the slots spin sound (its
     clunks are not aligned to anything here). Gone after ~6-7.5 s. Looks
     the same on Windows and Linux; clicks pass through. Unticking "Roulette
     wheel widget" hides a running wheel at once.
   - [ ] Custom sounds & videos (M5): open the drawer; "Add sound" / "Add
     video" are greyed out with the hint until "I won't breach copyright" is
     ticked; the window does not change size when the drawer opens, closes or
     the list grows. "Add sound" opens the OS file dialog (Windows; Linux with
     the desktop portal, else Godot's dialog) showing only `.wav/.ogg/.mp3`;
     "Add video" only `.ogv`. Added items appear with Preview / Remove; Preview
     plays a sound at the Effects volume (move the slider: it follows) and,
     after Start, a video centered and scaled to fit the overlay (aspect kept,
     click-through, gone when it ends). A channel-point reward named exactly
     like an item plays it. Remove deletes the copy in the data folder's
     `custom_media/` (not the original). An `.mp4` shows the ffmpeg command in
     red. Adding a large `.ogv` (hundreds of MB) shows "Copying ..." while the
     window stays responsive (drag it, switch tabs). With a custom data folder
     in `settings.ini` and files left in `user://custom_media/` by an older
     version, they move into the data folder at the next start and still play.
     Check on Windows and Wayland.

## Turn Stream Off (OBS)

Ends the stream through OBS WebSocket v5 (`NoOBSWS.stop_stream`, request
`StopStream`) after Dario's 10 s countdown banner and sound
(`RSAlertOverlay.initialize_stop_streaming`, `DURATION` 10 s,
`sfx_alert_digital_clock_bip.wav`). No cancel: the bar's close button is hidden
and there is no other cancel control. A premium Bits effect with one trigger
(default off, its own toggle on the config window's Interactions tab): the `Turn Stream Off`
Power-up ("\"Turn Stream Off\" Power-up" toggle,
`RSSettings.turn_stream_off_power_up_enabled`; through the nivek relay's
Power-up event path only, tables above). No Channel Points reward, chat
command or Extension SKU triggers it: a `Shut down stream` reward redemption
does nothing (`turn_stream_off_reward_retired`). On-stream wording never says
buy, spend, purchase or donate about Bits.

- One countdown at a time: a trigger while a Turn Stream Off countdown bar is
  up starts nothing (no second bar, no second `StopStream`); it is logged
  ("... ignored: a countdown is already running") and counted in
  `RSCustom.turn_stream_off_overlapping` (`turn_stream_off_overlap_one_countdown`).
  A paid Power-up ignored this way keeps its id in `paid_seen`.
- OBS host, port and password: config window, Advanced tab, "OBS WebSocket v5 connection" drawer
  (collapsed by default, password field secret, no reveal button), saved to
  `settings.tres` as `obs_websocket_url` / `obs_websocket_port` /
  `obs_websocket_password`. Enter in a field or the primary button saves
  them. This drawer is the only place the password is edited (the old
  settings panel, `pnl_rs_setting`, no longer has a password field).
- Connection (`NoOBSWS.sync_turn_stream_off_connection`): only after Start,
  only while the Turn Stream Off toggle is on and the host/port are set.
  Turning it on at runtime connects, turning it off disconnects. If OBS is
  not connected when a countdown ends, `stop_stream` connects then (up to
  5 s), still only while the toggle is on and the host/port are set.
  The rest of the OBS module (floating-menu OBS buttons, indicators) stays
  disabled.
- Stopping it during the countdown (what the code does; there is still no
  cancel button): the countdown bar always runs to the end; what can change is
  whether `StopStream` is sent when it does.
  - Turning the toggle off closes the OBS socket at once; at the end
    `stop_stream` finds OBS not connected and the toggle off, so it sends
    nothing and logs "StopStream not sent: ... the Turn Stream Off toggle is
    off" (`stop_stream_failed`).
  - Clearing the OBS host (or port) **and saving it** (Enter in the field, or
    the primary button) closes the socket; at the end `stop_stream` cannot
    connect ("OBS WebSocket host or port missing", then "StopStream not sent:
    could not connect to OBS") and sends nothing. Editing the field without
    saving changes nothing.
- OBS close codes are logged with their reason (e.g. 4009 "Authentication
  failed." for a wrong password). The password and anything derived from it
  (the Identify authentication string) are never logged
  (`turn_stream_off_no_secret_logged`).
- Settings: before the feature got its name, PR #66 builds saved the
  Power-up toggle under another key (listed in
  `RSSettings.LEGACY_RENAMED_KEYS`). An older `settings.tres` with that key
  loads its value into `turn_stream_off_power_up_enabled` (`RSSettings._set`;
  nothing is reset, the OBS fields keep their values) and is saved once with
  the new key (`settings_turn_stream_off_migration`,
  `upgrade_turn_stream_off`). The removed `Shut down stream` reward toggle's
  key, `shut_down_stream_reward_enabled`, is a retired key: an older
  `settings.tres` holding it loads cleanly (nothing else reset), the key is
  ignored and the next save drops it (`settings_retired_shut_down_stream_reward`,
  `upgrade_turn_stream_off` `retired_key_*`).

## Custom media (M5)

Streamers' own sounds and videos. Store: `classes/RSCustomMedia.gd` (no
`class_name`; `RS.custom_media` is bound to `RS.settings` and saves through
`RS.save_settings()` after each import or remove). Playback:
`classes/RSCustomMediaPlayer.gd` (no `class_name`; `RS.custom_media_player`,
created under Modules at launch; it opens no connection and receives no
events). UI: the "Custom sounds & videos" drawer in the config window.

- **Config window drawer** ("+ Custom sounds & videos", right below the OBS
  drawer). Collapsed by default and again whenever the window hides; it opens
  inside the scroll area, so the window is never resized (opening, closing,
  adding and removing items included; `config_custom_media_drawer`,
  `config_shown_once`). Inside:
  - the copyright agreement checkbox "I won't breach copyright" with the full
    agreement text under it (`custom_media_copyright_agreed`, default off; a
    toggle like the others, saved by the debounced autosave);
  - an optional name field (blank = the file name; the name is also the
    channel-point reward title that plays it);
  - "Add sound" (`.wav` / `.ogg` / `.mp3`) and "Add video" (`.ogv`): a file
    dialog on the whole file system (the OS dialog where Godot has one).
    Both are disabled, and the status line says why, until the agreement is
    ticked;
  - a status line: green after an add / remove / preview, red with the reason
    when one fails (unsupported file with the ffmpeg command, damaged file,
    failed settings save, ...);
  - the formats note and the ffmpeg command in a selectable read-only field:
    `ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv`;
  - one row per item: name (kind, or "can't play" with the reason in the
    tooltip), **Preview** (plays it now; a video only once the overlay is
    started, since the overlay draws nothing before Start) and **Remove**
    (stops it, removes it from the list, deletes its copy; the original file
    is never touched).
- **Playback.** Sounds play on the Effects bus, so the "Effects volume"
  slider scales them; each player is freed when it finishes (at most 8 at
  once). Videos play on their own overlay layer (CanvasLayer 100, under the
  jumpscare) in a full-screen AspectRatioContainer: scaled to fit, aspect kept,
  centered; one video at a time (a new one replaces it); hidden and its stream
  dropped when it finishes. Everything ignores the mouse, so click-through is
  unchanged (`custom_media_playback`).
- **Triggers.** A channel-point reward titled exactly like an item plays it
  (exact, case-sensitive). Built-in reward titles win; the Cheer! title and
  Kevin's titles (with the extras on) too. Generic, not a Kevin extra, not
  paid (no thanks banner). In code: `RS.custom_media_player.play_by_name("Honk")`
  or `play(id)`.
- **Fallback.** A missing, empty, hand-edited or undecodable file is refused
  up front (Preview shows why in red; a reward does nothing and logs a
  warning line); a video that doesn't start playing within 1.5 s, or plays but
  shows no decoded frame within 30 frames (~0.5 s at the 60 fps cap; a good
  header with a damaged body, #78 low), is hidden and freed again (reason
  "failed", the warning says why). The no-frame check is skipped headless,
  where no frame texture is ever made (`RSCustomMediaPlayer.require_video_frame`
  / `requires_video_frame`). No error is raised either way
  (`custom_media_playback`, `custom_media_no_frame_fallback`).
- **Picker after close** (#78 low). A file picked in the native file dialog
  after the config window was closed (the dialog can outlive it) is ignored:
  nothing is imported or saved (`RSWinConfig._on_custom_media_file_selected`,
  `custom_media_pick_ignored_hidden`).

- **Local only.** Files are copied into `custom_media/` in the data folder
  (`RSSettings.data_dir`, the folder `settings.tres` is in; without a custom
  data folder in `settings.ini` that is `user://custom_media/`, as before) on
  the streamer's PC and played from there; nothing is uploaded or hosted. The
  folder is created at the first import (or the move below), never at launch
  otherwise (`custom_media_root_follows_data_dir`, `custom_media_defaults`).
  If `settings.ini` is later pointed at a different custom data folder, move
  `custom_media/` together with `settings.tres`: the move below only covers
  `user://custom_media/`, not an earlier custom data folder, so media left
  behind there no longer plays.
- **Moving old media** (`RSCustomMedia.start_migration`, at launch in the
  background). With a custom data folder, files an older version left in
  `user://custom_media/` are moved into the data folder. Each is copied to a
  `.part` name, compared byte for byte, renamed into place, and only then is
  the original deleted. Nothing is overwritten: a file of the same name with
  other bytes is kept as `name_2.ext` (registry entries renamed and saved
  before the old file goes); one with the same bytes is not copied twice. A
  file that can't be moved (unreadable, disk full) stays and keeps playing
  from the old folder; the next start tries again, and leftover `.part`
  files are removed. A data folder that can't be written (or is the old
  folder through a symlink) keeps the old folder in use. Other files in the
  old folder are never touched; it is removed once empty. Skipped while
  settings can't be saved that session (`custom_media_migration_move`,
  `_collision`, `_interrupted`, `_rerun`, `_fallback`).
- **Background copy.** Adding a file copies it on a background thread
  (`import_file_async`), so a large video doesn't freeze the window; the status
  line says "Copying ...", both Add buttons are disabled until it is done
  (also while old media is being moved), and the item appears when the copy
  is complete and saved. Quitting mid-copy removes the partial copy and adds
  nothing (`custom_media_async_import`).
- **Copyright agreement.** `RSSettings.custom_media_copyright_agreed`
  (default false). Every import is refused until it is true
  (`custom_media_agreement_gate`).
- **Formats.** `.wav`, `.ogg` (Vorbis), `.mp3` and `.ogv` (Ogg Theora).
  Anything else is refused with the conversion command
  `ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv` (and an `.ogg`
  command for audio formats such as `.flac`); a file whose header doesn't
  match its extension is refused too (`custom_media_unsupported_ffmpeg_hint`).
  Size caps: 100 MB audio, 1 GB video.
- **Registry.** `RSSettings.custom_media_entries`: `{id, name, kind
  ("audio"/"video"), file}`, `file` being a bare generated name inside the
  media folder. Old `settings.tres` files have no key for either field and
  load false / empty; defaults are never written, so the file gains no lines
  (`custom_media_persist_remove`, `custom_media_defaults`,
  `custom_media_not_written`).
- **Safety.** Sources must be absolute paths with no `..`; missing and empty
  files are refused. Stored names are lower case `[a-z0-9_-]` + extension,
  collision-free (`_2`, `_3`, ... compared case-insensitively, as on
  Windows) and never a Windows device name. A hand-edited entry pointing
  outside the folder never loads and removing it touches no file
  (`custom_media_path_guard`).
- **Loaders** (Godot 4.6 runtime loaders, no import step):
  `AudioStreamWAV.load_from_file`, `AudioStreamOggVorbis.load_from_file`,
  `AudioStreamMP3.load_from_file`, and a `VideoStreamTheora` whose `file` is
  the copy in the media folder (`custom_media_formats_load`). Audio is
  decoded at import (a file Godot can't decode is removed again); video is
  only header-checked (Ogg + Theora header), because Theora frames decode only
  in a playing VideoStreamPlayer. A video with a good header and damaged
  frames is caught by the player instead (see Fallback: not starting, or no
  frame within the poll).
- **Failed saves** (#77 low). When saving the settings after an import or
  remove fails (e.g. settings saves are blocked), the change is rolled back:
  the import's copy is deleted, a removed entry comes back with its file, and
  the result is an error (`save_failed`) that the drawer shows in red; it is
  never reported as done (`custom_media_persist_failure`).
- **Platform**: same on Linux and Windows (paths through
  `ProjectSettings.globalize_path`, case-insensitive collision check, Windows
  reserved names avoided).

## Diagnostics upload (opt-in)

Lets Kevin read a streamer's errors without asking them to find log files.
Code: `classes/RSDiagnostics.gd` (`RS.diagnostics`, created in
`RSMain.start_everything`; it opens nothing until a report is sent). UI: the
Diagnostics rows on the config window's Advanced tab (§5).

- **Consent.** `RSSettings.share_diagnostics_enabled`, default **off**. While
  it is off nothing is ever sent: not at startup, not from the button, not
  from a direct `send_report` call (refused, `refused_off` counted). An older
  `settings.tres` has no key for it and loads it off; the default is never
  written, so the file gains no line. No migration.
- **Pairing.** The endpoint requires the device token (it answers 401
  without one). With the toggle on but no device token configured (env
  `NIVEK_DEVICE_TOKEN`, `nivek_relay.env` or the Start tab's field) nothing
  is collected or sent, neither from the button nor at startup
  (`send_report` refuses, `refused_no_token` counted); the status reads
  "Pair this overlay with a device token to send diagnostics" and the button
  is disabled. The toggle being off wins: then the status is "Turn on Share
  diagnostics first". Saving a token in the Start tab re-enables the button.
- **When.** Only two triggers: once per session right after "Save & Start
  Overlay" (`RSMain._start_sources` → `send_startup_report`, trigger
  `startup`), and the "Send diagnostics" button (trigger `manual`, allowed
  from config mode). No periodic or background uploads.
- **What.** Only log files (`*.log`, `*.txt`, never a name containing
  `settings`, `token` or `auth`) from Godot's log folder
  (`debug/file_logging/log_path`, `user://logs`) and the data folder's
  `logs/` (`RSSettings.get_logs_path`). The newest 3, each its last 64 KB
  (cut at a line start), at most 160 KB of text in all. Never `settings.tres`,
  custom media, sounds or videos: no other file is opened.
- **Sanitizing** (`RSDiagnostics.sanitize`, over-redacts on purpose):
  1. ANSI colour codes are stripped.
  2. Configured secrets are replaced verbatim, case-insensitively, longest
     first (3+ characters): the nivek device token (settings,
     `NIVEK_DEVICE_TOKEN`, `nivek_relay.env`), the Twitch client secret and
     client ID, Twitcher's in-memory access and refresh tokens, the OBS
     password → `<redacted>`.
  3. Generic patterns: `Authorization:` header values, `oauth:...`, IRC
     `PASS`, `Bearer` / `Basic` credentials, URL user info and secret query
     parameters (`code`, `state`, `*token`, `client_secret`, `password`, ...),
     JSON and `key=value` / `key: value` values whose key mentions a token,
     secret, password, OAuth, authorization, API key, cookie, signature, salt
     or challenge; JSON / `key=value` values whose key names a user, login,
     name, display name, broadcaster, channel, raider, gifter, recipient,
     sender, moderator, room ID, message or text (anywhere in the key, so IRC
     tags such as `display-name=`, `user-id=`, `msg-param-login=` too) and
     numeric user IDs in JSON; IRC lines after the verb (`PRIVMSG`, `JOIN`,
     `USERNOTICE`, `CLEARCHAT`, ...), IRC numeric replies carrying nicks
     (`353` NAMES list, welcome), `nick!user@host` and `<login>.tmi.twitch.tv`;
     channels written as `#name`; e-mail addresses; JWTs; RSVetting chat and
     Impersonate lines; this app's and Twitcher's own name-carrying lines
     ("Channel points redeemed. X", "Chat identity -> X", "Chat of X",
     "Twitch sign-in: X", "X joined", "Adding user X", "destructibles_names(X)",
     shoutout lines, "from X" / "by X" in follow, sub, raid, cheer and Power-up
     lines, localized display names included, `@mentions`); home folders
     (`C:\Users\<user>`, `/home/<user>`, `/Users/<user>`) and drives mounted
     under the account name (`/media/<user>`, `/run/media/<user>`).
  4. Known names → `<user>`, after the patterns and as whole words only
     (case-insensitive; not next to a letter, digit, `_` or non-ASCII
     character), so a chatter called `home` or `secret` can't break the
     home-folder or `client_secret=` patterns: the broadcaster name and ID,
     every known chatter and viewer cached this session (`RSUserMng` known
     and unknown: logins, display names and 6+ digit user IDs, and the
     `<id>_<login>.json` files in the users folder; an `<id>_<login>` word
     goes when either part is known), the OS account name (`USERNAME`,
     `USER`, `LOGNAME`; the `HOME` / `USERPROFILE` folder name only when it
     is one of those). No cap on the number of names (looked up in a set).
  5. Any 24+ character run of letters, digits, `_` or `-` with both a letter
     and a digit (token-like) → `<redacted>`.
- **Endpoint** (nivek adds the receiving side):
  `POST https://peanutbudderbot.com/api/overlay/diagnostics`, derived from
  the relay URL as the relay resolves it (`NIVEK_RELAY_URL`,
  `nivek_relay.env`, `RSSettings.nivek_relay_url`): `wss` → `https`, `ws` →
  `http`, same host and port, path `/api/overlay/diagnostics`, query and user
  info dropped, so a self-hosted relay host is used; a blank relay URL gives
  the default; another scheme sends nothing. `NIVEK_DIAGNOSTICS_URL` (env or
  `nivek_relay.env`) overrides it. Headers: `Content-Type: application/json`,
  `User-Agent: RidiculousStream/<version>` and `Authorization: Bearer
  <device token>` (same lookup as the relay; required, see Pairing); the
  token is never in the body or URL. Body:
  `{"schema": 1, "app_version", "platform" (OS.get_name()), "engine",
  "sent_at" (ISO 8601 UTC), "trigger": "manual" | "startup",
  "logs": [{"name": <file name only>, "content": <sanitized text>}]}`.
  Any 2xx is "Sent"; 401 shows "Device token rejected, pair again", 413
  "Report too large", 429 "Try again in N min" (Retry-After seconds, rounded
  up; without it a generic retry message), anything else "Failed: ..." in the
  status, with no popup. With no log file, or only blank ones, nothing is
  sent and the status reads "No log files to send". Nothing logs a token, secret or the body (one info line with the
  byte count and the endpoint host).
- **Platform**: same on Windows and Linux (`HTTPRequest`, paths through
  `ProjectSettings.globalize_path`).
- **Tests**: smoke `config_diagnostics`, `diagnostics_off_sends_nothing`,
  `diagnostics_manual_sanitized`, `diagnostics_startup_off`,
  `diagnostics_startup_on`, `diagnostics_no_token`, `diagnostics_endpoint`,
  `diagnostics_sanitize`, `diagnostics_name_boundaries`, `diagnostics_word_names`,
  `diagnostics_no_logs`, `diagnostics_http_status`, `settings_share_diagnostics_default` (loopback stub server, no real
  network); upgrade `share_diagnostics_default`, `share_diagnostics_saved_off`.
