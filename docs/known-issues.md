# Known limitations — 0.4.0

- Compatibility is supported by the reported hardware tests and development
  regressions, not an exhaustive all-games claim. CPU, video, audio and unusual
  save-device edge cases remain possible.
- Fast-forward speed depends on workload. Max uses adaptive pacing and is not
  a fixed multiplier or a promise to beat 2x in every game or scene. In
  CPU-saturated scenes the fixed 1.5x and 2x speeds can show little gain,
  because the game drops to every other frame; Max adapts instead.
- During fast-forward, per-line register effects (perspective, split
  screens, scrolling waves) stay aligned, but effects that rewrite palettes
  or sprites every scanline, or switch the video mode partway down the
  screen, can still band. Busy perspective scenes gain little speed.
- Frame control freezes the game one scanline before each VBlank. The frozen
  picture keeps per-line register effects, but effects that rewrite palettes
  or sprites every scanline can band while frozen, as in fast-forward. A step
  starts when the screen next reaches the frozen line, so it can take up to
  two frames of real time to show. Buttons pressed during that short step are
  not collected for the next one. Stepped play follows normal play closely
  but is not guaranteed cycle-identical to it: each freeze can let the CPU run
  a few cycles further ahead, and a DMA transfer already running when the
  game freezes finishes while it is frozen. A Memories save taken while
  frozen lets the game finish its current instruction first; if that ever
  carries it past VBlank, the core runs on to the next frame before freezing.
- After loading a Memory or waking from sleep with Frame control on, the
  first frozen picture is drawn from the game's current settings rather than
  line by line, so scenes with per-line effects (perspective floors, split
  screens, wavy scrolling) can look wrong until the first step.
- A game that puts the console to sleep (some games offer a sleep option)
  during a frame played from a freeze, stepped with X or the first frame
  after Y, cannot be woken by its button combination: the buttons stay as
  collected. Turn Frame control off, then press the combination.
- Link-cable play does not work while Frame control is on: the other console
  keeps running while this one is frozen, and the link breaks.
- The aspect settings have no effect while a Pocket Display Mode is on. After
  undocking, the handheld aspect can take a moment to apply.
- The frame counter is not stored in Memories: the Memory format has no
  spare field for it, and changing the format would break existing Memories.
  Loading a Memory or waking from sleep restarts the count at 0. A game that
  restarts through the BIOS hard reset (rare) counts its BIOS logo frames
  until it reaches the game's start, then restarts at 0.
- The RNG advance count is only meaningful for games whose random number
  generator is the 32-bit one used by Pokémon Ruby, Sapphire, Emerald,
  FireRed and LeafGreen; in other games it normally stays at 0. Ruby,
  Sapphire, FireRed and LeafGreen seed the generator differently on each
  boot: the overlay shows the advances since that seed, not the seed itself.
- The RNG advance count is not stored in Memories either. Loading a Memory
  or waking from sleep restarts it at 0, and from then on it counts the
  advances since the load, not since the seed. Do not use it to reach a
  target advance after loading a Memory: the number on screen no longer
  says how far the generator is from its seed. To target from the seed,
  start the game from its title screen (or soft-reset) and do not load a
  Memory on the way.
- The RNG advance count restarts at 0 whenever the game writes anything into
  the generator other than its next value: a new seed, but also a game that
  puts back a value it saved earlier, which restarts the count rather than
  going back. The one exception is a single step back, which takes one off
  the count (never below 0): it happens when an interrupt calls the
  generator twice while the main game is in the middle of its own call, so
  the main call's late result puts the generator back one step. One or two
  such interrupt calls inside a main call are followed exactly; three or
  more inside the same call restart the count at 0, like a new seed. The
  core follows the first generator it sees advance after the game starts,
  keeps following it through Memory loads, and ignores any second generator
  the game keeps elsewhere in memory.
- Very rarely the count ends up one off. The game's very first generator
  call after it starts can be missed when an interrupt lands inside that
  call; the count then stays one lower until the next seed (for Emerald,
  until the game restarts), and later calls are always counted. A Memory
  saved inside a main call during which an interrupt had already called the
  generator twice puts the generator one step behind the loaded value when
  the call finishes after the load; the count stays at 0 for that step and
  is one higher than the advances since the load until the next seed.
- Save states and sleep/wake have positive user test reports. Cross-core and
  cross-identity Memories are unverified. Preserve normal game saves.
- Cartridge RTC has positive reports, but rare cartridge peripherals and all
  calendar/offline edge cases have not been exhaustively checked.
- Pocket display-mode availability depends on firmware. The added menu was
  reported working; every effect's visual behavior, blending control and
  sleep/power persistence has not been separately established.
- Dock support is enabled in metadata. Broad controller/peripheral acceptance
  is not established by the handheld tests.
- The portable build has been tested on Windows with Quartus Lite 18.1. Linux
  builds and a complete portable functional regression suite remain unverified.
- Play Cartridge: Atmel 64 KiB Flash cartridges are played but
  not written; their saves go to `<CODE>-unsaved.sav`. Cartridges with a clock
  use BitBird's clock rather than the cartridge's, so in-game time can differ
  from the Pocket's own cartridge mode.

See [validation](build-validation.md) for the build, simulation and hardware test scope.
