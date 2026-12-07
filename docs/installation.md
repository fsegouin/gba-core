# Installation and use — GBA by BitBird 0.4.0

Install the versioned package from the repository Releases page when available.
BIOS and game files are not included. You need an Analogue Pocket, an SD card and your own GBA files.

## Firmware

Use current official Pocket firmware. The core declares a base minimum of 1.1;
the advertised original LCD/CRT display modes need OS 2.0 or later. The declared
minimum is not a claim that every feature was tested on every old firmware.
See [Analogue's OS 2.0 notes](https://www.analogue.co/support/pocket/firmware/2.0).

## Install

1. Back up the card, including Cores, Assets, Saves, Settings and Memories.
2. Extract `BitBird.GBA_0.4.0.zip` to a temporary directory on your computer.
3. Merge its `Cores`, `Platforms` and `Assets` folders into the card root. Merge
   matching folders; do not replace or erase whole card directories. Keep other
   cores and existing game/save data. The README, source information and license
   files in the ZIP are documentation, not extra files to put in the core folder.
4. Put your 16,384-byte BIOS at `Assets/gba/common/gba_bios.bin`.
5. Put uncompressed `.gba` or `.bin` games under `Assets/gba/common/`. Games up
   to 32 MiB are accepted. ZIP-compressed games and GB/GBC games are not supported
   by this GBA package.
6. Safely eject the card, start Pocket, open openFPGA, select GBA by BitBird and
   choose a game. The core folder is `Cores/BitBird.GBA`.

Example card layout:

```text
Cores/BitBird.GBA/core.json
Cores/BitBird.GBA/bitstream.rbf_r
Cores/BitBird.GBA/icon.bin
Platforms/gba.json
Assets/gba/common/gba_bios.bin
Assets/gba/common/My Game.gba
```

The common BIOS path follows the package's slot flags: its BIOS slot is not
core-specific. Folder rules are documented by Analogue in
[SD folder structure](https://www.analogue.co/developer/docs/openfpga/directories-and-sd-folder-structure)
and [data slots](https://www.analogue.co/developer/docs/openfpga/core-definition-files/data-json).

## Playing cartridges

From 0.3.0 the core can play a Game Boy Advance Game Pak inserted in the
Pocket. Open GBA by BitBird and choose **Play Cartridge** in the file browser.
A "Loading..." bar shows while the game is copied from the cartridge; the GBA
BIOS logo follows. The BIOS is still needed at `Assets/gba/common/gba_bios.bin`.

The game runs with BitBird's features, including Memories, sleep/wake,
fast-forward and the overlays. After waking from sleep the screen stays black
for a moment while the game is copied again and restored.

**Saves.** Save in the game as usual. About 10 seconds after the game saves,
and again before you quit, the core writes the change back to the cartridge,
so the same save also works in the Pocket's own cartridge mode and on a GBA.
Quitting waits for a write in progress. Loading a Memory does not change the
cartridge until the game saves again.

Supported cartridge save types: SRAM, 64 KiB Flash (Macronix, SST, Panasonic),
128 KiB Flash (Macronix, Sanyo), and 512 B and 8 KiB EEPROM.

**Backups.** Before its first write in a session, the core copies the
cartridge's save to `Saves/gba/BitBird.GBA/<CODE>-NN.sav` (`<CODE>` is the
game's four-letter code, such as `BPRE`) and reads the copy back. It keeps the
last eight, `-00` to `-07`; `<CODE>-bk.idx` records which is next. To restore
one, write it to the cartridge with a cartridge save tool.

If a cartridge can't take a save, for example a Flash chip the core does not
write or a dirty contact it detects, the core leaves the cartridge untouched
and saves the session to `Saves/gba/BitBird.GBA/<CODE>-unsaved.sav`.

**Tips.** Clean the cartridge contacts if a game does not start. Carts with a
clock (such as Pokémon Ruby, Sapphire and Emerald) use BitBird's clock, which
is kept in the game's `.gbkstat` file like any other game.

## Controls and settings

Pocket A/B, L/R, Start, Select and the D-pad provide the corresponding GBA
controls. The Fast-forward setting chooses how X works: Hold (the default) runs
fast while X is held, Toggle with X switches fast-forward on and off with each
press, and Always on keeps it running. Select 1.5x, 2x or Max separately; Max is
workload-dependent and is not a guaranteed fixed game speed. Fast-forward mute
is optional and defaults off.

Turbo button sets Y to repeat A or B 15 times a second while held (Off by
default). The Fast-forward and Turbo buttons can be moved to other Pocket
buttons in the Pocket's Controls menu. All of these settings persist; a
Fast-forward checkbox that was ticked in 0.3.x becomes Always on.

Frame control (off by default) freezes the game on each frame so you can play
it one frame at a time. Each press of X advances exactly one frame, however
long it is held. Every button you press while the game is frozen counts for
that next frame, even if you let go before pressing X: tap A, then X, and the
game sees A held for that one frame. A button still held when you press X
counts too, so holding Right across several presses of X keeps Right held on
each frame. Holding Y runs the game at normal speed; it freezes again at the
next frame after you let go. Leaving a freeze with Y plays the collected
buttons the same way, for the first frame, then the buttons are live while Y
stays held: tap A, then hold Y, and the game sees A for that one frame. While
Frame control is on, X and Y do not fast-forward or turbo, and presses made
in the Pocket menu are ignored. Turning it on also switches off a toggled
fast-forward, which stays off until you press X again. The game stays silent
while frozen. The setting persists, so with it on the game starts frozen on
its first frame (a blank screen): press X or hold Y to go on. Memories and
sleep work while frozen. In the Pocket's Controls menu the two buttons are
listed as Fast-forward/Step and Turbo/Run.

Clock, session time and total playtime overlays can be enabled independently,
with six positions. They are optional and are not substitutes for the cartridge
RTC.

Frame counter (Off by default) shows a count in the bottom left or bottom
right corner: "Frames, left" and "Frames, right" show "F" and the number of
frames the game has run since it last started, "RNG, left" and "RNG, right"
show "R" and the random number generator's advances (below).
It holds at 0 during the BIOS logo and restarts at 0 each time the game
starts: when you load it, after a core reset, and when the game soft-resets
itself (Start+Select+A+B). It counts the game's own frames, about 59.73 a
second: it runs faster during fast-forward and stands still while the game
is paused. It stops at 99999999, about 465 hours. Loading a Memory or waking
from sleep also restarts it at 0. If the clock or playtime overlay is in the
same corner, the frame counter sits directly above it.

The RNG count is the number of times the game's random number
generator has advanced since the game last seeded it, the number an RNG
manipulation calculator works with. It is meant for Pokémon Ruby, Sapphire,
Emerald, FireRed and LeafGreen, in any language or revision: the core
recognises their generator by its arithmetic, so no per-game setup is needed.
Each call the game makes to the generator counts once, whether from the
once-per-frame update or from anything else (wandering characters, battles,
a Pokémon being generated), so the count is not the frame count. Emerald
starts its generator at 0 when it starts and does not reseed it on a
continued save, so its count is the advances since the game started. Ruby,
Sapphire, FireRed and LeafGreen seed theirs differently on each boot, so
their count starts again at 0 at that seed; the overlay shows the advances,
not the seed. The count follows the frame counter's other rules: it holds
at 0 during the BIOS logo, restarts when the game starts, stands still while
the game is paused, stops at 99999999, and restarts at 0 when a Memory is
loaded or the Pocket wakes from sleep. After a Memory load it therefore
counts the advances since the load, not since the seed, so it cannot be used
to reach a target advance counted from the seed; start the game without
loading a Memory for that. Frames and RNG share one counter: changing
Frame counter between a Frames option, or Off, and an RNG option while a game
runs restarts the count at 0, and it then counts from that moment, not from
the seed. Moving between left and right of the same kind keeps the count. To
count the advances from the seed, choose an RNG option before starting the
game; the setting is kept for next time. Off keeps counting frames, unseen.

RNG jump moves the generator straight to a target advance instead of
waiting for the game to reach it. It only works with an RNG option chosen
and while Frame control has the game frozen; a jump requested at any other
time is ignored. To use it:

1. Before starting the game, set Frame counter to "RNG, left" or "RNG,
   right", then play until the count is running (the game has called its
   generator since it started).
2. Work out the target. RNG tools such as PokeFinder list the advance on
   which the Pokémon is generated, but the game generates it a little after
   the button press, so the target is the listed advance minus an offset.
   For the starter choice in Pokémon Emerald the offset is 2, confirmed on
   hardware: for the Pokémon listed at advance 4978, the target is 4976.
3. Set "RNG target x1000" to the thousands (4) and "RNG target +" to the
   rest (976). Each goes from 0 to 999, so targets go up to 999999. The
   Pocket keeps both for next time.
4. Turn "Frame control" on and let the game freeze where the button will be
   pressed (for the starter, on the confirmation).
5. Choose "Jump to RNG target". The overlay then reads the target, R4976.
6. Press A, then X: A is played on the next frame, as for any button pressed
   while frozen.

The jump only goes forward, from the current count to a target above it; a
target at or below the count is ignored. Other encounters and games may need
a different offset than 2. One trial shows it: compare the Pokémon received
with the tool's list and shift the target by the difference. After a Memory
load the count, and so the target, counts from the load, not from the seed.

Pocket's Display Mode menu provides the enabled LCD/CRT effects; these do
not change the GBA core's native 240x160, 3:2 output. Frame-blending controls,
where offered, belong to Pocket's display mode rather than a core checkbox.

## Saving, Memories and sleep

Use each game's normal save function. Leave the core normally and allow saving
to finish before removing the card or powering off. The framework writes game
saves under `Saves/gba/common/`, mirroring the chosen game's subfolders/name.
Playtime/RTC sidecars use `.gbkstat`; keep them beside their corresponding saves.
Do not rename or discard them just because the core is called BitBird.GBA.

Pocket Memories/save states and sleep/wake are supported in reported tests.
They serve a different purpose from the game's own save file; keep ordinary
in-game saves and card backups. Do not assume Memories from another core or old
development identity will load correctly in this core.

## Updating

For a BitBird.GBA update, back up first and replace only the supplied package
files. Retain Assets, Saves, Settings and Memories. Updating from 0.1.x keeps
existing saves, settings, Memories and `.gbkstat` playtime/RTC sidecars.
After updating, load the core fresh rather than resuming it from sleep, so
the new core and its settings menu match.

## Troubleshooting and rollback

- Missing BIOS: check the common-folder path, exact filename and 16 KiB size.
- Missing game: use an uncompressed GBA file of a supported size/extension.
- Missing display choices: check firmware and that the supplied video.json was
  copied. The display menu was reported working during development; not every
  visual option or persistence edge case has been tested.
- Save problem: preserve your existing save before experimenting, and record
  whether the issue concerns an in-game save, Memory, or sleep/wake.
- Rollback: restore the backed-up core files and matching settings. Preserve
  newer saves separately before restoring any older save backup.

Report issues with version, firmware, game title/region, settings and clear
reproduction steps. Do not attach commercial ROMs, BIOS dumps or private saves.
See [known issues](known-issues.md) for the current scope of support.

Playtime overlays show days, hours and minutes, hiding days below 24 hours.
Wall time remains HH:MM. The displayed maximum remains 416d 15h 59m.
