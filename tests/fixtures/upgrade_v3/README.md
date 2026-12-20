# upgrade_v3 fixture

`settings.tres` in the format saved since the cut-off detection and the
unknown-key preservation (#48): the `upgrade_v1` settings plus the two marker
lines every save now writes, `settings_file_begin = true` (first property) and
`settings_file_end = true` (last property, see `RSSettings.is_cut_off`).
**Every value is a fake dummy**, as in `upgrade_v1`. The other user files
(`settings.ini`, `auth.conf`, `encryption_key.cfg`, the relay cursor) are
staged from `upgrade_v1/user/`, unchanged.

| File | Case | Notes |
|---|---|---|
| `data/settings.tres` | `upgrade_newer_keys` (check case `newer_keys`) | Also holds four keys this version doesn't know, as a newer version could write them (`newer_version_note`: a string with quotes and a newline; `newer_version_list`: a typed array; `newer_version_map`: a dictionary; `newer_version_count`: an int), placed before the end marker as the saver writes them; the retired `max_messages_in_chat = 42`; and a `;` comment line. `tests/run_upgrade.sh` stages it with CRLF line endings and without the final newline (git keeps the repo copy LF, `.gitattributes`), so the boot also proves those don't make a complete file look cut off. |
| `truncated/settings_truncated.tres` | `upgrade_truncated` (check case `truncated`) | The same file cut off between two properties, right after `nivek_device_token` (the broadcaster, the Twitch app credentials, the newer keys and the end marker are missing). Godot's loader still loads it; the begin marker without the end marker marks it cut off, so it is kept byte-identical, backed up, and every save is refused. |

The checks for `upgrade_newer_keys`: the file loads as not cut off and not
quarantined; every value round-trips as in `upgrade_preserve`, including the
four unknown keys (same values after every save, compared by loading the saved
file), the retired key is dropped, and the saved file starts with the begin
marker and ends with the end marker.

`tests/fixtures/.gdignore` keeps the Godot editor from importing these files.
Don't edit this fixture for a later format change; add an `upgrade_v4` instead.
