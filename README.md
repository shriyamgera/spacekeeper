# SpaceSmith

A free, open-source Mac app that finds what is wasting space and helps you clear it safely. It works fully offline:
it blocks its own internet access when it starts, and its AI runs on your Mac.

- **Space map**: your whole Mac as boxes sized by the space they take, filling in live as it scans.
- **Finds the usual waste**: caches, old `node_modules`, old Node and Python versions, leftovers of removed apps,
  installers, duplicate files, near-duplicate photos, and big files and apps you have not used in months.
- **Explains System Data**: splits that mystery number into parts you can understand.
- **Makes files smaller**: videos, sound and pictures, with a quality slider and a full-screen side-by-side preview.
- **On-device AI** (macOS 26): ask for "old videos over 1 GB", or ask what an item is and what deleting it might affect (a hint, not a verdict).
- **Menu bar meter**: free space at a glance; look through what is likely safe and clear it from there.
- **You stay in charge**: everything goes to the Trash first and can be put back, and nothing moves until you have seen it.

![The Space map](docs/space-map.png)

*The Space map, on a made-up home folder.*

## Install

Needs macOS 15 (Sequoia) or later on an Apple Silicon Mac. The AI features ("What is this, and what would deleting it
affect?", the Ask box, folder summaries) need macOS 26 with Apple Intelligence switched on; everything else works
without them, on macOS 15 too.

1. Download the `.dmg` from the [latest release](https://github.com/shriyamgera/spacesmith/releases/latest).
2. Open it and drag SpaceSmith into Applications.
3. Open SpaceSmith. The first time, macOS says it cannot check the app, because it is not signed with a paid Apple
   developer ID. Press **Done**, open **System Settings → Privacy & Security**, scroll down and press **Open Anyway**
   next to SpaceSmith. You only do this once.

**Rather not open an unsigned app? Build it yourself** from this source. An app you build on your own Mac opens without
the warning. It needs macOS 15 or later and Apple's free Command Line Tools 16 or newer, which include Swift 6
(`xcode-select --install`, or Software Update if older ones are installed). Built with the macOS 15 tools, it leaves
out the AI features. The build downloads nothing, and it stops with a plain message if the Mac or the tools are too
old.

```
git clone https://github.com/shriyamgera/spacesmith.git
cd spacesmith
./build-app.sh && mv SpaceSmith.app /Applications/
```

## Use it

1. Open SpaceSmith from Applications.
2. Press **Scan this Mac**. macOS asks once each for Desktop, Documents and Downloads. Allow them, or that folder is skipped.
3. Things marked **Likely safe** are already ticked. Look through every ticked item, untick what you need, then press
   **Move to Trash**. The labels are suggestions and can be wrong: what you delete is your decision.
4. The space comes back when you press **Delete all for good** in Trash history. Until then you can put anything back.

Click any item to see why it is listed and how to get it back. On macOS 26, **What is this, and what would deleting it
affect?** asks the on-device AI for a short note; treat it as a hint. **Shrink files** in the sidebar makes big videos,
sound files and pictures smaller (see below).

Say how much you need ("I need 10 GB") and it ticks the gentlest choices that reach it.
For upkeep, open Settings (Cmd+comma) and switch on **Check once a day**, or use the menu bar (below).

## What it finds

| Group | Rule |
|---|---|
| Caches and logs | Known cache folders over 20 MB, including Unity, conda downloads, Gradle logs and Cargo git copies |
| Project leftovers | `node_modules`, build output and similar, in projects not changed for 60 days |
| Old tool versions | Node (nvm, fnm, Volta), Python (pyenv), Ruby (rbenv), Rust toolchains and Android emulator images. The default, the newest, any version a project asks for (`.nvmrc`, `.python-version` and so on) and anything changed in 60 days stay. Old conda environments are marked "be careful" |
| Leftovers of removed apps | Library folders named after an app that is not on this Mac: not installed, not open, not known to macOS anywhere, and no app by the same maker. Not changed for 30 days. Folders with documents inside are marked "be careful" |
| Installers and archives | Installers in Downloads or Desktop not opened for 30 days; zips with their unpacked folder beside them |
| Duplicate files | Same size, then same SHA-256 of every byte. Copies that share their blocks on disk are left out, because deleting them frees nothing |
| Similar photos | Near copies (edits, bursts, resized or re-saved copies) found with Apple's on-device image AI. Screenshots must also show the same text, number for number. The bigger, better-looking copy stays. Never marked likely safe |
| Big files not used | Over 100 MB, no sign of use for 180 days |
| Apps not opened | Not opened for 180 days |
| Worth a look | App data over 500 MB, and the disks of Docker, OrbStack, colima and lima. Shown only, never removed |

The **System Data** page splits what your storage settings call System Data into parts: macOS itself, swap,
update files, space macOS frees by itself, caches, logs, app data, developer files, tool folders, device backups
and the rest of Library. Each part says who looks after it and links to what SpaceSmith found inside it.

## Space map

Like SpaceSniffer: the whole Mac drawn as boxes sized by the space they take. Double-click a folder to open it,
use the arrow or the path to go back up. Colour it three ways:

- **AI verdict**: green likely safe, amber check first, red be careful, grey not suggested. Right-click a box to tick it.
- **By type**: videos, apps, photos, caches, music, documents, code, archives.
- **By age**: when anything inside last changed.

It is live. The map fills in while the scan runs, and you can open folders before it finishes. When you move something
to the Trash its box leaves at once and its space moves to an **In the Trash** box, which empties when you delete
for good. Put something back and its box returns. The lists fill in during the scan too.

Point at a colour in the key to show only those boxes. The panel beside the map lists the biggest things inside the open
folder, what SpaceSmith can clear there, and the AI buttons.

**Ask box.** Type something like "old videos over 1 GB". The on-device AI turns it into a filter; then code checks each part
against the words you typed and reads exact numbers ("3 years", "under 100 MB") itself, because the small model gets them wrong.
On 10 questions never used to build it, 9 came out exactly right; the miss ("screen recordings") came back as "did not understand".

**Summarise this folder.** SpaceSmith writes the numbers. The AI adds one sentence guessing what the folder is for, from the
names inside, and any answer with a number in it is thrown away: in testing it attached sizes to the wrong things.

The map counts each file once, even when it has two names (hard links), and groups things under 2 MB as "small items".

## Make files smaller

The **Shrink files** page lists files that could take less space, with what macOS has built in:

| Kind | What happens | What is lost |
|---|---|---|
| Videos (H.264, ProRes and other older formats) | Saved again as HEVC at the bit rate you pick, keeping the sound. Videos taller than 1080 lines can also go to 1080p | Depends on the slider: each copy must keep a picture match of 0.95 |
| Uncompressed sound (WAV, AIFF) | Apple Lossless, or AAC from 128 to 320 kbit/s | Lossless: nothing, every sample matches. AAC: a little |
| Big pictures (PNG, TIFF, BMP, large JPEG) | Saved again as HEIC at the quality you pick, keeping the date, place and camera details | Depends on the slider: each copy must keep a picture match of 0.95 |
| Other files (logs, CSV, JSON, text, STL, G-code and similar) | Packed by macOS's own file compression | Nothing: the file reads back byte for byte the same and opens as usual |

Pick a file and it makes a preview: a short sample of a video or sound file, or the whole picture. Move the **quality
slider** and the size follows as you drag; the picture match follows a moment later, once the new setting is measured.
**Compare side by side** fills the screen with the original on the left and the smaller copy on the right. Pinch or
double-click to zoom and drag to move, and both halves follow together, so the same spot is always side by side.
Videos play in step, and pausing shows that moment at full size to zoom into. Your file is not changed until you press
**Make this file smaller**.

![Comparing a picture side by side](docs/compare.png)

*Side by side, on a made-up picture.*

**Picture match** is SSIM (structural similarity), 1 meaning identical, measured over the parts of the picture with detail.
Pictures are compared close to full size; video frames at screen size. On made-up test files an HEVC copy of a grainy
video scored 0.987 at the suggested 7.5 Mbit/s and a HEIC copy of a PNG 0.996, while a very blocky copy scored 0.78 and a
copy shrunk to 15% scored 0.46. HDR videos are not offered yet: an 8-bit copy would lose their brightness range.

Every smaller copy is checked before it replaces anything: its length, its picture match at three points (video), every
sample (lossless sound) or every byte (packed files). If it fails, or saves less than 10%, the original stays. Otherwise the
original goes to the Trash and the copy takes its place, with the same dates. **Put back** in Trash history brings the
original back and removes the copy, unless the copy was changed since. Files in projects, Library, iCloud Drive and photo
libraries are never offered. Looking at files does not count as opening them: SpaceSmith puts back their last-opened time.

## Menu bar

Free space sits in the menu bar, with a warning sign below the level you set (15 GB unless you change it). Click it to
see what is likely safe to clear. **Review and clear** shows the whole list first; only after you have looked does
**I've looked: move these to the Trash** move them, checked again first as always. **Free it now** asks once more, then
deletes just those for good. To keep something out of it, choose **Always keep this** on that item in the app. Closing
the window keeps the menu bar; Settings can start SpaceSmith there when you log in. A desktop widget would need Xcode
to build, so there is none.

## Who decides

1. **Fixed rules** say what may be touched at all (`Guard.swift`). They run again on every item at the moment it moves.
   Keys, password files, `.git`, photo and music libraries, mail, messages, iCloud Drive and system files are off limits.
2. **A learner** (`Brain.swift`) scores how likely you are to want each thing gone. It learns from what you clear, keep and
   put back. It can untick things. It cannot make anything "safe".
3. **The AI model built into macOS** (`Adviser.swift`) answers "What is this, and what would deleting it affect?" from the
   name, the folder and what the rules know. It only advises, and it is told never to call anything safe (any sentence that
   does is dropped). On 16 made-up names it had never seen it sorted 12 right, gave no answer for 3, and never wrongly said
   "clear". Its notes on what deleting would affect are rougher: on 12 made-up names never used to write its instructions,
   7 were right (one of them, a duplicate, comes from the rules: they know which copy stays), 3 were wrong or muddled
   (such as calling an app an installer) and 2 were vague. For files it sorts as personal, the note always says they are
   gone for good without another copy. Read the notes as a hint, next to SpaceSmith's own "If you need it again" note.
   On the System Data page it says what a folder is. On 10 folder names never used to write its instructions it named
   the right app or tool for all 10, though some details were loose. Names that look random get "the name does not say" without asking it.
4. **Apple's image AI** (`Similar.swift`) compares pictures. On macOS's sample photos, small edits scored 0.08 to 0.45
   and the closest pair of different photos 0.59, so only scores under 0.35 count as near copies.

## Offline

The first thing the app does is ask the macOS kernel to block all its internet access, for itself and anything it starts.
That cannot be undone while it runs, and the app closes if the block fails. It has no network code and no outside packages.
What it remembers is in `~/Library/Application Support/SpaceSmith`, as plain JSON.

## Build and check

Needs macOS 15 or later and Apple's Command Line Tools 16 or newer (Swift 6). Every push is also built and checked on
macOS 15 with its own tools by GitHub Actions (`.github/workflows/check.yml`).

```
./build-app.sh                            # builds SpaceSmith.app
./make-dmg.sh                             # builds it and packs it into a .dmg for a release
swift run spacesmith-check                # all checks, on a made-up home folder
swift run spacesmith-check advice         # scores the AI on made-up names (this and the next three need macOS 26)
swift run spacesmith-check impact         # prints the AI's notes on what deleting would affect, to read yourself
swift run spacesmith-check folders        # scores the AI on folder names
swift run spacesmith-check queries        # scores the Ask box
swift run spacesmith-check map-bench X    # times the space map on folder X
swift run spacesmith-check make-photo-home X 240 120   # made-up photos and screenshots, then:
swift run spacesmith-check scan-bench X   # memory after each step of a scan
swift run spacesmith-check make-home X    # makes a made-up home to try the app on:
open -n SpaceSmith.app --args --home X    # (give the full path of X)
open -n SpaceSmith.app --args --home X --demo D   # films a short silent demo of its own window into folder D
```

After a rebuild macOS asks for folder access again.

## Safety

SpaceSmith only moves things to the Trash and remembers where they came from, so you can put them back until you
press **Delete all for good**. Its labels ("Likely safe", "Check first", "Be careful") and the AI's notes are suggestions,
and they can be wrong. Look at every item before you press **Move to Trash**: what you delete is your decision, and every
place that moves or deletes things says so before it does. It comes with no warranty (see the licence).

## Contributing

Issues and pull requests are welcome. Run `swift run spacesmith-check` before sending a change. The checks build a
made-up home folder and never touch your own files. Please keep the app free of network code and outside packages.

## Licence

MIT. See [LICENSE](LICENSE).
