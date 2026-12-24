# upgrade_v1 fixture

User data as the previous release wrote it (format at 44d70fa, the commit
before the settings-preservation work), for `tests/run_upgrade.sh`. **Every
value is a fake dummy**; nothing here is a real token, id or secret.

`tests/fixtures/.gdignore` keeps the Godot editor from scanning or importing
these files. The wrapper copies them into a throwaway dir before Godot starts.

| File | Staged as | Notes |
|---|---|---|
| `user/settings.ini.in` | `user://settings.ini` | `@DATA_DIR@` is replaced with an absolute temp dir (with a space in its name), so the data folder is separate from `user://` (the split layout). |
| `data/settings.tres` | `<data_dir>/settings.tres` | RSSettings text resource with the 44d70fa field set; only non-default values are written, as `ResourceSaver` does. |
| `user/auth.conf` | `user://auth.conf` | A leftover of the old direct Twitch sign-in. Nothing reads it any more; the wrapper checks that it is left untouched. |
| `user/encryption_key.cfg` | `user://encryption_key.cfg` | The old sign-in's key (all zeros), left untouched too. |
| `user/nivek_relay_cursor.txt` | `user://nivek_relay_cursor.txt` | |
| `corrupt/settings_garbage.tres` | `<data_dir>/settings.tres` | `upgrade_corrupt`: text that is not a resource. |
| `corrupt/settings_not_rssettings.tres` | `<data_dir>/settings.tres` | `upgrade_wrong_type`: a valid Gradient resource. |

The settings keep the run offline without blanking anything in memory:
`nivek_relay_url` is `""`, so the relay and the Twitch API client (which uses the
relay's address) are off even though a device token is set, and the upgrade
check never starts the overlay.

`client_id`, `client_secret`, `redirect_port` and `twitch_scopes` belonged to the
old direct Twitch sign-in (`RSSettings.LEGACY_TWITCH_KEYS`). They stay in the
fixture on purpose: an old file holding them must load without an error and
keep them unchanged through every save (`old_twitch_keys_kept`).

`max_messages_in_chat = 42` is a retired key (removed from `RSSettings` in
M1.5). It stays in the fixture on purpose as proof that an old file holding it
still loads; `tests/upgrade_check.gd` lists it in `RETIRED_KEYS`.

If a later release changes the settings format or location, add an
`upgrade_v2` fixture in the old format instead of editing this one, and keep
both cases in `tests/verify_isolation.sh`.
