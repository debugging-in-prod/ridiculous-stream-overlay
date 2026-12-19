# upgrade_v2 fixture

`data/settings.tres` as a build of PR #66 saved it before its feature was
renamed to "Turn Stream Off": the `upgrade_v1` settings plus the two opt-in
toggles of that build, both on, with the Power-up toggle under its old key
`stream_blackout_bits_enabled` (now `turn_stream_off_power_up_enabled`, see
`RSSettings.LEGACY_RENAMED_KEYS`) and the "Shut down stream" reward toggle
`shut_down_stream_reward_enabled` (since removed: a retired key, listed in
`RETIRED_KEYS` / `RETIRED_KEYS_FROM_V2` in `tests/upgrade_check.gd`).
**Every value is a fake dummy**, as in `upgrade_v1`.

Used by `tests/run_upgrade.sh <godot> upgrade_turn_stream_off` (check case
`turn_stream_off_migrate` in `tests/upgrade_check.gd`). The other user files
(`settings.ini`, `auth.conf`, `encryption_key.cfg`, the relay cursor) are
staged from `upgrade_v1/user/`, unchanged.

The checks: the old key's value (true) loads into the new key and the config
toggle shows it; the OBS WebSocket values keep theirs; OBS is not connected
(the overlay is not started); every save writes
`turn_stream_off_power_up_enabled = true` and drops the old key and the
retired reward key; every other fixture value round-trips as in
`upgrade_preserve`.

`max_messages_in_chat = 42` (a retired key, see `upgrade_v1/README.md`) is
kept so the retired-key checks run on this fixture as well.

`tests/fixtures/.gdignore` keeps the Godot editor from importing these files.
Don't edit this fixture for a later format change; add an `upgrade_v3` instead.
