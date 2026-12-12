<img src="docs/icon.png" width="128" alt="Scale Log icon" align="right">

# Scale Log

A small macOS menu bar app for the **Xiaomi Mi Body Composition Scale 2** (model XMTZC05HM,
Bluetooth name `MIBFS`). It picks up each weigh-in straight from the scale over Bluetooth, keeps
everything on your Mac, and shows a dashboard built on published, citable formulas instead of
the vendor app's scores.

No account, no cloud, no pairing: the scale broadcasts every measurement, and Scale Log listens.

## Features

- **Live weigh-in screen.** Step on the scale and the dashboard shows the weight settling, the
  impedance measurement, then your results.
- **Standard formulas.** BMI (WHO), body fat % (CUN-BAE, Gómez-Ambrosi 2012), basal metabolism
  (Mifflin–St Jeor), fat and fat-free mass index with body-type classes (Kelly 2009, ESPEN 2015),
  skeletal muscle (Janssen 2000) and body water (Sun 2003) from impedance, and a healthy weight
  range. Bone mass, protein, body age, visceral fat and a body score use Xiaomi's own
  reverse-engineered formulas and are marked as Xiaomi estimates; all but the body score line up with Zepp. Every formula and source is listed in the app.
- **Healthy ranges at a glance.** The dashboard opens with your body score and latest weight, then
  sorts each measure into needs attention, fair or optimal, with a coloured bar showing where it
  falls in its healthy range (WHO for BMI, Janssen 2004 for skeletal muscle, Xiaomi's tables for
  the rest).
- **Several people.** Each weigh-in goes to the person whose last weight is closest.
- **Trends.** 7-reading averages, this week's average next to last week's, weekly rate of change,
  a goal weight with projected date, and daily calorie needs from an activity level (FAO/WHO/UNU
  2004).
- **Weekly pattern.** How far each day of the week usually sits above or below your trend, so a
  heavier Monday reads as your usual rhythm rather than a setback.
- **Waist tracking** (typed in about once a month): waist-to-height and waist-to-hip ratios,
  relative fat mass and US Navy body fat.
- **Notes.** Tag a weigh-in ("after food", "with clothes"…), leave it out of trends, or delete it with the bin on its row.
- **Compare** any two weigh-ins, filter to mornings only, and get **reminders** after a few days
  without a weigh-in.
- **PDF export** sized for a phone screen.
- **Zepp history import**, if you used the Zepp Life / Zepp app before.

## Requirements

- macOS 14 (Sonoma) or later, on Apple silicon or Intel, with Bluetooth.
- The Xcode Command Line Tools to build it: `xcode-select --install`.

## Install

With [Homebrew](https://brew.sh):

```bash
brew install timu/tap/scale-log
scale-log
```

If Homebrew says the tap isn't trusted, run `brew trust --tap timu/tap` and install again.

Homebrew downloads the source and compiles the app on your Mac (about a minute), so macOS opens it
without security warnings. `scale-log` starts the app; after that, turn on **Launch at Login** in
its menu. Update with `brew upgrade scale-log`.

Or build it yourself:

```bash
git clone https://github.com/timu/scale-log.git
cd scale-log
./app/build.sh
open ~/Applications/"Scale Log.app"
```

`build.sh` compiles one app for both Apple silicon and Intel, signs it for your Mac only (ad hoc),
and installs it to `~/Applications`.

After an update macOS may ask again to allow Bluetooth, because each build has a new signature.

On first launch macOS asks to allow **Bluetooth** (needed to hear the scale) and
**notifications** (for weigh-in reminders). If you missed the Bluetooth prompt, allow Scale Log
in System Settings → Privacy & Security → Bluetooth.

## First use

1. Click the scale icon in the menu bar → **Open Dashboard**.
2. Under **People**, add everyone who uses the scale: name, height, birth month, sex and a rough
   current weight. Weigh-ins are matched to people by weight, within 6 kg. Name yourself `me` and
   the app talks to you as "you" ("Your results", "Time to weigh in").
3. Step on the scale **barefoot** and stand still until the number stops blinking. Bare feet let
   the scale measure impedance.

To start at login, use **Launch at Login** in the menu.

## Importing Zepp history

Request a copy of your data from Zepp (look for exporting your data in the Zepp Life / Zepp app's
account or privacy settings, or on the Zepp website). Unzip it, then in Scale Log choose **Import Zepp Export…** from
the menu bar menu and select the unzipped folder (the one containing `BODY`).

Zepp labels each weigh-in with the height of the family member it belongs to. Scale Log assigns
rows to the person with that height (rounded to the centimetre), so add your people first.
Importing again replaces the earlier import; weigh-ins Scale Log logged itself are kept.

## Your data

Everything stays in `~/Library/Application Support/ScaleLog/` (menu → **Open Data Folder**):

| File | Contents |
|---|---|
| `weighins.csv` | Weigh-ins logged by Scale Log: time, person, weight, impedance, raw packet |
| `history.csv` | Weigh-ins imported from Zepp |
| `profiles.json` | People and settings |
| `measurements.csv` | Waist, hip and neck measurements |
| `notes.json` | Tags and notes per weigh-in |
| `dashboard.html` | The latest dashboard, viewable in any browser |

Only raw measurements are stored; every metric is calculated when the dashboard opens, so a
formula change applies to your whole history. The scale's clock is in UTC; times are shown in your
Mac's time zone.

### Settings in `profiles.json`

Most settings are changed in the dashboard. A few are only in the file (quit Scale Log first):

| Key | Default | Meaning |
|---|---|---|
| `time_zone` | your Mac's | Time zone for display and "mornings", for example `"Europe/Berlin"` |
| `match_kg` | `6` | How far (kg) a weigh-in may be from a person's last weight to count as theirs |
| `remind_days` | `3` | Days without a weigh-in before a reminder; `0` turns reminders off |

## Languages

The app is in English. You can add a language with a translation file in the data folder,
without rebuilding: see [docs/translations.md](docs/translations.md).

## How it works

The scale sends a Bluetooth advertisement with service data under UUID `0x181B` (13 bytes):
control flags (unit, impedance present, stabilised, stepped off), the date and time, impedance and
weight. Scale Log scans for these with CoreBluetooth, saves one row per weigh-in, and drops the
repeats the scale sends while you stand on it and when you step off.

`tools/miscale_listen.py` prints the decoded broadcasts in a terminal, useful to check a scale
works before installing (`pip install -r tools/requirements.txt`, then
`python3 tools/miscale_listen.py`).

`tools/make_icon.swift` draws the app icon and rewrites `app/AppIcon.icns` (`swift tools/make_icon.swift`
from the repo root).

For development the app binary also takes `--replay FILE`, `--apply JSON`, `--pdf OUT PERSON LANG`
and `--import-zepp FOLDER`; set `SCALELOG_DIR` to work on a separate data folder.

## Limitations

- Only the Mi Body Composition Scale 2 is supported. The older Mi Smart Scale uses a different
  format.
- Body fat is estimated from BMI, age and sex (CUN-BAE) because no validated public equation exists
  for this scale's foot-to-foot impedance. It tracks weight; it can't show fat turning into muscle.
- The scale's own internal memory isn't read; weigh-ins made while Scale Log isn't running are
  missed (import them from Zepp if you also use that app).

## Disclaimer

Scale Log is not a medical device and its numbers are estimates, not medical advice. It is an
independent project, not affiliated with or endorsed by Xiaomi or Zepp Health.

## License

[MIT](LICENSE)
