# basstap

Feel the bass of whatever your Mac is playing, through the trackpad.

basstap listens to your Mac's sound output and plays the bassline and the kicks on the trackpad's
haptic motor. Put on something bass-heavy, rest your fingers on the trackpad, and the sub rattles
under them while each kick thumps through.

It is one Swift file and an experiment, not a product. It was tested on one machine:
a 14-inch MacBook Pro (M1 Pro) on macOS 27.

## Try it

You need macOS 14.2 or later and a Force Touch trackpad (MacBooks from 2015, or a Magic Trackpad 2
or newer).

One line:

```bash
curl -fsSL https://raw.githubusercontent.com/w0rse/basstap/main/install.sh | sh
```

This downloads the latest release, puts it in `~/.local/bin/basstap` and starts it. The release is
one binary for Apple Silicon and Intel Macs, signed with a Developer ID and notarized by Apple.
Nothing needs sudo. The line runs [install.sh](install.sh), so you can read what it does first.

You can also download `basstap.zip` from the
[latest release](https://github.com/w0rse/basstap/releases/latest), unzip it and run `./basstap`
in Terminal.

Or build it yourself, which needs Xcode or the Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/w0rse/basstap.git
cd basstap
make
./basstap
```

The first run asks whether basstap may record system audio. Choose Allow: that is how it hears
what is playing. Nothing is recorded or saved. If you miss the prompt, switch basstap on under
System Settings > Privacy & Security > Screen & System Audio Recording > System Audio Recording
Only. A binary you build yourself gets a new signature on every `make`, so macOS asks again
after each one.

Then play music and rest your fingers on the trackpad. A meter in the terminal shows the bass
level, the note it hears, the frequencies the motor is playing, and each kick. Stop with Ctrl-C.

## Commands

| Command | What it does |
| --- | --- |
| `./basstap` | Follow system audio. |
| `./basstap sweep` | A tone gliding from 30 to 300 Hz, to find where your trackpad is strongest. |
| `./basstap tone 120` | A steady tone at 120 Hz. |
| `./basstap rattle 50` | A steady 50 Hz bass note the way it is played when following audio. |
| `./basstap kick` | Kick thumps at 87 bpm, with no audio involved. |

## Tuning

None of these need a rebuild.

| Option | Default | What it changes |
| --- | --- | --- |
| `--floor` | 75 | Half the frequency where your motor hits hardest. Run `sweep`, note the strongest frequency, and give half of it. |
| `--rattle` | 1.0 | How deeply the tone pulses at the bass note's own rate, 0 to 1. At 0 it is a smooth buzz. |
| `--sub` | 0.3 | Share of the strength given to the bass note at its real pitch, 0 to 1. |
| `--kick-level` | 1.0 | Strength of the thump on kicks, 0 to 2. |
| `--duck` | 1.0 | How far the bass steps back around a kick so the thump is felt, 0 to 1. |
| `--no-kick` | | No thump on kicks. |
| `--kick-sens` | 1.5 | How far the bass must jump over its recent average to count as a kick. Lower finds more kicks. |
| `--delay` | automatic | Milliseconds to hold the haptics back. By default basstap uses the delay your output device reports, so the thump lands with the sound on Bluetooth headphones too. Raise it if the haptics feel early, lower it if late. |
| `--pitch` | | Ignore the bass note and always vibrate at this frequency. |
| `--cutoff` | 150 | Low-pass frequency in Hz: what counts as bass. |
| `--gain` | 1.0 | Overall strength. The motor is never driven past its normal maximum. |
| `--external` | | Use an external Magic Trackpad instead of the built-in one. |

## How it works

```
system audio ──▶ low-pass ──▶ level + pitch + kicks ──▶ haptic motor ──▶ your fingers
(Core Audio tap)  (<150 Hz)                              (sine tones)
```

- **Hearing the audio.** A Core Audio process tap on everything the Mac is playing, mixed to mono.
- **Bass level.** The low-passed signal's envelope, measured against its own recent maximum.
  Measuring against the loudest recent hit would be measuring against the kicks, and the bassline
  between them would come out faint.
- **Bass note.** The time between zero crossings of the low-passed signal, which is close to a sine.
- **Rattle.** A trackpad motor is weak at 50 Hz and strong around 150 Hz. So a bass note is played
  as three neighbouring harmonics of itself near 150 Hz, plus the note at its real pitch underneath.
  Three neighbouring harmonics add up to a tone that swells and dies once per period of the note:
  a 50 Hz note becomes a 150 Hz buzz that pulses 50 times a second.
- **Kicks.** A kick is a jump of the bass over its recent average. It is played as two tones 8 Hz
  apart, which start in step and cancel out 62 ms later: a thump that lands at full strength and
  fades by itself. The bass steps aside for it and swells back over the next 100 ms, the way a kick
  ducks the bassline in the track's own mix.
- **Timing.** The tap hears audio before the output device plays it. basstap reads the delay the
  device reports (about 170 ms for the Bluetooth headphones it was tested with) and holds the
  haptics back by that much.

## What the motor will and won't do

Measured on the test machine; yours may differ.

- By feel, it responds from 30 Hz up, gets much stronger above 100 Hz, and is very strong around
  150 Hz.
- It refuses segments that are strong and short, and plays nothing for them. At full strength it
  refused about a third of 8 to 16 ms segments, about one in eight at 20 to 35 ms, and none at
  50 ms. basstap sends segments of about 50 ms and backs the strength off if refusals appear.

## Caveats

- The motor is driven through MultitouchSupport, a private macOS framework. A macOS update can
  break this without notice. The permission request also uses private calls.
- The motor is built for clicks, not for continuous use. Nobody knows what hours of this do to
  it. Strength stays within the motor's normal range, but use it at your own risk.
- At full strength the trackpad is audible: it buzzes along with the bass. Headphones loud enough
  to cover that are the fix.
- The bassline is felt with fingers on the trackpad. Through the palm rest it is mostly the kicks
  that come through, which still works with your hands on the keyboard.

## Credits

- [NO SPEAKER](https://github.com/os6/nospeaker) by Cody Collier showed that the trackpad motor
  can play arbitrary sine tones. The code that opens the motor and plays tones on it is taken
  from that project (MIT License).
- The audio tap follows the approach of [AudioTee](https://github.com/makeusabrew/audiotee) by
  Nick Payne.

## License

MIT. See [LICENSE](LICENSE).
