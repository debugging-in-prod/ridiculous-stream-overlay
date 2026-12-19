# custom_media fixtures

Tiny procedural media for the custom media smoke checks
(`custom_media_formats_load`, `custom_media_unsupported_ffmpeg_hint`,
`custom_media_path_guard`, `custom_media_persist_remove`,
`config_custom_media_drawer`, `custom_media_persist_failure`,
`custom_media_migration_*`, `custom_media_async_import`,
`custom_media_playback` in `tests/smoke_all.gd`). The interrupted-migration
check relies on `tone_440hz.wav` being larger than 10000 bytes and
`tone_660hz.ogg` smaller (its fault threshold sits between them). Original (generated locally with ffmpeg from sine tones
and the `testsrc` pattern); no downloaded or third-party material, so they stay
valid after the `local_res/` copyright clean-up (`docs/ASSET_AUDIT.md`).

`tests/fixtures/.gdignore` keeps Godot from importing them; the smoke test
reads the raw bytes, copies them into a throwaway folder and imports them
through `classes/RSCustomMedia.gd` like a streamer's own files.

| File | Format | Size |
|---|---|---|
| `tone_440hz.wav` | PCM s16le, 22.05 kHz mono, 0.5 s | 22 KB |
| `tone_660hz.ogg` | Ogg Vorbis, 22.05 kHz mono, 0.5 s | 4 KB |
| `tone_880hz.mp3` | MPEG-2 Layer III 32 kbit/s, 22.05 kHz mono, no ID3 tag | 2 KB |
| `testsrc_64x48.ogv` | Ogg Theora 64x48 10 fps + Vorbis mono, 1 s | 11 KB |

Regenerate (any ffmpeg with libvorbis, libmp3lame and libtheora):

```sh
ffmpeg -f lavfi -i "sine=frequency=440:duration=0.5:sample_rate=22050" -ac 1 -c:a pcm_s16le -fflags +bitexact -map_metadata -1 tone_440hz.wav
ffmpeg -f lavfi -i "sine=frequency=660:duration=0.5:sample_rate=22050" -ac 1 -c:a libvorbis -q:a 2 -fflags +bitexact -map_metadata -1 tone_660hz.ogg
ffmpeg -f lavfi -i "sine=frequency=880:duration=0.5:sample_rate=22050" -ac 1 -c:a libmp3lame -b:a 32k -id3v2_version 0 -write_xing 0 -fflags +bitexact -map_metadata -1 tone_880hz.mp3
ffmpeg -f lavfi -i "testsrc=size=64x48:rate=10:duration=1" -f lavfi -i "sine=frequency=440:duration=1:sample_rate=22050" -c:v libtheora -q:v 6 -g:v 64 -c:a libvorbis -q:a 2 -ac 1 -fflags +bitexact -map_metadata -1 -shortest testsrc_64x48.ogv
```
