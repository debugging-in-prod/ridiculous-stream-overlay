# Built-in asset copyright audit (M5 item 1)

Status: **catalogued, waiting for Kevin's review.** Nothing was downloaded,
deleted, replaced or re-encoded. This document only records what is in the
repo and what is known about where it came from, so Kevin can decide what to
replace (ROADMAP.md, M5).

Checked against `main` @ 923d711 plus this branch, 2026-12-18.

## How it was checked

- Every tracked audio, image and video file outside `addons/` and
  `godot-patches/` (`git ls-files`; 395 files). Fonts and the add-ons are
  summarised at the end.
- **Size / format**: the file on disk; audio/video formats and durations from
  a local `ffprobe` (no network).
- **Referenced by**: `git grep` of the file name in `*.gd`, `*.tscn`,
  `*.tres`, `*.json`, `project.godot` (not `.import` sidecars or docs), plus
  the dynamic loaders found by hand (`RSLoader.load_random_fart`,
  `msg_notification.gd`'s `sfx_notification_%02d.ogg`, `RSMain.play_sfx`'s
  `sfx_quack_0%s.ogg`). "unreferenced" means nothing in the repo loads it.
- **Provenance**: the commit that added the file (`git log --diff-filter=A
  --follow`), its commit message, and embedded metadata (Vorbis comments, ID3,
  RIFF INFO). Categories:
  - **original (procedural)**: made for this repo from scratch (synthesized).
  - **original (contributor)**: drawn by a contributor for this repo; original,
    but no written licence grant.
  - **upstream-iRad**: came with Dario De Vita's upstream project (the first
    commits, 2024-11 .. 2025-08); no source or licence recorded. The repo
    `LICENSE` (MIT, Dario De Vita) covers the code; it does not say the media
    is his or redistributable.
  - **third-party, licence unknown**: metadata names an outside author/site,
    but the licence is not recorded.
  - **likely copyrighted**: metadata or content points at a commercial source
    (stock library, game, TV, photo of real people).
  - **unknown**: added in this fork with no source recorded.

## Summary

`local_res/`: 85 media files, 16.7 MB.

| Provenance | Files |
|---|---|
| likely copyrighted | 17 |
| unknown | 16 |
| upstream-iRad | 26 |
| third-party, licence unknown | 10 |
| original (contributor) | 14 |
| original (procedural) | 2 |

Highlights (replace first; all are played by live effects):

1. **Fart sounds** (`local_res/farts/`, 20 files, `!fart` / random fart).
   Seven carry `copyright=Epidemic Sound` tags (`fart.ogg`, `fart1.ogg` ..
   `fart6.ogg`): Epidemic Sound licenses tracks to the subscriber for their own
   content, not for redistribution inside an app. The other 13 have no tags
   and came in the same commit. Treat the whole folder as to be replaced.
2. **Cheer! cheerleaders** (`local_res/cheer/cheer_girl_*.png`, 5 files,
   4.5 MB): `layout.json` says they were cut out of a 1280x720 `source.jpg`,
   i.e. a third-party photo / video frame of real people (copyright and
   likeness). Paid-adjacent effect (`Cheer!` reward, `RSCheer`).
   `applause.mp3` with it: source unknown.
3. **Jumpscare** (`scary-face-scaled.jpg`, `scream-clipped.ogg`): a **paid**
   effect (Bits Extension SKU `jumpscare_woman`, jumpscare Power-up). Source
   not recorded; jumpscare images are usually lifted from films or games.
4. **Beer Nye** (`beer-nye.ogv`, 5.1 MB, plus its unused source
   `beer-nye-30s.mp4`, 1.6 MB): a 30 s TV-style parody clip, source unknown.
5. **`war-thunder-kill-sound-effect.ogg`**: named after a Gaijin game sound.
   Unreferenced (its chat command was removed in e31cd5f), so it can go with
   no code change.
6. **freesound.org sounds with no recorded licence**: `sfx_can_01..04.ogg`
   (`Nox_Sound`, the can beans) and `sfx_notification_05..10.ogg`
   (`martcraft`, chat message sounds). Freesound licences range from CC0 to
   CC-BY (attribution needed) to CC-BY-NC (no commercial use, which matters
   once the overlay is monetized, M4). Look up each sound or replace it.
7. **Upstream-iRad sounds** (`sfx_alert_*.wav`, `sfx_boom.wav`,
   `sfx_notification_00..04.ogg`, `sfx_notification_discord.ogg`,
   `sfx_quack_01/02.ogg`, `sfx - Squeak.ogg`, `voic_beans_01.mp3`): no source
   recorded. `sfx_alert_siren.wav` was exported from FL Studio 11 (so made or
   edited by someone, not necessarily original). Ask Dario or replace.

Safe as they are: `local_res/slots/spin.ogg` and `win.ogg` (synthesized for
this repo), and AnihanShard's beans/cheese pixel art (original; get a one-line
licence OK from the contributor to be sure). The new test fixtures in
`tests/fixtures/custom_media/` are procedural (ffmpeg sine / testsrc).

Not in the repo but referenced by code (loaded from the user's data
`sfx/` folder or the gitignored `local_res/twist-it/`, so they exist only on
Kevin's PC and are silent for everyone else): `sfx_scissors.ogg`,
`sfx_chop_suey_by_Mika.ogg`, `mus_dunk-acino-song.mp3` (a song),
`sfx_yippee.ogg`, `twist-it/dick-twist.mp3` (`RSCustom.gd`). They are not
redistributed, but the commands that play them are channel-specific; with the
custom media store (M5 item 2) each streamer can bring their own instead.

Unreferenced in `local_res/` (removable without code changes once Kevin
agrees): `ball.png`, `beer-nye-30s.mp4`, `sfx_alert_loud_siren.wav`,
`sfx_alert_siren.wav`, `sfx_alert_submarine_alert.wav`, `snowflake-1.svg`,
`voic_beans_01.mp3`, `war-thunder-kill-sound-effect.ogg`.

Replacement note: three files are referenced from `rs_main.tscn`
(`sfx_quack_01.ogg`, `sfx_notification_discord.ogg`, `snowflake-2.svg`).
`rs_main.tscn` is not to be edited casually (CLAUDE.md), so replace those by
writing new content under the **same file name** (the scene keeps its
reference), or decide on a scene edit separately.

## `local_res/`

| Path | Format | Size | Referenced by | Provenance | Notes |
|---|---|---|---|---|---|
| `local_res/ball.png` | png | 34 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/bean_01.png` | png | 7 KB | `classes/RSGlobals.gd`, `local_res/beans/definition_bean_01.tres` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/bean_02.png` | png | 6 KB | `classes/RSGlobals.gd`, `local_res/beans/definition_bean_02.tres` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/bean_03.png` | png | 1 KB | `classes/RSCustom.gd`, `local_res/beans/definition_bean_03.tres` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/bean_04.png` | png | 1 KB | `classes/RSCustom.gd`, `instances/entries/entry_reward.tscn`, `local_res/beans/definition_bean_04.tres` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/bean_05.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/bean_06.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/beer-nye-30s.mp4` | mp4 | 1.6 MB | **unreferenced** | **likely copyrighted** | 30 s 480x360 clip ("Beer Nye", parody of a TV show intro); source unknown. The `.mp4` is the source of the `.ogv` and is not loaded by anything. (added 2026-08-30, fd30425) |
| `local_res/beer-nye.ogv` | ogv | 5.1 MB | `classes/RSCustom.gd` | **likely copyrighted** | 30 s 480x360 clip ("Beer Nye", parody of a TV show intro); source unknown. The `.mp4` is the source of the `.ogv` and is not loaded by anything. (added 2026-08-30, fd30425) |
| `local_res/can.png` | png | 278 KB | `classes/RSCustom.gd`, `classes/RSGlobals.gd`, `instances/pnl_user_live.tscn`, `local_res/beans/beans_can.tres`, `tests/chaos_bench.gd` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/cheese_01_swiss.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_02_swiss.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_03_swiss.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_04_cheddar.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_05_provolone.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_06_gouda.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_07_gouda.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_08_muenster.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_09_colbyjack.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/cheese_10_colbyjack.png` | png | 1 KB | `classes/RSCustom.gd` | **original (contributor)** | Commit e69d5e1 "feat: Beans & Cheese Artwork" by contributor AnihanShard (tiny pixel art). Original, but the contributor's licence grant is not written down. (added 2025-01-19, e69d5e1) |
| `local_res/granade_color.png` | png | 66 KB | `instances/objects/granade.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/grenade_adamgda2.png` | png | 5 KB | `instances/objects/granade.gd` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2025-06-03, ff012b4) |
| `local_res/knock.mp3` | mp3 | 109 KB | `RSCustom.knock` (`!knock`, via `RSLoader.load_sfx_from_sfx_folder`) | **unknown** | Source not recorded (ffmpeg / LAME re-encode, no tags). (added 2026-10-19, e4b7178) |
| `local_res/laser_emitter_ico.png` | png | 6 KB | `instances/objects/laser_emitter.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/scary-face-scaled.jpg` | jpg | 33 KB | `classes/RSCustom.gd` | **likely copyrighted** | Jumpscare image and scream; source not recorded (jumpscare memes are usually lifted from films or games). Paid effect (`jumpscare_woman` SKU, jumpscare Power-up). (added 2026-09-01, 76fdd3f) |
| `local_res/scream-clipped.ogg` | ogg | 16 KB | `classes/RSCustom.gd` | **likely copyrighted** | Jumpscare image and scream; source not recorded (jumpscare memes are usually lifted from films or games). Paid effect (`jumpscare_woman` SKU, jumpscare Power-up). (added 2026-09-01, 76fdd3f) |
| `local_res/sfx - Squeak.ogg` | ogg | 11 KB | `instances/physics_scene.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_danger.wav` | wav | 347 KB | `instances/physics_scene.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_digital_clock_bip.wav` | wav | 345 KB | `instances/alert_overlay.tscn`, `tests/smoke_all.gd` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_loud_siren.wav` | wav | 936 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_siren.wav` | wav | 478 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_submarine_alert.wav` | wav | 346 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_alert_wawawa.wav` | wav | 270 KB | `instances/pnl_notifications.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_boom.wav` | wav | 343 KB | `instances/objects/granade.tscn`, `instances/physics_scene.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_can_01.ogg` | ogg | 6 KB | `classes/RSGlobals.gd`, `local_res/beans/beans_can.tres` | **third-party, licence unknown** | Vorbis tag `ARTIST=Nox_Sound` (a freesound.org author); licence (CC0 / CC-BY / ...) not recorded. (added 2024-11-01, bb7b640) |
| `local_res/sfx_can_02.ogg` | ogg | 5 KB | `classes/RSGlobals.gd`, `local_res/beans/beans_can.tres` | **third-party, licence unknown** | Vorbis tag `ARTIST=Nox_Sound` (a freesound.org author); licence (CC0 / CC-BY / ...) not recorded. (added 2024-11-01, bb7b640) |
| `local_res/sfx_can_03.ogg` | ogg | 5 KB | `classes/RSGlobals.gd`, `local_res/beans/beans_can.tres` | **third-party, licence unknown** | Vorbis tag `ARTIST=Nox_Sound` (a freesound.org author); licence (CC0 / CC-BY / ...) not recorded. (added 2024-11-01, bb7b640) |
| `local_res/sfx_can_04.ogg` | ogg | 7 KB | `classes/RSGlobals.gd`, `local_res/beans/beans_can.tres` | **third-party, licence unknown** | Vorbis tag `ARTIST=Nox_Sound` (a freesound.org author); licence (CC0 / CC-BY / ...) not recorded. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_00.ogg` | ogg | 7 KB | `instances/msg_notification.tscn`, `instances/physics_scene.tscn`, `local_res/beans/definition_bean_01.tres`, `local_res/beans/definition_bean_02.tres`, `local_res/beans/definition_bean_03.tres`, `local_res/beans/definition_bean_04.tres` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_01.ogg` | ogg | 5 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_02.ogg` | ogg | 10 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_03.ogg` | ogg | 17 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_04.ogg` | ogg | 8 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_05.ogg` | ogg | 39 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_06.ogg` | ogg | 31 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_07.ogg` | ogg | 14 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_08.ogg` | ogg | 20 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_09.ogg` | ogg | 21 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`, chat message sound by user number) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_10.ogg` | ogg | 21 KB | `instances/msg_notification.gd` (`sfx_notification_%02d.ogg`) | **third-party, licence unknown** | Vorbis tags `ARTIST=martcraft`, `published by: freesound.org` (2022); licence not recorded (CC-BY would need attribution). (added 2024-11-01, bb7b640) |
| `local_res/sfx_notification_discord.ogg` | ogg | 7 KB | `classes/RSCustom.gd`, `rs_main.tscn`, `tests/chaos_bench.gd` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_quack_01.ogg` | ogg | 9 KB | `rs_main.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/sfx_quack_02.ogg` | ogg | 6 KB | `RSMain.play_sfx` (`sfx_quack_0%s.ogg`, random 1-2) | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/smoke-detector-chirp.ogg` | ogg | 13 KB | `classes/RSCustom.gd` | **unknown** | Source not recorded (ffmpeg / LAME re-encode, no tags). (added 2026-08-31, e31cd5f) |
| `local_res/snowflake-1.svg` | svg | 1 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2025-07-24, 42f20b3) |
| `local_res/snowflake-2.svg` | svg | 2 KB | `rs_main.tscn` | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2025-07-24, 42f20b3) |
| `local_res/voic_beans_01.mp3` | mp3 | 44 KB | **unreferenced** | **upstream-iRad** | Added by Dario De Vita (upstream iRad) in the first commits; no tags or source recorded. The repo LICENSE (MIT) is for the code and says nothing about media. (added 2024-11-01, bb7b640) |
| `local_res/war-thunder-kill-sound-effect.ogg` | ogg | 15 KB | **unreferenced** | **likely copyrighted** | Named after the War Thunder (Gaijin Entertainment) game sound. (added 2026-08-31, e31cd5f) |
| `local_res/cheer/applause.mp3` | mp3 | 158 KB | `classes/RSCheer.gd` | **unknown** | No tags; source not recorded. (added 2026-12-05, 5680716) |
| `local_res/cheer/cheer_girl_1_pink.png` | png | 964 KB | `classes/RSCheer.gd`, `local_res/cheer/layout.json` | **likely copyrighted** | Cut out of a 1280x720 `source.jpg` (see `local_res/cheer/layout.json`), i.e. a third-party photo or video frame of real people. (added 2026-12-05, 5680716) |
| `local_res/cheer/cheer_girl_2_blue.png` | png | 830 KB | `classes/RSCheer.gd`, `local_res/cheer/layout.json` | **likely copyrighted** | Cut out of a 1280x720 `source.jpg` (see `local_res/cheer/layout.json`), i.e. a third-party photo or video frame of real people. (added 2026-12-05, 5680716) |
| `local_res/cheer/cheer_girl_3_yellow.png` | png | 979 KB | `classes/RSCheer.gd`, `local_res/cheer/layout.json` | **likely copyrighted** | Cut out of a 1280x720 `source.jpg` (see `local_res/cheer/layout.json`), i.e. a third-party photo or video frame of real people. (added 2026-12-05, 5680716) |
| `local_res/cheer/cheer_girl_4_purple.png` | png | 947 KB | `classes/RSCheer.gd`, `local_res/cheer/layout.json` | **likely copyrighted** | Cut out of a 1280x720 `source.jpg` (see `local_res/cheer/layout.json`), i.e. a third-party photo or video frame of real people. (added 2026-12-05, 5680716) |
| `local_res/cheer/cheer_girl_5_orange.png` | png | 867 KB | `classes/RSCheer.gd`, `local_res/cheer/layout.json` | **likely copyrighted** | Cut out of a 1280x720 `source.jpg` (see `local_res/cheer/layout.json`), i.e. a third-party photo or video frame of real people. (added 2026-12-05, 5680716) |
| `local_res/farts/fart.ogg` | ogg | 42 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart1.ogg` | ogg | 145 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart10.ogg` | ogg | 16 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart11.ogg` | ogg | 86 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart12.ogg` | ogg | 11 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart13.ogg` | ogg | 133 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart14.ogg` | ogg | 271 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart15.ogg` | ogg | 109 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart16.ogg` | ogg | 109 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart17.ogg` | ogg | 51 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart18.ogg` | ogg | 37 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart19.ogg` | ogg | 10 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart2.ogg` | ogg | 62 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart3.ogg` | ogg | 39 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart4.ogg` | ogg | 101 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart5.ogg` | ogg | 48 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart6.ogg` | ogg | 52 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **likely copyrighted** | Vorbis tags `copyright=Epidemic Sound` ("Farts, Designed, ..."): Epidemic Sound tracks are licensed to the subscriber, not for redistribution in an app. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart7.ogg` | ogg | 8 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart8.ogg` | ogg | 15 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/farts/fart9.ogg` | ogg | 136 KB | `RSLoader.load_random_fart` (lists the folder; `!fart` etc.) | **unknown** | No tags; added in the same commit (2919ed3) as the Epidemic Sound files, mixed sample rates (24/44.1/48 kHz) suggest several sources. (added 2026-09-04, 2919ed3) |
| `local_res/slots/spin.ogg` | ogg | 31 KB | `classes/RSRoulette.gd`, `classes/RSSlots.gd`, `tests/smoke_all.gd` | **original (procedural)** | Commit 3218da0: "original, synthesized". (added 2026-12-05, 3218da0) |
| `local_res/slots/win.ogg` | ogg | 29 KB | `classes/RSRoulette.gd`, `classes/RSSlots.gd`, `tests/smoke_all.gd` | **original (procedural)** | Commit 3218da0: "original, synthesized". (added 2026-12-05, 3218da0) |

## `assets/jumpscares/`

Added after the audit above (not in its counts). All six files are **original
(procedural)**: generated by `tools/generate_jumpscare_assets.py`; how each one
is made is in [`assets/jumpscares/README.md`](../assets/jumpscares/README.md).
Referenced by `classes/RSJumpscareFx.gd` (the Gravescreamer and The Lurker).

## UI art (`ui/sprites/`, project icon, `lib/games_info/`)

| Path | Format | Size | Referenced by | Provenance | Notes |
|---|---|---|---|---|---|
| `icon.png` | png | 1 KB | `project.godot` (`config/icon`), `instances/btn_floating_menu.tscn`, `instances/entries/entry_beans.tscn`, `instances/entries/entry_game_list.tscn` (+ a few scenes by uid) | **upstream-iRad** | Project icon. (added 2024-11-01, bb7b640) |
| `icon.svg` | svg | 1 KB | **unreferenced** (the `icon.svg` hits are the add-ons' own icons) | **upstream-iRad** | Godot-style project icon (default Godot icon shape; Godot logo is CC BY 4.0). (added 2024-11-01, bb7b640) |
| `lib/games_info/itchio_icon.svg` | svg | 2 KB | `instances/entries/entry_game_list.gd`, `lib/games_info/ItchIOService.gd`, `lib/games_info/pnl_itchio_app_info.tscn` | **third-party trademark** | itch.io logo. (added 2025-07-05, f9147ff) |
| `lib/games_info/steam_icon.png` | png | 1 KB | `lib/games_info/SteamService.gd` | **third-party trademark** | Steam logo (Valve trademark). (added 2025-07-05, f9147ff) |
| `ui/sprites/arrow.png` | png | 8 KB | `instances/the_wheel_of_random.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/btn_check.png` | png | 2 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/btn_refresh.png` | png | 2 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/btn_settings.png` | png | 2 KB | `instances/settings/pnl_settings.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/circle_empty.png` | png | 5 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/circle_full.png` | png | 4 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/close.png` | png | 4 KB | `instances/alert_bar.tscn`, `instances/the_wheel_of_random.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/flare_01_0.png` | png | 18 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/ico_decline.png` | png | 2 KB | `instances/notification_vetting_reward.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/ico_decline_all.png` | png | 2 KB | `instances/notification_vetting_reward.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/ico_tick.png` | png | 1 KB | `instances/notification_vetting_reward.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/ico_tick_double.png` | png | 1 KB | `instances/notification_vetting_reward.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/ico_warn.png` | png | 3 KB | `instances/notification_vetting_reward.tscn`, `instances/settings/pnl_vetting.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/info.png` | png | 5 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/jelly-beans.svg` | svg | 2 KB | `instances/btn_floating_menu.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2025-07-24, 42f20b3) |
| `ui/sprites/led.png` | png | 3 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/line.png` | png | 2 KB | `instances/notification_vetting_reward.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/line_dashed.png` | png | 2 KB | `instances/objects/laser_emitter.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/line_dotted.png` | png | 2 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/loading.png` | png | 2 KB | `instances/pnl_rewards.tscn`, `instances/settings/pnl_settings.tscn`, `instances/settings/pnl_vetting.tscn`, `instances/utils/pnl_loading_simple.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/menu.png` | png | 5 KB | `classes/RSSubMenuButton.gd` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/quit.png` | png | 5 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/raid_icon.png` | png | 12 KB | `instances/entries/entry_user.tscn`, `instances/pnl_user_live.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/scroll-quill.svg` | svg | 2 KB | `instances/btn_floating_menu.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2025-07-24, 42f20b3) |
| `ui/sprites/scroll-unfurled.svg` | svg | 2 KB | `instances/btn_floating_menu.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2025-08-01, baea124) |
| `ui/sprites/sword-brandish.svg` | svg | 1 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2025-07-24, 42f20b3) |
| `ui/sprites/twitch_user_profile_pic.png` | png | 6 KB | `instances/entries/entry_user.tscn`, `instances/pnl_user_live.tscn`, `instances/users/pnl_twitch_user_info.gd`, `instances/users/pnl_twitch_user_info.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/wheel_rim.png` | png | 239 KB | `instances/the_wheel_of_random.tscn` | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/yag_del_light.png` | png | 17 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |
| `ui/sprites/yag_led_light.png` | png | 34 KB | **unreferenced** | **upstream-iRad** | Upstream UI art; source not recorded. (added 2024-11-01, bb7b640) |

## `ui/icons/` (210 files) and `ui/rewards_icons/` (66 files)

Summarised, not listed per file:

- `ui/icons/bootstrap_icons/` (~190 PNG/SVG): **Bootstrap Icons** (MIT
  licence, redistributable with the licence notice). The SVGs came with
  upstream (Dario De Vita), the PNG renders were added by Robbie Lodico. The
  MIT notice is not in the repo; add Bootstrap Icons' `LICENSE` next to them.
  Brand glyphs among them (`twitch`, `steam`, `unity`) are trademarks
  (nominative use only). About 70% are unreferenced.
- `ui/icons/*.png` (~20, upstream-iRad): effect icons (`granade`, `gravity`,
  `laser`, `nuke`, `pixelate`, `sword`, `zerog`, `beans`, `mic_*`, ...), source
  not recorded; plus third-party logos `obs_logo.png`, `icon-github.png`,
  `brave_on/off.png` (trademarks, nominative use) and upstream branding
  `icon_irad.png`.
- `ui/rewards_icons/` (66 PNG, upstream-iRad): Dario's channel-point reward
  icons ("Impersonate iRadDev", "Raid kani_dev", ...), three sizes each.
  Source not recorded. Only `remove the cig break overlay1.png` is referenced
  (`instances/btn_floating_menu.tscn`); the other 65 are unused and
  channel-specific, so they can go.

## Fonts (`ui/fonts/`, not media but shipped)

- SIL Open Font License with the licence file present: `baloo`, `caroni`,
  `fira-code`, `josefin-sans`, `muli`, `rubik`, `source-code-pro`. Fine.
- `jetbrains_mono_ttf` (used by 5 scenes/themes): JetBrains Mono is OFL, but
  the licence file is **missing**; add it.
- `Lilly` (Apostrophic Labs freeware): no re-release / repackaging without
  written permission. Unused; remove.
- `playtime-with-hot-toddies`: Font Squirrel's note says it came with **no
  licence**. Unused; remove.

## Add-ons

`addons/godot-rapier2d`, `kanban_tasks` and `script-ide` ship
icons/images with their own `LICENSE` files (third-party, MIT-style). Out of
scope for replacement; keep their licences with them.

## Next steps (for Kevin)

1. Decide per highlight above: replace, keep (with a licence found), or drop.
2. For replacements: original or CC0 material only, made or picked by a
   person (no downloads by the agent); record the source and licence in this
   file when a file is replaced.
3. Remove the unreferenced and unused files listed above (no code changes).
4. Add the missing licence notices (Bootstrap Icons, JetBrains Mono).
