# Changelog

## Unreleased

A frame counter overlay with an RNG advance mode, frame-by-frame play, and
an RNG jump.

- **Frame counter**: a new core setting shows how many frames the game has
  run since it last started, in the bottom left or bottom right corner (Off
  by default). It restarts at 0 when the game starts, including an in-game
  soft reset (Start+Select+A+B), a core reset and Play Cartridge. It counts
  the game's own frames, so it runs faster during fast-forward and stands
  still whenever the game is paused. It goes up to 99999999 (about 465
  hours) and stops there.
- **Shares a corner**: with the clock or playtime overlay in the same corner,
  the frame counter sits directly above it, in the same style.
- **Memories**: loading a Memory, or waking from sleep, restarts the count at
  0, because Memories have no room to store it. Existing Memories load as
  before.
- **RNG advances**: the Frame counter setting's "RNG, left" and "RNG, right"
  options switch the frame counter to "R" and the number of random number
  generator advances since the game last seeded it, for RNG manipulation in
  Pokémon Ruby, Sapphire, Emerald, FireRed and LeafGreen. The core recognises the
  generator by its arithmetic, in any language or revision, and counts every
  call the game makes to it, not just one per frame. Frames and RNG share one
  counter, so changing between them while a game runs (Off counts as Frames)
  restarts the count at 0: choose RNG before starting the game (the setting
  is kept). The RNG
  count follows the frame counter's start, pause and Memories rules and
  restarts at 0 at each new seed. After a Memory load it counts the advances
  since the load, not since the seed.
- **Frame control**: a new setting (off by default) freezes the game on each
  frame. X advances exactly one frame per press, and holding Y runs at
  normal speed until you let go. Every button pressed while frozen, even if
  let go again, is held for the next frame together with any button still
  held, whether that frame is reached with X or with Y. The
  game is silent while frozen, keeps showing the last complete frame, and
  Memories and sleep work as usual. Fast-forward and turbo are off while it
  is on, and the Controls menu now lists the buttons as Fast-forward/Step and
  Turbo/Run.
- **RNG jump**: two new sliders, RNG target x1000 and RNG target +, set a
  target advance up to 999999, and Jump to RNG target steps the generator
  forward to it while Frame control has the game frozen, writing the new
  value where the game keeps it. The overlay then reads the target and the
  game's next call is the advance after it. A jump requested while the game
  is not frozen, without an RNG option chosen in Frame counter, to a target
  at or below the count, or before the count has started is ignored.
- **Cleaner fast-forward**: fast-forward no longer shows small dots and short
  streaks that flicker in and out while the picture scrolls.

## 0.4.0 — 2026-12-04

Picture shape settings, fast-forward modes and a turbo button.

- **Docked aspect**: Native 3:2 (default), Wide 5:3, Stretch 16:9 (fills a
  TV, slightly wide) or Zoom 16:9 (fills a TV at the correct shape by
  trimming 12 lines from the top and bottom).
- **Handheld aspect**: Native 3:2 (default), 4:3 or Fill (stretched taller
  to fill the Pocket's screen). The Pocket switches between the two as you
  dock and undock; the change can take a moment after undocking.
- **Display Modes take priority**: with a Pocket Display Mode on (for
  example Backlit Color LCD), the Pocket keeps the original screen shape and
  the aspect settings have no effect. Set Display Mode to off to use them.
- **Fast-forward mode**: the Fast-forward setting now chooses how X works:
  Hold (default), Toggle with X, or Always on. A Fast-forward checkbox that
  was ticked in 0.3.x becomes Always on.
- **Raster effects in fast-forward**: each screen line now keeps the
  scrolling, scaling, window and blending settings the game set for it, so
  perspective and split-screen views such as Final Fantasy IV's world map
  and Final Fantasy I's airship stay correct while fast-forwarding.
- **Turbo button**: hold Y to repeat A or B 15 times a second, in step with
  the game's frames. Choose A, B or Off (default) in the core settings.
- **Remappable**: Fast-forward and Turbo appear in the Pocket's Controls menu,
  so either can be moved to another button.
- **Play Cartridge**: a cartridge that can't be read now shows "Check cart" on
  a red loading bar instead of waiting forever.
- **Smaller core**: EEPROM saves now share the Flash/SRAM save controller,
  the clocks share one timer per clock domain, and the internal-RAM cache
  keeps its tags in compact memory. The freed space keeps room for new
  features. Saves, clocks, playtime and speed behave as before.

After updating, load the core fresh instead of resuming from sleep, so the
new settings menu and the new core match.

Tested with Pokémon FireRed (128 KiB Flash), Golden Sun (64 KiB Flash), Final
Fantasy I & II: Dawn of Souls (SRAM) and The Legend of Zelda: The Minish Cap
(EEPROM) cartridges, a Pokémon ROM with its in-game clock, sleep/wake, the
aspect settings docked and handheld, and fast-forward in the Final Fantasy IV
world map and the Final Fantasy I airship, and Memories saved and loaded on
the final image. Saves, settings, Memories and
sidecars from 0.3.x carry over unchanged.

## 0.3.1 — 2026-11-27

Fix Play Cartridge playtime being lost after sleep/wake. After a wake the
playtime file arrives only once the game has resumed, and 0.3.0 refused it
then, so the next quit saved the time played since waking over the total.
The file is now accepted after the same game and checksum checks, and the
time played since waking is added to it. ROM games are unchanged.

A total already lost under 0.3.0 cannot be recovered by the core; restore an
older `<CODE>-<crc>.gbkstat` from a backup if you have one. Saves, settings,
Memories and sidecars from 0.3.0 carry over unchanged.

## 0.3.0 — 2026-11-27

Play GBA cartridges directly. Insert a Game Boy Advance Game Pak and choose
**Play Cartridge** in the Pocket's file browser: the core reads the game from
the cartridge and plays it with BitBird's features, including Memories,
sleep/wake, fast-forward and the playtime overlays.

- **Any cartridge**: the core reads the header, measures the ROM size and
  detects the save type from the cartridge itself, so it needs no game list.
  ROMs up to 32 MiB are supported.
- **Saves go back to the cartridge automatically** about 10 seconds after the
  game saves, and before you quit. Supported save types: SRAM, 64 KiB Flash
  (Macronix, SST, Panasonic), 128 KiB Flash (Macronix, Sanyo) and EEPROM
  (512 B and 8 KiB).
- **Backups on the SD card**: before the first write of each session, the
  cartridge's save is copied to `Saves/gba/BitBird.GBA/<CODE>-NN.sav` and read
  back. The last eight are kept.
- **Nothing is lost**: if a cartridge can't take a save (an unsupported Flash
  chip, or a contact problem the core detects), the session is saved to
  `Saves/gba/BitBird.GBA/<CODE>-unsaved.sav` instead.
- **Loading screen**: a "Loading..." progress bar is shown while the cartridge
  is copied.

Tested with Pokémon FireRed (128 KiB Flash), Golden Sun (64 KiB Flash), Final
Fantasy I & II: Dawn of Souls (SRAM) and The Legend of Zelda: The Minish Cap
(EEPROM), including Memories in cartridge games.

Fix perspective views drawn on mode-2 BG3, such as the Final Fantasy I
airship: the layer now follows positions the game rewrites every scanline,
as on a GBA, instead of drawing displaced over the scene.

Sound state in Memories is now saved bit-serially, which frees FPGA space;
Memories from 0.2.x still load. Saves, settings, Memories and playtime/RTC
sidecars from 0.2.x carry over unchanged.

## 0.2.1 — 2026-11-20

Fix The Legend of Zelda: The Minish Cap: Link can Roll with R while walking,
and a New Game no longer goes to a black screen after the opening cutscene.

- **BIOS read protection**: code running outside the BIOS now reads the last
  opcode the BIOS fetched, not the BIOS contents, as on a GBA. The Minish Cap
  relies on this to offer Roll.
- **Open bus**: reads of unmapped memory return the most recently fetched
  opcode instead of zero. After its New Game cutscene The Minish Cap reads
  animation data from such an address, and zeros made it loop forever.
- **ARM halfword loads**: LDRH from an odd address returns the aligned
  halfword rotated by 8 bits, and LDRSH from an odd address loads the
  addressed byte sign-extended, as on an ARM7TDMI.

Saves, settings, Memories and playtime/RTC sidecars from 0.2.0 carry over
unchanged.

## 0.2.0 — 2026-11-20

Fix an intermittent black screen at startup, before the BIOS logo. The core's
reset now reaches each internal clock domain through a synchronizer, so every
part of the emulated system leaves reset together; a new build audit checks
that no reset crosses a clock domain without one. Development testing saw this
hang in about 1 of 10 launches before the fix and none in 20+ launches after.

Add **Soft Colors**, an optional mild desaturation in the core menu. It is off
by default, persists, and switches at a frame boundary.

Improve physical link-cable multiplayer: the serial port keeps a fixed cable
clock while the CPU runs fast, handles delayed, missing and noisy peers and
early hand-offs, and the link lines use weak pull-ups. Tested by trading in
Pokémon Emerald between an Analogue Pocket and a Game Boy Advance SP.

Run CPU-heavy scenes faster, which also helps fast-forward, by overlapping
instruction fetches. Fix ARM data-processing instructions that write the PC,
and tag instruction fetches with the correct width. Pause playtime while a
Memory is captured or loaded. Save states store only the defined window-control
bits. Shorten several graphics timing paths for build headroom.

Saves, settings, Memories and playtime/RTC sidecars (`.gbkstat`) carry over
from 0.1.x unchanged.

## 0.1.2 — 2026-11-11

Use **Game Boy Advance** as the shared platform display name (PR #1,
thanks to @davewongillies). Rebuild the full-feature FPGA image with Quartus
Prime Lite 18.1 and verify timing and all 21 physical audits.

## 0.1.1 — 2026-11-09

Fix black screens in Wario Land 4 at save selection and after the level entry
swirl. DMA now waits for palette RAM reads, acknowledges invalid reads from
the BIOS and unmapped range, and writes destinations on transfer completion.
The Pocket smoke test covered gameplay and fast-forward together.

## 0.1.0 — 2026-11-07

Initial public release of GBA by BitBird, based on the hardware-tested candidate.
Includes persistent fast-forward enable/speed/mute settings, adaptive Max pacing,
game saves and RTC, Memories and sleep/wake, and clock/playtime overlays. Adds
the requested Pocket display-mode menu through metadata. Preserves the tested
FPGA image from the accepted playtime candidate. Exported FPGA build inputs
match that qualified candidate byte for byte. The updated standalone checkout
has not been independently recompiled; the November 4 baseline had that separate
rebuild check. See docs/build-validation.md for the current qualification scope.

Source, build/install instructions, credits and licenses accompany the release. Known limitations are documented, including experimental cable
support and incomplete all-game/device coverage. No beta suffix is used.

Playtime uses explicit day/hour/minute units, with decimal digit lookup in
spare block RAM. Day rollover is simulation-covered but was not waited out
on hardware; the user accepted the visible format.
