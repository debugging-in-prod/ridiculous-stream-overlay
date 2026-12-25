# Jumpscare assets

Pictures and sounds of the Gravescreamer and The Lurker jumpscares, drawn on
screen by `classes/RSJumpscareFx.gd`.

**Original work.** Every file here is generated from code by
`tools/generate_jumpscare_assets.py` (Python 3, Pillow for the pictures, plain
Python for the sound samples, ffmpeg/libvorbis only to encode them). No photo,
recording, sample, font, AI image or other third-party material is used, so they
can be shipped with this repo.

Regenerate: `python3 tools/generate_jumpscare_assets.py`. The noise is seeded, so
the same tool versions give the same files.

| File | How it is made |
|---|---|
| `gravescreamer.png` | A head outline from a formula, shaded with blurred masks and value noise; ragged-ellipse sockets and mouth, triangle teeth, random-walk hair, cracks and black tears; contrast and grain on top. |
| `gravescreamer.ogg` | 1.4 s. Five detuned saw + sine voices (620-2350 Hz) with vibrato and jitter plus white noise, through three band-pass formants; a falling 133 to 38 Hz sine and a noise burst for the hit; tanh distortion. |
| `lurker_shade.png` | A radial alpha gradient, nearly opaque at the edges, with fine noise against banding. |
| `lurker_face.png` | The same head formula, blurred and lit only in the middle; oversized sockets, a drawn stitched smile, vertical noise smears. |
| `lurker_eyes.png` | Two blurred glows with a small disc and pupil, on the same canvas as the face. |
| `lurker.ogg` | 7.8 s. Beating sines (55 / 58.3 / 110.8 / 155.6 Hz) sinking in pitch, a quiet high cluster of three close sines, filtered noise shaped into wordless "whispers" panned left and right, sparse crackle; silence at 6.3 s, then two decaying 47 Hz thumps. |
