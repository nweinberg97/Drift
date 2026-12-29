# Soundscape reference

`scapes.c` is the reference implementation of Temro's focus sounds. The Swift
`SoundGenerator` (Sources/Drift/Audio/FocusSound.swift) mirrors it line for
line, so you can tune a sound here, listen, then port the change.

```bash
cc -O2 -o scapes scapes.c -lm
./scapes 30 1.06 0.73 1.97 1.65 1.19 1.12 1.28 1.84 1.61 1.83 2.03 2.4   # seconds, then per-scape gains
# -> brown rain ocean fire lofi late cafe piano guitar bfocus bcalm bdeep (.wav)
ONLY="guitar" ./scapes 30 ...   # render just some
```

The gains match perceived loudness across scapes (A-weighted, about -26 dB;
the deepest sounds are held back so their peaks stay clean). If you change a
scape, re-measure and update `Soundscape.gain` in Swift.

`parity.sh` renders the music scapes with the app's own Swift generator and
checks them against these renders sample for sample (CI runs it on Linux with
Swift 5.10).
