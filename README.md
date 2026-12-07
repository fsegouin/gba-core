# GBA by BitBird

A Game Boy Advance compatible openFPGA core for Analogue Pocket. Version
**0.4.0**, package identity **BitBird.GBA**, logo **EZ**.

## Features

- **Play Cartridge**: play GBA Game Paks directly, with saves
  written back to the cartridge automatically and backed up to the SD card.
  See [playing cartridges](docs/installation.md#playing-cartridges).
- Game saving and RTC persistence.
- Pocket Memories/save states and sleep/wake, supported in reported tests.
- Fast-forward on X: hold, toggle or always on; 1.5x, 2x and workload-dependent Max.
- Persistent fast-forward mode, speed and optional mute settings.
- Turbo button: hold Y to repeat A or B, 15 presses a second.
- Frame control: freeze the game and advance it one frame per X press, or
  hold Y to run; the buttons pressed while frozen play on the next frame
  either way.
- Optional clock, session-time and total-playtime overlays with six positions;
  playtime uses days/hours/minutes, hiding days below 24 hours.
- Optional frame counter in a bottom corner: the game's own frames since it
  last started or soft-reset, advancing with fast-forward, or, for RNG
  manipulation in Pokémon Ruby, Sapphire, Emerald, FireRed and LeafGreen, the
  random number generator's advances since its seed.
- RNG jump: move the random number generator straight to a target advance,
  up to 999999, while Frame control has the game frozen.
- Separate docked and handheld picture shapes: native 3:2, wider or taller
  stretches, or a 16:9 zoom that fills a TV.
- Pocket LCD/CRT display modes for the native 240x160, 3:2 picture.
- Optional Soft Colors: a mild, persistent desaturation in the core menu.

### RNG counter and RNG jump

Set Frame counter to "RNG, left" or "RNG, right" to show "R" and the number
of generator advances. Choose it before starting the game: frames and RNG
share one counter, so changing between them while a game runs (Off counts as
frames) restarts the count at 0 (the setting is kept for next time). "RNG target x1000" and "RNG
target +" set a target advance in thousands and units (4 and 976 make 4976),
and "Jump to RNG target" steps the generator forward to it; the overlay then
reads the target.

**The RNG jump only works while Frame control has the game frozen.** Turn
"Frame control" on, let the game freeze, then choose "Jump to RNG target". A
jump requested at any other time is ignored. It is also ignored unless an
RNG option is chosen in "Frame counter" (Off counts frames), or if the target
is at or below the current count.

**A tool's advance and the overlay's R number differ by an offset.** RNG
tools such as PokeFinder list the advance on which the Pokémon is generated,
but the game generates it a little after the button press, so the button has
to be pressed earlier than the listed advance. For the starter choice in
Pokémon Emerald the offset is 2: to get the Pokémon listed at advance N,
press A to confirm when the overlay reads R followed by N minus 2. For
example, the Pokémon listed at advance 4978 is confirmed at R4976. That
offset was confirmed on hardware for the Emerald starter; other encounters or
games may need a different one, which one trial shows: compare the Pokémon
received with the tool's list and shift by the difference. With the jump,
set the target to N minus 2, jump, then press A, and X to play the frame
with it, as for any button pressed while frozen.

Link-cable play has been tested by trading in Pokémon Emerald between an
Analogue Pocket and a Game Boy Advance SP. See [known limitations](docs/known-issues.md)
for support boundaries; compatibility is not an exhaustive all-games claim.

## Installation

Use the versioned install ZIP from [Releases](https://github.com/kewalker/gba-core/releases)
when available. GitHub's generic source ZIP is for development. Supply your own
16 KiB GBA BIOS and uncompressed games; neither is included.
Follow [installation and controls](docs/installation.md).

Hold X for fast-forward, or set it to Toggle or Always on in the core menu.
Speed and optional mute have separate persistent settings. Turbo (Y) repeats A
or B. Both buttons can be moved in the Pocket's Controls menu. With Frame
control on, the game freezes on every frame: X advances one frame and holding
Y runs normally, and either way the buttons pressed while frozen are played on
the next frame (fast-forward and turbo are off meanwhile). Docked aspect and
Handheld aspect set the picture shape for the TV and the Pocket's screen
(with Display Mode off). Keep ordinary game saves and card backups.

## Building

Use Python 3.10+ and Quartus Prime Lite 18.1 with Cyclone V support.
The [build guide](docs/build.md) covers isolated builds and timing checks.
The 0.4.0 full-feature build passed fitted timing and all 27 physical audits.
See [validation](docs/build-validation.md) for build and playtest scope.

`python scripts/package-release.py --output build/package-01 --repository-url https://github.com/kewalker/gba-core`

The packager requires a clean source commit and creates an install ZIP, matching
source export, checksums and a receipt in a fresh directory. It never installs,
uploads or publishes anything. Generated files remain under ignored build/.

## Credits and acknowledgements



GBA by BitBird was developed with help from the following framework, tools,
hardware documentation and reference projects:

- **Analogue** — [openFPGA framework and core template](https://github.com/open-fpga/core-template), including the Pocket APF shell and host/target bridge used in this project.
- **Intel / Altera** — Quartus tooling, generated FPGA IP and reference/support files included with the project.
- **Martin Korth and GBATEK contributors** — [GBA hardware documentation](https://mgba-emu.github.io/gbatek/) used throughout implementation and compatibility work; thanks also to the maintainers of its Markdown edition.
- **Arm** — ARM7TDMI technical documentation used for instruction behavior and timing research.
- **Jeffrey Pfau and mGBA contributors** — [mGBA](https://github.com/mgba-emu/mgba), consulted for memory, DMA, save-device and power-management behavior.
- **MiSTer GBA contributors, mincer-ray and wolfshow** — [MiSTer GBA](https://github.com/MiSTer-devel/GBA_MiSTer), [mincer-ray's Pocket port](https://github.com/mincer-ray/openfpga-GBA), and [wolfshow's Pocket fork](https://github.com/wolfshow/openfpga-GBA), inspected for architecture, cycle accounting, cache behavior and Pocket integration comparisons.
- **Stephen Stair** — [GBA communication hardware notes](https://www.akkit.org/info/gba_comms.html), consulted for multiplayer work.
- **gbadev / gbadoc contributors** — [sound hardware documentation](https://gbadev.net/gbadoc/audio/sound4.html), consulted for PSG noise behavior.
- **pret and zeldaret contributors** — [pokeemerald](https://github.com/pret/pokeemerald), [pokefirered](https://github.com/pret/pokefirered) and [The Minish Cap reconstruction](https://github.com/zeldaret/tmc), consulted while investigating palette and save compatibility.
- **Alliance Memory** — device data sheets used in Pocket memory-interface timing work.

**AI disclosure:** I used LLMs to help with research and development.
All playtesting on the Analogue Pocket was done by people.

Included framework/IP files retain their original notices. The other projects
above are credited for documented reference use; this does not represent an
endorsement or establish a license for this repository. See
[third-party notices](THIRD_PARTY_NOTICES.md) for component scope and provenance.

## License

Project-authored material is **GPL-3.0-only**. See [LICENSE](LICENSE) and
[license scope](LICENSE-SCOPE.md). Analogue APF and Intel/Altera files retain
their applicable notices and terms. No warranty is provided.
