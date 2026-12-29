# Foundry Project State

**Last updated:** 2026-12-29
**Current handoff: M50 is complete (tag `m50`), and with it Phase 6. Stop before M51's design: rigid bodies and contacts, not yet designed.** Everything up to tag `m50` is pushed. `v0.50.0-preview` is published. The PC holds no Foundry checkout.

**Paused (2026-12-29), for some time, at the owner's word.** Nothing is half done and nothing is unpushed. To pick it up:
1. **Tools:** `scripts/install-zig.sh` fetches the pinned Zig if it is gone. `AGENTS.md` has the Vulkan SDK's pin. Do not move to a
   newer Zig on the way in: an upgrade is its own work, between milestones.
2. **Check before building on it:** run `AGENTS.md` §3's bar and compare it with M50's numbers below. The build caches were cleared, so
   the first build is slow. macOS, Xcode and the PC's graphics driver may have moved; suspect them first if a number has changed.
3. **Windows:** make a new clone on the PC. The Vulkan SDK, RenderDoc and Zig were left there.
4. **Then M51's design,** and stop for the owner to accept it.

**M50 closed (2026-12-29):**
- **Every fix left open is done.** Music's refills go first in the background queue (115 ms where a busy PC took 509), a save's picture never costs more than 0.07 ms in play on the A750, and changed content reaches sounds, music, the sea and particles in a running game.
- **`v0.50.0-preview` holds the belfry for macOS and Windows,** unsigned, with `foundry.h`. Both archives were run before publishing and as downloaded.
- **Every document M50 owed names it done:** ADR-0114 to ADR-0117 are implemented, and `collision-extras.md` is corrected where M50 found it wrong.
- **Left with an owner:** §17 of the design, in the roadmap's rows for M51, M115, M121 and M147; and the Mac program is built for macOS 27.3 though its bundle says 26.0 (M150). Nobody who speaks Polish has read the Polish (M145).
- **Bar (Mac):** `zig build test` 4,163/4,173 (10 skips), null 4,145/4,155 (10), and `-Drhi=metal` 4,178/4,199 (21). The rest of the bar passes, with the Vulkan checks.

**M50 Step 15, begun: the play (2026-12-29).** The owner played it after all, for about ten minutes on macOS and twenty on Windows, with saves and all three mods on both, and found it "All good". The music's stream ran short three times in the second start, on the Mac, and the PC drew about 97 frames for 100 ticks through Moonlight; both join the list of what M50 must still do. The archives and the publishing are left.

**M50 Step 14, Windows/Vulkan on the A750 (2026-12-29):**
- **Every windowed run passes on the PC,** 18 with validation, which stays silent, and 18 without, from a moved, read-only install with `gull` as a DLL.
- **The three endings have the Mac's headless hashes, and saves cross both ways as the same bytes,** with mods and without.
- **Two faults found and fixed:** a mod could lose its panel for a session, and a menu's button could make the keeper jump. The court had the second too.
- **Every budget holds on the A750 but one:** a session's first picture costs up to 0.74 ms against 0.40.
- **The release suite failed once, on a full PC, on the audio stream's 500 ms margin** (509 ms), and passed alone at 492.
- **Suites on the PC:** Vulkan Debug 4,431/4,465 (34 skips), null 4,128/4,151 (23), release 1,031/1,037 (6), `courier`, and `vulkan-window-test` 10/11 (1). The time of every part is in the Resolution, for M51.
- **Still to do in M50:** that picture, that margin, the figures' own line in `win` (0.31 ms against 0.25), and Step 13's list below without its `belfry.body` timer.
- **Bar (Mac):** `zig build test` 4,159/4,169 (10 skips), null 4,141/4,151 (10), and `-Drhi=metal` 4,174/4,195 (21). The rest of the bar passes, with the Vulkan checks.

**M50 Step 13, closed: the lost frames and the picture's cost (2026-12-29):**
- **`drowned` now draws 20,354 frames for 20,363 ticks,** where it drew 18,909 for 20,365. The sea filled the view just as the Mac grew warm, and the GPU had no time to spare.
- **The lit shader skips a light that adds nothing,** in Metal and GLSL. Deep water costs the GPU a third less, and no readback moved.
- **A save's picture is one pass in place of six:** 0.18 ms at worst against 0.20, where it was 0.60.
- **Every script passes again** on a new package, moved and read-only, with the same three endings.
- **Not run on Vulkan yet,** where the same shaders compile and validate. That is Step 14's.
- **Still to do in M50** is the list under the first run, below.
- **Bar (Mac):** `zig build test` 4,157/4,167 (10 skips), null 4,139/4,149 (10), and `-Drhi=metal` 4,172/4,193 (21). The rest of the bar passes, with the Vulkan checks.

**M50 Step 13, the belfry on Metal from a relocated install (2026-12-26), its first run:**
- **The packaged application plays every script correctly** from a read-only copy in a window. All five mod starts pass, from the test staging.
- **Frames are still lost, at times.** `win` drew 9,624 frames for 9,627 ticks and `caught` 1,256 for 1,259, but `drowned` 18,909 for 20,365. Turning shadows down gained `caught` nothing, so no setting changed.
- **Missed too:** a save's picture, above. The other budgets of §14.3 hold, but the keeper's feet, aims and hands were timed only with the whole pose, 0.06 ms against 0.05.
- **Still to do in M50:** hot reload of sound, music, sea and particles; the rope's repeated constants; the Mods screen does not say whether a mod runs code; Pause by keyboard while typing in a mod's field; `belfry.body` has a budget line and no timer; and why `win` ends four ticks later in a window than headless.
- **Step 15's play needs a person:** the owner will not play again.
- **No code changed,** so Step 12's bar stands.

**M50 Step 12, the belfry's mods (2026-12-26):**
- **Three mods run together with only what the player allowed:** `neap` (content), `wisp` (Lua) and `gull` (C99). No mod's code is opened before every question has its answer.
- **By pad alone, in a window on Metal,** one player's five starts choose them, play and save with them, turn them off, and get them back with the save.
- **`belfry:weight_move` is a new public name,** by which a mod asks for a weight to be moved. The owner may rename it before M50 closes.
- **A mod away for a save keeps its storage and loses its components,** which is less than the design's §11.
- **Not measured yet:** the frame with the three running, which is Step 13's.
- **Every guard** listed in the Resolution was broken, and all are caught.
- **Bar (Mac):** `zig build test` 4,156/4,166 (10 skips), null 4,138/4,148 (10), and `-Drhi=metal` 4,171/4,192 (21). The rest of the bar passes.

**M50 Steps 10 and 11, the belfry's sound, sea, menus and saves, and the owner's try that closes Step 9 (2026-12-26):**
- **The belfry is played from its title to an ending** in a window on Metal, by keyboard, mouse or pad, in English and Polish, and saved, loaded and rebound on the way. The two steps land together, since the sound was joined to Step 11's host.
- **The owner had it open for just under nine minutes:** far too hard, the figures flickering, no stutter, all else fine. A figure that stops no longer snaps out of its stride, and a sexton on its round needs 0.7 seconds to be sure of the keeper. They will not play it again.
- **No tick reads sound, sea or particles:** the three endings have the same hashes without them.
- **A release stages a file once when two of its records name it,** which `dist -Dapp=belfry` needed.
- **Still open, for Step 13:** the winning script drew 97 of 100 refreshes on the M5, and `caught` 90, for the GPU's cost of shadows; and `caught` read the figures at 0.275 ms p95 against 0.25. Still to do in M50 too: hot reload of sound, sea and particles, and the rope's repeated constants.
- **Every guard** counted in the Resolutions was broken, and all are caught.
- **Bar (Mac):** `zig build test` 4,144/4,154 (10 skips), null 4,126/4,136 (10), and `-Drhi=metal` 4,159/4,180 (21). The rest of the bar passes.

**M50 Step 9, the game's rules (2026-12-25):**
- **Scripts reach all three endings on the real tower and replay exactly:** the bell rung in 2:40, caught in 0:20, drowned in 5:39.
- **A game that saves and one that loads that save are the same at every later tick,** saved on the lift, a ladder, the curved wall, with a weight in hand, in a chase and while ringing.
- **A save is checked in a world of its own first.** A wrong one is refused by name, and the running game is left as it was.
- **The owner's try came after,** with Steps 10 and 11. The lift's platform is a refuge a sexton does not reach.
- **Every guard** listed in the Resolution was broken, and all are caught.
- **Bar (Mac):** `zig build test` 4,099/4,109 (10 skips), null 4,081/4,091 (10), and `-Drhi=metal` 4,114/4,135 (21). The rest of the bar passes.

**M50 Step 8, the keeper's body and camera (2026-12-25):**
- **The keeper does every verb on the real tower:** the block, both ladders, the ledges, the rope, the lift, and the curved wall up to the balcony. A scripted tour replays exactly, and a twin rebuilt at every tick stays the same.
- **The camera is a boom over the shoulder,** which a wall shortens at once. No tick reads it.
- **Two older faults in `physics3d` are mended,** in a commit of their own, and no pin moved: a ray onto a box or a hull could answer a reversed normal, miss, or hit at no distance; and a pushed body could stick at the contact skin above a floor.
- **Every guard** listed in the Resolution was broken, and all are caught.
- **Nobody has played it.** That is Step 9's.
- **Bar (Mac):** `zig build test` 4,070/4,080 (10 skips), null 4,052/4,062 (10), and `-Drhi=metal` 4,085/4,106 (21). The rest of the bar passes.

**M50 Step 7, the bell tower and its figures (2026-12-25):**
- **`samples/belfry` draws on Metal:** the tower, its yard, buttress, lift and bell, with its records and its dusk.
- **The keeper, the sexton and the crab are made,** and `FOUNDRY_BELFRY_CLIPS=<ticks>` plays all 26 clips and blends by the door. Palms land on rungs, edges, the weight, the block and the rope.
- **Every model and texture comes from `scripts/m50/`,** and both generators' `--check` pass.
- **The lift has a stop on each floor,** which the design's schema lacked.
- **Not measured yet:** the frame at ReleaseSafe. A Debug run beside other builds read 20 ms.
- **Thirty-two guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 4,037/4,047 (10 skips), null 4,019/4,029 (10), and `-Drhi=metal` 4,052/4,073 (21). The rest of the bar passes.

**M50 Step 6, rebinding in `app`, releases by name, shorter PC suites (2026-12-25):**
- **`app.Rebinding` hears a new key or button for an action,** refuses a clash and swaps when told to. The court's copy is gone, and its screen is still its own.
- **Each release stages its own content.** `dist -Dapp=editor` had been staging `sandbox3d`'s. Packages are found by name, and a test checks every application's.
- **`scripts/m50/windows.ps1` leaves the null suite out** unless `-PhaseEnd` is given, and writes each part's time. It has never been run or parsed, since the Mac has no PowerShell.
- **Fourteen guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 4,008/4,018 (10 skips), null 3,990/4,000 (10), and `-Drhi=metal` 4,023/4,044 (21). The rest of the bar passes.

**M50 Step 5, the picture (2026-12-25):**
- **`Renderer.requestCapture` and `takeCapture` give a game a small picture of its next 3D frame,** some frames later, with no frame waiting. One that cannot be made says why.
- **`ui.Screen.image` and `imageAt` show a picture in a node,** a different one in each row if wanted.
- **The picture's pipeline is made in `Renderer.init`.** Left to the first picture, Metal could compile it in the middle of a frame, 12 to 55 ms.
- **Still to settle, in the paced loop (§14.3):** at the Mac's slower clock a picture adds 0.12 to 0.22 ms against 0.20 ms, and the first one up to 0.96 ms. At full speed they add 0.03 and at most 0.19 ms.
- **The Vulkan readbacks are only compiled here.** They run on the PC at Step 14.
- **Twenty-six guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,997/4,007 (10 skips), null 3,979/3,989 (10), and `-Drhi=metal` 4,012/4,033 (21). The rest of the bar passes.

**M50 Step 4, save slots (2026-12-25):**
- **`app.Slots` keeps 64 saves, one `.fslot` file each:** a label, a place, the time played, the packages, a picture and an unchanged `.fsav`. Key 0 is the autosave.
- **A list reads only each file's front,** and says by name why a slot cannot be used. A damaged slot is never deleted or written over by the engine.
- **A write runs on the background pool.** `scene.save.readPackages` reads a save's package set with no world, and a full disk is now `DiskFull`.
- **`Os.sweepTemporaries` removes what a crash in the middle of a write left,** after a day, for saves, profiles and settings.
- **Thirty-one guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,982/3,992 (10 skips), null 3,964/3,974 (10), and `-Drhi=metal` 3,997/4,018 (21). The rest of the bar passes.

**M50 Step 1's follow-up, a corner no longer hides the floor (2026-12-25):**
- **Of the faces a ground probe meets at once, one that can be stood on wins.** Before, the lower body handle did, and a character held by a floor could be told it was on nothing, at +Y too.
- **The corner walk has no ungrounded tick,** where 35 of 1,590 were. No pin moved.
- **Seven guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,944/3,954 (10 skips), null 3,926/3,936 (10), and `-Drhi=metal` 3,959/3,980 (21). The rest of the bar passes.

**M50 Step 3, what a player allows is kept in the profile (2026-12-25):**
- **`foundry:profile` v2 remembers what a player allowed or refused each mod,** by package and version. A version 1 profile converts when it is read, and the first write keeps the old file.
- **`ModSet.unanswered` lists what to ask before any mod's code is opened,** and `allowsNative` and `grantsFor` are what a host acts on. The screen is Step 12's.
- **A profile made from a save's list takes no consent or grant from the save.**
- **An older fault is mended:** on a first run, a new profile that was applied was listed twice and taken for unwritten.
- **Thirty-one guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,939/3,949 (10 skips), null 3,921/3,931 (10), and `-Drhi=metal` 3,954/3,975 (21). The rest of the bar passes.

**M50 Step 2, hands that hold (2026-12-25):**
- **`anim.Hands` holds world points a game finds,** after feet and aims, from the `arms` of `foundry:animation_set` v4. It is presentation only and is never saved.
- **The animation panel shows each hand,** by `Report.addHands`.
- **Twenty-five guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,927/3,937 (10 skips), null 3,909/3,919 (10), and `-Drhi=metal` 3,942/3,963 (21). The rest of the bar passes.

**M50 Step 1, a character's own up (2026-12-25):**
- **A character walks from a floor up a wall, under the ceiling and home,** by `World.setCharacterUp`. Only the game turns it, and a turn that would overlap something is refused.
- **Nothing at +Y changed.** No pin was edited.
- **Found, and being mended:** where a floor and a steep face that leans back are touched at once, the ground probe could report no ground. It is older than this step.
- **Twenty-five guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,910/3,920 (10 skips), null 3,892/3,902 (10), and `-Drhi=metal` 3,925/3,946 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M50's design (2026-12-25), accepted the same day:**
- **`samples/belfry`,** a third-person game slice in one bell tower with a rising tide, in sixteen steps. It ends in a published pre-release, which needs its own yes from the owner.
- **Engine work is only what earlier designs left to M50:** a character's own up, hands, save slots with pictures, and what a player allows a mod.
- **The PC's test time:** the null suite leaves the PC, except at a phase's last milestone. Building the PC's tests on the Mac is M51's design to decide, from times M50 records.
- **A fault found by reading, not yet fixed:** `zig build dist -Dapp=editor` stages `sandbox3d`'s content (`build.zig:1362`). Step 6 mends it.

**M49 Step 15, the close (2026-12-25):**
- **Every document that left Lua to M49 names it done,** `scripting.md` says where binding 3 differs, and ADR-0110 to ADR-0113 are implemented.
- **Step 14's slow tick is the game's first,** when `gardener` makes everything it has. It is not a hitch in play.
- **The README** had stopped at six versions of the table and 261 calls. It says ten and 445.
- **For M50's design:** whether a PC step still needs the null suite, which the Mac runs too, and building the PC's tests on the Mac. The owner has not decided either.
- `zig build test` 3,894/3,904 (10 skips), null 3,876/3,886 (10), and `-Drhi=metal` 3,909/3,930 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, `abi-v10-test` on Metal, and the guides' 151 checks and 19 Lua examples.

**M49 Step 14, Windows/Vulkan (2026-12-25):**
- **The exit holds:** all 22 windowed runs pass on the A750 with nothing from validation, and the replay's hash is the same in every process there, and on the Mac.
- **Every budget holds,** the nearest at about half. Saves cross both ways as the same bytes, and a host with no scripts is not measurably slower than M48's.
- **Intel's driver 32.0.101.9261 crashes when the device is destroyed,** after a sample has stopped and saved. M48's build and a small C program with no Foundry code do it too. On exactly that driver Foundry now leaves the emptied device to the system, as the owner decided, and every run ends cleanly.
- **One check mended:** `sandbox-net-proof` takes a reset as well as a close when the forger leaves. The driver workaround is the step's one engine change.
- **Suites on the PC:** ReleaseSafe 890/896 (6 skips), Vulkan 4,170/4,200 (30), null 3,867/3,886 (19), and `courier`.
- `zig build test` 3,894/3,904 (10 skips), null 3,876/3,886 (10), and `-Drhi=metal` 3,909/3,930 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 13, `gardener` on Metal (2026-12-24):**
- **`sandbox3d` runs scripts,** up to eight, in its native mods' host, with the same grants, limits and saves. A build without Lua says so and runs on.
- **`gardener` is a mod in Lua alone,** with a library, `plants`: somebody who walks and works, a plant shaped in the background, a barrow that carries the player, and a panel in two languages.
- **All ten windowed runs pass within budget.** The first ones did not. Small arguments of a script's calls now cost no collection, which helps every script, and `gardener` spreads its work over ticks.
- **Fixed on the way:** a reload that ran out of memory could leave animation rigs pointing at freed assets, and a test of Step 7's failed on a busy computer.
- **The guides' nine Lua packages** run in this sandbox too, headless.
- **Twenty-four guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,893/3,903 (10 skips), null 3,875/3,885 (10), and `-Drhi=metal` 3,908/3,929 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 12, hostile scripts and the guides (2026-12-24):**
- **The exit holds:** every Lua example in the guides runs in a real VM, and no hostile script stops the host or changes the script beside it.
- **The sweep found a fault, now fixed:** a script that left a panel open for three frames lost its `frame` for good, even after its author mended it. It now stops at the first and is told which call is missing.
- **A frame had no `table` library.** It has now.
- **Every script's memory repeats exactly now, not only a job's,** so where memory lies decides nothing. Each script's heap reserves twice its limit.
- **`script-mods.md` is rewritten,** and seven more guides have a Lua form. `scripts/m49/guides.py` runs them all.
- **Thirty-one guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,878/3,888 (10 skips), null 3,860/3,870 (10), and `-Drhi=metal` 3,893/3,914 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 11, background work (2026-12-24):**
- **A script runs a job written in Lua on the pool,** bytes in and bytes out, in a VM of its own whose heap is part of the job's output. It also asks for assets ahead. Every call of v10 is now bound or has its reason.
- **The exit holds:** a tick sees each answer on exactly its chosen tick, in all 24 orders of finishing and on real threads.
- **A job's memory now repeats exactly.** Lua hashed some keys by address, so a job near its limit could pass once and fail the next time. A script's main VM still does; Step 12 measures and settles that.
- **A start costs 43 µs with a few bytes and 154 µs with 64 KiB, at p95.** The largest input, 1 MiB, takes 1.7 ms and misses the 0.5 ms budget; the guide will say so.
- **Fifty-one guards** were broken: a test catches fifty, and the last does not build.
- **Bar (Mac):** `zig build test` 3,870/3,880 (10 skips), null 3,852/3,862 (10), and `-Drhi=metal` 3,885/3,906 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 10, networking (2026-12-24):**
- **A script serves and joins network sessions.** `sandbox --script courier:content` gives the session to a Lua mod in place of the markers. Three calls are left to bind, the asset requests.
- **The exit holds:** separate processes exchange commands and state through `courier`, and forged, oversized and lying peers harm neither side.
- **Review found a hole in `courier`:** a client leaving as it was admitted could end everyone's session. It is fixed and tested.
- **A script's bytes are not compared between peers,** so a networked script checks all it receives. The guide says so in Step 12.
- **Forty-four guards** were broken, and all are caught.
- **Bar (Mac):** `zig build test` 3,843/3,853 (10 skips), null 3,825/3,835 (10), and `-Drhi=metal` 3,858/3,879 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal. `sandbox-net-proof` and `sandbox-net-matrix` pass too.

**M49 Step 9, panels, words and input's writes (2026-12-24):**
- **A script draws in 2D, runs widgets and content layouts,** formats words in the player's language, reads what is loaded, and rebinds an action. 25 calls are left to bind: 22 of networking and three asset requests.
- **The exit holds:** a script's layout runs in two languages, and a rebinding is saved only with the grant.
- **What a script switched goes back when it stops:** contexts, rumble, screens and references. What the player chose stays.
- **Three theme calls are withheld,** since a pushed style would outlive its script. The account is now 265 calls for binding 3 and 100 withheld.
- **A string above 16 KiB cannot cross,** and a row that promises more does not build.
- **Twenty-seven guards** were broken, and a test catches each. They found that 16-bit integers were passed as eight bytes, now fixed.
- **Bar (Mac):** `zig build test` 3,832/3,842 (10 skips), null 3,814/3,824 (10), and `-Drhi=metal` 3,847/3,868 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 8, animation and sound (2026-12-24):**
- **A script animates figures, corrects their feet and aim, and plays sounds and music.** 118 calls are left to bind.
- **The exit holds:** its figure walks by its machine and survives a save, and a sound starts on its exact frame.
- **A voice that has ended is an answer, not a fault,** and a full ledger drops ended voices before it refuses a new one.
- **Nine guards** were broken and all are caught, one after a test of its own.
- **Bar (Mac):** `zig build test` 3,821/3,831 (10 skips), null 3,803/3,813 (10), and `-Drhi=metal` 3,836/3,857 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 7, bodies and finding a way (2026-12-24):**
- **A script has 2D and 3D bodies, characters, queries, navigation meshes and crowds.** 151 calls are left to bind.
- **The exit holds:** its people cross a mesh built from its own recipe, the same every time, and its platform carries the game's own character.
- **A 2D body is checked against the script's own ledger,** since the ABI keeps no owner for one.
- **Eleven guards** were broken and all are caught.
- **Bar (Mac):** `zig build test` 3,815/3,825 (10 skips), null 3,797/3,807 (10), and `-Drhi=metal` 3,830/3,851 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 6, things to see (2026-12-24):**
- **A script can make meshes, textures and materials,** run particle emitters, set the sky, the tone and the exposure, and hold the camera and the pointer.
- **An array is a flat table of numbers or a string of their bytes.** Counts are filled in. A table costs an instruction for each number, a string one for each 64 bytes.
- **The exit holds:** a mesh and a texture computed in Lua read back the right colours on Metal.
- **Fourteen guards** were broken. Thirteen are caught, four of them after a sharper test, and one guards against something Lua does not do today.
- **Bar (Mac):** `zig build test` 3,810/3,820 (10 skips), null 3,792/3,802 (10), and `-Drhi=metal` 3,825/3,846 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 5, the language (2026-12-24):**
- **Lua has angles that are the same everywhere:** `math.sin` to `math.acos`, from `core.trig`, pinned by hash. `core.trig` gains `sinCos` in radians and `atan2`.
- **It has bytes:** `string.pack`, `unpack` and `packsize`, little end first. Data that ends too soon is an answer, `nil, "short"`, and not an error.
- **`table.concat`** joins up to 65,536 values.
- **What C does for a script is spent from its instruction budget.**
- **The exit:** a C99 file reads what Lua packed, and Lua what it wrote.
- **Seventeen guards** were broken. One was not caught at first and found a fault in `table.concat`'s bound, now mended and tested.
- **Bar (Mac):** `zig build test` 3,802/3,812 (10 skips), null 3,784/3,794 (10), and `-Drhi=metal` 3,817/3,838 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 4, modules (2026-12-24):**
- **A package may be several files,** by `foundry.import("plants:scripts.shape")`: its own, and those of packages its manifest requires. An override may replace one, as it may any asset.
- **They reload together.** The exit edits three files and a library on disk: any one replaces the whole package, or nothing changes and the last version runs on.
- **A refused attempt is tried again** when any file it asked for changes, even one that was missing.
- **`mod.Entry` has `requires`,** and a host puts it in the script's descriptor.
- **A diagnostic names the file its line is in.**
- **Eighteen guards** were broken and all are caught.
- **Bar (Mac):** `zig build test` 3,791/3,801 (10 skips), null 3,773/3,783 (10), and `-Drhi=metal` 3,806/3,827 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 3, `setup`, the ledger and cleaning up (2026-12-24):**
- **A script can place instances and lights,** move them, spawn scenes, and read and set the hierarchy. 224 calls are left to bind.
- **What it makes is in the slot's second ledger,** and goes when the script stops, reloads or is given a loaded state. `setup(state, own)` then builds it again. Nothing of it is saved.
- **The exit holds,** in a host that lends every subsystem: a script that faults holding the camera leaves every count at zero, and one that is edited, or saved and loaded, has exactly what its state says.
- **`script-engine-test` is new** and in `zig build test`. It is where scripts meet the real engine from here on.
- **Twenty-five guards** were broken and all are caught.
- **Bar (Mac):** `zig build test` 3,781/3,791 (10 skips), null 3,763/3,773 (10), and `-Drhi=metal` 3,796/3,817 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 2, the frame side (2026-12-24):**
- **A script may have a `frame`,** called once a rendered frame, which can draw a panel and cannot change the game. The file is evaluated twice, so the two sides share no local and no global.
- **It reads `state` and `own` through read-only views,** and speaks to the simulation only by `foundry.send(name, value)`, which the next tick finds in `step.messages`.
- **The exit holds:** one recorded click lights one lamp, and the state after every tick and the saved world hash the same at 30, 60 and 180 frames a second.
- **Library tables are read-only in binding 3,** for both sides.
- **Six UI calls came forward from Step 9,** since the exit needs a button. 246 calls are left to bind.
- **Eighteen guards** were broken and all are caught.
- **Bar (Mac):** `zig build test` 3,763/3,773 (10 skips), null 3,745/3,755 (10), and `-Drhi=metal` 3,778/3,799 (21). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M49 Step 1, described calls and binding 3's skeleton (2026-12-24):**
- **A script can ask for `binding 3`,** which needs `FoundryApi_v10`. It adds sixteen calls to binding 2's: the package's own grants, limits and holds, what program it is in, and input as the tick sees it.
- **Each call is a row in `calls.zig`,** checked against `foundry.h` as it compiles. One C function, `described.c`, reads the arguments and pushes the answers for all of them.
- **All 445 entries are accounted for,** in the design's own numbers: 47 reached before, 268 for binding 3 (16 have rows, 252 are listed by the step that binds them), 11 superseded, 22 the manager's and 97 not for scripts. An entry in no list, or in two, does not build.
- **Not there yet:** `setup`, `frame`, `own`, modules, and rows for arrays, bytes, cursors and in-out values, which arrive with the first step whose calls use them.
- **Bindings 1 and 2 are unchanged.**
- **Thirteen guards** were broken and all are caught, four by the compiler.
- **Bar (Mac):** `zig build test` 3,745/3,755 (ten skips), null 3,727/3,737, and `-Drhi=metal` 3,760/3,781 (21 skips). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

**M48 Step 15, the close (2026-12-23):**
- **`FoundryApi_v10` is frozen,** v9 plus 152 calls, pinned beside v1 to v9.
- **The roadmap's row was read against the table first.** Every item is there. Two things older designs expected of M48 were in neither its row nor its design, and now have owners: asset loaders registered by a mod (M115) and a mod's navigation mesh drawn for its author (M120).
- **`public-abi.md` had named a contract that never existed:** v1 calling back a mod's asset loader and telling it of a reload. It is corrected.
- **Every document the design names has its dated note,** and the README, which had stopped at M45, says M48.
- **M49 inherits one duty:** the script host must mark its caller, so that a script can have a policy.
- **Bar (Mac):** `zig build test` 3,730/3,740 (ten skips), null 3,712/3,722, and `-Drhi=metal` 3,745/3,766 (21 skips). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, `abi-v10-test` on Metal, and the guides' 151 checks. Windows was not run again: since Step 14 the code changed by one comment and one test's pin.

**M48 Step 14, `tinker` on Windows/Vulkan (2026-12-23):**
- **The engine needed no change.** `tinker` ran all nine of its cases on the Arc A750 in a window, each with and without validation, and every validation log is clean.
- **A save is the same bytes on both machines,** the Mac's re-saved on the PC and the PC's on the Mac.
- **Tick hashes equal a second run's:** `tinker`'s 1,800 ticks in two processes, and the tour's four hashes with all three mods.
- **Within budget on the A750:** its system 0.183 ms (0.60), its frame callback 0.216 ms (0.50), figures and instances 0.081 ms (0.30), each the worst p95 without validation. With no mods the sample is no slower than M47's.
- **One of Step 12's tests was wrong and is fixed.** It hashed a component's padding, so at ReleaseSafe on Windows it sometimes said that a hostile mod had changed an honest one's simulation. A copy that compared both ways found only padding different.
- **`scripts/m48/`** runs all of it on the PC.
- **Bar (Windows):** `zig build test vulkan-test -Drhi=vulkan` under validation 4,005/4,035 (thirty skips), null 3,703/3,722 (nineteen), and at ReleaseSafe sandbox3d's, the ABI's and the integration tests with the real DLLs 640/645 (five).
- **Bar (Mac):** `zig build test` 3,730/3,740 (ten skips), null 3,712/3,722, and `-Drhi=metal` 3,745/3,766 (21 skips). Step 13's counts are higher because its runs also named `sandbox3d-tinker-test`, which counts those ten tests twice. These also pass: `zig fmt`, all four `check` variants, and the four samples' thirty-frame runs.

**M48 Step 13, `tinker` in sandbox3d on Metal (2026-12-23):**
- **sandbox3d lends mods everything it has** (rigs, sound, music, a UI of their own, a turn in the frame, the camera and the look) and grants nothing unless `FOUNDRY_SANDBOX3D_GRANTS` says so. `FOUNDRY_SANDBOX3D_LIMITS` lowers a limit.
- **`tinker` is one C99 mod that uses all of v10:** a figure who walks round its own workshop, a bench made in a background job, a forge, a cart that carries the player, and a panel in English and Polish.
- **It runs with every grant, with none, under limits below its needs, beside the orbiter and `plinth`, and across a save and a restart.** Without a grant or a limit it says what it goes without, and nobody else changes.
- **1,800 ticks hash the same** whenever its background work ends, and its save re-saves byte for byte.
- **Within budget on the M5:** its system 0.192 ms (0.30), its frame callback 0.199 ms (0.25), figures and instances 0.102 ms (0.15), each the worst p95 of seven runs. With no mods the sample is no slower.
- **A fault from M3 is fixed:** a refused content package location crashed `Engine.init` where it should have answered an error.
- **The guides are up to date** with what the sandbox lends, and `swap`'s rebinding has run. `sound.md` now says to copy its sounds beside the library.
- **The owner played it, heard it and accepted it** the same day. No pad was there to rumble.
- **Seven guards** were broken and all are caught, two only after a test was made stricter.
- **Bar (Mac):** `zig build test` 3,740/3,750 (ten skips), null 3,722/3,732, and `-Drhi=metal` 3,766/3,787 (21 skips). These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, `abi-v10-test` on Metal, the guides' 151 checks, the level and tilted tours without mods and the tilted one with three, and the `room` and `court` releases staged.

**M48 Step 12, the hostile mod, the external client and the guides (2026-12-23):**
- **No fault was found in the engine,** and nothing in it changed but one comment in `foundry.h`.
- **A hostile C99 mod attacks all of v10** in a test host that lends every subsystem, beside an honest mod whose simulation must hash the same as when it is alone. Three seeds of 10,000 random calls go with it, over a quarter of them accepted.
- **A client written outside the repository calls all 152 entry points,** built as C99 and C++17 for three targets and run on the Mac.
- **Four new guides** (`policy.md`, `interface.md`, `sound.md`, `figures.md`), and the older ones brought up to v10. `scripts/m48/guides.py` compiles every C example and package in them.
- **Three faults in published guides are fixed:** `beacon` made an entity in its init, which kept the next mod from registering a component; `authoring.md`'s cursor resets never compiled; and two examples failed the strict C99 and C++17 builds.
- **Not run yet:** `swap`'s rebinding, and nobody has seen or heard the new examples. Both need Step 13's host.
- **Twenty-four guards** were broken. Twenty-three are caught, four only after a test was made stricter; the last changes nothing, because the next frame does the same work.
- **Bar (Mac):** `zig build test` 3,720/3,730 (ten skips), null 3,702/3,712, and `-Drhi=metal` 3,735/3,756 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, the twelve v10 fixtures as C99 and C++17 on three targets, and the guides' 142 checks.

**M48 Step 11, input's writes, rumble and outputs (2026-12-23):**
- **Seven calls,** 445 in all: a mod switches input contexts, changes the player's bindings, rumbles a pad, and lists and chooses the audio output. Each is by grant, but for contexts of the mod's own.
- **A rebinding goes to the player's file and stays there.** One that clashes with another action is refused and names it; one that changes nothing writes nothing.
- **Contexts, rumble and the output are put back when the mod goes,** to what the host had, unless the host has changed them since.
- **Bindings and outputs are refused in a system;** a context or a rumble may come from one.
- **A host lends nothing new.**
- **Forty-eight guards** were broken and all are caught, two only after a test was made stricter.
- **Bar (Mac):** `zig build test` 3,712/3,722 (ten skips), null 3,694/3,704, and `-Drhi=metal` 3,727/3,748 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the eleven v10 fixtures as C99 and C++17 on three targets.

**M48 Step 10, text, strings and UI (2026-12-23):**
- **Forty calls,** 438 in all: a mod draws scalable text, says messages in the player's language, runs `foundry:ui_layout`s of its own, and has M44's widgets, popups, focus and motion for a panel built in code.
- **What a mod gives a screen is copied,** and it asks for what changed. A name the layout lacks is counted, never an error, because another mod may replace the layout.
- **A mod's widgets join the game's focus order,** and each screen's are its own, on one layout or two.
- **Text, strings, languages and layouts are refused in a system,** since two players of one game read different languages.
- **A gap in M46 is closed:** a theme resolved through the table never had the language's fallback fonts.
- **A host lends nothing new.**
- **Seventy-eight guards** were broken and all are caught, three only after a test was made stricter.
- **Bar (Mac):** `zig build test` 3,702/3,712 (ten skips), null 3,684/3,694, and `-Drhi=metal` 3,717/3,738 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the ten v10 fixtures as C99 and C++17 on three targets.

**M48 Step 9, sound (2026-12-23):**
- **Sixteen calls,** 398 in all: a mod starts a sound on an exact frame of the sample clock, places and fades it, and learns when it began and ended. While it holds the mix or the music it changes the listener, buses and effects, or plays its own playlists.
- **What a holder sets stands beside what the game sets.** Gains multiply, so the player's volumes still count, and the game's own calls go on being remembered. When a hold ends the game has everything back, its playlist where it was left.
- **A voice belongs to the mod that started it,** by v1's `audio_play` too. Voices are limited, and a mod that goes leaves none behind.
- **Whatever follows the audio device is refused in a system.**
- **Two faults in M30 and M31 are fixed:** a bus gain the game had set was lost when a reload changed the mix's shape, and a playlist whose resumed start was refused forgot its place.
- **A host lends `Host.music`** beside its mixer; `sandbox3d` does in Step 13.
- **Seventy-eight guards** were broken and all are caught, five only after a test was added or made stricter.
- **Bar (Mac):** `zig build test` 3,674/3,684 (ten skips), null 3,656/3,666, and `-Drhi=metal` 3,689/3,710 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the nine v10 fixtures as C99 and C++17 on three targets.

**M48 Step 8, animation (2026-12-23):**
- **Fourteen calls,** 382 in all: a mod gives an entity an animator, plays it by hand or steers its machine, reads its events and moves, and has a skinned instance follow it, with feet that stand on the ground and joints that aim.
- **A mod's figure survives a save with no work.** The boundary holds the sets and machines the world's animators name; the mod finds its entity again by a component of its own.
- **`scene.animation.Figure`** is the one way from an animator to a palette. The pacer, the strafer and the court's warden use it, and every pinned hash is what it was.
- **A figure is drawn between its last two ticks,** at a place computed after mods' systems have run, so its feet are not a tick behind it.
- **A host lends `Host.rigs` and `Host.animator_events`,** calls `pump` before it advances animators and `prepareFrame(alpha)` before it submits. `sandbox3d` has the order now and lends them in Step 13.
- **Thirty-nine guards** were broken and all are caught, two only after a test was made stricter.
- **Bar (Mac):** `zig build test` 3,662/3,672 (ten skips), null 3,644/3,654, and `-Drhi=metal` 3,677/3,698 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the eight v10 fixtures as C99 and C++17 on three targets.

**M48 Step 7, navigation (2026-12-23):**
- **Eighteen calls,** 368 in all: a mod builds a navigation mesh from a recipe and boxes of its own, asks it for places and paths, and runs crowds on it. The mod moves the bodies.
- **`app.NavRecipe`** is the one way from a recipe to a build. Both samples use it, and all seventeen of their hashes were equal before and after.
- **A crowd walks only on a mesh built for a tick,** and a system may not ask about one built for presentation, so no simulation follows a thread.
- **A bug found in M33 and fixed in its own commit:** an agent exactly on a wall's corner could stay there for ever. `sandbox3d`'s pawns gave up 118 times in two minutes and now never do. Its crowd hash moved once by that; the court's did not (`agents.md`, at its end).
- **A small hole in Step 2's jobs is closed:** one released and still running after its tick went on counting.
- **Forty-eight guards** were broken and all are caught, three only after a test was added.
- **Bar (Mac):** `zig build test` 3,654/3,664 (ten skips), null 3,636/3,646, and `-Drhi=metal` 3,669/3,690 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the seven v10 fixtures as C99 and C++17 on three targets.

**M48 Step 6, bodies (2026-12-22):**
- **Thirteen calls,** 350 in all: a mod's body may be a hull, a mesh or a compiled shape, with a scale, a surface and a push; its platform carries and pushes characters; and a ray, cast, sweep or contact names the surface it met.
- **Bodies of one compiled shape share one copy,** freed with the last. A mesh from an array counts as runtime geometry until its body goes.
- **Two gaps closed on the way:** the character limit was enforced by no call, and v6's `physics3d_character_feet` was wrong where a game's up is not +Y.
- **`physics3d_report` is refused in a system,** because the game chooses when its counters restart.
- **Twenty-seven guards** were broken and all are caught.
- **Bar (Mac):** `zig build test` 3,631/3,641 (ten skips), null 3,613/3,623, and `-Drhi=metal` 3,646/3,667 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the six v10 fixtures as C99 and C++17 on three targets.

**M48 Step 5, particles, lights and the look (2026-12-22):**
- **Thirteen calls,** 337 in all: a mod runs particle emitters, makes lights that cast and lights with a size, makes the lights a model places, and chooses the frame's environment and tone while it holds the look.
- **A host lends `Host.render3d_particles` and calls `Host.applyLook(&view, dt)`** just before it begins the view; sandbox3d does both.
- **Casting needs the grant,** and is limited. v6's calls still refuse it. A second directional caster in a frame lights without its shadow, counted, instead of failing the frame.
- **The look's calls only remember an ID,** and what was there before stays until the choice is ready. Ending the hold gives everything back.
- **A frame callback may not change an emitter,** because a system may read its count.
- **Twenty-one guards** were broken and all are caught, one only after its test was made stricter.
- **Bar (Mac):** `zig build test` 3,621/3,631 (ten skips), null 3,603/3,613, and `-Drhi=metal` 3,636/3,657 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the five v10 fixtures as C99 and C++17 on three targets.

**M48 Step 4, runtime geometry (2026-12-22):**
- **Fifteen calls,** 324 in all: a mod's own meshes, textures and materials, instances of them, its materials on compiled models, and moving many instances at once.
- **`render3d.Geometry`** is new: it keeps what an owner computes and sends it at the host's `pump`, once a frame. A host points `Instances.geometry` at one; sandbox3d does.
- **No answer but the three state calls depends on the upload pool,** and those are refused in a system, so a system may make and change geometry and stay deterministic.
- **What was destroyed but is still drawn still counts** against its owner's limit, and a mesh counts as its largest contents.
- **The readbacks prove something only on Metal.** `zig build test` uses the null device: `AGENTS.md` now asks for `abi-v10-test -Drhi=metal` as well.
- **Twenty guards** were broken. Nineteen are caught, five of them only after the tests were made stricter; the last is checked twice.
- **Bar (Mac):** `zig build test` 3,615/3,625 (ten skips), null 3,597/3,607, and `-Drhi=metal` 3,630/3,651 (21 skips). These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the four v10 fixtures as C99 and C++17 on three targets.

**M48 Step 3, the frame callback, the camera and the pointer (2026-12-22):**
- **Four calls,** 309 in all: `frame_callback_register`, `frame_callback_unregister`, `render3d_camera_set` and `pointer_capture_set`.
- **A host sets `Host.calls_frames` and calls `Host.frame(view)`** with its 2D frame and its UI open. Mods run in load order, each with its own ids, containers and scopes; what one leaves open is closed for it, and three frames in a row turns it off.
- **Thirty calls that change the simulation answer `REFUSED` there.** A new `world_` or `physics` call that nobody has classed as a change or a read does not compile.
- **`Host.heldCamera()`** is the holder's camera once placed. Ending a hold drops the camera or lets the pointer go, however it ends.
- **No sample calls either yet.** sandbox3d never has its UI and its 2D open together; Step 13 must bring them together for `tinker`.
- **Twenty guards** were broken. One was missed at first, and its test was fixed to catch it.
- **Bar (Mac):** `zig build test` 3,606/3,616 (ten skips), and null 3,588/3,598. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the three v10 fixtures as C99 and C++17 on three targets.

**M48 Step 2, jobs and asynchronous acquisition (2026-12-22):**
- **Six calls,** 305 in all: `job_start`, `job_poll`, `job_release`, and `asset_acquire_start`, `_poll` and `_release`. A result is for presentation, or for a tick chosen as the work starts; a system sees it on exactly that tick.
- **A host lends `Host.tasks` and `tasks_allocator`, and calls `Host.pump()` before each fixed step.** sandbox3d does. `pump` counts its own calls, because a loaded save can move a tick number.
- **No table call works inside a job,** of any version, except `result_name`.
- **`core.Tasks.finish(done)`** is new: it waits for one task, or runs it if no thread has begun it.
- **Merging a save into a live world is M60's alone;** the owner took it out of M103.
- **Twelve guards** were broken. One was missed at first, and its test was fixed to catch it.
- **Bar (Mac):** `zig build test` 3,596/3,606 (ten skips), and null 3,578/3,588. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and `policy_client.c` and `job_client.c` as C99 and C++17 on three targets.

**M48 Step 1, the policy and v10's skeleton (2026-12-22):**
- **`FoundryApi_v10`** is v9 unchanged and six calls, 299 in all: `mod_granted`, `mod_limits`, `mod_hold_acquire`, `mod_hold_release`, `host_info` and `render3d_stats`. It is not frozen until the close.
- **A host sets `Host.policy`,** asked once per mod by content ID: grants, limits and holds, nothing granted by default. `foundry:mod` v3 has `wants`, carried in the resolved entry.
- **Use is counted from live slots,** never kept, so no release path can leak a count. No v10 call creates anything yet, so `LIMIT` first answers a mod in a later step.
- **One correction to the design:** the default light limit is 4, half of the shared 8, as its own rule says.
- **`abi` is granted `anim`, `nav` and `locale`, and `app` `nav`** (ADR-0109).
- **Twelve guards** were broken and seen to fail. `zig build abi-v10-test` runs v10's tests alone.
- **Bar (Mac):** `zig build test` 3,583/3,593 (ten skips), and null 3,565/3,575. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and `policy_client.c` as C99 and C++17 on three targets.

**M47 closed (2026-12-22):**
- **The documents:** each discrepancy got a dated note, in `entity-storage.md` (§9, §11, §13's fifth question now M103's), `scripting.md` (§11, §15's first limit answered), `content-schemas.md` (§10, `f64` stays), `distribution.md` (settings migrations answered by M14), `public-abi.md` (v9, 293 calls) and ADR-0090 (M48 is v10). The modding guides (`native-mods.md`, the README, `script-mods.md`) also said mod components and script state are not saved, and each gained a note.
- **v9 is frozen:** `agreement.zig` pins its declaration beside v1–v8. A placeholder pin failed the test, and that was the guard's mutation.
- **Records:** ADR-0102 to ADR-0104 are implemented, in their status lines and `CLAUDE.md` §4.1. §9's row and §4.3's `scene` entry name M47. The roadmap has M47 complete, M48 as "Public API v10" and M49 as v6 to v10, and M50, M55, M103 and M147 gain §1's items. `AGENTS.md` gains M47's runs, and the design index marks it complete.
- **Cleanup:** the PC's checkout and evidence and the Mac's scratch were removed by explicit path.
- **Bar (Mac):** `zig build test` 3,570/3,580 (ten skips), and null 3,552/3,562; `abi-test` 149/149 with v9's pin. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check` and `zig build`. The header itself did not change.

**M47 Step 8, Windows/Vulkan (2026-12-22):**
- **A save is the same bytes on both machines, both ways.** The Mac's sandbox3d save with the orbiter (10,037 bytes) loads on the PC and re-saves byte for byte, with and without validation. The PC's save, written with the orbiter as a DLL, loads on the Mac and re-saves byte for byte.
- **F9 comes before F5 within a frame** in sandbox3d, so `f9@n,f5@n` re-saves exactly what it loaded, with no tick between.
- **`scripts/m47/`** (setup, `windows.ps1 -Mode build|desktop`, launch) ran ten windowed runs from a relocated read-only ReleaseSafe install on the A750, each with and without validation. The runs were save, restart, without the orbiter, the version 1 fixture and the Mac's save. All passed, and every validation log was clean.
- **Two windowed runs of the same keys write different saves** on either machine, because frame and tick are not locked (turn 306 against 322). Portability is the re-save, as §12 asks.
- **PC timing:** saves 0.11–0.20 ms; loads 0.40–0.99 ms, except three first reads at 4.8–5.5 ms while the gallery loaded. The 2 ms budget is the M5's, where loads stayed at 0.26–0.42 ms.
- **PC suites (`-j2`, below normal):** null `zig build test` 3,543/3,562 (19 skips); Vulkan `test vulkan-test` under validation 3,845/3,875 (30 skips); `sandbox3d-test abi-test integration-test` at ReleaseSafe 423/428 (5 skips).
- **Bar (Mac):** `zig build test` 3,570/3,580 (ten skips), and null 3,552/3,562. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check` and `zig build`. No guard was added, so none was broken; the proof is the byte comparison.

**M47 Step 7, the encounter's save (2026-12-22):**
- **`sandbox:lit`** (`order u32`, `at u64`) is declared in the sandbox's content as a `foundry:component_type`, the first a sample ships. Each beacon template carries it unlit. The field registers content-declared types with `registerFromStore` before any entity.
- **The encounter is binding 2** (manifest `abi { min 9 max 9 }`). It stamps each beacon it lights with `component_set`. Its state, at version 2, keeps its own clock, because the engine's tick restarts at each launch. Its `migrate` from version 1 keeps the lit beacons.
- **`mod.manifest` accepted only binding 1**, so fpack refused the sandbox's manifest without a message. It now accepts binding 2 with a range holding v9, else `ScriptRequiresAbiV9`.
- **The field owns the save's `Storages` and report.** The script host registers each package's state, puts it in before a save and gives it back after a load. F5, F9, the save on exit and `FOUNDRY_SANDBOX_LOAD` carry the package set and storage. Loads go over the live world, so the scripts keep running: `worldReplaced` and `rebuildWorld` are gone, and a refused save leaves the field alone. The startup load now comes after the scripts start.
- **Metal runs (M5, ReleaseSafe):** a session saved on exit with beacon 1 lit at 330. A restart brought it back lit at 330 and restored the state owning it, then lit beacon 2 at 360 and put the ring out at 450.
- **One guard** was broken and seen to fail (binding 2 accepting v2).
- **Bar (Mac):** `zig build test` 3,570/3,580 (ten skips), and null 3,552/3,562. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check` and `zig build`. The ABI header did not change.

**M47 Step 6, the orbiter's save (2026-12-22):**
- **The orbiter is a v9 mod** at package version 2:
  - **Its turn:** a saved `orbiter:spin` component (`turns i64`, `spun u32`) on the parent it makes, laid out by `offsetof`, with a converter from version 1.
  - **Its storage:** `orbiter:memory`, holding the pair's handles and how many pairs it has made.
  - **Its pair** is made on its first tick whenever storage holds none alive.
- **F5** writes the package set and each package's storage. **F9** loads over the live world, fills storage, and logs how the packages differ, the storage counts and the time taken.
- **`World.loadOver`:** a load over a world that has had entities. It validates the whole file first, then destroys every entity and puts the save's slots in place, keeping types and systems. Without it, a native mod's registrations could not survive F9.
- **Native mods load before the orrery is populated**, since a component type comes before any entity. The orrery keeps its M46 handles, so the M34 pacer save still holds.
- **Schema lookup:** registration (v1's and v9's) falls back from the world's registry to the engine's, which holds every package's schemas (`calls_scene.packageSchema`).
- **`testdata/saves/orbiter_v1.fsav`** is the version 1 fixture. The sample wrote it from a temporary orbiter build whose spin held only `turn`.
- **Metal runs (M5, ReleaseSafe):** with the orbiter; a restart that loads; without it (reported missing, storage kept); and from the fixture (migrated). A save took at most 0.29 ms and a load at most 0.39 ms, against 2 ms.
- **Three guards** were each broken and seen to fail.
- **Bar (Mac):** `zig build test` 3,570/3,580 (ten skips), and null 3,552/3,562. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, `zig build`, and the orbiter as C99 on three targets.

**M47 Step 5, script components and saved state (2026-12-22):**
- **Binding 2** is binding 1 unchanged, plus `foundry.component_get`/`component_set` by field name and a module `migrations` table. A write needs an update and an entity in the package's ledger. Migrations are registered once per type, before the package's system exists, and run as converters on whichever VM the slot holds.
- **A script's state is storage:** `foundry:script_state` v1 (a version and lower-case hex bytes) through `Storages.registerState/setState/state`. The bytes are the ledger followed by §11's snapshot, made by `Manager.saveState` and taken by `Manager.loadState` (restored, migrated, initialised, skipped or failed).
- **v9 grows to eighteen calls, 293 in all:** `world_component_type_field_offset`, `world_component_converters` (only the declaring package, and only once) and `record_get_f64`. The setters now also write a type the caller's own package declares in content.
- **`engine/tests/script_saves.zig`** proves the exit criterion against the real table. A lamp lit in Lua at version 1 is converted by the package's Lua migration at version 2, its state migrated, then written again through the kept handle. A third session restores it and re-saves byte for byte.
- **Eight guards** were each broken and seen to fail. Two tests were sharpened after their first mutations passed.
- **Bar (Mac):** `zig build test` 3,565/3,575 (ten skips), and null 3,547/3,557. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, and the saves and input clients as C99 and C++17 on three targets.

**M47 Step 4, `FoundryApi_v9` (2026-12-22):**
- **v9 is v8 plus fifteen calls** (290 in all): registering a saved component by layout with converters, typed component getters (any savable type) and setters (the caller's own layout types only), mod storage register/bytes, and the last load's package report by list and index. v8 is pinned frozen; the loader offers v9.
- **Native converters** go from one old version straight to today's struct (`scene.component.Upgrade`, and the same for storage), reading the old block as a `FoundryRecord`. The codec then checks what they wrote. This sharpens ADR-0103's chain for native mods.
- **The host** hands `abi` its `Storages` and `PackageReport` (ADR-0026).
- **`fixtures/saves_client.c`**, C99 against `foundry.h` alone, calls every refusal, and its component, storage and converters round-trip through two saves (`engine/tests/abi_saves.zig`).
- **Nine guards** were each broken and seen to fail.
- **Bar (Mac):** `zig build test` 3,550/3,560 (ten skips), and null 3,532/3,542. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, `fdt-check`, and the saves and input clients as C99 and C++17 on three targets.

**M47 Step 3, storage and the package report (2026-12-22):**
- **`scene.storage.Storages`**, a value beside the world:
  - one struct per package, registered with a schema, a Step 2 layout and converters;
  - refusals: `StorageRegisteredTwice`, `StorageTooLarge` past 64 KiB;
  - filled by `restore` (which takes the `Saved` over) or at registration, migrating by Step 1's rules;
  - a record whose package registered nothing is kept and written again.
- **Carried packages:** an absent package's kept storage is written with its package listed as `loaded = false`. `foundry:save_packages` v1 gains `loaded`, because Step 1's writer refuses storage for an unlisted package.
- **`scene.save.compare`** returns a `PackageReport`: missing (with the components skipped under its namespace, from the new `Saved.skipped`), added, changed version, carried and reordered. It is `known = false` for a v1 save or a save with no set.
- **`Engine.packageSet`:** the store's load order, with `native` read from each package's manifest.
- **`data.package_set.Package`:** moved into `data`, since `app` cannot see `scene`.
- **Eight guards** were each broken and seen to fail. The gap and namespace tests were sharpened after their first mutations passed.
- **Bar (Mac):** `zig build test` 3,544/3,554 (ten skips), and null 3,526/3,536. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, and `fdt-check`.

**M47 Step 2, layouts and record components (2026-12-19):**
- **`scene/layout.zig`:** native `FieldLayout`s validated, with seven named refusals: missing, unknown, twice, out of bounds, misaligned, overlap and variable size. There is also C's natural layout, and a codec that makes any type savable under a layout while forwarding the mod's own `ctx`, `construct` and `destruct`. A nested field takes C's natural layout inside its offset.
- **Save-time checks:** a `bool` byte other than 0 or 1, or a non-finite float, refuses the save (`ComponentNotSerializable`).
- **`foundry:component_type`** (in `scene`, since `asset` cannot register components): one record component per record whose ID is its schema's, from `registerFromStore`. `fpack` refuses a string or list field, a foreign schema or an unknown one at the record's line.
- **Seven guards** were each broken and seen to fail.
- **Bar (Mac):** `zig build test` 3,524/3,534 (ten skips), and null 3,506/3,516. These also pass: `zig fmt`, all four `check` variants (Metal included), the four samples' thirty-frame runs, and `fdt-check`.

**M47 Step 1, `.fsav` v2 and migration (2026-12-19):**
- **`data.Migration`** moved from `app.settings` into `data/migration.zig` (`chainFrom`, `walk`). Settings alias it, unchanged.
- **The v2 header** is 88 bytes: v1's sections plus the package set (one `foundry:save_packages` block, empty meaning "not given") and storage entries. v1 is still read. `World.saveWith`/`loadWith` take and return `Extras`/`Saved`.
- **Refusals by name:** `SavePackageListedTwice`, `SavePackageIdMismatch`, `SaveStorageUnlisted`, `SaveStorageListedTwice` and `SaveStorageInvalid` (64 KiB), from both the writer and the reader.
- **Migration:** a component's converter chain is walked in pass one. A gap, no chain, or a converter that doesn't fit is counted in `unmigrated_types`, and a converted type in `migrated_types`. A converter at or after the file's version with no chain from it is a gap, never an additive read.
- **Five guards** were each broken and seen to fail: the chain walk, the gap rule, the duplicate-package check, the storage strings copy and the storage order.
- **Bar (Mac):** `zig build test` 3,517/3,527 (ten skips), and null 3,499/3,509. These also pass: `zig fmt`, `check` native and on the Linux and Windows cross targets, the four samples' thirty-frame runs (sandbox3d's M34 v1 pacer save carries on), and `fdt-check`. `check -Drhi=metal` passes once the Metal Toolchain was reinstalled for Xcode 27.3 (the owner agreed 2026-12-19).

**M47 design (2026-12-18):** saves gain the package set and load order they were written under, each mod's own storage, component migration through converters, native components saved by an `offsetof` layout, and record components a script can use, published as `FoundryApi_v9` (M48 becomes v10). Settings migrations are recorded as answered by M14, and `f64` stays. Nine steps: format and migration, layouts, storage and the report, v9, scripts, sandbox3d's orbiter, the 2D encounter, Windows/Vulkan, close.

**M46 Step 9, the close (2026-12-18):**
- dated notes in `content-schemas.md`, ADR-0020, `game-ui.md` §9.4, `text.md` §14 and `playable3d.md` §5.5;
- ADR-0099 to ADR-0101 implemented; `locale` in `CLAUDE.md` §4.3; §9's row;
- the roadmap's M48, M49, M103, M114, M145, M146 and M147 gain M46's exclusions;
- the PC and the Mac's scratch cleaned;
- `zig fmt`, `check` and `fdt-check` pass.

**M46 Step 8, Windows/Vulkan (2026-12-18):**
- **Built:**
  - the fallback frame's Vulkan pin, `0x6b871ab69f7c3fed`;
  - the system's language list in the engine's `language:` log;
  - the most cut node named in `ui.Screen.Report` and the court's log;
  - `scripts/m46/`.
- **Found:** a 45-character Windows audio device name cut the 240-point output dropdown in every language. The court's dropdown is now 400 points, and `compact`'s sits under its name at full width.
- **PC (Arc A750):**
  - null 3,480/3,499, Vulkan under validation 3,782/3,812, ReleaseSafe 331/336;
  - ten windowed `menus` runs clean: 0 missing, 0 overflowing, replay matched;
  - budgets: `hud.lines` p95 ≤ 0.0109 ms, two-font measure 1.013.
- **Bar (Mac):** null 3,507/3,517 (ten skips) and Metal 3,522/3,543 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants and `fdt-check`;
  - the four samples' headless runs;
  - `court-test` 109/111 and `integration-test` 182/190 on Metal;
  - `editor-workflow` and `editor-smoke`.

**M46 Step 7, the court and `kartuli` (2026-12-18):**
- **Built:**
  - the court's words as `court:strings.en` and `court:strings.pl` (127 messages each), with its text schemas gone;
  - layouts by `#key`, and the HUD's, volumes', sensitivity's and controls' lines as messages;
  - the Language row, preferences v4 with `locale`, and `FOUNDRY_COURT_LOCALE` for one run;
  - `kartuli`, a content-only Georgian mod with DejaVu Sans and its licence entry;
  - `ui.Screen.Report.overflowing`; scripted runs fail on a missing word or argument, or on an overflowing node.
- **Settled:**
  - English plurals on the total and Polish on `lit`;
  - the pseudo-locale is in the menu only in its own run;
  - a preference read from the file is written back (the output was being dropped);
  - `compact`'s dropdowns widened to 220 points for Polish.
- **Runs (Metal, ReleaseSafe, paced):** `menus` in en, pl, ka, qps-ploc and compact+pl:
  - 0 missing and 0 overflowing;
  - `ka` falls back on 106 keys;
  - the replay matched, with a language switch mid-run.
- **Budgets:**
  - the two-font measure is 1.011 of one font (budget 1.05);
  - `hud.lines` p95 is 0.0196 ms in en, but 0.0214–0.0231 ms in pl, against §11.2's 0.02 ms, which the owner raised to 0.03 ms. The warm cost is 0.9 µs; the rest is a cold cache.
- **Bar:** null 3,507/3,517 (ten skips) and Metal 3,522/3,543 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants and `fdt-check`;
  - the four samples' headless runs;
  - `court-test` 109/111 and `integration-test` 182/190 on Metal;
  - `editor-workflow`, `editor-smoke`, and the court's `dist`.
- **The owner played it** in Polish on Metal: one win, three catches, 0 missing, 0 overflowing.

**M46 Step 6, layouts v2 (2026-12-18):**
- **Built:**
  - `foundry:ui_layout` v2: `strings` (a domain's content ID), `#key` text and tooltips, `##` for a literal `#`; v1 kept, its `#` literal;
  - `ui.Layout.unresolved`, added to a screen's `missing`;
  - `locale.Strings.formatFound`;
  - `app.resolveUiLayout` resolves keys into literals in the chosen language, and `UiLayoutHeld` resolves again on a string generation;
  - `author` refuses a key whose base message takes arguments, at the layout's line.
- **Settled:**
  - a missing key draws `⟦#key⟧` (a compiled ID keeps only its hash);
  - a key no base in view has is counted at load, not refused;
  - a message wanting arguments at load counts as unresolved.
- **Bar:** null 3,501/3,511 (ten skips) and Metal 3,516/3,537 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants and `fdt-check`;
  - the four samples' headless runs;
  - `court-test` 104/106 and `integration-test` 182/190 on Metal;
  - `editor-workflow` and `editor-smoke`.

**M46 Step 5, fallback fonts (2026-12-18):**
- **Built:**
  - in `render2d`: `Fonts`, a face's chain of up to four fallbacks; `FaceLayout`, `measureFace` and `faceLineAt` take it; `Face.fallbacks`, `resolveFace`, and glyphs drawn from their own font's pages;
  - in `app`: `UiFace` walks the chain, `Theme.useFallbacks` holds the fonts, and `Engine.localeFonts` names the chosen language's.
- **Settled:**
  - kerning only between two glyphs of one font, never by glyph index alone;
  - each font scaled by its own em; the face's line height and baseline;
  - a fallback that does not resolve is skipped;
  - the theme holds the fonts, and the host hands them over when the string generation moves;
  - the two-font budget is timed in the court in Step 7.
- **Metal frame:** pinned, with its one channel kept for Step 8's Vulkan comparison.
- **Bar:** null 3,493/3,503 (ten skips) and Metal 3,508/3,529 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants and `fdt-check`;
  - the four samples' headless runs;
  - `court-test` 104/106 and `integration-test` 182/190 on Metal;
  - `editor-workflow` and `editor-smoke`.

**M46 Step 4, the live choice (2026-12-18):**
- **Built:**
  - `platform.preferredLocales` (SDL3's `SDL_GetPreferredLocales`; the null backend's scripted) and the `locales_changed` event;
  - in `app`: `Config.locale`, `setLocale`, `chosenLocale`, `strings()`, `stringGeneration` and `formatString`, with `locale.Strings` rebuilt for each content generation.
- **Settled:**
  - a preference nothing installed matches is kept, said once, and skipped;
  - an OS change is followed live;
  - a choice moves `stringGeneration`, never `contentGeneration`.
- **Checked on the Mac:** a Metal sandbox run logged `language: en` from the system's list.
- **Bar:** null 3,487/3,497 (ten skips) and Metal 3,502/3,523 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants and both `check -Drhi=vulkan` cross-targets;
  - `fdt-check` and the four samples' headless runs;
  - `court-test` 104/106 and `integration-test` 181/189 on Metal;
  - `editor-workflow` and `editor-smoke`.

**M46 Step 3, string tables and messages (2026-12-18):**
- **Built, in `locale`:**
  - `foundry:string_table` v1, checked by `author` at its line;
  - `message.zig`, the ICU subset, checked at load and formatted with no allocation;
  - `number.zig`, numbers in a locale's symbols, with operands from their digits;
  - `strings.zig`: `Strings.build`, `Chain.negotiate`, `find`, `format`, the report and `qps-ploc`.
- **Settled:**
  - ICU's `{n, number, integer}` and `{n, number, percent}` are accepted beside the short forms;
  - a message is formatted in its own table's language;
  - `missing` counts lookups and `fallen_back` counts base keys;
  - a domain is passed by its spelling;
  - the percent pattern joins M147.
- **Bar:** null 3,482/3,492 (ten skips) and Metal 3,497/3,518 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants, `fdt-check` and the four samples' headless runs;
  - `court-test` 104/106 and `integration-test` 181/189 on Metal;
  - `editor-workflow` and `editor-smoke`.

**M46 Step 2, the `locale` module (2026-12-17):**
- **Built:**
  - `locale` at L2 on `core` and `data`, granted to `author` and `app`;
  - CLDR's plural rule syntax, parsed into fixed values and evaluated;
  - operands read from a number as written;
  - BCP 47 tag shape;
  - `foundry:locale` v1;
  - `content/core/locales.fdt` with `en` and `pl` from CLDR 49, and `THIRD_PARTY_LICENSES/unicode-cldr.md`.
- **Settled:**
  - A locale's CLDR samples are checked against its rules wherever it is decoded, so `fpack` refuses a wrongly copied rule at its line.
  - `group_min` (CLDR's `minimumGroupingDigits`) is added. Polish is 2, so 1000 stays whole and 10 000 is grouped; §11.2's "1 000" was wrong.
  - Secondary grouping is M147's.
- **Bar:** null 3,460/3,470 (ten skips) and Metal 3,475/3,496 (21 skips). These also pass:
  - `zig fmt`, all four `check` variants, `fdt-check` and the four samples' headless runs;
  - `court-test` 104/106 and `integration-test` 181/189 on Metal;
  - `editor-workflow`, `editor-smoke`, and `dist` for the room and the court.

**M45's pad, 2026-12-08:** the owner's new pad (a Cosmic Byte, XInput) played the court at `m45` on Windows/Vulkan: every ending, the catch's rumble felt, two actions rebound and kept across a relaunch (`bindings.fset` unchanged; "Rebind stayed"). The owner closed the Linux pad check on that play; it was **not** played on Linux with a real pad. The headphone unplug stays held for M48. Details in `input.md`'s last note; the PC's clone and scratch are deleted.

**M46 Step 1, text blocks (2026-12-06):**
- **Accepted:** the owner's "begin adr for next step" accepted `localization.md` §13 as written, and ADR-0099 to ADR-0101; `CLAUDE.md` §4.1 indexes them.
- **Built, in `data` alone:** `text_block.zig` finds a block and strips its layout; the lexer reads one as a `string` token, with two refusal tokens; the parser names each refusal at its line; the formatter moves a block whole and checks it by value; the emitter writes a newline-bearing string ending a line of its own as a block; `splice` keeps a replaced string's form; the grammar colours it.
- **Settled:** a block line's trailing blanks are not part of its value, as in Java, so trimming can never change a string.
- **Bar:** null 3,426/3,436 (ten skips), Metal 3,459/3,480 (21 skips; eleven new tests); `zig fmt`, all four `check` variants, both Vulkan cross-checks, `fdt-check`, the four samples' headless runs, `court-test` 104/106, `integration-test` 180/188 on Metal, `editor-workflow` and `editor-smoke` all pass.

**M45 closed (2026-12-06), Step 11:**
- ADR-0087 to ADR-0090 are implemented; `CLAUDE.md` §4.1 and §9, the roadmap, the design index and `README.md` say so (M0–M45 done, M46 next).
- **Two checks waited for the owner's hardware, owned by M48** (the pad one closed 2026-12-08, above; the unplug still waits): the court played with a real pad on Linux, and a chosen output unplugged mid-music ("The controller and headphones hang till I get them"). `linux.sh person` and `windows.ps1 -Mode person` read both.
- **Cleanup:** the Ubuntu clone and scratch are deleted and the helpers stopped; Windows had nothing left since M41. Evidence stays in the Mac's ignored `.zig-cache/m45-step10-linux/`.

**M45 Step 10, the Linux runs (2026-12-06), on the PC's Ubuntu 26.04.1:**
- **A bug found and fixed:** a stinger's duck never let go on Linux. `Music.stinger` read `self.duck` inside its own initializer, which x86_64 Linux builds in place; four `music_sequencing` tests failed there, the M30 pin among them. The old value is now read first, and the pin did not move.
- **Motion on Wayland:** GNOME never shows a window that has not drawn, so the sweeps move to `engine/tests/motion_sweeps.zig`. `vulkan-window-test` runs them in a window that clears each frame; `native-window-test` skips them under Wayland.
- **`scripts/m45/linux.sh`:** `build`, `desktop` and `motion` for `x11` or `gnome`, and `person`.
- **Results:** null 3,415/3,425; the ReleaseSafe pins 455/455, equal to the Mac's; `gamepad-test` 3/3 and `audio-output-test` 1/1 under both sessions; 18 court runs clean; motion in counts and points under Xorg and GNOME; the owner played the court on GNOME with the keyboard and mouse, rebound an action and saw it kept on relaunch.
- **The headphone unplug and the real pad:** "No don't have it yet let's do it without it's not that necessary", then "K&M Shove gamepad along with headphones". Both wait for the hardware and were given to M48 at the close; pads on Linux stand on `gamepad-test` and virtual-pad runs meanwhile.
- **Bar:** null 3,433/3,443 (ten skips), Metal 3,448/3,469 (21 skips); `zig fmt`, all four `check` variants, both Vulkan cross-checks, `fdt-check`, the four samples' headless runs, `court-test` 104/106, `integration-test` 185/188 and `native-window-test` 3/11 (eight skips, the motion test's among them) all pass on the Mac.

**M46 designed (2026-11-21), proposed:**
- **Strings as content:** `foundry:string_table`, one domain's messages in one locale, and `foundry:locale`, a language's CLDR plural rules, number symbols and fallback fonts, read by a new L2 `locale` module, presentation only, chosen live (ADR-0099).
- **Fonts and format:** fallback fonts per glyph through the face, then the locale's fonts (ADR-0100); `.fdt` text blocks (ADR-0101); `foundry:ui_layout` v2's `#key`.
- **The court:** English and Polish, the pseudo-locale `qps-ploc`, and `kartuli`, a Georgian mod by content alone.
- **Nine steps,** the PC at Step 8.

**M45 Step 11, its records (2026-11-21).**
- **`NoFreeStream`, fixed:** the court's mixer now opens `music.streams` (8). A catch's two fading tracks under a quick restart's two new ones are exactly the default four, and on a background pool a stream is held until its decode ends. A test replays that through the real tracks and asserts no refusal, a peak of four and twice that open; with four, it fails.
- **Documents:** dated notes in `platform-interface.md`, `audio.md`, `playable3d.md`, `public-abi.md` and `editor.md`, and `FoundryStep`'s comment in `foundry.h`.
- **Records:** `CLAUDE.md` §4.3 gains `input` and its grants. The roadmap makes M48 "Public API v9" with M45's writes, makes M49's binding v6 to v9, and adds the event pump to M99 and §15's items to M146. `AGENTS.md` gains M45's runs.
- **Left for the close:** the held items, then the ADRs marked implemented, §9, the roadmap's "done", the index, the README, cleanup and the tag.
- **Bar:** null 3,433/3,443 (ten skips), Metal 3,448/3,469 (21 skips), `abi-test` 146/146. `zig fmt`, all four `check` variants, `fdt-check`, the four samples' headless runs, `court-test` 104/106, `sandbox3d-test` 83/84, `integration-test` 185/188, `editor-workflow` and `editor-smoke` all pass.

**M45 Step 10, the Mac part (2026-11-21): the span split.**
- **The engine's `input` span** now holds `input.pump` (the OS's events) and `input.actions` (the snapshot, the evaluation and the tick view), exactly covering it.
- **The court's timing lines:** `cost input.pump …; no budget` and `cost input.actions …; budget 0.05ms`, replacing the single `cost input` line. `scripts/m45/windows.ps1` matches the second.
- **Held:** all of Step 10's Linux runs. They need the PC's Ubuntu (rebuilt from `scripts/m18/` if wiped), a login from the owner, a pad and the owner to play.
- **Bar:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `app-test` 155/155. `zig fmt`, all four `check` variants, `fdt-check`, the four samples' headless runs, `court-test` 103/105, `sandbox3d-test` 83/84, `integration-test` 185/188, `editor-workflow` and `editor-smoke` all pass.
- **Guards:** two, each broken and failing.

**M44 Step 13 is done (2026-11-20): M44 closed.** Game screens are content (`foundry:ui_layout`, run by `ui.Screen`), with focus by `Nav` intents, layers, motion, multi-line editing, wrapping and distance glyphs (ADR-0096–0098, implemented), proved on macOS/Metal and Windows/Vulkan, the court played by its owner.
- **Documents:** dated notes resolve `ui.md` §3/§5/§6/§14/§15, ADR-0024's revisit, ADR-0041's decision 5, `text.md` §14, `input.md` §15 and `render2d.md`'s text pipelines. `CLAUDE.md` §4.1, §4.3 and §9, the roadmap (M44 done; M46, M48, M104, M122, M139, M144, M145 and M146 gain M44's items), `AGENTS.md`'s runs and the design index are updated.
- **Cleanup:** the PC's `Foundry-m44` clone and `m44` scratch are deleted by exact path; the Mac's scratch is cleared.
- **Bar:** no code changed; Step 12's stands.

**M44 Step 12 is done (2026-11-20): Windows/Vulkan** (ADR-0098).
- **The distance shader's width** now comes from the geometry (16/255 a texel times the texels a pixel spans), not from `fwidth` of the filtered sample, which the A750 rounds. Vulkan had differed from Metal by up to 99/255 on 42 pixels; now within 3/255 everywhere. Metal is re-pinned at `0xc1314e1926f786c4`, and matches coverage more closely (6 far pixels, from 16).
- **Pins:** `testdata/distance_frame.gray` (Metal's field, one channel, every backend within 3/255), the distance frame's Vulkan pin `0xa38eafe654a88735`, and the paragraph's Vulkan pin `0xb32c4abf47fa458c`.
- **PC (`scripts/m44/`):** null 3,405/3,424 and Vulkan 3,707/3,737 under validation; ReleaseSafe `court-test` and `integration-test` 288/293. Windowed and relocated read-only: the court's `menus` plain and with `compact`, and the sandbox's 900 frames, each clean with validation and without. The notes, driven by real input, show the double-click's word, Ctrl+V, Ctrl+A, Ctrl+C and Ctrl+Z.
- **A750 budgets:** options p95 0.16 and 0.12 ms (budget 0.5). Distance glyph p95 0.46 and 0.64 ms, recorded, since its 0.5 ms is the M5's.
- **Bar (Mac):** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183, `render2d-test` 171/171 (165/171 on Metal). `zig fmt`, all four `check` variants, `fdt-check`, both `vulkan-check`s, the three Vulkan `check`s, the four samples' headless runs, `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188, `editor-workflow` and `editor-smoke` all pass.
- **PC left for Step 13:** `%USERPROFILE%\src\Foundry-m44` and `%USERPROFILE%\m44` (read-only ACL on `out\relocated`).

**M44 Step 11 is done (2026-11-20): the sandbox, on Metal** (ADR-0098).
- **The text panel** gains a second kernel in the panel's face (`TextPanel`): a Latin-1 paragraph in three alignments at a width `[` and `]` change, six rows of notes with the clipboard (`app.uiPaste`/`uiCopy`, its first host), and "Foundry" swept 1–4.5x by `animateFrom` in distance glyphs. Either kernel's keyboard holds the bindings back.
- **Checks:** a budgeted run fails (`TextNotFlat`) on any glyph rasterized after 60 frames, unless something was typed or the scale changed. `cost distance glyph` times one 48-px field per title letter on the panel's first frame.
- **`asset/raster.zig`:** the distance generator is capped a pixel past the spread, works out each row's crossings once, bands each row's segments, and searches a window sorted by left edge, every byte unchanged. One field went from median 0.39 ms / p95 0.95 ms to median 0.08 ms / p95 0.18 ms (budget 0.5 ms). Read at exit after 900 paced frames it still spreads to 0.78 ms, from clock-down.
- **Metal:** `dist` stages the sandbox and the court; relocated, the sandbox's 900 frames drop nothing and rasterize nothing after warm-up, and the court's `menus` script passes.
- **Bar:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183, `render2d-test` 171/171 (165/171 on Metal). `zig fmt`, all four `check` variants, `fdt-check`, the four samples' headless runs, `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188, `editor-workflow`, `editor-smoke` and both `dist`s all pass.
- **Guards:** six, each broken and failing.

**M44 Step 10 is done (2026-11-20): the court, on Metal** (ADR-0096, ADR-0097).
- **Screens as content:** five layouts in `samples/court/content/layouts.fdt` (title, pause, ended, options, controls), run by `ui.Screen` and held per generation. Each layout's missing and unused bindings are logged, and a script with any missing fails.
- **The court:** `menus.zig` picks by node name and holds the Yes/No question (Quit, and Restart from the pause). `hud.zig` runs the screens, the modal and the beacons' anchored labels. Intents come from `controls.menuNav` (guarded) or `keysNav` (scripts); `dt` is zero under a script. The output is a dropdown.
- **Scripts and mod:** the `menus` script goes through every screen and both questions by presses; `compact` overrides the options layout alone. `menu_driver.zig` drives the real layouts in tests.
- **Engine:** `foundry:ui_layout` v1 gains `tone`; navigation's `across` is the gap between spans; `Font` derives an ASCII glyph table and per-glyph kerning ranges at `read`, and `measureFace` skips coverage boxes.
- **Budget revised by the owner:** the options screen is 11 µs p95 hot but 0.10 to 0.15 ms paced, so §13.2 is now 0.25 ms on the M5 and 0.5 ms on the A750 (from 60 and 120 µs).
- **Metal (ReleaseSafe, relocated):** `menus` passes plain and with `compact`, replay matched, 0 missing or unused, nothing dropped. The owner played it: all good.
- **Bar:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183, `render2d-test` 171/171 (165/171 on Metal). `zig fmt`, all four `check` variants, `fdt-check`, the four samples' headless runs, `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188, `editor-workflow` and `editor-smoke` all pass.
- **Guards:** eleven, each broken and failing. Three first passed and led to new tests; two first came out as compile errors and were redone.

**M44 Step 9 is done (2026-11-20): distance glyphs and anchored widgets, on Metal** (ADR-0098).
- **`asset/raster.zig`:** `distanceField` and `placeDistance`, 48 px with a spread of 8, signed by non-zero winding at each texel centre. The contour walk is now shared with coverage, and coverage's pin did not move.
  - **The threshold proof:** for Go Regular and Roboto Slab, every disagreement with coverage is within a texel of the edge. "A", "V", "g" and each corpus are pinned.
- **`render2d`:**
  - **Pages:** each page holds one kind (`glyphs.Kind`), and `lookupDistance` keys at the base size alone.
  - **The pipeline:** `glyph_sdf`, as `glyph_sdf.metal` and `glyph_sdf.frag.glsl` with the profile `glyph_sdf_fragment`.
  - **The switch:** `Config.distance_above` (72 px) and `TextOptions.distance`.
  - **The pin:** a magnified "AV" frame, pinned on Metal at `0x4e295b6a2c104668`.
- **`ui`:** `beginAnchored` and `endAnchored` place labels over a projected point, scaled, marked `distance`, in the base layer, inert. `TextCommand.distance` carries the mark, and `app`'s walker passes it on. `zig build render2d-test` is new.
- **Bar:** null 3,426/3,436 (ten skips), Metal 3,441/3,462 (21 skips). `zig fmt`, all four `check` variants, `fdt-check`, both `vulkan-check`s and the three Vulkan `check`s, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 185/188, `editor-workflow` and `editor-smoke` all pass.
- **Guards:** twenty, each broken and failing. One first came out as a compile error and was redone. Three first passed and led to stronger tests: a coverage lookup at the base size, and a popup the anchored test actually opens.

**M44 Step 8 is done (2026-11-20): the box layout and the screen runner** (ADR-0096).
- **`Id.ofContent`** seeds a content screen from its layout's ID. `ui.Layout.seed` carries it, filled in by `app`. Widget ids are `seed.child(node_name)`, and under a repeat `childIndex(i)`.
- **`ui/box.zig`:** `box.place`, a pure function from nodes, leaf sizes and a viewport to rectangles. Each axis takes two passes, measuring bottom up and placing top down, widths before heights, so a paragraph measures at its placed width. It covers fit, fill by weight, align and stretch, justify, grids, overlays and anchors, scrolls, repeats and hidden nodes.
- **`ui/screen.zig`:** `ui.Screen`.
  - **Bindings:** words bind by binding name, and values, counts, visibility and enablement by node name, per item under a repeat.
  - **`run`** calls each widget's `In` form in its rectangle.
  - **Results** come back by name: `clicked`, `changed` and `item`.
  - **`report`** counts missing and unused bindings.
  - **Focus:** the layout's focus is given when the screen opens, and a reload keeps it by name.
- **Widget pieces:** `checkboxIn`, `checkboxSize`, `textAreaHeight` and `controls.radioSize`. `zig build ui-test` is new.
- **Bar:** null 3,417/3,427 (ten skips), Metal 3,432/3,453 (21 skips), `ui-test` 179/179. `zig fmt`, all four `check` variants, `fdt-check`, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 184/187, `editor-workflow` and `editor-smoke` all pass.
- **Guards:** nineteen, each broken and failing. Two first came out as compile errors and were redone, and two first passed and led to stronger tests: the reorder test now checks the focus is on the widget's new rectangle, and a click test now releases a drag.

**M44 Step 7 is done (2026-11-20): `foundry:ui_layout`** (ADR-0096).
- **`asset/ui_layout.zig`:** the record, v1, a flat list of named nodes each naming an earlier parent. `check` refuses every §9.2 case and more, each named with its node and field (`Fault`, `describeAt`), allocating nothing. Registered in `author` and `app`'s content load.
- **`fpack`** refuses a malformed layout at its line through `checkMeanings`.
- **`ui/tree.zig`:** `ui.Layout`, the kernel's plain value, with parent, child and sibling links (`tree.link`).
- **`app.resolveUiLayout(gpa, store, id, diags)`:** a refused or missing layout is one warning and null; `app.UiLayoutHeld` resolves it again on each new content generation.
- **Design calls:** sizes are points, and `fill "width|height|both"` with `weight` shares what is left (`data` has no number-or-word field); each kind takes only its own fields; `@@` escapes a literal `@`; the resolver takes the store, since a layout names no texture.
- **The court:** `court:layouts.options` in `samples/court/content/layouts.fdt`, checked node by node from a real registry in `samples/court/layout_tests.zig`.
- **Bar:** null 3,402/3,412 (ten skips), Metal 3,417/3,438 (21 skips). `zig fmt`, all four `check` variants, `fdt-check`, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 184/187, `editor-workflow` and `editor-smoke` all pass.
- **Guards:** twenty, each broken and failing. One first came out as a compile error and was redone; one first passed, which showed the court's test missed the volume sliders, and it now checks them.

**M44 Step 6 is done (2026-11-20): multi-line editing.**
- **`ui/edit.zig`, one editor core for both editors:**
  - selection (`State.anchor`), by Shift, a drag, a double-clicked word, or select-all;
  - moves by codepoint, word, drawn line (keeping the column), page and the ends;
  - copy and cut into `Context.copied()`, and a cleaned `Input.paste`;
  - undo and redo in a 64-entry history, merged while typing, forgotten when the focus leaves and checked before it applies;
  - repair of invalid UTF-8;
  - a 64 KiB refusal.
- **`ui.Shortcuts`:** Cmd and Alt on macOS, Ctrl elsewhere.
- **`textArea` and `textAreaIn`:** wrapped lines from `FontMetrics.lineAt`, each drawn as its own run; scrolling with the caret kept in view; only the visible lines drawn.
- **`textFieldIn`:** `textField`'s signature is unchanged.
- **Line breaks:** `render2d.lineAt` and `faceLineAt`, and `Measurer.line`, filled by `app` for a face. The lines are proved equal to the renderer's for the grid and the court's face.
- **The clipboard:** `Platform.getClipboard` and `setClipboard` on SDL and null, and `app.uiPaste` and `uiCopy`.
- **Bar:** null 3,388/3,398 (ten skips), Metal 3,403/3,424 (21 skips). All four `check` variants, `fdt-check`, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 184/187, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux all pass.
- **Guards:** fourteen, each broken and failing. One first came out as a compile error and was redone.

**M44 Step 5 is done (2026-11-20): the widget set** (`ui/controls.zig`).
- **New:**
  - `dropdown` with a popup list whose focus starts on the choice (`Context.focusWhenOpened`);
  - `radioGroup` and `stepper`, each one focus stop that takes its axis or `left` and `right`, with the stepper wrapping;
  - `progress`, never focusable;
  - `imageButton`, its image fitted and never stretched;
  - `sliderStepped`, `sliderIn` and `sliderIntIn` with an explicit step and snapping drag, and the skinned `slider_track` and `slider_thumb`.
- **Every widget** has an `In` form, is drawn from its §6 parts or flat, and has no glyph literals.
- **Bar:** null 3,370/3,380 (ten skips), Metal 3,385/3,406 (21 skips). All four `check` variants, `fdt-check`, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 183/186, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux all pass.
- **Guards:** ten, each broken and failing. Two first came out as compile errors and were redone.

**M44 Step 4 is done (2026-11-20): transitions and `foundry:ui_theme` version 3** (ADR-0097).
- **New:**
  - `ui.motion`, a store of values eased toward a target by `Input.dt`, with `ui.Ease`, `ui.animate`, `Context.animateFrom`, `appear` and `disappear`, and `blendFill`;
  - control fills that blend toward hot and pressed;
  - popups, modals with their scrim, and tooltips that fade and rise in, close at once, and fade in again when shown again;
  - `ui.beginEnter` and `endEnter` (`none`, `fade`, `slide_up`), for Step 8's runner;
  - nested fades: a disabled scope multiplies the fade instead of replacing it.
- **Theme v3:** `transitions`, `tooltip`, and `focus` and `scrim` as top-level optional fields. Top-level because `colors` cannot grow additively. v2 is frozen as `ui_theme_v2`. Out-of-range values are refused by name. The §7 part names are in `ui.SkinPart`.
- **`dt` zero:** every frame equals the frame without transitions, command for command. Hosts pass no `dt` yet, so nothing on screen moves until Step 10.
- **Changed pin:** the court's font test now pins the theme's schema version at 3.
- **Bar:** null 3,359/3,369 (ten skips), Metal 3,374/3,395 (21 skips). All four `check` variants, `fdt-check`, the four samples' 30-frame headless runs, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 183/186, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux all pass.
- **Guards:** nine, each broken and failing.

**M44 Step 3 is done (2026-11-19): focus and navigation** (ADR-0097).
- **New:**
  - `ui.Nav` in `Input`;
  - `Context.focusable` and `takeNav`, and `navigate` at `end`: tab order, geometric directions in a 45° cone, popup scopes giving the focus back, and `back` closing the innermost popup before `backRequested`;
  - editing as distinct from focus;
  - the ring (skin `focus` part, style `focus` colour), shown by navigation and hidden by the pointer;
  - `focus_follows_pointer`;
  - tooltips on focus;
  - `app.uiNav` with `UiNavActions`;
  - the focusable widgets: buttons, checkboxes, sliders, headers, fields, tabs and selectables.
- **Sharpened:**
  - a press edits a field at once, navigation only arrives, and `accept` begins the edit;
  - `wantsKeyboard` follows editing;
  - sliders step a twentieth of the range, and the integer slider steps one.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,346/3,356, Metal 3,361/3,382, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux.

**M44 Step 2 is done (2026-11-19): layers, popups, modals, tooltips and double-click** (ADR-0097).
- **New:**
  - `platform.MouseState.clicks`, SDL's count of the frame's last primary press;
  - `ui.Layer` and the draw list's scopes, joined in `finish`, with the walker unchanged;
  - ranks and `block_rank`, so hot is resolved top layer first;
  - `beginPopup`, `beginModal` and `tooltip` (`ui/popup.zig`);
  - `Interaction.double_clicked`;
  - `Input.dt`;
  - the style's tooltip settings and scrim, and the skin's `popup` and `tooltip` parts.
- **Sharpened:**
  - a popup's size is the caller's;
  - the press that closes a popup is not eaten, and the anchor never closes its popup;
  - a press in a nested popup keeps its parent;
  - `tooltip` attaches to the last widget described;
  - an open popup is touched so the sweep never closes it.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,334/3,344, Metal 3,349/3,370, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux.

**M44 Step 1 is done (2026-11-19): wrapping and alignment** (ADR-0098). The design and ADR-0096–0098 were accepted when the owner asked for Step 1, and they are in CLAUDE.md §4.1.
- **New:**
  - `render2d.TextOptions.wrap_width` and `alignment`, planned by one `scanLine` that both walks share through a `Probe` of their own arithmetic;
  - `ui.Wrap`, `FontMetrics.measureIn` and the face measurer taking the wrap;
  - `TextCommand.wrap`, `DrawList.addTextIn`, and the walker passing it through;
  - `ui.paragraph` and `paragraphIn`.
- **Sharpened:**
  - a walk that neither wraps nor aligns keeps its single pass, so every old frame and pin is unchanged;
  - spaces break only after an inked glyph;
  - offsets round down to whole font pixels;
  - aligned text measures its box.
- **Proved:**
  - the bitmap drift corpus plus nine paragraphs, at three widths and three alignments, kernel equal to renderer, every glyph inside the box;
  - the same in a face at window scales 1 and 2;
  - on Metal, a wrapped, centred "AA A AAA" reads back inside its 40 × 60 box, pinned at `0xe73d783b2f1e473b`.
- **Guards:** four broken, each failing.
- **Bar:** null 3,322/3,332, Metal 3,337/3,358, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185, `editor-workflow`, `editor-smoke`, and `vulkan-check` for Windows and Linux.

**M44's design (2026-11-19, accepted with Step 1): Game UI.** Thirteen steps: wrapping and alignment in the one text walk; layers, popups, modals, tooltips and double-click; focus and navigation from a `Nav` intent the host fills from actions; transitions stepped by a given `dt` and `foundry:ui_theme` v3; the fuller widget set; multi-line editing with selection, clipboard and undo; `foundry:ui_layout`; the box layout and `ui.Screen`; signed-distance glyphs and anchored widgets on Metal; the court's screens as layouts (with `compact`) and the owner's play; the sandbox; Windows/Vulkan; the close. ADR-0096 (layouts are content the kernel runs, ids derived from the layout's ID and node name), ADR-0097 (focus, layers and motion are kernel state, fed by intents and a given time), ADR-0098 (wrapping in the one walk, distance glyphs in the same array). No Linux run; the PC is needed at Step 12. Nothing in the table; M48 publishes it.

**M43 is closed (2026-11-19): Text I.** Fonts are content: a `.ttf` compiles to `foundry:font` (`.ffnt`), Foundry parses and rasterizes it in its own Zig, `render2d` draws faces from glyph pages in one texture array, and `foundry:ui_theme` v2 names a face the kernel measures. The court's screens are drawn in Go Regular, `serif` swaps them to Roboto Slab with no code, and the sandbox shows a text panel. Proved on Metal and Windows/Vulkan; the owner played the court. Step 8 resolved `render2d.md` §10, `ui.md` §7, ADR-0024, ADR-0041, ADR-0084 and `environment.md` by dated notes, put ADR-0094/0095 in CLAUDE.md §4.1, §4.3 and §9, §14's owners in the roadmap (M44, M46, M48, M122, M145), M43's runs in `AGENTS.md`, and cleaned the PC and the Mac's scratch. No code changed, so the bar is Step 7's.

**M43 Step 7 is done (2026-11-19): text on Windows/Vulkan.**
- **New:** `scripts/m43/` (setup, `windows.ps1` build and desktop modes, launch), in M42's shape; the glyph frame test compares every backend with Metal's frame (`render2d/testdata/glyph_frame.gray`) within 3/255 a channel, and pins Vulkan's frame, `0xcb5c44c3f6fc4bf9`, beside Metal's.
- **Sharpened:** the page readbacks are exact on Vulkan too, so only a drawn frame takes the tolerance; the `glyph_fragment` profile ran for the first time; the PC draws at a pixel scale of 1 (14 px), the M5 at 2.
- **Proved on the Arc A750:** null 3,285/3,304 (19 skips); Vulkan under validation 3,587/3,617 (30 skips), and 3,347/3,377 with the pin; `court-test` and `integration-test` at ReleaseSafe 280/285; the install's content identical to the Mac's but for `orbiter`'s native library. Windowed from a relocated read-only install, each also under validation: the court's win, caught and fell, and its win with `serif`, no frame skipped, no glyph dropped, every replay matched, frame work 0.56/0.66 ms on the win; the sandbox 900 frames, 783,270 glyphs, none dropped. The validation logs are clean.
- **Guard broken, failing:** the Metal reference off by 4 in one byte.
- **Bar (Mac):** null 3,294/3,304 (ten skips), Metal 3,327/3,348 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 176/184, `editor-workflow`, `editor-smoke`, `vulkan-check` for Windows and Linux.

**M43 Step 6 is done (2026-11-18; the owner played the court 2026-11-19 and won, its text in the court's font, nothing dropped): the samples, on Metal.**
- **New:** the court's `fonts/body.ttf` (Go Regular) and `court:ui.theme` v2 at 14 points, resolved at the window's scale and again when it changes; `serif`, a content-only mod overriding `court:fonts.body` with Roboto Slab; the sandbox's text panel in `sandbox:fonts.slab` (five sizes, kerned pairs, Latin-1, `.notdef`); both samples report their text at exit and fail a dropped glyph; `THIRD_PARTY_LICENSES/roboto-slab.md`, and Go fonts now distributed.
- **Sharpened:** the kerned font is Roboto Slab 2.002, Apache-2.0, so §13 row 12 stands with no OFL; `UiFace.at` rasterizes each text scale at its own pixel size; an overriding font record names the compiled `.ffnt`; the court's text is proved by its headless run, since `court-test` has no `rhi`.
- **Proved:** headless and windowed on the M5 (relocated ReleaseSafe), the court in its face at 28 px with `serif` and without, replays exact, none dropped; the sandbox's panel, none dropped.
- **Guards:** five broken, each failing; the "theme names a face but none drew" check was added after one survived.
- **Bar:** null 3,294/3,304, Metal 3,327/3,348, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 176/184, `editor-workflow`, `editor-smoke`, and `dist` for the court and the sandbox.

**M43 Step 5 is done (2026-11-18): measuring and themes** (ADR-0095).
- **New:** `ui.Measurer` on `FontMetrics`, with `lineHeight`; `app.UiFont` a union of `.bitmap` and `.face` (`app.UiFace`, whose measurer walks `measureFace`); the walker draws a face with `drawFaceText`; `foundry:ui_theme` v2's `face { font size }` in points; `app.resolveUiThemeAt` with the window's scale; the engine registers the font loader.
- **Sharpened:** a theme keeps its `UiFace` in its arena, so the measurer's pointer survives the theme moving; exactly one of `font` and `face` is checked at resolution, and so is a pixel size of 4 to 256.
- **Proved:** through a real registry, the shared corpus measures exactly as the walker draws at window scales 1 and 2, every glyph inside the box; seven malformed faces refused by name; v1 themes unchanged.
- **Guards:** six broken, each failing; the points-per-pixel test was strengthened after it first survived.
- **Bar:** null 3,293/3,303, Metal 3,326/3,347, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 176/184, `editor-workflow` and `editor-smoke`.

**M43 Step 4 is done (2026-11-18): faces, layout and the glyph pipeline** (ADR-0095).
- **New:** `render2d.Face`, `text.FaceLayout` and `measureFace`, sharing one walk; `Renderer.drawFaceText(assets, face, …)` and `resolveFont`, which checks the font loader made the payload; the `glyph` pipeline (`glyph.metal`, `glyph.frag.glsl`, SPIR-V profile `glyph_fragment`); `batch.Pipeline` in the batch key; the profiler panel's glyph line.
- **Correction to §7:** the page travels as the whole-number part of `u`, not as a fifth vertex attribute, so sprites keep their 20-byte vertex and share one buffer layout with glyphs.
- **Proved:** on Metal, a kerned "AA\nC" reads back its pinned frame, every lit pixel inside its measured 24 × 40 box; a real registry resolves, draws and refuses (`asset_pipeline.zig`).
- **Guards:** six broken, each failing; the batch-key test was strengthened after it first survived.
- **Bar:** null 3,288/3,298, Metal 3,321/3,342, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 173/181, `editor-workflow` and `editor-smoke`.

**M43 Step 3 is done (2026-11-18): glyph pages** (ADR-0095).
- **New:** `render2d/glyphs.zig`, the device-free cache (shelves, shadows, recency, drops); `Renderer.glyph`, with uploads of changed cells in `prepare`; the array made on first need; `Config.glyph_pages`; four new `Stats`.
- **`asset.Registry.revisionOf`:** new, so a reloaded font is told apart without comparing pointers (I1).
- **Proved:** every reuse and drop rule, headlessly; on Metal, page 0 reads back equal to its shadow in every uploaded cell.
- **Guards:** six broken, each failing. Two survived at first (recency with only two pages, and a copy origin at x = 0), and their tests were strengthened.
- **Bar:** null 3,281/3,291, Metal 3,314/3,335, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 172/180, `editor-workflow` and `editor-smoke`.

**M43 Step 2 is done (2026-11-18): the rasterizer** (ADR-0094).
- **New:** `asset/raster.zig`, exact-area coverage with non-zero winding, curves flattened to 1/64 px (§5 said 1/8, which lost 1.1% of a circle).
- **Against stb_truetype 1.26:** a committed corpus of 3,024 renders, from `scripts/m43/raster_reference.c`. Every placement equals stb's. With stb's integer midpoints, every texel is within 3/255 (mean 0.038). Foundry's exact midpoints differ by at most 16/255 in 0.1% of texels (mean 0.052), the half-unit stb rounds away. Both bounds are tested, and the exact output is pinned.
- **Guards:** six broken, each failing; one survivor led to the circle's symmetry check.
- **Bar:** null 3,274/3,284, Metal 3,307/3,328 (rerun on the clean tree), every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 172/180, `editor-workflow` and `editor-smoke`.

**M43 Step 1 is done (2026-11-18): `foundry:font` and `.ffnt`** (ADR-0094).
- **Accepted:** the owner's "Begin" accepted `text.md` §13 as written; ADR-0094/0095 are accepted and in CLAUDE.md §4.1. The samples keep to the Go fonts; the OFL is not admitted.
- **New:** `asset/sfnt.zig` reads TrueType, flattening composites and baking `kern` and `GPOS` pair kerning; `asset/font.zig` is `.ffnt` v1 with its loader; `asset/sfnt_fixture.zig` writes test fonts; `author` compiles `.ttf` beside `.cube` and carries it in build snapshots.
- **Checked against stb_truetype 1.26** in scratch (`scripts/m43/`): Go Regular and Go Mono match glyph for glyph. Go Regular is test data, recorded in `THIRD_PARTY_LICENSES/go-fonts.md` as build-time only.
- **For Step 6:** the Go fonts have no kerning, so a kerned, permissively licensed font is still to be chosen for `sandbox`'s pairs and `serif`.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,269/3,279 (ten skips), Metal 3,302/3,323 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 172/180, `editor-workflow` and `editor-smoke`.

**M43's design (2026-11-18).** Scalable fonts as content: a `.ttf` compiles to `foundry:font` in Foundry's own `.ffnt`, parsed and rasterized by Foundry's own Zig in `asset` and compared to stb_truetype in scratch (ADR-0094: TrueType outlines only, no hinting, kerning baked into pairs). `render2d` rasterizes glyphs on first draw into pages of one `r8_unorm` `d2_array`, reused by recency, drawn by a `glyph` pipeline; `ui` measures through a `Measurer`, and `foundry:ui_theme` v2 names a face (ADR-0095). Eight steps; Windows/Vulkan at Step 7. Row 12 asks the owner: the samples use BSD-licensed Go fonts, since ADR-0016's list does not name the OFL.

**M42 Step 9 is done (2026-11-18): M42 closed.**
- **Dated notes** resolve the discrepancies in `light.md`, ADR-0056, `environment.md` and `render3d.md`.
- **CLAUDE.md:** §4.1 marks ADR-0092 and ADR-0093 implemented, §4.3 names M42's additions, and §9 adds M42.
- **`AGENTS.md`** gains M42's runs, and §14's owners are written into the roadmap.
- **Clean-up:** the PC's M42 clone and scratch are removed. No code changed, so the bar is Step 8's.

**M42 Step 8 is done (2026-11-18): Windows/Vulkan,** on the Arc PC, by `scripts/m42/windows.ps1`.
- **Found and fixed:** the bloom up chain read wrong on Vulkan when it followed the down chain in one command buffer. It had loaded and blended into levels sampled earlier in that buffer. Up levels are now their own textures, each written once with no blend or load; the sum is the same.
- **Native suites:** Vulkan with validation 3,548/3,578, every tone readback within ±3/255. The ReleaseSafe pins passed 961/966.
- **The install:** 229 of 230 content files equal the Mac's; the odd one is the native `.dll`.
- **Desktop:** all 21 runs clean: tours on and off and under validation, room, orbit and yard on and off at pacing p95 16.67 ms with nothing skipped, and the court's endings. The exposure measured within 0.1 EV of the Mac's.
- **Mac bar after the fix:** null 3,255/3,265, Metal 3,288/3,309, every check, the samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 172/180, the five Vulkan checks, `dist -Dapp=court`.

**M42 Step 7 is done (2026-11-18): the court.**
- **The night's tone:** the config names `court:tones.night`, Neutral and automatic within a stop of EV100 4, with bloom for the beacons. `noon` names its own.
- **The exposure:** a `render3d.Exposure` stepped by simulation time.
- **The plays:** each fails if a config's named tone drew no frame.
- **Headless:** win, caught, fell and soundtrack passed with exact replay.
- **The owner played it** from a relocated ReleaseSafe install: caught, then won, over 3,569 frames. EV100 3.89 to 4.86, frame work p95 2.83 ms, nothing skipped. "All good".
- **Guards:** two broken, each failing.
- **Bar:** null 3,255/3,265 (ten skips), Metal 3,288/3,309 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 172/180, Vulkan `check` for Windows, and `dist -Dapp=court`.

**M42 Step 6 is done (2026-11-17): sandbox3d on Metal.**
- **The tones:** the yard and the room each have one, Neutral with automatic exposure and bloom, chosen with the environment by the camera.
- **The exposure:** one `render3d.Exposure`, stepped by simulation time, keeping its EV across a cut.
- **Switches and checks:** `--tone=off` draws M41's frame. The tour checks the tones its frames drew.
- **The `dusk` mod:** it overrides the day's tone with AgX, a warm grade and a 17³ `.cube` written by `scripts/m42/make_dusk_lut.py`.
- **Fixed from Step 1:** `author`'s build snapshot, which `fpack` uses, never copied `.cube` inputs.
- **Windowed on the M5,** from a relocated, read-only ReleaseSafe install: pacing p95 17.06–17.41 ms, nothing skipped. Frame work is at most 5.14 ms, 0.6–0.9 ms above `--tone=off`. The cut into the yard reached 90% in 2.17 s, against `ln 10` = 2.30 s at `speed_down` 1.
- **Guards:** five broken, each failing.
- **Bar:** null 3,254/3,264 (ten skips), Metal 3,287/3,308 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 97/99, `integration-test` 172/180, the two Vulkan `check`s, `dist -Dapp=court`, and the headless tour on and off (player `b85b52c97d259db4`, walker `655e865f98779129`, as M41).

**M42 Step 5 is done (2026-11-17): the measurement and the overlay** (ADR-0092).
- **The copy:** a tone with automatic exposure has its chain's first level no wider than 128 texels copied into its frame slot's readback buffer. The chain is drawn down as far as that level even with bloom off.
- **`measurement()`:** `prepare` meters the copy when the slot returns, so a frame's measurement arrives two frames later.
- **`Stats` and the overlay:** they name the tone, its curve, the EV100, the bloom levels, and the latest measured luminance with its age.
- **`tone.measure`:** each bin now answers its texels' own mean EV, not its centre. The centre was 19% coarse, and the exit asks for 1%.
- **Readbacks:** a uniform sky at three luminances, under three exposures, is measured within 1% on Metal at 1× and 4×.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,251/3,261 (ten skips), Metal 3,284/3,305 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test` 172/180, and the five Vulkan checks.

**M42 Step 4 is done (2026-11-17): bloom.**
- **`render3d/tone.zig`:** `bloomChain`, the CPU reference. It does Jimenez's 13-tap down and 3×3 tent up, at most six half-size levels, none below 8 texels a side.
- **`Renderer`:** `BloomChain` is made on the first frame whose tone blooms and dropped when the HDR target is remade. The down and up passes are in `bloom.metal` and two GLSL stages, each with a SPIR-V profile. The tone pass gains a third group and a `bloom` lane, and `ToneConstants` is now 128 bytes.
- **`ToneDesc.bloom`:** refused outside its ranges. `Content` passes the record's bloom through.
- **Karis's average weights each read within a group**, not the groups, which bounded nothing. A firefly's glow now peaks near 0.1 whatever its value. Energy is kept within 1% without the average (every level after the first). The mix divides by the level count, so a uniform frame blooms to itself.
- **Readbacks:** the chain matches `tone.bloomChain` on Metal. A uniform frame with bloom reads as the plain tone at 1× and 4×, and strength 0 draws the pinned no-tone hashes.
- **Guards:** nine broken, each failing.
- **Bar:** null 3,247/3,257 (ten skips), Metal 3,280/3,301 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test` 172/180, the five Vulkan checks, and `dist -Dapp=court`.

**M42 Step 3 is done (2026-11-17): tones in the tone pass** (ADR-0093).
- **`Renderer`:** gains `ToneHandle`, `ToneDesc`, `createTone`, `writeTone` and `destroyTone`, plus `FrameView.tone`.
- **The tone pass:** gains a table group (a `d2` strip, with a one-texel fallback) and 112 bytes of `ToneConstants`. `tone.metal` and `tone.frag.glsl` gain AgX, the grade and the table.
- **`Content`:** `acquireTone` resolves the tone, its grade and the grade's table by ID, refusing a missing or wrong-kind reference by name. It re-reads tones on reload behind the same handle.
- **No tone is M41's frame, bit for bit:** the readback scene hashed from tag `m41`'s shader on Metal holds at 1× and 4×, with no tone and with an empty one.
- **Readbacks:** four tones by six colours, at 1× and 4×, match `tone.tonePixel` within ±2/255.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,238/3,248 (ten skips), Metal 3,271/3,292 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test` 172/180, the five Vulkan checks, and `dist -Dapp=court`.

**M42 Step 2 is done (2026-11-17): the CPU references and `Exposure`** (ADR-0092, ADR-0093).
- **`render3d/tone.zig`:**
  - AgX: AgX's published matrices, cited, not derived as §4 had said; an absolute log range, with mid grey at 10/16.5; and a closed-form hyperbolic sigmoid fitted within 0.0042 of AgX's published curve;
  - the grade folded into a white-balance matrix: CAT02 from D65, with 6500 K exactly the identity;
  - contrast, saturation and slope/offset/power;
  - the LUT by trilinear and by the GPU's strip read, which agree to 2e-6;
  - the whole pass's order;
  - the measurement: a 64-bin log histogram, metered between percentiles.
- **`render3d/exposure.zig`:** `Exposure`, which steps toward a clamped, compensated target, faster when brightening. A 600-step walk folds to `0x7de02878d7dc7f92`.
- **Guards:** eight broken, each failing.
- **Bar:** null 3,230/3,240 (ten skips), Metal 3,263/3,284 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99.

**M42 Step 1 is done (2026-11-17): the records and the LUT** (ADR-0093). `asset/tone.zig` adds `foundry:tone` (curve, optional exposure, optional bloom, optional grade) and `foundry:color_grade` (white balance, contrast, saturation, slope/offset/power, optional LUT), each refusal named. `asset/color_lut.zig` parses `.cube` and reads and writes `.flut` (rgba16 float, red fastest), with a split loader; `author` compiles `.cube` into `.flut` as it does `.grid`, and refuses a bad tone or grade at its line. Tone-to-grade and grade-to-LUT references are checked at load in Step 3. Fixed beside it: a malformed `.grid`'s diagnostic overflowed when rendered. Seven guards broken, each failing. Bar: null 3,216/3,226 (ten skips), Metal 3,249/3,270 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `dist` for the court and the room.

**Previous handoff: M41 is complete (2026-11-17, tag `m41`), and pairs have ended** (ADR-0091, superseding ADR-0082, by the owner's instruction). One milestone is worked at a time again. **Next is M42's design** (Tone and exposure), then M43 and M44. M45 Input is parked with Steps 1–9 done and merged, and resumes at its Step 10 (Linux) after M44's close, before M46's design. `input.md`'s 2026-11-17 note records what M45 still owes:
- the span split behind §13's budget, which I decided at the owner's request: 0.05 ms for Foundry's input work, the OS pump measured but not budgeted;
- the headphone unplug, held until the owner has headphones;
- the `NoFreeStream` refusal;
- CLAUDE.md §4.3's `input` lines.

`main`, tag `m40` and tag `m41` are pushed. The PC holds no Foundry clone, evidence or task.

**M41 Step 10 is done (2026-11-17): M41 closed, alone.** A dated note in each originating document resolves its contract discrepancy: `light.md`, `3d.md`, `rhi.md`, `render3d.md`, `runtime-geometry.md`, both shadow designs, `playable3d.md` and `debug-overlay.md`. CLAUDE.md §4.1 marks ADR-0083 to ADR-0086 implemented, §4.3 names M41's additions to `rhi`, `asset`, `author` and `render3d`, and §9 adds M41. `AGENTS.md` gains M41's runs. §15's owners are written into the rows of M42, M43, M48, M75, M81, M85, M87, M89 and M116. The PC and the Mac scratch are clean. No code changed, so the bar is Step 9's.

**M45 Step 9 is done (2026-11-17): Windows** (by an Opus agent, after M41 freed the PC). `scripts/m45/` ran from a clone and bundle of its branch, `-j2`, below-normal, with the owner's lifted cutoff:
- **Pins and install:** the ReleaseSafe pins passed 441/441, so the court's four digests and the input digest equal the Mac's. The install's 228 content files equal the Mac's.
- **Desktop tests:** `gamepad-test` passed 3/3. `audio-output-test` passed 1/1, moving across three real outputs.
- **Scripted court runs:** all nine passed, with replays matching, the rumble at 0.6/0.9 on a virtual PlayStation pad, and `southpaw` loaded.
- **The owner at the PC:**
  - Three motion sweeps read counts in raw and points in system. The sweeps' pace was uneven, so they give no DPI figure.
  - The court played: an ending, one action rebound and saved, and the three outputs chosen in turn. The rebinding was kept across a relaunch.
  - The pad play rests on the owner's word, since the court logs only virtual pads.
- **Correction:** §3's motion needed an instrument, an opt-in motion test in `native-window-test` (`FOUNDRY_MOTION_MINUTES`).
- **Not rerun:** the null and Vulkan suites, since M41's on `74f8fcd` stand.

**M41 Step 9 is done (2026-11-17): Windows/Vulkan** (ADR-0083, ADR-0084). On the owner's PC, from a fresh clone and a bundle at `74f8fcd`, `-j2`, below-normal: null 3,197/3,216 (19 skips); Vulkan with validation and synchronization 3,499/3,529 (30 skips), Step 1's cube and array readbacks among them; ReleaseSafe pins on x86_64 954/959 (five skips), `integration-test`'s environment bytes and harmonics added to M40's list. The relocated, read-only install's 228 content files equal the Mac's byte for byte (only `orbiter.dll` against `liborbiter.dylib` differs). Its 21 windowed runs, from a scheduled task, all passed, the validated ones clean: five tours holding every pin, with both skies on and none off; the room, the orbit and the yard for 900 frames each, on and off; and the court's three endings under the night. The yard's frame work p95 was 1.21 ms with its environment, 1.12 off, at 16.67 ms pacing, nothing skipped. The room's was 1.82 and the orbit's 1.97. No engine code changed; the step adds `scripts/m41/`.

**M41 Step 8 is done, the owner's play owed (2026-11-16): the court under its night** (ADR-0083, ADR-0085). `court:config.main` places `court:lights.moon` and names `court:environments.night` through a new optional `environment`. Each beacon names `court:lights.beacon` and a `light_height`, and a light that isn't a point is refused. M40's values are kept, so no digest moves. The ambient falls to a fill of (1, 1.5, 1): with the night's own light, the court is within a tenth of M40's ambient luminance facing up and facing every wall (`light_tests.zig`). Frames name the night once it's ready and count the sky frames, and a scripted play that draws no sky fails. Correction: `noon` gains `noon:lights.sun` and its own `noon:environments.noon` (sky-to-sun ratio as Step 7's day, pinned 0xaa37635fefb7864d / 0x89387ebee5830c8d), since the night would draw black at EV100 12. Six guards broken, each failing. Bar: null 3,197/3,207 (ten skips), Metal 3,230/3,251 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 88/90, `dist -Dapp=court`.

**M45 Step 8 is done but for the owner's play (2026-11-16): the court on actions** (ADR-0087, ADR-0088; by an Opus agent, beside M41 Step 8). **The owner's play is owed**: with a pad, rebinding, restarting, and unplugging headphones mid-music. `content/input.fdt` declares `court:context.menu`/`walk` and thirteen actions (walk, jump, use, look, look_stick, pause in both contexts, six menu actions, panels), the catch's rumble and the Controls and source-name text; `use_key` leaves `court:text.main`. `walk.actionIntent` reads each tick's `Step.actions`; `Pending` is gone, `walk.Owed` carrying only a menu's command and a mesh's arrival. A script presses actions too (`controls.handsFrame` through its own tick view), and a test reaches all four M40 digests that way, to the bit. `controls.Guard` keeps a button held across a change of context from pressing (south choosing Play is no jump). Options gains Output (by name, `court:preferences` v3) and Controls (capture, a four-key walk, a whole stick, conflicts that ask and swap, Reset). The prompt names Use's binding on the device in use; every connected pad rumbles on a catch. `southpaw` (installed, never selected unless asked) walks on IJKL and the right stick, and a player's rebinding wins over it. `FOUNDRY_COURT_PAD=xbox|playstation` seats a virtual pad. Corrections: sensitivity is not retuned, since SDL's relative motion was unscaled counts on Windows and Linux already; the 0.05 ms `input` budget assumed evaluation alone, but the span holds the OS pump, which tag `m40`'s court already spends 0.115–0.148 ms p95 on; M45 adds about 0.02–0.03 ms, evaluation alone 0.0003 ms; frame work is M40's. Relocated ReleaseSafe Metal runs: every ending matched, a virtual PlayStation pad got the 0.6/0.9 rumble, nothing written, Application Support unchanged. Twelve guards broken, each failing. Bar: `zig build test` 3,223/3,233 (ten skips), null 3,205/3,215 (ten skips), Metal 3,238/3,259 (21 skips), `court-test` 96/98 (two skips) and 98/98 at ReleaseSafe, every check, the four samples, `fdt-check` and `dist -Dapp=court`.

**M45 Step 7 is done (2026-11-16): `FoundryApi_v8`, and `sandbox3d`** (ADR-0090). Eleven read-only input calls, 275 in all, `FOUNDRY_API_VERSION` 8, and the loader offers 1–8. Every key, mouse button, pad button, axis, kind and label number is written out in the header and checked against the engine's enums. `app.InputSources` (frame and tick views, map, enabled contexts, overrides, key labels) comes from `Engine.inputSources()`, and the host lends it as `abi.Host.input`. Without it every call answers unavailable. Inside a native system's callback a call answers the tick view, and anywhere else the frame's. `fixtures/input_client.c`, a C99 client of `foundry.h` alone, passes every call and refusal with input and without (`engine/tests/abi_input.zig`). v1–v7's declarations are pinned byte for byte. `sandbox3d`'s walk reads `sandbox3d:context.play`'s six actions (`content/input.fdt`). `orbiter` is a v8 mod with its own `orbiter:action.spin` (O, a pad's north) and spins four times as fast while it is held. `FOUNDRY_SANDBOX3D_SPIN=<from>-<to>` holds a virtual pad's north for evidence runs. `docs/modding/input.md` was written from `pulse`, a mod built outside the checkout. Corrections: `abi.Sources` is `abi.Host`, the gamepad state carries a generation and the face labels, and SDL drops pad events while the window is unfocused, so the windowed run (Metal, 2026-11-16 20:01 IST) set `SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1` for that process. Every tour pin holds, the tilted tour too, orbiter's `d6ac3adfabc2c0c2` included. Eleven guards broken, each failing. Bar: `zig build test` 3,209/3,219 (ten skips), null 3,191/3,201 (ten skips), Metal 3,224/3,245 (21 skips), every check, the four samples, `fdt-check`, the five C clients as C99 and C++17 on three targets, and `dist -Dapp=room`.

**M41 Step 7 is done (2026-11-16): the yard, the room and the lamp, on Metal** (ADR-0083, ADR-0085). `sandbox3d`'s lights are `foundry:light` records (`sandbox3d:lights.sun`, `lamp_warm`, `lamp_cool`, `glass_spot`, M40's values) that the config places by ID; `sandbox3d:scenery.main` (`scenery.zig`) names the day and room environments, fourteen spheres on the yard's hillside (dielectric and metal, roughness 0 to 1, one runtime mesh, not bodies) and `models/lamp.glb` (`scripts/m41/make_lamp.py`: one `KHR_lights_punctual` spot, a normal map with tangents generated at import) in M37's corner, submitted through `modelLights`. One environment a frame, chosen by the camera: the room's inside its walls, the day's elsewhere, named once ready; `--environment=off` names none. Corrections: the day is retuned to the sandbox's 700-lux sun at EV100 6 (pin moved); `dusk` overrides the light records and the day, its environment pinned with a zenith-texel check; the tour's new check is which skies its frames drew (both on, none off), since scenery that is not solid cannot move a simulation pin. Every tour pin held on and off. Windowed, relocated read-only ReleaseSafe on the M5: frame work p95 at most 4.45 ms in all six runs, none skipped. Seven guards broken, each failing. Bar: null 3,182/3,192 (ten skips), Metal 3,215/3,236 (21 skips), every check, the four samples, `fdt-check`, `sandbox3d-test` 79/80, `court-test` 87/89, `dist` for the court and the room.

**M45 Step 6 is done (2026-11-16): actions in the frame, and the bindings file** (ADR-0087, ADR-0088). `engine.actions` is evaluated in the `input` span right after `captureInput`, with the blocking set by `setInputBlocked` the frame before; its maps are built in `readAll` with the player's overrides, and a reload swaps them through `setMap`, keeping enabled contexts and held state. `Step.actions` and `Step.tick_input` are the tick views, borrowed for the step, and `Step.input` is unchanged. `actionFrame`, `inputMap`, `defaultInputMap`, `bindings` and `saveBindings` (answering `BindingsSaved`) are new, and so is `Config.captured_motion = .raw`, forwarded at start (macOS still reports points). `app.input_bindings` keeps `bindings.fset` as text, merged by action, keeping actions the content lacks. A malformed or past-bound file is refused whole and kept; an entry this build cannot use is dropped from the overrides for that action alone. Corrections: `Config.input` gains `persist_bindings`; `saveBindings` takes the whole set and carries unmentioned missing actions; a damaged file is copied aside by the next save, as settings are. Also `zig build app-test`. Twelve guards broken, each failing. Bar: `zig build test` 3,192/3,202 (ten skips), null 3,174/3,184 (ten skips), Metal 3,207/3,228 (21 skips), every check, the four samples and `fdt-check`.

**M41 Step 6 is done (2026-11-16): the sky pass** (ADR-0083). A frame lit by a written environment draws it behind everything opaque: one full-screen triangle at reversed-Z's far plane, `greater_equal` and no depth write, after the opaque and masked draws and before the blended, at the frame's sample count, reading the cube's top level along the view ray turned by the yaw, times intensity and pre-exposure. None, empty or pending records nothing. The sky has its own pipeline layout (the frame group and 64 bytes of inverse view-projection), so `FrameUniform` is unchanged; the ray is two unprojected points, right for orthographic cameras too. `sky.metal`, `sky.vert.glsl`/`sky.frag.glsl` and SPIR-V profiles `sky_vertex`/`sky_fragment`. `createEnvironment(name)` takes an optional content ID, which `Content` sets, for `Stats.environment`; `Stats.sky_drawn`; the overlay names both. Metal readbacks at 1× and 4×: each of the six faces in place by yaw and camera pitch, and the sky behind an opaque wall and through glass, within ±2/255, and absent without an environment. Seven guards broken, each failing. Bar: null 3,163/3,173 (ten skips), Metal 3,196/3,217 (21 skips), every check, the four samples, `fdt-check`, the five Vulkan checks and `dist -Dapp=court`.

**M45 Step 5 is done (2026-11-16): evaluation, the tick view and rebinding** (ADR-0087, ADR-0088). `Actions.evaluate` is a pure function of the map, the enabled contexts (at most eight, by priority then content ID), the previous held states and the snapshot, giving a `Frame` in content-ID order; `TickView` hands edges and deltas to the first step after them and held state to the rest; `Overrides` and `Map.apply` replace an action's bindings whole; `Capture` takes the next active source; `Map.conflicts` names actions that would read a source together. Corrections: a button's edges are the action's own, held over 4,000 random frames; blocking, conflicts and capture compare physical inputs; `setMap` carries held state by ID so neither a reload nor a rebinding invents a press; an override for an action not loaded is ignored. A 600-frame sequence folds to `0x003888cb676c2786` on null and Metal. Twenty-three guards broken, each failing. Bar (the agent's): null 3,165/3,175 (ten skips), Metal 3,180/3,201 (21 skips), every check, the four samples and `fdt-check`.

**M41 Step 5 is done (2026-11-16): residency, the fourth uniform and image-based lighting** (ADR-0083). `Renderer` owns environments by `EnvironmentHandle` (create, write whole, deferred destroy, refused in the window or by shape); a rewrite makes a new cube and the old one is destroyed once no frame slot binds it. `FrameView.environment`, `environment_intensity` and `environment_rotation` (about +Y). `FrameUniform` is 4,416 bytes (`environment_sh` at 4,256, `environment` at 4,400), `counts.w` is bits, and the frame group binds a cube at 5 and its sampler at 6, so Metal's material slots moved to 3–7. `Content.acquireEnvironment`/`requestEnvironment`/`environmentState` load by content ID, decode faces through a private `loader.faceLoader` and prefilter on the pool, following a face's or record's reload behind the same handle. `lighting.shadeLit` is the oracle. Metal readbacks at 1× and 4×: a mirror shows each of the six faces in place, and rough and diffuse surfaces match the oracle within ±2/255. Seven guards broken, each failing; a dead doomed-handle check in `begin` was removed. Bar: null 3,149/3,159 (ten skips), Metal 3,164/3,185 (21 skips), every check, the four samples, `fdt-check`, the five Vulkan checks and `dist -Dapp=court`.

**M45 Step 4 is done (2026-11-16): the `input` module and its records** (ADR-0087). `engine/src/input/` at L2 on `core`, `data` and `platform`, granted to `app`, `abi` and `author`; `Source` parses and classifies every §6.3 name; `foundry:input_action` v1 and `foundry:input_context` v1 are validated per record by field and binding; `Map.build` keeps both in content-ID order with bounds (256 actions, 64 contexts) and warnings as values; `app/engine.zig` registers both schemas. Correction: `fpack` refuses a malformed action through `checkMeanings` too, so the compiler change is more than §1's one line; string fields are quoted. Twelve guards broken, each failing. Bar: null 3,124/3,134 (ten skips), Metal 3,139/3,160 (21 skips), every check, the four samples and `fdt-check`.

**M41 Step 4 is done (2026-11-16): the environment record and its prefilter** (ADR-0083). `asset/environment.zig`: `foundry:environment` v1 (`kind` "faces" or "gradient", not §7.1's `source`, which is every asset's file path), and `prefilter`, a pure function to an `rgba16_float` cube (size down to 8, GGX with 64 Hammersley samples reading solid-angle-weighted source mips) and nine pre-convolved harmonics. Luminance is capped at 65504. The yard's day, the room's painted faces (`scripts/m41/make_room_faces.py`) and the court's night are written and pinned (`engine/tests/environment_content.zig`). 128 cube 25–47 ms, 512 cube 0.40–0.75 s on one thread (ReleaseFast). Nine guards broken, each failing. Bar: null 3,116/3,126 (ten skips), Metal 3,131/3,152 (21 skips), every check, the four samples, `fdt-check` and `dist -Dapp=court`. The merged tree compiles.


**M45 Step 3 is done (2026-11-15): audio outputs.** `platform` lists outputs (`OutputId`, `OutputInfo`, at most 32), opens on a chosen one (`AudioConfig.output`), moves a playing device (`setAudioOutput`), and says which it is on (`audioOutput`, a third call §5 lacked, since the mixer never sees events): 22 interface calls. Two events, `audio_outputs_changed` (at most one a frame) and `audio_output_lost`, which falls back to the default. SDL3 binds its stream to a logical device so it can rebind; SDL 3.4.14 sends no event when the default changes, so the pump compares the default's name, and two outputs with one name hide a default moving between them. `Mixer.selectOutput`; `zig build audio-output-test`. M30's music pin holds across scripted moves and a loss. A move between two physical outputs and a real unplug wait for Step 8's court run. Bar: null 3,086/3,096 (ten skips), Metal 3,101/3,122 (21 skips), `audio-output-test` 1/1, `gamepad-test` 3/3, `native-window-test` 3/10, every check including SDL3 Windows (also ReleaseSafe) and Linux, the four samples and `fdt-check`.

**M41 Step 3 is done (2026-11-15): light records, model lights and glTF import** (ADR-0085, ADR-0086).
- `foundry:light` v1 (`asset/light.zig`), refused as `lighting.valid` refuses, at compile and at load; a test holds the two rule sets equal over 15,552 lights.
- `foundry:model` v4 places lights; `render3d.Content.modelLights` writes them at a model's world for the game to submit. A broken light record is dropped and said.
- glTF import copies `KHR_lights_punctual` into `<model>.light<i>`, refusing a cone past pi/2, a negative intensity and non-uniform or negative scale; `foundry:model_import` v4's `lights` sets `casts_shadow` and `source_radius` by name.
- A normal-mapped primitive without `TANGENT` imports with MikkTSpace tangents, split by the builder's rule (now `tangents.split`); a zero tangent is refused by vertex. Two imports' bytes are pinned.
- Ten guards broken, each failing. Bar: null 3,092/3,102 (ten skips), Metal 3,107/3,128 (21 skips), every check, the four samples and `fdt-check`. The merged tree compiles.

**M45 Step 2 is done (2026-11-15): gamepads.** `platform/gamepad.zig` adds positional buttons and axes, per-pad face labels, the normalisation rule, rumble bounds and `Slots` (four seats and a queue bounded at twelve). It also adds five events, `InputSnapshot.gamepads`, and `setGamepadRumble` as the nineteenth interface call. Null scripts pads in device terms, and SDL3 opens its gamepad subsystem. `zig build gamepad-test` drives virtual Xbox and DualSense pads headless. Correction: the SDL port builds no WGI on Windows; XInput and raw input carry Xbox pads. The agent hit its usage limit during the bar, so the primary session reran it. Bar: null 3,063/3,073 (ten skips), Metal 3,078/3,099 (21 skips), `gamepad-test` 3/3, `native-window-test` 3/10, every check including SDL3 Windows (also ReleaseSafe) and Linux, the four samples and `fdt-check`.

**M41 Step 2 is done (2026-11-15): MikkTSpace tangents** (ADR-0086).
- `asset/tangents.zig` is a Zig port of `mikktspace.c` for triangle lists. Every tangent in a thirteen-mesh corpus (`asset/testdata/tangents/`, 388 KB) is bit-equal to the reference, which `scripts/m41/` fetches at a pinned commit and hash and builds with `zig cc -ffp-contract=off`.
- `Builder.generateTangents()` adds a tangent stream. A vertex whose corners disagree is split at the end, and 16-bit indices widen when they must. A tangent that cannot be normalized is refused at `finish`.
- `THIRD_PARTY_LICENSES/mikktspace.md` (zlib) records the port. `AGENTS.md` has the reference's section.
- Seven guards broken, each failing.
- Bar: null 3,050/3,060 (ten skips), Metal 3,065/3,086 (21 skips), every check, the four samples and `fdt-check`.

**M41 Step 1 is done (2026-11-15): cube and array textures in the RHI** (ADR-0084).
- `TextureDesc` gains `kind` and `layers`, copies and colour attachments name a layer, and a binding declares its dimension.
- Null refuses a wrong layer count, a missing layer, a resolve into a layered texture and a wrong-kind binding.
- Metal reads back six faces and one face drawn into, samples a cube by direction and across a seam (seamless), and samples an array by layer.
- Vulkan has the same paths and three test-only SPIR-V stages; it compiles for Windows and Linux and runs at Step 9.
- Bar: null 3,030/3,040 (ten skips), Metal 3,045/3,066 (21 skips), every check, the samples, `fdt-check` and the five Vulkan checks.

**M41's design (2026-11-15):** ten steps — RHI layers, kinds and cube views; a MikkTSpace port; light records, model lights and glTF light import; the environment record and its CPU prefilter; image-based lighting; the sky pass; `sandbox3d`; the court; Windows/Vulkan; and the joint close with M45. M45 was chosen over M42 (same field), M43 (texture arrays, `asset`) and M44 (needs M43's text).

**M45 (partner of M41, ADR-0082):** design accepted 2026-11-15 ([`docs/design/input.md`](docs/design/input.md), ADR-0087/0088/0089/0090, §16 as written). Eleven steps: captured motion in counts, gamepads, audio outputs, the `input` module's records, evaluation and rebinding, the frame, `FoundryApi_v8`, the court, Windows, Linux, and a joint close. One overlap with M41's modules: a single schema-registration line in `author/compiler.zig` (§1).

**M45 Step 1 is done (2026-11-15): captured motion in counts, and key labels.** `platform` gains `MotionMode`, `MouseState.motion_unit`, `setCapturedMotion` and `keyLabel` on both backends (eighteen interface calls). SDL3 sets `MOUSE_RELATIVE_SYSTEM_SCALE` at override priority and clears the speed scale. A frame's motion sum never mixes points and counts. From SDL 3.4.14's sources, Windows, X11 and Wayland deliver counts in `raw`. **macOS cannot**: Cocoa's deltas are already accelerated, so it reports `points` in both modes. Whether that goes to Step 2 (`GCMouse`) or to M146 is the owner's decision. The moving-mouse measurement on the Mac awaits the owner. Four guards broken, each failing. Bar: null 3,033/3,043 (ten skips), Metal 3,044/3,065 (21 skips), `native-window-test` 3/10, every check including SDL3 Windows (also at ReleaseSafe) and Linux, the four samples and `fdt-check`.

**M40 Step 10 is done (2026-11-15): the close.** Every document names M40 complete; dated notes resolve `light.md` §7.1/§9/§14, `shadows-cascaded.md` §4/§13, `3d.md`, `render3d.md`, `debug-overlay.md` and `public3d.md`; §15's items are in the rows of M48, M73, M79, M82 and M99; `AGENTS.md` gains M40's runs and costs. Only documents changed after Step 8, whose bar stands (null 3,024/3,034, Metal 3,035/3,056).

**M40 Step 9 is done (2026-11-15): Windows/Vulkan.**
- The owner's PC (Arc A750, i3-10105F), from a fresh clone at `d5cae5f`, `-j2`, below-normal priority. EU5 was running in observe mode (~80% CPU), and the owner lifted the 50% cutoff, so every timing is contended.
- Null 3,003/3,022 (19 skips), Vulkan 3,285/3,315 (30 skips, readbacks ±3/255, validation on), ReleaseSafe pins 767/767, install 177/177.
- The relocated install's 210 content files equal the Mac's byte for byte (the orbiter's `.dll`/`.dylib` aside).
- 18 windowed runs passed, the validated ones clean: the tour with every pin (local shadows on and off, tilted), the room (17 tiles casting, 4 off), and the court's three endings (`win` peaks at 3 beacons, 22 tiles).
- The room casting: frame work p95 7.62 and 7.87 ms against 16.67; off 3.64 and 6.97 ms.
- `scripts/m40/` gains `-IgnoreCpuLimit` in the launcher and 120-minute deadlines for the pins and the install. No engine code changed.

**M40 Step 8 is done (2026-11-15): the court.**
- The beacon record's light gains `casts_shadow bool (default true)`, read into `BeaconSettings.light_casts_shadow` and submitted with each lit beacon's point light. The exit report logs the most beacon lights casting in one frame.
- `court-test` 87/89 in Debug and 89/89 at ReleaseSafe; the four digests are M39's.
- Relocated, read-only ReleaseSafe installs, windowed, baseline with no beacon casting → M40. Pacing is unchanged:
  - `win` (3 beacons, 18 face tiles): frame work p95 1.330 → 1.350 ms;
  - `caught` and `fell` light no beacon, so they draw the same frames both ways.
- The baseline's first `win` run had 41 music underruns on its first, cold launch; rerun clean.
- The owner played it: won at tick 1701, all three casting, frame work p95 2.52 ms, all 11 music starts on time. **"All good."**
- One guard broken, failing. Bar: null 3,024/3,034 (ten skips), Metal 3,035/3,056 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 7 is done (2026-11-15): the room, every light casting, on Metal.**
- Content:
  - `sandbox3d:config.main`'s two lamps cast at `source_radius` 0.05 and the sun has 0.0047;
  - a 60° spot over the glass pane throws its tint on the floor;
  - the light schema gains `source_radius`;
  - the dusk mod's lamps and a spot of its own cast too.
- The sample:
  - `light_settings.zig` reads the radius, and lets every lamp cast but only one sun;
  - `--local-shadows=off`, `--penumbra=off` and **J** (`j@frame`);
  - the exit report logs each local tile and the local counts;
  - `--shadow-tint`, which M39 parsed but never applied, now reaches the sample.
- Headless: 17 tiles of 1,024 (6 + 6 + 1 local), 260 local and 8 translucent draws. Off is M39's 459 shadow draws exactly. The tour holds every pin with local shadows on and off.
- Relocated, read-only ReleaseSafe on the M5, windowed, 900 frames:
  - every light casting: frame work p95 **4.10 ms**, `render.world` p95 2.28 ms;
  - local shadows off: 3.45 ms and 1.52 ms;
  - nothing skipped, and Application Support untouched;
  - one 40 ms frame in the casting run is unexplained.
- Three guards broken, each failing. Bar: null 3,024/3,034 (ten skips), Metal 3,035/3,056 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 6 is done (2026-11-14): contact-hardening penumbrae.**
- `lighting.zig`:
  - `penumbra_disc`, sixteen Vogel points written out, the same in both lit shaders and tested against their source text;
  - `perspectivePenumbraScale` and `orthographicPenumbraScale`;
  - `penumbraWidth` and `blockerSearchWidth`, which the shaders mirror.
- Each tile's scale goes in `shadow_tile_parameters.z`, and `Config.shadow_penumbra_max` in `ambient.w`, the uniform's one free lane.
- The width is the depth gap times the tile's scale, for both perspective and cascade tiles. That is §10's linear-depth formula exactly, since reversed-Z depth is linear in 1/d.
- A sized tile does sixteen nearest reads of the depth atlas, using Step 5's sampler, then sixteen comparison taps at the width. With no blocker the point is lit. A zero scale is M39's nine taps, unchanged, so every earlier readback holds.
- Tests:
  - no GPU: the scales in every kind of tile, and zero at radius 0;
  - Metal: one plate's edge at three gaps, every pixel of a row against a CPU oracle of the same filter, the half width 1.5 texels at contact. The penumbra is 0, 4 and 11 pixels wide, and 1 pixel at radius 0.
- Four guards broken, each failing. Removing the radius-0 branch fails only the new readback's radius-0 frame. Bar: null 3,024/3,034 (ten skips), Metal 3,035/3,056 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 5 is done (2026-11-14): translucent shadows.**
- Blend materials that cast are culled per tile into `translucent_order` and drawn by a second pass into an `rgba16_float` colour atlas, made the first frame one is drawn: filter `mix(1, base.rgb, base.a)` multiplied in, depth kept in alpha by `max`, tested against the depth atlas without writing. `shadow_translucent = false` keeps M39's behaviour.
- Frame group 0 gains binding 3 (the colour atlas, or a 1×1 white fallback) and binding 4 (a point sampler). Metal numbers slots in layout order, so every material texture and sampler in the four render3d Metal shaders moved up one.
- The lit shaders' `tileShadow` returns transmittance and visibility; a tap is tinted when `q.z < a·(1 − 1/512)`, only when `counts.w` says the pass ran.
- A no-GPU test of first need and the switch; a Metal glass readback: tinted behind, untinted before, the pane unchanged by its own shadow.
- Four guards broken, each failing; removing the bias fails nothing, since the normal offset lifts the pane off its own depth. `filter` is reserved in GLSL; renamed `tint`. Bar: null 3,020/3,030 (ten skips), Metal 3,031/3,052 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 4 is done (2026-11-14): point shadows.**
- `addLight` accepts every casting spot and point light; only a second casting sun is refused.
- A point light, or a spot wider than π/3, gets six consecutive face tiles in face order, each `lighting.faceMatrix`, one side and one per-metre offset. Its `cone_shadow.w` is 6, and `shadowTiles()` reports `.face` with the face index.
- `lit.metal` and `lit.frag.glsl` choose the face in the shader: the offset is scaled by the largest component of the light-to-receiver vector, then the face is chosen from the offset vector by `chooseFace`'s rule.
- Tests: null placement and per-face culling of a point and a wide spot; Metal readbacks of a point's shadow through each of its six faces (the scene turned about the camera) and of a bar's shadow across the −Z/+X seam with no step.
- Face order and face matrices broken, each failing; without widening only Step 2's maths test fails, and an unscaled face offset fails nothing (the walls do not cast), which Step 7's room must show. Bar: null 3,018/3,028 (ten skips), Metal 3,029/3,050 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 3 is done (2026-11-14): the third uniform and spot shadows.**
- `FrameUniform` is 4,256 bytes, with 32 tiles' rectangles, parameters and matrices, in Zig, three Metal and seven GLSL files, and the SPIR-V agreement check. Each light finds its own tiles in `cone_shadow.z/w`.
- Casting spots to π/3 get tiles after the cascades. Casters are culled per tile (`DrawItem.shadow_tiles: u32`), and local tiles are drawn with their own bias by `setDepthBias`.
- `Stats` gains six counts, and the overlay a second shadow line. Also `FrameView.local_shadows` and `Renderer.shadowTiles()`.
- `DepthBias.dynamic` lets a zero-bias pipeline take a tile's bias. `order` no longer overflows on an empty list.
- M39's no-bleed test had been made vacuous by the wider atlas; it is re-aimed.
- A Metal readback shows a spot's shadow, its lit neighbour, unlit outside its cone, and no shadow under a huge local bias. Three guards broken, each failing. Bar: null 3,015/3,025 (ten skips), Metal 3,026/3,047 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 2 is done (2026-11-14): the allocator and local matrices, as maths.**
- `render3d/shadow_atlas.zig`: a buddy allocator over a row of pages, rebuilt each frame, with its fixed walk; requests nearest sphere first, sized by screen coverage, halved then dropped when full, at most 32 tiles.
- `lighting.zig`: `Light.source_radius` and its validation, the widened spot and face projections with reversed-Z, `chooseFace`.
- `Config` gains every local field, validated. The atlas is now `pages × 2s` by `2s` (default 8,192 × 4,096), and the cascades are placed through the allocator on M39's texels. Every M39 readback holds. A one-cascade host now pays a whole page.
- Coverage is the sphere's angular size, since M20 has no bounds projection. A light with range no farther than the local near plane casts nothing.
- Three guards broken, each failing. Bar: null 3,012/3,022 (ten skips), Metal 3,023/3,044 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40 Step 1 is done (2026-11-14): depth bias per pass.**
- The design and ADR-0080/0081 are accepted, and `CLAUDE.md` §4.1 gains their rows.
- `RenderPass.setDepthBias` on null, Metal and Vulkan. It lasts until the next `setPipeline`, which restores the pipeline's own. Only a pipeline built with bias may have it changed, since Vulkan ignores a dynamic bias otherwise; null refuses that, a non-finite value, no pipeline, and a call after the pass ended. Vulkan's biased pipelines declare the bias dynamic and set it when bound.
- A Metal readback moves one of three tiles by the command alone.
- M22's Metal comparison test never stored its depth (`store` defaults to `.discard`), so it proved nothing. It now stores and expects reversed-Z's answer.
- Three guards broken, each failing its test. Bar: null 2,999/3,009 (ten skips), Metal 3,010/3,031 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M40's design (2026-11-14): Shadows III, proposed.** Spot and point lights cast into tiles a per-frame buddy allocator hands out from M39's atlas, now a row of pages whose first grants are the cascades, on M39's tiles. A point light is six widened face tiles, not a cubemap. Depth bias becomes a per-pass RHI command. Blended casters filter light through a transmittance atlas that keeps the nearest translucent depth. A light's `source_radius` gives contact-hardening penumbrae, zero being M39's filter. Ten steps: bias, maths, spots, points, glass, penumbrae, the room, the court, Windows, the close.

**M39 Step 7 is done (2026-11-14): M39 closed.**
- Every document names M39 complete: `CLAUDE.md` §4.1, §4.3 and §9, ADR-0079, the roadmap, the design index and the README.
- Dated notes in `light.md` §9 and §14, `3d.md` §4 and §11, `render3d.md` and `debug-overlay.md` §7.5.
- §13's items went to their roadmap rows: M40 (tile allocator, per-tile bias, penumbrae), M73 (GPU timing, the Arc's interval spread), M81 (contact shadows) and M99 (caster caching).
- `AGENTS.md` gains M39's costs and `scripts/m39`. The PC's clone and scratch, and the Mac's caches and scratch, are removed. Step 5's bar stands, since only documents changed after it.

**M39 Step 6 is done (2026-11-14): Windows/Vulkan.**
- `scripts/m39/` (from M38's) ran on the owner's i3/Arc PC from a fresh clone at `d678c14`, `-j2`, below normal, at 13% CPU before it began.
- **Suites:** null 2,977/2,996 (19 skips), Vulkan 3,258/3,288 (30 skips) with every cascade readback, ReleaseSafe pins 767/767.
- **Bytes:** all 210 installed content files match the Mac's; only the native mod's library differs.
- **Windowed, relocated, read-only:** five tours (one at a single cascade, one tilted) with every pin the Mac's, five yard runs, and seven court endings. Validation was clean, the install unchanged, and no preferences were written.
- **The yard on the Arc:** frame work p95 1.119 ms at four cascades against 1.025 ms with one map (budget 16.67 ms), no skipped frames, texels and draws the Mac's. The four-cascade paced interval varied from 15.9 to 17.5 ms around vsync; this is recorded, and explaining it is M73's.

**M39 Step 5 is done (2026-11-14): the court in cascades.**
- The court shadows to 40 m, up from 20 m, with the default four cascades. No content, rule or simulation changed.
- `court-test` 87/89 in Debug and 89/89 at ReleaseSafe; all four digests are unchanged.
- From relocated ReleaseSafe installs, M39 against a one-map, 20 m baseline: every scripted ending matched, every tick replayed, frame work about the same (`win` p95 0.965 against 0.950 ms), no skipped frames. Application Support was unchanged.
- **The owner played it** and won at tick 5035: frame work p95 0.322 ms, whole tick p95 0.029 ms, every music start on its frame. Their verdict: "All good shadows are there."
- Bar: null 2,998/3,008 (ten skips), Metal 3,008/3,029 (21 skips), every check, sample, the tour, `court-test` and the five Vulkan checks.

**M39 Step 4 is done (2026-11-14): the yard in cascades, on Metal.**
- `sandbox3d:config.main` gains `shadow_distance` (80 m). The sample gains `--shadow-cascades=1|2|3|4` and `--shadow-tint`, and **H** toggles the tint, since T was taken. Its exit report prints each cascade's range, texel and draws, `render.world`, and the frame's work. `Renderer.shadowCascades()` returns the last fit.
- The texels match Step 1's oracle to the digit: 0.58, 1.29, 2.80 and 8.52 cm against one map's 8.52 cm.
- The tour passed at one to four cascades with every pin unchanged.
- **Budget, relocated ReleaseSafe on the M5, in the yard:** frame work p95 2.169 ms at four cascades against 2.069 ms with one map (budget 16.67 ms), no skipped frames. `render.world` p95 0.482 ms against 0.388 ms.
- Bar: null 2,998/3,008 (ten skips), Metal 3,008/3,029 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M39 Step 3 is done (2026-11-14): four cascades, the lookup and the overlay.**
- Each caster carries a mask of the cascades whose light box holds it, and the caster pass draws it into those tiles only. `Stats` gains `shadow_cascades` and `shadow_cascade_draws`, and the overlay reads `3D: 3 lights  4 cascades  41 shadow draws (12 9 11 9)  17 shadow culled`.
- The lit shaders choose a cascade by view depth and blend across the band at its end, measured from the previous split, cascade 0's from the camera. Past the last split a receiver is lit. Taps are clamped two texels inside their tile, each cascade uses its own normal offset, and `FrameView.shadow_tint` colours receivers by cascade. `lighting.chooseCascade` is the same rule on the CPU.
- Metal readbacks:
  - a 2 cm pole's shadow reads ambient at four cascades (4.1 mm texels) and mostly lit with one 80 m map (6.1 cm);
  - a canopy shadows a wall in cascades 1–3, fades by the band's weight at 76 m, and lets everything through past 80 m;
  - the tint marks cascades 0–3 and mixes in a band;
  - a lookup aimed at a tile's edge does not read its neighbour.
- Seven guards were broken; each failed a test. Bar: null 2,998/3,008 (ten skips), Metal 3,008/3,029 (21 skips), every check, sample, the tour, `court-test` 87/89 and the five Vulkan checks.

**M39 Step 2 is done (2026-11-14): the uniform's second layout and the atlas, at one cascade.**
- `FrameUniform` is 1,520 bytes in Zig, and in every GLSL and MSL shader that declares it, with Vulkan's agreement check updated. Its reciprocal atlas size has two components, since two cascades make a non-square atlas.
- The shadow vertex shaders no longer read the frame: each draw's constants carry the cascade's matrix times its world. The agreement check now requires that.
- One `depth32_float` atlas, sized one tile, 2 × 1 or 2 × 2. One pass draws each tile through its viewport. `tileMatrix` folds the tile into the lookup's matrix, and the lit shaders test against the tile's rectangle.
- M22's shadow readback passes on Metal at one and at four cascades, and so does M24's bent strip: `-Drhi=metal` 3,003/3,024 (21 skips). **Correction:** Step 1's Resolution claimed Metal readbacks that had not run, since the bar's `zig build test` is null. Fixed in the record, and Metal runs from now on.
- Mutations: the unfolded matrix fails both readbacks on Metal. A flipped v is caught only by its unit test, so Step 3's readbacks must put a shadow off the tile's middle row.
- `exp.zig`'s M31 tests no longer use `std.math.exp2`, which needed an `ldexp` that the optimized Windows test build couldn't link.
- Bar: null 2,993/3,003 (ten skips), 132/132 steps; every check, sample, `fdt-check`, the tour and `court-test` passed, and all five Vulkan checks too.

**M39 Step 1 is done (2026-11-13): splits and fits, as maths.**
- `lighting.zig` gains `fitShadowSlice`, which `fitShadow` now calls; `cascadeSplits`, the practical scheme on `core`'s log; and `CascadeFit` and `fitCascades`. One cascade equals `fitShadow` bit for bit.
- `Config` gains `shadow_cascades = 4`, `shadow_split_lambda = 0.75` and `shadow_cascade_blend = 0.1`. `validCascades` refuses out-of-range values, NaN and an atlas over the device's limit. The renderer still fits one cascade, through the new code.
- **The trigger, measured:** in the yard's view, one 2048 map over 80 m has 8.52 cm texels. Four cascades give 0.58, 1.29, 2.80 and 8.52 cm, split at 5.42, 12.13 and 26.29 m.
- Four guards were broken, and each failed its test. Bar: 2,990/3,000 (ten skips), 132/132 steps; every check, sample, `fdt-check`, the tour and `court-test` (87/89) passed.

**M39's design is proposed (2026-11-13): Shadows II, cascaded shadow maps.**
- Up to four cascades for the one directional caster, at the practical split scheme (λ = 0.75). Each is M22's sphere fit over its slice, snapped to its own texels; one cascade is M22's map bit for bit.
- The cascades are tiles of one `depth32_float` atlas, not a texture array (ADR-0079), so the RHI gains nothing and texture arrays stay M41's. M40's spot and point shadows will take tiles of the same atlas.
- A receiver picks its cascade by view depth, blends across the last 10% of each, and keeps its filter taps inside its tile. `FrameUniform` gets a 1,520-byte second layout.
- The yard is the trigger's measured scene: one 2048 map over 80 m has 8.5 cm texels, and four cascades give 0.6 cm nearest. `sandbox3d` shadows to 80 m; the court goes from 20 m to 40 m.
- Seven steps: maths, the atlas at one cascade, four cascades, the yard, the court (played by the owner), Windows/Vulkan, the close. Nothing enters the public table.

**M38 Step 12 is done (2026-11-11): M38 closed.**
- Every document names M38 complete: `CLAUDE.md` §4.1, §4.3 (`physics3d`, `asset`, `author` and `debug`, the last two granted `physics3d`) and §9, ADR-0077/0078, the roadmap, the design index and the README.
- Dated notes in `collision3d.md` (§4, §5.1, §6 and §15's five rows), ADR-0051, ADR-0057, `debug-overlay.md` and `collision-extras.md` §18.
- The roadmap takes §16's items: M48 hulls by ID and the report, M51 pair finding and compounds, M60 collision in pieces, M100 `moveBody` through the broadphase.
- `AGENTS.md` gains M38's costs, pins and `scripts/m38/`. The PC's clone and scratch were removed by exact name. Only documents changed after Step 11, so its bar stands (2,984/2,994, ten skips).

**M38 Step 11 is done (2026-11-11): Windows/Vulkan.**
- `scripts/m38/windows.ps1`, `m38-setup.ps1` and `m38-launch.ps1`, from M37's, ran on the owner's i3/Arc PC from a fresh clone at `0a8a164` (commits by bundle), `-j2`, below normal, 17% CPU before.
- **Suites:** null 2,963/2,982 (19 skips), Vulkan 3,244/3,274 (30 skips), ReleaseSafe pins 767/767.
- **Every pin holds on x86_64 with the Mac's value:** player `b85b52c97d259db4`, corner `e2992f93e5323345`, yard `1052a9ae891b0d27`, walker, pacers, the court's four digests; the tilted yard's 0.01017 m and 0.00106 m are the Mac's to the digit.
- **Bytes:** all 209 installed content files match the Mac's SHA-256, the hillside's `.fcol` v3 and the boulder's `.fhul` among them; only the native mod's library differs by platform.
- **Windowed, relocated, read-only ReleaseSafe:** six tours (two tilted) and eight court endings pass, validation clean, install unchanged, no preferences written.
- **Budgets on the i3, p95:** yard move 0.111–0.150 ms (0.25), posts' `moveBody` 0.070–0.082 ms (0.10, under here; still M100's), hillside `addMesh` 2.11–2.57 ms (5), court tick 0.080–0.189 ms (0.25; `caught` under its line this time).

**M38 Step 10 is done (2026-11-11): the court.**
- **One line:** the court hands the overlay a `physics3d.Report` each frame (`world.report().withCounters(world.takeCounters())`), so F1's `physics` panel shows its world. No content changed.
- **The four Step 5 digests held:** `court-test` 87/89 in Debug (two skips), 89/89 at ReleaseSafe with the soundtrack.
- **Relocated ReleaseSafe install on Metal:** `win`, `caught` and `fell` each replayed every tick against a fresh simulation (2,440, 92 and 188 ticks), whole tick p95 0.127, 0.151 and 0.168 ms against 0.25 ms. The court's settings files were unchanged by the scripted runs.
- **The owner played it** and won (tick p95 0.174 ms, frame p95 1.93 ms, no skipped frame, every music start on its frame): "All good".
- Bar 2,984/2,994 (ten skips), 132/132 steps; every check, sample, `fdt-check`, the tour and `court-test` passed.

**M38 Step 9 is done (2026-11-11): `sandbox3d`'s yard.**
- **The yard** is at (70, 0, 0) (`sandbox3d:yard.main`):
  - a 32,258-triangle hillside whose `.fcol` carries its baked tree;
  - 2,048 stones, one in four the boulder's hull at a scale, drawn as one runtime mesh;
  - 64 kinematic posts moved by `moveBody` before the player;
  - the boulder, a `shape "hull"` import, with a ramp 20° from level.

  `scripts/m38/make_yard.py` writes the models. `walk.addCollisionMesh` now hands a baked tree to `physics3d`. **Y** goes to the yard, and the overlay's physics panel shows the walk world.
- **The tour's new stage** walks the middle lane, is pushed aside 0.658 m by a post, climbs the boulder and stands on its 20.0000° face. It never overlaps a stone or a post, and it sees 2,126 bodies and one baked mesh. **New pin `1052a9ae891b0d27`.** It replays byte for byte. Tilted, it matches within 15 mm a tick and 2 mm at the end (10.2 mm and 1.06 mm), since snapping and falling on a slope can split by a tick. Every older pin held.
- **Budgets from a relocated ReleaseSafe install on Metal (M5), p95 paced:**
  - the player's yard move: 0.215 ms, against 0.25 ms;
  - `addMesh` of the hillside: 1.03 ms with its tree, 63 ms built;
  - the court's tick: 0.128 ms;
  - **the 64 posts' `moveBody`: 0.154 ms, over its 0.10 ms line.** `moveBody` checks every character in the world, not the broadphase's near ones. That is M100's line, as Step 12's roadmap list already says.
- Ten guards verified by mutation. Bar 2,984/2,994 (ten skips), 132/132 steps, three new tests. Every check, sample, `fdt-check`, both tours, `court-test` and `distribution-test` passed.

**M38 Step 8 is done (2026-11-11): the physics panel.**
- **`debug` is granted `physics3d`,** for `physics3d.Report` alone; `physics2d` stays out.
- **`debug.Sources.physics`** is a `?*const physics3d.Report` a game fills. The eighth built-in panel, `physics`, prints what the world holds (bodies, characters, meshes, triangles, baked meshes, hulls, faces, the broadphase's nodes and height), each query kind asked by `QueryKind`'s own name, the work they did and the closed-form/GJK split, refits and the game's move p95. With no report it says so. It is numbers only, with no write path.
- Seven guards verified by mutation. Bar 2,981/2,991 (ten skips), 132/132 steps, four new tests; every check, sample, `fdt-check`, the tour and `court-test` passed, and no pin moved.

**M38 Step 7 is done (2026-11-11): `author` bakes the tree and compiles a hull.**
- **`author` is granted `physics3d`.** A derived or proxy collision mesh of 1,024 triangles or more (`gltf.translate.collision_tree_threshold`) is written as `.fcol` version 3 with the tree `physics3d.mesh.buildTree` builds, converted to the file's node. One under it keeps its version 1 or 2 bytes, and every existing mesh is under it, so no file moved.
- **`shape "hull"`** compiles a `foundry:collision_import` into the `foundry:collision_hull` of its ID and a `hull0.fhul`. The hull is the corners of every vertex its triangles use, found by the new `physics3d.hull.cornersOf`. It is refused, by record, with more than 256 corners (with the count), when flat or under 1 mm³ (what `World.addHull` would refuse), and with `surfaces`. A model naming a hull as its collision is refused as a hull.
- A comptime check fails the build if `.fhul`'s point limits or `.fcol`'s leaf size disagree with `physics3d`'s. `docs/modding/content-mods.md` gains baked trees and hull imports.
- Twelve guards verified by mutation. Bar 2,977/2,987 (ten skips), 132/132 steps, three new tests; every check, sample, `fdt-check`, the tour and `court-test` passed, and no pin moved. `distribution-test` and the court's macOS staging passed too.

**M38 Step 6 is done (2026-11-10): the records.**
- **`.fcol` version 3** appends a tree to version 2's layout: a node count, 32-byte `asset.collision_mesh.TreeNode`s (`min`, `max`, `link`, `count`) and the order. It is written only when `writeWith` is given a tree; every other mesh keeps its version 1 or 2 bytes. `CollisionMesh.tree()` is null for older versions. `asset` checks what it can without memory, and `physics3d.validateTree` the rest. The file's node is not `physics3d.mesh.Node`, so `author` (Step 7) and the samples (Step 9) convert it.
- **`foundry:collision_hull`** is a new asset kind, derived from `.fhul`: version 1 holds 4 to 256 points and their bounds, no faces. `asset.collision_hull` reads and writes it, and `collisionHullLoader` loads an `asset.CollisionHull`.
- **`foundry:collision_import` version 2** has `shape`, `mesh` by default. Version 1 reads as a mesh. `author` refuses an unknown shape by name, and refuses `hull` until Step 7 compiles it, so a hull import is never compiled as a mesh.
- Fifteen guards verified by mutation. Bar 2,974/2,984 (ten skips), 132/132 steps, ten new tests; every check, sample, `fdt-check`, the tour and `court-test` passed, and no pin moved. `distribution-test` and the court's macOS staging passed too.

**M38 Step 5 is done (2026-11-10): closed-form pairs. The walking pins moved, once.**
- `physics3d/pairs.zig` measures a point and a segment against a triangle in closed form, and answers a ray against a triangle in one step. `narrow.separation` and `narrow.cast` use them for a sphere, a capsule and a ray against a triangle. Cores that meet, boxes, hulls and every other pair stay on GJK and EPA. `narrow.separationGeneral` and `castGeneral` are GJK for any pair, the tests' reference.
- Every character move in the tour and in the court, sandbox, ABI and integration tests, 150,653 of them, was compared with its GJK run tick by tick. All are within 0.12 mm, against a 1 mm band, but for one explained stretch in the court's footsteps test, which walks the player along a seam of the navigation mesh.
- **New pins:** the player's `b85b52c97d259db4` (was `cb99ccfcf2b6d6c3`), the corner's `e2992f93e5323345` (was `832fe43a3a82db13`), the court's win `4cea12a2d26686ba`, caught `448a83a95a46f1af`, fell `489ec244f5946487` and soundtrack `38ee55e6ad5b65da`. The walker's, the pacer's three and the strafer's held. The old values are in the Resolution.
- On the Mac, unpaced, a move fell from 0.0118 to 0.0068 ms with 12 bodies and from 0.030 to 0.0173 ms with 2,114.
- Found on the way: GJK's ray cast missed real crossings, about one in five hundred near the origin and most of them 1.5 km out. The closed form does not.
- Sharpened: the routines work in f64 between f32 values; a ray near an edge, a corner or the plane, or starting on the triangle, goes to the general cast; a seam tie rule was tried and taken out, so `World`'s choice among hits is unchanged.
- Fourteen guards verified by mutation. Bar 2,964/2,974 (ten skips), 132/132 steps, eleven new tests; every check, sample and `fdt-check` passed.

**M38 Step 4 is done (2026-11-10): hull faces.**
- `physics3d/hull.zig` finds a hull's faces from its points: `faces` returns each face's plane, and `reduce` returns the points that are corners, for `author` at Step 7. `addHull` keeps the faces beside the points, which stay as given, and `World.hullFaces` lends them.
- A hit on a hull reports the face its contact lies on, and a character at a hull's rim stands on its top. A slab as a hull and as a box agree at fifteen places across the rim.
- No distance, cast or depth changed, and **no pin moved, the corner's `832fe43a3a82db13` included.**
- Sharpened: the hull is built exactly first and its triangles gathered into faces after, because one pass with a tolerance cut corners off hulls whose points sat at the tolerance; `surfaceNormal` takes the contact's point; a hull too flat for faces is still accepted and has none.
- `addHull` costs 0.002 ms at 8 points and about 1 ms at 256 on a sphere.
- Seventeen guards verified by mutation. Bar 2,953/2,963 (ten skips), 132/132 steps, thirteen new tests; every check, sample and `fdt-check` passed.

**M38 Step 3 is done (2026-11-10): a tree from outside.**
- `mesh.Attributes.tree` hands a mesh its tree. `Mesh.initWith` checks it, copies it and builds nothing. A wrong tree refuses the mesh as `InvalidMesh` and is never rebuilt.
- `mesh.validateTree` checks a tree in one pass and names why and where it fails, by one of twelve `TreeFault`s. `mesh.buildTree` returns the tree `Mesh.init` builds, for `author` at Step 7. `Report.meshes_baked` is filled.
- A chain-shaped valid tree at the depth limit of 31 gives the built tree's answers byte for byte over 1,200 queries.
- On the Mac, unpaced, the 32,768-triangle hillside loads with its tree in 0.28 ms, where building took 60 ms. Validation alone is 1.4 ms at 262,144 triangles, less than ADR-0077 guessed.
- Sharpened: `validateTree` takes an allocator for a bit a triangle; a leaf of zero is refused as a node out of preorder; `Mesh.node_count` is gone.
- Thirteen guards verified by mutation. Bar 2,940/2,950 (ten skips), 132/132 steps, nine new tests; every check, sample and `fdt-check` passed. No pin moved.

**M38 Step 2 is done (2026-11-10): the broadphase.**
- `physics3d/broadphase.zig` is a balanced bounding-volume tree over bodies. Every query takes its bodies from it, sorted by handle index, and tests each as the scan did. `World.place` is the one writer of a pose, and every setter that changes bounds refits.
- Two worlds given the same 2,400 bodies, changes, queries and character moves, one through the tree and one by scan, answer equally bit for bit. Every pin holds: the player's, the walker's, the pacer's three, the corner's and the court's four.
- On the Mac, unpaced, a move among 2,114 bodies fell from 0.357 ms to 0.030 ms, and it tests 16 bodies' bounds where the scan tested 17,931. A move among 12 bodies is unchanged.
- Sharpened: a walk past the tree's stack falls back to the scan and never panics; the equivalence test runs 48 rounds, not 200, which took 86 s in Debug.
- Eight guards verified by mutation. Bar 2,931/2,941 (ten skips), 132/132 steps, eight new tests; every check, sample and `fdt-check` passed.

**M38 Step 1 is done (2026-11-10): the `Report`, and the measurements.**
- The owner's request for Step 1 accepted §17. ADR-0077 and ADR-0078 are Accepted and in `CLAUDE.md` §4.1.
- `physics3d.Report`, `Counters` and `QueryKind`; `World.report()` and `World.takeCounters()`. Queries count themselves by kind, with bodies visited and tested, triangles and pairs. The fields later steps fill are present and zero.
- Measured on the Mac, ReleaseSafe, unpaced, in a yard-shaped world from a scratch harness:
  - a move with 2,114 bodies under the scan: median 0.357 ms, over M23's 0.25 ms, 93% of it the scan;
  - a move with 12 bodies: 0.012 ms, about 70% of it GJK on triangles;
  - `addMesh`: 1.9 ms at 1,024 triangles, 4.7 ms at 4,096, 60.5 ms at 32,768, 737 ms at 262,144.
- **The bake threshold moved from 4,096 to 1,024 triangles,** the one move §17's choice 1 allows. The samples' collision meshes hold 24 to 132 triangles, so none gains a tree. The hillside's size stands.
- Four guards verified by mutation. Bar 2,923/2,933 (ten skips), 132/132 steps, five new tests; every check, sample and `fdt-check` passed. No pin moved.

**M38's design (2026-11-10):**
- `physics3d` gains a balanced bounding-volume tree over bodies whose candidates are sorted by handle, so no answer changes; a mesh tree accepted from outside and validated in linear time; and a `Report` (ADR-0077).
- `.fcol` v3 carries the tree, baked by `author` at 4,096 triangles and above, so existing files keep their bytes. `author` and `debug` are each granted `physics3d`, the owner's decisions in §17.
- Hulls gain faces and become content, `foundry:collision_hull`. A ray, a sphere and a capsule meet a triangle by closed-form routines (ADR-0078). **Every walking pin and the court's four digests move once, at Step 5,** after each tour stays within 1 mm of its GJK run.
- The sandbox gains a yard: 2,048 stones and 64 movers on a baked hillside of about 32,000 triangles, and a hull boulder. The overlay gains a physics panel. The owner plays the court at Step 10.
- Twelve steps, the PC at Step 11.

**M37 Step 10 is done (2026-11-09): M37 closed.**
- `CLAUDE.md` §4.1, §4.3 and §9, the roadmap (M37 complete, M48 gains M37's surface), the design index, the README and ADR-0075/0076 say implemented.
- Dated notes resolve `collision3d.md` §15's eight rows, ADR-0051's pushing line, ADR-0057's rigid-pose line, `agents.md` §14's moving-mesh row, and this design's §3, §7, §11 and §12.
- `docs/modding/content-mods.md` §9 gains surfaces, one-sided faces, proxies and the order a game runs a world in. `AGENTS.md`'s costs gain M37's readings; the bar is unchanged.
- The PC's `src\Foundry-m37` and `m37` are removed by exact name. Only documents changed after Step 8, so the code's bar stands at 2,918/2,928 (ten skips), 132/132 steps.

**M37 Step 9 is done (2026-11-09): Windows/Vulkan on the owner's PC (i3-10105F, Arc A750).**
- From a fresh clone at `a7ec9c8`, at `-j2` and below normal:
  - null 2,897/2,916 (19 skips), 128/128 steps;
  - Vulkan 3,178/3,208 (30 skips), 232/232 steps;
  - ReleaseSafe pin suites 714/714.
- On x86_64 the corner's `832fe43a3a82db13`, the player's, walker's, pacer's, navigation and court pins hold.
- From a relocated, read-only ReleaseSafe install, windowed, 14 runs pass, five of them under synchronization validation with clean logs:
  - the tour, six times;
  - the tilted tour, twice, within 0.1 mm;
  - the court's three endings, eight runs, with footsteps by surface as on the Mac.
- p95 on the i3, all within budget except one:
  - move 0.090–0.114 ms (budget 0.25);
  - door sweep 0.008 ms (budget 0.05);
  - level `addMesh` 0.15–0.17 ms (budget 5);
  - court tick 0.125–0.215 ms (budget 0.25).
- The exception: the 80-frame `caught` ending read 0.250 and 0.273 ms, as M35 and M36 did there. It goes to M100.
- Scripts: `scripts/m37/windows.ps1`, `m37-setup.ps1`, `m37-launch.ps1`.

**M37 Step 8 is done (2026-11-09): the court's footsteps by surface.**
- The level's import maps `Paving` to `court:surface.paving` and `Stone` to `court:surface.stone`. Its collision is `.fcol` v2, with the same 132 triangles.
- `court:surface` records name a stride, a landing and the warden's footfall. Stone has three new sounds from `scripts/m37/make_court_steps.py`, and paving keeps M26's.
- Footstep and landing events carry the surface underfoot, the player's or the warden's. `sounds.zig` plays that surface's sound, and otherwise the sound set's. Stone is heard on the low wall's top.
- The four body digests hold every tick, and so do the navigation pins.
- From a relocated, read-only ReleaseSafe court on Metal, windowed, the paced p95s are within budget:
  - whole game tick: 0.153–0.176 ms (budget 0.25);
  - level `addMesh` with surfaces: 0.048–0.061 ms (budget 5).
- Five guards verified by mutation. Bar 2,918/2,928 (ten skips), 132/132 steps, one new test; every check, sample and `fdt-check` passed; the court was staged with `dist`.

**M37 Step 7 is done (2026-11-09): the sandbox's corner, and the tilted tour.**
- A corner at (−20, 0, 0), from `scripts/m37/make_corner.py` and `content/extras.fdt` (`extras.zig`):
  - stone ground, a metal platform and wall, and a one-sided wooden ledge, all in the walk's collision list as `.fcol` v2;
  - a lift, a turntable, a crate pushed at 0.5, and a door that stops where its sweep meets the player;
  - a dense rock that collides as its two-box proxy at scale 1.5, read from its model's `collision`.
- The walk copies surfaces and one-sided faces into `physics3d` (`addCollisionMesh`), jumps on space (`jump_speed`), turns with a turntable, and names the surface underfoot in the overlay and the log. **L** goes to the corner.
- Six tour stages follow M23's five (`corner_tour.zig`), pinned at `832fe43a3a82db13`. `FOUNDRY_SANDBOX3D_WALK=tilted` reruns both tours in a world turned 0.7 rad, matching every tick within 0.1 mm. Every older pin holds.
- From a relocated, read-only ReleaseSafe install on Metal, windowed, both modes pass. Paced p95: the player's move 0.231 ms (budget 0.25), the door's sweep 0.014 ms (budget 0.05).
- Nine guards verified by mutation. Bar 2,917/2,927 (ten skips), 132/132 steps, three new tests; every check, sample and `fdt-check` passed.

**M37 Step 6 is done (2026-11-09): surfaces, proxies, and a model that names its collision.**
- `foundry:model_import` v3 gains `surfaces` (material name to surface ID and one-sided flag) and `collision_mesh` (a proxy). Derived collision with a surface or a one-sided face is `.fcol` v2. Its table is in mapping order, each surface once, and each triangle takes its primitive's material. Plain derived collision is still v1, byte for byte.
- A model that derives collision names `<model>.collision`, and one that names a proxy names that. `foundry:collision_import` is compiled in the private import package into the `foundry:collision_mesh` of its own ID, at `<stem>/proxy0.fcol`. It never ships, and its materials need no NORMAL.
- Refusals each name their record: an unknown or repeated material, a surface that is no record, surfaces without collision, collision with a proxy, and a `collision_mesh` that is not one. Surface and proxy references are checked once the package is whole, dependencies included.
- One pin text updated: the M23 opt-in fixture's model text gains its `collision` line. Its `.fcol` hash holds, and no package or digest pin moved.
- Ten guards verified by mutation. Bar 2,914/2,924 (ten skips), 132/132 steps, three new tests; every check, sample and `fdt-check` passed.

**M37 Step 5 is done (2026-11-09): `.fcol` version 2 and the records.**
- `.fcol` v2 appends a surface table (at most 65,535 IDs) and a u32 per triangle (index or 0xFFFF, one-sided in bit 16). `read` takes v1 and v2, and refuses the cap, the length, an index past the table, reserved bits and an absent ID in the table. `writeWith` writes v2 only when there is something to add, so a plain mesh is still `write`'s v1, its hash pin held. `View` and `CollisionMesh` carry `surfaces` and `triangle_attributes`.
- `foundry:model` v3 gains an optional `collision`. `foundry:collision_import` v1 (`source`, `front`, `exclude`, `surfaces`) is registered through a new `schemas.build_only` list and named for the editor. Step 6 compiles it.
- Seven guards verified by mutation. No package pin moved.
- Bar 2,911/2,921 (ten skips), 132/132 steps, six new tests.

**M37 Step 4 is done (2026-11-09): moving platforms and pushing.**
- `World.moveBody` records a kinematic body's motion and serial. A rider is carried at its next move, swept with the carrier ignored, turned only by the twist about `up`, and reported as `carried` and `carried_yaw`. Other characters the body overlaps are moved by its motion through their controller, ignoring it, and are reported `crushed` if still inside. `setPose` cancels an owed carry.
- `Body.push` (kinematic only) and `CharacterConfig.push`: a slide pushes what it meets once a move, at the ratio, one level deep (`pushCast` and `moveBodyAlone` for bodies, `character.moveWith` with no carry or push for characters). `CharacterMove.pushed` reports it.
- Sharpened §7: `moveBody` leaves its riders to the carry, since pushing them as well moved a lift's rider twice.
- Nine guards verified by mutation. A 1,200-tick replay of a lift, a turntable, a swept door, a crate and four characters is byte-identical.
- Bar 2,905/2,915 (ten skips), 132/132 steps, fourteen new tests.

**M37 Step 3 is done (2026-11-09): surfaces and one-sided triangles.**
- `World.addMeshWith` takes `mesh.Attributes`: a table of up to 65,535 surface content IDs, a u16 index or `no_surface` per triangle, and a one-sided flag per triangle, all refused as `InvalidMesh` when malformed. `Body.surface` and `setSurface`. `Hit`, `RayHit`, `Contact`, `Overlap` and `Ground` report `surface`, the triangle's winning over its body's.
- A one-sided triangle is skipped by a shape whose origin is behind its plane, or that moves along its front; overlap, contacts and depenetration skip it from behind. A contact with one in front pushes out along its front, since a capsule half through a thin ledge otherwise hovered (§6 sharpened).
- A character jumps up through a one-sided ledge and lands on it; two-sided, it is a ceiling. Six guards verified by mutation.
- Bar 2,891/2,901 (ten skips), 132/132 steps, eight new tests.

**M37 Step 2 is done (2026-11-09): runtime scale and rotational sweeps.**
- `Body.scale` for mesh and hull bodies, 0.01–100 a side, refused as `InvalidShape` otherwise. It is applied in mesh candidates (unscaled space), in triangles, and in a hull's support through a new `Convex.scale`. One hull serves two sizes. `Vec3` gains `mul` and `div`.
- `World.shapeSweep`: conservative advancement with the turn bounded by π·√(1 − d²), no inverse trig, stopping a skin short. Its path is a chord, so a door is swept a tick at a time.
- Bar 2,883/2,893 (ten skips), 132/132 steps, seven new tests.

**M37 Step 1 is done (2026-11-09): the up axis.**
- `World.up` and `setUp` (refusing `InvalidUp` and `CharactersPresent`). The controller, `earliestPair`'s box faces and the capsule's pose all measure against it, with the rotation built without trigonometry.
- The tilted world, every controller scenario turned 0.7 rad, agrees to 5 mm, with flags differing on under 2% of ticks, where rounding breaks threshold ties. §3's 0.1 mm is corrected.
- The tilt found a GJK fault: a near-flat tetrahedron declared a capsule parallel to a turned triangle to be touching it from 0.78 m. It now counts as flat. No existing pin moved.
- Bar 2,876/2,886 (ten skips), 132/132 steps, three new tests.

**M37's design (2026-11-09):**
- `physics3d` gains an up axis per world, runtime scale for mesh and hull bodies, rotational sweeps by conservative advancement, surfaces and one-sided triangles, and moving platforms that carry and bounded pushing (ADR-0075).
- `.fcol` v2, `foundry:model` v3 naming its collision, and `foundry:collision_import` as the proxy producer (ADR-0076).
- The sandbox gains a corner with a lift, a turntable, a crate, a door, a one-way ledge and a scaled proxy rock, plus a tilted tour. The court's footsteps sound by surface. Every older pin and digest is to hold.
- Ten steps, the PC at Step 9.

**M36 is complete (2026-11-09, tag `m36`, not pushed)** ([`docs/design/animation-ik.md`](docs/design/animation-ik.md), ADR-0073, ADR-0074). Stop before M37's design, Character and collision extras. The owner played the court at Step 8. The i3's short `caught` ending reads 0.287 ms against 0.25, as M35's did, which is M100's. The PC and the Mac hold no M36 scratch.

**M36 Step 10 is done (2026-11-09): the close.**
- CLAUDE.md §4.1, §4.3 and §9, AGENTS.md's costs and Windows scripts, the roadmap's M36 and M48 lines, the design index, the README (now pointing to M37) and ADR-0073/0074 all name M36 complete.
- Dated notes resolve `animation-logic.md` §15, `animation3d.md` §14, `animation-states.md` §18, ADR-0071's blocked-body line, and this design's §9, §11, §12 and §13, wherever the Resolutions corrected them.
- `content-mods.md` §10 gains legs, gaze chains, blend spaces, axes and the order a game runs a figure in.
- Nothing outside documents changed after Step 9, so the bar stands at Step 8's: 2,873/2,883 (ten skips), 132/132 steps.

**M36 Step 9 is done (2026-11-09): Windows/Vulkan.**
- `scripts/m36/windows.ps1`, with `m36-setup.ps1` and `m36-launch.ps1`, ran on the Arc A750 and i3 from a fresh clone at `3dfe476` (M36 by bundle).
- Suites: null 2,852/2,871 (19 skips) 128/128; Vulkan 3,133/3,163 (30 skips) 232/232; ReleaseSafe pin suites 475/475, so the walker's walks, the strafer, the pacer and the court digests hold on x86_64.
- Both samples relocated, windowed, every validation log clean. The tour's pins equal the Mac's, K's crate blocks at (2.375, 0.800), and the three endings replay.
- The pacer's square is now checked by side, since PC load made 600 frames run 606–625 ticks.
- i3 p95: strafer 0.045–0.075 ms (0.10), skin 0.088–0.099, 32 animators 0.047–0.087, court tick 0.094–0.132, but `caught` 0.287 (0.25), as M35's short ending was, and that goes to M100.

**M36 Step 8 is done (2026-11-08): the warden's blend, feet and gaze.**
- `court:warden.machine` plays `move` (idle, stride and run by `speed`) and keeps the jump. At 1 m/s it is the stride alone at rate 1.67 (§13 corrected), half and half at 1.43, and the run from 1.86.
- Each tick after the move, `Warden.present` evaluates the pose, places the feet (two rays, locked) and turns the head to the player's eyes while it sees them. None of it reaches either hash.
- The four M35 body digests hold every tick.
- On the flat court each offset is exactly minus the 4–5 mm the controller holds the body up, so the offsets are not 0 as §13 said.
- Staged ReleaseSafe court on Metal: game tick p95 0.193–0.233 ms (budget 0.25), skin 0.067–0.071 ms.
- Bar 2,873/2,883 (ten skips), 132/132 steps, two new tests. `room` and `court` staged.
- The owner played the staged build: "Alls well".

**M36 Step 7 is done (2026-11-08): `sandbox3d`'s feet, strafer, gaze and block.**
- **The climber** places locked feet on the course through walk-world rays. Settled landings are exact, 2,105 of them, 25 on the steps, ramp and platform. 21 landings in two minutes come down while their offset still eases after an edge (§4's no-pop rule), missing by up to 12.6 cm. On the floor the feet take it down the crowd's 1.37 cm. `Feet.probes` now measures in world metres.
- **The strafer** (new `strafer.zig`) circles on `walk8`, its heading turning half a turn a lap against its path, so it sweeps every direction. §12's face-the-centre alternation only swept a quarter. Its feet are unlocked: a lock caught up at 6.8 m/s, against 2.1 m/s unlocked. On the floor its pose is the blend's bit for bit. Pin `27f549beaaf0e20b`.
- **Step 6's eight walks were regenerated** with a planted-foot gait, so `clip11`–`clip18` are re-pinned. Older bytes are unchanged.
- **The pacer** counts `blocked` in the saved parameter and turns at K's crate (`sandbox3d:pacer.block`). It looks at the camera within 3 m. Its pins did not move, since they hash the walk, not the save.
- **The relocated ReleaseSafe Metal tour** passes all three saves. With K, the pacer turns at the crate. The strafer's tick is 0.062–0.066 ms p95 against 0.10.
- Bar 2,871/2,881 (ten skips), 132/132 steps, eight new tests.

**M36 Step 6 is done (2026-11-08): the clips.**
- `scripts/m36/clips.py` appends eight walks to the walker, `walk.n` to `walk.nw`. That is one more than §11 said: each travels its place on a 3 × 3 grid of m/s, so `walk8`'s travel is its position everywhere. `stride` (0.6 m a lap) stays out of the grid.
- Both sets gain legs, the `head` aim and `move` (idle 0, stride 1.0, run 1.86, in `feet`), and the walker's gains `walk8`. The warden's model gains no clip.
- Every old clip, mesh and skeleton keeps its pin, and the walker's buffer keeps its first 29,800 bytes. `clip11`–`clip18` are pinned.
- §13's "rate 1 at 1 m/s" is wrong (it is 1.67). Step 8 corrects it.
- Bar 2,863/2,873 (ten skips), 132/132 steps, two new tests. `court` and `room` staged with `dist`.

**M36 Step 5 is done (2026-11-08): the scene's blend save, and the panel.**
- A save made mid-blend loads into a second world, and both continue byte for byte for 240 ticks. A save naming a blend a later rig lacks empties that channel and counts it lost. The animator is still 872 bytes.
- `anim.Report` rows show a blend's place, its lap and the clips it mixes there. `addFeet` and `addAim` add legs (offset, contact, lock), the pelvis's drop and gaze (weight, past its limit) to the figure's own row, never another's. `LegState.contact` keeps the contact for the panel.
- The debug panel prints all of it by name.
- Bar 2,861/2,871 (ten skips), 132/132 steps, six new tests.

**M36 Step 4 is done (2026-11-08): set v3 and machine v2 in `asset`.**
- `foundry:animation_set` v3 appends `legs`, `aims` and `blends`, and `foundry:animation_machine` v2 appends `axes`. `fpack` checks each as §6 and §8 list, with `InvalidPoint` named for a point that is not a finite number.
- `Rigs` builds a blend as an entry of the rig's clips, refusing `BlendNameCollision` against any model clip. It reads each leg's sole from the rest pose and every looping, non-additive clip's contacts after the rig validates. `start` may name a blend.
- A v2 set and a v1 machine build what they did.
- Bar 2,855/2,865 (ten skips), 132/132 steps, eleven new tests.

**M36 Step 3 is done (2026-11-07): feet and aims in `anim`.**
- `anim/feet.zig`: `Rig.legs` and `RigClip.contacts`, contacts read from a looping clip's foot heights by `deriveContacts`, and `Feet.probes` and `Feet.place`. The pelvis only drops, legs reach by `twoBone`, planted feet tilt by contact (0.5 rad at most), and locks release at 0.25 m and at contact's end.
- `anim/gaze.zig`: `Rig.aims` and `Aim.apply`. The gaze sweeps at 6 rad/s, fades over 0.3 s, and lets go past its limit.
- Flat ground, and a lock on a still foot, leave the pose bit for bit, and 1,200 ticks replay byte for byte.
- Bar 2,844/2,854 (ten skips), 132/132 steps.

**M36 Step 2 is done (2026-11-07): the two solvers.**
- `anim/ik.zig`: `twoBone` reaches a hip, a knee and a foot toward a model-space point, bending toward a pole, held between a 1 mm reach and straight less 0.1 mm. `aim` turns up to four joints by their shares toward a point, within a limit.
- No inverse trig runs. Weight 0 leaves a pose bit for bit, which the tests hold on keys that are unit only to an exporter's precision.
- Bar 2,835/2,845 (ten skips), 132/132 steps.

**M36 Step 1 is done (2026-11-07): blend spaces in `anim`.**
- `anim/blend.zig`: a blend is an entry of `Rig.clips` with `blend` set, a one-second lap with no tracks. It mixes up to four loops on a line or a full grid at one fraction, re-anchored each tick at the lap its place has.
- Its travel and `motionSpeed` are weighted by lap, and its events are its heaviest clip's, with ties going to the earlier point.
- `Machine.axes` binds blends to parameters. `Stack.evaluate` and `machine.evaluate` take three scratch poses, and `scene.animation.evaluate` asks for three times the joint count for a machine (Step 5's change, forced here).
- Bar 2,826/2,836 (ten skips), 132/132 steps. Every M35 pin is unchanged.

**M36's design (2026-11-07):** foot placement and look-at as corrections of an evaluated pose in `anim`, from targets the game finds with its own raycasts, never saved (ADR-0073); blend spaces in one and two axes, named and played like a clip, placed by a machine's parameters, with no saved shape changed (ADR-0074); set v3 and machine v2; the climber's feet, a new strafer, the pacer's gaze and block, and the warden's blend, feet and gaze. Ten steps. The pacer's three pins would move once, for its new `blocked` parameter.

**M35 is complete (2026-11-06, tag `m35`, pushed)** ([`docs/design/animation-states.md`](docs/design/animation-states.md), ADR-0072). Stop before M36's design, Animation logic III: foot placement, look-at and blend spaces. The owner never reported a play of Step 9's court build. The 32 animators miss on the M5's paced frame, and the i3's short court endings sit on the 0.25 ms line; both go to M100. The PC and the Mac hold no M35 scratch.

**M35 Step 11 is done (2026-11-06): the close.**
- Each dated note is in place: `animation-logic.md` §15, `animation3d.md` §14, ADR-0071's two revisits, ADR-0072, and §8, §10 and §14 of the design.
- CLAUDE.md §4.1, §4.3 and §9, AGENTS.md's costs, the roadmap's M35, M36 (blend spaces) and M48 lines, the design index and the README all name M35 complete.
- `content-mods.md` §10 gains masks, sync groups, additive clips, rises and machines, written from `pacer_back`.
- Nothing outside documents changed after Step 10's bar (2,813/2,823, ten skips, 132/132 steps).

**M35 Step 10 is done (2026-11-06): Windows/Vulkan.**
- `scripts/m35/windows.ps1`, from M34's, ran on the Arc A750 and the i3 from a fresh clone, with M35's commits by bundle. The owner asked for normal priority with the CPU check off, and dropped the soundtrack replay there (it replays on the Mac, and its digest passed in `court-test`).
- Null 2,791/2,811 (20 skips), 128/128 steps. Vulkan 3,072/3,103 (31 skips), 232/232. ReleaseSafe pin suites 423/423.
- `stage.zig`'s symlink test now skips where Windows refuses the link, as every other symlink test does. It had passed before only because the suite ran elevated.
- Every pin equals the Mac's on x86_64: the tour's three saves, with and without `pacer_quick`, the player's and the walker's. `pacer_back` mirrors the square. Each validation log is clean, and every court ending replayed every tick.
- The i3's p95: the 32 animators 0.039–0.065 ms (budget 0.10). The court's `win` 0.140–0.195 ms, its `caught` and `fell` 0.154–0.321 ms (budget 0.25). Skin 0.053–0.181 ms.
- Bar on the Mac 2,813/2,823 (ten skips), 132/132 steps.

**M35 Step 9 is done, pending the owner's play (2026-11-06): the warden on a machine.**
- `court:warden.machine` is §10's as written:
  - a body of idle, walk, run and a seeked jump;
  - arms on `upper`, weighted by `near`;
  - an additive breath, weighted by `winded`.
- The court sets `speed`, `link`, `link_t`, `near` and `winded` each tick. On the tick it lands, it keeps `link`, with `link_t` at 1.
- The warden's record loses `link_clips` and `cross_fade`, and gains `machine` and `reach_distance` (2.5 m). `noon` follows.
- `Game.bodyHash`'s digests, taken before the step, hold after it on all four scripts (`win` 2,441 ticks, `caught` 92, `fell` 185, `soundtrack` 42,023). So no route moved, and only footfalls changed.
- Relocated ReleaseSafe on Metal: all four scripts replay every tick, with no sound dropped. The court's tick reads 0.131 ms p95.
- Bar 2,813/2,823 (ten skips), 132/132 steps. `court` and `room` stage.


**M35 Step 8 is done (2026-11-06): the pacer on a machine.**
- `sandbox3d:pacer.machine` does what `pacer.zig` decided in M34. An additive `look` layer turns the head, and `pacer.zig` keeps only the body.
- With the head still, M34's pins hold: `47f67027ff3a12b0`, and `ef5c24337f5f2925` with `pacer_quick`.
- A save from M34's own code, `testdata/saves/pacer_m34.fsav`, is adopted at `ticks + 1` and continues to that pin.
- The tour proves three saves: mid-stride, mid-turn, and M34's.
- `pacer_back`, a content mod, mirrors the square with no code. It is pinned at `59632bcff2461113`.
- `pacer_quick` now restates the set's version 2 lists. The climber fits its ladder in two laps by `lapsFor`.
- Relocated ReleaseSafe on Metal passes every proof. The 32 animators read 0.17–0.23 ms p95, against 0.030 ms for `anim` alone in a tight loop.
- Bar 2,811/2,821 (ten skips), 132/132 steps. `court` and `room` stage.


**M35 Step 7 is done (2026-11-06): the clips.**
- `scripts/m35/clips.py` generates `run` (0.7 s, 1.3 m a lap), `reach` (the upper body only), and the additive `pant` and `look`. The walker and the warden append them after M34's seven, through M34's `build`.
- `clip0` to `clip6`, `mesh0` and `skeleton0` keep their bytes in both models, and the sample pins now cover all nine.
- Both sets are now version 2: an `upper` mask feathered at the waist, `stride` and `run` in `feet`, `pant` and `look` additive, and `climb` rising 0.3 m a lap. A rig test on each sample's compiled content holds this.
- Bar 2,807/2,817 (ten skips), 131/131 steps. `court` and `room` stage on macOS.


**M35 Step 6 is done (2026-11-06): layers in the panel.**
- `anim.Report` rows hold up to three layers and eight parameters. `Report.addStack` fills each layer's label, mode, mask, weight, state and ticks, its channels, and each parameter's next value. It also counts the tick's transitions, re-entries and dropped parameters.
- `Report.add` is unchanged for callers, and the panel prints a bare player exactly as M34 did. A missing label prints `?` or `layer <i>`, never a hash. The panel still has no write path.
- `scene.animation.advance` reports a figure that has a machine through `addStack`.
- Bar 2,805/2,815 (ten skips), 131/131 steps.


**M35 Step 5 is done (2026-11-06): `foundry:animator` version 2.**
- Fourteen fields are appended, each `since 2`: the players of layers 1 and 2, every layer's weight, target, state and ticks, eight parameters, and `machine`. A version 1 save loads with a base layer alone and carries on as M34's did.
- `anim.Stack` now holds `players[3]`, then `layers[3]`, then `params[8]`. A `Player` ends in padding, so the component's derived fields could not lie over Step 2's layout. No behaviour changed, and the replay pin holds.
- `derive` gains `component_since`. `RigSource` gains an optional machine lookup, which `rigSource` fills from `asset.Rigs`. `advance` runs an animator's machine. A machine that is gone leaves the animator whole and counted in `unresolved`. `stack(world, entity)` is the borrow. `evaluate` needs twice the joint count of scratch for a machine.
- A save mid-transition continues byte-identical. A save grows by 664 bytes an animator, not about 450 as the design estimated.
- Bar 2,802/2,812 (ten skips), 131/131 steps.


**M35 Step 4 is done (2026-11-06): the set's version 2 and `foundry:animation_machine`.**
- **A correction to §9, by I8:** version 2's `sync`, `additive` and `rises` are lists beside `clips`, not fields inside it. A field added inside a list item would have refused every version 1 package. `masks` joins them, and a version 1 set builds the rig it did.
- `foundry:animation_machine` is a new record. A condition is `{ param … }` or `{ quantity "laps" | "finished" … }` with exactly one of `at_least`, `below` or `is`. `fpack` refuses every one-record mistake, each by name.
- `Rigs.acquireMachine(set, machine)` builds a machine against the set's rig, holds that rig, and rebuilds it at `contentChanged` under the same handle. A machine compiled from text runs with no renderer.
- Bar 2,791/2,801 (ten skips), 131/131 steps.


**M35 Step 3 is done (2026-11-06): the machine.**
- `anim.Machine` is params, layers, states, transitions and conditions, validated against a rig with 33 refusals, each named.
- A tick puts the parameters in the machine's order by name, then for each layer: its target weight, at most one transition (`"*"` first), its rate from a parameter over the clip's motion speed, then a run or a seek.
- A layer with no state adopts the one its newest clip plays, so a save from before machines carries on.
- `laps` uses the pacer's own `ticks × dt ≥ v × duration`.
- The warden's three-layer machine replays byte-identically from parameters alone. Its pin has two values, by which `sin` the binary calls, as `tests.zig`'s does.
- Bar 2,777/2,787 (ten skips), 131/131 steps.


**M35 Step 2 is done (2026-11-06): layers, masks and additive poses.**
- `anim.Stack` is three layers, each a `Player` with a weight that fades toward a target. A layer's mode, mask and fade are a `Spec` the caller passes, and are never saved.
- A rig gains per-joint masks and additive clips with a reference pose. `fillMask` builds a mask from joints and their subtrees, in order, so a waist feathers.
- Events come from every weighted layer, base first. Motion comes from the base alone. A clip on the wrong kind of layer is emptied and counted.
- A stack of its base alone is its player, bit for bit, and an additive breath moves only the chest.
- Bar 2,762/2,772 (ten skips), 131/131 steps.


**M35 Step 1 is done (2026-11-06): backward, in step, and fitted.** The owner accepted §19 as written, including row 15, which puts blend spaces in M36's row at the close.
- A channel's speed runs from −16 to 16. A one-shot played backward starts at its end, events fire on the mirrored span, and travel reverses: a stride played backward retraces its path within 1e-5.
- `RigClip.sync` keeps clips of one group at one fraction through a fade, with the newest leading. A group on a one-shot is refused.
- `seekLaps` fits a looping clip over n laps, as one lap n times as long, so `seek` is unchanged. `Rig.lapsFor` divides a height by a clip's `rise`.
- Every M34 pin holds. Two M34 tests changed with the contract, because a negative speed and anchor are now valid.
- Bar 2,747/2,757 (ten skips), 131/131 steps.


**M35's design is proposed (2026-11-06): Animation logic II.** Eleven steps. A clip can play backward, clips of different lengths stay in step through a sync group, and a seek is fitted over laps. `anim.Stack` holds three layers, each a `Player`, with per-joint masks and additive poses. `anim.Machine` runs states and transitions from up to eight saved parameters. `foundry:animation_machine` is a new record that the figure names, and the set does not. `foundry:animation_set` and `foundry:animator` move to version 2 by appending fields, so v1 sets and saves still load. The pacer and the warden move onto machines: the pacer's pins must hold and the court's digests must, while the warden walks, runs, reaches and pants. §19 row 15 asks whether blend spaces go to M36.


**M34 is complete (2026-11-06, tag `m34`): Animation logic I.** Playback is `anim.Player`, a value `foundry:animator` saves with a world. `foundry:animation_set` says what a clip means, root motion is a wish, and events are IDs on the tick. The pacer saves in mid-stride, the warden steps, jumps and lands on its clips, and the owner played it. It runs on Metal and on Windows/Vulkan with every pin equal.
- The close fixed the Debug court's reload crash (`hud.zig:122`): its text and theme are read again at the content seam.
- CLAUDE.md §4.3 now matches the build for `anim`, `asset`, `scene` and `debug`. `content-mods.md` gains §10, Skeletal animation.
- Bar 2,731/2,741 (ten skips), 131/131 steps. `court` and `room` stage on macOS.


**M34 Step 10 is done (2026-11-06): Windows/Vulkan.**
- On the Arc A750 and the i3: null 2,710/2,729 (19 skips), Vulkan 2,991/3,021 (30 skips), and the ReleaseSafe pin suites 347/347.
- Every pin holds on x86_64, unchanged: the player's, the walker's `655e865f98779129` and the pacer's two. Both samples run relocated, read-only, under validation and off, and every court ending replays.
- §13's budgets, i3 p95: one walker 0.007 ms, one skin 0.107 ms, 32 animators 0.027 ms, the court's tick 0.192 ms. The 32-animator run is new, as `FOUNDRY_SANDBOX3D_ANIMATORS=32`, because nothing measured it.
- Bar 2,731/2,741 (ten skips), 131/131 steps.


**M34 Step 9 is done (2026-10-31; played by the owner 2026-11-05): a clip on a link.**
- The warden plays a clip for each kind of link, put at `link_t` on each tick, so a jump of any length fits its arc. It lands with a `court:event.land`, heard where it is.
- `sandbox3d`'s first climber is a walker figure that plays `drop` and `climb` by the same rule, so all three link kinds run in a sample. A figure changes nothing about where a pawn goes.
- `win`, `caught` and `fell` keep their digests, and every replay and pin holds, on a relocated ReleaseSafe install on Metal too.
- Bar 2,731/2,741 (ten skips), 131/131 steps. `court` and `room` stage on macOS.
- The owner played it: the warden's 8 steps a second in a chase stay, a balance factor doing its job. The orrery's crates pass through figures because they are not solid; moving solid bodies are M37's.


**M34 Step 8 is done (2026-10-31): the warden's stride and footfalls.**
- The warden plays through `anim.Player`, with `stride`'s rate set each tick so its feet match its body at 1.0 and 2.4 m/s. `warden_step` now comes from events, and the distance count is gone.
- `win`, `caught` and `fell` keep every tick, compared by a digest against the code before this step. Scripted runs replay, drop no sound, and the music is clean.
- The warden now steps three times as often, 8 a second in a chase. Whether that sounds right is for the owner at Step 9.
- The court has a content seam. `Game.contentChanged` is proved by a real reload, and the lines in `main.zig` are not.
- **Open, not fixed:** a package changed under a Debug court crashes it, at `hud.zig:122`, because `Text` borrows from the store. It predates M34 and has no milestone yet.
- Bar 2,726/2,736 (ten skips), 131/131 steps. `court` and `room` stage on macOS.


**M34 Step 7 is done (2026-10-31): the pacer.**
- `sandbox3d`'s first skinned entity walks a 0.9 m square whose speed and corners come from its clips, through a controller, and it closes within 1 mm. The panel reports it.
- A side is timed against the clip as authored, because a lap covers the same ground at any speed. So `pacer_quick`, which only restates `sandbox3d:walker.set`, doubles the square with no code.
- The tour saves in mid-stride and a fresh world matches the run to the bit for 600 ticks. It passes from a relocated ReleaseSafe install on Metal, with and without the mod. A save is 3,675 bytes.
- The walker's `655e865f98779129` holds on windowed Metal too, which closes Step 6's open item. The player's pin did not move.
- Bar 2,720/2,730 (ten skips), 131/131 steps. `court` and `room` stage on macOS.


**M34 Step 6 is done (2026-10-31): the clips, and the walker on `Player`.**
- `scripts/m34/clips.py` adds `stride`, `turn`, `jump`, `drop` and `climb` to the walker and the warden. What `idle`, `walk`, the mesh and the skeleton compile to is byte-identical, and pins keep it so.
- The walker plays through `anim.Player` and `asset.Rigs`. Its poses stay within 2.4e-6 of M24's formula on all 2,100 ticks.
- Its replay pin moved once, to `655e865f98779129`, because time is now `f64`. The second pin was already stale, so there is one. The player's `cb99ccfcf2b6d6c3` did not move.
- A rig borrows keys, so a tick must not run between a reload and `Rigs.contentChanged`. **R** in the sandbox could do that, and the sample now checks after its keys. This seam was proved by a live headless run, not a test. Step 8 owes the court the same check.
- Bar 2,714/2,724 (ten skips), 130/130 steps. `court` and `room` stage on macOS.


**M34 Step 5 is done (2026-10-31): the animation panel.**
- The overlay's seventh panel prints an `anim.Report`: players, each one's channels, this tick's events and move, and warnings for dropped events and emptied channels. With no report it says so.
- `Sources.animation` is a const pointer to a value with no pointers in it, and a test holds that, so the panel has no write path.
- `debug` is granted `anim`, and `zig build debug-test` is a new focused target.
- Bar 2,711/2,721 (ten skips), 130/130 steps.


**M34 Step 4 is done (2026-10-31): `foundry:animator`, saved with a world.**
- `foundry:animator` is `anim.Player` under an engine name, and `foundry:root_motion` is this tick's move, derived and unsaved. A world opts in with `enableAnimation`, and `scene` is granted `anim`, not `asset`.
- A world saved mid-stride and loaded continues byte-identical in pose, motion and events to the world that was not saved. A save holds no pose and needed no format change.
- An animator whose set is gone stays, unadvanced and counted, and resumes if it returns. A save with a bad value is refused whole, and a raw write is repaired.
- Bar 2,702/2,712 (ten skips), 130/130 steps.


**M34 Step 3 is done (2026-10-31): `foundry:animation_set` and `asset.Rigs`.**
- A hand-written record says what each clip means. `fpack` refuses what one record can show, and `Rigs` what depends on other records, each by name.
- `asset` is granted `anim`, so a rig is built with no renderer. `rigs-test` has none in its imports.
- A reload keeps handles. A rig that stops building answers null and mends under the same handle. A later package's override wins with no asset restated.
- Bar 2,688/2,698 (ten skips), 130/130 steps.


**M34 Step 2 is done (2026-10-31): events and root motion.**
- Events fire once each, at any tick rate, from the newest clip only, in time order. Overflow is counted. `seek` fires what it crosses going forward.
- A motion clip's root joint loses its X, Z and yaw from the pose, keeps its height, and reports them as a move in the body's own frame. A clip that turns as it walks keeps to its track.
- `Rig.motionSpeed` reads a clip's ground speed, for a body moved by other means. `anim.Report` is ready for the panel.
- Replay byte-identical, one pin on all four builds. `anim-test` is 71/71.
- Bar 2,673/2,683 (ten skips), 128/128 steps.


**M34 Step 1 is done (2026-10-31): `anim.Player` and `anim.Rig`.**
- A player holds four channels and reads no clock. It cross-fades through interrupted requests, reverses mid-fade, and holds a one-shot at its end. Nothing it holds can make it assert: bad state is emptied and counted.
- Time is `f64`, so a day-long run still resolves a tick. It agrees with M24's formula within 1e-4 over a walker's 2,100 ticks. The walker's pins move at Step 6, not here.
- The replay is byte-identical. `anim-test` is 41/41 in Debug and ReleaseSafe, on arm64 and under Rosetta.
- Bar 2,643/2,653 (ten skips), 128/128 steps.

**M33 Step 12 is done (2026-10-31): the close.**
- ADR-0070 is implemented, and `CLAUDE.md` §4.1, §4.3 and §9 say so. `debug` is granted `nav`.
- `playable3d.md`, `navigation.md`, the roadmap's M34, M48, M60 and M100 lines, the design index, the README and `AGENTS.md` are brought up to date. `content-mods.md` gains a navigation section, and the later sections renumber.
- Two figures found at Step 11 go to M60 in §15: the crate's ~5 ms request on the i3, and a reload's landmark upload.
- Bar 2,621/2,631 (ten skips), 128/128 steps.

**M33 Step 11 is done (2026-10-31): Windows/Vulkan on the Arc A750.**
- All three pins hold on Windows, unchanged. Both samples ran from a relocated, read-only ReleaseSafe install, with `win`, `caught` and `fell` replaying exactly, `marsh` taking the drop away, and validation clean.
- On the i3: a court path 3.4–5.2 us, a 32-agent crowd step 0.026 ms, a chase tick 0.047 ms, the court's mesh 14–17 ms. All well inside budget.
- The worst frame in any running rebuild is 11.2 ms. Load and reload frames can pass 16.67 ms, but those are the sample's first frame and M28's landmark upload, and navigation takes about 1 ms of them at most. A new log line shows this.
- Not explained: on the frame the crate asks for a rebuild, `navigation.pump` takes about 5 ms on the i3, against 0.2 ms on the M5. It stays inside the frame.
- The owner played the chase on the Mac, so criterion 8 is met, with no tuning.
- Windows null 2,600/2,619 (19 skips), Vulkan 2,881/2,911 (30 skips), release 260/260. Mac bar 2,621/2,631 (ten skips), 128/128 steps.

**M33 Step 10 is done (2026-10-31): the warden sees and chases.**
- It sees within 7 m and 0.6 rad of the way it faces, over the low wall and not through the shut gate. Seen, it runs at 2.4 m/s against the player's 3, jumps the gap and the wall by links, and follows through the open gate. Out of sight it goes to where it last saw the player, then back to its patrol.
- All four numbers are content. The scripts are re-laid with a `watch` step, which waits for the warden and not a clock. `caught_detail` changes.
- `win`, `caught`, `fell` and the 42,023-tick soundtrack run all replay exactly. `noon` needed no change.
- On the M5: a path 0.8 us, a whole chase tick 0.015 ms. Metal validation clean. `dist -Dapp=court` stages.
- Bar 2,621/2,631 (ten skips), 128/128 steps.

**M33 Step 9 is done (2026-10-30): the warden walks the mesh.**
- The patrol is a `nav.Crowd` agent: the crowd gives a wish, the warden's controller moves with gravity, and `place` reports it. No script's route moved.
- A mesh reaches a tick as `Intent.navigation`, and the game and its replay share one `nav.Meshes`. Play waits for the first mesh.
- The gate is a source. Shut, the exit is its own island (17 polygons); open, it joins (19). The second mesh is built when the gate rests, and reused at later openings. Restart goes back to generation 1 with no build.
- Replay matches whether the open mesh lands 1 tick or 37 ticks after the gate rests.
- From a relocated ReleaseSafe install on Metal, `win`, `caught` and `fell` end and replay exactly, validation clean. `dist -Dapp=court` stages.
- Bar 2,613/2,622 (nine skips), 128/128 steps.

**M33 Step 8 is done (2026-10-30): the `sandbox3d` crowd, proved on the Mac.**
- Sixteen pawns circulate on the mesh, keep off the mud by a dry lane, and go another way when **M** slides a crate into it. One climber uses the drop and the ladder. A blocked pawn takes its next corner.
- `marsh`, a content mod, changes the route and takes the drop away, with no code. `plinth` still cuts the mesh.
- `sandbox3d/nav.zig` now runs on `nav.Meshes`. A run replays exactly from its recorded adoptions.
- The windowed runs found what the tests had not: 182 rebuilds in 900 frames, since a build is faster than a frame. The crate now asks for one when it comes to rest, which makes four.
- Narrower than two pawns, walls press them together: closest 0.235 m against a 0.25 m bound, at one spot. Recorded as a limit.
- From a relocated ReleaseSafe install on Metal: validation clean, the worst frame after a rebuild 3.3 ms. The load frame is startup: 20–31 ms shown, 20–22 ms with `NAV=off`.
- Bar 2,605/2,614 (nine skips), 128/128 steps.

**M33 Step 7 is done (2026-10-30): the view and the panel.**
- `nav.debugView` tints areas and draws links as arcs. `nav.debugAgents` draws each agent's path and goal, red when blocked.
- `nav.Report` is a plain value read from a mesh, its generations and a crowd. `nav` reads no clock, so a game fills in the times.
- `debug` gains a sixth built-in panel, `navigation`, and is granted `nav`, and `Sources.navigation` carries the report. All three releases stage.
- Bar 2,599/2,608 (nine skips), 127/127 steps.

**M33 Step 6 is done (2026-10-30): running obstacles and adoption.**
- `nav.boxSource` makes a running obstacle an ordinary source, and gives the same mesh as a static box to the byte, overhead and under the floor included.
- `nav.Meshes` runs one rebuild at a time, coalesces changes, and numbers arrivals as generations. It does not touch a crowd.
- The proof: a run adopting a mesh on the tick it arrived replays exactly from the recorded input, under `immediate`, `Manual` forward and `Manual` held. Forced to one tick, all three give identical bytes. The real pool's mesh equals a direct build.
- `Crowd.setMesh` must drop every corridor, and a test now crashes if it does not.
- Bar 2,591/2,600 (nine skips), 127/127 steps.

**M33 Step 5 is done (2026-10-30): ORCA, the crowd's pin and its budget.**
- `nav/avoidance.zig` is ORCA from the paper, with no RNG and no trig. `Crowd.step` prefers, avoids from last tick's velocities, then applies them together, so a slot's number changes nothing.
- Crossing, head-on, a ring of 32 and a 2 m gap both ways all arrive, with no two agents nearer than 0.55 m on any tick.
- Agents sent to one point cannot all arrive, and a gap one wide jams a large crowd. Both are a game's to manage, and both are recorded.
- The crowd's pin is `9298260793551547065`, equal in Debug, ReleaseSafe and x86_64.
- On the M5, 32 agents take 0.011 ms a tick against 1 ms.
- Bar 2,580/2,589 (nine skips), 127/127 steps.

**M33 Step 4 is done (2026-10-30): `nav.Crowd`, the corridor and links, without avoidance.**
- A crowd is a value a game ticks: `step` gives each agent a wish, the game moves the body, and `place` reports it. A game with no bodies skips `place`.
- An agent keeps a corridor, searches only when its target leaves it, and shares a budget of searches a tick. It crosses jumps, drops and ladders on curves of plain arithmetic.
- Found by the tests: a body that lags its wish lands in the polygon just left, so `place` moves the corridor's head backward too.
- A rebuild re-paths 33 agents at 8 searches a tick, and one mid-jump lands first.
- Bar 2,563/2,571 (eight skips), 127/127 steps.

**M33 Step 3 is done (2026-10-30): search and string pulling.**
- `nav.Query` is A* over polygons with links as edges and allocates once, at `init`. `nav.Filter` scales or excludes areas and kinds of link. A goal it cannot reach answers a partial path.
- `nav.corners` is the funnel, bounded so that a tick always ends.
- 2,000 seeded paths on `yard` stay on the mesh, with a worst of 1.144 times a voxel reference against 1.25.
- On the M5, in ReleaseSafe, a path with its corners has a p95 of 3.5 µs, and `locate` 0.4 µs, so `locate` stays a scan.
- Bar 2,545/2,553 (eight skips), 127/127 steps.

**M33 Step 2 is done (2026-10-30): areas and links in the build.**
- `poly.buildWith` marks areas after erosion and attaches links after detail. `Build.startWith` carries the same features to the pool. With no features both are M32's calls, to the byte.
- `Polygon.area`, `Mesh.links` with its tables, `costs`, `islands` and `links_unattached`.
- A correction to the design: area borders are simplified like walls, or a patch inside a floor collapses. A 1 m² volume came out as 0.5 m² until they were.
- M32's pin holds. The course with an area and two links is pinned at `14748995640725302437`, equal in Debug, ReleaseSafe and x86_64.
- Bar 2,533/2,540 (seven skips), 127/127 steps.

**M33 Step 1 is done (2026-10-30): the version 2 record and `foundry:nav_area`.**
- `foundry:nav_mesh` v2 adds `volumes` and `links`; a v1 package reads unchanged through the store.
- `foundry:nav_area` v1 has one field, `cost`. `resolveAreas` turns a recipe's areas into costs at load, and a mod may supply one.
- `nav/features.zig` holds `nav`'s half of the rules, and `engine/tests/nav_mesh.zig` holds the two modules in step. Nothing builds with it yet.
- A recipe may name eight areas, so a mesh has nine indices, with 0 as unmarked floor.
- Bar 2,520/2,527 (seven skips), 127/127 steps.
- The Mac now has Xcode 27.2, so `-Drhi=metal` needed `xcodebuild -downloadComponent MetalToolchain` (`AGENTS.md` §4).

**M33's design in brief (2026-10-30).** Twelve steps: `nav` gains A* and the funnel, `nav.Crowd` with ORCA avoidance, and areas and off-mesh links through `foundry:nav_mesh` v2 and `foundry:nav_area`. A running obstacle is a source in a whole rebuild, and a rebuilt mesh reaches a tick only as a recorded input, per ADR-0061's decision 4. The court's warden sees and chases, which changes how the court plays, and the owner's play is an exit criterion. `sandbox3d` gains a crowd of sixteen pawns and the `marsh` mod. No ABI change.

**M32 Step 9 is done (2026-10-29): M32 closed.**
- `playable3d.md`'s warden rows now give the mesh to M32 and the chase to M33.
- The roadmap's intent lines for M33, M48, M60, M63 and M66 gain navigation.md §13's items.
- `CLAUDE.md` records `nav` at L1 on `core` (§4.3), in both samples' grants, in §4.5's tree, and M32 in §9. ADR-0069 records its implementation.
- `AGENTS.md` gains the optimized `nav-test sandbox3d-test court-test` measurement.
- The PC and the Mac were packed up. Only documents changed, so the bar was not rerun after Steps 7 and 8.

**M32 in one paragraph.** A new L1 module `nav`, on `core` alone, builds navigation meshes from copied collision triangles by the Recast voxel method, reimplemented in Zig:
- the mesh is rasterised, filtered, eroded by the agent's radius, cut into watershed regions, traced into contours and made into convex polygons;
- each polygon has neighbour links and a detail surface, and `locate` finds the polygon under a point.

`foundry:nav_mesh` is a recipe that the background pool builds at load from the merged content, so a mod's change is never stale. `sandbox3d` draws its mesh, `plinth` cuts it and `stout` narrows it. The court builds the warden's mesh and proves its islands. The course pin and every mesh agree on Metal and Windows/Vulkan. The court's mesh builds in 5.66 ms on the M5 and 14.36 ms on the i3. There is no ABI change.

**M32 Step 8 is done (2026-10-29): navigation on Windows/Vulkan, on the Arc A750.**
- Cloned at `m31` plus a git bundle of M32's commits; harness `scripts/m32/windows.ps1` (suites over SSH, samples from a scheduled task). No engine code changed.
- Suites: null 2,489/2,505 (16 skipped); Vulkan 2,770/2,797 (27 skipped); ReleaseSafe `nav-test sandbox3d-test court-test` 159/159.
- Criterion 4: the course pin `14865720887737603270` is equal to the Mac's. Every sample mesh has the Mac's polygon and detail counts (25, 30, 10; the court 19).
- Criterion 5: on the i3, the court's mesh builds in 14.36 ms and the sandbox's in 2.07 ms, against 150 ms. After a cold first launch (246.8 ms), no load or reload frame was over 16.67 ms. The court's 83–89 ms load frame is its startup, the same with `NAV=off`. On the main thread, the request costs up to 0.66 ms and the pump up to 0.63 ms.
- Criterion 6: both samples ran from a relocated, read-only ReleaseSafe install with the mesh shown. `plinth` cut it and `stout` narrowed it, and the court's three endings replayed. Vulkan validation was clean in all four validated runs.
- Left on the PC for Step 9: `src\Foundry-m32`, `m32`, `state-m32.ps1` and `%LOCALAPPDATA%\zig`.

**M32 Step 7 is done (2026-10-29): the court's warden mesh, proved on the Mac.**
- `court:nav.warden` (radius 0.22, height 1.7, climb 0.25) and `court:materials.navigation`.
- `samples/court/nav.zig`: built once at load, since the court never reloads content.
- `FOUNDRY_COURT_NAV=show|off`, and `nav` granted in the court's build and in `dist`'s release imports.
- Tests against the compiled court:
  - the two waypoints and the spawn are one island;
  - the gap is empty at floor height;
  - the pit floor and the ledge are islands of their own;
  - the low wall is cut, with the floor joined round its ends.
- Criterion 5: the real level builds in 5.66 ms in ReleaseSafe on the M5.
- From the `dist` bundle, read-only, with `env -i`:
  - `win`, `caught` and `fell` are unchanged with the mesh shown, and every replay matched;
  - Metal validation is clean on `win`.
- The load window's ~46 ms frame is the court's startup, identical with `NAV=off`. The pump costs at most 0.017 ms, the request at most 0.032 ms.
- Two guards were verified by breaking them. No person has looked at the court's view yet.

Bar **2,510/2,517** (seven skips), the full bar, all exit 0.

**M32 Step 6 is done (2026-10-29): `sandbox3d`'s navigation mesh, proved on the Mac.**
- `sandbox3d:nav.walker` and `sandbox3d:materials.navigation` (particle shading, white emission).
- `samples/sandbox3d/nav.zig`:
  - the record's sources plus every prop's collision at its pose, built on `Engine.tasks()` at each refresh;
  - superseded builds discarded once finished;
  - the view written before `begin`.
- **N** toggles the view, `FOUNDRY_SANDBOX3D_NAV=show` starts with it shown, and `FOUNDRY_SANDBOX3D_NAV=off` builds nothing but measures the same frames, as a baseline.
- New test mod `stout` (radius 0.6): the 1 m steps and platform close.
- Tests, against the compiled package:
  - the floor, steps, platform and 25° ramp are one island;
  - the 55° ramp and the floor under the table are absent;
  - `plinth` cuts the floor and `stout` drops the platform;
  - with `Manual` tasks, a mesh arrives only after its build has run, and a superseded build is discarded.
- Criterion 5: the real level builds in 2.12 ms in ReleaseSafe on the M5, against 50 ms.
- From a relocated ReleaseSafe Metal install, three 600-frame runs (base, `plinth`, `stout`) each with a reload:
  - arrival in 17–41 ms;
  - pump at most 0.03 ms;
  - reload windows' worst frame at most 2.3 ms;
  - Metal API validation clean, with assert mode on.
- The load window's one over-budget frame (18–26 ms) is the sample's startup: identical with `NAV=off`. The request costs at most 0.03 ms.
- Three guards were verified by breaking them. No person has looked at the view yet; the owner is offered a look.

Bar **2,509/2,515** (six skips), the full bar, all exit 0.

**M32 Step 5 is done (2026-10-29): detail, `locate`, the task, the view and the pin.**
- `detail.zig`:
  - edge samples from the lexicographically lower end, read without regard to region, so shared edges agree to the bit;
  - the hull ear-clipped, then made Delaunay by Lawson flips;
  - interior samples inserted with flips while they stray more than `detail_max_error`.
- `locate.zig`: a scan that takes the nearest point within the extent, reading the height from the detail.
- `task.zig`: `nav.Build` copies its sources, answers once, and discards an untaken mesh.
- `view.zig`: lifted, premultiplied triangles in region colours, with edge strips.
- `scenes.zig` gains `course` (collision3d.md §10.2) and `yard` (court-sized).
- Criteria 1–4 hold.
  - The course is pinned at `14865720887737603270`, equal in Debug, ReleaseSafe and x86_64 under Rosetta.
  - A thousand mutated inputs neither panic nor hang.
  - The allocation-failure sweep found and fixed one leak.
- Stand-in times, ReleaseSafe on the M5: the course in 1.10 ms and the court-sized yard in 16.2 ms. The real levels are timed in Steps 6 and 7.
- Seven guards were verified by breaking them. Two rules change no result: the edge-sampling direction and region-blind edge heights.

Bar **2,506/2,511** (five skips), the full bar, all exit 0.

**M32 Step 4 is done (2026-10-29): contours and polygons.**
- `nav/contour.zig`: Recast's walk on integer grid corners, simplification along walls only (so shared borders agree from both sides), and holes bridged leftmost first.
- `nav/poly.zig`: ear clipping, welding, longest-edge convex merging, neighbour links, `Mesh`/`Polygon`, and `buildPolygons`.
- A correction to Recast, found by a new property test (2,000 seeded arrangements of random holes): a diagonal's cone is tested at both ends, O'Rourke's full test. Recast's one-sided cone folded a triangle at a bridge's repeated vertex.
- Links are made symmetric in `OpenField` as a defensive rule.
- Criterion 2 holds on every mesh the suite builds: floors, a pillar's hole, a step, an L, stacked floors, long walls, a floor turned by its pose, and a slope.
- Eight guards were verified by breaking them. Three defensive rules change no result: the strict cone's collinear rejection, the link-symmetry fix and the two-cell weld tolerance.

Bar **2,493/2,497** (four skips), the full bar, all exit 0.

**M32 Step 3 is done (2026-10-29): the open heightfield, erosion and regions.**
- `nav/open.zig`: open spans in scan order, four links each (the floor within the climb, room for the agent), erosion by a two-pass chamfer, and the regions' distance field, blurred once.
- `nav/regions.zig`: Recast's plain watershed (levels down by two, 8 growth passes, then seeds in index order), islands below the minimum dropped, small regions merged into their longest border unless stacked, and renumbering by first appearance.
- Two corrections to §5.4, with the reasons in the Resolution:
  - the distance field is computed again after erosion, not reused;
  - a region may have holes, which Step 4 bridges.
- Corridors close and open at their exact widths, and a pillar's hole is its footprint plus the radius. Every walkable span has one region.
- The L scene and the pillar scene are pinned by their region sizes.
- Nine guards were verified by breaking them. One rule, the flood's stop-beside-another-region, changes no result in any scene the suite builds; it is kept, as Recast has it.

Bar **2,478/2,482** (four skips), the full bar, all exit 0.

**M32 Step 2 is done (2026-10-29): rasterisation and the filters.**
- `nav/heightfield.zig`:
  - triangles are clipped into half-open columns and become `[min, max)` spans, which merge where they touch;
  - the walkable flag is two-sided and uses `core.math.trig`'s cosine;
  - the low-obstacle, ledge and low-ceiling filters run in that order;
  - `solid` runs it all after `measure`.
- The ledge filter also has Recast's steep-neighbour rule, which §5.2 had not named.
- A closed box rasterises as its bottom and its top, so the floor under it is cut by its own low ceiling.
- Tests: floors, ramps either side of the slope, steps against two climbs, ceilings against the agent's height, and a platform over nothing. An allocation-failure sweep passes.
- Eight guards were verified by breaking them.

Bar **2,463/2,467** (four skips), the full bar, all exit 0. M31 is complete (2026-10-27, tag `m31`, [`docs/design/mixing.md`](docs/design/mixing.md), ADR-0067 and ADR-0068); `main` and tag `m31` are pushed, and `4aca795` (the sRGB fix) is not. The PC is packed up; its toolchains remain.

**M32 Step 1 is done (2026-10-28): the module, the inputs and the record.**
- The owner accepted §14 as written. ADR-0069 is Accepted and in `CLAUDE.md` §4.1; §4.3 gains `nav` at Step 9.
- `nav` at L1 on `core` alone (`engine/src/nav/`, `zig build nav-test`): `Config` and its named refusals, `Source`, a rigid `Pose`, and `measure`, which validates everything, allocates nothing and answers the grid.
- The grid has one cell of margin on every side and is not grown by the radius, correcting §5's inputs.
- `foundry:nav_mesh` v1 in `asset`: registered by the engine and the compiler, refused at its line by `fpack`, and offered by the editor. `checkSources` runs at load.
- `engine/tests/nav_mesh.zig` proves that the record and the builder refuse the same field at the same values.
- Four guards were verified by breaking them.

Bar **2,452/2,456** (four skips), the full bar, all exit 0.

**The Mac's ReleaseSafe `ui_theme` failure is fixed (2026-10-28), before M32 as the owner asked.**
- Cause: `render2d.Color.srgb8` ran `std.math.pow` at run time, and an optimized Mac build gave the test's constant colour and the file's colour different last bits (0.7605246 against 0.76052463).
- Fix: the sRGB curve is a 256-entry table computed at compile time. The unfixed code is the mutation: it fails the test, and the table passes it.
- Bar: all of it passed; `zig build test` 2,437/2,441 (four skips), unchanged, so no pin moved. The Mac's ReleaseSafe `integration-test` passes with none failing.

**M31 Step 12 is done (2026-10-27): M31 closed.**
- The contract discrepancies are resolved where they were written: `audio.md` §5, §11 (questions 1, 2 and 5) and §12; `playable3d.md` §6.2 and §13; ADR-0023's spatial trigger; ADR-0066's music-bus revisit; the roadmap's M48, M55, M60, M110 and M144 intent lines.
- ADR-0067 and ADR-0068 say implemented; `CLAUDE.md` §4.1, §4.3 and §9, `AGENTS.md`'s optimized-only measurements, the roadmap, the design index and `README.md` are updated.
- The PC's M31 paths are removed by exact name.
- Documents only: Step 10's bar (2,437/2,441, four skips) stands, and Step 11 ran the suites on the PC.
- Open for the owner, outside M31: the Mac's ReleaseSafe-only `ui_theme` failure (fixed 2026-10-28, above).

**M31 Step 11 is done (2026-10-27): Windows/Vulkan on the Arc PC.**
- Cloned at `m30`, with M31's commits from a git bundle, so the PC built `e5e4d78` exactly. Harness: `scripts/m31/windows.ps1`.
- Null suite 2,416/2,429 (13 skipped), Vulkan 2,697/2,721 (24 skipped), ReleaseSafe `asset-test court-test` 268/269 and `integration-test` 148/153 with none failing (`ui_theme` passes on Windows).
- Criterion 5: both pins equal the Mac's. Criterion 6: mixing speed **39× real time** on the i3 against 20×; the court's `audio` p95 0.016–0.036 ms against 0.10.
- From a relocated, read-only ReleaseSafe install in the desktop session: three ten-minute soundtrack runs off validation, one under it, `nocturne`, and the three endings with and without validation, all clean on every count, replays matched, validation logs clean.
- The limiter acted on the PC (−0.3 and −0.9 dB in two win endings) with no sample past the ceiling; on the Mac it never did.
- The owner listened on the Mac and the PC and reported the sound right on both.
- No Zig, content or build file changed, so Step 10's bar stands.

**M31 Step 10 is done (2026-10-27): the court's mix, proved on the Mac.**
- The warden's steps, the gate and the beacons are spatial voices, placed by the engine from the walker's eye and occluded by one ray against the level. `sounds.zig`'s `place` is gone.
- Buses and effects as content: music, the world (courtyard reverb, compressor, a muffle a pause sweeps to 800 Hz) and the menus under a master limiter at −1 dB. Every sound has its bus and priority.
- Master, music and effects sliders. `court:preferences` is version 2, and an M30 file migrates unchanged.
- The title is regenerated: an eight-bar intro, then an eight-bar body it loops. Calm resumes after a chase. The other nine music files are byte for byte unchanged.
- `nocturne` lengthens the reverb to 3.2 s and echoes the music, with no code.
- The engine gained two things: the limiter's over-ceiling and deepest-reduction counters (`overCeiling`, `deepestLimit`), and a starting `occlusion` on a spatial play.
- From a relocated, read-only ReleaseSafe bundle on the M5:
  - the three endings, three clean ten-minute soundtrack runs (a fourth replaced one interrupted by a focus loss) and a `nocturne` run, all clean on every count;
  - `audio` p95 at most 0.0091 ms against 0.10.
- The limiter never acted in the court: its deepest limiting was 0.0 dB in every run. The ceiling rests on the stress tests.
- Mixing speed is 100× real time in ReleaseSafe. The pins hold.
- The sliders surviving a restart are proven by tests only, since scripted runs write no preferences. The owner is offered a listening check.
- Four guards were verified by breaking them.

Bar **2,437/2,441** (four skips), the full bar, all exit 0.

**M31 Step 9 is done (2026-10-27): `Music` on loop regions and resume, and the pin.**
- A single looping track with a loop region plays as one voice, its intro once and its body forever.
- A `resume` playlist, left by a switch or `stop`, resumes its track at the source frame it reached. The next track follows from the remaining length, and its beat grid counts from the track's real beat one.
- `SoundInfo` gains `source_frames`, `step` and `loops`.
- The M31 sequenced mix (six voices, the court-like tree, loop region, resume, spatial, a filter sweep, steals) is pinned at `11458463935403524307`, equal in Debug, ReleaseSafe and x86_64 under Rosetta.
- Four guards were verified by breaking them.

Bar **2,430/2,434** (four skips), the full bar, all exit 0.

**M31 Step 8 is done (2026-10-27): compressor and limiter.**
- The compressor is feed-forward: a soft-knee static curve with one-pole attack and release on the reduction, one `log2` and one `exp2` a frame.
- The lookahead limiter takes a sliding window minimum by monotonic deque, averages it over the window into an attack ramp, and releases with a one-pole.
  - It holds the gain to the leaving frame's requirement, and holds the product to ±ceiling, which corrects only a one-ulp rounding the test found.
  - `unheld` proves the gain does the work.
- `mixerLatency()` sums the limiter lookaheads along the longest path.
- Measured:
  - the curve within 0.25 dB at 13 levels;
  - attack and release within 10%;
  - no sample over the ceiling across random, 32-voice, impulse, square and step stress;
  - quiet audio exact, 96 frames late;
  - the attack an even ramp.
- **Mixing speed: 98× real time on the M5 in ReleaseSafe** for the court-shaped load (32 voices, 16 spatial, 6 buses, 4 effects), against 20×. The test is skipped in Debug, so the bar now has four skips.
- Three guards were verified by breaking them.

Bar **2,426/2,430** (four skips), the full bar, all exit 0. In ReleaseSafe, `integration-test` passes except the known Mac `ui_theme` test.

**M31 Step 7 is done (2026-10-27): filters, delay and reverb.**
- `audio/effects.zig` holds:
  - the biquad, with RBJ coefficients for six shapes, a ramp in 32-frame sub-blocks, and a log-scale frequency;
  - the delay;
  - the eight-line FDN reverb, with prime line lengths, a Hadamard matrix, per-line gains for `decay`, one-pole damping and a predelay.
- Effects are allocated at tree build and run per bus before its gain.
- `setEffect` retunes an effect in place. A reload that changes a field which sizes memory swaps the tree; any other parameter change keeps it.
- Measured: every shape within 0.1 dB of RBJ, the reverb's T30 within 10% from 0.3 to 5 s, and the delay's echoes exact to the frame.
- Four guards were verified by breaking them.

Bar **2,420/2,423** (three skips), the full bar, all exit 0.

**M31 Step 6 is done (2026-10-27): the bus tree.**
- `audio/bus.zig` builds the tree from `foundry:audio_bus` records under a root. The root is index 0, the rest go by ascending content ID, and they mix post-order.
- Refusals: `NotABus`, `RootHasParent`, `Cycle`, `TooDeep`, `TooManyBuses` and `InvalidBus`.
- `Mixer.useMix(root)` and `contentChanged()` hand a tree over with one `swap_mix` command that re-routes every voice. The old tree comes back as a `tree` event, with at most four pending.
- `setBusGain` ramps the game's gain, and a bus's output is the record's gain times the game's. The master gain applies after the root.
- `misrouted()` counts plays whose bus is outside the tree. A long stepped buffer mixes in blocks.
- No tree gives M30's output exactly.
- Four guards were verified by breaking them.

Bar **2,412/2,415** (three skips), the full bar, all exit 0.

**M31 Step 5 is done (2026-10-27): voice stealing.**
- With no free voice, `play` takes the lowest priority, then the quietest by the game thread's estimate, then the oldest. It never takes a higher priority; equal priority may be taken.
- The victim fades over `steal_fade_frames` (256) in one of `fade_slots` (4) extra voices, or is cut when they are all busy.
- Its references wait as a zombie on its slot until the callback reports it has stopped reading.
- `stolen()` and `cutSteals()` count them. `PlayParams.priority` overrides the record.
- The events ring is now 4 per slot.
- Through the public table, a full mixer now steals for `audio_play` rather than answering `limit`, unless every voice outranks the sound.
- The mutation run found a redundant release report, which was removed.
- Three guards were verified by breaking them.

Bar **2,408/2,411** (three skips), the full bar, all exit 0.

**M31 Step 4 is done (2026-10-27): spatial voices.**
- `audio/spatial.zig` holds the pure placement: both distance models, a constant-power pan with near-field narrowing through `core.math.trig`, and occlusion as gain plus a one-pole low-pass through `core.math.exp`.
- `PlayParams.position` and `attenuation`. The attenuation resolves at play (`UnknownAttenuation`), and a non-finite position is `InvalidPosition`.
- `setListener`, `setPosition` and `setOcclusion` act on the game thread. `update` sends changed placements.
- The callback glides the four values across the next buffer. A stereo source is summed to mono, and an unoccluded voice is unfiltered, bit for bit.
- `setPan` is refused on a spatial voice.
- Correction: the inverse curve's bound against 1/d is absolute, `near/(far − near)` (3.4% by default), not "3% over the first third".
- Three guards were verified by breaking them.

Bar **2,404/2,407** (three skips), the full bar, all exit 0.

**M31 Step 3 is done (2026-10-27): start offsets and loop regions.**
- `PlayParams.start_frame` starts a voice part-way. At or past the end it is refused with `InvalidStart`. A looping start past `loop_end` folds into the region.
- A looping voice plays its intro once, then `[loop_start, loop_end)`, resident or streamed:
  - the voice wraps by the region's length;
  - the stream reads to `loop_end` and seeks back with Step 2's `seek`;
  - a stream begun part-way seeks before its first fill.
- The sound's `SoundSettings` travel from the loader into `Stored`. `insertSoundWith` and `insertStreamedWith` take them directly.
- A whole-file loop gives M30's frames, so every pin is unchanged.
- Streamed output equals resident across three seams in five cases.
- Three guards were verified by breaking them.

Bar **2,393/2,396** (three skips), the full bar, all exit 0.

**M31 Step 2 is done (2026-10-27): seeking by granule.**
- `vorbis.Decoder.seek(index, frame)` gives exactly a whole decode's samples from any frame.
- How it works:
  - `prove` records a `Checkpoint` at each page that begins with a packet: its offset, sequence, and the counters after that packet. That is 40 B a page, 3.4–6.3 KB/min on the court's tracks.
  - A seek resumes the reader there (`ogg.Packets.resumeAt`), decodes that one packet for its overlap, restores the counters, and drops frames up to the target.
- It allocates nothing after `reserve`. `Compressed` keeps the index.
- A lying checkpoint found an unchecked `made + step` in `trim`, which now saturates.
- Three guards were verified by breaking them.

Bar **2,389/2,392** (three skips), the full bar, all exit 0. ReleaseSafe `asset-test`, with the full 2,000-flip sweep including seeks, is 215/215. Decoder speed is unchanged at 961×.

**M31 Step 1 is done (2026-10-27): arithmetic, and the records.**
- The owner's "Begin" accepted the design. Acceptance is recorded in the design, ADR-0067, ADR-0068 and `CLAUDE.md` §4.1.
- `core.math.exp` (`core/exp.zig`): `exp2`, `log2`, `dbToGain` and `gainToDb`, as `f64` series in arithmetic alone. They are within 2e-7 and exact at every power of two, in Debug, ReleaseSafe and x86_64.
- `asset.mix` (`asset/mix.zig`):
  - `foundry:audio_bus`, `foundry:audio_attenuation` and the five effect records, with their values, decoders, named refusals, and load-time reference checks.
  - `foundry:sound` is version 3 (`bus`, `priority`, `attenuation`, `loop_start`, `loop_end`), and `foundry:music_playlist` is version 2 (`resume`; the Zig field is `resumes`, because `resume` is a keyword).
- The compiler refuses bad mixing records and sounds at their line. The mixer refuses a loop region that does not fit the decoded length (`InvalidAsset`).
- There are 29 engine schema spellings.
- Three guards were verified by breaking them.

Bar **2,386/2,389** (three skips), the full bar, all exit 0.

**M31's design (2026-10-27): Audio III, spatialisation, buses and effects.**
- ADR-0067: the mix is a tree of `foundry:audio_bus` records linked child to parent, each with up to eight engine effects described by their own records (filter, delay, FDN reverb, compressor, lookahead limiter). It runs in the callback over buffers allocated when the tree is built, and a changed tree is swapped by one command. Mods configure effects and never supply DSP. `core.math.exp` gives arithmetic `exp2`/`log2`.
- ADR-0068: spatial voices are placed on the game thread in `Mixer.update` from `foundry:audio_attenuation` (inverse reaching zero at `max_distance`, or linear), with constant-power pan, occlusion as a game-supplied amount (gain and a per-voice one-pole), and gains interpolated across the next buffer. Output stays stereo; HRTF goes to M144, Doppler to M55, and surround is not planned.
- Also: `foundry:sound` v3 (`bus`, `priority`, `attenuation`, loop region), voice stealing by priority with fade slots, exact seeking by a page index, loop regions on resident and streamed voices, and playlist `resume`.
- The runnable result is the court's mix: a spatial, occluded warden, buses with reverb, compressor, filter and limiter, three sliders, an intro-and-loop title and resumed calm music. `nocturne` adds a longer reverb and an echo.
- Twelve steps; Step 11 is the Arc PC. No ABI change (264 calls).

**M30 Step 9 is done (2026-10-27): M30 closed.**
- Contract discrepancies resolved where they were written:
  - `audio.md` §11 (questions 1, 3, 4 and 5) and §12 (compressed formats and sequencing done, and the "game policy" bullet corrected);
  - `background.md` §1;
  - a dated note on ADR-0023's first two revisit triggers.
- The roadmap's intent lines gain M30's "also" clauses: M31 (voice stealing, loop points, seeking), M45 (device change), M48 and M49 (music in the table and Lua), M60 (disk streaming) and M110 (a music and sound editor).
- ADR-0065 and ADR-0066 are implemented. `CLAUDE.md` §4.1, §4.3 and §9, `AGENTS.md`'s Vorbis section (the court's music script and the optimized-only measurements), the ROADMAP, the design index and the README all say M30 is done.
- No revisit condition fired.
- The PC is packed up by exact path (3.66 GB), with its toolchains kept.
- Open for the owner, not M30's: the Mac's ReleaseSafe-only `ui_theme` failure, which passes on Windows.

Bar **2,376/2,379** (three skips), the full bar, all exit 0.

**M30 Step 8 is done (2026-10-27): Windows/Vulkan on the Arc A750.**
- A fresh clone on the PC, `Foundry-m30`, with Steps 1–7 fetched from a bundle, detached at `df08ace`. The harness is `scripts/m30/windows.ps1`: `build` over SSH, then `desktop` from a scheduled task in the console session.
- Suites, native:
  - null 2,355/2,367 (12 Windows-conditional and release-only skips);
  - Vulkan 2,636/2,659 (23 skips);
  - ReleaseSafe `asset-test` and `court-test` 255/256, and `integration-test` 133/138. The Mac's ReleaseSafe-only `ui_theme` failure does not occur here.
- Pins: every decoder fixture hash and the sequenced mix (`2692657964278199496`) match the Mac's. There is no difference to record.
- Criterion 1: **301× real time** on the i3 in ReleaseSafe, single-threaded, against 50×.
- The stream margin's worst case, behind the whole gallery on two background threads: first frames at 440 ms against 500 ms (the Mac: 265–272). Lookahead stays at 1 s.
- Command delivery on the real WASAPI device: 1 of 400 plays slipped, by one buffer.
- From a relocated, read-only ReleaseSafe install, windowed:
  - **three ten-minute soundtrack runs, one under validation, and `nocturne`'s all finished**: 86 starts asked, 80 on their frame, 5 cancelled by a stop, none missed;
  - zero underruns, late starts, dropped commands or refusals;
  - `audio` p95 0.0038–0.0043 ms against 0.10 ms;
  - the same starts in the same order as on the Mac;
  - `nocturne` replaced exactly the calm tracks and the beacon stinger;
  - the endings, each with validation on and off, finished their scripts and matched their replays;
  - validation clean, and the install unchanged.

Bar **2,376/2,379** on `df08ace` (Step 7). This step adds only the harness and documents.

**M30 Step 7 is done (2026-10-26): the court's soundtrack, on the Mac.**
- `scripts/m30/make_court_music.py` synthesises and encodes the court's music at 96 bpm in 4/4: four streamed tracks and three resident stingers. It also writes `nocturne`'s at 72 bpm in 3/4. All ten files come to 1.8 MB.
- The court's records: three playlists with one-bar crossfades, three stingers, and `court:music.main`, which says which plays when.
- `samples/court/music.zig`:
  - title, calm, and chase within 3 m with a 2 s hold;
  - beacon and gate stingers;
  - the pause duck, and the ending stinger with a 1 s fade.
- The mixer now decodes on the engine's background pool. `FOUNDRY_COURT_MUSIC_LOG=on` writes every start's asked and actual frame, and a scripted run fails unless the music is clean.
- `FOUNDRY_COURT_PLAY=soundtrack` is a new 11.3-minute script (five passes) built on a new `wait` step.
- `testdata/mods/nocturne` replaces the calm playlist and the beacon's stinger, with no code.
- Found and fixed: a streamed sound's Vorbis setup sat in a grown arena (662 KiB for 470 KiB of tables), which put the court's tracks at 7.7×, short of criterion 4's eighth. `parseSetup` now parses twice into one exact allocation, and the tracks are 9.5× smaller than 16-bit WAV.
- Relocated read-only ReleaseSafe bundle on the M5 with Metal:
  - two complete soundtrack runs and a `nocturne` run: 86 starts asked each, 80 on their frame, 5 cancelled by a stop, none missed;
  - zero underruns, late starts, dropped commands or refusals;
  - `audio` p95 0.0016–0.0041 ms against 0.10 ms;
  - the scripted endings unchanged.
- The third run lost window focus twice, while idle at the ledge, so its script stopped as interrupted. The second attempt still had 11.0 minutes of clean music (Resolution).
- Seven guards each failed `court-test` when broken. The owner is offered a listening check.

Bar **2,376/2,379** (the same three skips), all exit 0, and `dist -Dapp=court` stages.


**M30 Step 6 is done (2026-10-26): music records and `audio.Music`.**
- `foundry:music_playlist` and `foundry:music_stinger` (`asset/music.zig`), with every refusal named, at its line by `fpack` and the editor. A track that is not a sound is refused where it resolves.
- `audio.Music` schedules playlists on the mixer's clock: equal-power crossfades, Fisher–Yates shuffle from a seed with no repeat across cycles, switches on the next bar, and stingers on the next beat or bar with a duck. A reload takes effect at the next boundary.
- Two public mixer calls: `fadeGainAt` (a level ramp on a scheduled frame) and `soundInfo` (length and streaming). `Music` defers a duck's release until its descent has begun, because a gain holds one queued ramp.
- Lookahead settled: one second for tracks (a streamed track's first decode); 0.1 s for resident stingers. On the M5's real device, 0–1 of 400 scheduled plays slipped, each by exactly one 512-frame buffer.
- Criterion 5 is pinned: a sequenced mix with five starts, each on the frame written out in its test and the frame the mixer reports (`2692657964278199496`).
- Sixteen guards each failed the suite when broken.

Bar **2,369/2,372** (three skips: M27's, and the stream-margin and command-delivery measurements, which run only in ReleaseSafe), all exit 0.

**M30 Step 5 is done (2026-10-26): streamed voices.**
- `stream true` keeps an `.ogg` compressed. The load decodes it whole once, in pieces, as its proof (`vorbis.prove`), and a voice decodes it into a one-second ring per stream as it plays (`audio/stream.zig`).
- Decode tasks run on `Options.tasks` (`immediate` by default), one per stream at a time, refilling below half full. A task never allocates: `play` reserves what the proof measured, and `Decoder.rewind` restarts a loop.
- An underrun plays silence, is counted once per buffer (`underruns()`) and keeps the timeline. An unscheduled streamed start waits for its first frames instead.
- A stream is freed only once its voice has retired and its task is done. It holds its own reference on the sound, so a hot reload mid-stream is safe. `NoFreeStream` past `Options.streams` (4) maps to `FOUNDRY_ERR_LIMIT` in `audio_play`.
- A streamed voice equals its resident decode sample for sample across three loop seams, resampled and not.
- Margin against M27's gallery on the M5 (ReleaseSafe, two threads): first frames 265–272 ms behind all eight decodes, against 500 ms, with no underruns. Step 8 measures the Arc PC.
- Found and fixed (from Step 3): a page granule of −1 ending a packet overflowed the decoder's position. Found and not changed: a ReleaseSafe-only last-bit float failure in the ui_theme integration test, reported to the owner.
- Thirteen guards each failed the suite when broken.

Bar **2,353/2,355** (two skips: M27's, and the margin test, which runs only in ReleaseSafe), all exit 0.

**M30 Step 4 is done (2026-10-26): the mixer's sample clock, scheduled starts and ramps.**
- The callback counts `mixed` frames and publishes them as `clock()` after each buffer. It is presentation only and reaches no tick (I9).
- `PlayParams.start_at` starts a voice on that exact frame, mid-buffer. A frame already past starts at once and counts in `lateStarts()`. `startedAt(voice)` reports the frame.
- The retirement ring became an events ring, `started` or `retired`, sized `2 × voices`.
- Each voice's gain is `level × envelope`, each on its own ramp. Ramps are a function of the mixer frame, with one queued `next`, so a scheduled fade never jumps.
- `fade` (linear or equal power, optionally scheduled and stopping) and `fadeGain` are new. `setGain` is unchanged and cancels a level ramp.
- A hand-built crossfade holds summed power 1 within 1e-6 at every frame.
- Nine guards each failed the suite when broken.

Bar **2,341/2,342** (one skip, M27's), all exit 0.

**M30 Step 3 is done (2026-10-26): Vorbis audio decode, and `foundry:sound` version 2.**
- `asset/vorbis.zig` decodes audio packets: floor 1, residue types 0–2, coupling, an unscaled IMDCT through an n/4-point FFT, the overlap and the granule trims. It follows libvorbis 1.3.7 where the specification leaves room.
- The output matches the reference within 1.55e-5 (RMS 8.8e-6), and seven decodes are pinned by hash.
- Speed is 1,119× real time on the M5 in ReleaseSafe.
- Every truncation and 200 seeded bit flips (2,000 in ReleaseSafe) each decode or are refused, and none panics.
- Hand-made packets cover residue type 0, single-entry classbooks and long codewords.
- `foundry:sound` v2 adds `stream` (default false). `.ogg` derives a sound, and the loader picks the decoder by the file's magic bytes. `stream true` on a WAV is refused.
- Eight guards each failed the suite when disabled.

Bar **2,330/2,331** (one skip, M27's), all exit 0.

**M30 Step 2 is done (2026-10-26): Vorbis headers and setup.**
- `asset/vorbis.zig`'s `readHeaders` checks, in order:
  1. the container;
  2. that the codec is Vorbis (otherwise named);
  3. the length;
  4. the identification header;
  5. the comment header;
  6. the setup: codebooks with validated Huffman trees and `f32` value tables, floor 1 with precomputed neighbours, residues, mappings and modes.
- The setup's memory is bounded before it is allocated (`max_setup_bytes`, 32 MiB). The fixtures need 124–566 KB.
- 24 single-field corruptions of a hand-written setup are each refused, and so is every truncation.
- No fixture uses residue type 0 or a single-entry codebook, so Step 3 tests those on hand-made packets.
- The underspecified-tree, finiteness and mapping-index guards each failed the suite when disabled. The overspecified check is subsumed by the underspecified one, and only names the refusal.

Bar **2,316/2,317** (one skip, M27's), all exit 0.

**M30 Step 1 is done (2026-10-26): the Ogg container, and the reference fixtures.**
- `sinCosTurns` moved from `particles` to `core.math.trig`, with the particles pins unchanged.
- `scripts/m30/` builds the reference libvorbis 1.3.7 and libogg 1.3.5 with `zig cc` in scratch, from hash-pinned tarballs (`AGENTS.md`). It wrote seven fixtures and their 16-bit reference decodes into `engine/src/asset/testdata/vorbis/`, byte-identical across two runs.
- `asset/ogg.zig` provides:
  - `scan`, which checks every page and allocates nothing;
  - `Packets`, which reassembles packets that span pages;
  - codec identification;
  - every container refusal.
- Every fixture's final granule equals its reference frame count.
- The 255-segment test caught a `u8` overflow in the page-length sum.
- The CRC, sequence and serial guards each failed the suite when disabled.

Bar **2,304/2,305** (one skip, M27's), all exit 0.

**M30's design (2026-10-26): Audio II**, accepted with Step 1. It covers:
- its own Ogg Vorbis decoder (ADR-0065);
- streamed sounds decoded on the background pool, the mixer's sample clock, scheduled starts and ramps, and `audio.Music` (ADR-0066);
- the court's soundtrack.

**M29 is complete** (tag `m29`, 2026-10-24; [`docs/design/particles.md`](docs/design/particles.md), ADR-0064 implemented).

**M29 Step 8 is done (2026-10-24): M29 closed.**
- **Contract discrepancies:**
  - `runtime-geometry.md` §12 and §1 record particles' path;
  - ADR-0063's context records it too;
  - the ROADMAP's intent lines gain M79's, M81's, M103's and M106's "also" clauses.
- **Decisions:**
  - ADR-0064 is implemented, in `CLAUDE.md` §4.1;
  - §4.3's `render3d` line names its `particles` edge;
  - §9's row records M29 done.
- The ROADMAP, the design index and the README say M29 is done.
- **The PC is packed up** by exact path, about 3.7 GB, with its toolchains kept.

Bar **2,295/2,296** (one skip, M27's) at the closing tree, all exit 0.

**M29 Step 7 is done (2026-10-24): Windows/Vulkan on the Arc A750.** The harness is `scripts/m29/windows.ps1`. The clone is `src\Foundry-m29` at `75b2150`, with `-j2` and below-normal priority.
- **Native suites:**
  - null: 2,274 of 2,284;
  - `-Drhi=vulkan`, with the particle readbacks: 2,555 of 2,576;
  - ReleaseSafe on Vulkan: 292 of 297;
  - both window suites.
- **Readback mutation:** a GLSL alpha mutation failed the particle readback on the Arc.
- **Budget:** from the relocated ReleaseSafe install, the p95 is **1.28–1.30 ms** against 2.0 ms at 10,756 live, and 1.39 ms with no workers.
- **Pin:** `0xc5f2d56ba1124b5d`, the same as Metal's, in all twelve runs that reached tick 600.
- **`embers`:** it works, and R keeps the handle.
- **Other samples:** the tour, the walker, the court's endings and M28's corner are unchanged.
- **Validation:** clean in all eight validated runs.
- **M28's landmark test** now accepts both recorded math providers (`75b2150`, at the owner's word). It passes under ReleaseSafe.

Bar **2,295/2,296** (one skip, M27's) on `75b2150`, all exit 0. Step 7 adds only the harness and documents.

**M29 Step 6 is done (2026-10-24): the effects corner, proved on Metal.**
- `sandbox3d`'s `effects.zig` holds a torch (flame and smoke), sparks (burst on a loop and on **B**), a 10,400-particle fountain, and a trail on the moon. All are records with particle materials and generated textures. **P** faces them from M28's patch.
- `embers`, a content-only mod, overrides the flame's rate and colour.
- **Budget:** from a relocated ReleaseSafe install on the M5, step plus prepare is p95 **1.75–1.80 ms** against 2.0 ms at 10,756 live.
  - The first measurement was 4.7 ms. A radix sort, field-wise compaction and direct reads fixed it with every pin unchanged.
  - With no workers it is 2.5 ms, so jobs are the lever.
- **Pin:** the fountain's `0xc5f2d56ba1124b5d` at tick 600 matches in the test, the headless and windowed tours, all runs and `embers`.
- **Other samples:** the tour and walker are unchanged.
- **Indices:** about 0.03 ms of upload, so no option.
- **Found, not M29's:** M28's landmark-digest test failed under ReleaseSafe at `b41ce67` too. It was fixed in `75b2150` (Step 7).

Bar **2,295/2,296** (one skip, M27's), the full bar, all exit 0. The whole graph under `-Drhi=metal` is 2,305/2,317, with 12 backend-conditional skips. The content change is staged by the relocated install above, as M28's was, because `dist` stages no `sandbox3d`. No shader or Vulkan code changed.

**M29 Step 5 is done (2026-10-24): `render3d.Particles`.**
- `render3d.Particles` owns instances by handle:
  - `create` from a `foundry:particle_emitter` record and its material;
  - `step` on the tick, over jobs, one instance per chunk;
  - `prepare` before `begin`, which culls, expands straight into kept staging and calls `updateMeshFromStaged`;
  - `draw` in the window;
  - `contentChanged`, which keeps handles and particles, resizes oldest first, and refuses a removed or broken record until it returns.
- Counters fold into `Stats` at `begin`, and the overlay prints them.
- The null backend's mapped memory is now 16-byte aligned, as the real backends'.
- Rewriting indices is about 8% of the bytes, so no option was added.

Bar **2,291/2,292** (one skip, M27's), the full bar, all exit 0. The whole graph under `-Drhi=metal` is 2,301/2,313, with 12 backend-conditional skips; `particles3d` runs there through real Metal staging. No shader or Vulkan code changed, so the Vulkan checks were not due.

**M29 Step 4 is done (2026-10-24): the particle shading model.**
- `foundry:shading.particle` is registered by `Renderer.init`.
  - Its vertex stage is unlit's position, UV0 and colour one.
  - New fragments are in MSL and GLSL, with a mask variant. They take premultiplied vertex colour, with no second premultiply, so alpha 0 adds.
  - Its light is emission plus ambient times base colour, pre-exposed like lit.
- A new `two_sided` model feature means particle draws never cull. The shadow pass now also requires the model to read `casts_shadow`, so particles never cast.
- Metal readbacks prove five things:
  - the nearer blended particle covers the farther in either submission order;
  - additive adds;
  - mask writes depth;
  - exposed emission matches lit emission at EV100 8 and 12;
  - with no emission, a particle is ambient times its base colour.

Bar **2,285/2,286** (one skip, M27's) on the null bar, all exit 0. The whole graph under `-Drhi=metal` is 2,295/2,307, with 12 backend-conditional skips; the new readbacks ran there. All five Vulkan checks passed on the Mac with the SDK tools on PATH: `vulkan-check` and `check` for Windows and Linux, and `check` for Windows ReleaseSafe. Native Vulkan readbacks are Step 7's, on the PC.

**M29 Step 3 is done (2026-10-24): the `foundry:particle_emitter` record.**
- `asset.particle_emitter` provides:
  - the version 1 schema, registered with the engine's other record types;
  - `ParticleEmitter`, a fixed-size decoded value;
  - `decode`, with named refusals, including unknown shape, facing and space strings.
- The compiler gains a step 5. It decodes every emitter in the package it just wrote and reports each refusal at the record's line. `fpack`, the editor and dependency builds therefore refuse exactly as the engine would.
- `engine/tests/particle_emitter.zig` holds the record's rules and the simulation's equal: limits, defaults, refusal names and verdicts at every boundary.

Bar **2,282/2,283** (one skip, M27's), the full bar and `editor-workflow` (the editor builds through the changed compiler), all exit 0; ten new tests: five in `asset`, two in the compiler, three in the integration suite.

**M29 Step 2 is done (2026-10-24): expansion.**
- `particles.Expander` writes live particles as world-space quads in fixed per-stream slices of the caller's: position, UV0, premultiplied colour and `u16` indices. There are three facings: `camera`, `velocity` (stretched) and `up`. Sheet frames and exact bounds come with them.
- Blended emitters are sorted far to near, with ties broken by spawn serial, before a `core.Jobs` split into 256-quad chunks.
- `serial`, `reversed` and 2- and 4-thread executors write identical bytes. The per-facing pins hold in every optimize mode and on x86_64 under Rosetta.

Bar **2,272/2,273** (one skip, M27's), the full bar, all exit 0; eight of the new tests are the expansion's.

**M29 Step 1 is done (2026-10-23): the description and the step.**
- `engine/src/particles/` is a new L1 module on `core` alone. It holds:
  - `Emitter`, with `validate` refusing by name;
  - `System`, a fixed-capacity store with a deterministic `step`: ages from ticks, closed-form spawns over `[from, to)`, order-keeping removal, a full store dropping new spawns, and the oldest removed first when capacity shrinks;
  - `play`, `stop`, `clear` and `hash`.
- It owns its sine and cosine (`trig.zig`), because `@sin` resolves to a different `sinf` per binary.
- The pin `0xc9fa8e13b9c40c85` holds in Debug, ReleaseSafe and ReleaseFast, and on x86_64 under Rosetta.

Bar **2,264/2,265** (one skip, M27's), the full bar: `zig fmt --check`, `zig build test`, the four `check` variants, the four 30-frame headless runs and `fdt-check`, all exit 0. Thirteen of the new tests are `particles`'.

**M28 Step 8 is done (2026-10-23): the close.**
- Runtime meshes, textures and materials are made and changed in place at run time, beside compiled content, on macOS/Metal and Windows/Vulkan, validation-clean. They are owned by handle and never content (ADR-0063). Nothing is published through the ABI; M48 does that in `FoundryApi_v8`.
- The contract discrepancies are resolved where they were written: `background.md` §1, `public3d.md` §14, `3d.md`, and `meshes.md` §7.3's reversed "a material does not track its texture", with a pointer in `render3d.md`.
- `CLAUDE.md` §4.1, §4.3 and §9, the ROADMAP, the design index and the README say M28 is done. `AGENTS.md`'s bar is unchanged.
- Neither §12 measured trigger fired. The PC is packed up by exact path; only its toolchains remain.

Bar **2,251/2,252** (one skip), the full bar at the closing tree.

**M28 Step 7 is done (2026-10-23): Windows/Vulkan.**
- §1's seven criteria hold on the Arc A750, from a relocated, read-only ReleaseSafe install, validation-clean:
  - water p95 0.088–0.126 ms;
  - landmark background maximum 4.2–5.3 ms, against an inline maximum of at least 172 ms;
  - canvas p95 0.125–0.162 ms;
  - the patch walk pinned natively;
  - the recolour kept across R, under synchronization validation;
  - tour `cb99ccfcf2b6d6c3`, walker `62ed8c026c20482c`, and the court's three endings, with and without validation;
  - zero validation findings in nine validated runs.
- Suites on the PC: null 2,230/2,240, Vulkan 2,511/2,532 and ReleaseSafe 172/172. The skip counts are M27's.
- The harness is `scripts/m28/windows.ps1`. The engine is unchanged by this step.

**M28 Step 6 is done (2026-10-23): the generated corner, proved on Metal.**
- `sandbox3d` has a corner at x = 20:
  - a seeded patch that is drawn and walked on;
  - 129² water rewritten every frame;
  - a 1024² canvas painted by looking at it;
  - a 1M-vertex landmark generated on the pool;
  - a crate recoloured by a runtime material binding its compiled texture.
- §1's criteria 1–6 hold on Metal from a relocated ReleaseSafe install, three runs each way:
  - water p95 0.14–0.26 ms;
  - landmark background maximum 2.58 ms, against an inline maximum of at least 131 ms;
  - canvas p95 0.20–0.29 ms;
  - the patch walk pinned;
  - the recolour's handle kept across R;
  - tour `cb99ccfcf2b6d6c3`, walker `62ed8c026c20482c`, and the court's three endings unchanged.
- Measurement changed two things, recorded in §6 and §8. `Uploads` now validates and measures meshes on the pool, because the landmark's finish had cost 12 ms. The water is pooled by default, because the direct `updateMesh` path costs 2.0 ms at p95 in the paced sample: validation passes on an idle-cooled core. A probe measured 0.21 ms back to back against 1.37 ms with sleeps.
- Neither §12 trigger fired.

Bar **2,251/2,252** (one skip); Metal `render3d-test` 95/95, `sandbox3d-test` 33/33.

**M28 Step 5 is done (2026-10-23): runtime materials.**
- `Content.createMaterial(RuntimeMaterial)` makes a material whose five textures are each a `TextureRef`: none, a runtime handle, or a compiled texture by content ID.
- `Content` follows it across texture and package reloads behind a stable handle, and it overrides a compiled model's slot.
- A refusal at creation is an error and holds nothing. A later failed rebuild draws the placeholder.
- A runtime material binding a destroyed runtime texture keeps drawing until it is released, even across a package reload.
- Every guard was verified by mutation. Two dead checks the mutations exposed were removed.

Bar **2,244/2,245** (one skip); `integration-test -Drhi=metal` 106/111 (five skips).

**M28 Step 4 is done (2026-10-23): `render3d.Uploads`.**
- Requests to create or update a mesh, create a texture, or write a chain are validated and reserved on the main thread. Their staging is filled on the pool.
- A pump the game calls finishes them strictly in request order, within a budget, and never inside the frame window. The bytes are then freed on the pool.
- `release`, `failure` and a `cancelled` state were added. `quiesce` and `deinit` drop whatever is pending.
- Under `core.tasks.Manual`, all 24 fill interleavings finish in request order. Teardown leaks nothing at any stage.
- On Metal, an `Uploads` mesh reads back byte for byte as `createMesh`'s. Every guard was verified by mutation.

Bar **2,241/2,242** (one skip); `render3d-test -Drhi=metal` 93/93.

**M28 Step 3 is done (2026-10-23): changes that keep the handle.**
- `updateMesh` copies each stream into its buffer when it fits (same slot and format, enough capacity), and otherwise reallocates. A refusal changes nothing.
- `writeTexture` writes a region of a texture without mips. `writeTextureChain(handle, chain, color_space)` replaces a mipmapped texture's whole chain. Both keep the same GPU texture, so materials stay valid.
- All three are refused inside the frame window (`error.InFrame`).
- `createMesh` and the writes go through M27's kept staging buffers.
- On Metal, a frame submitted before each kind of write reads back unchanged, and the next one shows the write.
- Step 2's hang is explained and fixed: `deinit` looped over a destroy that skips doomed entries. It now frees every entry directly.
- The null device now counts buffer discards, which closes a barrier blind spot. Every guard was verified by time-limited mutation.

Bar **2,233/2,234** (one skip); `render3d-test -Drhi=metal` 85/85.

**M28 Step 2 is done (2026-10-23): lifetime and the write window.**
- A material keeps alive the textures it binds. Destroying a bound texture invalidates its handle at once and frees its GPU object with its last material.
- Inside the frame's submission window, `destroyMesh` and `destroyMaterial` are deferred to the window's close rather than refused. ADR-0063's revision note gives the reason: the loader unload has no way to receive a refusal. `updateMaterial` stays allowed, and `error.InFrame` arrives with Step 3's writes.
- `Stats` counts mesh updates, texture writes and uploaded bytes into the frame that follows them, and the overlay prints them.
- Each guard was verified by mutation. The `deinit` mutation hung instead of failing, and Step 3 looks into why.

Bar **2,226/2,227** (one skip). The full suite also caught a doomed mesh still answering `meshJointCount`, which is now fixed, and a test that retired a doomed mesh instead of the live one.

**M28 Step 1 is done (2026-10-23): `asset.mesh.Builder`.**
- Typed setters take position, normal, UV0, float and unorm8 colour, and 16- or 32-bit indices, plus submeshes; a mesh given none gets one spanning every index.
- `finish` validates with `Mesh.validate` and moves every byte into an `OwnedMesh`. A refusal leaves the builder owning them.
- `BuilderLimits` refuses runaway counts before anything is copied.
- `sandbox3d`'s cube and shadow ground now go through the builder, byte for byte as M19 wrote them, with pinned digests.
- Each guard was verified by mutation.

Bar **2,218/2,219** (one skip).

**M27 Step 11 is done (2026-10-18): M27 is closed.**
- §1's exit holds on Metal and Windows/Vulkan: background frames at most 1.6 ms and 8.3 ms,
  pump p95 0.08 ms and 0.58 ms, against synchronous stalls of 548–841 ms; the editor's gaps
  during a build were at most 21 ms, against a 33.3 ms limit.
- The discrepancies are resolved in `jobs-and-threading.md`, `assets.md`, `editor.md`,
  `public-abi.md` and the ROADMAP, where M48's table is now `FoundryApi_v8`.
- ADR-0061 and ADR-0062 are implemented, and ADR-0036 names the amendment. `CLAUDE.md` §4.1,
  §4.3 and §9, the design index and the README are updated.
- The two new Vulkan skips are identified. Linux stays compile only, because §13's trigger did
  not fire.
- The Windows PC is packed up: its worktree is clean at the tag, and M27's evidence and
  scripts are removed.

Bar **2,204/2,205** (one skip).

**M27 Step 10 is done (2026-10-18): §12's claims hold on Windows/Vulkan, validation-clean.**
- **The first measurement failed** the gallery claim: pump p95 6.1–7.3 ms, and maxima up to
  27.9 ms.
- **The cause:** each 2048² chain's finish allocated its staging (1.1–5.8 ms) and copied into
  the Arc's uncached upload memory (1.6–9 ms) on the main thread.
- **The fix, the owner's choice:** a split may stage. `asset.Split.stage` reserves on the
  main thread, fills on the pool, and the finish consumes the reservation (ADR-0062's
  revision note). `render3d` keeps and reuses its staging buffers on the frame ring's
  schedule, with no new RHI call.
- **Windows, after:**
  - background maximum frame work 5.7–8.3 ms, pump p95 0.56–0.58 ms, against 834–841 ms sync;
  - editor gaps ≤16.8 ms, against 764–802 ms inline;
  - the tour (`cb99ccfcf2b6d6c3`) and the court's three endings are unchanged.
- **Metal, after:** maximum 1.5–1.6 ms, pump p95 0.08 ms. Readiness moves to 433 ms, from
  334 ms.
- **The native suites:** null 2,183/2,193; Vulkan Debug 2,463/2,484; ReleaseSafe 115/115;
  the window tests 8/9 and 10/10.
- The harness is `scripts/m27/windows.ps1`.

Bar **2,204/2,205** (one skip). Metal integration, model-content and renderer tests pass
**176/181**.

**M27 Step 9 is done (2026-10-18): §12's claims hold on Metal.**
- The pump's miss was not the upload (1.3–1.6 ms). It was returning each decoded 21 MiB
  chain to the system's `malloc`, at 5.3 ms on the main thread.
- A finish now borrows its decoded value. `Split.after_finish` frees it on the main thread,
  frees it on the pool (the textures), or lets the finish adopt it (the parsed kinds and
  the mixer). That corrects Step 5.
- **The gallery, three runs each way:**
  - background: maximum frame work 2.35–2.65 ms, pump p95 1.46–1.53 ms, ready in 334 ms;
  - sync: 551–574 ms stalls.
- **The editor:** background builds' longest gap is 17.6–21.0 ms, at start-up, against
  193–194 ms inline. Step 8's slower set did not recur.
- **The sweep:** one background thread is ready in 534–550 ms, two in 334 ms, four in
  250 ms. The default stays two, and the pump budget's defaults are confirmed.
- The court and `room` run unchanged.

Bar **2,201/2,202** (one skip). Integration on Metal **103/108**.

**M27 Step 8 is done (2026-10-18): the editor keeps drawing while it builds.**
- The client moves to `FoundryApi_v7`. Validate and Build each start a job, and every frame
  polls it once before drawing.
- While a job runs, Validate and Build are disabled, and Save is disabled with the reason
  in the status bar. Edits continue.
- Plans gain `wait`. The editor's workflow test edits during a build and then uses its
  result.
- Job calls no longer invalidate walks they do not change, which had lost a failed build's
  diagnostics. That corrects Step 7.
- On Metal, the window drew and took an edit during every build.
- In the later runs the build took about 1.1 s, and the longest gap was 35–41 ms. That is
  above §12's 33.3 ms, and is recorded for Step 9.

Bar **2,199/2,200** (one skip). `editor-workflow` passes 22/22, and `editor-smoke` passes.

**M27 Step 7 is done (2026-10-18): `author` builds in the background, and `FoundryApi_v7`
publishes it.**
- A validate or build is now a three-stage `author.build_mod.Job`: a main-thread start,
  a compile on any thread, and a main-thread finish. The synchronous calls are the three run
  in a row, so there is one path.
- `author.Service` runs one job per workspace on `Options.tasks`. While one runs, edits
  continue, and saves, compiles and a second job are refused `Busy`. Closing a workspace
  cancels its job and waits for it.
- The three v7 calls are `author_job_start`, `author_job_poll` and `author_job_release`, so
  the table has 264 entries. The header is at `FOUNDRY_API_VERSION` 7, and v1–v6 are
  unchanged.
- The exit proof is `fixtures/author_job_mod.c`, a C99 library that sees only `foundry.h`.
  Run as a native mod against a two-thread pool, its job's package matches the synchronous
  build's, and `fpack`'s compiler's, byte for byte.

Bar **2,196/2,197** (one skip). The header compiles as C99 and C++17 on all three targets,
and `editor-workflow` and `editor-smoke` pass.

**M27 Step 6 is done (2026-10-18): models appear when they are ready.**
- `render3d.Content.requestModel` requests every part, and `modelState`/`modelReady`
  answer.
- A draw of a pending model submits nothing and is counted in `Stats.pending_models`.
- A failed mesh drops its parts, a failed texture is the placeholder, and a failed skeleton
  or clip fails the model.
- `acquireModel` of a pending model completes it on the calling thread.
- The overlay shows the frame's pump counts and each asset's state.
- `sandbox3d` requests its gallery on tick 120 by default (`FOUNDRY_SANDBOX3D_LOAD=sync`
  for the baseline, `off` for G only).
- On Metal it is ready on frame 140, about 334 ms after the request, with every frame's work
  at or under 7.8 ms, against a 545 ms stall with `sync`.
- The pump's p95 is about 6.8 ms, above §12's 2.0 ms, and is recorded for Step 9: one
  2048² texture is one finish.
- The tour's hash is unchanged under all three completion orders.

Bar **2,186/2,187** (one skip); integration on null 107/107.

**M27 Step 5 is done (2026-10-18): every engine loader with a decode is split.**
- Both renderers' textures go through one shared decode (`asset.texture_decode`: PNG and mip
  chain) and a `createTextureFromChain` finish.
- `render3d`'s meshes are validated off the main thread.
- Skeletons, animations, collision meshes and tile grids are parsed off it, and adopted as
  their payloads.
- The mixer's sounds are decoded off it.
- A finish now owns its decoded value. That corrects Step 4, and a request decodes through
  the allocator its payload is unloaded with.
- Textures read back identically through both paths, against pinned CPU bytes, and exactly
  on Metal.

Integration on Metal **97/102**. Bar **2,177/2,178** (one skip).

**M27 Step 4 is done (2026-10-18): `asset.Registry` requests, pumps and quiesces.**
- `request`, `requestOf` and `requestWith` return a counted handle at once.
  - Each refusal that needs no bytes is made then.
  - A pending entry is read and decoded on the background pool, and finished in the
    engine's per-frame `assets.pump` under a byte and count budget.
  - `state` reports `ready`, `pending` or `failed`.
- `acquire` stays synchronous, and completes a pending entry without waiting on the pool.
- A split loader's changed source reloads in the background, keeping the old payload until
  the new one is swapped in.
- `quiesce` runs before a content reload. A loader's split is one optional struct
  (`Loader.split`), so a partial set cannot be written.
- A finish never keeps its decoded value. That corrects §7's "hand over", and Step 5's
  parsed kinds copy into their payloads instead.

Eleven guard mutations each failed a test, after two weak tests were strengthened. Bar
**2,172/2,173** (one skip).

**M27 Step 3 is done (2026-10-18): the gallery and the synchronous baseline.**
- `scripts/m27/make_gallery.py` generates and checks `sandbox3d:models.gallery`: eight 2048²
  sRGB textures on framed panels in a ring above the crates, 624,507 committed bytes.
- `FOUNDRY_SANDBOX3D_LOAD=sync` loads it on tick 120, and G loads or releases it.
- `app` has an empty `assets.pump` span, and the editor logs its longest frame gap.

On Metal, at ReleaseSafe, the synchronous load stalled one frame for 565–594 ms in three runs,
against frames of about 1.1 ms otherwise, so the exit's baseline holds without resizing. The
editor's synchronous build of the sandbox package blocked one frame for about 190 ms. The tour
hash is unchanged. Bar **2,159/2,160** (one skip).

**M27 Step 2 is done (2026-10-18): `platform.Background`.**
- A second pool beside the frame's, with a bounded ring and `Full` refusals.
- Zero threads runs each task on the caller, and `deinit` drains the queue first.
- `app.Config.background_workers` sizes it (default two, one on four CPUs or fewer), and
  `engine.tasks()` and `engine.taskAllocator()` hand it out.
- The memory report stays "only what was registered", so a game adds the background counter
  with `registerSharedMemory(engine.taskMemory())`.

Background reads through `Os` agree with the main thread's. Two weak tests were exposed by
mutation and fixed. Bar **2,157/2,158** (one skip).

**M27 Step 1 is done (2026-10-18): `core.tasks` and `core.mem.SharedCounted`.**
- `Tasks` is the background capability, with `immediate` as the default executor (`inline` is a
  Zig keyword) and `Manual`, a test executor that finishes tasks in any chosen order.
- `Graph` holds background and main-thread nodes. Prerequisites are earlier nodes, `poll` makes
  one ascending pass, a failure skips only its dependants, and cancellation discards what
  finished. A budgeted poll always runs its first ready main node.
- `SharedCounted` keeps `Counted`'s counts in atomics.

Eight guard mutations each failed the tests. Bar **2,149/2,150** (one skip); one `check
-Drhi=metal` failure did not recur in two reruns and is recorded as unexplained.

**M27's design (2026-10-18): background work.** Eleven steps:
- `core.tasks`: an explicit task capability, a small graph of background and main-thread nodes,
  an inline executor and a test executor;
- `platform.Background`: a second pool beside the frame pool;
- two-phase asset loading, with `request`, a budgeted per-frame `pump` and `quiesce`;
- a decode phase for every engine loader;
- `render3d.Content.requestModel`, drawing a model only when it is ready;
- background validate and build in `author`, published as `FoundryApi_v7` (three calls), and
  the editor building while it draws;
- `sandbox3d`'s gallery as the workload.

Arrival is presentation: readiness may decide what is drawn, never what is simulated.
`acquire` and the ABI's `asset_acquire` stay synchronous. The exit:
- no frame's work over 16.67 ms and `assets.pump` p95 at or under 2.0 ms while the gallery
  loads in the background, against a synchronous load that exceeds 16.67 ms;
- the editor's longest frame gap during a build at or under 33.3 ms;
- identical bytes on both paths, on Metal and Windows/Vulkan.

Linux is compile only. Taking v7 moves M48's table to v8, which is §14's first item.

**M26 is closed (2026-10-18): a playable 3D sample, played on three systems.** `samples/court` was
played from relocated installs by its owner on macOS/Metal ("All go"), Windows/Vulkan ("All
green") and a freshly provisioned Ubuntu 26.04 ("All green works"). Pointer capture was its one
engine addition. Under CLAUDE.md §2's rule 17, M26 also finished what M0–M25 had set aside for
themselves (Steps 8–11) and re-qualified that work on Windows and Linux (Step 12). Step 13
reconciled the documents. Every design document's deferred section now points to the milestone
that owns each item. The owner chose not to publish a pre-release of the court; M50 will publish
the second 3D sample's. Bar **2,138/2,139** (one skip).

**M26 Step 12 is done (2026-10-18): Windows and Linux re-qualification.** Steps 8–11 pass on the
PC's Ubuntu (GNOME, Xorg, sway) and on its Windows. Four fixes came out of the runs:
- The warden's skin upload is recorded into the frame's command buffer: GNOME's p95 went from
  0.25 to 0.11 ms.
- The court's menu row under the pointer is drawn focused in the same frame.
- Scripted runs fail `interrupted` on a pause they did not ask for, and take no person's
  pointer. This explains Step 8's one Metal fall, reproduced exactly by a test.
- Frame work leaves out the display's wait at present too: Windows reads 0.69/1.05 ms.

Windows: null 2,117/2,127, Vulkan 2,398/2,418, six plays, seven capture checks, and 5 of 5 watched
reloads. Linux: null 2,125/2,126, Vulkan 2,406/2,417, all plays and capture checks under three
sessions. Plays by the owner on macOS ("All go"), Linux ("All green works") and Windows ("All
green"). Bar **2,138/2,139** (one skip).

**M26 Step 11 is done (2026-10-18): file watching for hot reload.** `platform.watch.Watch`
uses inotify, kqueue or a Windows change notification and answers "anything changed?" without
waiting. Hot reload compares stamps on a notification, plus a five-second backstop, and falls
back to the timer where no watch can be made. Linux and Metal sandboxes reloaded 5 of 5 edits;
Windows is compiled and runs in Step 12. Bar **2,136/2,137** (one skip).

**M26 Step 10 is done (2026-10-18): `fpack fmt`, an editor grammar, saved profiles and panel
state.** `data.format` lays `.fdt` out canonically (indentation and blank lines only; every
line's contents kept) and refuses what it cannot keep; `zig build fdt-check` is in the bar. A
TextMate grammar is installed as `share/foundry/fdt.tmLanguage.json`, checked against the
lexer. `core.profile` has a versioned profile file, which the overlay's "save profile" writes.
The overlay's open panels are remembered between a person's sessions in `sandbox3d` and the
court. Bar **2,133/2,134** (one skip).

**M26 Step 9 is done (2026-10-18): anisotropic filtering, per-submesh bounds, depth-only
pipelines.** Samplers take `max_anisotropy` 1–16 on null, Metal and Vulkan, and `render3d`
asks 8 for linear mipmapped textures: a grazing floor keeps 3.1–3.3× the stripe contrast on
Metal and Vulkan. Each submesh is culled by its own bounds, computed at upload. A depth-only
pipeline may have no fragment stage, and opaque shadow casters use one. Bar **2,122/2,123** (one
skip); Metal renderer+RHI 268/268; Linux Vulkan renderer+backend 298/298, validation required.

**M26 Step 8 is done (2026-10-18): the controller walks off an edge, and the move fits on
Linux.** A contact whose own normal is walkable now supports the feet on a wall face, which
stopped walks 2 mm short of a mesh drop. `fell` walks off the ledge, and M23's replay and
`sandbox3d`'s pinned hashes are unchanged. Mesh queries test BVH nodes in the mesh's own space.
On the Step 7 machine under Ubuntu's `balanced` profile, the move's p95 is 0.186–0.192 ms (it
was 0.255–0.281). Frame work leaves out `render.acquire`, so GNOME's is 1.74 ms p95. The court
logs phase changes and focus loss. One of six windowed Metal `win` runs (the first after a
build) fell into the gap, unexplained; Step 12 repeats it with the new log. Bar **2,116/2,117**
(one skip).

**M26 Step 7 is done (2026-10-17): Linux/Vulkan on a machine built from the kit alone.** Ubuntu
26.04.1 (kernel 7.0, GNOME 50.1, Mesa 26.0.8) on the PC's own drive, Arc A750, provisioned by
`scripts/m18/provision.sh` unchanged. Natively, validation required:
- null **2,103/2,104** (one skip); null ReleaseSafe court **40/40**;
- Vulkan graph plus backend **2,381/2,392** (11 skips); Vulkan ReleaseSafe court/renderer **107/107**;
- window tests **17/19** under Xorg and GNOME.
Under Xorg, GNOME and headless sway, from a moved read-only install:
- the court's six play-throughs (validated and layers off) passed with every tick replayed and
  nothing skipped or dropped, as did `sandbox3d`'s tour/walker and M18's five sample runs;
- the seven capture checks passed on each system, read from X11's grab and cursor and from
  Wayland's `locked`/`unlocked`.
M18's two leftovers are closed:
- GNOME's 20 ms was a locked, powered-off screen discarding every frame; on screen it presents
  at 16.67 ms.
- A Wayland pointer is driven from outside (ydotool), and each compositor grants and releases
  the lock.
Two layers-off budgets missed and go to Step 8:
- the move's p95 (0.255–0.281 ms), which is the `balanced` power profile's clock (0.075 ms
  under `performance`);
- GNOME's frame work (16.73 ms p95), which counted FIFO's image wait.
Kit changes: `linux.sh`/`capture_linux.py`, `wayland.sh sway-input`, and RUNBOOK corrections.
Evidence is home in ignored `.zig-cache/m26-step7-linux/`. No person's Linux play is claimed.
Step 7 changes scripts and documents only; no Zig source changed.

**M26 Step 6 is done (2026-10-04), qualifying Step 5's unchanged implementation.** Native
Windows x64, Core i3-10105F / Arc A750, driver `32.0.101.9034`, Zig 0.16.0 and the pinned SDK:
null Debug whole graph **2,095/2,104** (nine skips); null ReleaseSafe court **40/40**;
Vulkan Debug whole graph plus backend **2,373/2,392** (19 skips); Vulkan ReleaseSafe court
and renderer **107/107**. Every batch exits 0. Loader insertion logs name Khronos validation
only, with the installed implicit layers disabled. ReleaseSafe install passes **148/148**
build steps, moved to a new location and made ACL read-only (164 files processed, zero failures).

In the normal logged-in desktop: native-window **8/9** (one skip), Vulkan-window **10/10**.
Six relocated read-only ReleaseSafe court processes ran `win`, `caught`, `fell`, under
synchronization validation and with all layers off, without Zig/SDK on PATH. Every ending
and restart passed, every tick matched a fresh replay, and no frame/sound/event/command/skin
capacity drop occurred. The layers-off win's median/p95 in ms: frame work **0.3987/0.8765**,
gameplay/audio upper bound **0.0458/0.0961**, skin **0.0798/0.1532**; all shipping-runtime
budgets pass. Validation-enabled win: **16.6486/17.4261**, **0.0501/0.1129**,
**0.2042/0.2995** respectively: its frame/skin p95 exceed the budgets, recorded separately,
not called a passing cost result. No samples were omitted. The logs confirm synchronization
enabled and no validation warnings/errors; layers-off logs show no layer insertion.

All seven OS-level capture checks passed: title release, play confinement/hidden cursor,
pause release, resume capture, focus-loss release, no automatic recapture on focus return,
and explicit resume capture. The first capture attempt lacked completion evidence; only that
proof was retried with separate stdout/stderr logging. The read-only inventory is unchanged
after all runs, and no preferences were written. Evidence is copied home under ignored
`.zig-cache/m26-step6-windows/`. No person's play/feel report is inferred.

`windows.ps1`, `windows_tests.ps1` and `capture_windows.ps1` are developer proof harnesses,
not build prerequisites. Their earlier refusal/mutation/parser/Win32 compilation proofs and
the local ten-command bar (2,115/2,116, one skip) remain accepted over unchanged code.
No engine, ABI or architecture change was needed. This completion changes documentation only.

**M26 Step 5 checkpoint (2026-10-04), from `46c0268`.** The court discovers explicitly
selected installed/user packages through `app.ModSet`, with a bounded, deduplicated selection,
and loads its explicit bundle or loose layout. The ordinary `noon:content` package overrides
daylight, strings, warden speed and one beacon position, with no code/assets. `dist -Dapp=court`
has the exact sample import grants, never RHI or ABI, and stages a macOS ad-hoc bundle, matching
dSYM and zip; native Windows staging is now proven. No engine/ABI change or ADR.

On Apple M5/Metal, a relocated read-only ReleaseSafe zip extraction ran `win`, `caught` and
`fell`, each both base and user-installed noon, with Zig/Xcode off PATH. All six passed with
zero skipped frames and zero sound, command, event or skin-capacity drops. Each admitted tick
was replayed against a fresh simulation, with every outcome hash equal. Base win: 1,215 frames,
1,221 replayed ticks, 73/73 sounds; noon win: 1,216 frames, 1,218 replayed ticks, 69/69 sounds.
Base win median/p95: frame work **0.7585/0.9547 ms**, the whole gameplay/audio tick (a conservative
character-move upper bound) **0.0875/0.1300 ms**, one-warden skinning **0.0887/0.1103 ms**.
Noon: **0.1308/0.5524**, **0.0160/0.0548**, **0.0165/0.0638 ms** respectively. Frame work
excludes deliberate pacing sleep and includes proof replay. All budgets pass. Collection covers
the whole runs, not just the profiler's last 240 frames. The bundle's hashes stayed unchanged,
strict ad-hoc integrity passed, and the scratch preferences directory stayed empty.

`court-test`: **40/40** on null Debug and Metal ReleaseSafe, including the mod's three endings,
per-tick replay, equal first/second wins, ordinary user discovery and explicit selection,
layout refusal and bounded cost collection. Six guard mutations failed as intended and were
restored. The final ten-command bar passes **2,115 of 2,116 tests**, one expected skip; all
four checks and headless samples pass. Room and sandbox macOS releases also stage. No tests
need repeating solely for reassurance. Evidence/artifacts remain ignored under `.zig-cache/`
and `zig-out/dist/court/`. The temporary user-installed noon fixture was removed; its compiled
copy is retained beside the Metal evidence and its authoring fixture is committed.

**Still unclaimed:** the three person's-play reports (§10.5) and every Step 7 proof.
Step 3's controller question
stands. **Unrelated observed release issue:** the existing editor release description indexes
`content_packages[3]` (sandbox3d), not `[5]` (editor); it was not changed or qualified in this
court step and needs its own correction before an editor release.

**M26 Step 4 is done (2026-10-03).** A menu's choice reaches the game as the tick's
`Intent.action`, so a phase still changes only inside a tick; the game starts on `title` and a
paused game is paused exactly. `menus.zig` is plain state, `hud.zig` draws it through the `ui`
kernel in `court:ui.theme`'s look (the owner's UI reference: near-black, hairlines, one mint
accent), and every string is `court:text.main`'s. Ticks emit events and `sounds.zig` plays
them, with gain from distance and pan from direction; the host steps the null audio device so
a headless run really plays what it asks for. Preferences keep only what the player chose.
The scripts now press menu keys: `FOUNDRY_COURT_PLAY=win` starts from the title, pauses,
resumes, wins, restarts, wins the same way tick for tick, and quits, with 73 of 73 sounds
played and nothing dropped, on null and in a Metal window. Thirty-six broken guards each fail
a test. The bar passes at **2,109 of 2,110 tests**, one expected skip, `court-test` 34 of 34.
**For a person:** how the screens look and sound, the pointer in the menus, and a preference
surviving a real restart. **Still open for the owner:** Step 3's controller question below.

**M26 Step 3 is done (2026-10-03), and was corrected the same day.** `samples/court` is a
game on null: phases, three beacons lit by a Use ray, a kinematic gate that sinks when the last
one lights, a warden patrolling two waypoints with CPU skinning, the exit volume, the pit,
restart, and three scripted play-throughs that replay to the same hash at every tick. A second
agent's verification found the first Resolution misdescribed the content, seven of twelve
broken guards still passed its tests, and a refused beacon record made Use light the wrong
beacon. The correction (`playable3d.md`, "Correction to Step 3's Resolution") fixed the slot
bug, refused non-model models, made a missing gate unwinnable, moved collider sizes and the
warden's pause into content, moved the waypoints into `samples/court/testdata/play.zig`, and
made a scripted run fail the process unless it reaches its ending. Thirty broken guards each
fail a test now. **Open for the owner:** the character controller will not walk off the court
floor's edge (the `fell` script jumps instead); `physics3d` was not changed. The bar passes at
**2,091 of 2,092 tests**, one expected skip, `court-test` 16 of 16, and all four headless
samples run.

**M26 Step 2 is done (2026-10-03).** The court has its own build grants (never RHI or ABI),
ordinary `court:content` package, `court:config` and `court:rules` schemas, compiled glTF level
and copied collision mesh. `scripts/m26/make_court.py --check` proves the committed geometry
and two textures reproducible byte for byte; Python is never a build input. Movement tuning
and spawn come from content. Mouse deltas and jump presses wait for the next fixed tick and
are consumed once; rising over a wall lip does not cancel the jump. F4 explicitly toggles
capture and Escape quits this skeleton; menus replace that policy in Step 4.
Six court tests pass on null and Metal, including compiled-level wall blocking, low-wall and
gap jumps, landing, airborne-jump refusal, input latching and malformed rules/configuration.
Three mutation proofs failed as intended and their guards are restored.
A Metal window ran 600 frames, 599 ticks, zero skips, nine visible draws and one directional
light; no person's play is claimed. The ten-command bar passes at **2,081 of 2,082 tests**,
one expected skip, and the existing room and sandbox macOS releases both stage.
No engine or ABI code changed. Gameplay, prop/warden assets, sound, UI, preferences, mods,
court release staging and other-platform runtime proofs remain their planned later steps.

**M26 Step 1 is done (2026-10-03).** `platform` has `setPointerCapture(window, captured)` and
`MouseState.captured`, in the interface check, the null and SDL3 backends and
`app.Engine.setPointerCapture`; `sandbox3d`'s F4 toggles it. The capture flag is per window in
the backend and the accumulator's copy is derived from it; SDL3's mode is cleared on focus loss
so it is not re-acquired; headless, the engine answers `Unsupported`. Nothing entered the ABI.
A scripted Metal run captured and released through the snapshot. Still to be seen by a person
at the Mac: the cursor staying in the window, and release on switching away. The bar passed at
**2,075 of 2,076 tests**, one expected skip, with the Vulkan cross-checks.

**M26's design, proposed 2026-10-02 and accepted 2026-10-03.** A new first-person sample, `samples/court`: light three
beacons, pass the gate, fail by the warden's touch or by falling, restart; with sound, a HUD
and menus over the 3D frame, and everything content. The one engine change is pointer capture
in `platform`, deferred to M26 by `collision3d.md`; nothing enters the ABI. The proof is three
scripted play-throughs replayed to the same hash on the same binary, run from relocated
installs on macOS/Metal, Windows/Vulkan and a freshly provisioned Linux machine, plus a
person's play on each, which only that person's report can claim. Eight steps. Step 7 needs
the owner to supply or choose the Linux machine. Steps 1–6 are complete; Steps 7–8 have not begun.

**The long roadmap is decided (2026-10-02, ADR-0060): 150 numbered engine milestones, M0–M149,
then M150, the certified release.** 26 are done. M27–M149 are listed in `docs/ROADMAP.md` in five phases (game toolkit, dynamics
and worlds, renderer's upper tier, tools, reach), ending in Foundry 1.0. It is a gradual
ascent, not a sprint: a line is a title and an intent, no milestone is designed before its
turn, and the total is held at 150 by paying for any split with a merge. Android, web, VR/XR,
D3D12, an opt-in replication layer and an optional voxel module are now planned; consoles and
iOS are not; certified releases are the last milestone, M150 (the owner's decision the same
day; ADR-0047's deferral holds until then). M122 changes only how the editor
and everything else looks. This was a documentation change: CLAUDE.md, README.md, the
roadmap, ADR-0033's note and the deferred sections of six design documents. No code changed.

**M25 Step 8, the close, is done (2026-10-02).** `3d.md`, `public-abi.md`, `hierarchy.md`,
`collision3d.md`, `native-mods.md` and CLAUDE.md (§4.1, §4.3's `abi` and `sandbox3d` lines, §9)
are reconciled. Step 7's light-cone question is settled by keeping the qualified contract:
every light kind needs `inner_cone < outer_cone`, stated in the header and the guide, with a
trigger in public3d.md §14. The owner watched the 3D sandbox and reported the walker very good,
which closes M24's open by-hand item. The close changes documents only; the bar stands from
Step 7 at **2,070 of 2,071 tests**, one expected skip.

**M25 Step 7 is done (2026-10-02).** An external C99 mod, `beacon`, was built outside the
checkout against a relocated, read-only ReleaseSafe install and its header alone. Its content
half adds a solid pillar and a material; its native half retains an instance with a material
override, a light and a kinematic box, turns them from a system, and is refused when it tries
to destroy the host's floor. It ran on Metal (360 paced frames, none skipped, 4 lights and 46
draws against 3 and 44) and on null, loads content only without consent, and compiles for
Windows and Linux as C99 and as C++17. `docs/modding/3d.md` is written from it, and the files
extracted back out of the guide rebuild a byte-identical package and repeat the run.
`native-mods.md` and the modding index gained their v6 text. The header gained a comment
stating the light rules the mod tripped on; nothing else in the engine changed. The header
matrix and the nine-command bar pass: **2,070 of 2,071 tests**, one expected skip. The mod is
not committed. A person's by-hand watch remains unclaimed.

**M25 Step 6 is done (2026-10-02), qualifying `d0ec988` with no engine or API change.** An
earlier attempt was interrupted by the 50% CPU gate; its partial evidence is not relied on, and
the whole qualification was rerun fresh with the PC at about 5% CPU. Natively on Windows:
`abi-test`, `abi-public3d-test` and `sandbox3d-test` pass **178/178** on null Debug and null
ReleaseSafe, and `sandbox3d-test -Drhi=vulkan` ReleaseSafe passes **23/23**. From a relocated,
ACL-read-only ReleaseSafe Vulkan install with no Zig or SDK on `PATH`, three fresh desktop
processes on the Arc A750 run the tour with plinth and consented orbiter: two under
synchronization validation (logs contain only the enabled-checks information block), one with
all layers off. All pass every marker with zero skipped frames, and their **69,120-byte**
native traces are byte-identical (`d6ac3adfabc2c0c2`, the value Metal also recorded; observed,
not a cross-machine guarantee). Paced `abi.instances` median/p95 is 0.0009/0.0013 and
0.0008/0.0012 ms validated and 0.0007/0.0012 ms layers-off, below 0.05 ms; 1,024 instances
record 0.1498/0.1518 ms without a budget. `scripts/m25/windows.ps1` is the developer harness
and `windows_tests.ps1` proves its three refusals. The PC is packed up. The local nine-command
bar passes: **2,070 of 2,071 tests**, one expected skip. Linux stays compile-only; a person's
by-hand watch remains unclaimed.

**M25 Step 5 is done (2026-10-02), from `4ef1dda`.** `native.zig` owns the stable host/loader
and retained set, lent the existing orrery world, 3D content, camera snapshot and walk world.
`FOUNDRY_SANDBOX3D_NATIVE` grants up to 64 deduplicated package IDs for this run; malformed or
overflowing lists grant nothing. Only resolved selected entries can run code. The C99 fixture
is built against the installed header, with a header-byte dependency, and installed beside its
ordinary optional package. Its generated model has two authored materials; v6 creates a parent
and child, finds the floor, retains an overridden instance and point light, creates a matching
kinematic box and registers a fixed-tick system. The system reads the last propagated pose,
then writes the next parent rotation; no extra propagation or frame callback exists. F9 refuses
a world rebuild while native images have initialized, since their registrations cannot survive
it. Shutdown runs before all lent subsystems; unbind sweeps remaining owned objects.

**Evidence:** three new sample tests (four with the focused root) cover consent, real loading,
movement/visual-collision agreement, lit submission, actual player blocking, replay, cleanup,
and the 1,024-instance cost mode. Eight guard mutations fail and are restored. The complete
sample suite passes **23/23** on null Debug, null ReleaseSafe and Metal ReleaseSafe. Two fresh
processes on each of relocated, read-only Metal and null ReleaseSafe installs produce identical
**69,120-byte** native traces over 360 ticks (`d6ac3adfabc2c0c2`); Metal skips zero frames.
Orbiter stops the player after 0.5450 m; plinth after 0.1950 m. The relocated unconsented Metal
run loads four packages but no native code. Metal `abi.instances` median/p95 is 0.0014/0.0020 ms
for one orbiter (below 0.05 ms); 1,024 plinth instances record 0.0790/0.1064 ms without a budget.
Both generated assets reproduce byte-identically, with plinth bytes unchanged.

**Math pin, not a simulation change:** the full ABI links compiler-runtime sine definitions
into the optimized sample (`nm` confirms); base and mod walker tours now both use the existing
Zig-math pin `62ed8c026c20482c`. The existing Apple-math pin `fa431d9440d4cb2e` remains accepted,
as animation's tests already accept both providers. No third pin was introduced. Every
same-binary pose/palette replay is byte-exact; the player remains `cb99ccfcf2b6d6c3`.

The nine-command bar passes: **2,070 of 2,071 tests**, one expected skip; native/Metal and
Linux/Windows null checks and all three headless samples. Both ad-hoc macOS releases stage,
not public signed/notarized releases. No ABI/backend/shader or animation-arithmetic change,
Windows runtime proof, external guide or person's by-hand watch is claimed by Step 5.

**M25 Step 4 is done (2026-10-02), from `6ea6548`.** `props.zig` follows at most 256 merged
prop records, validating finite/bounded placement, yaw and positive scale; exceeding the bound
refuses the whole set. Missing/wrong-kind assets, skinned models and invalid records are omitted
with diagnostics and partial acquisitions released. Collision is optional and rigid: solid
props require scale 1, with size baked at import (ADR-0057); decorative props may be scaled.
Refresh retires old bodies/meshes/model references without resetting player/walker state.
`scripts/m25/make_props.py` byte-reproducibly generates the stone plinth's glTF; its ordinary
package declares a lit material, collision import and one prop, with no native/script code.
The tour checks a real model submission, a capsule cast against that prop and blocked ordinary
player movement; the existing player/walker replay stages remain unchanged.

**Evidence:** `sandbox3d-test` passes **20/20** on null Debug, null ReleaseSafe and Metal
ReleaseSafe; `sandbox3d-props-test` passes **5/5**, including its root, and ten meaningful guard
mutations fail and are restored. Regeneration is SHA-256 identical. Base/plinth null Debug
and relocated, read-only Metal ReleaseSafe tours pass with Zig/SDK off PATH and scratch user
data; player hash remains `cb99ccfcf2b6d6c3`, walker Debug `62ed8c026c20482c`, ReleaseSafe
`fa431d9440d4cb2e`. Plinth stops the player after 0.1950 m; both Metal tours skip no frames.
All nine bar commands pass: **2,067 of 2,068 tests**, one expected skip; native/Metal and
Linux/Windows null checks and all three headless runs are clean. Both ad-hoc macOS releases
stage, not public signed/notarized releases. No ABI/backend/native-consent change, PC runtime
claim, external-guide proof or person's by-hand watch is claimed. Step 5 remains next.

**M25 Step 3 is done (2026-10-02), from `97f8932`.** `render3d_client.c` is now a real C99
native mod: it checks all 28 v6 calls and their returned values, then reads a propagated world
matrix from a registered callback. `hostile3d_mod.c` goes through the real loader, checks null
parameters, each float poisoned with NaN/both infinities, values/enums/reserved bytes, content
and hierarchy refusals, stale handles, foreign objects and full ownership pools, and deliberately
refuses init. The loader releases its objects while leaving the host's and another mod's intact.
Before/after hierarchy snapshots, retained draws/lights, body values and a 120-tick character
replay agree. Three fixed-seed, reflected sweeps cover every v6 call with random handles, IDs,
float bits (including denormals), enums, capacities and null/valid pointers; all failed calls
preserve writable buffers. Native fixture builds explicitly depend on the header bytes.

**Evidence:** the v6 focused suite passes **21/21** in Debug; Step 3's isolated proof passes
**5/5** in Debug and ReleaseSafe. Four deliberate mutations (ownership, failed-call output
writes, cleanup owner and sweep coverage) fail and are restored. All nine bar commands pass:
**2,063 of 2,064 tests**, one expected skip; native/Metal and Linux/Windows null checks and
three 30-frame headless runs are clean. The installed consumer compiles as C99/C++17 on all
three targets. No production ABI/architecture change, Windows runtime claim, sample-native
hosting, external guide proof or Step 4 work was added.

**M25 Step 2 is done (2026-10-02), from `f81c82e`.** v6 has 261 calls: v5's 233 plus retained
instances/lights, a camera snapshot, hierarchy reads/writes, collision queries, primitive bodies
and characters. The host lends the services and owns bounded body/character ownership records.
Native init/shutdown and registered callbacks establish a host-managed thread-local caller,
restore nested scopes, and refuse unscoped 3D mutations. A scoped callback registration cannot
impersonate another mod. Refusal/unbind releases owned objects; character backing bodies cannot
be mutated through the body calls. Pointer, value, reserved-byte, enum, stale-handle and capacity
checks preserve outputs on failure; transform/light rotations normalize under ADR-0048.

**Evidence:** 16 focused tests pass in Debug and ReleaseSafe; ABI and focused Debug tests pass
**150/150**. Eighteen guard mutations fail as intended and are restored. The nine-command bar
passes; its final affected-area rerun gives **2,058 of 2,059 tests**, one expected skip, with
native/Metal and Linux/Windows null checks clean. The three headless sample runs passed before
the localized normalization fix, which changes only v6 calls unused by those samples. The
installed v6 header consumer compiles as C99 and C++17 on native, Linux and Windows targets.
No native Windows run or Step 3 proof is claimed.

**M25 Step 1 is done (2026-10-01).** `render3d.Instances` (`engine/src/render3d/instances.zig`)
is a bounded set of models by content ID (world matrix, up to eight slot overrides, visibility)
and of lights, each carrying an owner tag it never reads. `submit` adds the lights and then draws
the instances, in slot order, after the host's own. Lights a full frame has no room for, and
instances a reload made undrawable, are counted in two new `Stats` fields, never fatal. Every
refusal is named and holds nothing. Beyond §4: affine-only poses, no shadow-casting retained
lights, and `Content.slotCount`/`isSkinned`. Nine guards were verified by mutation. Bar:
**2,041 of 2,042 tests**, one expected skip; all four checks and the three headless runs pass.

**M25, Public 3D, designed and accepted (2026-10-01; accepted by the request for Step 1).** `FoundryApi_v6` is v5's 233 calls plus 28: mod-owned
retained instances and lights by content ID (no per-frame callback, since no mod code runs inside
the host's frame), the camera read, the engine-declared transform calls, raycast/shape-cast/
overlap, and mod-owned primitive bodies and characters; a mod may change only what it created.
No camera write, animation, runtime meshes/materials, shaders or Lua. `sandbox3d` would host a
content mod (`plinth`, via a new `prop` schema) and become the first sample to load native code
(`orbiter`, consented per run by `FOUNDRY_SANDBOX3D_NATIVE`). Eight steps; the PC is Step 6 under
the ordinary 50% rule; Linux compile-only.

**M24, Animation, closed (2026-10-01).** Step 1 was Claude's; Steps 2–7 were Codex's and were
re-verified before closing: their diffs match their Resolutions, every new test file is in the
graph, and the nine-command bar at `5f42362` passed with **2,035 of 2,036 tests**, one expected
skip. Step 8 reconciled `3d.md` (§5 has no skinned variant while skinning is on the CPU; §3's
table gains skeleton and clip; §9 and §10's row record the implementation), CLAUDE.md (`anim` in
§4.3's layers, `render3d`'s and `sandbox3d`'s grants, §4.1 and §9), `light.md`, and added dated
notes to ADR-0049 and ADR-0055. AGENTS.md's bar did not change. The PC holds no M24 work. The
M24-only 90% PC CPU permission has expired; 50% applies again.

**Left open at the close:** no person has yet watched the walker walk, turn, stop and
cross-fade (`zig build sandbox3d -Drhi=metal`); the PC's validation-on base `render.skin` p95
(0.5157 ms) is above budget while the ordinary runtime's (0.1317 ms) is within it, and the close
reads the latter; on the Mac, Debug and ReleaseSafe replay hashes differ by Step 1's `@sin`
finding, and both are pinned.

**M24 Step 7 is done (2026-10-01), from `3a909e5`.** The exact committed tree ran in a clean,
isolated Windows worktree with the pinned Zig and Vulkan SDK, below-normal priority and `-j2`.
CPU checks respected the M24-only 90% cutoff. The owner confirmed the PC was free before any
desktop tours. No engine, sample, shader, ABI or architectural change was required.

**Native suites:** Debug and ReleaseSafe each pass **270/274**, four platform skips:
`anim-test` **19/19**, asset **134/135**, author **97/100**, import-to-animation **4/4**,
sample **16/16**. ReleaseSafe Vulkan passes **293/293**: RHI **225/225**, renderer **65/65**,
skin/jobs **1/1**, model pairing/reload **2/2**. The sample's ReleaseSafe Vulkan integration
also passes **16/16**. Synchronization validation is required by the test devices; loader logs
show only Khronos validation inserted, with no validation errors/warnings or synchronization
hazards. The native install passes **131/131** build steps.

**Replay and bytes:** native sampling is `41a6ac0f9e3a4e42` in both build modes (a temporary
hash-print probe was restored exactly). All eighteen compiled model assets—thirteen meshes,
two collision meshes, one skeleton and two clips—are byte-identical to the accepted Mac
install; the entire thirty-file models tree agrees. Relocated ReleaseSafe desktop tours,
outside the worktree with scratch APPDATA and Zig/SDK off PATH, pass base/dusk with
synchronization validation and base with all layers disabled. All three reach nine waypoints
in 2,100 ticks, exercise both clips/cross-fades and replay byte-exactly as `62ed8c026c20482c`.
The player stays `cb99ccfcf2b6d6c3`; no frames skip and no skin draw drops for budget.

**Paced PC costs:** the ordinary layers-off one-walker run has animation median/p95
**0.0349/0.0509 ms**, skin **0.0925/0.1317 ms**; both budgets pass. Validation-on base has
skin p95 **0.5157 ms**, above 0.25 ms, and that diagnostic result is retained, not hidden;
validated dusk has **0.2463 ms**. Sixteen walkers with validation, culling off and no workers,
600 frames: animation **0.3023/0.3284 ms**, skin **0.3688/0.4017 ms**, all 5,760 vertices,
zero budget drops. Sixteen has no budget and no GPU-skinning work was authorized.

All nine local bar commands pass: **2,035 of 2,036 tests**, one expected skip. Unchanged
Metal, release-staging and earlier guard-mutation evidence remains accepted; Linux is
compile-only. Two PowerShell harness issues (ordinary stderr treated as failure and a missing
desktop exit code) were corrected, rerunning only the affected incomplete evidence.
The PC's task, isolated worktree/artifacts and task-owned transfers are removed; its original
repositories, games and shared tool/cache installs are untouched. Proof logs/assets are retained
in local ignored scratch. Step 8 has not begun; this completion is local, not pushed.

**M24 Step 6 is done (2026-10-01), from `1dd2ea8`.** `scripts/m24/make_character.py` generates
a 1.7 m, 19-joint, 360-vertex glTF with blended influences and named idle/walk clips;
regeneration is SHA-256 identical. An independent `sandbox3d:walker.main` record supplies
the model, bounded waypoints, 0.6 m/s speed and 0.25 s cross-fade. `walker.zig` owns the patrol
and pose buffers, borrows current asset values only during evaluation, derives time from
ticks, and uses a second collision character. Its layer and the player's mask ignore each
other. Unchanged records preserve playback/feet across asset refresh; changed records reset
the patrol and proof counters. Missing/invalid assets or named clips disable the walker safely.

**Evidence:** `sandbox3d-test` **16/16**, null Debug/ReleaseSafe and Metal ReleaseSafe.
Two new package-level tests cover every setting refusal, current-value validation, every-tick
pose/matrix equality, healthy rig/clip/mesh reloads, missing named clips, failed candidates,
incompatible clips and disabled cleanup. Sixteen mutations fail and are restored. The
2,100-tick tour reaches nine waypoints, uses idle/walk/cross-fade and replays in a fresh world.
Mac hashes are `62ed8c026c20482c` (Debug) and `fa431d9440d4cb2e` (ReleaseSafe); the build-mode
math distinction from Step 1 still applies. Player replay stays `cb99ccfcf2b6d6c3`.
The null tour and relocated ReleaseSafe Metal tours (base and dusk, Zig/SDK off PATH) pass.

**Paced Mac costs (median/p95, ms):** one walker, base: animation **0.0043/0.0050**,
skin **0.0171/0.0223**; dusk: animation **0.0236/0.0285**, skin **0.0853/0.1073**.
Both single-walker p95 budgets pass. Sixteen independently sampled walkers, culling off,
600 frames: animation **0.1872/0.2037**, skin **0.2841/0.3155**; all 5,760 vertices draw,
no budget drops. There is no sixteen-walker budget and no GPU-skinning work was begun.

All nine bar commands pass: **2,035 of 2,036 tests**, one expected skip. Both ad-hoc macOS
releases stage; this is not public signing/notarization. Final review's localized changed-record
counter reset passed affected null/Metal tests; the wider bar was not restarted. No Windows
job ran; Linux remains compile-only. No new ADR, ABI, shader or engine animation component.
A person's watch/turn/stop/cross-fade check is not claimed. Step 7 has not begun. This commit
is local; no push was requested.

**M24 Step 5 is done (2026-10-01), from `cca0071`.** Skinned meshes retain aligned CPU bind
positions/normals/tangents, influences and joint bounds; only static streams and indices are
uploaded at residency. Mesh/model draws copy validated affine palettes at submission.
Posed bounds include the accepted weight-sum tolerance; camera/shadow survivors share one
submission-ordered budget (`max_skinned_vertices`, default 262,144), one job-based evaluation
per draw, and the same per-instance stream offsets in both passes. Frame storage is lazy and
fixed-capacity. Stats and the overlay report skinned draws/vertices and budget drops.
`app.renderScene` times the idempotent `prepareSkin` seam as `render.skin`; neither renderer
nor workers read a clock. Models retain skeleton/clip asset handles, expose current borrowed
payloads, and preflight mesh/rig/clip compatibility after reload. Stale resident handles return
`InvalidMesh` before any part is submitted. No new ADR, shader, RHI interface, ABI or sample work.

**Verification:** renderer suites **65/65 null and 65/65 Metal**, Debug and ReleaseSafe;
M24 model pairing/reload tests **2/2** in both modes; the actual renderer's skin output is
byte-identical under serial, reversed and four real workers (**1/1**, both modes). Metal's
bent strip matches an independent CPU reference lit and in shadow at 1×/4×, with positive
pixel witnesses, ring reuse and a separate two-instance offset proof. Allocation refusals,
budget/culling, copied palettes and failed-upload cleanup pass. Eighteen mutations fail and
are restored. All nine bar commands pass: **2,033 of 2,034 tests**, one expected skip.
Vulkan whole-graph Windows/Linux and optimized Windows checks pass (160/160 steps each);
the unchanged backend/shader proofs from Step 4 remain accepted. A localized stale-handle
fix passed affected model tests and the cached test graph without restarting unrelated checks.
No Windows job ran. No content, asset kind or release description changed, so no restaging.
Native Vulkan remains Step 7; Linux compile-only. Step 6 has not begun.

**M24 Step 4 is done (2026-10-01), from `24f06c9`.** `rhi.FrameVertexBuffer` owns a fixed
upload/device-local vertex pair per configured frame slot. `update(frame, bytes)` refuses
closed/stale/wrong-slot/wrong-surface frames, empty/oversized prefixes, repeated updates and
dead owners. It unmaps staging before the copy, records explicit copy/vertex-read barriers,
and submits before returning the frame's ordinary vertex handle. Capacity never grows;
no mapping escapes and no completion timeline is duplicated. All frame data is collected
before the one update; draws select instances by offsets into the written prefix. Failed
recording consumes the update and discards unsubmitted work; ordinary backend retirement
owns unfinished uses. Metal now keeps the open-frame bit null/Vulkan already had, clearing
it before every end path. No backend interface, public ABI, shader, renderer or sample change.

**Verification:** six new null tests cover the contract, all allocation refusals, injected
submission failure cleanup, supported 1/2/4-slot rings and the legal draw protocol. Focused
RHI suites pass **174/174 null and 195/195 Metal**, Debug and ReleaseSafe. Metal's twelve-frame
pixel proof changes positions and colours, reuses two waited slots, and retires vertex buffers
before the final readback wait. Ten guard/protocol mutations fail and are restored. All nine
bar commands pass: **2,021 of 2,022 tests**, one expected skip. All five Vulkan compile checks
pass, including both target backend/whole graphs and optimized Windows. Native Vulkan remains
Step 7; Linux is compile-only. No Windows jobs ran in Step 4, and releases did not require
restaging because no content, asset kind or release description changed.

**M24-only owner permission:** background Windows tests may run while the owner plays;
the CPU-use refusal cutoff is 90%, replacing 50% for this milestone only. Keep below-normal
priority, `-j2`, isolated worktrees and no focus-taking or game interruption. The exception
expires at M24's close; it does not change the permanent rules. Step 7 is complete.

**M24 Step 3 is done (2026-10-01), from `2ca17fb`.** `author/gltf/skin.zig` closes the
used skin's hierarchy, preserves sibling order, remaps influences, retains joint names and
translates named STEP/LINEAR TRS clips without resampling. The compiler emits checked
`<model>.skeleton` and `<model>.clip<i>` records, `.fskel`/`.fanim` assets and `.fmesh` v2 with
model-bind-space joint bounds. It diagnoses malformed accessors, influences, rigs and keys;
weight normalization and dropped non-skeleton/morph/animated-ancestor channels are counted
warnings. JSON counts and import-wide keys are bounded, and allocation failures clean up.

**Resolution:** glTF's omitted inverse-bind default is identity, correcting §7's mistaken
inverse-rest claim before implementation. Skinned mesh-node transforms are ignored; the
skeleton root applies ancestors and `front` once, and skinned parts are identity. A mesh
shared between rigid and skinned placements is refused with an export fix. Opt-in collision
uses the rest-pose skin matrices. No RHI, renderer, ABI, sample or playback functionality.

**Verification:** 100/100 author tests and 4/4 `animation-import-test` tests pass in Debug
and ReleaseSafe. The separate cross-layer test joins imported assets to Step 1's sampling
and skinning kernel against a known pose, with and without `front`, without granting `author`
an `anim` dependency. Fourteen guard mutations fail and are restored. All nine bar commands
pass: **2,015 of 2,016 tests**, one expected skip. Both ad-hoc macOS releases stage (not public
certification); SHA-256 matches every pre-step room/course/crate mesh and collision asset.
Windows runtime and cross-host import-byte comparison remain Step 7; Linux is compile-only.
Step 4 has not begun.

**M24, Animation, is accepted (2026-10-01):** the owner's request for Step 1 accepted
`docs/design/animation3d.md` §15 and ADR-0058. A new L1 module, `anim`, samples skeletons and
clips into poses at the fixed step; skeletons and clips are compiled assets imported from glTF;
skinning is linear-blend on the CPU, drawn by `render3d` with the existing shaders; `sandbox3d`
gains a generated character that patrols the room. Eight steps, the PC in Step 7, nothing in
the ABI. It corrects `3d.md` §5: no skinned shader variants are built while skinning is on the
CPU.

**M24 Step 2 is done (2026-10-01), from Claude's verified `3b320ab` baseline.** `asset` has
canonical, bounded `.fskel`/`.fanim` v1 readers/writers, arbitrary-alignment borrowed views,
aligned owned copies and host-registered loaders. `foundry:skeleton` and `foundry:animation`
derive from those extensions through the existing kinds table; an end-to-end package test
loads them by ID. `.fmesh` v2 carries `uint8x4` joints, `float32x4` weights and joint bounds;
validation refuses incomplete skin metadata, invalid influences and non-conservative boxes.
The writer still emits identical v1 mesh bytes for unskinned geometry. `foundry:model` v2
appends optional `skeleton` and named `clips`, and compiled v1 records still load unchanged.

**Resolution:** joint boxes are in model bind space, not joint-local bind space, because §8's
skin matrices accept model bind-space points. Recompiled package bytes may change with the
additive schema; existing mesh bytes and existing compiled model compatibility do not.
Skin residency/evaluation and model/skeleton/clip pairing remain later steps; nothing in the
ABI, RHI, sample or glTF importer changed.

**Verification:** 135/135 asset, 92/92 author and 57/57 renderer focused tests pass in Debug
and ReleaseSafe. Eleven added asset tests cover canonical hashes/round trips, malformed input,
unaligned views, copied ownership, all allocation failures, maximum joint count and model v1
compatibility. Thirteen guard mutations fail and are restored. All nine bar commands pass:
**2,003 of 2,004 tests**, one expected skip; native/Metal/Linux/Windows compile checks and all
three headless samples are clean. Both ad-hoc macOS releases stage. Claude's baseline proofs
were accepted, not repeated as a separate audit. Windows runtime remains Step 7; Linux is
compile-only. Step 3 has not begun.

**M24 Step 1 is done (2026-10-01).** `engine/src/anim/` exists at L1 on `core` alone, with
`zig build anim-test`:
- `Skeleton` and `Clip` as borrowed values, each with a `validate` that refuses by name;
- `sample`, `wrap`, `clamp`, `blend`, `modelMatrices` and `skinMatrices`;
- the linear-blend kernel `skin`, over a vertex range, and `validateInfluences`.

It has 19 tests with no device and no asset: every refusal, sampling and matrices against
hand-computed values, skinning against a hand-computed strip and an independent `f64`
reference within 1e-5, chunked `Jobs` byte-identical to one call, and a 1,200-tick replay that
is byte-identical within a process. Six guards were verified by mutation.

One toolchain finding is recorded in the Resolution: the replay's hash has two values on the
Mac, because `@sin` binds to the system's routine in an optimised arm64 macOS build and to
Zig's own everywhere else, and they differ in the last bit on some inputs. The test pins both.
Nothing in `core` changed. Step 7 records the PC's value.

The nine-command bar passes, every command exiting 0. `anim-test` reports 19 of 19 in Debug and
ReleaseSafe, and for x86_64 under Rosetta. The whole graph's total was not re-counted; the 19
are added to the 1,972 declared at M23's close. No ABI change. Linux is compile-only.

**The owner's answers on M23 (2026-10-01):**
- **Budgets are read inside the paced frame loop.** On that reading the PC is well under the
  0.25 ms move budget and the Mac sits on it (p95 0.243–0.254 ms). The trigger for specialised
  collision routines is therefore at its threshold on the Mac. Nothing was started; scheduling
  it is still the owner's decision.
- **The hand check:** the owner walked with the keys and saw it work. Mouse look and a live
  reload by hand are not recorded.

**M23 Step 7 is done (2026-10-01).** The close:
- rewrote the multi-riser unit test on the course's stairs, so reverting the movement-cast
  refinement now fails it (60 of 61);
- removed two repeated, identical queries from a character move, with no answer changed: the
  tour's replay hash is still `cb99ccfcf2b6d6c3` on both machines;
- re-ran the changed controller on the PC: `physics3d-test` 61 of 61 in Debug and ReleaseSafe,
  `sandbox3d-test` 14 of 14 and the five-run validated Vulkan tour, then packed the PC up;
- reconciled `3d.md` §8 and §10, ADR-0051, ADR-0055 (a dated note) and ADR-0057, CLAUDE.md
  §4.1/§4.3/§9, the roadmap and the design index.

The nine-command bar passes. The declared count is unchanged at 1,972, with 1,971 passing and
one expected skip. No ABI change, no overlay grant. Linux is compile-only.

**M23 Step 6 is done (2026-10-01).** The pushed Step 5 tree (`8d5a735`) ran natively on the
Windows PC from a clean checkout; x86_64 showed nothing to fix and no file changed.
- **Suites:** `physics3d-test` 61 of 61 in Debug and ReleaseSafe; `asset-test` 123 of 124;
  `author-test` 88 of 91; `sandbox3d-test` 14 of 14; the whole test graph exits 0 on the default
  backend and on `-Drhi=vulkan` under validation.
- **The tour:** windowed on Vulkan from a relocated ReleaseSafe install, five runs (base and
  dusk validated, base twice plain, dusk with all layers off), all exit 0 with `tour: pass`.
  Validation reports no error or warning. The replay is byte-identical, hash
  `cb99ccfcf2b6d6c3`, the same as the Mac's.
- **Cost on the PC:** paced p95 0.12–0.13 ms (one run 0.20 ms), unpaced p95 0.106–0.115 ms,
  both under the 0.25 ms budget. The Mac's paced p95 stays over it; that reading is still the
  owner's call.
- **Not done:** a person has not walked, looked or live-reloaded by hand on either machine.
- The PC is packed up. Linux is compile-only.

**M23 Step 5 is done (2026-09-30).** Codex wrote most of this step before running out; Claude
finished it. `sandbox3d` has a first-person walk:
- **The record:** a separate, validated `walk` record, `sandbox3d:walk.main`. The dusk mod does
  not override it, so dusk walks as the base does.
- **Collision:** the room's import (plant excluded) and a new course model. The course is four
  0.15 m steps to a platform, a 25° ramp and a 55° ramp.
- **Controls:** F3 walk/orbit, WASD, arrows, right-mouse look, gravity and respawn.
- **Other:** reload follows the collision records, and the profiler has a `character` zone.
- **The tour:** `FOUNDRY_SANDBOX3D_WALK=tour` runs floor, steps, ramp, steep slope and wall
  slide, then a byte-exact fresh-world replay: 495 ticks, hash `cb99ccfcf2b6d6c3`.

**Resolution:**
- Claude fixed the package test, which read the walk's `collision` field by a wrong hard-coded
  index; `build.zig` now selects the package by name.
- **A record correction:** Codex's multi-riser unit test does not isolate the movement-cast
  refinement. Reverting the refinement passes 61/61 physics tests and fails only the package
  tour, which is in `zig build test`.

**Verification:**
- `tour: pass` headless on null, and windowed on Metal from a relocated ReleaseSafe install,
  with dusk both off and on; the replay hash is identical.
- A scripted F3 switched cameras. A person has not yet walked, looked or live-reloaded by hand.
- Both ad-hoc macOS releases stage.

**Cost, measured on the Mac at ReleaseSafe:**
- Unpaced, the same moves have a median of 0.082 ms and a p95 of 0.139 ms.
- Inside the paced 60 Hz frame loop: median 0.15 ms, p95 0.30–0.32 ms. **That is above §11.4's
  0.25 ms budget.** The difference is CPU clock state, so the specialisation trigger was not
  acted on, and **the reading of the budget is the owner's call.**

The nine-command bar passes **1,971 of 1,972 tests**, one expected skip, with native, Metal, both cross checks and all three headless samples. There is no ABI change and no overlay grant.
Windows is Step 6; Linux is compile-only.

**M23 Step 4 is done (2026-09-30).** Characters are generational handles owning ordinary
kinematic capsule bodies, with explicit validated dimensions and movement limits. The controller
depenetrates by the deepest ordered contact, continuously casts and slides, steps only onto
walkable ground, snaps down, and reports ground/ceiling/walls, actual step rise, depenetration,
stuck state and truncated hit-buffer totals. Teleport clears ground; removal retires the body.
Character pairs use symmetric filters and never push or change the other character. Moves
allocate nothing, own no velocity/time, and refuse invalid moves without changing body state.

**Resolution:** only controller ground/landing probes prefer a walkable face at a coincident
same-body edge; boxes require a witness on that face. Public queries and movement-cast tie
rules stay unchanged. A step checks the landing surface height as well as the feet's rise,
preventing repeated partial climbs onto a too-high tread. Skin is applied once by the cast.
The full detail is in the dated Step 4 Resolution; no new ADR or architecture redesign.

**Verification:** seventeen added character tests cover every §11.2 scenario and the
1,200-tick mesh-course replay (both per-tick bytes and hash), lifecycle/allocation failures,
allocation-free moves, boundaries and edge/hidden-floor regressions. **60/60 physics tests**
pass in Debug and ReleaseSafe. Ten guard mutations fail and are restored; a passing box-witness
mutation exposed a fixture that did not isolate that guard, corrected before acceptance.
The final nine-command bar passes **1,967 of 1,968 tests**, one expected skip, with native,
Metal, Linux/Windows cross checks and all three headless samples clean. No ABI, sample,
asset-kind, release, platform or renderer changes; their conditional proofs are not triggered.
Windows runtime qualification remains Step 6, Linux compile-only. Step 5 has not begun.

**M23 Step 3 is done (2026-09-30).** `asset.collision_mesh` reads borrowed, unaligned `.fcol`
v1 views, writes canonical geometry, and supplies a host-registered loader whose aligned CPU
arrays outlive the registry's temporary source bytes. `foundry:collision_mesh` is an ordinary
source asset; hand-placed `.fcol` files derive through the kinds table. `foundry:model_import`
v2 appends default-off `collision` and optional `collision_exclude`. Enabled imports emit one
`<model>.collision` asset from the default scene in node/primitive/index order, with the visual
import's flattened scale and front transform. Every matching named subtree is excluded, typos
and empty results are refused, and degenerate triangles produce one counted warning. v1 records,
bare glTF and default-off imports derive no collision. Nothing enters the ABI or the sample.

**Verification:** **124/124 asset** and **91/91 author** focused tests pass, including the
`.fcol` fixture pin `c854ac2cc345318d`, copied ownership/allocation failures, malformed inputs,
transform/exclusion proofs, v1 defaults and package-to-loader integration. Ten guard mutations
failed and were restored; the finite-bounds mutation exposed a missing NaN-bounds case, now
covered. The final nine-command bar passes **1,950 of 1,951 tests**, one expected skip; Metal,
both cross-target checks and all three headless samples pass. Both ad-hoc macOS releases stage.
The eight room meshes, crate mesh and complete `sandbox3d.fpk` match the Step 2 baseline byte
for byte. Windows runtime qualification remains Step 6; Linux remains compile-only.

**M23 Step 2 is done (2026-09-30).** `World.addMesh` validates and copies geometry behind a
generational `MeshHandle`, builds a deterministic median-split BVH, and reserves query scratch.
`removeMesh` refuses referenced geometry; every body creation/setter path keeps meshes static.
Raycasts, shape casts, overlaps and contacts query two-sided triangles through the existing
rounded-core narrowphase, with face normals and original triangle identity. Overlap lists a
mesh body once; contacts lists each penetrating triangle. Results and ties follow body then
triangle order, independent of the tree's spatial traversal; steady-state queries allocate nothing.

**Verification:** reconciled Claude's design/Step 1 commits `1de8f11`..`c1ac0ff` against the
clean handoff and ran the required baseline bar once (1,927/1,928 tests, one skip). Added twelve
mesh tests: **43/43** focused tests pass in Debug and ReleaseSafe, including rotated analytic
answers, deep contacts, zero-thickness tunnelling, a 1,024-triangle brute-force oracle/replay,
ownership, allocation failure, validation, ordering and buffers. Four guard mutations failed
and were restored. The final nine-command integration bar passes **1,939 of 1,940 tests**, one
expected skip; Metal and both cross-target checks and all three headless samples pass.
The dated Step 2 Resolution records scratch ownership, validation diagnostics, `setKind`'s
named refusal and the exact-plane ray orientation correction. Nothing enters the ABI or assets;
Windows runtime qualification stays Step 6, Linux compile-only. No Step 3 work begun.

**M23 Step 1 is done (2026-09-30).** The owner's request for Step 1 accepted the design and
ADR-0057, which are recorded in the design's status, the ADR and CLAUDE.md §4.1/§4.3. The new L1
`physics3d` module is on `core` alone and granted only to `sandbox3d`. It has:
- spheres, capsules, boxes and ref-counted point-set hulls;
- rigid poses validated through `Quat.validated`;
- static and kinematic bodies with symmetric layer/mask filters, and triggers expressed as layers;
- one rounded-core narrowphase: GJK distance with a face-plane normal, conservative-advancement
  casts and EPA, each with a fixed budget;
- allocation-free `raycast`, `shapeCast`, `overlap` and `contacts` in handle order, with ties to
  the lower handle and buffers that report totals.

Implementation corrections are in the design's Step 1 Resolution: GJK tolerance 1e-6 m, the core
rotation tolerance, the landing rule, and `InvalidQuery`. Two guards were verified by mutation.
Test tolerances scale with the frame's `f32` resolution. The nine-command bar passes, and
`zig build test` passes **1,927 of 1,928 tests with one expected skip**, 31 more than M22's close.
Nothing enters the ABI, and the overlay is not granted `physics3d`.

**M23 design (2026-09-30).** Collision in seven steps: a new L1 `physics3d` on `core` alone,
with rigid poses, static and kinematic bodies, layers and masks, and spheres, capsules, boxes,
point-set hulls and copied two-sided triangle meshes behind one rounded-core GJK/conservative-
advancement/EPA narrowphase, with raycasts, shape casts, overlaps and contacts (Steps 1–2);
`foundry:collision_mesh` and `.fcol` v1 in `asset`, derived as `<model>.collision` by
`foundry:model_import` v2's opt-in `collision` and name-checked `collision_exclude` (Step 3,
ADR-0057); a character controller with depenetration, slide, walkable-only step-up, snap-down,
ground and ceiling judged by surface normals, and no pushing (Step 4); `sandbox3d` walking in
first person through the lit room plus a new steps-and-ramps course, its settings in a separate
`sandbox3d:walk` record so the whole-record dusk override is untouched, and a scripted tour that
proves the exit condition headless and windowed (Step 5); the PC natively and on Vulkan
(Step 6); the close (Step 7). Pointer capture is deferred to M26, so Linux stays compile-only.
Nothing enters the ABI. Verified before designing: Codex's M22 commits `001e208`..`a0f8d73` pass
the full nine-command bar at `a0f8d73`, 1,896 of 1,897 tests with one skip, as recorded.

**M22 Step 8 closes the milestone (2026-09-30).** Documentation and pack-up only; the code
remains Step 7's `b898c09`. Reconciled the parent 3D, meshes, renderer, RHI and overlay designs
with the implemented material v2, lit import, photometric units, HDR/tone-map recording,
sampled depth/comparison/bias contracts and light/shadow statistics. ADR-0052 has an append-only
pass-order clarification; accepted ADR-0056 is indexed in CLAUDE.md. Roadmap and design index
mark completion; `AGENTS.md`'s bar is unchanged.

**Exit met:** the content-only dusk mod changes the relocated lit room on Metal and Vulkan
without code or rebuild, and its compiled override changes a sampled pixel by the reference's
amount at 1×/4×. The prior native GPU/import/relocation/release proofs remain accepted.
The full nine-command close bar passes **1,896 of 1,897 headless tests**, one expected skip;
**1,979 declared**. Linux remains compile-only under `3d.md` §10.2; no Linux-specific runtime
trigger arose, and this is not a claim of Mesa runtime qualification for M22.

**Packed up:** archived the M22 Windows proof evidence locally, then removed only the two
agent-owned M22 proof folders and their helper. No proof process or Step 7 scheduled task
remains. Other Windows folders and pre-existing checkout edits are untouched. Tag `m22`
and the completion commit are pushed at the owner's request. No M23 work begun.

**M22 Step 7 is done (2026-09-30).** `sandbox3d`'s imported room, crates and orrery are
lit; its code-built cube has normals and a lit material. The sample's config supplies EV100,
ambient luminance and a bounded ordered light list, with one directional shadow and two point
lights. Invalid lighting falls back as a whole without reaching the renderer. Installed and
user packages go through `app.ModSet`; `FOUNDRY_SANDBOX3D_PACKAGES` explicitly selects mods,
and headless runs ignore ambient user mods unless that selection is present. `--shadows=off`
disables the map, and the profiler shows lights, shadow draws and shadow culls.

**Dusk is content only:** `samples/sandbox3d/testdata/mods/dusk/` compiles through `fpack`,
overriding the complete config and floor/wall materials. The 3,558-byte package is byte-identical
on macOS and Windows. Relocated ReleaseSafe installs on Metal and Vulkan each passed all eight
base/dusk × shadows on/off × 1×/4× cases, with captures, resizing, minimising/restoring and exit 0.
The PC's synchronization validation is clean; loader diagnostics show only Khronos validation.
A separate no-layer run works with Zig/SDK off PATH. Absolute-deadline sample pacing measures
16.665 ms median on Metal and approximately 16.67 ms on Vulkan. Shadow cost is recorded as CPU
world-pass recording time, not a GPU timestamp (Resolution: `light.md`, Step 7).

**Verification:** the compiled-mod pixel integration matches the CPU oracle at 1×/4× on both
GPUs (±2/255 Metal, ±3/255 Vulkan). Metal integration passes 68/72 with four expected skips;
Windows focused integration/sample tests pass 79/83 with four expected skips. The lighting
reader's final targeted tests pass 11/11 on both hosts; three deliberate guard mutations failed
and were restored. The complete nine-command bar passes **1,896 of 1,897 headless tests**,
one expected skip; **1,979 declared**. Both ad-hoc macOS releases stage successfully.
No new dependency, ABI change or architectural ADR. Earlier renderer proofs remain accepted.

Step 8 followed this handoff and closed M22, as recorded above.

**M22 Step 6 is done (2026-09-30).** Windows/Vulkan qualifies Steps 1, 3, 4 and 5 on
the Intel Arc A750 (driver 101.8991, Vulkan 1.4.356), including the required
`depthBiasClamp` feature. The renderer/reference suite passes **56/56**: sampled depth
and hardware comparison, fp16 HDR blending/resolve/sampling, unlit tone mapping, lit
materials and directional shadows at 1×/4× match the CPU oracle within ±3/255.
Required synchronization validation reports no warnings or errors; loader diagnostics
confirm only the Khronos validation layer was inserted, with installed implicit layers
disabled through their own controls as well as the loader filter.

**Integration:** the PC's complete `zig build test -Drhi=vulkan -j2` graph passes
**1,926 of 1,945 tests, nineteen expected skips**. Independent native `fpack` builds
of the full lit fixture (all five texture slots, emissive strength and tangent streams)
produce a byte-identical 2,803-byte package and `.fmesh` on macOS and Windows.
The local nine-command bar passes **1,894 of 1,895 headless tests, one expected skip**;
the declaration count remains **1,977**. No code, dependency, ABI or architectural change
was needed. Linux remains compile-only. The PC proof used a fresh archive of `b1c1002`,
leaving pre-existing checkout edits untouched. Resolution: `light.md`, Step 6.

Step 7 followed this handoff and is now complete, as recorded above.

**M22 Step 5 is done (2026-09-30).** One directional light casts into a lazily allocated
reversed-Z `depth32_float` map. `Config.shadow_size` accepts 0/1024/2048/4096 (default
2048), with finite constant/slope/clamp bias and a 1.5-texel geometric-normal receiver offset.
`lighting.fitShadow` computes the rotation-invariant minimal frustum sphere, reserves the
snap margin, rounds its centre to whole light-space texels, and extends depth toward
overlapping casters. Selection sees all submitted draws, including camera-culled objects;
opaque and masked materials cast, blend and disabled materials do not. Opaque fetches
position alone; mask uses texture/factor/vertex alpha, preserving mirroring and cull mode.
Lit shaders filter nine bilinear comparison taps and shadow only the chosen directional
light. Shadow, world and tone-map passes leave their resources in the declared states.

Candidate resource creation is refusal-safe. Caster groups bind the fallback rather than
the depth attachment, and abandoned preparation leaves the next unshadowed frame healthy.
`sandbox3d --shadow-proof` shows a cube's shadow on a lit plane as its camera orbits;
the ordinary room stays unlit until Step 7. ReleaseSafe Metal proof runs exited 0 at
1× (600 frames) and 4× (900 frames), with a 4× capture.

**Verification:** **1,894 of 1,895 headless tests, one expected skip; 1,977 declared.**
The full Metal graph passed **1,904 of 1,915, eleven expected skips**, including the
56-test renderer/reference suite. Shadow readbacks match ambient-only/full-light CPU
values within ±2/255 at 1×/4×; moving off-camera casters, reflection, texture/factor/vertex
mask holes, non-casters, disabled maps, fit/snap, allocation failure and abandoned-frame
recovery pass. All **12** guard/reference/shader mutations failed and were restored.
The complete bar, the explicit headless shadow proof and all five Vulkan compile checks
passed. No ABI or dependency change; backend execution and presentation are unchanged.
Resolution: `light.md`, Step 5.

Step 6's completed Windows runtime proof is recorded above. Step 7's lit-room/mod/profiler
implementation remains next.

**M22 Step 4 is done (2026-09-30).** `foundry:shading.lit` is registered beside unlit,
without a renderer branch by content ID. Checked, copied variant descriptor slices replace
the fixed tables: lit has eight optional-stream vertex variants and four fragment variants.
The shared material layout holds a pinned 64-byte uniform and five independently sampled
textures, with sRGB/linear white and flat-normal defaults. `MaterialDesc` carries the complete
version 2 field set; the model's read set gates lit-field validation and texture resolution. Lit draws require
normals, and normal-mapped draws also require tangents.

The MSL and GLSL models implement glTF Appendix B's metallic-roughness BRDF, directional,
point and spot lighting, analytic split-sum ambient, ambient-only occlusion, emission and
pre-exposure. Reflected transforms preserve inverse-transpose normals and tangent handedness.
The analytic ambient fit's small negative undershoot for black metals is clamped to zero.
`Content` holds and refreshes all five texture slots, including aliases, keeps material
handles stable across reload, and reports non-default unread authored fields once per entry.
Bad values, unknown models and wrong slot colour spaces retain the magenta-placeholder policy.

**Verification:** **1,886 of 1,887 headless tests, one expected skip; 1,969 declared.**
The full Metal graph passed **1,896 of 1,907, eleven expected skips**; the final affected
renderer/reference checks passed **48/48** on null and Metal. Plane and box readbacks agree
with the CPU oracle within ±2/255 at 1× and 4×; textured normal maps, mirrored transforms,
mask discard and blend pass too. All **15** guard/shader/readback mutations failed as intended
and were restored. The complete bar, all five Vulkan compile checks and both ad-hoc macOS
release configurations passed. Both artifacts carry the ambient fit's permission notice in
`THIRD_PARTY_NOTICES.txt`. Resolution: `light.md`, Step 4.

**Next: Step 5, the directional shadow.** No shadow fit, caster pass or lookup was added;
Windows runtime proof remains Step 6 and sample lit content remains Step 7. No ABI change.

**M22 Step 3 is done (2026-09-30).** `render3d` accepts at most 16 ordered, validated lights
per frame, including the single-directional-caster refusal. `FrameView` carries exposure,
ambient and shadow distance; `lighting.zig` packs the pinned 1,216-byte uniform and provides
the Neutral/exposure/attenuation/cone reference. The frame layout has a fallback sampled depth
texture and comparison sampler; shadow lookup is still disabled. World pipelines write
`rgba16_float`, directly at 1× or resolved at 4×. `recordFrame` records world then tone map,
with HDR left sampleable and the surface ready for overlay or presentation; `app.renderScene`
prefers it and retains its legacy recorder path. Construction and resize have refusal-safe
cleanup. The 112-byte draw constants include raw cofactors; the design now explicitly requires
Step 4 to preserve the inverse-transpose direction under reflection.

Unlit Metal readbacks pass against the CPU curve, including depth, textures, mask/blend,
mirroring, culling, bright HDR, orientation and exposure independence, at 1× and 4×. The
imported and code-built quad still agree. All 13 guard/packing/shader mutations failed and
were restored. **The bar: 1,877 of 1,878 headless tests, one expected skip; 1,960 declared.**
The full Metal graph passed **1,887 of 1,898, eleven expected skips**; all five Vulkan compile
checks, the real-window Metal sample and both release configurations passed. The adapted
Neutral curve has pinned Apache-2.0 attribution in both artifacts. `zig build render3d-test`
is the focused check, with `-Drhi=metal` for readbacks. **Next: Step 4, the lit shading model
and material resolution.** BRDF/ambient reference work belongs to it; shadow fit/snap and
rendering remain Step 5, Windows runtime proof Step 6. Nothing enters the ABI.

**M22 Step 2 is done (2026-09-29).** `foundry:material` version 2 appends all §5.1 lit fields
with defaults while preserving version 1's unlit interpretation. `asset.Mesh` validates tangent
streams as finite unit `float32x4` with an exact ±1 sign. glTF import now emits lit materials,
`KHR_materials_unlit`, emissive strength, and every supported material texture in its proper
colour space; it refuses absent normals or tangents, unsupported texture coordinates, images
used in both colour spaces, and malformed lit values with actionable diagnostics. A full lit
fixture compiles into Foundry records and a tangent-bearing `.fmesh`. The existing `sandbox3d`
scene is explicitly unlit in its reproducible generator until the lit renderer and sample steps.
Mapped authored materials remain validated at draw time, because their shading is not described
by the imported glTF material. Guard mutations failed and were restored. The required bar passed:
**1,866 of 1,867 headless tests, one expected skip; 1,949 declared**. Both macOS release
configurations staged. Step 3's completed HDR frame, lights and `recordFrame` handoff is above.

**M22 Step 1 is done (2026-09-29).**
- **The RHI can express the light passes:** single-sampled `depth32_float` may be a sampled depth
  attachment; bind-group layouts distinguish depth/colour textures and comparison/filtering
  samplers; samplers carry an optional comparison function; depth pipelines carry finite constant,
  slope and clamp bias; and depth-only pipelines and passes are legal.
- **Null refuses the mismatches:** sampled multisampled or stencil depth, resource/layout-kind
  disagreement, attachment-less pipelines and passes, and non-finite bias. A deliberate mutation
  disabling the comparison-sampler refusal failed its test and was restored.
- **Metal implements and proves the paths by pixels:** a depth-only pass is sampled through a
  hardware comparison sampler, and a blended 4× `rgba16_float` target resolves and is sampled.
- **Vulkan compiles the same contract:** sampled depth uses the depth read-only layout, comparison
  samplers and fixed depth bias map natively, and `depthBiasClamp` is now an explicit device-floor
  feature. Runtime validation remains M22 Step 6 as designed.
- **The bar:** **1,861 of 1,862 headless tests (1,944 declared)** and **1,871 of 1,882 on Metal**;
  the five Vulkan compile checks pass, including optimized Windows.
- **Step 2 is complete:** its resolution and current handoff are above.

**M22's design (2026-09-29).** M22 is Light (`3d.md` §10): a lit room whose materials a content
mod changes.
- **ADR-0056 (accepted):** lights in photometric units with glTF's punctual semantics (lux,
  candela, cd/m²), EV100 exposure applied in the lit shader, unlit output and the clear colour
  not exposed, and one tone map, Khronos PBR Neutral, before the sRGB surface.
- **Eight steps:**
  1. the RHI's sampled depth, comparison samplers, depth bias, depth-only passes and fp16
     targets;
  2. `foundry:material` version 2, tangents and lit glTF import;
  3. submitted lights, the HDR frame and `render3d.recordFrame`;
  4. the lit model;
  5. one directional shadow;
  6. Vulkan proved on Windows;
  7. `sandbox3d` lit, reading user mods, with the `dusk` content mod;
  8. the close.
- **Nothing enters the ABI.** Linux: compile only.

**M21 is closed (Step 6, 2026-09-29).** Documents only; the code is Step 5's, and so is the bar
(**1,857 of 1,858 headless, 1,938 declared; 1,865 of 1,876 on Metal; the PC's Vulkan graph
1,888 of 1,907**).
- **Linux:** the assessment held. Nothing in `platform`, `rhi`, the shaders or presentation
  changed, so it stayed compile-only.
- **`3d.md` §10's M21 row** holds, and every test it requires is in the graph.
- **Corrected:**
  - `entity-storage.md`'s examples and §14;
  - `debug-overlay.md` §7.5, which is new;
  - `3d.md` §7's propagation point;
  - a dated note on ADR-0025's layer line;
  - ADR-0050's status;
  - CLAUDE.md §4.1, §4.3 (`sandbox3d`'s grants) and §9.
- **Packed up:** the PC's worktree is clean at `00f39d3`, and the M21 and Codex folders are
  gone.

**M21 Step 5 is done (2026-09-29).** Claude wrote it; Codex added the confined save path and a
first set of Windows runs, and the evidence was then repeated on the finished tree.
- **`sandbox3d` has a `scene.World` with the hierarchy** (`orrery.zig`): a turntable carrying a
  platter and a spinning crate, which carries an orbiting one; a frame scaled 2 : 1 : 1 with a
  sheared crate on it; and M19's cube. All are content templates, parented in code.
- **The sample's components:** `sandbox3d:model` and `sandbox3d:spin`. The spin system runs
  before propagation, and drawing reads world transforms.
- **The overlay:** F1, with the tree and the log open on the sheared crate.
- **The keys:**
  - F5 and F9 save and load, confined, with matching pose hashes;
  - F6 moves the orbiting crate keeping its world pose (largest change below 1e-7);
  - F7 is refused as `NotRepresentable`, with nothing moved.
- **Runs:** relocated ReleaseSafe installs on macOS/Metal and Windows/Vulkan, with captures at
  1× and 4×, resize, minimise and restore, exit 0, and 16.66 ms pacing.
  - Windows validation logged no errors or warnings.
  - The PC's whole `-Drhi=vulkan` graph passed, **1,888 of 1,907** (19 skips).
- **Mutations:** five, each of which failed its test and was restored. One of them first
  survived, and gained a test.
- **The bar:** **1,857 of 1,858 headless (1,938 declared)** and **1,865 of 1,876 on Metal**,
  with `dist` staging and the five Vulkan checks.

**M21 Step 4 is done (2026-09-29).**
- **`debug` imports `render3d`** (build graph and CLAUDE.md §4.3).
- **The profiler:** `Sources.world3d` gives `render3d`'s draws, culled, blended, triangles
  and pipeline binds, or says "no 3D renderer".
- **The entity inspector is a tree** when the world has the hierarchy: roots by slot index,
  each followed by its subtree and indented by depth, then the entities without a transform.
  It is headed by the last propagation's counts.
- **The selection** shows its parent, depth, children and world pose, or
  "sheared: not a transform".
- **Two new read calls in `scene.hierarchy`:** `enabled` and `lastPropagation`.
- **Mutations:** four, each of which failed its test and was restored.
- **The bar:** **1,850 of 1,851 headless (1,931 declared)** and **1,858 of 1,869 on Metal**.

**M21 Step 3 is done (2026-09-29).**
- **`hierarchy.setParent`:** keeps the local pose, and accepts a sheared chain.
- **`hierarchy.setParentKeepWorld`:** `3d.md` §7.1 step for step, detaching included. It is
  refused as `SingularParent` or `NotRepresentable` rather than approximated.
- **A refusal writes nothing,** proven by byte snapshots for every error.
- **`World.destroy` cascades:** descendants go deepest first, then by slot index, and the ABI
  gets the cascade for free. It never allocates: its scratch is reserved as each parent is
  added.
- **The save round trip:** a saved hierarchy loads to bit-identical world poses.
- **`ReparentError` gains `OutOfMemory`,** for the reservation made before any write.
- **Mutations:** eight, each of which failed its test and was restored.
- **The bar:** **1,847 of 1,848 headless (1,928 declared)** and **1,855 of 1,866 on Metal**.
  Every item on `3d.md` §10's M21 list has a passing test.

**M21 Step 2 is done (2026-09-29).**
- **`hierarchy.propagate`:** propagates parents first, by depth then slot index. The result is
  bit-identical whatever the spawn order, and a sheared chain is carried exactly.
- **`foundry:systems.propagate_transforms`:** the system a host registers after its writers.
- **Four read calls:** `worldTransform`, `worldOf` (fresh, allocation-free and writing nothing),
  `parentOf` and `depthOf`.
- **Repairs:** orphans and cycle members become roots, a chain past the limit is cut, and an
  invalid raw pose is frozen. Each is logged once.
- **A save with an invalid pose** is refused as `SaveCorrupt`, because Step 1 validates poses
  where they enter.
- **Depth cap:** 256, so `worldOf` and propagation always cut at the same depth.
- **Speed:** 10,000 entities at depth 8 propagate in about 0.27 ms (median, ReleaseSafe, Apple
  M5), inside the 1 ms budget.
- **Mutations:** six, each of which failed its test and was restored.
- **The bar:** **1,838 of 1,839 headless (1,919 declared)** and **1,846 of 1,857 on Metal**.

**M21 Step 1 is done (2026-09-29).**
- **`scene/hierarchy.zig`:** declares `foundry:transform` (`core.Transform`'s layout,
  validated where it enters), `foundry:parent` (`{ entity }`) and a field-less, never-saved
  `foundry:world_transform`.
- **`World.enableHierarchy()`:** registers all three or none, once.
- **Content:** it may author a transform, and never a parent. The compiler does not know the
  schema, and `spawn` refuses a hand-built one as `ParentNotAuthorable` before creating
  anything.
- **A `derive` defect from M5, fixed:** nested defaults were taken from the nested type rather
  than the field, so an authored transform without `scale` collapsed.
- **Tests:** four mutations each failed their test and were restored.
- **The bar:** **1,831 of 1,832 headless (1,912 declared)** and **1,839 of 1,850 on Metal**.

**M20 is closed (2026-09-29, Step 9).** Its exit condition holds: a glTF file is imported into
Foundry's representations, nothing downstream of the compiler knows it was glTF, and a
malformed file is refused with a diagnostic. Linux stayed compile-only; none of §10's triggers
fired. Step 9 resolved the contract discrepancies:
- `3d.md`: the importer's home and where mips are built;
- ADR-0053: a note on the compiler it means;
- `render3d.md`: the widened stream table and the required material;
- `assets.md`: asset dependencies and `acquireWith`;
- `rhi.md`: mip generation.

It also updated CLAUDE.md §9 and §4.3, the roadmap and the design index. The code bar is Step
8's: **1,822 of 1,823 headless (1,903 declared)**, **1,830 of 1,841 on Metal**, and **1,854 of
1,873 on Windows/Vulkan**. Step 7's intermittent timing failures on the PC were not M20's, and
passed in Step 8's run. Check the PC's clock before a Windows timing figure is trusted.

**M20 Step 8 is done (2026-09-29).** `sandbox3d` draws a glTF scene by content ID: a room with a
table hierarchy, a mirrored crate, a masked plant and a blended pane, and a grid of 72 crates
outside it, one with a slot override. M19's code-built cube spins on the table. The scene is
written by `scripts/m20/make_scene.py`, whose output is committed. `--cull=on|off` joins
`--msaa`.
- **Reload:** a macOS dev run followed a PNG edit, a material edit and a moved node. A
  corrupted glTF failed the build while the sample kept drawing.
- **Determinism:** the package and all of its installed files hash identically on macOS and
  Windows.
- **External glTF:** 15 of 21 Khronos sample models import, and the other 6 are refused by
  name. Blender's re-export of the room imports cleanly.
- **Relocated runs:** both platforms passed, with captures at 1× and 4×, resize, minimise and
  restore, and a clean exit. Windows ran with validation required and logged nothing.
- **Pacing:** culling on and off both hold the display rate.
- **Teardown:** a Step 6 defect is fixed: `Content.deinit` now releases what it holds.
- **The bar:** **1,822 of 1,823 headless (1,903 declared)** and **1,830 of 1,841 on Metal**;
  Windows' Vulkan graph passed **1,854 of 1,873 (19 skips)**.

**M20 Step 7 is done (2026-09-29).** Steps 5 and 6's readbacks pass on Windows/Vulkan (Intel Arc
A750) at 1× and 4×, matching Metal with no tolerance per backend. Validation is now required in
every `-Drhi=vulkan` test binary: `Device.init` asks for it under `builtin.is_test`. Before
this, only the backend's own tests had validation, so every renderer readback on Vulkan had run
without it. The first validated run found a defect from Step 5. The mask shader's `discard`
compiles to `OpDemoteToHelperInvocation`, and the device had not enabled
`shaderDemoteToHelperInvocation`. That feature is part of core 1.3 and now in the selection
floor, so no qualifying device is lost. §10's Linux triggers did not fire. Two mutations on the
PC failed their tests and were restored. `zig build test -Drhi=vulkan` passed **1,852 of 1,872
(19 skips)** with no validation message. Its one failure is an intermittent timing test outside
M20. The PC has intermittent watcher and clock failures, including a 5 ms sleep that measured
shorter; they are recorded in the Resolution, not fixed. macOS is unchanged: **1,821 of 1,822
headless (1,902 declared)** and **1,829 of 1,840 on Metal**, and the full bar and the Vulkan
checks passed.

**M20 Step 6 is done (2026-09-29).** `render3d/frustum.zig` culls: normalised Gribb–Hartmann
planes for reversed-Z `[0, 1]` depth, built in `begin`, and Arvo world bounds per draw. A draw is
culled only when wholly outside one plane. `plan` counts `Stats.culled`, and `Config.cull` turns
it off. `render3d.Content` resolves `foundry:model` and `foundry:material` records through the
registry's own store, holding asset handles only. It refuses unreadable model records by name
before acquiring anything. It draws failed materials as a magenta placeholder behind a stable
handle, and drops parts whose meshes do not load. Slot overrides are validated before any part is
submitted. Reloads are followed: `Renderer.updateMaterial` rebuilds in place, `drawModel`
rebinds a material whose texture payload moved, and `contentChanged` re-reads records.

A textured quad `.gltf` compiles to the `.fmesh` code writes, byte for byte, and on Metal at 1×
and 4× the model drawn by content ID reads back identically to the code-built quad. Culling on
and off read back identically too. Seven mutations each failed their test and were restored.
The bar passed at **1,821 of 1,822 headless tests** (the existing skip; **1,902 declared**) and
**1,829 of 1,840 on Metal**. No shader, Vulkan or ABI source changed.

**M20 Step 5 is done (2026-09-28).** `render3d` has a runtime shading-model registry, and
`Renderer.init` registers `foundry:shading.unlit` with four vertex and two fragment variants per
backend, replacing M19's shaders. Materials are validated at creation (model, finite in-range
values, a live sRGB texture, else a 1×1 white one) and bind as group 2. `render3d/loader.zig`'s
texture and mesh loaders are reached only through `acquireWith`. Draws require a material and
its model's streams; mask discards, blend is premultiplied without depth writes and is ordered
back to front after opaque and mask, and a negative determinant selects clockwise front faces.
The pipeline key also carries the colour stream's format, so it counts up to 54 pipelines
rather than §7.2's 36.

Null tests cover every refusal and the planning order. A new integration test loads a package's
PNG and `.fmesh` through both loaders and draws them. Metal readbacks at 1× and 4× prove the
cutout, the blend value and the mirrored quad. Five mutations each failed their test and were
restored. The bar passed at **1,806 of 1,807 headless tests** (the existing skip; **1,887
declared**) and **1,814 of 1,825 on Metal**, with the Vulkan compile checks because the shaders
changed. Codex wrote the implementation; Claude finished its tests and records. Vulkan
readbacks are Step 7's.

**M20 Step 4 is done (2026-09-28).** `author/gltf/` is the sole, private glTF reader: strict
JSON/GLB containers, a typed bounded document, range-checked accessors and translation to
checked `.fdt`, canonical `.fmesh` and PNG bytes. Bare `.gltf`/`.glb` files derive models;
`foundry:model_import` supplies front direction and material mappings and is compiled away.
Generated records pass through the ordinary parser/checker, and confined URI reads accept
only package-relative files. Workspace candidates snapshot model sources and bounded sidecars,
so the editor and `fpack` still run the same compiler over the same bytes.

The generated fixture suite covers the triangle GLB, external-PNG textured quad, multiple
primitives, transform chains, reflections, +Z front, mappings and reused meshes. Every named
subset refusal and configured limit has a diagnostic assertion; a bounded truncate/byte-flip
GLB sweep leaks nothing. End-to-end `fpack` and workspace proofs produce valid meshes and
repeat byte-identically. A primitive without a glTF material generates one deterministic
default material after the file's material array. Removing URI-scheme rejection made its
hostile-input test fail and was restored. The full bar passed at **1,800 of 1,801 headless
tests** (the existing skip), **1,881 declared**. Step 5 is next.

**M20 Step 3 is done (2026-09-28).** `render2d` honours texture schema v3: `TextureOptions`
gains `color_space` (`srgb` → `rgba8_unorm_srgb`, `linear` → `rgba8_unorm`) and `mipmaps`, which
builds the chain with `asset.mips`, uploads every level from one staging buffer in one
recording, and lets the mip filter follow `filter`. `wrap "mirror"` maps to `mirror_repeat`.
The loader reads both fields (an unknown colour space warns and is `srgb`) through the new
`asset.schemas.boolField`. A texture that names neither is unchanged, an atlas stays one level,
and an empty image with `mipmaps` is refused as `InvalidDescriptor`. The RHI did not widen.

The RHI-level readbacks prove it on both backends, at 1× and 4×. A seven-colour chain drawn at
1:1, 1:2 and 1:4 reads levels 0, 1 and 2 on every covered pixel. The byte 188 reads back as
188 through `rgba8_unorm` and as 128 through `rgba8_unorm_srgb`. Mutations each failed their
tests and were restored:
- Metal `NotMipmapped` and Metal sRGB-as-UNORM;
- `render2d` ignoring `color_space` with a fixed mip filter;
- Vulkan `maxLod = 0` (the two mip tests);
- Vulkan sRGB-as-UNORM (the two colour-space tests and M13's sRGB test).

The macOS bar passed at **1,789 of 1,790 headless tests** (the existing skip), **1,870
declared**; `zig build test -Drhi=metal` passed 1,797 of 1,808 (eleven null-only skips), plus
native/Metal checks, both null cross-targets and all three thirty-frame headless samples. On
the Windows PC, a fresh worktree at `a1cc7a7` with the step's files overlaid and hash-checked
passed `vulkan-test` with validation required at **214 of 214**, and the whole
`zig build test -Drhi=vulkan` graph at 114 of 114 steps, **1,821 of 1,840** (nineteen skips).

**M20 Step 2 is done (2026-09-28).** `asset/mips.zig` builds a deterministic full chain on the
CPU: a box filter that never drops an odd dimension's last row or column, sRGB filtered in
linear light through compile-time tables with no run-time `pow`, colour weighted by alpha, and
pinned FNV-1a hashes for both colour spaces. `asset.Registry.acquireWith`/`unloadWith` key
entries by (content ID, loader): a private loader competes with no registered one, is
invisible to `acquire`, `find` and the ABI, and its entries count, reload, evict and unload
like any other; a retyped record's private reload is `WrongSchema` and keeps its payload. The
registry's existing tests pass untouched.

Step 2 found that **Step 1's `.fmesh` tests had never run**: `asset/root.zig` did not reference
`mesh_file`, which hid a call to `std.meta.intToEnum` (absent in Zig 0.16) and a padding test
that flipped an index byte. Both are fixed and the file is now in the graph; Step 1's recorded
1,768 of 1,769 was 1,764 of 1,765 at `7bc9c54`. Six guards were verified by mutation. The
full bar passed at **1,783 of 1,784 headless tests** (the existing skip), **1,856 declared**,
including native/Metal checks, both null cross-targets and all three thirty-frame headless
samples.

**M20 Step 1 is done (2026-09-27).** `asset/mesh_file.zig` owns the bounded canonical `.fmesh`
reader/writer and returns validated zero-copy views. `asset.Mesh` now accepts normal, UV0/UV1 and
both colour formats with named data refusals. The engine registers `foundry:mesh`,
`foundry:material`, `foundry:model` and the build-only `foundry:model_import`; texture schema v3
adds additive colour-space and mipmap defaults, with explicit version 1/2 compatibility tests.
`core.Transform.fromMat4Exact` implements `3d.md` §7.1's canonical exact decomposition.

The file contract needed one explicit correction: a single `u16` triangle ends two bytes short
of a four-byte boundary, so canonical zero padding aligns the first stream and is checked by the
reader. UV finiteness also gains the omitted `InvalidTexcoord` error. The recomposition guard's
mutation failed the shear test. The full bar passed at **1,768 of 1,769 headless tests** (the
existing skip), **1,841 declared**, including native/Metal checks, both null cross-targets and
all three thirty-frame headless samples.

**M19's close:** Depth, not draw order, now decides what is visible, on Metal and on
Windows/Vulkan:
- through the RHI;
- through `render3d`;
- in `samples/sandbox3d`, which cannot import `rhi` and draws under a `render2d` overlay in
  `app.Engine.renderScene`'s two-pass frame.

The record is `docs/design/render3d.md`'s eight Resolutions, and ADR-0054 is accepted. The
paragraphs below walk it step by step.

**Before M19: M18 is complete (2026-09-27, tag `m18`),** and Linux x64 desktops are a runtime
claim. On Ubuntu 26.04, on a second drive of
the Windows target's PC (Intel Arc A750, Mesa ANV):
- **the whole Vulkan graph** passed natively with validation required: 104/104 steps and 1,721
  of 1,727 tests;
- **the window tests** passed under X11 and under GNOME's Wayland;
- **both samples ran** from a relocated install under Xorg, sway and GNOME, with every
  validation log clean against the re-qualified pinned SDK: texture reload with frames in
  flight, resize, minimise and restore, closing, a user package, real input and no layers;
- **the icon** is visible on X11. Wayland's compositors refuse it, which is recorded;
- **one RenderDoc capture** was inspected, and its values match Windows'. FIFO held 60 Hz on X11
  and sway.

Wayland found one real fault. A second `Platform`'s shutdown called `SDL_Quit`, which closed the
first's Wayland connection. Platforms now release their own reference, and the last one quits
SDL. The record is `docs/design/linux-desktop.md`; `scripts/m18/` has the kit.

**3D was decided before M19 began (2026-09-27).** The owner accepted all six of
`docs/design/3d.md`'s decisions as recommended, and added a seventh: assets are not the renderer.
They are ADR-0048
(conventions), ADR-0049 (shading models per backend), ADR-0050 (the engine-declared hierarchy),
ADR-0051 (collision without dynamics), ADR-0052 (forward first) and ADR-0053 (six stages from
source file to GPU). M19–M26 keep the proposed order. A dependency review corrected what three
milestones contain (`3d.md` §10.1):
- M19 gains a `render3d` skeleton, so the sample never holds the RHI;
- M19's mesh is unlit;
- material records move to M20.

The owner then settled the two remaining questions:
- **Linux** is a reproducible validation target, not a kept machine (`3d.md` §10.2). It runs
  when a milestone materially changes something Linux/Vulkan-specific, and at M26 on a freshly
  provisioned machine. The M18 kit now carries its user package (`scripts/m18/usercfg/`), which
  had lived only on the wiped machine. `provision.sh` now ends by verifying the pins and a
  hardware device.
- **Keep-world re-parenting** is defined exactly (`3d.md` §7.1, ADR-0050 revised): fresh world
  matrices, a canonical decomposition, a stated tolerance, named refusals, and nothing written
  on refusal. M21's tests are listed.

**M19's design was written and accepted when the owner requested Step 1 (2026-09-27).**
[`render3d.md`](docs/design/render3d.md) proposes [ADR-0054](docs/adr/0054-vertex-semantics-are-fixed-slots.md):
vertex semantics are fixed shader slots. It plans eight bounded steps:
1. `core`;
2. the null contract;
3. Metal;
4. Vulkan on Windows;
5. the runtime mesh;
6. `render3d`;
7. the two-pass frame and `samples/sandbox3d`;
8. the close.

Its Linux assessment is "compile only", with stated triggers. §12 lists ten choices the owner
may change.

**M19 Step 1 is done (2026-09-27).** The owner asked for it, which accepts the design.
`core/math.zig` now holds:
- the world axes;
- `Quat`, `Transform`, and `Mat4`'s inverse, look-at and rotations.

The work has 14 convention tests, each of which fails when its mutation breaks the convention.
The Mac bar is green: 91/91 steps, 1,698 of 1,699 headless tests.

**Step 1's Windows run passed later that day:** all 25 `math.zig` tests ran natively on the PC,
once the owner had repointed the SSH alias to the PC's new address.

**M19 Step 2 is done (2026-09-27).** The RHI contract for multisampling, resolve and
readback is written into `rhi.md` §8 and §11, and enforced by the null backend:
- sample counts 1 and 4 on textures and pipelines;
- a `resolve` target on colour attachments;
- `copyTextureToBuffer`, which makes the interface 41 functions.

There are 19 new tests, and mutations of two rules fail exactly their tests. Metal and Vulkan
refuse 4× and the copy until Steps 3 and 4.

**M19 Step 3 is done (2026-09-27).** Metal draws multisampled, resolves, and reads back.
Four headless Metal tests prove it with pixels:
- two quads whose depths cross give byte-identical images in both draw orders, at 1× and at 4×;
- at 4×, the crossing column is a blend;
- a readback at an offset and a pitch writes its region and nothing else.

Creation-time multisampling misuse is refused with null's error. The readback offset rule was
corrected to "a multiple of 4 and of the texel size", in the contract first. Three mutations
each fail their test. `zig build test -Drhi=metal`: 95/95 steps, 1,726 of 1,732. Next is
Step 4, Vulkan, on the Windows PC.

**M19 Step 4 is done (2026-09-27).** Vulkan draws multisampled, resolves in dynamic rendering, and
reads back. Metal's four pixel tests have Vulkan twins, and the 4× crossing column is pinned to
the same exact bytes on both backends. A copy into a readback buffer now ends with a
transfer-to-host barrier, which M13's buffer copy had also lacked.

On the Windows PC (Arc A750), with the pinned SDK reinstalled by the owner's leave:
- `vulkan-test`: 208/208, with validation and synchronization validation required, and no
  validation message;
- the whole Vulkan graph: 104/104 steps, 1,750 of 1,764.

A resolve mutation fails its test. None of §10's Linux triggers fired. Step 5 follows below.

**M19 Step 5 is done (2026-09-27).** `asset.Mesh` is now the borrowed in-memory runtime mesh:
fixed semantic slots, separate streams, asset-owned vertex and index formats, triangle-list
submeshes and local bounds. It imports no `rhi`, allocates nothing and uploads nothing.

`Mesh.validate` has a named refusal for every malformed shape in `render3d.md` §5, including
wrong stream lengths, unsupported semantic-format pairs, bad indices and submeshes, non-finite
positions and bounds that do not contain them. `Mesh.computeBounds` serves code builders without
repairing loaded bounds. Fifteen focused tests pass; mutating the containment guard fails exactly
its test. The Mac bar is green at **91/91 steps, 1,732 of 1,733 headless tests**, both cross-checks
and both 30-frame samples. No Linux runtime trigger fired. That left Step 6, `render3d`.

**M19 Step 6 is done (2026-09-27).** `render3d` is now an L3 module beside `render2d`. It owns
rigid cameras and reversed-Z projection, validated mesh residency, depth and optional 4x MSAA
targets, deterministic opaque submission, and one unlit vertex-colour pipeline. Its handles
die immediately while their GPU resources retire through the RHI.

ADR-0054 exposed one missing RHI fact: a vertex-buffer layout was identified only by its array
position, which cannot preserve colour at semantic slot 5 while slots 1–4 are absent. Layouts
now name their stable slot explicitly; null, Metal and Vulkan reject duplicates and slots
outside 0–7, and null requires exactly the declared sparse slots at draw time.

The draw-order proof passes at 1x and 4x on Metal and Windows/Vulkan: two crossing meshes give
byte-identical readback in either submission order, pure crossing pixels at 1x and a resolved
blend at 4x. The Mac headless graph is green at **93/93 steps, 1,751 of 1,752 tests**, Metal at
**99/99, 1,760 of 1,766**, and the native Windows/Vulkan graph at **112/112, 1,784 of 1,798**
with no validation message. A depth-compare mutation fails exactly the readback on Metal and
Vulkan, and a colour-stream mutation fails exactly its refusal. Review found and fixed a double
free on `createMesh`'s failure path, now pinned by a test. No Linux
runtime trigger fired. That left Step 7.

**M19 Step 7 is done (2026-09-27).** `app.Engine.renderScene` draws the world's pass (MSAA,
depth, resolving into the surface), then an optional `render2d` overlay pass that loads it, in
one command buffer. Scene frames time `render.world` and `render.overlay` in place of
`render.record`. `samples/sandbox3d` is not given `rhi`. It draws a cube, a slab through it and a
tilted floor from its package's `sandbox3d:config`, with one overlay line. `render3d.Renderer.init`
now reads the surface format itself, as `render2d`'s does. `platform` gained `setWindowTitle`,
because the title is content and content loads after the window.

It ran from relocated ReleaseSafe installs on macOS/Metal and on Windows/Vulkan with validation,
which reported no errors or warnings:
- 1× and 4× captures;
- a resize, a minimise and restore, and a clean close (exit 0);
- 240-frame pacing held at 16.67 ms on both.

The overlay pass costs about 0.03 ms of GPU time on the Mac's Metal HUD and moved neither
platform's pacing, so the two-pass frame stays. The Mac bar is green: **95/95 steps, 1,757 of
1,758**, and Metal **101/101, 1,766 of 1,772**. The Windows graph is **114/114, 1,790 of 1,804**.
No Linux runtime trigger fired. That left Step 8.

**M19 Step 8 closed the milestone (2026-09-27).**
- Every contract discrepancy was resolved in its source:
  - `3d.md` §4's resolve is a field, not a store action;
  - `render2d.md` §3's frame may hold a world pass before its own;
  - `platform-interface.md` gains `setWindowTitle`;
  - ADR-0054 is accepted, with a note on the explicit layout slot;
  - the roadmap, the design index and CLAUDE.md's tables are updated.
- §10's assessment held: compile only, and no trigger fired.
- The owner booted the M18 Ubuntu machine anyway and asked for the one compile-only change to be
  confirmed. The Vulkan graph and a windowed `sandbox3d` ran there (`render3d.md`, Step 8).
- Tagged `m19` and pushed.

**Before M18: M17 is complete (2026-09-23, tag `m17`).** The unsigned pre-release
`v0.17.1-preview` (from `c37c01d`) is on GitHub and supersedes `v0.17.0-preview`. Both
platforms passed from the published download:
- **Windows,** on the owner's PC wiped of Foundry, Zig and the Vulkan SDK: SmartScreen held the
  game back, and once allowed it ran with no console window.
- **macOS,** in a fresh macOS 26.6.2 VM under UTM: Gatekeeper refused it, Open Anyway allowed
  it, and the room played.

**After M17, 2026-09-23: the editor became a download, and a game has a starting page.**
`zig build dist -Dapp=editor` stages `Foundry-Editor-<system>.zip`: loose `bin/` +
`content/` on both systems, with `include/foundry.h` and a README. Started with no arguments,
the editor grants itself `<release>/workspace` (source, output, export) against
`content/core.fpk`. Any argument restores the explicit grants (ADR-0042 unchanged). Its
screen-text field `source` was renamed `source_tab`, because the stager reads any string
`source` field as an asset path. The Windows zip was staged by the same `fstage` from a
cross-compiled `.exe`, because the PC no longer has Zig. `docs/GETTING_STARTED.md` was proved
by an outside consumer in the scratchpad that opened a Metal window. Published as
`v0.17.2-preview`, with the unchanged 0.17.1 Room and Sandbox zips.

**First-game repairs, 2026-09-26.** The first game (its own repository) reported five
gaps, and all five are closed:
1. **A URL dependency failed.** `build.zig.zon`'s `.paths` had only `engine`, so a fetched
   tag lacked `tools/` (which `build.zig` imports), the samples, `content/`, `brand/` and
   `THIRD_PARTY_LICENSES/`. It now lists them all. A tarball of the tree fetched by
   `zig fetch` built and ran the getting-started game in Debug. Tag `m17` still has the old
   list, so the getting-started guide now fetches tag `m17.1`.
2. **Debug content builds printed `failed command:`.** A Debug `fpack` wrote `debug(mod)` lines
   to stderr, and a Zig run step reports any stderr as a failure. `fpack` and `fstage` now log
   at `warn` in every mode.
3. **The credential reader was sample code.** `net.credentials` now owns
   `foundry-credentials 1`: `parse`, and `load`, which reads the file and the files it names,
   role-checked, with a line/part diagnostic and host-set limits (default 64 KiB and 1,024
   `allow` lines). The sandbox and the guide's relay host use it. The relay host was rebuilt
   as an outside project and run as a server and client over loopback.
4. **Limits sized for four peers.** The defaults stay the reference envelope.
   `Limits.forPeers(n)` grows the events, identities and TLS memory the way the game's
   256-player server did. The per-source handshake rate stays the host's own, explicit choice.
5. **The null clock advanced per reading,** so a profiler made a headless frame about eight
   steps long (953 ticks for 120 frames). It now advances once per `pumpEvents`. A test runs
   the same frames with the profiler on and off and requires equal ticks; it fails against
   the old clock.

The roadmap's M17 entry has the details. M0 through M17 are complete and tagged. **Next is the
first game, in its own repository**; then M18 (the Linux desktop), before 3D. ADR-0047 made M17 an unsigned GitHub pre-release and
postponed certification until after a fully playable 3D game. Networking's record is `docs/design/networking.md`, ADR-0044/0045 and
`docs/modding/networking.md`; Linux servers' is ADR-0046.

**M16 planning, revised 2026-09-21:** the owner requires **public-internet multiplayer**;
the original LAN-only proposal is withdrawn. Nine steps cover security qualification and
the wire contract, authenticated platform streams, sessions, tick-admitted commands/state,
additive public ABI v5, a connected sandbox, adversarial/replay
proofs, real-internet/desktop/external-consumer proof and closure. The recommendation is an
operator-hosted authoritative server with TLS 1.3 mutual certificate authentication, bounded
pre-authentication work and explicit credential provisioning/revocation. The owner's instruction
to begin Step 1 accepted the remaining entry choices: one operator-hosted authority, provisioned
player certificates and the four-peer/no-prediction reference envelope. Both ADRs are now
**accepted**; Steps 6 through 9 still need their own instruction, and design authorization still
does not authorize infrastructure purchases, firewall changes, real credentials or a public
listener. M15's completed evidence remains accepted.

**Completed M16 Step 9, 2026-09-23: M16 is closed, at tag `m16`.** Resolution: `networking.md`,
Step 9.
- **The gate:** the full bar, with 91/91 steps and 1,680 of 1,681 headless tests (the skip is
  M15's). Also:
  - every `check` graph, the Windows Vulkan graphs included (the SDK's `bin` must be on
    `PATH`);
  - both samples, and `sandbox-net-proof`;
  - the installed header as C99 on three targets and as C++17, with `net_client.c` and
    `author_client.c`;
  - both releases, staged.
- **Accepted, not repeated:** Step 8's desktop and internet runs, since no code changed after
  them.
- **The consistency pass:** status in README, AGENTS, roadmap, the design index, `public-abi.md`,
  `platform-interface.md`, `CLAUDE.md` and this file. It found two false statements: the README
  said no sample used v5, and AGENTS said Step 8 had not begun.
- **The exit criterion is met,** part by part, in the Resolution. v5 is frozen at 233 calls.
- **The deployment limit:** one operator-hosted authority at a reachable IPv4 address; four
  peers; provisioned, allowlisted certificates; no relay, NAT traversal or IPv6.
- **Remaining decisions:** listed there, with none made.

**Completed M16 Step 8, 2026-09-23: the public internet, both desktops and an outside consumer.**
Resolution: `networking.md`, Step 8; ADR-0044's and ADR-0045's Step 8 notes; the guide is
`docs/modding/networking.md`. No engine code changed.
- **Both desktops, each serving the other,** on the owner's local network. The relocated
  macOS/Metal app and a relocated Windows/Vulkan install were used, with identical packages.
  - The owner pressed keys on both machines.
  - A stranger, an unrelated root, a wrong role and a one-value content change were refused.
  - Join, leave and rejoin were clean.
- **Over the public internet,** a headless Windows authority ran on an owner-authorized cloud
  VM. The PC was on home broadband and the Mac on a phone hotspot, which are separate access
  networks.
  - Join, leave and rejoin ×3, and the refusals, held on both networks.
  - Ten-minute runs gave p95 acknowledgement of **68 ms** on broadband and **118 ms** on the
    hotspot. The hotspot run had one 2.4 s stall, and there was no disconnect on either.
  - Real keys pressed on the Mac moved its marker on the PC's screen.
  - A packet capture found no plaintext `FNET` or content names.
- **The external consumer:** C99 `relay.c`, built against the installed header alone, with a
  Zig host outside the checkout that depends on Foundry as a package.
  - It ran on macOS and Windows.
  - It sent a message and got it back through a tick batch and a state, and checked two
    documented refusals.
  - The guide's OpenSSL recipe, and revoking a player by allowlist, were run too.
- **Found:**
  - The owner's home line is behind carrier-grade NAT and cannot host. ADR-0045 already
    requires a reachable endpoint.
  - Mobile networks stall.
  - Three Windows-host traps: the Public firewall profile, SSH-started processes dying with
    the session, and credential ACL inheritance. They are in the guide.
- **Not done, deliberately:**
  - PC keys over the internet: the PC watched, and its keys were proven on the local network.
  - A real flood against a public server.
  - Linux at runtime.
  - Step 9.

**Completed M16 Step 7, 2026-09-23: refusal, authority, replay and the measured envelope.**
Resolution: `networking.md`, Step 7; also ADR-0044's Step 7 note.
- **`zig build sandbox-net-matrix`** runs 11 tests in `test`, in `samples/sandbox/net_matrix.zig`.
  It pits the sandbox's own consumer against peers that are:
  - **hostile:** forged commands; a lying server's out-of-arena and resurrecting states;
  - **untrusted:** a revoked key, rotated server credentials, and a stranger's key;
  - **broken:** a TLS record replayed or tampered on the wire;
  - **slow or noisy:** a stalled link, a command flood, and a pre-authentication flood.

  Each refusal hits only its target, and every other peer plays on.
- **Replay.** A recorded session's inputs rebuild every state it sent, byte for byte, in a
  fresh `markers.Authority`. The inputs are its lifecycle events and each tick's admitted
  batch. This is the same binary; no cross-machine claim is made.
- **The envelope.** `sandbox-net-proof -- --envelope 600` runs 4 clients for ten minutes,
  through a relay shaped to a 150 ms round trip with up to 30 ms jitter, 1 Mbit/s each way, and
  a 250 ms stall every 5 s. States were 952 B at 20 Hz.
  - **Results:** p95 command-to-visible-acknowledgement 200–234 ms (max 399 ms) against a
    500 ms budget; longest state gap 317 ms against 2 s; no unintended disconnect.
  - **Server peaks:** send queue 992 B; per pump, 6 frames and 536 B in; 1 event queued.
  - The driver also checks a p50 floor of the imposed round trip, so a broken shaper or
    measure fails.
- **Changes made for it.**
  - The consumer's server is now the pure `markers.Authority`. `Markers` gained
    `initWith(Options)` and `handle(event)`.
  - **Protocol revision 2:** the state header's second word is a ballast length, and the
    channel carries up to 1024 B.
  - The host gained `FOUNDRY_SANDBOX_NET_BALLAST` and `_MEASURE`, and a `loop` plan step.
  - Host-only test aids: `Service.streamOf`, and the memory carrier's `memoryInjectInbound`.
  - Headless pacing now sleeps to an absolute schedule.
- **Found:**
  - clients behind one address share the per-source handshake budget (2 a second), so four
    simultaneous joins through one relay shed two;
  - drifting pacing had inflated latency;
  - one table means one event queue;
  - a pre-authentication flood waits in the bounded backlog until the admission deadline.
- **Seven mutations were broken once each and every one failed its proof**, one of them caught
  only by the replay comparison.
- **The bar is green:**
  - `zig build test` **91/91 steps, 1,680 of 1,681**;
  - every `check` target;
  - both samples;
  - `sandbox-net-proof`;
  - the Windows checks;
  - both release stages;
  - `zig build`.
- **Windows, natively** (`-j2`, below-normal): `zig build test` 91/91 steps, 1,672 of 1,681 with
  the same 9 Windows-only skips, including the matrix; `sandbox-net-proof` passed over real
  Winsock. The envelope was not repeated there.
- **Not done, deliberately:** Step 8's cross-host, public-internet and external-consumer proofs
  and guide. The envelope is a controlled harness on one Mac, not a network.

**Completed M16 Step 6, 2026-09-23: the connected sandbox, through the table alone.**
Resolution: `networking.md`, Step 6; also ADR-0044's Step 6 note.
- **Launch.** `sandbox --serve|--join <a.b.c.d:port> --credentials <file>`. It is offline by
  default and unchanged, has no insecure mode, and a bad command line prints the usage and
  exits 2.
  - The credential file is host-only and versioned (`foundry-credentials 1`). It names the
    PEM files and the server name and key, or the allowed client keys and their principals.
  - A refusal names the line. No path or key is logged.
- **Two halves, like the editor.**
  - `samples/sandbox/connected.zig` is the host. It builds the transport and service with one
    grant and describes the loaded packages (id, version, size and SHA-256 of the loaded
    bytes). It publishes the grant to the one table, joining the scripts' host if one is bound.
    It pumps with the new `Os.monotonicNanos`, maps content-named keys to an intent, and paces
    a headless run at one fixed step per frame in real time.
  - `samples/sandbox/markers/` is the consumer. It is granted only `foundry.h`, and
    `zig build markers-boundary` holds it there: a source scan plus a forbidden import compiled
    in its own graph.
- **What the consumer does.**
  - The server is authoritative. Each activated peer gets a marker, and a command is an intent
    whose owner is the batch's participant. The server clamps moves to the content's arena,
    sends a baseline once to each synchronizing peer, and sends complete state every
    `state_every` ticks.
  - Clients validate each state into a candidate before replacing their view, refusing a
    malformed or resurrecting one. They show pending input and staleness, and never predict.
  - A status panel shows role, endpoint, peers, participant, position, and any ending by
    category, authentication failures included.
- **Content:** schema `sandbox:net_markers`, record `sandbox:net.markers` (look, speed, arena,
  tints, keys `i`/`j`/`k`/`l`, words), and `textures/marker.png`.
- **Proofs.**
  - `zig build sandbox-net-proof -Dplatform=null -Drhi=null` runs six processes over real
    loopback: a server, A, a late-joining B, a mismatched C, and A reconnecting. It checks
    B's baseline against the server's record, B moving only its own marker, fresh participant
    and marker numbers, C refused by catalogue, clean exits, and no credential path or key in
    any log.
  - It is not in `test`. `-- --provision <dir>` writes disposable test credentials.
  - Windowed on macOS/Metal: a server and two clients, whose captures agree.
  - **Ten guards were broken once each and every one failed its proof.**
- **Found:**
  - a headless host needed a real monotonic clock;
  - headless pacing had to set the null clock's step as well as sleep;
  - networking must share the scripts' table;
  - an unused import escapes the graph but not the scan;
  - tints need a white image.
- **The bar is green:**
  - `zig fmt --check`;
  - `zig build test` **89/89 steps, 1,669 of 1,670** (the one skip predates M16);
  - `check` native, Metal and both null cross targets;
  - both samples for 30 frames;
  - `sandbox-net-proof`;
  - the Windows checks: Vulkan Debug and ReleaseSafe, null ReleaseSafe;
  - both release stages;
  - `zig build`.
- **Windows, natively (later the same day, on the PC's new address):** `zig build test`
  89/89 steps, 1,661 of 1,670 with 9 Windows-only skips, and `sandbox-net-proof` passed over
  real Winsock. **No person pressed a key**: windowed runs were scripted.
- **Not done, deliberately:** Step 7's adversarial matrix and envelope; Step 8's cross-host,
  WAN and external consumer and guide; a reconnect control in the window.

**Completed M16 Step 5, 2026-09-22: networking in the one public table.** Resolutions:
`networking.md`, both Step 5 sections (the inventory frozen before code, then what implementation
found); also ADR-0044's Step 5 note and `public-abi.md`'s M16 note.
- **`FoundryApi_v5`** is v4 unchanged plus 22 calls, 233 in all, offered by `get_api(5)` and by
  the native loader. `FOUNDRY_API_VERSION` is 5. The groups are §8's: grants, sessions, channels,
  starting, peers, events and stats, initial state, sending, receiving and admission.
  - `engine/src/abi/calls_net.zig` translates.
  - `net_types.zig` holds ten structs and the written-out enumeration numbers, the 23 transport
    failure categories included.
  - Two opaque handles cross: `FoundryNetSession` and `FoundryNetPeer`.
- **Rights are the grants the host publishes.** `Host` gained `net_service` and `net_grants`.
  - Without a service, every call answers `unavailable`.
  - A grant the service holds and the host did not publish, or any handle into its sessions,
    answers `refused`.
  - An unknown grant answers `not_found`.
  - The event call takes only published sessions' events, through the new
    `Service.nextEventFor`, and leaves the host's own events queued in order.
  - No key, principal or remote address crosses, and the host still pumps.
- **Build:** `abi` imports `net` (an L2 downward edge; CLAUDE.md §4.3 updated). The service
  gained a `revision` that moves on every connection added or removed, so a peer walk detects
  change.
- **Proofs:**
  - `zig build abi-net-test` (2, in `zig build test`) plays a whole session through the table
    alone, and makes every refusal it owes.
  - `sweep.zig` now walks v5, so all 233 calls are checked for garbage handling and
    `unavailable`.
  - The agreement checks 235 offsets and names in both languages, plus every networking size
    and number.
  - `engine/tests/fixtures/net_client.c` calls all 22 entry points against the installed header
    as C99 on three targets and as C++17.

  **Ten guards were broken once each and every one failed its own proof.**
- **Found:** rights needed the filtered event dequeue; peer walks needed a service revision;
  payload pointers take v1's `?[*]const u8` convention, which the sweep enforced.
- **The bar is green:** `zig fmt --check`; `zig build test` **84/84 steps, 1,659 of 1,660**
  headless tests (the one skip predates M16) from **1,724 declared**; `check` native, Metal and
  both null cross targets; both samples 30 frames; the optimized Windows checks, Vulkan and null;
  the installed-header C builds for both C clients.
  - **Not run natively on Windows:** the PC refused SSH at its recorded address, and scanning
    the network for it was not permitted in this session.
- **Not done, deliberately:** no sample, host modes, credential files or header-only consumer
  (Step 6); no networking guide (Step 8); no Lua binding.

**Completed M16 Step 4, 2026-09-22: a baseline, then commands by tick and the newest state.**
Resolution: `networking.md`, Step 4; also ADR-0044's Step 4 note.
- **Activation only by the baseline a peer was sent.** The server's host calls `sendBaseline` on
  a synchronizing peer: reliable, on the session's full-state channel, never replaced. The
  client's host takes it as a `baseline` delivery and acknowledges it by name (`BaselineRef`:
  sequence and tick). The server activates only on an exact match and answers `active`, and
  each side then reports an `activated` event. Wrong-order and false claims end only that peer.
  A session with no full-state channel cannot activate anyone (`NoStateChannel`); its channels
  still start. `PeerState` gained `active`.
- **Commands only in tick batches.** `sendCommand` (active, a reliable channel running that way)
  returns a number counted from 1 per connection. The server appends arrivals to a bounded
  per-peer inbox (112 KiB at the reference limits); a full inbox ends that peer as `overloaded`.
  `admitBatch(session, tick)` takes each active peer's oldest commands, one per peer per round in
  participant order, up to the new `Limits.commands_per_peer_per_tick` (16), and copies them
  into per-session batch storage sized by `queued_event_payload_bytes`. It then orders them by
  participant and command number. Ticks strictly increase. `batchCommand` and
  `copyBatchPayload` read the batch. A server has no deliveries, so there is no way around
  admission. The rest wait for a later tick; a departed peer keeps what was admitted and loses
  what was not.
- **State replaces state.** `publishState` copies into a slot beside the send queue. It enters
  the queue, and is numbered, only once the last state queued has gone to TLS, so a slow peer
  holds at most two. Published after the baseline and before activation, it waits. A client
  refuses state stamped earlier than the last, and delivers reliable messages in order before
  the newest untaken state (`nextDelivery`/`takeDelivery`).
- **Storage:** each connection buffer is exactly its send plus receive storage. `init` refuses,
  as `QueueTooSmall`, receive storage under three frames plus a record, send storage under two
  frames, or batch storage under one frame. Three events are now reserved per authorized
  connection.
- **Proofs:** `zig build net-session-test`, now 21, gained seven:
  - activation and everything refused before it;
  - initial-sync failures — no acknowledgement, a rejected baseline, six false acknowledgements
    and nine lies from a hand-driven server;
  - three bursting clients whose batches stay ordered, contiguous and in budget, with replayed
    batches rebuilding the reference model exactly;
  - a departed peer's commands;
  - a stopped peer whose queue stays under 4 KiB while more than fifty states are replaced, and
    whose reliable queue refuses rather than drops;
  - eight command and state breaches, including an inbox flood.

  **Thirteen guards were broken once each and every one failed its own proof.**
- **Found:** admitted commands must be copied, because a departed peer's buffer is reused; the
  per-tick budget needed a limit and batch filling needed an order; "state waits behind the
  baseline" needed a slot outside the queue.
- **The bar is green:** `zig fmt --check`; `zig build test` **82/82 steps, 1,653 of 1,654**
  headless tests (the one skip predates M16) from **1,718 declared**; `check` native, Metal and
  both null cross targets; both samples 30 frames; the optimized Windows checks, Vulkan and null.
  Not run natively on Windows: the change is Zig inside `net`.
- **Not done, deliberately:** no ABI (Step 5); no sample, host modes or presentation maps (Step
  6); no WAN envelope (Step 7).

**Completed M16 Step 3, 2026-09-22: sessions, and what a connection passes through to become
one.** Resolution: `networking.md`, Step 3; also ADR-0045's Step 3 note and `platform-interface.md`
part seven.
- **`net.Service`** (`engine/src/net/service.zig`) runs over a `platform.Transport` it borrows.
  It is built from host **grants** (ID, role, endpoint, credentials already on the transport), an
  **allowlist** mapping client keys to host-local principals, and a compatibility description
  frozen by `compatibility.zig`: packages in load order, each package's inputs by kind and then ID,
  and channels by ID. A session exists only by grant, one per grant, and `listen`/`connect` use only
  its endpoint and credentials. Everything is allocated at `init`; the pump allocates nothing.
- **The path to a peer:** a pending pool for handshakes, filled by at most `pending_handshakes`
  accepts per pump and charged to a per-source and global start limiter (`limiter.zig`, credit kept
  as time) before any handshake call. Then TLS; then the allowlist, which refuses a key it does not
  hold, a principal that is already connected, or no room; then negotiation. The server compares
  hello, entries, channels and digests, and refuses by category with the first differing index. The
  client checks the server's answer against its own. Participant numbers are never reused; states
  are connecting, authenticating, negotiating, synchronizing and closing.
- **Identity policy fails closed:** a whole allowlist replacement or nothing; removing or
  remapping a key ends its live peer (`revoked`); `replaceCredentials` ends everything the old
  credentials authenticated (`rotated`). **`platform` now judges validity for a stream's whole
  life:** `Peer.valid_until` is the chain's earliest notAfter, and `advance` fails an established
  stream at expiry or on an untrustworthy clock. The service judges a peer before reading more
  from it. `Transport` also gained `credentialsRole`, `setListenerCredentials` and a proof-only
  `setFixedClock`.
- **Bounds:** per peer per pump, one handshake call, 64 KiB in and out and 32 frames. There are
  four deadlines: admission, initial sync (always reached until Step 4 activates anything), no
  progress and write stall. Heartbeats go out at a quarter of the no-progress timeout and are
  checked for epoch and acknowledgement. Events are reserved per connection, so none is dropped and
  a host that stops reading them stops admitting. Unauthenticated failures, denials and capacity
  refusals are counters, not events. A side that ends a connection lingers `close_linger_ms` to
  deliver its refusal. `Limits` gained `identities` (256) and `close_linger_ms` (1 s).
- **Proofs:** `zig build net-session-test` (14, in `zig build test`) over the memory carrier and
  real loopback, with a hand-driven `Raw` client for the hostile cases:
  - grants and roles; join and fresh reconnect, whole and seven bytes at a time;
  - eleven compatibility refusals; the allowlist, duplicates, revocation and remapping;
  - stalled handshakes and the per-source rate; all four deadlines and idle heartbeats;
  - twelve protocol breaches; an inconsistent server disbelieved five ways;
  - a thousand-frame flood held to its budget; event and peer caps;
  - session teardown and the next epoch; mid-session expiry; credential rotation.
  Ten unit tests and one new Step 2 proof accompany them. **Eighteen guards were broken once each
  and every one failed its own proof.**
- **Found:** closing TCP with unread input resets it and can destroy a refusal, hence the linger;
  a refused start still costs one provider session because `accept` creates it, recorded for Step 7
  to measure; each side must judge its peer before reading, or an expiry is reported as
  `truncated`.
- **The bar is green:** `zig fmt --check`; `zig build test` **82/82 steps, 1,646 of 1,647**
  headless tests (the one skip predates M16) from **1,711 declared**; `check` native, Metal and
  both null cross targets; both samples 30 frames. `foundry_transport.h` changed, so the optimized
  Windows checks, Vulkan and null, ran too. Not run natively on Windows for this step.
- **Not done, deliberately:** no command, state, baseline or activation (Step 4), ABI (Step 5),
  sample or credential files (Step 6). The global start rate is proved only in unit tests, since
  the memory carrier has one source address.

**Completed M16 Step 2, 2026-09-21: authenticated streams, and no way around them.** Resolution:
`networking.md`, Step 2; also ADR-0045's Step 2 note and `platform-interface.md` part six.
- **`platform.Transport`** (`engine/src/platform/transport.zig`) owns listeners, connections and
  credentials behind generational handles. A stream is connecting, handshaking, established,
  closed or failed; `read` and `write` refuse until the peer is verified, so there is no
  plaintext path and no option that skips verification. Every call is one bounded step on the
  owning thread; `advance` makes at most one provider handshake call, and the per-connection
  budget counts only calls that moved ciphertext. A record the carrier cannot take yet stays with
  the stream, unchanged. Accepting at capacity sheds the connection unauthenticated. A failure is
  a `Failure` category, never a certificate's contents.
- **The Zig 0.16 mechanism is the OS's own nonblocking sockets, called from C.** `std.Io.net`
  blocks (connect with a timeout is an unimplemented panic, `EAGAIN` is treated as a bug) and
  `std.os.windows.ws2_32` declares no Winsock function, so `transport/socket.c` calls BSD sockets
  or Winsock 2 against each target's own headers, with zero-timeout `poll`/`select` and no worker.
  `transport/tls.c` holds the provider. Both, with Mbed TLS, are one static archive
  (`foundry-transport`) linked into `platform` only; `platform` now links libc everywhere and
  `ws2_32`/`bcrypt` on Windows. Step 1's qualification links the same archive.
- **Two rules stricter than the provider:** a peer's leaf certificate must name its role in
  extendedKeyUsage, and a client pins the server's key (SHA-256 of its SubjectPublicKeyInfo)
  inside verification, beside the required server name. Credentials are refused at creation for a
  foreign key, a non-P-256 key or the wrong role. The certificate clock is the OS civil clock, and
  one before 2026-01-01 refuses. `fnet/1` must be agreed.
- **A `.memory` carrier** carries the same TLS over bounded in-process pipes that tests can
  fragment, stall, reset, corrupt and inspect: the deterministic fake transport Step 3's `net`
  tests will use, and unable to carry plaintext.
- **Proofs:** `zig build transport-test` (13, in `zig build test`) over identities generated per
  run by the test-only `engine/tests/fixtures/tls_identities.c` — real loopback mTLS with 1 MiB
  and an orderly close, refused/occupied/abandoned connections, a plaintext FNET client refused as
  `protocol`, the certificate matrix, ciphertext-only wire, tampering, fragmentation and stalls,
  the call budget, resets, the clock, the allocation cap, shedding and stale handles, and an FNET
  frame across a stream; plus six unit tests. **Every guard was broken once and its proof
  failed**; the peer-side usage rule and the post-handshake check were probed by mutation because
  Foundry credentials cannot present what they refuse.
- **Found:** a TLS 1.3 refusal is not always legible to the refused side (only the refusing side
  names the reason); a client is `established` before the server judges its certificate; the
  provider's key store grows once (904 bytes) and every later session returns exactly.
- **The bar is green:** `zig fmt --check`; `zig build test` **80/80 steps, 1,621 of 1,622**
  headless tests (the one skip predates M16) from **1,686 declared**; `check` native, Metal and
  both null cross targets; both samples 30 frames; the optimized Windows checks, null and Vulkan,
  because an `@cImport` was added. **Windows, native on the Arc A750 PC:** `transport-test`
  13/13 with real Winsock loopback (85 s cold), and the whole `zig build test` graph 80/80 steps,
  1,613 of 1,622 with the tree's nine Windows-conditional skips (231 s), at `-j2`/below-normal.
- **Not done, deliberately:** no session, allowlist, revocation, deadline, rate limiter, public
  listener, ABI or sample. Credential files, provisioning and rotation are Steps 6 and 8.

**Completed M16 Step 1, 2026-09-21: a qualified TLS provider and a frozen bounded wire — and no
way to connect anything.** Resolution: `networking.md`, Step 1; provider detail in ADR-0045 and
`platform-interface.md` part five.
- **The `net` module is L2 and cannot open a connection.** `engine/src/net/` holds `limits.zig`
  (the accepted envelope plus its validators), `channel.zig` (kind/direction/delivery enums),
  `wire.zig` (the FNET wire-v1 codec) and `root.zig`; `build.zig`'s layering table grants it
  `core` and `platform` only. There is no service, listener, socket, session, credential context
  or ABI entry point, and no sample reaches it.
- **Wire v1 is frozen with golden bytes.** A 40-byte little-endian header (kind, protocol
  version, byte order, payload length, sequence, participant, tick, two reserved fields) and
  thirteen fixed per-kind payloads. Lengths are bounds-checked against `limits.zig` before they
  can index anything, the `FNET` magic and protocol version are checked, a non-little-endian peer
  is refused, and the accepted sequence advances as an exact increment. Its fifteen declarations
  run in the ordinary headless graph.
- **Mbed TLS 3.6.7 LTS is pinned and qualified, not merely pinned.** Apache-2.0 elected over
  `GPL-2.0-or-later`; the archive's disabled Everest and p256-m implementations are neither
  enabled nor compiled; `engine/src/platform/foundry_mbedtls_config.h` supplies the external
  configuration; `build.zig` names an explicit C-source inventory that excludes the socket and
  timing helpers; `THIRD_PARTY_LICENSES/mbedtls.md` records version, provenance, election and
  distribution status.
- **The harness proves mutual TLS 1.3 over in-memory BIOs.** `zig build tls-qualification` runs
  it alone and the ordinary `test` and `check` graphs carry it, including both cross targets: two
  peers exchange records over fixed 64-KiB in-memory BIOs, proving mutual authentication, the
  exact ciphersuite/group/signature/ALPN allowlist, bidirectional peer-certificate verification,
  application bytes, OS entropy, an injected certificate clock, wrong-server-name refusal and
  missing-client-certificate refusal. Measured peaks: 98,845 allocator-accounted bytes, at most
  1,039 queued wire bytes, four provider handshake calls — under caps of 16 MiB, 64 KiB and 64.
- **A defect only the cross-target check could find.** The Windows cross-compile check failed
  while the native macOS run passed: Mbed TLS's X.509 IP-SAN parser selects the platform
  `inet_pton` under MinGW, so the qualification must link `ws2_32` on Windows beside `bcrypt`.
  Neither opens a socket. ADR-0045 records it.
- **The bar is green:** `zig fmt --check` clean; `zig build test` at **1,602 of 1,603** headless
  tests (the one skip predates M16) from **1,667 declared**; `check` native, `-Drhi=metal` and
  both null-backend cross targets; both samples run thirty frames headless. Step 1 adds no ABI
  call, so no C consumer recompile was due.
- **Not done, deliberately:** no socket, listener, connection, credential context or stream
  handle exists, and no provider type escapes L1. Step 2 must record Zig 0.16's concrete
  nonblocking socket mechanism and implement the opaque boundary ADR-0045 describes.

**M15 closed on 2026-09-21: Foundry authors its own content, through its own public API.**
All nine steps of `docs/design/editor.md` are done and each has a Resolution. The durable
result is not the editor; it is that **the editor has no private path**. `tools/editor/client/`
imports one module, built from `engine/src/abi/foundry.h`, and the build graph grants it no
engine module at all — so I4 is held by the graph rather than by anyone's discipline (I7).
Every authoring call it uses was published as `FoundryApi_v4` in Step 5, one step before Step 6
consumed the first of them, and Steps 6 through 9 added **none**. The table is frozen at 211
calls.
- The exit proof authored `demo:warmroom` in an empty directory **outside this repository**,
  entirely by clicking: New Package, `requires [{ id room:content }]` built from the list
  controls, a second document, Override Here on the room's theme, a refused value corrected in
  place, Undo, Redo, Save All, Validate, Build, Reload, Export. No `.fdt` was written by hand.
  A relocated room release found the exported `.fpk` in its ordinary user `mods/` directory and
  changed visibly.
- **It ran on both desktop targets and wrote the same bytes.** macOS/Metal and Windows/Vulkan
  (Intel Arc A750, Vulkan 1.4) replay the same 489-action plan in 560 frames with identical
  pointer, keyboard and draw-command counts, and produce identical `mod.fdt` (`d23cfd87…`),
  `theme.fdt` (`ad75bb91…`) and `warm-room.fpk` (`aad2779f…`). The one compiler also writes
  identical `core.fpk` and `room.fpk` on both.
- **A C99 program has the same reach.** `engine/tests/fixtures/author_mod.c` creates, edits,
  saves, compiles and exports a package through the table.
- **What it is not:** nobody has driven the editor by hand through a whole package — every
  proof replayed a recorded plan into the real widgets. That is the honest limit, recorded in
  `editor.md` §13 and `docs/modding/editor.md`.

**M14 closed on 2026-09-19 with a player choosing their mods in a packaged sample, on
macOS and on Windows:**
- **the mod set, with record-level conflicts, and ordered profiles on disk, applied at the next
  start (ADR-0040);**
- **settings migrations with a one-time backup, and merged concurrent writes;**
- **the game widget set, drawn from `foundry:ui_theme` content (ADR-0041), and `FoundryApi_v3`;**
- **the room's MO2-style mod screen, built from that table alone.**

**M13 before it proved Windows x64 through Vulkan. Linux is M18, after the first game and before
3D (ADR-0039). M16 and M17 implementation remain unstarted. M16's internet trigger is confirmed,
but its proposed architecture needs its remaining entry choices accepted; M17 needs operator
credentials and a clean machine.**

**Completed M15 Step 9, 2026-09-21: the close.** The final gate repeated only what Step 9's own
changes could touch — the full bar (72/72 steps, 1,586/1,587 headless tests from 1,651
declared), `editor-workflow` at 20/20, the null editor smoke at 25/25 actions in 48 frames, and
the installed header as C99 `-pedantic -Werror` for macOS/Linux-gnu/Windows-gnu and as C++17
for **both** C fixtures — plus the Windows/Vulkan run Step 8 was missing. The consistency pass
found one statement that had gone stale and false: `docs/modding/README.md` still said a mod
*manager* did not exist, which M14 disproved four days earlier; it now records the limit that
is real, which is that a selection applies at the **next start** (ADR-0040). Neither M16 nor
M17 work was begun. Resolution: `editor.md`, Step 9.

**Completed M15 Step 8, 2026-09-20 (macOS) and 2026-09-21 (Windows/Vulkan): a content mod
authored outside the repository, by clicking, and consumed by a relocated sample.**
- The package is `demo:warmroom`, an override of the room's `foundry:ui_theme room:ui.theme`.
  It was made in an empty directory outside the tree with the relocated room release's own
  `core.fpk` and `room.fpk` granted: New Package, `requires [{ id room:content }]` built from
  the list controls, a second document, Override Here on the dependency's theme, a refused
  value corrected in place, Undo, Redo, Save All, Validate, Build, Reload and Export. **No
  `.fdt` was written by hand and no source was generated by a script.** The saved files are
  byte-identical between the headless run and a real SDL3/Metal window, and so is the exported
  `.fpk`.
- **Input was replayed, not typed by a hand.** The host reads an action plan from a file it is
  given on its command line (`--plan`); the plan names this package's schemas and fields, and
  the editor still knows none of them. What is not proved is that a person finds the controls.
- The relocated room found `warm-room.fpk` in its ordinary user `mods/` directory and, with it
  enabled, loaded three packages and thirty-three records in the order `requires` demands.
  **Enabling was the host's package list, not a click on Apply**; the mod screen's own path is
  proved by `engine/tests/abi_mod_manager.zig`. The compiled artifact was then granted back as
  a dependency and its `room:ui.theme` copied out through v4: `text_scale 2.5`,
  `line_height 32.0` — the authored values.
- **An external C client does the same job and runs.** `engine/tests/fixtures/author_mod.c`
  creates a document and a `foundry:mod` record, sets the required fields, saves, builds,
  exports and releases; `engine/tests/abi_authoring.zig` is the host that grants it a
  workspace and reads what it wrote, and a second test finds `FOUNDRY_ERR_UNAVAILABLE` from a
  host with no authoring service.
- **Four defects only an outside attempt could find.** `native_loader.zig` still offered
  v1–v3, so a mod declaring `abi { min 4 }` was refused before its image opened; the identity
  read of `mod.fdt` had no `@import` resolver, so a package `fpack` compiles could not be
  opened; choosing a dependency package took effect inside the frame that drew it, listing two
  packages' rows under one set of widget ids; and New Package left the record it had just made
  unselected. All four are fixed, each with a test, and every workflow test now also asserts
  the UI kernel saw no duplicate widget id.
- **Export is new and is not a new call.** `author_build_export` was published in Step 5 and
  unused. The host takes `--export <file.fpk>` and an optional `--export-assets <dir>` — the
  same output set as `fpack --out`/`--assets-out` — and the toolbar has an Export button. The
  client still asks for a destination by number and cannot name a path.
- `docs/modding/editor.md` is written: the grants, the whole workflow from an empty directory
  to an installable `.fpk`, what an override copies, the plan grammar, and the limits.

The bar is green at **1,586 of 1,587** headless tests, with the existing skip, from **1,651
declared**. `zig build editor-workflow` is twenty tests. Four mutations were made and
restored, each failing exactly one check.
- **The Windows/Vulkan run happened on 2026-09-21.** The two unpushed commits were overlaid on
  a worktree at `origin/main` and all twenty-six files hash-checked on both sides. Then
  `editor-workflow` 20/20; `editor-smoke` twenty-five of twenty-five actions in forty-eight
  frames, pointer 37, keyboard 14, up to 650 draw commands — macOS's numbers exactly; and the
  489-action authoring plan twice, on the null backend and on `-Drhi=vulkan` against
  `Intel(R) Arc(TM) A750 Graphics (discrete, Vulkan 1.4)` under SDL3 3.4.14, 560 frames,
  pointer 525, keyboard 468, 221 peak draw commands — again macOS's numbers exactly. All three
  produced files match the Metal run byte for byte, and so do the two dependency packages each
  machine compiled for itself. No new platform limit; no validation error, device loss or
  swapchain recreation. Resolution: `editor.md`, Step 8.

**Completed M15 Step 7, 2026-09-20: the complete authoring workflow, over the same 47 calls.**
- The editor's client gained the manifest and typed record forms, list controls, the read-only
  override action, create/duplicate/delete, set/unset, insert/remove/move, undo and redo,
  per-file and Save All reporting, in-window confirmation and a revision indicator. **No ABI
  call was added and no v1–v4 declaration changed.**
- **Read, describe, then act.** One accepted UI action is one command, recorded while the frame
  is described and carried out after `ui_end`, because a command re-parses and ends every walk
  and borrow the description is holding. Selection is stored as identity — a document index, a
  record's content id, a field path — never as a node handle, and widget identity is a hash of
  the path, so a text field keeps focus and its caret while a sibling is added above it.
- Typed text stays in its buffer until it can form a valid command; a refusal leaves the file
  and the buffer alone, and an accepted value reads back as the bytes a Save would write.
- **The table publishes no keyboard state**, so a client cannot bind Ctrl+S for itself and
  neither could a native mod. The host reads its own keyboard and hands the client an intent;
  publishing key state is now an open question in `editor.md` §13 and `public-abi.md`.
- Three gaps in `author` that only a form could expose, all fixed: a workspace's identity came
  only from the manifest *on disk*, so a package created in the editor never had a name;
  creating a manifest changed the package's namespace while every document had been parsed
  under the old one, so the next command could not find a schema plainly declared in the file;
  and `abi` published no Zig names for the v4 authoring structs.
- `foundry:editor.screen` grew from seventeen strings to sixty-eight, one per word the client
  draws. `tools/editor/script.zig` replays deterministic input at rectangles the client records
  while describing itself; the application's `--script` walk knows no schema, record or field
  by name, and `editor-smoke` now replays it instead of describing three static frames.

Thirteen headless workflow tests drive the real service, host, table and client with synthetic
input: a package created and filled entirely by clicking; every field shape edited, including a
`u64` of 9007199254740993 that survives a round trip; reset-to-default; a list started,
appended to, reordered and shortened; a nested block added and filled; a refused value leaving
both file and buffer untouched and then corrected in place; a duplicate id refused with a
diagnostic; undo, redo and a new edit clearing redo; Build refused while dirty and accepted
after Save; Reload activating a preview whose build then refuses release; close and discard
confirmations cancelled without losing a draft; a dependency definition overridden at full
precision; a short viewport still describing all eleven rows; and the walkthrough leaving the
package byte-identical. The full bar passed **1,571 of 1,572** headless tests, with the existing
skip, from **1,639 declared**. The null smoke replayed 25 of 25 actions in 48 frames, held the
pointer on 37 of them and the keyboard on 14, drew up to 639 commands in one frame, and left
the workspace unchanged; a real SDL3/Metal window replayed the same walk over a package outside
the repository for 240 frames — 34 pointer frames, 14 keyboard, up to 177 draw commands — and
left that package unchanged too. The installed header still compiles as C99 on the three targets and
as C++17, and both sample releases still stage. Four mutations — dropping the namespace
resynchronisation, sending a scalar under the wrong declared type, letting Build run while
dirty, and closing without asking about unsaved work — each failed `editor-workflow` and were
restored. Resolution: `editor.md`, Step 7. Step 8 is the external authorship proof, on both
desktop targets; none of it is here.

**Completed M15 Step 6, 2026-09-20: the standalone editor host and its ABI-only inspection
client.**
- `tools/editor/main.zig` is a Foundry application with explicit `--source`, `--output` and
  ordered `--dependency` grants. It owns the engine, renderer, UI context, authoring service and
  preview publication; `--preview` asks the client to build and activate through
  `FoundryApi_v4`, then the host loads the confined candidate into fresh registry/store state
  before replacing the prior preview.
- `tools/editor/client/` is a separate build module whose only Foundry input is a translation of
  the installed `foundry.h`. It has no engine implementation import and no filesystem, process
  or dynamic-library escape. The fixed-region screen re-hosts workspace/document/source,
  dependency, loaded-preview, schema, loaded-asset, diagnostic and log browsing through public
  calls alone. It issues no authoring command; forms remain Step 7.
- `tools/editor/content/` is the ordinary `foundry:editor` package: every static screen string,
  the dark editor theme and the application icon/atlas are content. It is compiled and installed
  by the same `fpack` path as every other package. `zig build editor -- ...` runs the application;
  `zig build editor-smoke -Dplatform=null -Drhi=null` is its bounded null proof.
- The module graph compiles the host, client and their tests on every normal target. A source
  boundary test rejects private imports and `std` host escape routes; a live negative build
  probe must fail on `@import("abi")`. Making that probe legal made the boundary target fail,
  and restoring the forbidden import restored the pass.
- A 30-frame SDL3/Metal window and the three-frame null smoke both opened the editor. The null
  proof inspected one workspace, two documents, four source records, two dependency records,
  six loaded-preview records, twelve schemas and two loaded assets. Both sample release stages
  remained exact after the editor package joined the development install.

The full bar passed **1,549 of 1,550** headless tests, with the existing skip, from **1,621
declared**. Native, Metal, Linux-null and Windows-null target graphs compile the editor; the
Vulkan-selected Windows, Linux and optimized Windows graphs do too; and both 30-frame headless
samples pass. Resolution: `editor.md`, Step 6. Step 7 adds the typed forms and complete authoring
workflow; none of it is implemented here.

**Completed M15 Step 5, 2026-09-20: authoring published as `FoundryApi_v4`.**
- `FoundryApi_v4` is v3 byte-for-byte plus **47 authoring calls**, 213 members, handed out by
  `get_api(4)` beside v1, v2 and v3, whose declarations are unchanged. The groups are
  `editor.md` §9's: workspaces, documents, the schema tree, the source/dependency/preview
  trees, typed commands with undo and redo, per-file saves, diagnostics and products. The
  exact list was frozen in the Step 5 Resolution before any of it was written, as §13 required.
- Fifteen `extern` structs, six enumerations and five opaque handles — workspace, document,
  source node, schema node, build — none of which is ever a runtime record or schema handle.
  Every size is stated three times: in `abi/author_types.zig`, in `agreement.c` and in
  `agreement.zig`.
- **Authoring scalars cross as canonical decimal text plus the declared field type.** A `u64`
  an author typed survives a read, a write and a round trip; the spelling is `data.emit`'s own,
  so a client reads back exactly what a save would write. No v1–v3 call changed.
- Three lifetimes, each stated: a workspace handle until it closes; a **document** handle
  derived from its workspace, so enumerating a thousand sources invalidates none of them; a
  **node** handle only until the next accepted command, because a node is a position in a parse.
  Formatted text lives until the next scalar read, names and strings until four more records.
- `author/snapshot.zig` is one node vocabulary over three read-only roots — a draft, a
  dependency definition and the loaded preview — built from `fpk.Fields.valueAt`, so nothing is
  narrowed. Descending into an unwritten optional block answers from the declaration, which is
  what lets a form lay out fields before anything is in them.
- `author/service.zig` owns generational workspaces, each one's most recent diagnostic snapshot,
  host-configured export destinations and the preview a host activated. Preview is a host
  callback taking a build handle and a confined candidate location, never a path from a client;
  without it, editing, saving and building still work. An active preview holds its build, and
  releasing that build is refused.
- **`fpack` is now a host of this service**, not a second program that compiles. `content/core`,
  `samples/sandbox/content` and `samples/room/content` produce byte-identical `.fpk` files and
  generated assets. Three deliberate changes: an optional `--work <dir>` for the private
  candidate, defaulting to `--out`'s own parent; the samples are now compiled against
  `core.fpk`, because their manifests require it and a build loads its candidate the way a game
  will; and the cooperating-writer lock is taken only by a workspace that can save, so a
  command-line compile leaves no token in a package directory and works on a read-only tree.
- Publishing the service exposed two gaps in `author` and both are fixed: a refused duplicate
  id now emits a diagnostic naming the spelling and the file that holds it, and
  `compiler.engine_schema_names` gives the engine's own schemas the spellings a New Record form
  needs, with a test that fails if one is registered without being listed.

The full bar passed **1,544 of 1,545** headless tests, with the existing skip, from **1,616
declared**. An external C client calling all forty-seven entry points compiles against the
**installed** header as C99 on macOS, Linux and Windows and as C++17. Four mutations — two
swapped v4 calls, two swapped struct fields, one widened header parameter and a removed preview
hold — each failed a check and were restored. Resolution: `editor.md`, Step 5. There is no
editor application yet; Step 6 adds the host and the client.

**Completed M15 Step 4, 2026-09-20: conflict-safe saves and isolated builds.**
- `platform.Os` now has confined atomic create-if-absent, no-follow directory creation/listing/
  removal and canonical capability-root comparison. Existing-file saves still use confined
  replacement; both report whether the directory entry was flushed after publication.
- `author/save.zig` owns the cooperating `.foundry-author.lock`, exact baseline comparison,
  create-versus-replace publication and stable-name Save All. A changed disk file preserves
  both copies. Save All reports its committed prefix and first failure; it never claims atomic
  package persistence. Explicit Discard then Refresh is the only overwrite-free recovery path.
- Workspace authority is split into edit, save and build grants, all absent by default. Build
  additionally requires an existing private output root disjoint from source and dependency
  roots. New `.fdt` files are confined to existing visible directories the compiler also sees.
- `author/build.zig` captures bounded source, ordinary-asset, authored-grid, dependency-package
  and dependency-asset snapshots, then rechecks input inventories and bytes. Validation may
  compile drafts; Build accepts only saved clean baselines. Both use the shared compiler and
  never execute package code.
- Each compile uses a fresh exclusive candidate with separate source, generated, dependency and
  runtime trees. Generated assets merge without overwriting, the package passes ordinary mod
  resolution and `data.Store` loading, and only then does a generational handle become visible.
  Two successful builds may live by default; failure removes only its incomplete candidate,
  while release removes exactly the named successful one.
- The matrix covers partial saves, external writers, crash-left locks, create collisions,
  explicit recovery, dirty validation, generated-grid failure, source/output aliasing, a swapped
  source directory, failed-candidate cleanup, stale handles and last-good retention. Direct
  compiler and workspace build `.fpk`/`.fgrid` bytes match exactly.
- The tests found and fixed a sentinel-allocation free-size mismatch in canonical paths and a
  cleanup defer which used a freed candidate name. Mutations disabling alias refusal and
  artifact retention failed their tests and were restored.

The full bar passed **1,523 of 1,524** headless tests, with the existing skip, from **1,595
declared**. Formatting, the native and Metal graphs, both null-backend cross-target checks and
both 30-frame headless samples pass. Resolution: `editor.md`, Step 4. No ABI or preview was
added; `FoundryApi_v4` remains Step 5.

**Completed M15 Step 3, 2026-09-20: typed record commands and bounded undo/redo.**
- `author/edit.zig` turns typed, schema-indexed intent into the smallest source splice, parses
  and validates the candidate, and installs it only after all fallible work and history
  reservation succeed. It implements create, duplicate, whole-record dependency override,
  delete, scalar/nested/list set and unset, list insert/remove/move, Undo and Redo. There is no
  file write, package build, ABI publication or Step 4 functionality.
- Every command carries the workspace revision. Stale revisions, dead source positions,
  ill-typed values, duplicate IDs, unspellable hashed IDs and over-budget candidates leave
  source bytes, revision and history unchanged. Successful commands advance the revision;
  dirty state is current bytes versus the independent disk baseline.
- Inspection exposes exact typed values together with authored absence and required, optional
  or default presence. A missing required value is an editable incomplete draft with a
  diagnostic; malformed, unknown-schema and otherwise structurally invalid sources remain
  byte-preserved and read-only.
- Dependency overrides read the `.fpk` field blocks directly rather than using narrowed runtime
  getters. `u64`/`i64` endpoints, `f64` bits, nested/list values and stored absence survive;
  an ID whose source spelling cannot be recovered is refused instead of invented.
- History owns complete before/after fragments and structural selection locators. It is bounded
  by command count and retained bytes, evicts only oldest complete commands with visible
  truncation, refuses a command too large to retain, and clears Redo on a new branch. The
  persistent document budget also counts baselines, drafts, history and the real candidate
  validation peak.
- Parser diagnostics are isolated per parse before being appended to the caller's bounded
  collector. Without that isolation, an earlier missing-dependency diagnostic could make a
  later syntactically valid document look malformed.
- An allocation-failure sweep found and fixed two error cleanups owning the same snapshot array;
  every induced OOM now frees what it acquired and, when it reaches a command, preserves the
  old bytes, revision and history.

The bar passed **1,517 of 1,518** headless tests, with the existing skip, from **1,589
declared**. Six new workspace tests cover every value kind, exact dependency copies, incomplete
drafts, stale/failed atomicity, create/duplicate/delete, history truncation and branching,
one-command history refusal, and allocation failure. Deliberately disabling the revision check
made the stale-command assertion fail; the guard was restored. Resolution: `editor.md`, Step 3.

**Completed M15 Step 2, 2026-09-20: one reusable compiler and bounded workspaces.** Implemented
by another model (DeepSeek V4.1 Flash) in `d50f564`, then reviewed and fixed before pushing; the
Resolution's review paragraph says what was found.
- `engine/src/author/` is a new L4 module beside `app`, depending on `core`, `data`,
  `platform`, `asset`, `mod` and `scene` and on nothing above them, so a workspace unit-tests
  with no device, no window and no frame. `tools/fpack` imports it and no longer carries a
  compiler of its own (ADR-0042).
- The extraction is a move, not a rewrite: `fpack --out/--assets-out/--quiet` and the four
  passes are unchanged, and the tree's three packages compile byte-identical through the old
  tool and the new one (`core.fpk` 965 B, `room.fpk` 11,077 B, `sandbox.fpk` 5,328 B), as do
  the generated asset trees.
- `author/dependency.zig` holds the `.fpk` files a host granted, in the order it named them:
  confined and no-follow reads, one package per file, the same file named twice (or a copy of
  it) is one dependency, two different files that are one package are refused, §4's byte and
  count bounds, and every package's schemas registered before the
  authoring package's own declarations.
- `fpack --dependency <file.fpk>` is repeatable and shares that set. A record using a granted
  package's type compiles with it and is refused without it; a file that is not a package, or
  is not there, is one diagnostic and exit 1.
- `author/workspace.zig` is the bounded workspace: manifest, granted dependencies,
  deterministic source discovery and reads, and a requirement no grant satisfies reported
  beside a workspace that still opens. An empty directory and a malformed manifest also open,
  with diagnostics, because those are the states an author fixes. Discovery refuses more than
  1,024 sources, 16,384 entries or 32 directories deep — in a workspace only: `fpack`'s walk
  stays unbounded, so every package it compiled before still compiles to the same bytes.
- Fixed a use-after-free the extraction surfaced: a requirement's origin (its file name and
  line) borrowed the parse's arena and was read after it died. The first fix copied only the
  line, and the file name still crashed `zig build test` in a checkout at another path; both
  are copied now, and a test reads them through an allocator that overwrites freed memory, so
  the bug fails every time rather than by layout.
- The bar passed **1,511 of 1,512**, with the one skip it had before, from 1,583 declared. 23
  new tests. Mutations caught and restored: the file-name and line copies, `fpack`'s unbounded
  walk, and the refusal of one package granted twice. The path dedup is now only a shortcut
  past a read, because the byte comparison also finds a file named twice.

**Completed M15 Step 1, 2026-09-20: source ranges and value emission.**
- The parser records, on request (`Options.spans`), where every record, field, value, list
  element, nested field, schema and `@import` was written. Each span is a byte range in its
  own file, so an imported record's spans are in the file that wrote it, and a diamond import
  is parsed once.
- `data/emit.zig` writes typed `.fdt` literals that read back exactly at their field's width.
  That covers integer endpoints, the shortest round-tripping floats, signed zero, the parser's
  escapes, and IDs by their known spelling. NaN, infinity, a value outside its range and an ID
  with no known spelling are refused. Records are written in schema order, leaving unset
  fields out.
- `data/splice.zig` turns spans into one-range edits: replace, insert and remove fields,
  insert, remove and move list elements, and append, insert, remove and duplicate records.
  Every byte outside the construct and its separating blanks is kept, including comments
  beside it, CRLF endings and a byte-order mark. Stale bytes, foreign spans and bad indices
  are refused.
- The span representation is recorded in `editor.md`'s Step 1 Resolution, as §13 asked.
  Nothing outside `data` changed: no workspace, file access, history or ABI yet.

The bar passed **1,487 of 1,488**, with the existing skip, and 28 new tests. Making whole-line
removal ignore what follows an element deleted a neighbouring comment, and two tests caught it;
the guard was restored. Resolution: `editor.md`, Step 1.

**M15's design accepted, 2026-09-20.** The owner accepted `docs/design/editor.md` and
ADR-0042/0043, and added one direction: the editor's UI and UX follow Unreal Engine 5's
(`editor.md` §10), within its fixed regions. Docking, popups and modal dialogs stay open.

**M15 planning handoff, 2026-09-19 — stop before Step 1.**

- `docs/design/editor.md` specifies the standalone content-record editor and nine implementation
  steps, all not started, from the completed `be89db6` / `m14` baseline.
- Proposed ADR-0042 places an optional authoring service at L4, reuses the package compiler,
  and publishes it through additive `FoundryApi_v4` before its editor client uses it.
- Proposed ADR-0043 separates source-preserving drafts, per-file saves, isolated builds and
  runtime reload. Root grants, exact numeric values, undo/redo and failure recovery are specified.
- The editor client is header-only; source/dependency/loaded inspection uses public calls.
  The exit includes real UI authoring outside the tree and the ordinary sample mod path.
- No implementation, build graph, header or content changes. M14's completed verification is
  accepted without repetition. This documentation handoff checks links and diff consistency only.
  Next: accept or deliberately revise ADR-0042/0043, then implement **Step 1 only** when requested.

**Completed M14 Step 9, 2026-09-19: the exit proof, on both platforms, and M14's close.**
- **§12's five parts passed in ReleaseSafe builds driven by the operating system's own input**,
  with mods built outside the tree:
  1. an M13-era version 1 settings file, written by M13's own code, migrated;
  2. a click turned a mod on and Apply saved it, with the version 1 bytes kept once;
  3. the next start loaded it, and the hall's lamps were drawn lit;
  4. a theme mod re-skinned the screen and the card;
  5. two instances at once kept each other's volume, list and profile name.
- **On macOS** it ran in the room's release, unpacked from its zip.
- **On Windows it ran through Vulkan** in a ReleaseSafe install moved from where it was built,
  in the owner's desktop session. Every file matched the Mac's byte for byte, apart from the
  volume a slider click chose, and so did the three mods the moved `fpack` compiled.
- **What the proof found:**
  - the hall's hint never named M, and now does;
  - a theme without its files folder falls back, as designed;
  - an optimized Windows build had never compiled. Zig 0.16.0 cannot translate MinGW's
    fortified string wrappers, so the SDL3 and Vulkan imports leave them out, and AGENTS.md
    now has a ReleaseSafe Windows check;
  - one Windows timing test is flaky, and is recorded as debt.
- **The bar passed 1,459 of 1,460 on the Mac.** On the PC the default graph passed 1,455 of
  1,460, with M13's five skips, and the Vulkan graph 1,492 of 1,502.

Resolutions: `mod-management.md`, Step 9 on macOS and Step 9's Windows run.

**Completed M14 Step 8, 2026-09-19: the room's mod screen.**
- `samples/room/mods_screen.zig` is `mod-management.md` §11's screen, built only from
  `FoundryApi_v3`. The room opens it with M.
- The room binds an `abi.Host` with a second UI context, its `ModSet` and the write grant, whose
  callback records the saved profile key.
- It shows profiles, a filter, the player's list under reorder grips, and conflict and relation
  icons. Its four tabs are Details, Conflicts, Records and Problems, and a pending bar has Apply
  and Revert.
- Its 58 words are content (`room:screen.mods`), and its look is `room:ui.theme`, whose
  vertical padding went from 8 to 4 so that checkboxes and grips are visible.
- Building it corrected two Step 6 widgets: a row `selectable` fills its row, and grips keep a
  width.
- The autopilot visits once, changes a pending selection and reverts it.

The bar passed **1,459 of 1,460**, both releases staged, and a room test drives the screen by
clicks. A headless run and a windowed Metal run both logged 0 capture failures. Captures of the
window showed the migrated profile, conflicts, a toggled mod and a problem. Three deliberate
breakages were caught. Resolution: `mod-management.md`, Step 8.

**Completed M14 Step 7, 2026-09-19: the public API.**
- `FoundryApi_v3` is v2 unchanged plus 28 calls (164 in all), offered by `get_api(3)` and the
  native loader beside v1 and v2.
- `mods_*` reads a host-lent `app.ModSet`: every installed copy, the player's list, dependencies,
  conflicts, provider chains and profiles. Changes need `abi.Host.mods_write`, whose callback
  records the saved profile key. Without it, every change answers `FOUNDRY_ERR_REFUSED`.
- Themes resolve to host-owned handles that retire when content changes. They are pushed around
  whole frames, and the game widgets, the disabled scope and `ui_region_remaining` are
  published.
- Four gaps between §9's list and the §11 screen were closed before v3 froze: the player's
  order, what the Details and Problems panes show, conflict counts, and where a reorder list's
  rows begin.

The bar passed **1,455 of 1,456**, with the existing skip. v1 and v2 are byte-identical in the
header. A C mod using every new call compiles as C99 on three targets and as C++17. Three
deliberate breakages were caught and restored. Resolution: `mod-management.md`, Step 7.

**Completed M14 Step 6, 2026-09-19: the game widget set.**
- `ui.Context` accepts an optional borrowed `ui.Skin`. Existing panels, buttons, checks, rows,
  fields and scroll controls draw their fixed nine-slice part when supplied, with the exact flat
  path retained for a missing skin or part.
- `ui/game.zig` adds tabs, selectable rows, opaque images and named icons. The room installs the
  skin resolved from `room:ui.theme` each frame and clears that borrow before releasing it.
- A reorder list overlays caller-drawn rows with grips and an insertion marker, owns no game
  data, and returns the same final-index move for drag or Up/Down/Top/Bottom buttons. Drag
  capture survives leaving the list, and an omitted release cannot leave a phantom gesture.

The bar passed **1,448 of 1,449**, with the existing skip. Deliberately removing downward
destination normalisation made its interaction test return 3 instead of 2; the guard was
restored. Resolution: `mod-management.md`, Step 6.

**Completed M14 Step 5, 2026-09-19: themes as content.**
- `foundry:ui_theme` is declared in `asset/ui_theme.zig` and registered by the engine and
  `fpack`. Its field, colour and part names are fixed in the Step 5 Resolution.
- `ui.Skin` holds patches by `ui.SkinPart`, icons by name, and four game-screen colours.
- `app.resolveUiTheme` builds a `UiTheme` (style, skin, font, image table) and acquires its
  textures. On any bad field it gives one warning naming that field and the host's fallback.
- The room ships `room:ui.theme` and a generated 64×48 `ui.png`, resolves it on load and on
  every content change, and keeps `cardStyle` as its fallback.
- The committed `room.png` walker frames no longer match `gen-room-assets.py`; the sheet was
  left as it is, and this is recorded.

The bar passed **1,440 of 1,441**, and both releases staged. Two mutations were caught and
restored. A broken theme mod gave one warning and the fallback; the staged room resolved its
theme. Resolution: `mod-management.md`, Step 5.

**Completed M14 Step 4, 2026-09-19: the UI kernel's additions.**
- `ui` gains `image` and `nine_slice` draw commands, naming images by `ui.ImageRef`, an opaque
  `u32`, and `ui.nineSlice`, the cut as pure arithmetic.
- A disabled scope takes no hover, press or focus but still keeps the pointer from the game,
  and fades what it draws by `Style.disabled_alpha`.
- The walker resolves image numbers through `UiDrawOptions.images` and draws nothing for one
  that names nothing.

The bar passed **1,432 of 1,433**, and three mutations were caught and restored. Resolution:
`mod-management.md`, Step 4.

**Completed M14 Step 3, 2026-09-19: migrations, merged writes, and the samples on profiles.**
- `app.settings.Migration` converts an older file in memory through an explicit chain. The
  first save keeps the old file once as `<leaf>.v<old>`.
- Saves re-read the file and merge by field against a baseline, and so do profile writes.
- Both samples' settings are version 2: `enabled` left for a profile, and `profile` arrived.
  Version 1's list becomes the first "Default" profile, only when no profile exists.
- The M9-era fixtures in `samples/*/testdata` are M9's own bytes, written from a worktree of
  tag `m9`. The samples now have tests of their own in `zig build test`.

The bar passed **1,421 of 1,422**, and three mutations were caught and restored. A frame-limited
Metal room, given the M9 file, opened at 1600×900 with volume 0.25 and both mods, and wrote
nothing. AGENTS.md's test-count formula was corrected. Resolution: `mod-management.md`, Step 3.

**Completed M14 Step 2, 2026-09-19: profiles on disk, re-scoped.** The step was re-scoped before
any code was written. A settings schema cannot gain a field inside its version, so the samples'
active-profile key must arrive with Step 3's migration. The design's §13 records the move.
- `app.profiles` holds the `foundry:profile` schema, with one `<user data>/profiles/<key>.fset`
  per profile in the settings envelope. It enforces ADR-0040's bounds and canonical keys from 1
  to 64. A hostile file is refused whole and left untouched, and nothing another build wrote is
  ever replaced.
- `app.ModSet` attaches a store and starts from the host's key, falling back with a warning. It
  can select, create, copy, rename, delete and apply profiles, and holds consent per
  `(id, version)`. It keeps every id's spelling, and `restore` now takes spellings.
- Starting writes nothing. A fresh first-run profile stays in memory until the player applies,
  renames or copies it. Managing profiles is immediate; choosing one is pending until `apply`.

The bar passed **1,415 of 1,416**, and two mutations were caught and restored. The samples only
hand `restore` their spellings until Step 3. Resolution: `mod-management.md`, Step 2.

**Completed M14 Step 1, 2026-09-19: the mod set.** `app.ModSet` now answers what is installed,
what is chosen, in what order, and what that order overrides. Both samples start on it, and their
copies of discovery are gone.
- `mod` stamps each candidate with its host-given origin, `installed` or `user`.
- `mod.resolve` applies ADR-0040's duplicate rules. Two installed copies stay fatal. A user copy
  of an installed id is skipped as `shadows_installed`, and user copies sharing an id are all
  skipped as `duplicate`. Every diagnostic names both files by root and file.
- `mod.resolve` now sorts candidates canonically first. Skip order, skip reasons and duplicate
  diagnostics had followed discovery order, which the old test never compared.
- `mod.conflicts` reads each package's record table and reports provides, wins, loses and
  redundancy, the contested records with their providers in load order, and every record's
  providers.
- `app` gains `mod` in the build graph. Each sample requires `foundry:core` and its own package,
  restores the saved selection and appends its environment override. A fatal resolution now logs
  its cause first.

The bar passed **1,405 of 1,406**, with the skip it had before. Three mutations were each caught
and restored. A throwaway duplicated mod in a temporary `HOME` gave warnings and a running room
where the old rule refused to start. Settings still store the sorted `enabled` set until Steps 2
and 3. Resolution: `mod-management.md`, Step 1.

**Designed M14, 2026-09-19:** the owner asked for M14's documents, with a mod screen modelled on
Mod Organizer 2 and Foundry's own additions. `docs/design/mod-management.md` specifies nine steps:
- `app.ModSet` over host-granted roots, with record-level conflicts read from `.fpk` record
  tables;
- ordered profiles, one file each;
- migrations with a backup, and merge-by-field concurrent writes;
- the kernel's `image`, `nine_slice` and disabled scope;
- `foundry:ui_theme` content themes, the game widget set and `FoundryApi_v3`;
- the room's mod screen;
- the exit proof in a `dist` room.

Two decisions were proposed, and the owner accepted both the same day:
- **ADR-0040** makes the selection an ordered profile applied at the next start. It keeps the
  player's order, which `distribution.md` §5's sorted write threw away, and skips user duplicates
  instead of failing to start. Native consent stays the host's alone, per version, and it answers
  ADR-0031's profile revisit.
- **ADR-0041** makes themes content. The kernel stays at L1 behind opaque image references.

Everything else stays open: keyboard navigation, content-authored layouts, popups, live
application, per-mod ABI policy, per-save load order and `@patch`. The records the ADRs change
carry dated notes, and `CLAUDE.md` §4.1 indexes both. No code changed.

**Completed M13 Step 10 and M13, 2026-09-19:** the RHI proof closed. §10's gate was met item by
item, accepting unchanged native evidence. On the Mac:
- the bar passed **1,394 of 1,395**;
- headless, 1,382 of 1,383;
- the Metal-selected graph, 1,399 of 1,405, with six expected skips;
- both Vulkan checks and both releases passed.

M13 closes at **1,405 declared / 1,395 headless tests**, and the Vulkan-selected graph declares
1,437, of which 1,427 pass on the Arc. The RHI's rules survived: three were tightened before
Step 4 and none relaxed, and the one extension, out-of-date swapchain rebuilds, is ADR-0037's.
Discrepancies were resolved where they started:
- ADR-0035 and `hardening.md` had handed device recovery to M13; notes now say M13 left it open,
  with loss sticky and `rhi.md` question 6 still open.
- Pacing is recorded as the game's in `app-and-frame-loop.md` §2.
- `jobs-and-threading.md` §9's recording trigger did not fire, at a 0.04 ms median.
- ADR-0008 gains a note, and ADR-0033, ADR-0037 and ADR-0038 say they were implemented.

`CLAUDE.md` §§4 and 9, AGENTS.md, the roadmap, README, the design index, `rhi.md` and
`platform-interface.md` were updated. Tagged `m13`. Resolution: `vulkan.md`, Step 10.

**Completed M13 Step 9, 2026-09-19:** Windows proven, with its limits. RenderDoc 1.46, a portable
folder with nothing registered, captured the relocated sandbox's frame 244 in the desktop session
and replayed it on the Arc. The sprite draw's stages, binding, sampler, push constants, vertex
layout and data, post-vertex positions, flipped viewport and resulting target were inspected and
agree with the design. FIFO held 60 Hz: 16.49–16.62 ms medians, p95 16.63 ms. Real keys, clicks,
wheel and typing through Windows' input queue walked, picked, zoomed, saved and quit the sandbox.
They opened, typed into and closed the room's card; its walking keys typed into the name field
and moved no one, with no capture failure. **Found:**
- An administrator's SSH session runs at high integrity, where the loader ignores
  `VK_LOADER_LAYERS_DISABLE`. So RivaTuner's implicit layer sat in every Vulkan run over SSH since
  Step 3. The whole graph passed again without it, 1,427 of 1,437, and desktop runs were clean.
- Step 8 broke `zig build dist` for both samples: their icon asset needed `extra_files`.
- A minimised window spun a core, at 102%. Both samples now sleep a step after a skipped frame,
  and the sample falls to about a quarter of a core, all of it real per-frame work.

AGENTS.md gained conditional Vulkan checks and release staging in its bar, the high-integrity
loader rule and RenderDoc's pin; `THIRD_PARTY_LICENSES/renderdoc.md` records the tool. On the Mac
the bar passed **1,394 of 1,395**, Vulkan checks passed for both targets, and both releases
staged. Limits: one Intel GPU, one 60 Hz display at scale 1.00, no IME, and a minimised Metal
window still unmeasured. Resolution: `vulkan.md`, Step 9.

**Rescoped M13, 2026-09-18:** Linux is removed from the current milestones. The first game built
on Foundry, in its own repository, targets macOS and Windows. Linux x64 runtime support is added
once that game is complete, immediately before any 3D work, as **M18**, the first milestone of
the roadmap's Phase 5 (now "Linux, then 3D").
[ADR-0039](docs/adr/0039-linux-after-the-first-game.md) records this, superseding only the M13
Linux obligation of ADR-0033 and ADR-0037. Vulkan remains
Linux's backend. M13 closes on Windows x64: Step 9 now proves Windows alone. The Linux paths stay
implemented and build-checked. The bar keeps its null `x86_64-linux-gnu` check, and Vulkan work
keeps `check -Drhi=vulkan` and `vulkan-check` for that target:
- the X11 and Wayland payloads;
- the automatic choice of window system;
- the loader opened through `dlopen`;
- Xlib and Wayland surfaces.

Nothing has run them natively, and nothing may call Linux supported at runtime until M18 does.
No code changed. `CLAUDE.md` §§4.1 and 9, the roadmap, `vulkan.md` (a scope Resolution),
AGENTS.md, README and the design index were updated to match.

**Completed M13 Step 8, 2026-09-18:** both samples on Vulkan, and the window icon. A window asks
for `app.window_surface`, the surface the selected backend presents to, so neither sample names a
graphics API and `-Drhi=vulkan` installs and runs them; their shaders are `render2d`'s, which
already had SPIR-V variants. M10's deferred icon is `platform`'s `setWindowIcon`: validated,
bounded RGBA8 bytes borrowed for the call, copied by SDL3, recorded by the null backend, and only
validated when headless. Each sample declares an `icon` asset kind, ships a 64×64 PNG of Foundry's
mark in its own package and names it in its `config` record, so a user package can replace it; the
engine supplies no mark and the C API gains nothing. **Found:** `fpack` derived a second texture
record from any file a package's own asset kind already claimed; any record with a string
`source` now speaks for its file. Headless Vulkan stays refused (Step 3), so determinism was
compared on the validation backend. A minimised window's skipped frames run unpaced, about 1.7 ms
each; recorded for Step 9's pacing, not fixed. On the Mac the bar passed with **1,394 of 1,395**
headless tests, four new. On the Arc A750: `native-window-test` 8 of 9, one skipped, reading the
supplied icon back from the window with its channels in order; the whole `zig build test
-Drhi=vulkan` **1,427 of 1,437**, ten expected skips. In the desktop session, from a relocated
install with no Zig, SDK or compiler on `PATH`, under validation and synchronization validation,
the sandbox reloaded its texture **29** times with two frames in flight; it also resized, was
minimised and restored twice, and closed. The room played on autopilot with the overlay and its
card, a user package set the window size, volume and icon, and a run with every layer disabled
exited cleanly. There were **no validation errors or warnings**. Headless saves matched across 0
and 4 workers and across the Mac and the PC. Three mutations — the old `fpack` check, a missing
stride check and swapped icon channels — each failed their test. Resolution: `vulkan.md`, Step 8.

**Completed M13 Step 7, 2026-09-16:** presentation, resize and failed frames. The Vulkan backend now
implements the whole RHI interface. Frames wait through their slot's previous marker, reserve their
own before acquiring, and close with a marker submission. A headless device draws into an offscreen
target behind a stable handle; a window's device negotiates BGRA8 or RGBA8 sRGB, keeps per-slot
acquire semaphores and per-image present-wait semaphores, and presents FIFO. The first submission to
use a new image consumes its acquire signal, only a submitted draw earns a present, and a frame that
drew nothing holds its image for the next. Rebuilds happen between frames after the timeline and
then the queue are idle; a zero extent suspends; timeout, out-of-date and suboptimal follow §8's
table; surface and device loss are sticky; a failed marker latches device failure. `-Drhi=vulkan`
now builds the ordinary test and check graph plus `vulkan-window-test`; installing and running the
samples refuses until Step 8. **Found:** the headless surface counted as a caller-owned resource and
failed seven leak tests until excluded. On the Arc A750 with synchronization validation required:
`vulkan-test` **185/185**; in the desktop session `vulkan-window-test` **10/10**, including a
captured window reading the expected sRGB clear colour, five resizes, suspension, three
minimise/restore cycles, held images, and injected acquisition, submission, presentation, creation
and marker failures; and the whole `zig build test -Drhi=vulkan` **1,423 of 1,433**, ten expected
skips. Presenting undrawn frames failed three window tests and validation. 42 Vulkan backend tests
and 10 window tests run in their own steps. The Mac bar, run on 2026-09-18 after the Xcode licence,
passed with Step 6's figures, as did both targets' null and Vulkan cross-checks. Resolution:
`vulkan.md`, Step 7.

**Completed M13 Step 6, 2026-09-16:** drawing correctly offscreen. The Vulkan backend's render
pass opens dynamic rendering with attachment transitions both ways, maps load, store and clear
values, starts viewport and scissor over the render area, and implements Foundry's y-up clip space
with a negative-height viewport. Pipelines, bind groups, vertex and index buffers, padded inline
constants, scissor and both draws are recorded; groups and constants flush at the draw, and a
layout change drops them as `rhi.md` §9 says. **Found:** Step 5 inverted the pipeline front face
in anticipation of that viewport, but Vulkan judges facing after the viewport transform, so front
faces were culled; the face now maps directly. On the Arc A750 with validation and synchronization
validation required, `vulkan-test` passed **179/179** with no validation message, including eight
pixel-probe tests of orientation, constants and scissor, sRGB and premultiplied alpha, depth,
culling, load/store and sampling a rendered target, and refused, discarded and unallocatable passes.
Removing the viewport flip failed the orientation and culling probes. 36 Vulkan backend tests run
in their own step. The Mac bar passed with Step 5's figures on 2026-09-18, once the Xcode licence
let it link. Resolution: `vulkan.md`, Step 6.

**Completed M13 Step 5, 2026-09-15:** checked shaders, persistent bindings and pipelines. The
Vulkan-selected build graph now compiles the render2d sprite pair and sandbox quad pair from GLSL
450 with the pinned host `glslangValidator`, validates each Vulkan 1.3 module with `spirv-val`,
then admits it through `fshadercheck` only when entry stages, vertex/varying/output locations,
set/binding identities, image/sampler types, block storage, member offsets, matrix stride and
column-major layout match Foundry's documented ABI. Runtime shader creation accepts only a bounded
SPIR-V envelope and retains aligned bytes for pre-driver entry selection; runtime source compiling
is explicitly unsupported. `render2d` now supplies neutral vertex/fragment stage bytes and entry
names while Metal keeps its existing metallib producer.

The backend implements ref-counted descriptor-set layouts, grow-only device-owned pools with
individually retired persistent sets, exact binding/resource validation, empty layouts preserving
set holes, retained pipeline-layout dependencies and dynamic-rendering graphics pipelines.
Alignment/range, declared usage, per-set and aggregate pipeline descriptor limits are refused
before driver calls. Shader, set, layout and pipeline backing all retire through the existing
recording timeline; allocation and injected Vulkan-call failures unwind before handle publication.
On the qualified Arc A750 the validation-required graph passed **171/171**, including all four
native pipelines, pool growth, layout holes, destroyed-handle dependency retirement and every new
failure/allocation path, with no validation warning or error. Deliberately moving the sprite
sampler from binding 1 to 3 made `fshadercheck` fail with `DecorationMismatch`, then restoration
passed. Both Windows and Linux Vulkan cross-checks passed through all four producer chains. The
Mac bar passed at **1,401 declared / 1,391 headless**, ten Metal-only and one Windows-only test
skipped on macOS, plus 28 Vulkan backend tests in their own step. Resolution: `vulkan.md`, Step 5.

**Completed M13 Step 4, 2026-09-14:** Vulkan resources, copies and retirement.
`rhi/backends/vulkan/` now selects one permitted memory type per resource, respects dedicated
allocation requests and the device's allocation-count ceiling, keeps upload/readback mappings
coherent explicitly where required, and never maps device-local resources. Generational buffers,
textures, all-mip views and samplers die immediately at their handles and release native backing
only after every older recording resolves. Synchronization2 barriers cover declared image and
buffer transitions, submission boundaries and the transfer hazards internal repacking creates.
Buffer-to-texture uploads preserve nonzero origins, mip levels, odd byte offsets and byte strides
by GPU-repacking layouts Vulkan cannot express. New binding alignment/range capabilities are
reported by null, Metal and Vulkan; null rule 10 now bounds copy sources as well as destinations,
and every backend refuses resources with no usage. The recovered first Windows run failed 3 of
163 tests with synchronization hazards and an invalid copy-only image view; after repair, the
same validation-required run passed 163/163 on the Arc A750. Removing the null source-bound guard
failed exactly its two new tests. The Mac bar and both Vulkan cross-checks passed. **1,399 declared
/ 1,389 headless**, ten Metal-only and one Windows-only test skipped on macOS, plus 22 Vulkan
device/resource tests in their own step. Resolution: `vulkan.md`, Step 4.

**Completed M13 Step 3, 2026-09-14:** a Vulkan device and its submission timeline.
`rhi/backends/vulkan/` loads the system Vulkan loader into name-checked dispatch tables, requires
Vulkan 1.3, creates an instance whose validation can be required, a Win32, Xlib or Wayland surface
when given one, chooses the device by §5.1's pure ranking, and creates one queue, a timeline
semaphore and a command pool; one teardown unwinds all of it. Each submission signals its timeline
serial, so waits and polls feed `lifetime.Timeline` directly. `-Drhi=vulkan` builds only
`vulkan-test` and `vulkan-check` until Step 7. On the Arc A750, with validation and synchronization
validation required, `vulkan-test` passed 144 of 144, including a real window's present-capable
queue, failure injected at all fifteen initialization stages and every host allocation failing in
turn; a teardown mutated to leak the command pool was caught by validation. **1,388 declared /
1,378 headless** on the Mac, ten Metal-only and one Windows-only test skipped there, plus seven
native-window tests and fourteen Vulkan device tests in their own steps. New license entry:
`vulkan-validation-layers.md` (build-time only). The bar passed. Resolution: `vulkan.md`, Step 3.

**Repaired the native Windows test suite, 2026-09-14,** by the owner's direction before Step 3.
The first native `zig build test` on the target had 50 failures and 72 crashes, none involving
graphics. The crashes were one Zig 0.16.0 `std` bug: a file opened without following links on
Windows is asynchronous but labelled blocking, so its first read reached `unreachable`;
`Os.openFileConfined` corrects the label on Windows only. The failures were seven test fixtures
relying on POSIX's `/tmp` fallback with no environment; they now use `std.testing.tmpDir`. Behind
them, `stage`'s test helper compared `\`-joined walker paths, and the diagnostics stress program
had no environment and guessed the child's log directory; both are fixed in the tests. On the
target every step of `zig build test` succeeded, 1,367 of 1,372 tests passing and five
POSIX-only tests skipped, and leaving `std`'s label alone brought the crash back. No public
behaviour changed; the Mac bar passed. Resolution: `vulkan.md`, after Step 2's.

**Completed M13 Step 2, 2026-09-14:** native window payloads and the system-library open.
`platform` now hands out `Win32Window`, `XlibWindow` and `WaylandSurface` payloads behind the
unchanged tagged handle, accepts a request-only `native_window` kind that resolves to the running
window system's concrete kind, and keeps each payload in its own allocation so pool growth never
moves it. `Library.openSystem` opens a bare-named library from the system location only:
`System32` on Windows, the C runtime's `dlopen` elsewhere. On the Windows target the platform
tests passed, including a planted lookalike DLL the system search never loads, and
`zig build native-window-test` passed in the desktop session with a real HWND, resize, pool
growth, stale handles, out-of-memory cleanup and `vulkan-1.dll` from `System32`. Two guards on
the Mac and the lookalike guard on Windows were each broken once and caught. **1,382 declared /
1,372 headless**, ten Metal-only and one Windows-only test skipped on macOS, plus seven
native-window tests in their own step. The bar passed. **Found:** the first native Windows
`zig build test` ran 1,372 tests with 50 failing and 72 crashing in pre-existing modules; the
owner directed their repair before Step 3 (`vulkan.md`'s Step 2 Resolution).

**Completed M13 Step 1, 2026-09-14:** the owner accepted ADR-0037/0038, and `vulkan.md`'s Step 1
Resolution records the qualification. Windows x64 is the qualified target: an Intel Arc A750
on Windows 11 with driver 32.0.101.8991, reached over SSH, where the SDK's `vkcube` presented
600 FIFO frames in a real desktop window while the validation layer's core and synchronization
checks logged zero errors and warnings. Linux x64's route is the same PC with a second-drive
Linux installation offering X11 and Wayland sessions, which the owner must install before
Step 9. Pinned: LunarG Vulkan SDK 1.4.357.0 on every host (hashes and install commands in
AGENTS.md §3), Vulkan-Headers v1.4.357 as a lazy `build.zig.zon` dependency, and the official
Windows Zig 0.16.0 archive. New license entries: `vulkan-headers.md` (distributed), `glslang.md`
and `spirv-tools.md` (build-time only). Scratch GLSL stages compiled and validated against
Vulkan 1.3 with byte-identical SPIR-V on the Mac and Windows, and the pinned headers imported
for both targets. No Foundry code changed; **1,370 declared / 1,360 headless** remains the
baseline. The AGENTS.md bar passed once with the new pin, the three entries passed the
release packager's own parser in a scratch harness, and local links and wrapping were checked.

**Revised M13's floor, 2026-09-14:** the owner's candidate Windows target, an Intel Arc A750
on Windows 11 x64 with driver 32.0.101.8991, reports Vulkan 1.4.356, dynamic rendering,
synchronization2, timeline semaphores, a present-capable graphics queue and sRGB BGRA8/RGBA8
FIFO Win32 surfaces, but no KHR/EXT swapchain or surface maintenance1. At that ADR-0037
revisit trigger the owner chose to remove the requirement rather than qualify Linux first,
keep two presentation paths or change hardware. ADR-0037 and `vulkan.md` §8 now use one
unextended WSI path: per-image present-wait semaphores, an undrawn acquired image held for the
next frame, and presentation teardown after submission completion plus queue idleness, with
Khronos's documented gap recorded. This is a capability check before Step 1, not Step 1;
nothing was installed and no code changed. The AGENTS.md bar passed once for this
documentation-only change, and local links and line wrapping were checked.

**Designed M13, 2026-09-14:** the owner requested Vulkan architecture and steps after Claude
closed M12 at `f14caac` / `m12`, supplying the RHI-validation trigger. Read
`docs/design/vulkan.md` and proposed ADR-0037/0038. Ten bounded steps cover environment/tools,
native surfaces/system loader, device/submission timeline, resources/copies/retirement,
shader variants/bindings, offscreen drawing, presentation/resize/failure closure, samples/icon,
Windows plus Linux X11/Wayland proof, and milestone closure. No code, dependency or installed
tool changed; **1,370 declared / 1,360 headless** remains the implementation baseline.

The proposed floor is Vulkan 1.3 with dynamic rendering, synchronization2 and timeline
semaphores, a shared graphics/present queue and unextended swapchain support for windowed
presentation. Per-image present semaphores and held undrawn images preserve M11's
lifetime/failed-frame contract without maintenance1; persistent descriptors reuse existing
retirement. GLSL variants for the two small shader pairs compile to SPIR-V
through pinned host tools; Metal remains native macOS. The design corrects stale RHI prose:
pipeline entry-name fields already exist, and ADR-0019 already settled shader ownership.

**Before Step 1:** accept the two proposals, including ADR-0037's revised floor and its
recorded teardown gap. The Windows x64 candidate above passes that floor on its capability
report; Step 1 still exercises the SDK's windowed sample there, pins SDK/header/tool versions
and records the route to Linux. This Mac can supply cross-build and pure-test evidence; it
cannot replace native presentation testing. Vulkan tools remain absent from this Mac.
Both OSes and Linux's two window systems must be exercised before M13 closes. No MoltenVK,
public ABI change, material system, new-platform installer or M14 work is included.

Planning verification: the existing AGENTS.md bar passed once (format, test, native and
Metal checks, Linux/Windows null cross-checks, both 30-frame null samples). The documentation
consistency/link pass passed. No M12 performance runs or native Vulkan tests were repeated
or claimed; this change is documentation only.

**Completed M12 Step 6 and M12, 2026-09-14:** the exit is met. On the windowed Metal ReleaseSafe
sandbox, three runs each at `FOUNDRY_SANDBOX_WORKERS=0` and at the default of nine, every
parallel run beat every serial run on `step` at both workloads — the sandbox's own content 0.37
→ 0.24–0.27 ms, the 50,000-sprite user package 0.88–2.06 → 0.49–0.70 — and on `render.write` at
50,000 sprites, 0.75–1.72 → 0.34–0.36. Frame time is the display's and is not claimed. The serial
runs were unsteady, one of them 2–2.5× slower in every calling-thread span, so the worker count
was chosen from a sweep that ran each count straight after a serial control: split spans got
faster with every added worker through nine (`render.write` 1.09–1.18 → 0.33, `step` 1.27–1.42 →
0.54), so **the default stays one fewer than the logical CPUs**. The same sweep found that a pool
of any size slows the calling thread's unsplit `render.plan` and `submit` by 15–30%, leaving its
per-frame CPU only about 5% lower at nine workers; that is recorded below as debt with a revisit
trigger, not explained. §6.3's serial bucketing had already halved `render.plan` against Step 3's
comparison sort, 2.85–2.92 → 1.41–1.44 ms on the package. §10's 26 determinism tests are
byte-identical to `m11` and pass; the design and status documents are updated; the bar passed.
Codex's Step 5 was verified first, with the bar. **1,370 declared / 1,360 headless**, ten
Metal-only. Resolution: `jobs-and-threading.md`, Step 6. M12 is complete and tagged `m12`.

**Implemented in M12 Step 5, 2026-09-14:** renderer preparation now uses the explicit jobs
capability without letting a worker reach the RHI. `render2d.Config.jobs` is `serial` by default;
both samples hand it `engine.jobs()`, and `FOUNDRY_ROOM_WORKERS` joins the sandbox's existing
override for controlled comparisons. `Batcher.plan` replaces its measured-dominant comparison
sort with four stable byte-bucketing passes over `(view, signed layer)`; submission order enters
as the stable input, so the resulting total order is byte-for-byte the former comparison sort's,
with retained scratch and linear work. `prepare` maps every needed vertex buffer on the caller,
splits the complete sorted position range at 4,096 quads, lets each chunk write only its own four
vertices, joins, then unmaps and records copies on the caller.

The new integration test compares exact mapped vertex bytes, order and batch lists under
`serial`, `reversed` and a four-thread pool at 0 and 1 quad, on every side of a 257-quad buffer
boundary and every side of the 4,096-quad grain; the validation backend reports no violation. A
second test proves the bucketed permutation against the old total comparator over 2,000 draws,
all signed-layer extremes and seventeen views. Swapping the layer radix passes failed the old
order test and the new equivalence test; making every chunk write from buffer position zero
failed the exact-byte pool test. After restoration all **1,370 declared / 1,360 headless** tests
passed. Both samples completed 600 null frames at zero and default workers: Room output was
byte-identical, and every world/render result in the sandbox was identical, with only its
explicit pool-size line and the pool's one thread-array allocation differing. The bar passed.
Resolution: `jobs-and-threading.md`, Step 5.

**Implemented in M12 Step 4, 2026-09-13:** a `scene` system can split its own query.
`World.setJobs` gives the world the host's `core.Jobs`, `serial` until set. A typed query's
`forChunks(world.jobs(), grain, context, chunkFn)` splits its matches over ranges of the driving
store's dense order, and each chunk gets a `Part` whose stores are `const`, so it cannot change
the world's shape. `next` and `Part.next` share one walk, so a split visits exactly what the loop
does, in the same order. The type-erased `Query.forChunksChecked` returns `Mutated` for a world
changed before or during the split; the typed form asserts. The sandbox's orbit system now splits
at 1,024 entities per chunk, and `FOUNDRY_SANDBOX_WORKERS` sets its worker count. An integration
test steps 10,000 bodies for 120 ticks and gets the same save bytes from a loop and from splits
under `serial`, `reversed` and a four-thread pool. Breaking the guards aborted or failed the
split, refusal and save tests, and a chunk sharing a running value failed the save comparison. The
headless sandbox printed identical output at 0 and 9 workers, apart from one extra allocation for
the pool's thread handles. The bar passed. **1,368 declared / 1,358 headless**, ten Metal-only.
Resolution: `jobs-and-threading.md`, Step 4.

**Implemented in M12 Step 3, 2026-09-13:** the stages M12 will change are measurable, and the
serial baseline is recorded. `core.profile.spanMedians` gives each span's median per frame over
the frames it appears in, and both samples print one line per span at exit. `render.prepare` is
now timed in two nested halves, `render.plan` and `render.write`, for a recorder with a `plan`
step; `Renderer.plan()` is public, and `prepare` plans unless a plan is current. Baseline on the
windowed Metal ReleaseSafe sandbox, three runs each: at its own content `render.prepare` took
1.05 ms (plan 0.68–0.70, write 0.35), `submit` 0.59 and the frame 8.3 ms, held by the display;
with a 50,000-sprite user package overriding `sandbox:settings.main`, `render.prepare` took
3.69–3.78 ms (plan 2.85–2.92, write 0.85–0.87), `submit` 1.10–1.14 and `step` 0.95–0.97. **§6.3
applies: the sort is the largest cost inside `prepare`, so Step 5 replaces it with a serial
stable bucketing rather than parallelising it**, and splits the vertex writes. Breaking the guards
aborted the renderer test and failed the span and median tests. The bar passed. **1,363 declared
/ 1,353 headless**, ten Metal-only. Resolution: `jobs-and-threading.md`, Step 3.

**Implemented in M12 Step 2, 2026-09-13:** the worker pool exists, and nothing uses it yet.
`platform.Workers` starts a fixed number of threads, publishes each split under a `std.Io`
lock, lets every participant — the caller included — claim chunk indices with one atomic
increment, and waits under the lock for the job's workers to leave, so a split allocates nothing
and its job lives on the caller's stack. Nested and single-chunk splits run inline; one
dispatcher at a time is asserted; a thread that cannot start is a warning. `Os.startWorkers`
builds it with the process's `Io`, which still never leaves `platform`. `app.Config.workers`
sizes the engine's pool (null is the logical CPUs minus one, `0` is serial) and `Engine.jobs()`
hands it out. In Debug builds `core.mem.Counted` now asserts it is used from one thread. **Idle
workers park rather than spin:** after an 8 ms idle even serial work ran six times slower than
back-to-back, so the cost is the processor's state rather than the wake-up, and workers cut it —
50,000 quad-shaped items took 2.66 ms serial and 0.45 ms at five workers. Zig 0.16.0's thread
sanitizer crashes on macOS before running any test, so there is no sanitizer evidence. Breaking
the guards tripped the dispatcher assertion, aborted the exactly-once test and failed exactly the
concurrency test; a counter used from a second thread panicked. The bar passed. **1,359 declared
/ 1,349 headless**, ten Metal-only. Resolution: `jobs-and-threading.md`, Step 2.

**Implemented in M12 Step 1, 2026-09-13:** `core.jobs` is the interface parallel work goes
through, and it holds no thread. `core.Jobs` is a pointer and a one-function table, shaped like
an allocator; `jobs.forChunks(len, grain, context, chunkFn)` splits `0..len` into chunks whose
boundaries depend on `len` and `grain` alone and returns when all have run. `serial` runs them in
index order on the caller and is the default; `reversed` runs them backwards, so a call site that
depends on order fails an ordinary test on one thread. A split allocates nothing — its context
lives on the caller's frame, which the join outlives — and its arithmetic cannot overflow at the
top of `u32`. Seven tests, including results folded from slots agreeing under both executors
while a shared running total does not. Breaking the guards failed 5, 2 and 1-then-abort of the
file's 7 tests; nothing else uses it yet. The bar passed. **1,351 declared / 1,341 headless**,
ten Metal-only. Resolution: `jobs-and-threading.md`, Step 1.

**Designed M12 and accepted ADR-0036, 2026-09-13:** the owner accepted the model together with
§8's exit workload and §6.3's sort rule, as proposed.
`docs/design/jobs-and-threading.md` and ADR-0036 answer `CLAUDE.md` §9's job-system entry.
Parallelism becomes explicit, like allocation: any API that may split work takes a
`core.Jobs`, `serial` by default. Its only primitive is fork-join over chunks whose boundaries
depend on the data alone, with disjoint writes and results combined in chunk order, so any
worker count — including none — computes the same bytes, and every splitting call site is
tested under `serial`, a reversed-order executor and a real pool. Systems keep their
registration order; a system may split its own query through a view that cannot change the
world's shape. A fixed pool lives in `platform`, is created by `app` and handed on by the game;
the ABI exposes nothing. **Planning measurements:** the windowed Metal sandbox is display-bound
at its own content — ReleaseSafe median 8.2 ms at 120 Hz, about 2 ms of it CPU — and at 20,000
to 50,000 sprites `render.prepare` (about 3.8 ms) and `submit` (1–1.6 ms) grow while simulation
stays small, so the exit measures CPU time per stage rather than frame time. A scratch benchmark
put the batcher's comparison sort ahead of vertex writing, so §6.3 fixes in advance that a
dominant sort is replaced serially rather than parallelised. Six steps. No code changed;
**1,344 declared / 1,334 headless**, and the bar passed on the M11 commits it rests on.

**Completed M11 Step 9 and M11, 2026-09-13:** the existing known-debt section received its
single disposition pass. The faults M11 named are repaired; what remains is an explicit
unsupported capability, a later milestone's scope or a measured revisit trigger. Prior M5
evidence at `c8ecbb8` confirms that a person listened to the mixer, so its stale debt entry is
closed. Both real Metal sample windows were captured and inspected. A temporary external
package overrode `foundry:fonts.debug` through ordinary `fpack`/user-mod loading; the sandbox
drew the replacement cleanly at 10–11 batches, and the package was removed. Xcode GPU frame
capture and a manually minimised/restored Metal window remain honestly unverified observations,
not completed evidence and not known correctness defects.

The final gate kept Step 8's unchanged-code full bar accepted, then added distinct evidence:
the Metal-selected tests passed under API validation, including six texture replacements with
a frame in flight; `diagnostics-stress` passed; the sandbox completed bounded 3,000-, 1,800-
and 2,400-frame Metal runs and the room completed 3,000; all exited cleanly. A ReleaseSafe room
`dist` at implementation revision `6a26d3f` produced the app, dSYM, zip, inventory and notices;
strict ad-hoc codesign passed and the staged `AppIcon.icns` remained declared and present.
**1,344 declared / 1,334 headless tests**, ten Metal-only. Resolution: `hardening.md`, Step 9.
M11 is complete and tagged `m11`; M12's job-system/threading design and ADR followed the same
day (above).

**Implemented in M11 Step 8, 2026-09-13:** ordinary file reads now report the object they
opened. `Os.readFile` opens an absolute or relative path once, stats that same handle, accepts
only a regular file and reads it through the existing live size cap. A directory therefore
returns `WrongFileKind` on macOS instead of falling through to `IoFailed`; a file that grows
after stat still cannot exceed the caller's bound. Ordinary symlinks continue to follow, while
confined reads keep their component-by-component refusal. Tests cover absolute and relative
directories, allocation failure followed by recovery, the ordinary/confined symlink split,
and all existing read bounds. Disabling the kind guard failed exactly 1 of 1,334 tests. The
bar passed. **1,344 declared / 1,334 headless**, ten Metal-only. Resolution: `hardening.md`,
Step 8.

**Implemented in M11 Step 7, 2026-09-13:** captured log lines carry elapsed time as well as the
frame. The engine publishes an `app.log_sink.Stamp` — the frame, and nanoseconds since its
creation — when it is created, at the top of `beginFrame` and after the frame's own clock
reading. Logging therefore reads no clock, and a frame still reads it once. The ring's
`LogRecord` gained `elapsed`; `FoundryLogRecord` is unchanged. The session log is envelope
version 2: its header states the line format, `f<frame> <elapsed> <level>(<scope>): <text>`,
with seconds to the microsecond, or `-` before an engine has observed anything. Opening a
session clears the stamp, and the marker stays version 1. Evidence: 333 frames with both
captures on match 333 with both off in ticks, clock readings and a per-step checksum. Each
sample's 600-frame null run printed identical output with the log on and off, and its log lines
frames up with times from startup to exit. Breaking the guards failed 3, 3 and 3 of 1,333
tests. On Metal with the real clock and API validation, a 300-frame windowed sandbox logged from
`f0 0.000000s` to `f299 2.937981s` with no error. The bar passed. **1,343 declared / 1,333 headless**, ten Metal-only. Resolution:
`hardening.md`, Step 7.

**Implemented in M11 Step 6, 2026-09-13:** the UI's rectangles can share the font's texture.
`foundry:fonts.debug` now keeps solid white in its spare 96th cell, regenerated by
`scripts/gen-debug-font.py` with no other texel changed. `app.UiDrawOptions.solid` draws
rectangles from a region of that texture, which `app.uiSolidRegion` finds from the
`font_solid [ 122 42 4 4 ]` both samples now declare in their `settings` records (schema version
2). An absent, stale or out-of-range region falls back to the renderer's blank, and the resolver
warns when content changes rather than every frame. Paint order, clipping and text metrics are
unchanged. The overlay costs 2, 4 and 12 batches with 0, 1 and 5 panels open, down from 11, 16 and
32 — its clip-only floor — and the headless sandbox 10 instead of 31. **Completed in Step 9:**
both real Metal UIs and an ordinary external-package font override were captured and inspected.
Evidence: the same five-panel list drawn both ways matches
sprite for sprite except where the rectangles' texels come from; breaking the guards failed 3 and
then 1 of 1,327 tests; the text-metric corpus passed unchanged; both samples ran on Metal under API
validation; the bar passed. **1,337 declared / 1,327 headless**, ten Metal-only. Resolution:
`hardening.md`, Step 6.

**Implemented in M11 Step 5, 2026-09-13:** frame failures are told apart and cleaned up.
`FrameError.SurfaceUnavailable` — no presentation image this frame — is the only outcome a host
may skip, and `app.Engine.frameSkippable` says so for both samples; a lost surface or device, or
running out of memory, ends the run through the ordinary failure path, so the session marker says
`failed`. A failed acquisition opens no frame and spends no frame index. `renderFrame` closes a
failed frame before returning its error: it ends the pass, discards a recording that never
reached `submit` — the new `CommandBuffer.discard`, while `submit` consumes whatever it returns —
and finishes the frame, keeping the first error. `endFrame` leaves the slot's marker even when it
fails. Metal lets the drawable go on failure, presents only what submitted work drew into, and no
longer leaks an encoder or swallows a pass-list allocation failure. The recording an error used
to leave open until teardown (Steps 2–3) is now closed. **Step 9 disposition:** real Metal
resizing remains exercised; minimise/restore could not be driven without accessibility
authority and is recorded as an unverified observation, not completed evidence. Evidence: faults injected at acquisition,
preparation, recording, submission and finish; breaking the guards failed 4 and then 3 of 1,323
tests in two runs; the Metal-selected tests passed under Metal API Validation; an injected lost
device left a session log naming frame 10 and a `failed` marker; the bar passed. **1,333 declared
/ 1,323 headless**, ten Metal-only. Resolution: `hardening.md`, Step 5.

**Implemented in M11 Step 4, 2026-09-13:** declared resource usage is **validation rule 11**,
written into `rhi.md` §11 before the code. The validation backend reports a resource used as
something its usage does not allow — vertex, index, uniform, storage or sampled binding, either
end of a copy, a colour or depth attachment — and a resource declared to enter a state its
usage does not describe, through a barrier, at creation or as an attachment's final state.
`present` is the surface's alone. Bad descriptors are refused with `InvalidDescriptor`; bad
commands fail at submission. No real consumer was missing a flag; one test fixture was. The
validation device can now report unified memory for tests, so the renderer's unified-memory
branch is checked as well as its staging-copy branch. Evidence: every row tested with and
without its flag; breaking the guards failed 6 of 1,314 tests, and dropping the renderer's
unified vertex usage, run alone, failed the two-path test; both samples ran 600 null frames
with no validation report; the bar passed. **1,323 declared / 1,314 headless**, nine
Metal-only. Resolution: `hardening.md`, Step 4.

**Implemented in M11 Step 3, 2026-09-13:** `render2d` now relies on the RHI's retirement
instead of its own. Destroying a texture kills the renderer handle and destroys its GPU objects
through the RHI at once; the device keeps them until the work that used them has finished. The
frame-index queue is gone, and with it the out-of-memory path that leaked a texture;
`Renderer.deinit` no longer idles the device. Uploads stay asynchronous, with no wait added.
Each texture tracks the state its last upload left it in, so adding to an atlas no longer
declares the whole atlas `undefined`, which a backend may discard — the validation backend now
counts such discards for tests. `atlasAdd` claims packer space only after its copy is submitted
(`Packer.fit`, then `commit`), so a failed upload publishes no region and takes no space. **Not
yet:** a recording left open by a failure still holds later retirements until Step 5. Evidence:
through the ordinary registry and texture loader, repeated replacement with frames in flight,
a failed replacement then recovery, and every allocation of a replacement failed in turn;
breaking the three guards failed 13 of 1,306 tests; the Metal-selected tests passed under Metal
API Validation; the null sandbox hot-reloaded its texture 100 times in 3,000 frames with no
violation, and the windowed Metal sandbox 20 times in 600 frames under Metal API Validation
with no error; the bar passed. **1,315 declared / 1,306 headless**, nine Metal-only. Resolution:
`hardening.md`, Step 3.

**Implemented in M11 Step 2, 2026-09-13:** both RHI backends now keep `rhi.md` §3's promise of
deferred destruction. `engine/src/rhi/lifetime.zig` is the one completion model they share:
recordings numbered as they begin, submissions as they reach the queue, and a destroyed
resource's backing retained until every recording that could use it has finished. A slot's
wait covers everything submitted before that slot's frame ended, uploads outside a frame
included; `waitIdle` covers the newest submission; ending a frame covers nothing. Destroy never
allocates, because creation reserves the retirement first. Rule 9 now rejects recording through
a dead handle — directly, or through a live bind group that names something dead — instead of
rejecting the destroy, and pipelines copy what they need from their layouts. Metal holds
submitted command buffers until a wait covers them rather than relying on Metal's own retention,
and two double-release paths in its `Device.init` are gone. **Not yet:** the renderer still
keeps its own frame-index retirement layer (Step 3), and until Step 5 a recording left open by
an error path holds later retirements until teardown — memory, not safety. Evidence: an
allocation-failure sweep over every resource kind; breaking retirement and the dead-handle
check failed 10 of 1,299 tests; the Metal-selected tests passed under Metal API Validation;
the bar passed. **1,308 declared / 1,299 headless**, nine Metal-only. Resolution:
`hardening.md`, Step 2.

**Implemented in M11 Step 1, 2026-09-13:** the Metal-selected graph compiles again, test
binaries included, and its tests pass. There were two mismatches, not the one recorded: `app`'s
`NothingRecorder` named the selected backend's command types on a null-device engine, and
`engine/tests/abi_render_pipeline.zig` (added in M7, after the first was recorded) handed a
null engine's device to `render2d.Renderer`, which takes the selected one. The recorder now names
the null backend's types; the render test's engine is built on `rhi.Device`, as the other
renderer integration tests already were, so under Metal it runs on the real device. Evidence:
`check -Drhi=metal` failed with both errors before and exits 0 after; `test -Drhi=metal` exits 0;
the seven-command bar passed. **`zig build check -Drhi=metal` is now in `AGENTS.md` §3's bar.**
Tests unchanged at **1,288 declared / 1,280 headless**. Resolution: `hardening.md`, Step 1.

**M11 planning, 2026-09-13:** `docs/design/hardening.md` specifies Solid, and §12 orders
nine steps: Metal-selected test compilation, RHI retirement, renderer texture-reload
integration, usage validation, frame outcomes, shared UI atlas batches, log timestamps,
file-kind errors and the recorded-debt exit proof. Planning starts from Claude's clean,
pushed `180ef4f` handoff and accepts M10's **1,280 headless / 1,288 declared tests** and
completed integration evidence. No M11 implementation, tests or assets changed.

ADR-0035 resolves a real contract conflict: the RHI promises deferred destruction but its
validation rule rejects the retirement request itself. The design retains that promise,
requires completion to cover uploads outside frames as well as frame submissions, and makes
rule 9 test physical release and stale-handle use. It also settles usage rule 11 here, ahead
of M13, and separates temporary drawable unavailability from fatal surface/device failure.
Public C table layouts, module layering and deterministic simulation remain unchanged.

The plan includes focused negative tests, failure-safe ownership, a bounded integration
gate per step and one final disposition pass over this file's existing debt section. It does
not perform M17's whole-main review or begin later milestones. Planning verification passed:
132 local documentation links resolve, code fences balance, whitespace checks are clean and
all 14 changed files are Markdown. Unchanged engineering checks were not rerun.

**Implemented in M10, 2026-09-13:** the engine has an identity, and the line between its
identity and a game's is drawn where the release path already draws every other one. `brand/`
holds the glyph and the wordmark as masters, with `foundry.icns` and a 1280x640 social card
generated from them — `sips`/`iconutil` for the icon, `scripts/brand_card.py` for the card,
which composites through stdlib `zlib` because this machine has neither ImageMagick nor
Pillow and `sips` cannot put a transparent mark on an opaque ground. The script is a
developer script and the build never runs it.

**The icon travels the ordinary path.** `release.Description.icon` is a `LazyPath` the
*application* fills in beside `product_name` and `bundle_id`; it is staged as
`Contents/Resources/AppIcon.icns`, hashed into the inventory like every other file, and named
by `CFBundleIconFile` in the generated plist. **The helpers supply no default**, because a
default here would put Foundry's mark on someone else's product by omission — the leak I5 and
ADR-0017 prevent everywhere else. Both samples pass the engine's own icon, which is correct:
they are the engine demonstrating itself. A plist that names an icon nothing stages **refuses
the release**; that mistake survives every build step and shows up as a generic icon on
someone else's machine.

**ADR-0034** records what the marks are for and what anyone may do with them: reference is
permitted, identity is not, and Apache-2.0 §6 grants no trademark rights, so the answer had
to be written rather than assumed. `brand/README.md` says it where the files are and `NOTICE`
carries the sentence a redistributor needs.

**One thing in the plan was deliberately not built.** A window icon through `platform`: on
macOS the Dock and title bar read the bundle's icon and `SDL_SetWindowIcon` changes nothing
visible, so it would be code whose only proof is that it compiles. It belongs to M13, where a
second platform makes it visible. *Built in M13 Step 8 and read back from a Windows window.*

**Verification:** the full AGENTS.md §3 bar passes, **1,280 headless of 1,288 declared** (+2),
both new guards were broken narrowly and both failed their tests — an icon named but not
staged, and an icon name macOS would not recognise — and `zig build dist` produced a real
`Foundry Room.app` whose plist names the icon and whose `Contents/Resources/AppIcon.icns` is
in the inventory.

**Completed M9 step 8 and M9, 2026-09-13:** `docs/shipping/macos.md` was written from an
external consuming project and the credential-independent recipient exercise. The fresh
consumer imported Foundry's build declarations, obtained `Tools.fromDependency`, compiled its
own packages and used `macosApplication`; all 29 build steps succeeded and produced its own
`.app`, matching dSYM and local zip. An HTTP-transferred copy matched SHA-256 at sender and
recipient (`7ee1e46701b1bb57f56c0634c8728f34e54748694ca72c5560122cb7edee4a22`).

**The recipient behaviors crossed real process and installation boundaries.** With a clean
environment and system-only `PATH`, the app initialized SDL3/Cocoa, Metal and audio without
Zig or Xcode as runtime inputs. Window size `1000x650` and master volume `0.25` survived into
a fresh process. A relocated path containing spaces, with `Contents/Resources` read-only,
loaded a precompiled user package from the application-data `mods/` root and applied its
`900x600`/`0.40` defaults. A duplicate package then produced `DuplicatePackage`, a `failed`
marker at `discovery` and a retained error log; after removal, the next launch produced a
`clean` marker at `shutdown`.

**The signing claim stops exactly where the evidence stops.** Strict ad-hoc `codesign`
verification passed. Gatekeeper assessment rejected the artifact, as expected when no valid
Developer ID identity is installed and no notarization occurred. Quarantine metadata survived
the local transfer/extraction exercise, but this development Mac had already executed the same
code, so its later GUI launch is not claimed as a clean-recipient pass. No quarantine was
removed and Gatekeeper was not disabled.

ADR-0032 supersedes ADR-0030's milestone-gate rule: M9 closes on the implemented release path
and external-consumer proof available without private Apple credentials. Actual Developer ID
signing, Apple notarization and a quarantine-preserving launch of the exact public archive on
a genuinely clean recipient Mac are now mandatory deferred work for the first public macOS
release. The ad-hoc artifact is not equivalent. No engine/build code changed in Step 8, so the
successful Step 7 suite, full integration bar and **1,278 headless tests** remain accepted
under AGENTS.md §6 rather than rerun.

**Implemented in M9 step 7, 2026-09-13:** `zig build dist` now produces a real macOS
application, retained symbols and a transport zip, not a loose directory wearing an
application name. `tools/distribution` maps the same already-validated release plan into
`Contents/MacOS` and `Contents/Resources`, writes and validates the one generated
`Info.plist`, inspects every Mach-O dependency, generates a separate dSYM and requires its
architecture/UUID set to match the executable exactly. The room and sandbox each compile a
separate release bootstrap whose installed-content base is explicitly
`Contents/Resources/content`; the ordinary development executable keeps its existing loose
layout. There is no path search or guessed fallback between them.

**The two signing operations are deliberately different.** The local `dist` step ad-hoc
signs with no timestamp, verifies the sealed bundle and uses `ditto --keepParent`, producing
`zig-out/dist/<app>/<Product>.app`, `<Product>.app.dSYM` and `<Product>-local.zip`.
`dist-developer-id` is a separate explicit target: it refuses to exist without a stated
Developer ID identity, notarytool Keychain profile and revision, then applies hardened
runtime/timestamp signing, submits and waits, staples and validates the ticket, verifies
codesign and Gatekeeper assessment, and only then makes the final zip. Ordinary `dist`
touches no private identity, Keychain credential or network. No JIT entitlement, App Sandbox
or library-validation exception was added.

**The platform tools are the authorities and their output is checked.** `plutil`, `otool`,
`dsymutil`, `dwarfdump`, `codesign` and `ditto` run as visible build steps; the small
`fmacos-verify` tool turns leaked non-system load paths and symbol UUID disagreement into hard
failures. A game may declare nested code and its exact loader-relative dependency spelling;
the helper signs it deepest-first before sealing the application. Both `fstage` and
`fmacos-verify` are exported to an external Zig build as build-only lazy paths and remain
absent from the installed development/runtime tree.

**Step-7 evidence.** The focused distribution suite passes **31/31** checks, and its forbidden
absolute-dependency guard was broken narrowly, observed failing, then restored. Local
ReleaseSafe/SDL3/Metal artifacts were built for both samples. The room app was extracted with
`ditto` outside the checkout, its Resources made read-only, and launched from `/`: it opened
SDL3/Cocoa, Metal and audio, loaded two packages and 28 records, played six sounds and exited
after 180 frames/96 ticks. LaunchServices then opened the moved `.app` with `open -n -W` and
returned successfully. The bundle plist parses, the executable is arm64 Mach-O, every load
path is under `/usr/lib` or `/System/Library`, codesign's strict verification passes, the
dSYM UUID matches, and the zip retains the `.app` root and executable permission. Building
the public target without its three operator inputs fails with the intended diagnostic.

**At Step 7, two external gates remained unmet, explicitly.** No Developer ID/notarization
credential was provided or authorized, so no private signing, upload, accepted ticket, staple
or public Gatekeeper assessment was claimed. Step 8 subsequently proved every
credential-independent recipient behavior above; ADR-0032 carries the credentialed and truly
clean-recipient proof into mandatory public-release work. Step 7's artifact never claimed it.

**Implemented in M9 step 6, 2026-09-12:** `app.diagnostics` keeps the local evidence a session
leaves behind. It is **not crash recovery**: nothing catches a signal, resumes a simulation or
tries to save a world through state that may already be wrong. macOS writes the crash report;
what this adds is the log that was already on disk when the process died, and the record of
whether the previous session closed.

**A session opens before settings, before discovery and before the engine**, because the
failures worth keeping evidence of are the ones that happen before there is an engine to ask.
It drains a bounded capture in `log_sink` that is **separate from the overlay's ring** — its
own buffer, own level, own counter, sharing only the lock and one formatting pass — so a
console that is closed, cleared or filtered to `err` cannot empty a release log. The capture is
a queue rather than a ring: something empties it every frame, so it overflows only when one
frame logs more than 64 KiB, and then the excess is dropped and counted rather than evicted
from the front, which would renumber a stream whose value is being in order. The copy happens
under the log lock and the write happens after it.

**Five slots, claimed by exclusive creation.** `session-1.log` … `session-5.log`, each with a
marker. Exclusive creation is the whole concurrency mechanism *and* the symlink refusal: two
processes racing for a name cannot both win, and a symlink planted at one is refused without
anything testing for it. When all five are taken the least recently active is retired, decided
by the log's own modification time — which advances every frame a session drains — and a slot
written within the last minute is never retired, because an overlapping session is precisely
what §10 says must not be mistaken for a dead one. The marker is rewritten at **every stage**,
not only at the end: the session whose stage anyone needs is the one that never reached the
end, and a marker written only there would say `start` after every crash.

**Nothing about the filesystem is fatal.** No user-data directory, no free slot, a read-only
`logs/`, a failing write — each leaves a live session with stages and an ending, and the
terminal unaffected. A failing sink is disabled *before* the message about it is logged, so
the report cannot re-enter what just failed. A log stops at 1 MiB with a truncation marker, and
the append guard and the level switch are both needed: one stops the writes that never went
through the capture, the other stops the formatting.

**Diagnostics are off in a scripted run**, by the rule Step 2 set for preferences: a
frame-budgeted or headless run keeps nothing, or the bar would depend on the machine running
it (I9). `FOUNDRY_ROOM_DIAGNOSTICS` / `FOUNDRY_SANDBOX_DIAGNOSTICS` opt one back in, which is
how the evidence below was produced. The log's envelope carries application, version,
revision, target, backends, optimize mode and the resolved package order; it carries **no**
home path, including from the line that says where the log is — that names
`logs/session-1.log` relative to the data directory, and the absolute location belongs in the
shipping guide.

**Two things this found.** `samples/room` had never installed `app.std_options`, so its lines
went to std's default handler and its own overlay's log console had always been empty; one
line in its root fixed it. And a test that could not fail: breaking the cap's append guard
changed nothing observable, because the level switch had already stopped everything the test
drove — until the test was extended to write through `notePackages`, which does not go via the
capture at all.

**New surface:** `app.diagnostics.Session` (`open`/`setStage`/`notePackages`/`drain`/`finish`),
`log_sink.setSessionLevel`/`drainSession`/`resetSession`, and
`platform.os.createAppendConfined`/`deleteFileConfined`/`AppendFile`, with `FileError` gaining
a quiet `AlreadyExists`.

**Step-6 verification.** The full AGENTS.md §3 bar passes: formatting, **1,272 headless tests
of 1,280 declared**, host/Linux/Windows compilation and both 30-frame null sample runs. Three
guards were broken narrowly and their tests observed to fail, then restored. `zig build
diagnostics-stress` runs three scenarios in child processes under a 10-second deadline: an
unclean exit leaves its drained lines, a marker saying `open` and the stage it reached; the
next launch takes the next slot, reports what it found and leaves the earlier log intact; a
startup failure names its cause, marks `failed` and exits nonzero. Real evidence: the staged
ReleaseSafe/SDL3/Metal room, run from outside the checkout, wrote a session log headed
`backend sdl3/metal` and a `clean` marker; the same binary with its content removed exited
nonzero having logged `could not start: RequiredPackageMissing`, with a `failed` marker at
stage `discovery`. No macOS bundle, signing or recipient work from Step 7 onward has begun.


**Implemented in M9 step 5, 2026-09-12:** a staged release carries its attribution.
`tools/distribution/notices.zig` reads every entry in `THIRD_PARTY_LICENSES/` and generates
`THIRD_PARTY_NOTICES.txt` into the release, beside the application's own `LICENSE` and
`NOTICE` — three files, because they answer three different questions and none stands in for
another. The room's is 65 KB: both recorded entries, each reproduced **whole**, because SDL's
entry records which of HIDAPI's three licenses Foundry elected and that reasoning is part of
the attribution rather than commentary on it. Scraping the `## License text` section would
have dropped it.

**The parser reads the metadata block and nothing else.** These entries are prose documents
with tables and fenced text, and SDL's discusses the very words a parser looks for — a
whole-file scan would have found `- **Distribution:** build-time only` inside an explanation
and silently dropped a component from a legal document. So fields are read only between the
`# Title` and the first `##` heading; a line there is a field or a two-space continuation of
the one above, and anything else is refused. `distributed` and `build-time only` are accepted
with the explanatory suffixes the existing entries carry, and the word must end there:
`distributed-ish` is a refusal, not a guess.

**Nothing about attribution is optional.** `--licenses` and `--license` are required; an
unreadable directory, a directory recording nothing, or one malformed entry refuses the whole
release. A staged package's `license` identifier states that an obligation exists and
discharges none of it: a package declaring something other than the application's own license
must supply its notice as a declared input, named in the refusal with the flag that satisfies
it. Every staged package is listed with its identifier either way. The aggregate includes
every distributed entry whether or not this binary links it — the room ships Lua's notice and
links no Lua — and the generated file says so in its own text, because an aggregate that is
too large is correct and one that is too small is not. For a game outside this repository all
three files are the game's, and Foundry becomes one entry in the game's own licenses
directory, on the terms SDL and Lua are entries in Foundry's (ADR-0017).

**A test that could not fail was found and fixed.** Breaking the filename-order guard left its
test passing: it wrote files and read the directory back, and this filesystem happened to
return them sorted. Enumeration order cannot be chosen from a test, so the ordering moved into
`notices.entryNames`, which takes a listing as data and whose test does fail when the sort is
removed; the end-to-end test was kept with its claim narrowed to what it checks.

**Step-5 verification.** The full AGENTS.md §3 bar passes: formatting, **1,263 headless tests
of 1,271 declared**, host/Linux/Windows compilation and both 30-frame null sample runs. Four
guards were broken narrowly and their tests observed to fail, then restored: the distribution
near-miss rule, the build-time exclusion, the package-notice requirement, and the filename
order — the last of which is what exposed the weak test above. `zig build dist -Dapp=room`
stages 14 files including a 64,968-byte attribution; two independent runs of the packager
produced byte-identical trees, and the staged release was copied out of the checkout and run.
No diagnostics, bundle or signing work from Step 6 onward has begun.


**Implemented in M9 step 4, 2026-09-12:** `zig build dist` stages a release of a sample from
explicit inputs. The machinery is `tools/distribution`: `release.zig` is the build-time release
description — product name, bundle id, version, executable, packages, extra runtime files,
limits — and is `@import`ed by `build.zig` and by a game in its own repository through
`@import("foundry").release`, with `Tools.fromDependency` supplying the two programs. `fstage`
beside it is the packager, a consumer of `data`, `platform`, `asset` and `mod` on exactly the
terms `fpack` is: it reads packages, never executes a script or opens a library, and is not
installed, because shipping the packager inside the artifact it packages is the build residue
§8 refuses. The development install is untouched.

**Nothing is excluded by name.** A file is in a release because a record in a compiled package
names it in its `source` field, so `room.fdt`, `hall.grid`, `README.md`, `foundry.h` and `fpack`
are absent for one reason: nothing asked for them. A `.fgrid` comes from the compiler's output
and the `.grid` beside it does not ship. The room's release carries no sandbox content and no
Lua; the sandbox's carries `scripts/encounter.lua`, which is what proves runtime `.lua` is
retained. The stated package list is checked rather than computed — every `requires` in every
staged manifest must name a package that is also staged — and a record whose schema the engine
does not define, or a manifest's `native` library, is **required and not resolved**: it is
named with the exact `--extra` that satisfies it, because guessing where a custom loader's
bytes live is the assumption §8 forbids and a silently missing file fails on the recipient's
machine. `libraryFileName` moved from `abi` down into `mod` so the loader that opens a library
and the packager that stages it cannot disagree about its name.

**Nothing is copied until the whole plan is known.** A missing asset, a `source` escaping its
package, a symlink, two inputs writing one destination, two paths differing only in case, and
either explicit limit are all refused with an empty output directory. Every read goes through
`readFileConfined` — the executable and the declared extras included, split into a root and a
leaf for the purpose — so a symlink is refused by the same code that refuses one inside a mod's
package at runtime. The output is build-owned and fresh; the packager refuses a destination
that is not empty and deletes nothing.

**`dist` requires its configuration rather than imposing one**: ReleaseSafe, SDL3, Metal, and a
native aarch64-macOS target, with `-Dtarget` deliberately absent. A `build.zig` is not told
which step was asked for, so a self-configuring `dist` would configure a macOS/SDL/Metal graph
on every build, including the cross-compile checks whose whole point is to need none of it. A
wrong configuration fails with every wrong thing named at once and the exact command. A staged
release's `inventory.txt` records product, version, build, revision, target, packages, and
every path, size, mode and SHA-256 in path order — no timestamps, no absolute paths, nothing
from the machine that produced it. `-Drevision` is recorded as given and is `local` when
unstated: the build runs no `git` (ADR-0014).

**New platform surface:** `platform.os.FileMode`, `Os.writeFileMode`, and `FileInfo.executable`.
The first staged room would not start — `writeFile` creates an ordinary file, so the program
arrived without permission to execute, and "permission denied" from a path that plainly exists
looks nothing like its cause. Staging preserves the bit from the source rather than deciding it.

**Step-4 verification.** The full AGENTS.md §3 bar passes: formatting, **1,251 headless tests of
1,259 declared**, host/Linux/Windows compilation and both 30-frame null sample runs. Four new
guards were broken narrowly and their tests observed to fail, then restored: the
case-insensitive destination check, generated-asset resolution, and the rule that nothing is
copied before the plan is complete (which failed four tests at once). Real evidence beyond the
suite: `zig build dist -Dapp=room` stages 11 files and `-Dapp=sandbox` stages 10, each copied
out of the checkout to `/tmp` and run — the room opened a Metal window at 1280x720, loaded two
packages and 28 records, played a sound and exited cleanly; the sandbox ran its Lua package as
one system with its budget measured. Two independent runs of the packager over the room
produced byte-identical trees, inventory included. No notices, diagnostics, bundle or signing
work from Step 5 onward has begun.


**Implemented in M9 step 3, 2026-09-12:** an application can keep its installation read-only
and load explicitly selected packages from its platform user-data `mods/` directory. Discovery
still validates one directory at a time, but every candidate now retains the concrete,
host-assigned base directory it came from; applications combine installed and user candidates
before the existing resolver runs. Resolution owns that provenance and carries it into an
optional `app.ContentPackage.base_dir`, whose null default preserves the original single
`Config.content_dir` contract. Duplicate IDs across either root are one explicit conflict and
the diagnostic names both locations. A missing or unusable user root is an empty optional
source, never a fallback to the current directory and never a reason installed content fails.

The base survives the entire package lifetime: confined same-open package read/stamp, mounted
asset root, watcher stat, transactional content reload and remount. Directly supplied package
file/root paths are refused unless they are confined relative paths. Native loading uses the
resolved entry's base; scripts receive no filesystem path at all — their package is mounted in
`asset` and binding 1 still copies source through `FoundryApi_v2`, preserving I4 and both ABI
tables byte-for-byte. Relative `HOME`, `XDG_DATA_HOME` or `APPDATA` values are now refused by
`userDataDirAlloc` instead of becoming cwd-relative authority.

Both samples discover their installed root and user `mods/` root separately. Windowed runs do
so normally; deterministic headless runs admit ambient user packages only when an explicit
`FOUNDRY_*_PACKAGES` selection asks for one, extending Step 2's hidden-input rule without
preventing null-backend proofs. A disposable package built outside the repository was placed
under macOS Application Support, discovered by the shipped sandbox, registered as the second
Lua system, logged from its first update and exited cleanly without changing the install.

**Step-3 verification.** Focused script integration passes all 10 real-Lua tests; the complete
suite passes **1,237 headless tests of 1,245 declared**. The full AGENTS.md §3 bar passes:
formatting, host/Linux/Windows compilation and both 30-frame null sample runs. Root-specific
tests cover separate installed/user discovery, duplicate origins, unavailable roots,
spaces/non-ASCII and read-only installed paths, engine ownership after resolution teardown,
confined package paths, user-root asset/script load and reload, remount provenance, relative
environment rejection and native libraries from the user root. No release staging, notices,
diagnostic session or bundle work from Step 4 onward has begun.

**Implemented in M9 step 2, 2026-09-12:** both samples now start the way `distribution.md` §4
says an application starts. Each carries a `config` record in its **own package** —
`room:config.main` and `sandbox:config.main`, against a `config` schema authored in that
sample's `.fdt` — holding a window width, a height and a master volume. Each declares its own
settings schema **in Zig** (`room:preferences`, `sandbox:preferences`), which is deliberately
*not* registered with the content store: preferences are not content, carry no manifest and are
not merged (ADR-0031), so no package can see or override one. At startup the application reads
its settings file before discovery — because the set of packages a player enabled is one of the
things kept there — creates the engine on its bootstrap window defaults, loads content, and then
resolves each value through the three layers in order: built-in fallback, content record,
player's file. The result is applied through interfaces that already existed, `setWindowSize`
and `Mixer.setMasterGain`, before the first ordinary frame. A windowed sandbox run opens at
1280x720 and resizes to the 1152x648 its package asks for, which is the content layer visible
on screen.

**What is written back is only what the player chose.** A resolved value carries its origin, and
a field is encoded only when that origin is `.user` — writing back a content default would
freeze it, so the package that supplied it could never change it again. A content hot reload
re-resolves every field whose origin is not `.user`, which is §5's rule made literal: a reload
may move a default and may not move a choice. Changes coalesce: the room's volume slider reports
every frame of a drag and the file is written once, sixty quiet frames later, and once more at a
normal shutdown.

**Two rules decide whether preferences are live at all, and both matter when running the bar.**
A **headless** run neither reads nor applies them — it has no window to size and no audible
mixer, so reading them would be a hidden input with no visible effect (I9) and would make a
scripted run depend on whatever is saved on the machine running it. A **frame-budgeted** run
reads and applies them and never writes them (§4). So every `FOUNDRY_SANDBOX_FRAMES` /
`FOUNDRY_ROOM_FRAMES` run touches no user directory at all — confirmed: a 90-frame windowed
sandbox run created nothing under `~/Library/Application Support`. The deliberate cost is that
the bar exercises the fallback and content layers and never the user layer; that layer's evidence
is `engine/tests/settings_startup.zig` and a windowed run by hand.

**New engine surface, all of it opt-in:** `app.settings.File` (where the file is, whether this
run may write it, when a change is written), `Layer`/`Origin`/`Resolved`/`resolveInt`/
`resolveFloat` (the resolution walk), `IdSet` (the enabled-package set, sorted and unique so its
bytes are canonical), and `platform.os.isValidAppName`, which `Os.init` now enforces — widening
`app.InitError` by one member. The samples keep what is genuinely theirs: which fields exist,
what counts as a usable value, and where a resolved value goes.

**Step-2 verification.** The full AGENTS.md §3 bar passes: formatting, **1,241 declared /
1,233 headless tests**, host/Linux/Windows compilation, and both 30-frame null sample runs. The
10 new tests are §12's Defaults row: an application starting on its package's own defaults out
of a real `.fpk` loaded by a real engine; a saved preference outranking the package and surviving
into a **fresh `File` that carries nothing from the one that wrote it**; a content reload moving
the height and leaving a chosen width where it was; two application directories on one machine
not reading each other's file, and a foreign schema in the same directory being preserved rather
than replaced; a drag of ten frames writing nothing and settling into one write; a run with
writing off changing nothing on disk; and the resolution walk itself — the highest layer with a
usable value winning, an out-of-range value losing to the layer under it, and a selection that is
partly wrong not being partly used. The user directory in those tests is a real one: `HOME`,
`XDG_DATA_HOME` and `APPDATA` are pointed at a temporary directory, so `userDataDirAlloc` derives
what it would on a player's machine.


**Implemented in M9 step 1, 2026-09-12:** the user's own preferences, on disk, and the write
that puts them there safely. `engine/src/app/settings.zig` is the `settings.fset` envelope —
magic, envelope version, the application's schema id and version, two section lengths, and one
field block written against that schema with `data.BlockWriter`, so a settings file is the same
layout a record and a save already use rather than a second one that can drift from it. The
file is bounded before it is believed: 64 KiB total, 64 fields, nesting 4, 128 list elements,
1,024-byte strings, every offset and presence bit checked, and every present field read once so
that a decode either succeeds whole or fails whole. `platform.Os.replaceFileConfined` is the
write: a temporary sibling created exclusively under a host-supplied root, filled, flushed to
the device, and then renamed over the destination as a **leaf** — so a symlink sitting there is
overwritten rather than followed, nothing ever truncates the old file, and every failure before
the rename leaves the previous bytes exactly as they were. `app.SettingsStorage` puts the two
together: a first run reports `absent`, a damaged file is kept as `settings.fset.bak` before it
is replaced, and a file written by a newer build or a different schema version is **preserved**
and disables writing for the session, because an older build silently overwriting newer
preferences is a user's settings destroyed by an update.

**Step-1 verification.** The full AGENTS.md §3 bar passes: formatting, **1,231 declared /
1,223 headless tests**, host/Linux/Windows compilation, and both 30-frame null sample runs.
The 24 new tests are the evidence the design asks for in §12: a round trip of every value kind
a preference can be, byte-identical encodes of equal values, an absent field staying absent
rather than becoming zero, every truncation past the header refused, a trailing byte refused, a
string offset pushed outside its section refused, a reserved flag refused, a presence bit for a
field the schema does not have refused, a nonfinite float refused from a caller *and* from a
file, values past the file's own bounds refused, four shapes of unusable schema refused, a
newer envelope, a newer schema version, an older schema version and a foreign schema each told
apart, encoding driven through an allocator that fails at every step, and — on real files in a
real directory — save-then-reload through a second `Storage`, the damaged-file backup, a
preserved file that `save` refuses to touch and that is byte-identical afterwards, an unreadable
root that disables writing instead of relocating, and a replacement that leaves the old file and
no temporary behind when the directory refuses it. Nothing about the samples, the package roots,
the build targets or the ABI changed.


**M9 planning, 2026-09-12:** `docs/design/distribution.md` is the specification and §14 the
eight-step order. ADR-0030 records ordinary-package release staging/macOS artifacts and
scoped platform tools; ADR-0031 separates host bootstrap, content defaults and user state.
The steps are preferences, sample configuration, user package roots, release staging,
generated attribution, persistent diagnostics, macOS application, and the recipient exit
proof. No implementation code, schemas, build targets or generated releases were added.
M8 baseline `8c27f07` and Claude's completed verification are accepted, not rerun for this
documentation-only task. Existing test count remains 1,207 declared / 1,199 headless.
Planning verification: documentation consistency reviewed, 103 local documentation links
resolve, and whitespace checks pass. No engine/build code changed or tests were rerun.

The design preserves the existing module graph, `.fpk`/asset formats and v1/v2 public ABI.
User settings reuse binary field blocks, user mods retain their own mounted roots, and the
reference release is the existing room in ReleaseSafe/SDL3/Metal. Signing/notarization and
recipient testing are explicit external gates; no access or successful release is assumed.
The remaining Metal concerns below are recorded risks for the release gate, not silently
fixed or re-audited during planning. At that planning handoff, Step 1 had not started.

**M8 completion record:**
The restricted Lua runtime, ordinary script package assets/manifests, additive ABI v2 typed
source copying, binding 1's bounded content/world surface, the package lifecycle that drives
it, candidate-VM replacement, isolation, deterministic behavior and the author guide are
implemented and proven. **All three modding tiers now work.**
**A script package runs and can be edited while it runs**: the sandbox's own package ships
one, it lights four beacons around the world origin on a fixed tick and puts them out again,
and saving an edit to its `.lua` beside the executable changes what it does on the next tick
without the world, its state or its entities being disturbed. A mod author's package does the
same from a directory outside this repository, through the shipped sandbox and nothing else.

**Implemented in step 8, 2026-09-12:** `docs/modding/script-mods.md`, written by doing what it
describes. A script package — `mod.fdt`, one content file, one `.lua` — was built in a directory
outside this repository, compiled with the installed `fpack`, installed as a `.fpk` and its own
directory beside it, and enabled by content ID in the sandbox with `FOUNDRY_SANDBOX_PACKAGES`.
It ran as its own registered system beside the sandbox's own script package, spawning and
removing the entities its content describes on a fixed tick. It was then edited at the same
state version, migrated to `state_version 2` through its own `migrate`, broken with text that
does not compile, and repaired — all while the host kept running.

**The sandbox is a script-capable host, which is why step 8 needed no proof harness.** M7's
native guide had to describe a host the author must write, because the sandbox binds no native
loader. Tier 2 needs no such caveat: the sample registers the source loader, publishes its
subsystems through the public ABI and runs up to four script packages, so a mod author's first
script runs in the program this repository ships. No engine header, no engine source and no
private path is involved on the author's side.

**Step-8 verification.** The guide was checked the way it will be used: the package was rebuilt
in a fresh directory **from the listings on the page alone**, and §4's and §5's commands were run
again from a clean install. It reproduced the first run line for line — the same 2,070-byte
`.fpk`, the same first-run output, the counter continuing at 13 across the edit and at 26 across
the migration, the same warning naming the same source line, and the same recovery — then exited
cleanly after 12,000 frames and 720 ticks with no error-level line. Every output block on the
page is from that second run. Two packages ran together throughout and shared neither globals,
state, heap quota nor entity ownership; the aggregate peaked at 89,844 bytes of the 160 MiB
budget with a candidate VM in flight. The full AGENTS.md §3 bar passes: formatting, **1,207
declared / 1,199 headless tests**, host/Linux/Windows compilation and both 30-frame null sample
runs. No engine code changed in this step, and the public ABI is untouched.

**One measurement artifact, recorded so it is not read as a defect.** The instruction counter
advances by `hook_period` at each hook, so a reported peak is quantized to 100 and a preparation
that executes fewer than 100 VM instructions reports zero. Metering and enforcement are
unaffected; the reported number is a lower bound rounded down.

**Implemented in step 7, 2026-09-12:** the complete accumulated adversarial and determinism
matrix of `scripting.md` §14. The isolated runtime now exhaustively injects allocation refusal
at every snapshot and migration allocation point, checks unchanged aggregate accounting and a
healthy next invocation, rejects oversized/non-persistable state and all three non-finite
float forms, exercises the forbidden-library/metatable/protected-call escape attempts, and
classifies bounded native helper work as its own `native_work_limit`. A child-process harness
runs infinite-loop, recursion and heap-exhaustion cases under a host-side three-second deadline,
so a missing deterministic guard fails the suite instead of hanging it. Real ABI/world tests
prove that two package VMs share neither globals, state, heap quota nor entity ownership; compare
two fresh fixed-tick runs byte-for-byte across different frame pacing; and carry missing,
escaping/symlinked and restored source through the real asset/manager path while old code keeps
running.

The measurement surface is deliberately private host instrumentation, not public ABI and not a
Lua capability. It records aggregate and per-VM heap high-water marks plus peak instruction,
ABI-call, spawn and log counts; simulation never observes it. The runnable sandbox measured its
2,918-byte source at about 34 KiB peak VM heap and 54 KiB peak aggregate memory during a live
bad-edit/recovery cycle, with 100 peak update instructions, 22 ABI calls, one spawn and one log
in the busiest invocation. Those values are far below §8's 8 MiB VM, 160 MiB aggregate,
100,000-instruction, 2,048-call, 8-spawn and 8-log defaults, so no default was changed.

**Step-7 verification:** the focused isolated runtime suite passes 56/56 and the real ABI/world
suite passes 10/10. The full AGENTS.md §3 bar passes — formatting, all 1,199 headless tests,
host/Linux/Windows compilation and both 30-frame null sample runs. There are **1,207 declared
tests**, less the documented 8 Metal-only tests. Deliberately disabling the instruction hook
first failed strict C compilation and, with its symbol retained, made the runaway child hit the
three-second host deadline; deliberately downgrading the bounded-native-work category failed
the exact `NativeWorkLimit` assertion. Both exact mutations were restored before the bar.

**Runnable evidence:** in a real SDL window, replacing the installed script with invalid text
logged the precise source/line syntax failure and said the last working version remained active;
the window, controls, fixed ticks and beacon cadence continued. Restoring the confined source
then logged `'sandbox:content' is running new code (1 reload(s) in)`, and the same live world
continued to a clean bounded exit.

**Implemented in step 6, 2026-09-12:** `script.Manager.pollReload` — §12's transaction, one
package per call in resolved order. It observes the entry's source revision through v2,
remembers the last revision it attempted so text that does not compile is compiled once
rather than once a frame, copies the new source under the aggregate budget, snapshots the old
state, builds a candidate VM beside the running one, loads and validates its module, and
either restores the state directly (the state version is unchanged) or requires the module's
own `migrate(old_state, old_version)` and validates what it returns. **Every step before the
commit may fail and failing changes nothing** — not the VM, not its state, not the ledger,
not the registration, not the world. The commit allocates nothing and runs no script code: it
moves a `Runtime` value into the slot and closes the one it replaced. Three C entry points
carry the state — `snapshot_state` (with the same NULL-buffer sizing probe
`script_source_copy` has), `restore_state` and `migrate_state` — and the tagged value tree
they write is bounded by §8's own state limits, ordered by §9's key order, and never leaves
the process.

**Three things step 6 decided rather than inherited.** A fault **snapshots before it closes
the VM**, because §12 lets a faulted package be replaced on a new revision and forbids running
`init` over a world the package has already changed; the bytes are held only until a VM holds
the state again. A package that **never registered** is re-activated rather than replaced —
it has no state, no owned entities and no system, and `init` is not "init over an existing
world" for a package that has never run. And a **refused replacement logs at warning level**
and says the last working version is still running, because a package that is still running is
not an error; a fault that disables one still logs at error.

**Step-6 verification:** the full AGENTS.md §3 bar passes — formatting, host/Linux/Windows
compilation and both 30-frame null sample runs. The suite declares 1200 tests, **1192
headless** after the documented 8 Metal-only tests. Thirteen new tests cover state crossing
without re-`init`, refused source keeping the old code and state, versioned migration, a
changed version with no `migrate`, `migrate` obeying preparation's rules, fault recovery from
the state a fault left behind, state an update corrupted refusing the replacement, twelve
reloads under one registration with bounded memory, content moving under a script whose
replacement was refused, identical bytes from a state built two ways, a never-loaded package
retried when its source is fixed, and two real-world tests that rewrite a package's `.lua` on
disk, reload the asset and prove the new code destroys entities the old VM spawned. Seven
guards were broken one at a time and each failed its own test: losing the attempted-revision
memo, running `init` instead of carrying state, treating a changed state version as unchanged,
not closing the replaced VM, re-activating instead of replacing, accepting a value the
snapshot cannot persist, and running `migrate` as an update. Every edit was restored. The
public ABI did not change; `foundry.h` is byte-for-byte what step 3 left.

**Runnable evidence:** a headless sandbox run with the installed script edited underneath it
logs beacons 1, 2 and 3 on the original code, then `'sandbox:content' is running new code`,
then **beacon 4** — not beacon 1 — so the state crossed and `init` did not run; the next cycle
destroys all four including the three the previous VM spawned. Replacing the file with text
that does not compile logs one warning saying the last working version is still running, and
the beacons keep their cadence.

**M9 boundary:** M8 is closed and tagged. M9's design is written in `distribution.md`, and
its planning handoff stops before implementation Step 1. `scripting.md` §15's six open questions stay
open; none was closed by implementation, and durable script state across a process restart is
still the first of them.

**Implemented in step 5, 2026-09-12:** the author's module contract (`scripting.md` §11) as
three protected C entry points — `load_module` evaluates the chunk and validates the table it
returns, `init_state` calls `init()` and validates the state it returns, `update` calls
`update(state, step)` — and `script.Manager`, which holds one stable slot per package. The
slot is what the world's system callback points at for the world's lifetime; what is replaced
underneath it is the VM, never the registration, the issued identity or the ownership ledger.
Activation copies the source through v2 under the manager's aggregate budget, prepares the VM,
loads and validates the module, runs `init`, and **registers the system last** — so a refused
registration leaves nothing for the world to call. Preparation now spends §8's separate
1,000,000-instruction budget. Every failure carries a `FoundryScriptCategory` a host can
branch on and the line Lua knew, formatted into §13's diagnostic and written through the
package's own attributed log, with repeats suppressed after the third identical report.

**The application owns the wiring, and the sandbox is the reference for it.**
`samples/sandbox/scripting.zig` registers the source loader, binds an `abi.Host` over the
sample's engine and world, issues one identity per package and holds the manager; it is the
only file in the sample that names `abi` or `script`, and the `mod.Entry` →
`script.Descriptor` conversion lives there. A build without the pinned Lua gets
`scripting_absent.zig`, answers the same calls, links no Lua and still runs.

**Two things step 5 decided rather than inherited.** §13 asks for a logical source filename;
the public ABI publishes a script's bytes and revision, not its path, so a diagnostic names
the **entry record's own spelling**, read out of content through `content_find` and
`record_name`. And a manager belongs to one world's lifetime (§3), so loading a save in the
sandbox stops its scripts once, with a log line, rather than appearing to run while nothing
calls them.

**Step-5 verification:** the full AGENTS.md §3 bar passes — formatting, host/Linux/Windows
compilation and both 30-frame null sample runs. The suite declares 1187 tests, **1179
headless** after the documented 8 Metal-only tests. Fourteen fake-host tests cover mixed
packages, a refused binding version, both capacities, one script failing beside a healthy one,
the module and state contracts, teardown and the aggregate budget; two real-table integration
tests drive a registered system from `World.update` over real merged content. Five guards were
broken one at a time and each failed its own test: accepting an unrecognised lifecycle field,
letting a state table be reached twice, publishing a slot whether or not the world took its
system, never releasing a source reference, and accepting any binding version. Every edit was
restored. The public ABI did not change; `foundry.h` is byte-for-byte what step 3 left.

**Implemented in step 4, 2026-09-12:** the `foundry` Lua module, binding version 1 — 39
functions covering identity, a deterministic RNG, attributed logging, content walks, record
and list reads, world inspection, template spawning and script-owned entity removal. Each is
validation over one `FoundryApi_v2` entry in a C frame, so no Zig frame is live when a Lua
error is raised and no capability exists that the public table does not already publish. The
VM receives the table through the `FoundryGetApi` a native mod gets, never an engine pointer.
`world_spawn` preflights a template (a `foundry:entity` of at most 32 savable components and
64 KiB) and reserves its ledger entry before asking the world; the preflight is cached against
the content generation. Absence answers `nil, name`; malformed arguments, stale handles, phase
and ownership violations and every budget raise. The environment gained `select`, deterministic
`pairs`, and the bounded `math` and `string` groups, all by allowlist.

**The one design correction:** `scripting.md` §11 puts the entity-ownership ledger in a manager
slot that does not exist until step 5, and a ledger owned by the VM would be lost at step 6's
VM replacement. The ledger and the shared memory budget are therefore **caller-owned structs
passed to the VM by pointer**, which step 5's slot simply holds. Recorded in that file's
Resolution — 2026-09-12, step 4.

**Step-4 verification:** the full AGENTS.md §3 bar passes — formatting, host/Linux/Windows
compilation and both 30-frame null sample runs. The suite declares 1172 tests, **1164 headless**
after the documented 8 Metal-only tests. Ten fake-table tests fix what the bridge does with an
answer; three integration tests drive the real table over a real world and real merged content,
including a spawn refused by an exhausted world allocator that leaves no entity and no
ownership behind. Four guards were broken one at a time and each failed its own test: letting
preparation mutate the world, not stamping a record with its invocation, removing the
per-call charge, and publishing one extra table entry. Every edit was restored.


**Implemented 2026-09-10:** PUC Lua 5.5.1 is pinned from the official archive and compiled
directly with Zig into the optional L6 `script` consumer. Its private C bridge contains every
potentially raising Lua operation behind `lua_pcall`; the Zig side supplies a stable,
caller-owned allocator context, while the C allocator enforces the initial 8 MiB VM quota and
the instruction hook enforces the 100,000-instruction default. The deliberately small fixture
environment is constructed by allowlist and exposes no OS, package, debug, coroutine, dynamic
load or protected-call escape. The fixture executes text and returns one integer solely to
prove the boundary; it is not the M8 author contract.

**Runtime evidence:** 14 focused tests execute text; reject forbidden globals and binary/NUL
source; stop runaway and recursive code; force every early allocation index through successful
bootstrap and execution; exercise real heap exhaustion, compile/result/teardown failures and
stable non-string diagnostics; and prove a faulted VM can execute healthy text afterward.
The step-1 suite was **1131 headless tests**. Deliberately disabling the hook exceeded an
external three-second deadline; bypassing the heap check failed the quota test; admitting a
`debug` global failed the allowlist test. Each exact mutation was restored before the bar.

**Implemented in step 2, 2026-09-10:** `foundry:script` version 1 is an ordinary engine-declared
asset schema. Its runtime-registered loader accepts exactly `lua-5.5`, copies valid UTF-8 text,
rejects NUL/binary chunks, applies a 256 KiB pre-read bound, and publishes a nonzero monotonic
revision that refuses exhaustion rather than wrapping. Package-selected reads traverse opened
directory handles without following symlink/reparse components; fpack uses the same confined
primitive for authoring/import reads. `.lua` derivation emits both source and language, while
an explicit record may choose a stable ID or override a source.

`foundry:mod` is now schema version 2 with one appended optional `script { entry id, binding
u32 }` field. Binding 1 requires a declared ABI range containing v2; schema-v1 packages remain
readable, and the descriptor survives discovery/resolution. A package naming both native and
script code keeps its content but the native loader refuses activation before opening an image.
Native compatibility now examines all offered table versions rather than one hardcoded value.
The end-to-end proof compiles, discovers, resolves, mounts and reads a script-bearing package in
an asset-only host with no Lua dependency. **The full suite is now 1142 headless tests.**
Temporarily enabling symlink following made the confinement test fail; the exact edit was
restored and the focused platform suite passed.

**Implemented in step 3, 2026-09-10:** `FoundryApi_v2` is a separate flat table containing the
unchanged 135-call v1 surface in the same relative order plus `script_source_copy`. Both versions
remain available at stable distinct addresses; native compatibility now considers v1 and v2.
The host supplies the exact registered script-loader identity, so a stale asset is distinguished
from a live payload with the wrong provenance. A valid sizing probe publishes both byte count
and nonzero revision, an undersized call copies nothing, and success copies exact source bytes
without a terminator. A C99 consumer using only `foundry.h` proves query, acquire, copy and
balanced release over a packaged script asset.


**Written 2026-09-09:** [ADR-0028](docs/adr/0028-scripting-lua.md) selects restricted
Lua 5.5.1; [ADR-0029](docs/adr/0029-script-host-and-reload.md) specifies the public ABI
consumer and stable-callback reload architecture; [scripting.md](docs/design/scripting.md)
specifies the runtime boundary, script assets, manifest v2, additive ABI v2 source copying,
bounded content/world bindings, failure policy, state migration and verification.

**Eight implementation units, in `scripting.md` §16:** runtime containment; script assets
and manifests; ABI v2 source access; bounded bindings; package lifecycle; hot reload;
adversarial/determinism proof; outside-tree author guide and milestone closure. **All eight are
complete, 2026-09-12.** The sample script is
`samples/sandbox/content/scripts/encounter.lua`. Reload, performance defaults, the full
adversarial matrix and the independently followed author guide are all proven.
At that M8 planning handoff, M7 was complete and M9 remained undesigned; see the current
M9 planning handoff at the top of this file.

**Step-3 verification:** focused source-copy and agreement tests pass. Deliberately narrowing
the C capacity width failed the signature harness; swapping two same-typed Zig entries failed
textual order, compiled layout and side-by-side checks. The exact edits were restored. The
suite declares 1155 tests, or **1147 headless tests** after the documented 8 Metal-only tests.
The final AGENTS.md §3 bar covers formatting, host/Linux/Windows compilation, installed-header
C99/C++17 consumers and both 30-frame null sample runs.

The architecture uses one VM and one stable system callback per script package. Reload
prepares an isolated replacement and explicitly migrates bounded state; failure preserves
old code/state, but active tick effects cannot be rolled back. The initial gameplay surface
reads content/world state and spawns/removes script-owned template entities. Larger bindings,
native unload, durable script saves and an editor are deliberately not smuggled into M8.

---

**M7 completion record (2026-09-09): M7 is complete, all seven steps.** Both ADRs are accepted,
`docs/design/public-abi.md` is written, **`engine/src/mod/` exists** — a new L2 module holding
manifests, discovery, dependency resolution and a stable topological sort — and **`engine/src/abi/`
exists**: the types that cross the public boundary, the hand-written `foundry.h` that specifies
them, the agreement that keeps the two the same, and **`FoundryApi_v1` — one hundred and
thirty-five calls a mod can make**, including the world, rendering, UI, audio and collision,
and the native loader runs package-local code through the documented lifecycle. **1117
headless tests**, up from 981 at the start of the milestone.

**The exit criterion was executed outside this repository.** The exact C99 mod in
`docs/modding/native-mods.md` compiled against only the installed `foundry.h`; its manifest and
content compiled with `fpack`; and a separate host discovered `lanterns:mod`, resolved it after
`foundry:core`, merged its content, and loaded its package-local dynamic library. The mod read 41
from `lanterns:config`, registered the `lanterns:counter` component and `lanterns:advance`
system, and changed the component to 42 on the first update. No engine source or private header
was part of the mod build. The proof itself stays outside the tree; the durable artifact is the
guide that was followed, which resolves `public-abi.md` §18 open question 1 without turning the
mod into a privileged in-tree sample.

**What step 1 actually finished is M3's claim.** Tier 1 content modding has worked since
2026-09-05; what it lacked was a way for a package to be *found*. Now every package in this
repository — the engine's own first — carries a `foundry:mod` record naming itself, `fpack` reads
a package's name and version out of that record and has lost `--name` and `--version`,
`build.zig`'s content table has lost its `id` column, and **both samples compute their load order
instead of writing it**. Each names two content ids: the package it cannot run without and the
package it is. `FOUNDRY_SANDBOX_PACKAGES` takes **content ids** rather than filename stems, which
is the visible half of ADR-0027 — a mod is identified by what it calls itself, and where its file
sits stopped mattering. `docs/modding/content-mods.md` was updated and then followed verbatim: a
package compiled with no `--name`, discovered by its manifest, enabled by id, loading third behind
`foundry:core` and the sandbox's own.

**Five things the implementation settled that the design had not**, recorded in
`public-abi.md`'s Resolution section and worth two of them here. **The manifest schema is
engine-declared, not content-declared** — the design said "declared in `content/core`" and that
cannot work: `fpack` must know the record type to *check* a manifest, and a package zero that had
to be compiled before anything else could be checked would be a privileged path in the compiler,
which is the shape I3 refuses. And **the manifest has a fixed filename**, `mod.fdt` at the package
root, forced by an ordering nobody had looked at: the parser expands a bare schema name using the
package's namespace, and the namespace now comes from inside the package, so the pre-pass has to
read one file before it knows anything and therefore has to know which file. The rule it costs an
author is one: write `foundry:mod` out in full.

**Step 2 is the type layer, and it publishes no capabilities at all.** `abi` is at L5, a peer of
`debug`, and depends on `core` alone — it will gain a module per group of capabilities and will
**never** gain `rhi`. What is in it: results, strings, opaque handles, cursors, the entry-point
signature that can never change, and `foundry.h` — hand-written, C99, installed to
`<prefix>/include/foundry.h`, and the *specification* rather than a description of the engine.

**What keeps the header true is a translation unit that fails the build.** `agreement.c` includes
it, asserts every size, every offset and every member's width, and is attached to the `abi`
**module** rather than to the test binary — so it compiles on `zig build check` too, for
`x86_64-windows` and `x86_64-linux` as well as the host. `agreement.zig` asserts the same numbers
from the Zig side and then does the part no assertion can: it pushes a string, a handle in each
direction and a cursor *through* the boundary, because matching numbers prove two layouts are the
same shape and only a crossing proves they are the same layout. All of it was verified by breaking
it — and the first deliberate break, `uint64_t len` changed to `uint32_t`, **passed**, because the
struct pads back out to sixteen bytes. That is why member widths are asserted now.

**Nothing had to be converted at the boundary**, which is M0 being paid back: `ContentId` crosses
as `core.ContentId` because it was made an `extern struct` for this, and a handle's 64 bits are
`core.Handle.bits()`, written down then for the same reason.

**Verified beyond the suite:** a stub mod including only `<foundry.h>` from the install tree
compiles `-std=c99 -pedantic -Werror` for macOS and for `x86_64-linux-gnu`, exports both entry
points, and the header compiles clean as C++17 as well.

**Step 3 is the skeleton, and it is what `app` and `data` already answer**: result names,
logging, content identity, the frame, the profiler, the memory report, content, records,
packages, schemas and assets. A mod can already read a record type it has never heard of —
ask the schema what each field is, call the matching reader — which is the overlay's inspector
made public, one milestone after ADR-0025 required it be built as if it had to cross a C ABI.

**Two properties are checked by walking the table rather than by remembering.** Every entry
called with zeroed arguments returns an error and does not fault; every entry on a host with
nothing bound answers `unavailable` rather than `not_found`. Both use `inline for` over
`Api_v1`'s fields, so **a capability added without a refusal path fails rather than ships** —
which is the only version of that guarantee that survives a table of eighty-seven calls.

**`Host` is generic over the engine's type**, and that is the decision the rest of the step
rests on. `app.Engine` is `EngineOf(platform.Platform, rhi.Device)`, so a host that named it
would have dragged a window and a device into every test of a call that reads a record. A test
binds a **fake engine with a real content store and a real asset registry** instead, and every
boundary test runs headless. It is the null-backend argument one layer up, and it is why
`platform` joined `abi` here rather than at step 6: an `asset.Registry` takes an `Os`.

**Where the design had not looked** is `record_nested`. A sub-record "answers the same field
calls one level down" — right, but a view into a compiled block is three slices and a handle is
sixty-four bits. So the host keeps a **ring of views** with generational handles: one stays
valid until enough further ones are opened, and a recycled view, or one that survived a content
reload, answers `invalid_handle` rather than reading freed memory.

**Step 4 is `scene`, and it is two thirds of the exit criterion.** A host lends its world the
way it already lends its engine, and twenty-four calls appear: register a component type, walk
the ones that exist and ask each what it is, create and destroy entities, add and remove
components, register a system, run a query, spawn from a template, read a component through its
schema, and — for the type the calling mod itself registered — borrow its raw bytes. A world
the host never lent answers `unavailable`, like every other absent subsystem.

**The milestone's real limit surfaced here, and it is honest rather than hidden.** A component
type a *mod* registers has no serializer, because writing one from C means calling back into a
field-block writer — a sub-surface this step would have had to invent. So a mod's own type is
transient state and behaviour today: its owner gets the bytes, `world_read_component` answers
`unsupported`, and `world_component_type_savable` says so ahead of time. Reserved struct fields
were considered and refused; the versioned-struct path I8 already defines is the honest one, and
what this owes step 7 is now written down.

**Three defects the step found, each in a different half of the boundary.** A C mod could not
construct a `FoundrySchemaId` **at all** — every call taking one could only be fed by a call
returning one, and a mod naming its own component type has nothing to start from; the header
gains `foundry_schema_id` beside `foundry_content_id`, cross-checked against the engine. The
agreement **did not re-run when only the header changed**, because `agreement.c`'s object is
cached against the C file, so the one edit the mechanism exists to catch was the one edit that
left the build green; `agreement.zig` now embeds the header, and two checks read that text so
the embed is a check rather than a trick. And `template` is a **C++ keyword**, so the header did
not compile as C++ at all — renamed, with a test that walks the header for the keywords C++ has
and C does not.

**A described component is a frame-lifetime borrow**, which is a second lifetime the host's
nested views did not have. `world_read_component` serializes into the frame arena, so what it
returns dies at the next frame, where a view into a loaded package lives until a content reload.
A view now records which of the two it has, and the test asserts both: the frame boundary that
kills the component view leaves the package view working.

**The assertion audit was small, and that is the six milestones paying out.** Five assertions
are reachable in `scene`; the only premise a mod can falsify is mutation while iterating, which
is exactly what §15 predicted. The query's checked form is load-bearing; the entity and type
walks are caught by their cursor's generation stamp and still take the checked form, because no
entry point may call an API that can assert.

**Step 5 is the rest of the engine-facing surface.** Eleven render calls publish content-backed
textures, sprites, text, views, the host camera and frame statistics; twenty-four UI calls publish
the existing immediate-mode widgets without exposing a context or platform input; six audio calls
publish voices through checked command queueing; seven collision calls publish bodies, movement
and counted caller-buffer queries. Missing subsystems remain `unavailable`, never missing entries.

**Three integration defects were found rather than documented away.** A pushed UI id initially
erased its region seed and aliased sibling panels; a maximum-size body-contact buffer lost one
slot to the body itself; and a renderer-local texture handle could appear valid in a second
renderer. The fixes are exercised directly. Texture wrappers retain an asset reference and
resolve its current payload through the exact loader identity on every draw, so they also follow
a successful asset reload instead of retaining a stale GPU handle.

**Step 6 is the native lifecycle.** The resolved order now carries each manifest's ABI range
to `abi.NativeLoaderOf`, which validates the package directory and platform-neutral library
name, applies the host's `.dylib` / `.dll` / `.so` decoration, opens the image, resolves the
required init and optional shutdown symbols, and issues a generational `FoundryMod` identity.
Successful mods shut down exactly once in reverse load order. An image whose init ran remains
mapped even when init refused — it may already have registered a callback — but the refused mod
receives no shutdown call, as the public header promises.

**The complete pipeline is now an integration test rather than an inference.** `build.zig`
builds small C99 dynamic libraries against only `foundry.h` on every target; the test writes
real packages, discovers and resolves them, lets `app` merge their content, opens their native
images, observes a C mod register a component and a system, runs that system, and proves reverse
shutdown order with two libraries. Separate images exercise a missing init symbol, an optional
shutdown that is absent, a known refusal and an unknown result code; missing ABI metadata, an
unsupported ABI range, a missing or corrupt image, unsafe location input and the native identity
limit are diagnosed and skipped without losing content.

**Three boundary defects in the starting seed were fixed.** A native init result crosses as raw
`i32` and is looked up only after the call; typing it as Zig's `Result` enum made an invented C
value illegal before validation. Mod handles are now resolved on every self-scoped owning call,
with generations preserved across unbind/rebind, so fabricated bits and stale identities cannot
claim another mod's components, systems or counters. The issued identity also carries its
validated package spelling, so `log_write` finally attributes a loaded mod's lines by name while
remaining available before or during refusal.

A mod that registers foreign callbacks and then refuses is also made inert before the loader
continues: callback slots lose their function pointers, counters are unregistered and its `self`
is invalidated. The image and append-only world metadata remain, but no later frame or teardown
calls into it. Mod generations are process-wide across host instances, so replacing the ambient
host cannot make an old library's `self` name a new mod by coincidence.

**Handoff at M7 completion:** M8's decisions/design were next. That planning work is now
complete; see the current handoff at the top. No implementation step has begun.

---

**M7 opened at its decisions, and one of them was a correction.**

**[ADR-0026](docs/adr/0026-abi-module-and-host.md) is a correction, and the build graph is what
found it.** ADR-0007 recorded `L5 abi -> app` on the project's second day and ADR-0025 copied
the line forward. It cannot work, for two independent reasons:

* **`app` cannot see three of the modules the ABI must publish.** Its dependencies are `core`,
  `data`, `platform`, `ui`, `rhi`, `asset`, `render2d` — not `scene`, not `audio`, not
  `physics2d`, each absence deliberate and each with a comment in `build.zig` saying why.
  Meanwhile `entity-storage.md` §11, `audio.md` §10, `tilemaps-and-collision.md` §12,
  `render2d.md` §12, `ui.md` §13 and `debug-overlay.md` §14 have all committed to what they
  publish at M7, and three of those six live behind modules `app` does not import. `abi -> app`
  would publish the frame loop, the log, the profiler and the memory counters — and nothing a
  gameplay mod is for, while the exit criterion asks for a new component type and new behaviour.
* **`app` does not own the subsystems either.** No world, no renderer, no mixer, no collision
  world; the game owns them, and the two samples own different sets. So even for `render2d`,
  which `app` *can* see, there would be nothing to hand a mod.

The answer is the one M6 already found: `abi` becomes a **peer of `debug` at L5**, and the
**host supplies its subsystems** — `debug.Sources` one milestone later, for the same reason. A
capability whose subsystem is absent answers `Unavailable` rather than being a null pointer, and
the table's shape never changes within a version. `rhi` stays out permanently (§4.2: a module
that can see it is one line from publishing it); `platform` is in for exactly one type,
`Library`. `abi` holds no engine state of its own — validate, call, return a code — which is the
rule that keeps the widest module in the project from becoming the fattest.

**[ADR-0027](docs/adr/0027-mods-are-content-packages.md): a mod is a content package**, and its
manifest is a `foundry:mod` record inside it, of an engine-declared schema. Every tier is
a package with something optional attached — Tier 1 is a package and nothing else, and it has
worked since M3 — so identity, version, dependencies, engine range and ADR-0016's license field
are a record like any other. No second format, no sidecar that can disagree with the package, no
identity derived from a folder name (I2's anti-pattern one level up). `fpack` reads the name and
version from the manifest and loses `--name` and `--version`. Discovery, resolution and load
order become a **new L2 module `mod`**, below `app` rather than above it, because a Tier 1 mod
list must be computable by a game that loads no code at all and because its output is exactly
the ordered list `app.Config.content` already consumes — so `content-schemas.md` §6 stands
unchanged and `data` still consumes an order it does not compute. Load order is a topological
sort with a documented tie-break, **by content id ascending**, which is the only one available
that does not depend on directory enumeration or hash-map iteration (I9).

**One thing deliberately not decided, because two documents deferred to this milestone by
name.** `tilemaps-and-collision.md` §11 and `sprite-animation.md` §8 both named "the ABI freeze"
as the trigger for choosing standard component types. What M7 freezes is the **registration
mechanism**, not a vocabulary: a component type is a schema, a schema is content, and a standard
vocabulary — if one is ever wanted — belongs in `content/core` where a mod can override it, not
in engine source, which I5 forbids. Two samples exist and chose different components; no second
consumer has asked for a shared one, and none was manufactured to close the question.

**Both ADRs were accepted the same day, `CLAUDE.md` §4.1, §4.3, §4.5 and §5 updated with them,
and [`docs/design/public-abi.md`](docs/design/public-abi.md) is written.** ADR-0007 and ADR-0025
each carry the wrong `abi -> app` line and code depends on both, so each gained a dated pointer
to ADR-0026 rather than an edit (`CLAUDE.md` §8). **At that point nothing was implemented**;
§19 of the design document is the seven-step order.

**Four things the document settles that the ADRs did not.**

* **The only signature frozen forever is `foundry_mod_init(get_api, self)`** — a *query
  function*, `const void *(*)(uint32_t version)`, rather than the table itself. If the entry
  point took a `FoundryApi_v1 *`, a host could never hand a v2-aware mod a v2 table without a
  second entry point, and ADR-0004's "added alongside, never replacing" would be unimplementable.
  One indirection buys additive versioning forever and lets a mod ship one binary for two engine
  generations.
* **Every pointer the API hands out is borrowed until the mod returns control to the engine**,
  and no call in `_v1` transfers ownership in either direction. That is the strongest form
  ADR-0004's "explicit ownership rules on every call" can take: there is nothing to explain per
  call because there is nothing to own. It is affordable only because the frame arena, the
  overlay's borrows and `MemoryReport` being a snapshot already made it how the engine works.
* **A component is read through its schema — except for a type the calling mod registered
  itself**, where raw bytes are handed over, because the mod supplied the size and alignment and
  therefore owns the layout. Any other type returns `REFUSED`. This is `debug-overlay.md` §7's
  finding — that casting component bytes "would look right for the whole of M6 and start lying at
  M7" — paid forward, with the one case where casting is actually correct carved out and checked.
* **Load order is a *stable* topological sort.** Order is how overrides resolve, so the player's
  order is real intent and must survive everywhere the dependency graph does not constrain it;
  content id ascending is the final tie-break, and it is the only one available that does not
  depend on directory enumeration or hash-map iteration (I9).

**The one engine change the boundary forces, and it is worth reading the reason.**
`entity-storage.md` §5 says the world carries a mutation counter and the query iterator
**asserts** it is unchanged — "an assertion rather than a validation because it is a programmer
error in engine or game code, not untrusted input." That was correct when written and the ABI
falsifies its premise: at M7 the caller is a mod, and untrusted input reaching an assertion is a
crash a mod triggers from outside this repository. The iterator gains a validating form for `abi`
to use; the internal one keeps asserting, because for engine and game code the premise still
holds. **This is the instance ADR-0025 predicted and named as its own falsification test** — and
what made it cheap is that the document had written down exactly which assumption it rested on,
so checking whether the assumption still held took one paragraph rather than an audit. The
mechanical half — auditing every `core.assert` reachable from a published entry point — is the
largest single piece of engine work in the milestone.

**One question `content-schemas.md` §10.3 deferred to this milestone by name is answered.**
May a mod add a field to another package's schema? **Yes, additively and only additively** —
new fields, all optional or defaulted, nothing removed, retyped or reordered. The mechanism has
been safe since the store was built (each package carries the schemas its records use at the
version they were compiled against), the registry already implements exactly this rule, and
refusing it does not prevent it: it forces a mod to fork the schema, which produces two
incompatible `foundry:item`s and breaks every other mod at once. The cost, stated so it is not
discovered later, is that a schema's shape becomes a function of the enabled set.

---

**The milestone behind it — M6 — is complete.** `docs/design/debug-overlay.md` §17 is implemented end to
end, [ADR-0025](docs/adr/0025-debug-overlay-module.md) is accepted, and the milestone's exit
criterion was met by diagnosing the overlay's own cost with the overlay. `engine/src/debug/` is a
new L5 module — above `app`, depended on by nothing, opted into by importing it — holding
`Overlay`, `Panel`, `View`, `Frame`, `Sources`, the panel registry and five panels (profiler,
memory, log, entities, content). `samples/sandbox` deleted its hand-built panels and registers
one of its own through `addPanel`; `samples/room` adopted the whole thing behind F1 for the cost
of **one import and one key**. **981 tests**, up from 951 at the start of the day.

**The exit criterion, and what it found.** `ui.md` recorded the overlay's batch count three times
— six for the hand-drawn HUD, ten once the overlay existed, fifteen at the end of its step 5 —
each time with the same suspected cause and no measurement. With five panels open it is **32**.
`engine/tests/overlay_batches.zig` attributes every break by walking the draw list the way the
walker does and counting runs of identical `(texture, clip)`, and **asserts that the count equals
`frameStats().batches` exactly** — which is what makes the split below arithmetic rather than a
story:

| panels open | batches | texture only | clip only | both |
| --- | --- | --- | --- | --- |
| none (the bar) | 11 | 9 | 1 | 0 |
| one | 16 | 12 | 1 | 2 |
| five | 32 | 20 | 2 | 9 |

**The suspicion was right and incomplete.** Twenty-nine of the thirty-one breaks involve a
texture change — panel rectangles come from the renderer's blank patch and glyphs from the font
atlas, and the batcher preserves submission order rather than sorting by texture, deliberately.
The two the document never named are clip changes: a batch cannot span one, so a panel pays for
its own clipped region whatever it contains. **One texture behind both would leave 12**, and that
counterfactual is computed by the same walk and asserted, so it moves with the panels rather than
being a constant somebody typed. The fix — packing the blank patch into the font's atlas — is a
`render2d` change and is **not** made here: the milestone's obligation was to find out which
cause it was, and its value is now measured rather than hoped for. The other half of the answer
is that describing five panels costs **0.21ms of a 7.7ms debug frame**, so what the overlay costs
is draw calls and not CPU time — which is what decides whether the fix is worth making at all.

**Three things the implementation settled that the design had not.**

* **`debug` depends on eight modules, not eleven.** ADR-0025 listed `platform` and `rhi` and
  neither was needed — the overlay reads the *engine's answers*, not the devices underneath
  them — so both were dropped by the ADR's own rule, the one `build.zig` states: a dependency a
  module does not use is a claim the build cannot check. `physics2d` was already out for the
  same reason. The ADR carries a dated revision note, written in the window `CLAUDE.md` §8
  allows one.
* **Panels are handed a `Frame` — a snapshot of the engine's public answers — rather than the
  engine.** That is what a panel will get at M7, so a panel ports by changing where the
  snapshot comes from. It also makes every panel non-generic and every panel test engine-free:
  `debug`'s 23 unit tests open no window, touch no device and build no engine.
* **`Sources` carries what the engine does *not* own.** §10.2 listed a store and an asset
  registry beside the `*Engine`, which would have given the content panel two answers to "which
  store". The engine has both; it has no world, no renderer and no mixer. Those three are the
  struct.

**What comes next is M7**, and nothing in M6 is left over. The postponed decisions in
`CLAUDE.md` §9 that came due are recorded there; the job system's re-dating is still owed and is
deliberately not folded into a milestone that had a different subject.

**Known, pre-existing, and not this milestone's to fix:** `zig build check -Drhi=metal` fails to compile
`app`'s *test* binary — `NothingRecorder.prepare` names `rhi.CommandBuffer`, which is Metal's
under that flag, while `TestEngine` is built on the null device. It fails identically at
`90deed6`, before the overlay existed. The Metal *executables* build and run, and the sandbox and
the room were both exercised windowed with the overlay open.

**Four decisions in `debug-overlay.md` are worth knowing without reading it.**

* **The clock stays above the subsystems.** The tempting profiler hands a recorder carrying a
  clock down to every subsystem so each can time itself — and that quietly undoes the ADR-0007
  property I9 leans on, that `scene` and `physics2d` cannot read a clock because `platform` is
  not below them. Timing is collected at call sites by callers that already have a clock; a
  subsystem is never handed one. Per-system ECS detail stays an **open question** with two
  honest answers rather than being bought by perforating the layering.
* **A component is read the way a save reads it.** A component's in-memory layout is a Zig
  struct's; only its *schema* is public, and that describes the serialized shape. Casting the
  bytes would look right for the whole of M6 and start lying at M7, so the inspector serializes
  through the type's own function into a block and reads the values back. It therefore works for
  a mod-defined type the engine has never heard of, and cannot disagree with what a reload
  restores. A type with no serializer is not inspectable and says so — `Registration.savable()`
  already names that condition.
* **The override chain is reconstructed, not stored.** `data.Store` overwrites four fields on an
  override and keeps no trace of what it replaced, and its own comment defends that. Every
  package's bytes are retained anyway, so "who else defines this id" is a linear walk of the
  packages' record tables, on demand, for one id, when a person clicks it. No index, no
  bookkeeping, no cost until asked.
* **`ui.md`'s open culling question is answered, by a convention rather than by the kernel.** The
  caller emits only the visible rows — `stateOf(id).scroll` is readable before `beginScroll`, and
  two `spacer`s stand in for the rows above and below. The kernel could not have done it: a
  "row" is a fiction only the caller maintains, and kernel-side culling would skip the drawing
  after the formatting had already been paid, which for a log console *is* the cost.

**Five modules gain nothing at all** from the introspection bullet — `platform`, `ui`,
`render2d`, `audio` and `physics2d`. That is the strongest thing the document says: the
subsystems were mostly built inspectable, and what is missing is what nobody had a reader for.

**M6 opened where the last four did: at a decision.**
`CLAUDE.md` §9 had held "Debug/game UI: own IMGUI vs. cimgui" since the project started and
ADR-0011 had deferred it here by name. **ADR-0024 answers it: Foundry writes its own
immediate-mode UI**, and `docs/design/ui.md` is written against it. **All six steps of its §16
are implemented**: `engine/src/ui/` is nine files of kernel that never sees a renderer,
`engine/src/app/ui_draw.zig` is the forty-line walk that turns what it described into draw
calls, `samples/sandbox` draws every widget in the set, and `samples/room` opens a card over a
live hall and holds back the input the card took. 900 tests under `-Drhi=null`, 908 under
`-Drhi=metal`.

**Step 6 found the contract `ui.md` §4 had stated and the kernel had not kept.**
`wantsKeyboard` returned "something has focus", and focus is set by a press on *any* widget —
so dragging the room's volume slider took the keyboard away from the hall and did not give it
back until the player clicked the world again, WASD dead with nothing on screen to say why.
What §4 always said is "has focus **and consumes typing**". A widget now declares that it is
eating characters (`Context.blockKeyboard`), `textField` is the only one that does, and the
flag is per-frame like every other, so a field the caller stopped describing consumes nothing
whatever `focus` still says. **This was found by building the game, not by testing the
kernel**: every test that could have caught it would have had to know that a slider is not a
text field, and only the design document knew that.

**The second finding is an ordering rule with a bug behind it.** The card's close button cannot
close the card where it stands — `clearInteraction` mid-frame clears the capture that very click
was consumed by, and the click then reaches the hall as a place to walk to, which is exactly the
"player who walked into a wall because they closed a panel" the kernel's own comment warns
about. The button records and the game acts after `end`. The same reordering had to happen in
`samples/sandbox`, whose overlay was described *after* the fixed step: its filter box could only
ever have gated the next frame's movement, and the comment there claimed a check that did not
exist. Both samples now describe the UI before they simulate, and the sandbox holds back `r`,
`c` and the arrows while its filter box has the keyboard — but not escape, and not its save and
load keys, because what a game holds back is the bindings a keyboard **types**.

**The room proves capture the way it proves the hall can be finished: with a scripted run.** It
gained one thing in the world that wants the pointer — a click sends the walker there — because
a check guarding nothing proves nothing. The autopilot opens the card, clicks the name field,
types the walker's name a codepoint at a time, presses the card's empty half (the
`pointer_blocked` case step 2 left as an argument), and clicks its way out. The device and the
script produce the *same* `Pointer` value, read by both the kernel and the game, so a scripted
click cannot take a path a real one does not. A full headless run: **29 card visits, 87 clicks
taken, 0 capture failures**, 6 of 6 lamps lit, the walker out of the hall in 1,542 ticks.

**Step 5's one structural addition is a per-widget state store, and the rule for what goes in
it is the interesting part.** A checkbox's flag, a slider's value and a plot's samples all stay
with the caller — a kernel holding a second copy of gravity is a kernel that can be wrong about
gravity. What the store holds is the state with **no owner anywhere else**: how far a list is
scrolled, whether a tree node is open, where a caret is. Those are properties of *looking at* a
widget rather than of the thing displayed, and making the caller own them would mean an
inspector keeping an array of bools parallel to the world. Entries age in frames the caller
supplies rather than seconds, because the kernel reads no clock (I9), and are swept at a bounded
rate so the one function that gives memory back never asks for any.

**The text field found a bug three layers down, in `platform`.** `event.TextInput.fromSlice`
ran its truncation back-off on every slice instead of only on one it had cut, so any committed
text ending in a non-ASCII character lost that character — and a two-byte string became an
empty event. Typing an accented character would have inserted nothing. Dead keys and
input-method composition are the reason that type exists; its own tests were all ASCII.

**Step 4 is first pixels, and the walker's parameter list is the interesting part.** `ui.md` §8
sketched `draw(list, renderer, font, blank, view)`; what landed is
`draw(list, renderer, font, view, options)`. `blank` went because step 3 put the white patch on
the renderer, which was the point of putting it there. The font parameter is not a
`render2d.BitmapFont` but an `app.UiFont` — the font paired with its spacing — and that pairing
is a **stronger** answer to the drift hazard than the test §8 asked for: a `BitmapFont` carries
no spacing, so the kernel and the walker would each have had to be handed the same two numbers
separately, which is a bug waiting for someone to update one call site. One value produces both,
so they cannot disagree; `engine/tests/ui_text.zig` then covers what is left, comparing the two
measurement implementations **exactly** across 6,528 combinations of cell shape, scale, spacing
and string. `app` gained `ui` and `render2d` in the build graph to make this possible, which
ADR-0007 always allowed and which changes nothing about the game still owning its renderer.

**Drawing it found a bug in step 2's code, which is exactly what step 4 was for.** `checkbox`
clamped its tick mark to half the box height so a generous padding could not turn the rectangle
inside out — and at exactly half, the inset leaves zero width, so the mark was kept from being
wrong by being invisible. The sandbox's first style hit it on frame one. Step 2's own tests used
a padding a third of the box and passed happily. The clamp is a quarter now, with a test at the
old boundary.

**Step 3's evidence is a deletion.** `samples/sandbox` and `samples/room` had each written an
eight-pixel white `asset.Image`, a `createTexture` and a `sub(2, 2, 4, 4)` inset — independently,
identically, down to the same two numbers. `Renderer.blankRegion()` replaced both, and
`destroyTexture` refuses its handle because a game destroying it would break every other
consumer's panels rather than only the one that asked. Clipping went in beside it: `setClip`
takes screen **points**, not the pixels `ui.md` §9 had written, because every other public
rectangle in `render2d` is in points and the pixel scale is a frame property the renderer
already holds.

**Step 2 changed the design rather than transcribing it, in one place.** `ui.md` §4 defines
capture as "a widget is hot or active", and that is right for a control and wrong for the thing
around it: **a panel is not a widget**, so a click on its empty half would have found nothing
hot, reported that the UI did not want the pointer, and walked the player through the wall
behind the panel. A container now takes the pointer without entering the hot/active model at
all. Making the panel a widget instead is the obvious alternative and it is wrong — a container
competing for `hot` would take the press meant for a control the pointer had just moved onto,
because `hot` is a frame old and the container is described first. `samples/room` at step 6 is
where that stops being an argument.

**The bug step 1's tests caught is the shape of bug this design is arranged to make findable.**
The safety net that ends a drag when the pointer is released outside the window was written in
`begin`, where it cleared `active` *before* any widget ran — so the release every button was
waiting for had already been consumed, and no button in the system could ever report a click.
Six tests failed at once and said so in one run, on a machine with nothing rendering. A UI that
could only be checked by clicking it would have shipped that.

The decision was taken on I4 and I5 rather than on taste. Dear ImGui is explicitly not a game
UI toolkit, so cimgui would not remove the obligation to write one — it would add a second
system that never shares a line with the first. And at M7 it forces a choice between mods
getting no UI while the first-party overlay has one, which is the private back door I4 forbids
and ADR-0011 exists to prevent, and re-exporting a third party's API through an ABI Foundry has
promised to version and not break. The argument usually decisive for cimgui — that it saves the
work — is weak here: Dear ImGui ships no renderer, Foundry's graphics API is its own, and the
`ImDrawData` bridge and the input bridge would be ours to write either way. **What it buys is
the widget set, not the plumbing.**

**The part neither prior document had settled is the substance: one kernel, two widget sets.**
A debug panel and a game's HUD differ in presentation and authoring, not in mechanism, so the
identity / hot-active / layout / clip core is written once, M6 layers a debug widget set on it,
and the content-driven skinnable game layer is designed for and postponed — paid for now only
by the rule that **no colour, font, metric or string in the kernel is a literal.**

**The module edge was the open question, and it is resolved: `ui` is L1 on `core` and
`platform`, and emits a renderer-agnostic draw list.** It never sees `render2d`. The deciding
argument was found by reading `render2d.BitmapFont`, which has six fields of which exactly one
— `glyphs: Region` — is a renderer thing; the rest is arithmetic. The split the draw-list option
needed was already drawn inside the struct, so "measurement must be injected" is a small metrics
value rather than a callback into the renderer. The cost that made the option look expensive was
not there. What it does cost is two draw vocabularies and a walker in `app`, and the walker's
one real hazard — the kernel measuring text differently from the renderer drawing it — is
answered by a single sanctioned conversion function and a test that measures a corpus both ways.

*(Previously: M5 is complete.)* `samples/room` was played and judged, and the mixer was
listened to — the two things no amount of building could establish, both answered by a person,
which is the only way either of them can be. The three sequences — collision, sprite animation,
audio — were finished earlier the same day; the playable sample was the last bullet, and it is
the one that turned out to be about the *shape of the repository* rather than about the engine.

**The sandbox could not be the playable sample, and saying why is the finding.** By M5 it was
2,424 lines carrying M0 through M5's evidence at once: four thousand orbiting sprites, a
frame-statistics readout, entity picking, world save and load, a resize key. Every one of
those is load-bearing for an earlier milestone and every one of them is exactly what "without
knowing it is a tech demo" rules out, so the roadmap was asking one artifact to satisfy two
requirements that contradict each other. **The answer is that `samples/` was always plural**:
a sample that demonstrates and a sample that plays are two different smallest things.

`samples/room` is the second. A dim stone hall, thirty-two cells by twenty-four, six unlit
lamps, a door that will not open until they are all burning, and a way out beyond it. It has
no statistics, nothing to click and no debug keys. **The engine gained nothing for it** — not
one line under `engine/`, and `tools/fpack` did not change either — which is the strongest
form the exit criterion's evidence can take: what M5 is really claiming is that Foundry can
carry a game, and a second consumer that needed no engine change is the proof of it.

*(Previously: M5's audio sequence completed, and with it all three of M5's sequences.)*
The sandbox walks a room it ships, animates as it goes, and now makes a noise doing it: a
footstep every third of a second, a thud against a wall, and an ambience panned by where the
player stands — all three from `.wav` files in its own content package, none of which has a
record, because a `.wav` becomes a `foundry:sound` from its path exactly as a `.png` becomes a
`foundry:texture`.

**This is the first second thread in the project**, and every decision in `audio` is downstream
of that one fact: the device calls Foundry on a thread it did not create, under a deadline
measured in milliseconds, where a mistake is an audible click rather than a dropped frame. So
the mixer's state is split by *which thread owns it* — no field is written by both — two
single-producer/single-consumer rings carry commands out and retirements back, and there is no
lock anywhere in the module. The one memory-ordering argument in Foundry is written down in
`ring.zig` where a future session will find it before simplifying it away.

**`scene` still cannot see `audio`**, which is what keeps audio's nondeterminism out of the
simulation structurally rather than by a rule someone has to remember (I9): the sample *causes*
sounds from the fixed step and *observes* none, and nothing could observe one even if it wanted
to. Both lifetime hazards `audio.md` §7 names are tested by doing them — the game dropping its
last asset reference mid-voice, and a hot reload replacing a sound while the device thread is
reading it. §10's Tier 1 claim was paid the same way the other two sequences paid theirs: a mod
replaced a sound the sandbox never wrote a record for, from a file under its own directory
layout, with nothing rebuilt but the mod.

796 tests under `-Drhi=null`, 804 under `-Drhi=metal` (900 and 908 as of M6 step 5). **M5's remaining work is its exit
criterion, not its bullet list**: five minutes of play.

This document changes every session. Durable principles live in `CLAUDE.md`; individual
decisions live in `docs/adr/`; milestone definitions live in `docs/ROADMAP.md`.

---

## Repository

**Canonical home: `github.com/sjoygsh/Foundry`** — public, Apache-2.0, established
2026-09-02. This repository is the engine, its tools, its samples and its documentation.
Games live in their own repositories and consume Foundry as a dependency (ADR-0017).

No CI, release automation or contribution infrastructure yet; those arrive when the project
is mature enough to need them rather than as decoration.

## Current phase

**Phase 3 — Modding and shipping**, entered 2026-09-07. Phase 1 (M0, M1) closed with the first
pixels; Phase 2 closed with M6, and every milestone in it is complete: sprites, content,
entities, a playable sample, and an overlay that diagnosed its own cost. **M7 — Moddable:
"others can extend it" — completed 2026-09-09**, all seven design steps and the outside-tree
exit proof. **M8 — Scriptable: "modders can extend it" — completed 2026-09-12**, all eight
steps of `scripting.md` §16 and its own outside-tree exit proof. **M9 — Shippable: "it
distributes" — completed 2026-09-13**, all eight steps of `distribution.md` §14 and the
external-consumer recipient proof obtainable without private Apple credentials. **Phase 3 is
closed.** What a public macOS release still owes is operator certification — Developer ID
signing, notarization and a clean recipient Mac (ADR-0032) — not engine work. **Phase 4,
"Hardening and reach" (M10-M17), is under way**: it gathers the deferred work rather than
adding to it, only M10 was new, **M10 and M11 are complete (2026-09-13)** and **M12 is
complete (2026-09-14)**. **M13 is complete (2026-09-19)**, proving
Windows x64 through Vulkan. **M14 is complete (2026-09-19)**: a player chooses their mods in a
packaged sample, on macOS and on Windows. **M15 is complete (2026-09-21)**: Foundry authors
its own content through its own public API, on macOS and on Windows. **M16 is complete
(2026-09-23)**: Foundry plays over the public internet, between macOS and Windows on separate
networks, through one authenticated authority. M17 is unstarted and credential-gated.

## Current milestone

**M16 — Connected: "it plays with others." Complete, 2026-09-23, tagged `m16`.** Read `docs/design/networking.md` — §12's nine steps and their Resolutions — and
ADR-0044/0045, accepted 2026-09-21. The owner requires public-internet multiplayer: one
operator-hosted authority, TLS 1.3 with mutual certificates, up to four reference peers and no
prediction. Step 1 qualified Mbed TLS 3.6.7 LTS and froze FNET wire v1 in L2 `net`; Step 2 added
`platform.Transport`, authenticated streams proved over real loopback on macOS and Windows;
Step 3 added `net.Service`, which admits peers by grant, allowlist and compatibility within
bounded work, deadlines and budgets; Step 4 added the acknowledged baseline, activation,
tick-admitted command batches and replaceable complete state; Step 5 published them as
`FoundryApi_v5`; Step 6 connected the sandbox through that API alone; Step 7 proved it against
hostile peers, by replay and within the controlled envelope; Step 8 played it over the public
internet between macOS and Windows on separate networks, and wrote `docs/modding/networking.md`
from an external C99 consumer; Step 9 closed it. A real public listener, real credentials and
any infrastructure still need the operator's explicit authorization, in any milestone.

**M15 — Editor: "content is authored in Foundry." Complete, 2026-09-21, tagged `m15`.** Read
`docs/design/editor.md` — §14's nine steps and the nine Resolutions — and ADR-0042/0043,
accepted 2026-09-20. The editor's UI and UX follow Unreal Engine 5's (§10). The tree stands at
**1,651 declared / 1,586 headless tests**, with the one skip it has had since Step 1. All nine
steps are implemented:
- opt-in parser source spans, with `data/emit.zig` and `data/splice.zig` to put a value back
  without disturbing the bytes around it;
- `engine/src/author/` at L4 — the one compiler `fpack` and the editor share, the dependency
  packages a host grants, and bounded workspaces;
- revisioned typed record commands, exact dependency overrides, incomplete drafts, Undo/Redo;
- confined conflict-safe per-file saves, stable snapshots, retained private build candidates;
- the additive 47-call `FoundryApi_v4`, with `fpack` moved onto it;
- `tools/editor`: an explicit-root host, ordinary `foundry:editor` content, and a separately
  built header-only client;
- the complete editing workflow over those same calls, **adding none**;
- the proof from outside — a mod authored by clicking in a directory outside the repository,
  exported, loaded by a relocated room, with a running C99 authoring client beside it, on
  macOS/Metal and Windows/Vulkan with byte-identical results;
- the close: the final gate, the documentation consistency pass, and the tag.

M16 followed on the owner's word, and ADR-0044 settled lockstep versus authoritative server
before any code, as M15's close required: authoritative, so I9 stays deterministic-friendly
rather than bit-exact.

**M14 — Managed: "players choose their mods." Complete, 2026-09-19.** Read
`docs/design/mod-management.md` and ADR-0040/0041. All nine steps are implemented:
- the mod set, with record-level conflicts, and profiles on disk;
- migrations with merged writes, with both samples on profiles;
- the UI kernel's image commands and disabled scope, themes as content, and the skinned game
  widget set;
- `FoundryApi_v3`, and the room's mod screen built from it alone;
- the exit proof, in ReleaseSafe builds driven by real input, on macOS and on Windows through
  Vulkan.

M14 closed at **1,531 declared / 1,460 headless tests**, with 1,502 in the Vulkan-selected
graph on Windows, and is tagged `m14`.

**M13 — Portable: "the RHI was real." Complete, 2026-09-19.** Read `docs/design/vulkan.md`
and ADR-0033/0037/0038/0039. All ten steps are implemented:
- the qualified Windows target and pinned tools;
- native window payloads and the system-library open;
- a validated device with resources, checked SPIR-V, persistent bindings and pipelines;
- offscreen drawing, and presentation with resize and failed-frame closure;
- both samples, with their icons;
- Windows' proof: a RenderDoc capture, pacing and real input;
- the closing gate.

The RHI's rules survived with none relaxed. Linux left the milestone for M18 (ADR-0039). M13
closed at **1,405 declared / 1,395 headless tests**, ten Metal-only, with 1,437 in the
Vulkan-selected graph, and is tagged `m13`.

**M12 — Parallel: "it uses more than one core." Complete, 2026-09-14.** Read
`docs/design/jobs-and-threading.md` and ADR-0036. All six steps are implemented: `core.Jobs`, the
`platform` worker pool, per-stage span medians, chunked queries, the bucketed batch sort with
split vertex writes, and the measured exit. Any worker count computes the same bytes, systems
keep their order, and the ABI exposes nothing. With 50,000 sprites, nine workers made vertex
writing about 3× and simulation steps about 2.5× faster; the default stays one fewer than the
logical CPUs. M12 closed at **1,370 declared / 1,360 headless tests**, ten Metal-only, and is
tagged `m12`.

**M11 — Solid: "its known faults are fixed." Complete, 2026-09-13.** Read
`docs/design/hardening.md` and ADR-0035. All nine steps are implemented: the Metal-selected
test graph, completion-backed retirement, safe ordinary texture replacement, declared-usage
validation, distinct and cleaned-up frame outcomes, atlas-backed UI fills, observed-time log
stamps, exact file-kind errors, and the final disposition/evidence gate. The existing debt
section below contains no known correctness defect; its remaining entries are explicit
limitations or measured revisit triggers. M11 closed at **1,344 declared / 1,334 headless
tests**, ten Metal-only, and is tagged `m11`.

**M10 — Identity: "it knows its own name." Complete, 2026-09-13.** The marks, the icon the
release path stages and the plist names, and ADR-0034's rule that reference is permitted and
identity is not. No design document was written and none was owed: what M10 decided is a
boundary, not a subsystem. Its record is the header of this file. **One manual step remains
and is not code**: GitHub has no API for a repository's social preview, so `brand/
social-preview.png` has to be uploaded by hand at Settings → General → Social preview. The
description and topics are already updated.

**M9 — Shippable: "it distributes." Complete, 2026-09-12 to 2026-09-13.** All eight steps of
`docs/design/distribution.md` §14 are implemented, and each has a dated Resolution recording
what implementation settled. Read those before touching the release path. The scoped exit
criterion — the release path implemented and proved through an external consumer as far as
private Apple credentials allow — was met by the outside-tree consumer recorded at the top of
this file and by `docs/shipping/macos.md`. **ADR-0032 defers actual Developer ID signing,
Apple notarization and a quarantine-preserving launch on a genuinely clean recipient Mac to
the first public macOS release; they remain mandatory there, and the current ad-hoc artifact
is not equivalent to a notarized one.** The design's §13 open questions stay open.

**M8 — Scriptable: "modders can extend it." Complete, 2026-09-10 to 2026-09-12.** All eight
steps of `docs/design/scripting.md` §16 are implemented, and the exit criterion — meaningful
gameplay written in script, hot-reloaded, unable to crash the host — was met by the outside-tree
script package recorded at the top of this file and by `docs/modding/script-mods.md`, which was
written from it and then rebuilt from its own listings. The design's §15 open questions stay
open; none of them blocks what M8 specified.

**M7 — Moddable: "others can extend it." Complete, 2026-09-07 to 2026-09-09.** All six
roadmap bullets and all seven steps of `public-abi.md` §19 are implemented. The exit criterion
was met by the outside-tree `lanterns` package recorded at the top of this file: content,
component type and behaviour all crossed the public boundary without an engine source change.
The design's remaining open questions stay open; they are not blockers to the lifecycle M7
specified.

**The milestone behind it — M6 — is complete**; its record is the header of this file. What
follows in this section is what **M5** opened with, kept because the decisions and the design are
what a future session needs and they have not changed.

**M5 — Playable: "it's a game." Complete, opened 2026-09-05, closed 2026-09-06.** Every bullet
— collision, sprite animation, audio and the playable sample — and the exit criterion with
them: `samples/room` was played and judged to read as a place rather than as a demonstration.

**The five-minute number was not met literally and is not being rounded up.** The autopilot
finishes the hall in 1,542 ticks, about twenty-six seconds of simulated time, and a person
exploring takes longer but not five minutes. The sample was deliberately not grown until it
did: one that keeps adding rooms to reach a number has started wanting features rather than
being the smallest thing that is a game, which is the point at which ADR-0017 says it belongs
in its own repository. **The load-bearing half of the criterion was "without knowing it is a
tech demo", and that half was met.**

**Two `CLAUDE.md` §9 decisions came due and were made, neither silently (rule 10).**

* **ADR-0022 — Foundry's own 2D collision, scoped to collision rather than dynamics.**
  Licensing did not decide this: Box2D v3 and Chipmunk2D are both MIT and both permitted. Two
  things did. A tile game needs a moving box tested against static geometry with a response
  that slides — not mass, inertia, restitution, friction solving or joints, which is most of
  what a rigid-body engine is made of. And **I9 raises the price of a ported solver
  specifically**: contact-resolution order changes the answer, it is an implementation detail
  a library is free to change between versions, and verifying it means reading someone else's
  solver as carefully as writing our own. `physics2d` is **L1 on `core` alone** — no entities,
  no content, no I/O.
* **ADR-0023 — Foundry's own mixer, and its own WAV decoding.** `platform` was already
  chartered with the audio device (§4.3), so the device was never the question. The mixer is
  ours because SDL3_mixer would leak SDL past `platform` (a §10 non-negotiable) and make its
  channel/music model the shape of Foundry's audio API, and because miniaudio is device +
  decode + mix as one stack and would displace that charter entirely. WAV decoding sits beside
  PNG in `asset`, on ADR-0018's reasoning, with the supported subset stated and everything
  outside it refused by name. The **null device is stepped rather than threaded**, which is
  what makes the mixer testable — the same role the null RHI backend plays.

**One scope decision, also the user's:** the sample is **top-down tile movement**, matching the
PokeMMO-like yardstick. That is what decides gravity, jump tuning, slopes and one-way platforms
are out of M5's collision scope rather than merely unbuilt.

**`docs/design/tilemaps-and-collision.md` is written.** Its load-bearing decisions: three
separable things get called "tilemap" and it separates them (a grid of numbers, drawing it,
colliding against it), meeting only in the game that uses them; `physics2d` holds **no time and
no velocity** and integrates nothing, so a caller says *move this by that* and is told where it
stopped, which keeps movement feel in the game and leaves the module with no clock to read;
the tile grid is a **first-class shape source** rather than ten thousand static boxes, which is
what makes neighbour-aware face culling possible and turns the internal-edge snag into an exact
fix rather than a tolerance; the spatial hash may bucket however it likes but candidates are
**sorted by handle before use**, so the acceleration structure is replaceable without changing
a result; a body carries an opaque `u64` rather than an `Entity`, which is the entire coupling
to `scene` and is why collision works with no ECS at all; the grid's bulk is an **asset**,
because ten thousand integers in a `.fdt` file is a binary payload in disguise (§6); and M5
adds **no engine-owned component types**, because a `foundry:collider` invented now is a name
every mod is stuck with from M7, and that vocabulary should be chosen when the ABI freezes it.

**`docs/design/audio.md` is written**, and it is M5's longest document because audio is the
first subsystem in Foundry with a second thread. Its load-bearing decisions: mixer state is
**split by which thread owns it**, so no field is written by both, and **two SPSC rings** carry
commands out and retirements back — which is why no lock appears in the module. The device
speaks **`f32` interleaved and that is not negotiated** (a sample-format enum would put a
`switch` in the mixer's inner loop for a case that exists only because a driver is old); sample
rate and channel count *are* negotiated, because they change what the mixer computes. A
`VoiceHandle`'s generation is the answer to the oldest bug in game audio — stopping a footstep
that already ended and silencing the door that took its slot. **Two lifetime hazards get two
mechanisms**: the mixer holds the asset reference for a voice's life, and it keeps *its own*
retirement, the same answer `render2d` gave for GPU resources, so hot reload cannot free
samples out from under the callback. The document is explicit that the stepped null device
proves the arithmetic and the protocol but **not** the ring under real concurrency. Two things
it settled that ADR-0023 left implicit: **the mixer opens the device**, so `app` gains no
dependency on `audio` at all; and `scene` and `audio` are both L3 with no dependency between
them, so a system *cannot* reach the mixer — I9's emit-never-observe rule enforced by the build
graph rather than by documentation.

**`docs/design/sprite-animation.md` is written**, and short, because its answer is that the
crossing it was written to resolve is not one. Once animation state is an **integer tick
count**, `scene` holds a tick and a frame index and never learns what a texture is, `render2d`
turns an index into a region and never learns what an entity is, and I7 would not have let them
meet anyway. A float accumulator is refused on three grounds and the deciding one is that it
makes "which frame at tick 700?" only *nearly* answerable. The component stores a frame
**index, not a `Region`**, because a `Region` carries a `TextureHandle` and a component is
serialized — the rule ADR-0021 already set for textures. The engine's whole contribution is
`frameAt`, `frameAtVarying` and a `Region.cell` grid cut; the clip schema and the animation
component are the sample's, for the same reason M5 adds no `foundry:collider`.

**Nothing is owed before the code now.** Three documents, three implementation orders:
`tilemaps-and-collision.md` §15, `audio.md` §13, `sprite-animation.md` §10.

**All three sequences' implementation orders are in their own documents**, and two are
struck through: `tilemaps-and-collision.md` §15 (steps 1-7, done), `sprite-animation.md` §10
(steps 1-3, done) and `audio.md` §13 (six steps, not started). Each document's Resolution
sections carry what implementation settled that the design did not; those are the record, and
this file does not duplicate them.

**The milestone behind it — M4 — World: "it has entities." Complete, 2026-09-05.** Every item
on its ROADMAP list is done and both exit criteria are met. `docs/design/entity-storage.md`
settled six things ADR-0010 left open; the ones worth carrying forward are that a component
type is identified by a **handle** rather than an index, so unloading a mod one day cannot
leave dangling references; that a zero-size component is legal and means a marker; that a
component referencing an asset holds the **content ID**, never a handle, which is the same fact
as `scene` needing no `asset` dependency; that a world cannot borrow the engine's schema
registry, because hot reload replaces it; and that because the two registries are therefore
separate, a spawn has to **check that a package's schema agrees with the registered one** —
the deserializer matches by position, so an unchecked mismatch would read `y` into `x`.

## What has been implemented

**`core` (L0), `platform`, `data`, `physics2d` and `ui` (L1), `rhi` (L2) with three backends —
validation, Metal and Vulkan —
`asset` and `mod` (L2), `render2d`, `scene` and `audio` (L3), `app` (L4), `debug` and `abi`
(L5), `script` (L6), plus `tools/fpack`. It draws thousands
of sprites under a camera that pans, zooms and picks, and it loads content by content id.
`scene` holds entities, component types, queries and systems; entities can be described in
content, and a whole world can be written to a file and read back with its handles intact.
`physics2d` holds shapes, bodies and tile grids, and can move a body along a wall without
catching on the seams between its tiles. A map is content from a hand-written text grid
onward; the sandbox draws the one it ships, and a player walks it and is stopped by its
walls. There are **two samples**: `samples/sandbox` demonstrates the capabilities and
`samples/room` is a small game built out of them.**

**M8, newest — Tier 2 scripting.** A script package is an ordinary content package with one
Lua file in it, and it reaches the engine through the same table a native mod is handed.

* `engine/src/script/` (L6, `core` + pinned Lua + `foundry.h` declarations, and **no engine
  implementation module**) — `bridge.c` and `binding.c` behind `foundry_script.h`, the private
  C contract: a protected VM with a quota allocator, an instruction hook, the allowlisted
  environment, the 40-call `foundry` module of binding 1, the author's `load_module` /
  `init_state` / `update` contract, and the `snapshot_state` / `restore_state` /
  `migrate_state` entry points that carry one VM's state to the next as bytes.
  `manager.zig` holds one stable slot per package — the slot is what the world's system
  callback points at for the world's lifetime, and what is replaced under it is the VM, never
  the registration, the issued identity or the ownership ledger — and `pollReload` is §12's
  transaction, candidate VM and nonallocating commit included.
* `asset.ScriptSourceLoader` and the `foundry:script` schema make source an ordinary confined,
  bounded, revisioned package asset; `FoundryApi_v2` publishes `script_source_copy` beside the
  frozen 135 calls of v1; `foundry:mod` gained optional `script { entry binding }` at schema
  version 2. `fpack` derives a `.lua` record from its path and links no Lua.
* `samples/sandbox/scripting.zig` is the reference host wiring — source loader, `abi.Host`,
  one issued identity per package, the manager, and the `pollReload` call placed where §12 puts
  it. `scripting_absent.zig` answers the same calls when the build has no Lua, so a
  content-only build of the sample links none.
* `docs/modding/script-mods.md` is the author guide, written from a package built outside this
  repository and rebuilt from its own listings to check it.

**M7 — the complete mod system and public boundary.** Tier 1 packages are discovered
and ordered, and Tier 3 libraries receive the same validated surface the script host and
tools use.

* `engine/src/mod/` (L2, `core` + `data` + `platform`) — `schemas.zig` declares `foundry:mod`,
  `manifest.zig` reads one out of a compiled package, `discover.zig` reads every `.fpk` in a
  directory *after sorting the filenames*, and `resolve.zig` turns candidates and a player's
  enabled list into a load order: a stable topological sort tie-broken by content id ascending,
  where a package that cannot load is **skipped with a diagnostic** rather than refusing the
  game (ADR-0027).
* `engine/src/abi/` (L5, the union of v1's published subsystems, never `rhi`) — `foundry.h`, hand-written and
  installed to `<prefix>/include/foundry.h`; the matching types and agreement; the 135-call
  `FoundryApi_v1`; a host lent the engine, world, renderer, UI, mixer and collision world; and
  one calls module per capability, each validating, calling one subsystem and translating the
  result. `native_loader.zig` opens only a resolved package's own decorated library name, calls
  the frozen init entry point, neutralises refused callbacks and shuts successful mods down in
  reverse order while keeping invoked images mapped. `sweep.zig` retains the two table-wide
  properties: garbage never crashes, and an absent subsystem is `unavailable`. The C and Zig
  halves of the agreement fail the build when the header and engine stop matching
  (ADR-0004, ADR-0026).

**M5, newest — `samples/room` and its content package.** A second consumer of the engine,
built from the engine exactly as it already was:

* `samples/room/main.zig` — the sample. Its own `Settings`, `Map`, `Clip`/`Clips`, six
  component types (`room:transform`, `room:visual`, `room:solid`, `room:animation`,
  `room:lamp`, `room:doorway`), one system, and `Place.of` — the only function that knows the
  authoring grid is top-down, the runtime grid is Y-up and the world origin is the middle of
  the map.
* `samples/room/content/room.fdt` — four schemas the room defines (`settings`, `clip`, `lamp`,
  `door`, `way_out`), and every record the hall is made of. Nothing the sample draws, says,
  plays or places is in the source.
* `samples/room/content/grids/hall.grid` — 32x24, written the way it looks.
* `samples/room/content/textures/room.png` and five `.wav`s — generated by
  `scripts/gen-room-assets.py`, committed so the sample decodes them through the engine's own
  decoders, generated by a script so the binaries in the tree are reproducible.
* `build.zig` — a `room` module and executable, `room:content` in the load order, a `room`
  run step, and the sample added to the `check` step so it carries the portability obligation
  like the sandbox does.

**M5, new (steps 1 through 7 of `tilemaps-and-collision.md` §15 — the whole sequence):**

* `engine/src/physics2d/shape.zig` — `Shape` (box as **half-extents**, so every test is a
  Minkowski sum rather than four subtractions at the call site; circle), `Bounds`, `Contact`
  with the convention *the normal points from `b` toward `a`, and moving `a` by
  `normal * depth` separates them exactly*, and **`Rounded`, the one shape the module actually
  computes with**: an axis-aligned box grown by a disc. Every pair reduces to one and the
  reduction *composes* — the Minkowski sum of two rounded boxes is a rounded box whose
  half-extents and radius are the sums — so box-box is a rounded box of radius zero,
  circle-circle is one with no box left, and a raycast is the target's own form because a point
  adds nothing. That leaves **one static test** (`overlapRounded`) and **one swept test**
  (`sweepRounded`) answering every combination, and it removed the `flip` helper that existed
  to stop the box-circle and circle-box cases disagreeing.

  The swept test is the union of two overlapping boxes and four corner discs, because entering
  a union happens at the earliest entry into any part. Its two conventions both exist so a body
  sliding flush along a wall reports nothing — a graze is a miss, and on a zero-motion axis the
  slab boundary counts as outside. A sweep that **began** overlapping says so with a zero
  normal rather than pretending to hit at fraction zero, because a sweep cannot resolve a
  penetration that is behind it.
* `engine/src/physics2d/body.zig` — `Body`, `BodyHandle`, `BodyKind`, and the **symmetric**
  layer/mask filter: both sides must admit the pair, so the situation where A is pushed by B
  but B is not pushed by A cannot arise. `user` is an opaque `u64` and is the entire coupling
  to the rest of the engine.
* `engine/src/physics2d/grid.zig` — `Grid` (borrowed `tiles` and `solid`, so the module never
  learns what an asset is), the clamped cell range, the row-major cell walk, `overlapsShape`,
  `sweepShape`, `deepestOverlap`, and **`facesAt`, which is the internal-edge fix**: a face
  whose neighbouring cell is also solid is interior to the wall and cannot legitimately be hit.
  Four bit tests per cell, exact rather than a tolerance, and impossible for a pile of static
  boxes because a box does not know its neighbours. The rule extends to a **rounded corner**,
  which is admitted only when both of its adjacent faces are — the neighbour's own expansion
  covers it otherwise. Two regression tests slide a box and then a circle twelve half-cells
  along a tiled floor and fail on *any* reported contact. A walk records a cell it began inside
  and **carries on**, because stopping there would let a body overlapping one tile pass through
  every tile beyond it.
* `engine/src/physics2d/broadphase.zig` — a uniform spatial hash in **two tiers**, because
  most bodies do not move in most ticks: static bodies live in their own hash that is untouched
  while movable ones move. Updates are incremental and exit early when a body's cell span did
  not change, which is the common case. `Broadphase.query` collects, **sorts by handle index
  and deduplicates**, which is the rule that makes the whole file replaceable — a different
  structure producing the same candidates produces the same results. A body too large to bucket
  goes in a spill list every query considers, which is a guard against content rather than a
  tuning knob.
* `engine/src/physics2d/world.zig` — generational pools for bodies and grids, validation at
  the boundary (a degenerate shape or a malformed grid is refused, never asserted), `setPosition`
  named as the teleport it is, iteration in ascending handle-index order, and `queryBounds`,
  which narrows the broadphase's candidates by mask and by an exact bounds test. A body is read
  through a **const pointer** and changed through named calls, so nothing can move one without
  the broadphase hearing about it.

  And, from step 4, the movement: **`moveAndSlide`** — iterative swept resolution against grids
  first and then bodies, holding the body a `contact_skin` clear of what it hits and projecting
  what is left onto the contact plane, which is what makes a stop into a slide, within a
  `max_slide_iterations` budget of four that is documented because a caller can observe it. It
  **commits** the move and updates the broadphase, because a call that returned an answer and
  left the bookkeeping to the caller is one every caller eventually forgets to finish.
  **`resolveOverlaps`** is deliberately separate: a penetration is behind the sweep and cannot
  be swept out of, and keeping it apart makes "stuck in a wall" a state a game can detect
  rather than a silent teleport. Then **`overlapPoint`, `overlapShape`, `raycast` and
  `shapeCast`**, all with caller-supplied buffers that report how many hits there *would* have
  been — the shape ADR-0004 will need at M7, adopted now because it costs nothing. No query
  takes a callback. `Hit` and `QueryHit` use the **null handle** rather than an optional, for
  the same ABI reason.

  **`sync` is not implemented**, and that is the standing rule about open questions being
  honoured rather than an omission: design question 4 asks whether trigger enter/exit belongs
  in this module at all, and step 4 did not force the answer. Triggers block nothing and
  `overlapShape` finds them exactly.
* `engine/src/physics2d/root.zig`, and the module in `build.zig` at L1 on `core` alone.
* `engine/src/asset/tilegrid.zig` — the authoring format (decimal ids, `#` comments, rows
  **written top first and stored bottom first**, reversed once here because world Y is up) and
  the `foundry:tilegrid` runtime format (`"FGRD"`, the
  version in a **field** rather than in the magic, a little-endian `u16` array, row 0 at the
  bottom because world Y is up), its reader, its writer and its loader. Reader and writer are
  one file so the round trip is a test rather than a hope, and `fpack` uses the writer rather
  than owning a second idea of the format. No size limit is needed: `width * height` must
  agree with the byte length exactly, so a header claiming a billion cells is refused by the
  file it arrived in.
* `engine/src/asset/tilemap.zig` — `foundry:tileset`, `foundry:tilemap.layer` and
  `foundry:tilemap`, their typed readers, and `solidBitset`, which turns a tileset's `solid`
  list into the array `physics2d.Grid` borrows. **In `asset` rather than `render2d`** because
  `fpack` must register them without linking a renderer; the readers exist because the two
  domains the checker cannot hold — a list of exactly two, and a sort layer that fits an
  `i16` — have to be checked somewhere, and once rather than in every consumer.
* `tools/fpack/pack.zig` — a third walk category for authoring-format assets, and
  `compileGrids`, which turns each `.grid` into a `.fgrid` under `--assets-out` and appends
  the emitted path to `walk.assets`. Derivation then mints its record with **no special
  case**, because the authored path and the emitted one derive the same content id.
* `build.zig` — `--assets-out` wired through, installed over `content/<stem>`; and
  `addDirectoryInputs`, which fixes a **pre-existing staleness bug**: `addDirectoryArg` passes
  a directory and creates the dependency but does not put its contents in the Run step's cache
  key, so editing content did not re-run `fpack` and the build installed yesterday's `.fpk`.
* `samples/sandbox/content/grids/room.grid` and the map records in `sandbox.fdt` — a
  hand-written 12x10 room with a solid border, which is what the player now walks around.
* `engine/src/render2d/tilemap.zig` — `TilemapLayer` and `Tiles`, the pure half of drawing: a
  layer and a visible rectangle in, a run of ordinary `Sprite`s out, with no device, no
  allocation and no renderer state. The span is **half-open** to match `Rect.overlaps`, which
  is what keeps a view whose edge lands on a cell boundary from drawing an extra column and an
  extra row forever. Public, so a game can have the culled span without drawing it.
* `engine/src/render2d/renderer.zig` — `drawTilemap`, the loop over `Tiles` with the texture
  check made once rather than per tile, and `Stats.tiles`. **The signature drops the design's
  `view` parameter**: `setView` is how every other draw names a space, and an inconsistency on
  one entry point out of three is one the M7 ABI freeze would make permanent.
* `engine/src/render2d/view.zig` — `View.visible`, the rectangle of a view's own space that it
  displays. A camera's bounding box or a screen view's own rectangle, resolved once per frame.
* `engine/src/asset/tilemap.zig` — `foundry:tilemap.layer` **version 2**, appending optional
  `empty`: the tile id that draws nothing. `optional` and not defaulted, because absent and
  zero are different answers and tile 0 is usually a map's ground.
* `engine/src/app/engine.zig` — registers the `foundry:tilegrid` loader beside the tilemap
  schemas. A texture loader must come from whoever owns a renderer; a grid loader needs
  nothing, and a game that can compile a map should not find it cannot load one.
* `samples/sandbox/main.zig` — `Map`, which is §11's "the game wires them" written out: records
  in, two `acquire` calls by content id, and **both** consumers out — a `TilemapLayer` for
  `drawTilemap` and, for any layer whose record says `collides true`, a `physics2d.Grid` over
  the identical `[]const u16`. Where the map goes is the sample's decision (it centres its
  own); what is on top of what is content's (`order -10`); which layers are solid is content's
  too. One ordering rule runs through it: a grid leaves the collision world **before** the
  arrays it borrows are freed, because `addGrid` copies the descriptor and not the tiles.

  Then the player, and it is not a special case: an entity with a `Transform`, a `Visual` and
  the sample's own `Collider`, drawn by the same loop as the other four thousand. *Having a
  collider* is the whole of what makes it the player. The body is **not** on the entity —
  a `BodyHandle` is runtime identity that I1 forbids serializing — so the component is what a
  save carries and `adoptPlayer` derives a body from it, on a spawn, on a load and on a
  repopulate alike. `walk` runs in the fixed step, reads the step's frozen input snapshot and
  calls `moveAndSlide`; it cannot be a `scene` system, because a system is handed the tick and
  nothing else precisely so it cannot read a device.
* `samples/sandbox/content/sandbox.fdt` — `player_size` and `player_speed` on the settings
  schema. Gameplay numbers come from content; appearance is generated, like every other
  sprite's. The line I5 draws, in the one file that shows a game where to draw it.
* `build.zig` — the sandbox imports `physics2d` directly, as it already imports `scene`. `app`
  owns no collision world and should not: the module holds no time and integrates nothing, so
  when to move a body and what to do about what it hit is gameplay.
* `engine/tests/tilemap_pipeline.zig` — the seam no module can test alone: authored text and a
  real grid file, through the registry **by content id and never by path**, into a collision
  world, ending with a body stopped by a tile a file said was solid. It links no renderer,
  which is the placement decision being exercised rather than merely asserted. A second test
  adds the other consumer: the cell `render2d` *draws* at a world position is the cell
  `physics2d` *collides* with there — one slice, two modules that cannot see each other, and a
  claim neither can check alone, and the map in it is deliberately **not** at the origin,
  because an origin applied on one side of that diagram and not the other is a map you collide
  with several cells from where you see it. A third makes §12's Tier 1 claim a test rather than
  a paragraph: a second package restates one tileset record with a different `solid` list, the
  map and the grid asset and the layer record are byte-identical across both halves, and a body
  that was stopped by a wall walks straight through it.
* `engine/src/render2d/animation.zig` — `frameAt` and `frameAtVarying`, and **that is the
  engine's whole contribution to sprite animation** besides the grid cut below. Pure integer
  functions of a tick count, so the same tick yields the same frame on every machine, in a
  replay and after a reload (I9). A zero `frame_ticks`, a zero `frame_count` and an empty or
  all-zero hold list all yield frame 0 rather than dividing by it, because every one of those
  numbers came out of a file. Their own file rather than `atlas.zig`: the module surface puts
  them beside `Region`, which is what §3 asked for, and `atlas.zig` is about packing.
* `engine/src/render2d/atlas.zig` — `Region.cell`, the grid a sprite sheet is, built on `sub`
  so a sheet in a shared atlas slices identically to one with a texture of its own. **Out of
  range is empty rather than clamped** — a zero grid dimension, an index past the last cell, or
  a region too small to divide — because a clip running off its sheet should vanish and send
  its author to the clip, where a clamped one shows a *stuck* animation indistinguishable from
  a non-looping clip working correctly.
* `samples/sandbox/content/sandbox.fdt` — the `clip` schema and three clip records, plus
  `player_walk`, `player_idle` and `field_clip` on the settings record. **The engine defines no
  `foundry:clip`**, for the reason it defines no `foundry:collider`: a schema name is a
  compatibility decision, M7 is when the mod-facing vocabulary is chosen, and nothing in the
  engine reads a clip. Which clip plays is content too, not only the clip itself.
* `samples/sandbox/main.zig` — `Clip` and `Clips`, the table resolved once per content
  generation and handed to the system as its context, because a `scene` system is given the
  tick and nothing else and so cannot read a record. `Animation`, three integers, holding a
  content id rather than a handle or a table index because it is serialized. `animationSystem`,
  which *is* a system where `walk` could not be. `play`, which restarts a clip only when it is
  a different one. And `cellOf`, which is §6's diagram written out — and which replaced the
  hand-rolled sheet slicing `spriteOf` had carried since M2 with one `Region.cell` call.
* `engine/tests/sprite_animation.zig` — the check step 3 exists for, and it had to stand above
  two modules that cannot see each other: three entities on three clips of different periods,
  stepped to a tick that is a multiple of none of them, saved, loaded into a fresh world, and
  compared as **the UVs a draw call would carry, bit-exactly**. An epsilon there would pass for
  the float accumulator §4 refuses. Then four hundred more ticks on both, because a save that
  restored the frame but lost the elapsed count passes the first check and fails on the next
  tick. Also: a clip still in phase after a hundred thousand ticks, a one-shot pinning across a
  reload, and one cycle visiting every cell in order and wrapping onto the first.
* `docs/modding/content-mods.md` — a §7 for animations, and a "your first mod" that **is** a
  clip override, verified by following it verbatim. It replaced a settings-override example
  that had gone stale: a shorter settings schema now silently turns off the map and every
  animation, which is a bad first experience and a worse first document.

**M5, also new (steps 1 through 6 of `audio.md` §13 — the whole sequence):**

* `engine/src/asset/sound.zig` — `Sound`: interleaved `f32`, one or two channels, and the
  rate the file declared. `image.zig`'s counterpart, and the symmetry is the argument — one
  layout every decoder expands to, so the consumer that matters never switches on a format
  enum in its inner loop. Nothing here is resampled: a voice converts as it plays, which is
  the same operation as pitch.
* `engine/src/asset/wav.zig` — the decoder, written rather than depended on (ADR-0023, and
  ADR-0018's reasoning): PCM at 8, 16, 24 and 32 bits, IEEE float at 32,
  `WAVE_FORMAT_EXTENSIBLE` resolved through its sub-format GUID, mono and stereo. Everything
  else is refused **by name** — ADPCM, mu-law and A-law get a sentence saying what the file
  is. **The format is asked before the bit depth**, because four bits is nonsense for PCM and
  correct for ADPCM, and a decoder that asks the other way tells an author their file is
  corrupt when it is merely compressed. A non-finite sample in a float WAV refuses the file:
  one NaN in the mix accumulator silences everything for the rest of the session. The frame
  limit is *proved* to precede the allocation by a failing allocator, not asserted to.
* `engine/src/asset/schemas.zig` — `foundry:sound`, version 1, `source` only, with `wav` in
  the extension table. `fpack` needed no change at all: it already walks that table, so a
  `.wav` in a package becomes a record with no code and no authoring.
* `engine/src/platform/audio.zig` and the two backends — `AudioDeviceHandle` (generational,
  because an output device is closed and reopened in normal use when headphones are
  unplugged), `AudioConfig`, `AudioInfo`, and the callback rule written on the function
  pointer type where an implementer will read it. **The device speaks `f32` interleaved and
  that is not negotiated.** The null backend's device is **stepped, not threaded**: a
  synchronous pull of exactly the frames asked for, returning what the callback wrote, which
  is what makes every mixer test reproducible. SDL3 adopts the device's own sample rate —
  Foundry's voices resample anyway, so this removes SDL's resampler from the path — and fills
  whole blocks into the stream's queue, so Foundry's callback always gets the block size it
  was promised.
* `engine/src/audio/ring.zig` — the single-producer/single-consumer queue, twice over, and
  **the whole of Foundry's concurrency design**. Push writes the slot then stores the tail
  with release; pop loads the tail with acquire then reads the slot. For the retirement ring
  that pair is what makes the device thread's last read of a sound's samples happen-before the
  game thread's free of them. A full ring drops and counts, because it cannot block, cannot
  grow and cannot report to a caller on the other thread.
* `engine/src/audio/voice.zig` — one playing sound as the device thread sees it, plus the
  arithmetic separated out so it can be argued with rather than merely observed:
  constant-power pan (`cos`/`sin` of `(pan+1)·π/4`, computed once per command), the resample
  step as one multiplication of a rate ratio by a pitch, an `f64` cursor, and linear
  interpolation. A loop **wraps** its cursor rather than resetting it, so it does not
  accumulate a fractional-frame error every pass. Pan is ignored on a mono device rather than
  summed, which would make a centred sound quieter than a hard-panned one.
* `engine/src/audio/mixer.zig` — the voice table split by which thread owns it, the command
  and retirement rings, the callback, and the game-thread API. **No field is written by both
  threads**, which is why there is no lock. A `VoiceHandle`'s generation is the answer to
  stopping a footstep that ended 300 ms ago and killing the door that took its slot. Three
  things implementation forced: a dropped `play` **returns an error and undoes its claim**
  where every other dropped command is merely counted, because a `play` that vanished would
  strand a slot no retirement is coming for; the retirement ring is sized to the voice count,
  which makes dropping one structurally impossible rather than unlikely; and a one-shot ends
  in the buffer it runs out in rather than the one after. `soundLoader` registers upward into
  `asset.Registry` (I6) with a `SoundHandle` payload rather than a pointer, which is what lets
  a reload retire a sound a voice is still reading. `shutdown` is the third teardown call the
  design did not have, and §7's two requirements wanting opposite orders is why.
* `engine/tests/sound_pipeline.zig` — `.fdt` and a `.wav` on disk to samples in a device
  buffer, and the two lifetime hazards done rather than described: the game dropping its last
  asset reference mid-voice, and a reload saving a quieter take over a playing loop while two
  sounds live at once. `testing.allocator` is half of each assertion — early is a
  use-after-free on the device thread, late is a leak.
* `scripts/gen-sandbox-sounds.py` and `samples/sandbox/content/sounds/` — three WAVs, each
  exercising something different: 22050 Hz so the voice resamples, 48000 Hz so it does not,
  and a half-second ambience whose partials complete a whole number of cycles so the loop
  wraps silently. Generated by a script for the reason the sprite sheet is: a binary in the
  tree should be reproducible rather than mysterious.
* `samples/sandbox/main.zig` — the mixer created by the game, its loader handed up, and three
  sound ids read from the settings record. A footstep is a tick count in the fixed step, a
  thud is a contact, and the ambience is panned once a frame from where the player is drawn —
  the simulation causing sounds and observing none, which is structural rather than a rule
  (`scene` cannot see `audio`).
* `docs/modding/content-mods.md` — a §8 for sounds: the accepted subset, why an unsupported
  format is a different sentence from a corrupt one, that any sample rate is fine because a
  voice resamples, and that overriding works even when the original had no record.

**M4, new:**

* `engine/src/scene/entity.zig` — `Entity`, a `core.Handle` over an opaque tag. No entity
  object exists anywhere, which is why the type is not called `EntityHandle`.
* `engine/src/scene/component.zig` — `ComponentTypeInfo`, the runtime description ADR-0010
  requires, carrying a `data.Schema` as its identity and shape; `ComponentType`, a handle
  rather than an index because unloading a mod will one day unregister a type; and
  `Registration`, what the world keeps, which holds the schema **handle** so a later
  package's extension is followed rather than shadowed.
* `engine/src/scene/world.zig` — `World`: entity create and destroy over `core.HandlePool`,
  component type registration with every check in the design's §6, and the mutation counter
  step 4's query iterators will capture. It borrows the schema registry rather than owning
  one, so a component type and the record defining an instance of it cannot disagree.
* `engine/src/scene/store.zig` — `ComponentStore`, the type-erased sparse set: `sparse` by
  entity index, dense `owners` and dense bytes. Every lookup compares the **whole** handle
  against the owner recorded beside the data, which is what stops a reused slot inheriting a
  component. Swap-removal, `construct`/`destruct` including on teardown, and a dense block
  that over-allocates so it can align its own base — `Allocator.alloc` cannot express a
  runtime alignment and `rawAlloc` says it is not for callers.
* `engine/src/scene/derive.zig` — `componentType(T)`: the schema derived from a Zig struct,
  `deserialize` and `construct` generated over it, and a compile error naming any field that
  does not project onto the closed type list. It **produces** registration data rather than
  being a second registration path, which is what ADR-0010 requires of it.
* `engine/src/scene/save.zig` — `.fsav`, the save format. Not a package: giving every
  entity a content id would derive identity from position, which is what I2 forbids. It
  carries the entity pool's exact state, so a reloaded world hands out the same handles and
  an `Entity` inside component data needs no remapping pass; every component type's full
  schema, so an older file is read against the shape it was written with; and each store's
  dense array in dense order, so iteration order survives. A type this build does not know
  is reported and skipped. The reader validates everything before applying anything, and
  every single-byte change to a save is a test.
* `engine/src/core/handle.zig` — `slotAt`, `freeSlots` and `restore`. The only way to make
  a pool hand out a handle it did not issue, and therefore the only way the above works;
  the one entry point in `core` whose input is not the pool's own, so it validates rather
  than asserts.
* `engine/tests/world_pipeline.zig` — M4's exit criterion as one chain: `.fdt` text to
  package to store to entities to systems to a save to a second world that has never seen
  the content, checked to carry on bit-identically and save to the same bytes.
* `samples/sandbox/main.zig` — the sample defines three component types of its own
  (`sandbox:orbit`, `sandbox:transform`, `sandbox:visual`), registers them and one system,
  and spawns 4,000 entities. Drawing and picking are both queries over the same two
  components in the same order, which is what keeps "topmost" meaning the same thing to the
  pick as to the batcher. **It owns the `data.Registry` its world borrows**, because hot
  reload replaces the engine's. F5 writes the world and F9 reads it back, and
  `FOUNDRY_SANDBOX_SAVE` / `_LOAD` do the same from a script — so one run can leave a world
  behind and the next can start from it, which is the only honest check that a save survives
  a restart rather than a round trip in one process.
* `engine/src/scene/system.zig` — `System` and `Tick`, runtime-registered like everything
  else here, run in registration order. A system gets the world and the tick and **not**
  input or a clock, because `platform` is not below `scene`; input reaches it as data the
  game wrote down, which is the shape replay wants anyway.
* `engine/src/scene/schemas.zig` — `foundry:entity` (a list of component records) and
  `foundry:scene` (a list of templates). **No new `.fdt` syntax**: the closed type list
  already has `[id]`, and a component instance being its own record is what lets a mod
  override one component without restating the entity. `fpack` registers both, so an author
  never declares an engine-owned record type — the same treatment `asset.schemas` gets.
* `engine/src/scene/world.zig` — `spawn` and `spawnScene`, both all-or-nothing, both
  checking that the package's schema for a component agrees with the registered one about
  every field they share. Position matching would otherwise read the right bytes into the
  wrong field.
* `engine/src/data/fpk.zig` — `List.idAt`, so reading a list of references needs no
  allocator; and then the larger change M4 needed from `data`: the field-block layout and
  the self-describing schema encoding became their own types — `BlockWriter`, `Block`,
  `Blocks`, `SchemaWriter`, `SchemaDecoder` — with `.fpk` a container around them rather
  than their owner. `Fields` and `List` hold a `Blocks` instead of a `*fpk.Reader`, so the
  **reading** code cannot tell a save from a package. `PackageTooLarge` became `TooLarge`,
  since the writer is no longer only a package's.
* `engine/src/scene/query.zig` — `Query`, driven by the **first** named component's dense
  array rather than the smallest, so iteration order is a property of the query as written
  and not of the data (I9); and `TypedQuery`, the same iterator with the casts written for
  it. A query holds its types by value, so it has no lifetime of its own.
* `engine/src/scene/limits.zig` — `max_entities` and `max_component_types`. A save file says
  how many entities to create, so the bound is a refusal and not an assertion.
* `build.zig` — `scene` in the layering table with `core` and `data`. **Not** `asset`, which
  ADR-0007 allows: nothing here acquires one, and a dependency a module does not use is a
  claim the build cannot check. Confirmed by breaking it — importing `platform` fails with
  *"no module named 'platform' available within module 'root'"*.

The lists below are older, kept as the record of when each piece landed; italic notes mark
what a later milestone changed.

From M2, when this list was last rebuilt:

* `engine/src/render2d/atlas.zig` — `Packer` (a shelf packer, best fit by height, no GPU
  and no allocator beyond its own list) and `Region`, whose `sub` cuts in the region's own
  pixel space so that packed and standalone images slice identically.
* `engine/src/render2d/text.zig` — `BitmapFont` over a `Region`, and `Layout`, the one
  definition of where each glyph goes that both drawing and `measure` run. Untrusted bytes
  throughout: invalid UTF-8 and missing glyphs draw the substitute.
* `engine/src/render2d/renderer.zig` — `createAtlas`, `atlasAdd`, `atlasFill`,
  `destroyAtlas`, `textureRegion`, `drawText`, and `Stats.glyphs`. `render2d` also has its
  own `Extent2D` now: `textureSize` used to return an `rhi.Extent2D`, and a game that had
  to name an RHI type to ask how big its texture is would be touching the RHI (§4.2).
* `engine/src/rhi/` — `Origin2D`, `Extent2D.mipLevel`, and `BufferToTextureCopy.dst_origin`,
  threaded through the Metal shim. **Rule 10 grew** to cover a copy's region lying inside
  the resource it addresses; the contract in `rhi.md` §11 moved first, as that section
  demands of any tightening.
* `samples/sandbox/assets/font.png` and `scripts/gen-sandbox-font.py` — 95 glyphs on a 16x6
  grid of 8-pixel cells, drawn as ASCII art in the script so the font has a source and not
  only a binary. Ours, so no third-party licence entry (ADR-0016), and `render2d` still
  ships no glyphs (I5). *Moved at M3 step 9 to `content/core/fonts/debug.png` and
  `scripts/gen-debug-font.py`: it is the engine's font, loaded as `foundry:fonts.debug`.*
* `samples/sandbox/main.zig` — one atlas holds the sheet, the font and the white patch, so
  700 sprites, four outline quads and 31 glyphs are **three batches and three draw calls**.
  A world-space banner and a screen-constant selection label, deliberately both. *The atlas
  went at M3 step 9: assets arrive as standalone textures and the sample now draws 5
  batches. See step 9's notes for why that is the honest state rather than a regression to
  fix here.*

Earlier this session:

* `engine/src/render2d/camera.zig` — `panByScreen` and `zoomAround`, the two camera
  operations that are maths rather than policy, both derived from `screenToWorld` and both
  validating the whole change before committing it.
* `engine/src/render2d/sprite.zig` — `containsPoint`, the exact inverse of `writeQuad`'s
  transform, sharing its extents through one `localExtents`.
* `engine/src/app/engine.zig` — `frameDelta`, the wall-clock frame time the engine already
  measured for the stepper. Presentation only (I9).
* `samples/sandbox/main.zig` — the camera is state the sample owns and input drives; a
  click picks the topmost sprite under it and outlines it with a one-pixel white texture
  built in memory. `FOUNDRY_SANDBOX_PICK_EVERY` scripts a pick at the window's centre.

Earlier still this session:

* `engine/src/asset/` — `Image` (always RGBA8, straight alpha, sRGB), Foundry's own PNG
  decoder (ADR-0018) and `loadImage`. No cache: one with no consumer would be speculative.
  *`loadImage` was removed at M3 step 8, as its own doc comment said it would be; the
  registry replaced it.*
* `engine/src/render2d/` — the whole batcher. `color.zig`, `camera.zig`, `texture.zig` with
  its retirement queue, `sprite.zig`, `batch.zig` with the `(layer, submission index)` sort
  key, `renderer.zig` with the per-slot buffer pool and both memory paths, and
  `shaders/sprite.metal`.
* `engine/src/rhi/` — the `clip_space` contract, `waitIdle` on the interface and both
  backends, and the `premultiplied_alpha` and `additive` blend states.
* `engine/src/app/engine.zig` — `renderFrame`, which owns the frame and takes an `anytype`
  recorder so the game never sees a command buffer or a pass.
* `build.zig` — `asset` and `render2d` in the `layering` table; the `sprite_metallib`
  embed under Metal.

From M1:

* `engine/src/platform/` — **`setWindowSize` joins the backend interface**, with its
  conformance-check entry, both backend implementations, and four tests. Logical size only,
  and a *request* rather than a setter — see the decisions below. `Engine.setWindowSize`
  passes it through; `samples/sandbox` cycles window shapes on `R`, or on a timer when
  `FOUNDRY_SANDBOX_RESIZE_EVERY` is set, which is what finally made the swapchain resize
  path checkable.
* `build.zig` — `metalLibrary`, the shader build step (ADR-0015): `xcrun metal` per source
  to `.air`, then `xcrun metallib` to link. Always through `xcrun` and never a hardcoded
  path (ADR-0014), and compiled with `-gline-tables-only -frecord-sources` so a frame
  capture shows the shader rather than disassembly. This is also the concrete answer to
  ADR-0014's claim that Zig's build system suffices: a shader compiler is an ordinary build
  step with declared inputs and outputs, so it is cached and re-run exactly when a source
  changes.
* `samples/sandbox/shaders/quad.metal` — Foundry's first shader. Every binding index in it
  is spelled out with the `rhi.md` §9 rule it comes from, because that is the documentation
  a mod author will eventually be reading.
* `samples/sandbox/main.zig` — the textured quad: staging arena, `device_local`
  destinations, batched barriers, a bind group, a pipeline layout and a pipeline. Its
  `Vertex`, `Constants` and `Frame` structs are `comptime`-asserted against the sizes and
  offsets the MSL declares, the same discipline as the shim's `_Static_assert`s.
* `scripts/check-targets.sh` — a Metal `check` as well as a Metal `test`, since `zig build
  test` does not depend on the sample and would otherwise never run the shader build step.

Earlier this session:

* `engine/src/rhi/backends/metal/` — the first backend that produces pixels:
  * `metal_shim.h` / `metal_shim.m` — the C boundary of ADR-0012, 60 functions, ARC,
    clean under `-Wall -Wextra`. Mirrors Metal one-to-one and holds **no policy**.
    Declares Metal's enum values and `_Static_assert`s all 86 of them against the real
    `MTL*` constants, because Zig cannot parse Objective-C headers and an unchecked
    constant would render something subtly wrong with no error anywhere.
  * `backend.zig` — all 40 interface functions: format translation, the §9 argument-table
    flattening computed once per pipeline layout, the frame ring, resize, and the blit
    upload path. Does **not** validate, deliberately — that is the null backend's job.
* `build.zig` — `-Drhi=metal`, with the shim, its include path and the Metal, QuartzCore
  and Foundation frameworks attached to `rhi` and nothing else. Metal on a non-macOS
  target fails immediately with a message rather than at link time.
* `samples/sandbox/` — now clears the screen, on both backends, so the headless run puts
  the same command stream through the validation backend.
* `scripts/check-targets.sh` — seven combinations now, Metal included.

Earlier this session:

* `docs/design/rhi.md` §9 — the **Metal binding index convention**, written before the
  backend that needed it (see "decisions" below), plus `max_vertex_buffers` as a third
  guaranteed limit and its addition to rule 10.

From the previous session:

* `engine/src/platform/` — the whole L1 interface plus the null backend:
  * `key.zig` — keys by physical position, `KeySet`, mouse buttons, modifiers.
  * `event.zig` — Foundry's own event union; text input carried by value.
  * `input.zig` — the per-frame `InputSnapshot` and the `Accumulator` that builds it.
  * `window.zig` — `WindowHandle`, logical vs pixel size, `NativeSurfaceHandle`.
  * `os.zig` — filesystem, base directories, environment, wall clock. Owns `std.Io`.
  * `library.zig` — dynamic library loading, including Foundry's own Win32 bindings.
  * `interface.zig` — the backend interface and its `comptime` conformance check.
  * `backends/null.zig` — the headless backend, with a scriptable event queue and an
    exactly-reproducible synthetic clock.
  * `backends/sdl3.zig` — the SDL3 backend. **The only file in Foundry that may name an
    SDL type**, and the build graph is what enforces that: no other module is linked
    against SDL.
* `engine/src/rhi/` — the render hardware interface and its validation backend:
  * `format.zig`, `resource.zig`, `pipeline.zig`, `command.zig` — formats, memory intent,
    resource states, the binding model, render passes and draws.
  * `interface.zig` — the three-type backend interface (`Device`, `CommandBuffer`,
    `RenderPass`) and the `comptime` check that enforces all 40 of its functions.
  * `backends/null.zig` — the validation backend. 55 tests: at least one per rule, plus
    18 assertions that legal usage produces **zero** violations.
* `engine/src/app/` — the engine loop and lifecycle:
  * `engine.zig` — `EngineOf(Platform)`, the frame phases, subsystem ordering, the frame
    arena, and `environment` (the one place a `std.process.Init` appears in Foundry).
  * `log_sink.zig` — the log sink and the runtime level filter.
* `samples/sandbox/` — M0's runnable result, and the reference for what a game's `main`
  looks like. Opens a window, logs input, runs the loop, exits cleanly.
* `platform/os.zig` — gained `sleep`, an OS service beside the clock and filesystem.
* `docs/design/app-and-frame-loop.md` — written before the code, per development rule 1.
* `build.zig` — `app` added to the layering table; the `sandbox` executable and a `run`
  step; `-Dplatform=null|sdl3` selects the backend and **now defaults to `sdl3`**.
* `scripts/check-targets.sh` — runs both backends natively and cross-compiles both,
  sample included: six combinations, all green.
* `core/handle.zig` — `HandlePool` now takes a **tag type and a value type**
  (`HandlePool(Window, WindowState)`). See "decisions" below.
* `docs/design/platform-interface.md` — Resolution section recording what implementation
  changed about the design, and why.

Earlier sessions: pinned toolchain (`scripts/install-zig.sh`, `.zigversion`), the SDL3
dependency and its licence entry, ADRs 0001–0017, `core` (L0), `scripts/check-targets.sh`,
and the published repository.

## What currently works

**At M13's close, 2026-09-19:** `zig build test` passes 1,394 of 1,395 tests on the Mac, 1,405
are declared under `-Drhi=metal`, and on Windows the Vulkan-selected graph passes 1,427 of 1,437.
Both samples run on macOS through Metal and on Windows x64 through Vulkan, from a relocated
install. The per-module figures below are older and kept as history.

**`zig build test` passes 1,272 tests** of 1,280 declared (84 `core`, 90 `platform`,
106 `data`, 82 `physics2d`, 83 `ui`, 92 `rhi`, 76 `asset`, 24 `mod`, 139 `render2d`,
84 `scene`, 34 `audio`, 81 `app`, 23 `debug`, 111 `abi`, 56 `script`, 54 integration,
53 `tools`), and **1,280 under `-Drhi=metal`**, where `rhi` gains the backend's own 8. Everything but those 8 is headless: nothing calls `SDL_Init`, and `app`'s tests
instantiate `EngineOf(null_backend.Platform, null_backend.Device)` so the frame loop is
measured against a synthetic clock and a validating device, never against this machine. The
8 exceptions need a real GPU and compile only when Metal is selected. **`samples/room` adds
no tests and neither does `samples/sandbox`**: a sample is a consumer, what it exercises is the
engine's, and the engine's tests are where that is held. What the room contributes to the suite
is the `check` step — it cross-compiles for Windows and Linux every milestone like everything
else.

**It draws thousands of sprites, under a camera, with text.** `platform` (SDL3, `cocoa`
driver) hands an opaque `CAMetalLayer` to `rhi`, which brings up a real Metal device:

```
info(platform): platform backend: SDL3 3.4.14, video driver 'cocoa'
info(rhi): rhi backend: metal on 'Apple M5', 2 frames in flight, surface bgra8_unorm_srgb
info(app): content: 2 package(s), 3 record(s), from '.../zig-out/content'
info(app): engine up: 60Hz simulation, windowed, rhi backend 'metal', 2 frames in flight
info(render2d): render2d up: 16384 quads per buffer, unified memory
info(sandbox): content: sheet 64x64, glyphs 128x48, 4000 sprites, grid 4
info(sandbox): window: 1280x720 points, 2560x1440 pixels, scale 2.00
debug(sandbox): frame 120: 4177 sprites (175 glyphs), 5 batches, 5 draw calls, 326 KiB of vertices, 17.0ms/frame, zoom 1.00
info(sandbox): clean exit after 180 frames, 178 ticks, 2966ms simulated
```

**And there is a hall somebody can walk.** `zig build room` opens `samples/room`; the same
binary built headless finishes it by itself and says so:

```
info(room): map 'content(0xce1cb76a47671773)': 32x24 cells of 16x16, 1 layer(s)
info(room): 6 lamp(s) in the hall, 0 already lit
info(room): headless build (null backend): running 60000 frames on autopilot
info(room): a lamp catches: 6 of 6
info(room): the way out is open
info(room): the walker steps out of the hall, after 1542 tick(s)
info(room): finished at (2, 128) after 25700 frames, 1542 ticks: 6 of 6 lamps lit, door open, 436 contact(s), 1 sound(s) started
```

`finished` rather than `stopped` is the whole point of that line: it is a scripted run
answering the question a sample can otherwise only assert about itself. **The windowed build
was looked at, not inferred** — screen captures of the room's own window show the hall filling
the frame with the camera clamped to it, the unlit lamps readable against the floor, the
counter and the hint on their panels, the sign over the rug, and the door across the north
doorway. Two of those captures changed the sample: the first showed the void past the west wall
(the camera now clamps) and the second showed unlit lamps four shades from the floor they stand
on (the sprite now has a cold halo).

**The text was looked at, not inferred**, the same way M1's quad was. A capture of the
sandbox's own window (by window id, so nothing else on the screen is read) shows the
statistics panel and the help line in screen space, the world-space banner, and the
`#1863` label above the outlined sprite, all legible — over 2,400 frames with Metal API
*and* GPU validation on and **zero messages**. That capture is also what caught the Y-axis
bug: the first windowed run drew the whole readout upside down, which no unit test had
asked about because until then every space was Y-up.

**The sandbox is a small game now, and the whole of it was watched running.** Under Metal,
900 frames at vsync with no validation message from either backend: a 12x10 room drawn from a
hand-written text grid, a player walked around it by a scripted circuit, stopped and slid by
its walls, 283 contacts, and — new today — a walk cycle while it moves and an idle pose while
it does not, over four thousand field sprites each playing one shared clip at its own phase.
The animation survives a restart exactly:

```
info(sandbox): 3 clip(s) loaded
info(sandbox): player saved on frame 3 of sandbox:clip.walk, 22 tick(s) in
info(sandbox): saved 4001 entities to 'anim.fsav' (593238 bytes)
--- second process ---
info(sandbox): loaded 4001 entities and 16004 components from 'anim.fsav'
info(sandbox): player resumed on frame 3 of sandbox:clip.walk, 22 tick(s) in
```

**And a mod changed the animation without a rebuild.** A package compiled with `fpack` and
placed after the sample's, restating `sandbox:clip.walk` with `first 12` and `hold 2`,
reskinned the walk onto another row of the sheet and ran it three times faster — while
leaving the player's finishing position and contact count identical, which is the right
answer for a change to how something looks.

**And it makes a noise, from its own package.** Under Metal the device is real and the
sandbox drives it:

```
info(platform): audio device: 48000 Hz, 2 channel(s), 512-frame buffer
info(audio): mixer: 32 voice(s) at 48000 Hz, 2 channel(s)
info(sandbox): player finished at (17.6, 35.0) with 6 contact(s), on frame 3 of ... after 22 tick(s)
info(sandbox): clean exit after 900 frames, 455 ticks, 7583ms simulated, 29 sound(s) started
```

Three `.wav`s, none of which has a record — a `.wav` in a package becomes a `foundry:sound`
from its path, so the settings record naming three ids is the only place the sample mentions
them. The footstep is 22050 Hz so the voice resamples it on the real path, the thud is at the
device's own rate so the same path runs with no resampling, and the ambience completes a whole
number of cycles in its half second so the loop wraps silently.

**The real device was verified by hand once**, because a unit test that opened one would fail
on a machine with no sound card — which is precisely the configuration `audio.md` §9 says must
keep working. A temporary probe reported 48000 Hz, 2 channels, a 512-frame buffer, 36 callbacks
in 400 ms at **exactly 1024 samples each** (which is the property the backend's whole-block
fill exists to guarantee), pausing stopping them, resuming restarting them, and closing stopping
them for good.

**And a mod replaced a sound the sandbox never wrote a record for.** A package declaring
`foundry:sound sandbox:sounds.hum { source "drone.wav" }` pointed the ambience at its own file,
under its own directory layout, at 16 kHz — a rate neither the device nor the original uses, so
the voice resampled it. Nothing was rebuilt but the mod.

**What the M1 record below describes is the quad**, kept because each row is a separate
property that was checked once and has not been rechecked since.

**Both halves of M1's cross-check hold, on the quad.** With `MTL_DEBUG_LAYER=1` and
`MTL_SHADER_VALIDATION=1`, Metal API validation *and* GPU validation produce **zero
messages** over 180 frames; the null backend reports **zero violations** on the same
command stream headlessly. That is the arrangement ADR-0003 is built around, now checking
something worth checking.

**And the pixels were looked at, not inferred.** A clean validation run proves the draw was
legal, not that anything is visible — a quad transformed off-screen or sampling to zero
would validate perfectly. Two captures of the sandbox's own window (by window id, so
nothing else on the screen is read) show a nearest-filtered checkerboard, square in a 16:9
window, at two different rotations. That is worth stating precisely, because each visible
property is a separate thing being right:

| What is visible | What it proves |
| --- | --- |
| A checkerboard at all | The staging upload and `copyBufferToTexture` path work |
| Hard-edged squares, no blur | The sampler is `nearest`, as a 2D engine's default must be |
| No skew, corners aligned | The vertex layout and UVs agree with what the shader declares |
| It is coloured, not black | Group 0's uniform reached `[[buffer(9)]]` — the §9 walk order |
| It rotates | Inline constants reached `[[buffer(8)]]` in the vertex stage |
| It is square in a 16:9 window | Aspect correction, and the surface size the device reports |

**The Objective-C bridge leaks nothing**, re-measured now that a frame binds textures,
samplers and buffers as well as acquiring a drawable. Peak RSS over 600 frames is 99.12MB
against 98.83MB over 60 — 0.30% across a tenfold frame count, which is flat. Drawables,
command buffers and blit encoders are all balanced.

**Live input is confirmed working** — focus and mouse events arrive and are logged. That
was the one thing left machine-unverified in the previous session.

**`zig build run` opens a window and exits cleanly** on the default `-Drhi=null` too,
where the window stays empty because that backend draws nothing by design — the same
command stream still goes through its ten rules.

Headless (`-Dplatform=null`) it is exact rather than merely plausible: 300 frames of a 1ms
synthetic clock produce 300ms of simulated time and 18 ticks at 60Hz, every run.

**Both platform backends cross-compile to Windows and Linux — SDL and the sandbox
executable included**, since the sample is part of the same per-milestone obligation.
ADR-0008's "supported means compiles" claim therefore covers the backend that actually
ships, not only the headless one. The cross builds keep `-Drhi=null`, which is itself the
check that matters now: a Windows or Linux build must not have acquired a dependency on
the macOS backend, and `-Drhi=metal` on a non-macOS target fails immediately by design.

**Four guarantees were verified by breaking them on purpose**, not by assertion:

| Claim | How it was checked |
| --- | --- |
| Layering (I7) | `platform` importing `rhi`, and `core` importing `platform`, both fail with *no module named X available within module 'root'* |
| Conformance | A backend missing a function, with a wrong signature, or with no `Platform` type each fails with a message naming the backend and the declaration |
| Windows really compiles | Breaking only the Win32 loader branch fails `zig build check -Dtarget=x86_64-windows-gnu` and no other target |
| Determinism (I9) | The same event sequence yields byte-identical snapshots; the synthetic clock drives a fixed-timestep loop to the same step count every run |

## What is being worked on

**Nothing is in progress. M0–M16 are complete, and nothing is half-built.** M16's account is
the entries at the top of this file and `networking.md`'s nine Resolutions. M15's design and
its nine Resolutions are in `docs/design/editor.md`. Step 1 added source spans to
the parser and `data/emit.zig` and `data/splice.zig`; Step 2 added `engine/src/author/` — the
one compiler `fpack` and the editor share, the granted dependency set, and bounded workspaces —
and moved `fpack` onto it. Step 3 added revisioned typed record commands, exact dependency
overrides, incomplete drafts and bounded Undo/Redo. Step 4 added confined conflict-safe saves,
explicit discard/refresh, stable snapshots and retained private build candidates. Step 5
published all of it as the additive `FoundryApi_v4` and moved `fpack` onto that table. Step 6
added `tools/editor` — an explicit-root host and a header-only client that browsed the
workspace through public calls alone. Step 7 made that client an editor, adding no call.
Step 8 authored a mod outside the repository through the window, had a relocated room load it,
and ran an external C99 authoring client, on macOS/Metal and on Windows/Vulkan with identical
bytes. Step 9 closed the milestone: the final gate, one documentation consistency pass, and
tag `m15`.
M14's specification and its Resolutions
are in `docs/design/mod-management.md`. M13's
specification and its Resolutions are in `docs/design/vulkan.md`. M12's specification and all
six Resolutions are in
`docs/design/jobs-and-threading.md`, and M11's nine are in `docs/design/hardening.md`; the M5
material below is historical.

### `samples/room`, and what a second consumer proved

**It is 1,834 lines — three quarters of the sandbox's 2,424, doing far less, because the
comment density is the project's — and it changed nothing under `engine/`.** That is the claim M5's exit
criterion is really making, paid: a hall, a walker that collides with it, six lamps that light
when walked into, a door that despawns when the last one catches, and a way out — built from
`render2d`, `physics2d`, `scene`, `asset` and `audio` exactly as they already were. `fpack`
did not change either; the room's `.png`, its five `.wav`s and its `.grid` all became content
by the rules the compiler already had.

**Four things the second sample settled that one sample could not.**

* **`samples/` is plural, and the roadmap's contradiction is resolved.** The M5 entry asked
  for a playable `samples/sandbox` in one line and insisted the sandbox stay a demonstration a
  paragraph later. Two samples, two smallest things.
* **Every game rewrites `Map`.** Two hundred lines that turn a `foundry:tilemap` into a
  `render2d.TilemapLayer` and a `physics2d.Grid` are now written twice, near-identically,
  because nothing in the engine joins them — `tilemaps-and-collision.md` §11 says the game
  wires them, which was a *claim* when one sample had paid it and is now *evidence* that every
  consumer will pay it. This is the argument for a `render2d`-side helper, and it is
  deliberately **not acted on here**: what shape it takes is a decision for the milestone that
  makes it, not a thing to slip into a sample commit.
* **Two samples independently defined the same `clip` schema.** Seven fields, arrived at twice,
  with no engine-owned `foundry:clip` to share (`sprite-animation.md` §5 deferred that name to
  M7 on purpose). That is the evidence the deferral was waiting for.
* **`@patch` is not implemented, and a mod meets that by name.** Writing the room's mod hit
  `'@patch' is not implemented yet; until it is, a later package overrides a record by
  restating it in full` — a designed-but-unbuilt directive refusing with the workaround in the
  message, which is the right way for an unfinished feature to behave and worth recording as
  the first time anybody hit it from outside.

**What implementation decided that the design of the sample did not.**

* **Content places things by column and row of the map *as written*.** Three coordinate
  conventions meet in this sample — the `.grid` file is top-down, the runtime grid is Y-up with
  row 0 at the bottom because `asset.tilegrid` reverses once at compile time, and the world
  origin is the middle of the map because the sample put it there. An author should meet
  exactly one of them, so `Place.of` is the only function that knows about the other two.
* **The door is an entity, not a tile.** A tile is a number in a grid that two subsystems are
  reading, and changing one means telling both; an entity that stops existing stops being drawn
  and stops being solid by the same call. That is the whole reason the room has a `scene`.
* **Lamps are trigger bodies**, so lighting one is an `overlapShape` against the broadphase
  rather than a loop measuring the distance to every lamp. It is also the first use of
  `BodyKind.trigger` anywhere — the sandbox never needed one.
* **The camera is clamped to the map.** Without it the walk shows the void past the west wall,
  and a room you can see the outside of is a rectangle of tiles rather than a place. Ten lines,
  and leaving them out was the single most noticeable way the room stopped looking like one —
  caught by screenshotting it, not by any test.
* **The autopilot is why the loop is checkable at all.** `FOUNDRY_ROOM_AUTOPILOT`, and on by
  default in a headless build, walks to the nearest unlit lamp and then to the way out; a
  headless run reports `finished` or it does not. It has no path-finding — `moveAndSlide`
  slides around the pillars, and a progress check strafes when it stops improving — because the
  question being answered is "can the hall be finished", not "can a sample play itself well".
  Its one real bug was found by that check: the progress measurement was not reset when the
  target changed from a lamp to the exit, so the walker arrived at the last lamp with `best`
  near zero, could never improve on it again, and strafed in place for the rest of the run.

**A mod paid Tier 1 on the second consumer too.** A package outside the repository added a
seventh lamp — a record of `room:lamp`, a schema the mod re-declares because `@import` is
confined to a package root — and replaced `room:tiles.hall` so the rug became solid. Nothing
was rebuilt but the mod, the hall went from six lamps to seven, and the door held out until all
seven were lit.

**What nobody has done is play it.**
All seven steps of `tilemaps-and-collision.md` §15 are implemented. `physics2d` is now complete as a *module*:
shapes and their tests, the tile grid with neighbour-aware face culling, the two-tier spatial
hash with its determinism sort, and movement — `moveAndSlide` with its four-iteration budget
and the projection that makes a stop into a slide, `resolveOverlaps` kept deliberately separate
so that "stuck in a wall" is a state a game can detect rather than a silent teleport, and
`overlapPoint`, `overlapShape`, `raycast` and `shapeCast` with caller-supplied buffers that
report how many hits there *would* have been.

**`sync` is deliberately absent.** The design's open question 4 asks whether trigger enter/exit
belongs in this module at all, and step 4 did not force the answer, so it was not settled
opportunistically. Triggers block nothing and `overlapShape` finds them exactly, which is what
a game needs to diff two overlap sets for itself — the shape the open question contemplates.

**Step 5 is done and a map is content.** `foundry:tileset`, `foundry:tilemap.layer` and
`foundry:tilemap` as record types, `foundry:tilegrid` as an asset with a versioned binary
format, a loader that turns one into `[]const u16`, and `fpack`'s text-grid front end. The
sandbox ships a hand-written 12x10 room; the build compiles it; an integration test carries a
map from authored text to a body that cannot walk through a wall.

Two things moved from where the design put them. **The schemas and the grid loader live in
`asset`, not `render2d`**, because `fpack` has to register the record types before it can check
a package and cannot link a renderer — design question 1's own stated trigger arriving earlier
than expected, and pointing *lower* rather than at a new module. And **`fpack` now emits two
things**: the `.fpk`, and a `--assets-out` tree holding what it compiled. A tile grid is the
first asset kind whose authoring and runtime forms are different files, and the sources tree
is where a person's files live, not a tool's.

**Step 6 is done and the sandbox draws its room.** `drawTilemap` culls to the current view and
emits ordinary sprites through the existing batcher — no chunk cache, no persistent vertex
buffer, no dirty rectangles, exactly as §10 asked. A layer is one texture at one sort layer and
so is **one batch**: the sandbox's frame went from four to five, and 120 tiles joined its 4,176
other quads. `Stats.tiles` exists from the first day there is a tilemap, because that number is
the stated trigger for ever caching one.

Three things the design did not settle. **The view is not a parameter** — `setView` already
names the space for `drawSprite` and `drawText`, and the design's `drawTilemap(view, layer)`
would have frozen an inconsistency at M7. **Culling is half-open**, matching `Rect.overlaps`;
with `floor` on both ends a screen-aligned camera at a whole zoom — the common case — draws one
extra row and column every frame, invisibly. And **`foundry:tilemap.layer` gained `empty` at
version 2**, because the `layers` list has always permitted a second plane and a second plane
with no way to say *nothing here* paints over the first; without the field that is expressible
only in Zig, which would make a decoration layer a program rather than a Tier 1 content mod.

**Step 7 is done and the sandbox is a game for about thirty seconds.** A player walks the room
with WASD, is stopped by its walls, slides along them, and the camera follows it. What that
took in the engine is **one line of build graph** — the sandbox imports `physics2d`, as it
already imports `scene` — and nothing else. §11 said the three parts meet in the game that uses
them, and this is that claim being paid rather than restated: `physics2d` did not learn what an
asset is, `render2d` did not learn what a body is, and `app` did not acquire a collision world.

`app` owning no `physics2d.World` is the load-bearing part. The module holds no time and
integrates nothing, so *when* to move a body and what to do about what it hit is gameplay; an
engine that owned the collision world would own the answer to both. For the same reason, moving
the player is **not** a `scene` system and could not be: a system is handed the tick and the
delta and nothing else, precisely so a simulation cannot read a device, and driving something is
reading a device. So it is the game's own function in the game's own fixed step, reading the
step's frozen input snapshot.

Four smaller things. The sample defines `sandbox:collider` and the engine still defines no
`foundry:collider` — §11's commitment kept, and it cost four lines, which is the evidence that
it was cheap. The collider holds half-extents and **not** a `BodyHandle`, because a handle is
runtime identity a save must never carry (I1), so the component is what persists and the body
is derived from it; a 4001-entity save round trip confirmed the player comes back with a body
it was given rather than restored. **WASD changed hands** — it panned, there is now something
to drive, and two things cannot answer to the same key; panning moved to the arrows and the
camera follows the player until a manual pan drops the follow. And `walk` reads `w` as **+y**
while `control` reads `up` as **−y**, which is correct in both places: one moves in world space,
the other pans in screen space, and the comment saying so exists because the next reader will
assume one is a bug.

`FOUNDRY_SANDBOX_WALK` walks the player in a square as a pure function of the tick, so a
headless run collides with something and reports how often — 400 frames, 145 ticks, 35 contacts,
and the room's border means zero contacts would mean the player walked through a wall. The
integration suite gained the same claim twice over: the drawn-versus-collided test now puts its
map **off** the origin, because an origin applied on one side of §11's diagram and not the other
is invisible at zero; and §12's Tier 1 claim is a test rather than a paragraph — a second package
restates one tileset's `solid` list and a body that was stopped by a wall walks straight through
it, with the map, the grid asset and the layer record byte-identical across both halves.

**The sprite-animation sequence is done, all three steps.** The engine gained
`render2d.frameAt`, `frameAtVarying` and `Region.cell` and nothing else — `sprite-animation.md`
§3 said that would be the whole surface and implementation found no fourth thing to add. The
sample gained a `sandbox:clip` schema, three clip records, a `sandbox:animation` component, the
system that advances one, and a `cellOf` that is §6's diagram written out. The player walks
with a walk cycle and stands with an idle one; the four thousand field sprites each play one
shared clip at their own phase, which is the split the component exists to express.

Step 1 settled three things reachable from a file. **An out-of-range grid cut is empty rather
than clamped** — a clip running off its sheet should vanish, because clamping shows a *stuck*
animation and a stuck animation is indistinguishable from a non-looping clip working. **A frame
held for zero ticks is never shown**, which falls out of the walk rather than being
special-cased. And **pinning clamps the tick rather than the index**, so looping and pinning are
one walk and a one-shot settles on the last frame actually displayed rather than on a trailing
zero-hold entry no playthrough would have reached.

Steps 2 and 3 settled how a clip's numbers reach a system, which §6's diagram does not show. A
`scene` system is handed the tick and the delta and nothing else, so it **cannot read a
record**: the game resolves every clip once per content generation and hands the table down as
the system's context. That is also why advancing a clip *is* a system where moving the player is
not — one wants the tick and nothing else, and the other wants a keyboard. The table is built by
iterating the store rather than by naming the clips the sample plays, so an id from a save or a
mod resolves. A looping clip **wraps its own elapsed count by the clip's duration** and a
one-shot saturates, with the wrap asserted to be invisible; `play` restarts a clip only when it
is a different one, because calling it every tick otherwise pins frame zero and looks exactly
like an animation that does not play; and a clip that is not loaded holds its frame rather than
resetting it, because a package can be edited between one tick and the next.

**§3's grid cut had a caller waiting for it.** The sample's `spriteOf` had been slicing its
sheet by hand since M2 — a modulo, a divide and a `sub`. That is one `Region.cell` call now.

**The reload check is an integration test, and had to be.** `scene` and `render2d` are both L3
and neither can reach the other's tests, so `engine/tests/sprite_animation.zig` is the consumer
that has both. It steps three entities on three clips of different periods to a tick that is a
multiple of none of them, saves, loads into a fresh world, and compares **the UVs a draw call
would carry, bit-exactly** — an epsilon there would pass for the float accumulator §4 refuses —
then runs both worlds four hundred ticks further, because a save that restored the frame but
lost the elapsed count passes the first check and fails on the next tick. Seen end to end as
well: `player saved on frame 3 of sandbox:clip.walk, 22 tick(s) in`, and from a second process
reading that file, `player resumed on frame 3 of sandbox:clip.walk, 22 tick(s) in`.

**§7's Tier 1 claim was checked by doing it.** A package compiled with `fpack` and placed after
the sample's, restating `sandbox:clip.walk` with `first 12` and `hold 2`, reskinned the walk
onto another row of the sheet and made it three times faster — no rebuild, no code that knew.
It changed nothing about where the player ended up or how many walls it hit, which is the right
answer for a purely presentational override. `docs/modding/content-mods.md` gained a §7 for
animations, and its "your first mod" example **is** that override, verified by following it
verbatim; the settings example it replaced had gone stale, since a shorter settings schema now
silently turns off the map and every animation.

**Open questions 2, 3, 4 and 5 are untouched**, because nothing forced them. `frameAtVarying`
has no consumer at all: the sample's schema exposes a single `hold`, exactly as §5 wrote it, and
a list field for a case nothing has asked for is the guess §8 refuses. It exists, it is tested,
and it agrees with `frameAt` on the uniform case so the schema can grow one later without
changing what an existing clip shows.

**The audio sequence is done, all six steps, and it brought the project's first second
thread.** Everything in `audio` is downstream of one sentence: the device calls Foundry on a
thread it did not create, under a deadline, where a mistake is an audible click rather than a
dropped frame. So the mixer's state is split by which thread owns it — no field is written by
both — two SPSC rings carry commands out and retirements back, and there is no lock in the
module. The one memory-ordering argument in Foundry lives in `ring.zig`, written down because
it is invisible and a later session would otherwise simplify it away, and it was run against
two real threads once: 100,000 values in order, none missing, none duplicated. That is not
proof of the ordering and the file says so.

**Step 1 needed nothing from `fpack`.** A `.wav` becomes a `foundry:sound` from its path
because the compiler already walks the asset extension table rather than knowing about PNG.
That is what the table was for and this is the first time anything proved it. The decoder added
two refusals the design's list did not have: **the format is asked before the bit depth**,
because four bits is nonsense for PCM and correct for ADPCM and a decoder that asks the other
way tells an author their file is corrupt when it is merely compressed; and a sound with **no
frames** is refused, because a looping voice wraps its cursor by the source length and
admitting one would put a division by zero in the one place that must never branch on a special
case. Two header fields — `nAvgBytesPerSec` and `nBlockAlign` — are read by nothing, because
both are derivable and both are wrong in a great many real files.

**Step 2's `comptime` interface check earned its keep the moment the four functions landed**:
adding them failed the build with the SDL3 backend named. Three things it settled. A device
**opens running**, because SDL's streams start paused and a backend that left it that way would
be an engine that ships silent until somebody investigates. The SDL3 backend **adopts the
device's own sample rate**, since Foundry's voices resample anyway and taking the hardware rate
removes SDL's resampler from the path entirely; the channel count goes the other way, because a
mixer that had to know about 5.1 to be heard on a 5.1 machine would be a worse trade. And
Foundry's callback **always gets the block size it was promised**, whatever SDL asks for, by
filling whole blocks into the stream's queue — overshoot is what the next callback does not have
to ask for.

**Step 4 forced three decisions §4 did not make.** A dropped `play` **returns an error and
undoes its claim**, unlike every other dropped command, because the game thread has already
taken a slot and a `play` that vanished would strand it forever. The retirement ring is **sized
to the voice count**, which makes dropping a retirement structurally impossible — a voice
retires at most once and cannot play again until `update` returns its slot — so the push
asserts rather than ignoring its result. And a one-shot **ends in the buffer it runs out in**,
not the one after, which is what makes the lifetime rule sayable. Two smaller ones: pan is
ignored on a mono device rather than summed, and `init` opens the device last behind an
acquire/release flag, because the device may call back the instant it exists and `AudioInfo` is
not known until after that call returns.

**Steps 5 and 6 found one thing the design had not: teardown wants two opposite orders.** The
registry unloads through a loader that borrows the mixer, so the loader has to go before
`deinit`; but the mixer holds an asset reference per playing voice, so those have to come back
*before* the loader goes. `Mixer.shutdown` is the call between them — it closes the device,
which is what makes the release safe, and hands the references back. `deinit` deliberately does
not call it, because `deinit` has to stay safe after the registry has already gone.

**The two lifetime hazards are tested by doing them**, in an integration test because nothing
below can stand above both modules: the game dropping its last asset reference mid-voice, and a
reload saving a quieter take over a playing loop with two sounds alive at once until the voice
holding the old one stops. `testing.allocator` is half of each assertion — early is a
use-after-free on the device thread, late is a leak, and it fails on both.

**A headless build does not emit one-shots**, and the reason is worth keeping: its device never
runs, so a command queued there sits in the ring until it fills and every one after it is
refused. That is the mixer behaving exactly correctly and the sample asking for something
pointless. The ambience still starts, so a headless run still decodes a `.wav` through the real
path.

**Audio's open questions 1 through 5 are all still open**, and step 6 was written to keep them
that way: the sample names three sound ids and **no gains**, because a per-sound gain field
would have answered question 2 — buses and category sliders — by accident.

What follows in this section is the record of the milestones behind it, kept because the
reasoning is what a future session needs and the commit log is not where reasoning lives.

### M4 — World: "it has entities"

All six steps of `entity-storage.md` §15 are built and both exit criteria are met. The
per-step account is under **Immediate next steps** below, and what each step settled is in
that document's seven Resolution sections. Three things are worth having in front of you
without opening it:

* **A component type is a schema, and that is what made the save cheap.** Identity,
  versioning, additive-only evolution, defaults and the field-block layout are all machinery
  `data` already had and already tested. The save format is a container around them, not a
  second serialization system — and the schema-carrying discipline that lets an older `.fpk`
  be read correctly is the same code that lets an older `.fsav` be.
* **Two registries, not one.** A world's schemas are declared by code and outlive any
  reload; a content set's are rebuilt from packages on every one. They therefore cannot be
  the same registry, and because they are not, nothing before a spawn notices that a package
  ordered a component's fields differently from the Zig struct — so `attach` checks, and the
  test that proves it swaps two fields and expects the refusal.
* **Iteration order is a property of the query as written.** Driving from the first named
  component rather than the smallest is the slower and less conventional choice, taken so
  that order cannot change when a mod adds a component to some of the entities (I9). It is
  tested by being reversed, and the save preserves dense order so a reload keeps it.

### M3 — Content: "it has data"

It opened with two decisions §9 had been holding since M0 and the two design documents they
needed, per `CLAUDE.md` rule 1 — design before implementation — and rule 10, which says never
make a major architectural decision silently. Both are spent, as ADR-0020 and ADR-0021, and
`data` is built behind them.

**All ten steps are built.** `data` exists end to end — identity, schemas, the registry, the
lexer, the parser, diagnostics, the checking pass, the `.fpk` writer and reader, and the
store that merges packages — `tools/fpack` drives all of it from a directory, and the asset
registry above it turns a content id into a loaded payload, `content/core` is package zero,
and content reloads under a running program.

**Step 10 — hot reload, and `docs/modding/`.** The watcher lives in `app` and runs at the
top of `beginFrame`; the swapping lives in `asset.Registry`. Six things worth carrying
forward, recorded in `assets.md`'s third Resolution section:

* **Nothing recompiles at runtime.** §6 said "recompile the changed package"; `fpack`
  compiles and the engine *reloads*. Putting a content compiler in the engine would ship one
  in every build to serve a development path, and what hot reload is worth is the process
  not dying — not who ran the compiler.
* **A reload builds a whole new content set and swaps it.** "A failed reload changes
  nothing" is not a check, it is a shape: a fresh schema registry, store and byte set are
  built to one side and only a complete one is ever swapped in. A package caught mid-save
  leaves the last thing that worked and the generation does not move.
* **The schema registry is rebuilt too**, which is what makes editing a schema work at all.
  Reusing it would refuse any schema changed without a version bump — correct, and
  intolerable in a development loop.
* **A handle survives a reload; anything derived from one does not.** §4's promise is exactly
  true of the handle and exactly false of a `Region` or a string borrowed from a package's
  bytes. So `app` publishes a **generation counter** and the sandbox re-derives from it —
  including copying its banner rather than borrowing it, because the freed-bytes case is
  real.
* **A file that turned to rubbish is complained about once.** The watcher stamps a source
  even when reloading it failed, so a half-written PNG does not produce the same complaint
  twice a second; the next real edit retries it.
* **`log.err` is for a failure with no other way to report itself.** Content problems have
  one — the reload does not happen, or `init` returns `ContentUnavailable` — so they log at
  `warn` with the severity in the text. The practical half: the Zig test runner counts an
  `err`-level log as a failed test, so a path that logs at `err` is a path no test can
  exercise. Making these testable found a double free and a leaked slice.

**Step 9 — package zero.** `content/core` exists and is compiled by `fpack` during the
build; `app` loads it and mounts it; the sandbox ships a package of its own and embeds
nothing. Seven things worth carrying forward:

* **The sample got its own package, rather than putting its sheet in `content/core`.**
  `content/core` is *engine* content — right now the debug font, which M6's overlay will
  want and which `render2d` must not ship (I5). A sprite sheet used by a sample is the
  sample's. `main.zig` already says the sandbox is the reference for what a game's entry
  point looks like, and a game has its own package; so it has one, loaded second, through
  the same call.
* **The engine consumes a load order and does not compute one.** `Config.content` is a list
  of packages in order and `Config.content_dir` says where they are. Discovery, dependency
  resolution and what a player has enabled are M7 (`content-schemas.md` §11), and answering
  any of it in a config struct would answer it in the wrong place.
* **The sandbox lost its runtime atlas, and that is the honest state.** It packed the
  sheet, the glyphs and a white patch into one atlas and drew them in 4 batches; assets
  arrive as standalone textures, so it now draws 5. Fixing that means either an
  atlas-aware loader or a texture-to-texture copy in the RHI, and both are policy decisions
  about what an asset *is* — `assets.md` §9's third open question territory. `render2d`'s
  atlas is unchanged and still covered by its own tests; the sample stopped using it.
* **A loader's owner needs a way to leave.** The registry unloads through its loaders, and
  the game owns the renderer that registered one — whose `deinit` runs *before* the
  engine's. `asset.Registry.unregisterLoader` hands everything a loader made back to it
  while it still exists. Step 8 declined to add it for want of a caller; step 9 produced
  one, which is the evidence the earlier note was waiting for.
* **`app` gained `data` and `asset`, and deliberately not `render2d`.** The engine owns the
  store and the asset registry; the *game* registers the texture loader. An engine that had
  to know what a texture is in order to own an asset registry would have the layering
  upside down.
* **Content failures are logged at `warn` and returned as errors.** The convention the asset
  registry already followed, and there is a second reason for it: the Zig test runner counts
  an `err`-level log as a failed test, so a failure path that logs at `err` is one no test
  can exercise. The three new `app` tests found a double free of the content directory on
  the failure path, which is precisely the kind of thing an untestable path keeps.
* **The mod path is demonstrable now, by hand.** `FOUNDRY_SANDBOX_PACKAGES=demo` appends a
  package. Compiling one with `fpack` into `zig-out/content/` and running it changed the
  sprite count from 4000 to 128 and replaced `foundry:fonts.debug` with an image at
  `whatever/i/like/glyphs.png` — a path mirroring nothing. Two thirds of M3's exit criteria,
  seen rather than declared.

**Step 8 — the asset registry.** `asset/registry.zig` plus `render2d/loader.zig`: content
id in, `AssetHandle` out, reference counted, with the loader that knows what a GPU texture
is registered upward at runtime. `loadImage` is gone. `engine/tests/` exists now, because
this is the first behaviour no single module can test on its own — `asset` is below
`render2d` and `render2d` is not granted `data`, so the seam between them is only reachable
from something standing above both. Seven things worth carrying forward, recorded in
`assets.md`'s second Resolution section:

* **`source` is location, never identity, and the design document now says so.** §2 called
  `source` meaningful "only to `fpack`" while §7 specified a `SourceMissing` error only a
  runtime file read can produce. The second is right: ADR-0021's promise is that *nothing
  can be looked up by path*, and `acquire` takes a `ContentId` with no other way in. Where
  a record says its own bytes live was never what the ADR was protecting.
* **A package's root is mounted on the registry, not carried by `data`.**
  `store.LoadedPackage.label` documents itself as diagnostics-only, and reusing it would
  have quietly made a diagnostic string load-bearing. `asset` still consumes a merged store
  and assembles nothing.
* **A loader's payload is one 64-bit word.** `render2d` returns a `TextureHandle`, which is
  a value; a `*anyopaque` payload would make every handle-producing loader box two `u32`s.
  `core.Handle` gained `bits`/`fromBits`, which is the packing the ABI already publishes.
* **`foundry:texture` is version 2, and version 1 content still loads.** `filter` and `wrap`
  arrived with the loader that reads them, appended with defaults. A package compiled when
  the schema had one field is read against the version it carries and filled from the
  newest schema's defaults — I8's additive versioning made real rather than asserted, and a
  test.
* **They are strings, because the type list is closed.** No enum type exists, so the domain
  is only knowable in the loader, whose enum tag names *are* the content spelling. An
  unrecognised value warns and falls back: answering a typo with a missing sprite is the
  least diagnosable outcome available.
* **§7's error table gained two rows.** `SourceRejected`, so a package trying to read
  outside itself is not filed under "not found"; `LoadFailed`, so a device refusing a
  texture does not tell a mod author their file is corrupt.
* **Eviction is a call nobody makes.** Zero references means evictable, not freed, exactly
  as §4 said. `evictUnused` is the mechanism and `assets.md` §9's open question — *when* —
  stays open, because answering it before there is a memory number to look at is guessing.
  A texture released between two levels that both use it stays resident and comes back
  without a decode.

**Step 7 — `tools/fpack`.** The first Foundry program that is not the engine: a plain
command-line tool (ADR-0011) that links `data`, `platform` and `asset`, walks a package
directory, and writes one `.fpk`. `zig build fpack -- --name foundry:core --out
zig-out/content/core.fpk content/core`. Five things worth carrying forward, recorded in
`assets.md`'s Resolution section:

* **The asset schemas live in `asset`, and the loaders stay above it.** `render2d` owns
  what a GPU texture is and will register the loader; the *record* — a source path — is
  not a GPU concept, and a content compiler must see it without linking a renderer. So
  `asset/schemas.zig` holds the schema and the extension table.
* **A derived asset record is `.fdt` text**, written into a buffer named `<derived>` and
  put through the same parser and checker as an authored one. `assets.md` §3 says a derived
  id is materialised "exactly as if it had been written by hand", and the cheapest way to
  be sure of that is for it to be. A collision with an authored record is then reported by
  the checker's existing message rather than by a second implementation of it.
* ~~**`foundry:texture` has one field.**~~ **Superseded by step 8**, which brought the
  loader that reads `filter` and `wrap` and so brought the fields: version 2, appended with
  defaults, and version 1 content still loads. This is what "arrive with the loader that
  reads them" was waiting for, not a reversal.
* **The package's name and version are arguments, not a manifest file.** Mod manifests are
  M7, and `data` consumes a load order rather than computing one.
* **Every listing is sorted and dot-prefixed names are skipped.** A filesystem's
  enumeration order is not a specification (I9): compiling the same directory twice
  produces identical bytes, and that is a test.

**Step 6 — packages and the store.** `store.zig`: packages added in an order supplied from
outside, records merged by content id with replace semantics, and provenance kept for every
one. Five things worth carrying forward, recorded in `content-schemas.md`'s fourth
Resolution section:

* **The store reads compiled packages and nothing else** — not a parse tree, not a checked
  `check.Package`. I3 says the base game loads through the path a mod uses; the strongest
  reading of that is that there is only one path. Hot reload will compile to bytes in
  memory and come back through the same call.
* **A package carries every schema its records use**, which reverses what step 5 concluded
  a day earlier. A record's block is laid out by field count and field types, so reading it
  against a schema that has since grown a field is not a stale read but a wrong one — and
  if the schema belongs to another package, nothing in the file said which version the
  bytes were shaped like. Now the file says. The registry was relaxed to match: an
  identical re-declaration changes nothing, an older one is accepted if it is a prefix of
  what is held, and only a genuine disagreement at one version is still refused.
* **A record sits where it was first defined.** A later package overriding it replaces the
  value behind the handle without moving it — the same choice the registry makes for an
  extended schema, and the same reason: everything holding the handle follows (I1).
* **Loading a package is all or nothing.** Every fault it can contain is found in a pass
  that merges nothing, and any of them leaves the store untouched. Half a mod's items is a
  worse outcome than none of them and a message naming the file.
* **The `.fpk` header carries the package's own name.** A package that can only state its
  id cannot be named in the answer to "who supplied this record?", which §8 promises is
  answerable.

**Step 5 — `.fpk`.** The runtime format, both halves, in `data` — so the round trip is a
pure function over byte buffers and every test of it is hermetic, the same property the
parser got for the same reason. Four things worth carrying forward, recorded in
`content-schemas.md`'s third Resolution section:

* **Two encodings, deliberately.** Schemas are self-describing and are decoded at load,
  because they have to become `Schema` values a registry can hold. Records are laid out by
  their schema at fixed offsets and are never decoded — read in place, with explicit
  little-endian loads, so nothing is copied and nothing is parsed. The temptation on the
  next field type will be to use the self-describing form for both; §5.3 is why not.
* **Every tag byte is spelled out rather than taken from a Zig declaration order**, the
  same rule `core/id.zig` follows in specifying FNV-1a by hand. Reordering a union in an
  editor must not be able to change what a byte in a shipped package means.
* ~~**A package carries the schemas it declares, not the ones it uses.**~~ **Reversed by
  step 6**, which needed a record's layout to be stated by the file it lives in. The
  registry rule this was working around was the thing that gave way.
* **The reader is tested by breaking packages, not by reading good ones.** A valid package
  is mutated one byte at a time, four thousand times: about five in eight still open, and
  every accessor on every one either reads a value or returns an error. A byte-for-byte
  random file is refused outright.

**Step 4 — checking.** `check.Package` holds records whose fields are an array indexed by
schema field index, with defaults filled at every level, so the name-to-index lookup happens
once per record and never again. Four things about it are worth carrying forward, all
recorded in `content-schemas.md`'s closing Resolution section:

* **The parse tree grew locations.** §4.5's own worked example is a type error with a caret
  under the offending value, and the parse tree could not produce one — it held a location
  per *record*, and by check time the source bytes belong to whoever answered the `@import`
  and may be gone. Record fields now carry a location for the name and one for the value,
  and a location carries the text of its line. The test for that error asserts the design
  document's example verbatim, line and caret included.
* **The typing rules and the walk that names them are different things.** `schema.checkValue`
  is still the only place that decides whether an integer fits an `f32`, but it can only say
  *that* a value is wrong, never *which* — so the recursive walk lives in the checker, where
  the names are. That is what turns "expects f32, found string" into "field `light.falloff`
  of schema `foundry:item` expects f32, found string", and `grid[1][1]` for a list of lists.
* **`@patch` and `@remove` parse and are then refused, loudly.** Their syntax is frozen
  either way and freezing it early is the point; their semantics are M3's deliberate
  omission. Quietly dropping a mod's patch would be the one genuinely bad answer — the mod
  would appear to load and would not work.
* **A record that fails is left out, and the pass keeps going.** Five records with three
  mistakes give three diagnostics and one surviving record, which is the test. A refused
  `@schema` no longer hides every mistake in the records under it either.

Three things worth knowing about how steps 1 to 3 came out:

* **The layering claim is now verified, not asserted.** Importing `platform` from `data`
  fails with *"no module named 'platform' available within module 'root'"*, checked by
  deliberately breaking it. And the predicted payoff is real: the import resolver is a
  callback, so the cycle, diamond and not-found tests run against a hash map, need no temp
  directory, and cannot be flaky.
* **The lexer validates nothing.** It classifies shape — a word is an identifier or a content
  id by whether it holds a colon — and `id.zig` answers whether it is *valid*. Uppercase,
  dots, colons and dashes are lexed *into* the word on purpose, so `Foundry:torch` reports
  "identifiers are lowercase" rather than a stray-character error pointing at the `F`, and
  every message about a malformed identifier comes from the one place that knows the rules.
* **Three things implementation forced**, all syntax, all recorded in `content-schemas.md`
  §4.7 rather than absorbed silently: a record's schema may be written bare and a content id
  may not; schema attributes are bracketed, because bare ones carried exactly the hazard
  ADR-0020 spent `@` to remove one level up; and a schema's version is the highest `since`
  on its fields rather than a declared number that can disagree with them.

**ADR-0020 — the authoring format is Foundry's own, `.fdt`.** Four candidates were weighed
against ADR-0006's recorded requirements, and three facts settled it. There is no permissive
Zig parser for TOML or KDL that rule 3 and ADR-0016 would let us adopt, so **we write the
parser either way** — which collapses the usual adopt-versus-build argument, since adopting
buys a maintained spec and editor highlighting, not saved work. **No candidate has imports**,
which ADR-0006 requires, so every adopted format gets extended until it is no longer that
format and its errors cite a spec that does not describe it. And **content is named records**,
which is the one shape a general-purpose format expresses worst. There is precedent too, and
it is loud: ADR-0018 wrote a PNG decoder rather than take a library, and `core/id.zig`
specifies FNV-1a in full rather than call `std` — both because a persisted format is a
compatibility contract. Content text is the most persisted thing in the engine.

Two syntactic choices in it are worth more than they look, and a future session should know
they are load-bearing rather than taste:

* **Content IDs are bare tokens, not strings** — `foundry:item.ash`, never `"foundry:item.ash"`.
  A reference is visibly a reference, so a typo fails at compile time instead of becoming a
  string that happens to be wrong; and `grep foundry:item.ash` finds every use across every
  package on disk, including in mods nobody has seen.
* **Directives are `@`-prefixed** — `@import`, `@schema`, `@patch`. Schema names come from
  mods (I6), so an unprefixed directive is a permanent hazard: some future release would have
  to choose between adding a keyword and breaking somebody's schema. One character buys that
  away forever. This deviates from the syntax sketch approved in the session — deliberately,
  and it is the cheapest irreversible decision in the format.

**ADR-0021 — an asset is a content record, and its identity is its content ID.** The
developer's framing is what settled it: a path is the default *way of obtaining* an ID, not
the *definition* of identity, and once a unique ID exists the path is not part of it. So
`source` is an ordinary field meaningful only to `fpack`; **`fpack` materialises every derived
ID into the compiled package**, which is the structural half — the runtime is never given the
chance to learn about paths, so it cannot come to depend on one.

Path-as-identity was refused for the same reason I2 refuses load-order indices: identity must
not be a consequence of where the bytes happen to sit. The concrete payoff is that
`content/core/` can be reorganised without breaking a mod, and a mod overriding
`foundry:texture.sprites` never has to mirror the base game's folders. The honest cost is
recorded in the ADR: a derived ID is only as stable as its path until someone writes it down,
and the ledger that would catch a rename is designed for and deliberately not built.

**`docs/design/content-schemas.md`** (560 lines) and **`docs/design/assets.md`** (272 lines)
are written, and `entity-storage.md` joined them at M4; the design README owes nothing.

Two things in them are worth carrying forward:

* **The layering caught a design decision before it was made.** `data` depends on `core`
  alone (ADR-0007), so it **cannot open a file**: the parser is handed bytes and resolves
  `@import` through a caller-supplied resolver callback. That was not designed for — it fell
  out of the layering table — and it makes the whole content pipeline a pure function:
  hermetically testable, trivially deterministic (I9), and safe on untrusted input without
  wondering what it might read. I7 earning its keep in a way that had nothing to do with
  preventing a bad import.
* **One principle now lives in three places without diverging.** `core/id.zig` refuses to
  normalise content IDs, because normalisation would be a second specification every mod tool
  must reimplement identically. So `data` refuses to *accept* anything that would need
  normalising — IDs are lowercase ASCII or they are not IDs — and asset ID derivation
  transforms nothing, offering a rename or an explicit ID instead of a `Panel-01` → `panel_01`
  rule somebody else would have to guess at.

**M2 is complete.** All six steps below are done: the clip-space contract is written down,
`asset` exists with the PNG decoder ADR-0018 called for, **`render2d` draws**, **the camera
moves**, **it has an atlas and words**, and **a frame has more than one space**. The sandbox
puts thousands of sprites on screen from a decoded PNG sheet, under a camera driven by
keyboard and mouse, surviving resize, with zero Metal validation messages and zero
null-backend violations on the same command stream. Clicking selects the topmost sprite
under the pointer, outlines it and labels it with its index, and the batcher's own numbers
sit in a screen-space panel that stays put while the camera moves.

**Everything the sample draws now comes out of one atlas** — sheet, glyphs and the white
patch the outline stretches — so the sprites, the outline and the text are **three batches
and three draw calls**, and all three breaks are blend-mode changes rather than texture
changes. Adding text cost no draw call at all. *True of M2. At M3 step 9 the sample's images
became content, which arrives as standalone textures, and it draws 5 batches; `render2d`'s
atlas is unchanged and still tested.*

346 tests pass under `-Drhi=null` and 354 under `-Drhi=metal`; all eight target/backend
combinations compile.

Measured on an M5, 600 frames per run: 4,000 and 20,000 sprites both hold vsync at 120Hz
(2 and 3 draw calls); 50,000 gives roughly 52fps and 100,000 roughly 25fps, at 5 and 8 draw
calls. Batching is plainly not the limit there. Whether the wall is fill-rate — 50,000
sprites of ~30 pixels on a 2560x1440 target is heavy overdraw — or submission cost is
**not measured, and so is not claimed**.

`docs/design/render2d.md` describes the whole subsystem — the submission model, coordinate
spaces, camera, sprite and vertex layout, batching and sort key, the per-slot buffer pool,
textures and atlases, the retirement queue, text, statistics and the intended M7 mod
surface. **All of it is now built** except the screen-space pass §11's statistics need, and
three places where implementation changed the design carry a *Resolution* note saying what
changed and why (§8's packer, §10's font, §11's counters).

**One thing in M2 has not been verified by a person:** the key and button *bindings*. That
WASD pans the right way, that dragging carries the world with the cursor, that the wheel
zooms toward the pointer — the maths under each is unit-tested with exact round-trip
properties, and picking is confirmed on screen, but which key means which direction can
only be judged by using it. (WASD became the player's at M5 step 7 and panning moved to the
arrows; the question survives with the keys renamed.)

Two decisions M2 forced were taken as ADRs rather than in code: **ADR-0018** (Foundry
decodes its own PNG) and **ADR-0019** (engine-owned shaders are embedded, content-owned
shaders are assets). A third — that `asset` arrives now, minimal, with no ID scheme — is
recorded below rather than as an ADR, because it changes sequencing rather than
architecture.

**M1 is complete and tagged `m1`.** Every ROADMAP item is done and the exit criterion is
met and seen, clause by clause. Nothing is half-built: the tree is green on both backends,
227 tests pass under `-Drhi=null` and 235 under `-Drhi=metal`, all eight target/backend
combinations compile, and the sandbox runs, resizes and exits cleanly. The resize path —
the last clause to close — needed a new platform capability, `setWindowSize`, and is now
confirmed against a real window under both Metal validation layers.

M0 is complete and tagged `m0`. It was re-audited after the outage that interrupted the
session finishing it — every commit builds from a clean worktree, a cold-cache rebuild
passes, the pinned SDL3 hash re-verifies, and layering, both conformance checks and the
Windows compile scoping were each re-confirmed by deliberately breaking them.

---

## Immediate next steps

**2026-09-27: 3D's decisions are made and recorded (ADR-0048 to ADR-0053).** M19's design is
written: `docs/design/render3d.md`, with ADR-0054 proposed. Its Linux assessment is "compile
only". **Steps 1 and 2 are done** on macOS. Step 1's one-file Windows run is owed until the SSH alias
follows the PC's new address. **Next is Step 3 only (Metal: multisampling, resolve and
readback), when asked.** Step 4 needs the PC reachable. Nothing else is owed before 3D. What remains open stays
open on purpose:
- `rhi.md`'s device recovery;
- a human's hour with the editor;
- a Linux release artifact, which nothing has asked for;
- GNOME's unexplained 20 ms pacing (`linux-desktop.md` §5).

The flaky Windows sleep test is repaired, and not yet rerun there. It now times the sleep on the
clock the sleep waits on.

*The rest of this section predates M18.*

**M16.5 is complete: Linux x64 headless and server runtime is proven (ADR-0046).** On the owner's
Ubuntu 24.04 x86_64 VM, the headless graph passed natively with the Mac's exact result: 87/87
steps and 1,668 of 1,669 tests. The Linux-built authority served the Windows window on home
broadband and the Mac on a phone hotspot:
- the owner's keys on the Mac showed on the PC with no lag;
- rejoins ran at p95 84–102 ms, and the three refusals held;
- ten minutes ran at p95 133 ms;
- the server used 17 MB of memory.

The C99 relay passed there too. No code changed. The Linux desktop is still M18's. The VM's
credentials are deleted and nothing listens; the owner deletes the VM.

The roadmap's remaining work:
- **M17**, public macOS release certification. It needs Developer ID credentials, Apple's
  notary service and a genuinely clean recipient Mac (ADR-0032). Its entry gate is a full
  review and polish pass over `main`. It is deliberately last.
- **The first game**, in its own repository (ADR-0017). It can begin whenever the owner says.
- **M18**, Linux runtime support: after the first game and before any 3D (ADR-0039).

Owner housekeeping left from M16 and M16.5:
- delete both cloud VMs (Windows and Linux);
- delete the now-useless home router forward.

After that, the temporary SSH key used for the VM can go.

Two small recorded items can be taken on the owner's word whenever they want them: the flaky
Windows sleep test (Known bugs), and a human sitting down with the editor for an hour — no
proof so far has a hand on the mouse, and no further replay will produce one.

The open questions stay open on purpose and must not be resolved opportunistically: publishing
keyboard state and a mod's scratch file (`public-abi.md`), `editor.md` §13's list, `rhi.md`'s
device recovery, and `mod-management.md` §14's.

M14's design is `docs/design/mod-management.md`, nine steps with their Resolutions. M13's is
`docs/design/vulkan.md`. Linux is M18's (ADR-0039), after the first game and before 3D.

Later Windows work follows M13's practice:
- Windowed runs on the Windows target go through a scheduled task in the owner's desktop session.
- Native builds there use at most two jobs at below-normal priority, because it is the owner's
  gaming PC.
- Over SSH, the loader ignores the layer filter, so each implicit layer is disabled by its own
  variable (AGENTS.md).
- Since M14, the PC builds from a worktree of the pushed tree, `src\Foundry-m14`, beside its old
  clone. Changes not yet pushed are copied over and checked by hash.

**M0 through M15 are complete, tagged and pushed.** Phase 3 is closed;
Phase 4 is under way. The completed M8/M7 checklists and subsequent M5/M6 material below are
historical.

**What remains is `docs/ROADMAP.md` Phase 4, "Hardening and reach", M16 and M17.** The
phase gathers work that was already recorded rather than inventing any, and `CLAUDE.md` §9's
postponed table names the milestone each decision belongs to. **The intent as of 2026-09-13 is
to work through them over the following two weeks**, in roadmap order unless a trigger moves
one: M13 and M16 are trigger-started and M17 is credential-gated, and M17 opens through a full
review of `main` rather than beginning on a schedule.

* ~~**M10 — Identity.**~~ **Done 2026-09-13**, tagged `m10`. One manual step is left and is
  not code: uploading `brand/social-preview.png` as the repository's social preview, which
  GitHub exposes through no API.
* ~~**M11 — Solid.**~~ **Done 2026-09-13**, tagged `m11`. All nine steps in
  `docs/design/hardening.md` repaired the carried correctness defects, made the remaining
  limits explicit and passed the final Metal/runtime/distribution gate.
* ~~**M12 — Parallel.**~~ **Done 2026-09-14**, tagged `m12`. All six steps in
  `docs/design/jobs-and-threading.md` are implemented. Split spans are measurably faster at
  50,000 sprites, every determinism test is unchanged, and a pool's cost to the calling thread's
  unsplit work is recorded as debt.
* **M13 — Portable.** **Complete, 2026-09-19, tagged `m13`**; Windows x64 only.
  Read `docs/design/vulkan.md` and ADR-0037/0038. **Vulkan was decided
  2026-09-13 in [ADR-0033](docs/adr/0033-vulkan-second-backend.md)**, covering Windows and
  Linux with one backend; D3D12 is not planned and Metal stays macOS's. Since ADR-0039
  (2026-09-18) M13 proves Windows only. With it: the shader
  cross-compiler decision, which Vulkan's SPIR-V-only input brings due, Vulkan's own binding
  convention now accepted in `rhi.md` §9, the implemented native window payloads, and non-Metal
  frame pacing. The largest milestone in the phase.
* ~~**M14 — Managed.**~~ **Done 2026-09-19**, tagged `m14`. All nine steps in
  `docs/design/mod-management.md`, with ADR-0040/0041: the mod set and profiles, migrations and
  merged writes, content themes and the game widget set, `FoundryApi_v3`, and the room's mod
  screen. The exit proof passed on macOS and on Windows.
* ~~**M15 — Editor.**~~ **Done 2026-09-21**, tagged `m15`. §9's oldest item, dated M6+;
  ADR-0011 and ADR-0025 already decided its shape as a re-host of the overlay's introspection.
  Designed 2026-09-19 in `docs/design/editor.md`, with ADR-0042/0043, accepted 2026-09-20. All
  nine steps done: source spans and splicing, the shared `author` compiler and workspaces,
  typed history, safe saves and isolated builds, `FoundryApi_v4`, the standalone host and
  header-only client, the editing workflow, the outside-the-tree proof on both desktop
  targets, and the close. The editor's client imports no engine module, so I4 is enforced by
  the build graph.
* **M16 — Connected.** Networking, trigger-started, carrying ADR-0013's bit-exact determinism
  question only if lockstep is chosen.
* **M17 — Released.** ADR-0032's deferred gate, and last in the phase on purpose: Developer ID
  signing, notarization, stapling and the quarantined launch on a genuinely clean recipient
  Mac, plus how far back macOS support reaches and crash collection beyond OS reports. **Its
  entry gate is a full review and polish pass over `main`** — the last theoretical checkpoint
  before the remaining ones become Gatekeeper, a stranger's Mac and people; what it finds is
  fixed before the milestone starts, not recorded as debt.
  `dist-developer-id` already performs the sequence; what is missing is operator credentials
  and an untouched Mac, not code. Until then Foundry has no verified public release and the
  ad-hoc zip is not one.
* **M18 — Native (Phase 5).** Linux x64 runtime support, moved out of M13 by ADR-0039. It is
  trigger-started once the first game, which targets macOS and Windows, is complete, and it
  comes before any 3D work. It owes a qualified Linux machine, the native test graph, separate
  X11 and Wayland runs of both samples, the icon, a RenderDoc capture and pacing.

Storefront-specific signing and a runtime container stay unplaced: both are triggered by a
decision nobody has made. The design documents' own open questions stay open by standing
instruction rather than being answered opportunistically.

~~1. Accept ADR-0026 and ADR-0027.~~ ~~2. Update `CLAUDE.md`.~~ ~~3. Write
`docs/design/public-abi.md`.~~ **All done 2026-09-07.** What is left is code, and
[`docs/design/public-abi.md`](docs/design/public-abi.md) §19 is the order:

~~1. **`mod`**~~ — **done 2026-09-07.** All three packages carry manifests, `fpack` reads name
   and version from them, `build.zig` lost its `id` column, and both samples' load order is
   computed rather than written by hand. 24 new tests.
~~2. **The type layer and `foundry.h`**~~ — **done 2026-09-07.** `engine/src/abi/` at L5,
   depending on `core` alone: results, strings, opaque handles, cursors, the frozen entry point,
   and a hand-written C99 header installed to `<prefix>/include/foundry.h`. The agreement is a C
   translation unit attached to the *module*, so it compiles on `zig build check` for every
   target, plus a Zig test that pushes four values through the boundary. 21 new tests.
~~3. **`abi`'s skeleton**~~ — **done 2026-09-07.** `Host` (generic over the engine's type),
   `get_api`, and `FoundryApi_v1` with sixty-three calls: log, ids, frame, profiler, memory,
   content, records, packages, schemas, assets. The validation discipline and both sweeps walk
   the table's fields, so a capability without a refusal path fails. 44 new tests.
~~4. **`scene` through the ABI**~~ — **done 2026-09-07.** A host lends its world, and the
   table appends twenty-four calls: component types and their metadata, entities, components,
   systems, queries, spawning, the schema-described read and the owner-scoped raw-byte path.
   Native callbacks live in host-owned stable slots. `scene` gained checked entity, type and
   query iteration; the internal forms keep asserting. The assertion audit found the one premise
   a mod can falsify — mutation while iterating — and nothing else. 35 new tests.
~~5. **The rest**~~ — **done 2026-09-09.** `render2d`, `ui`, `audio` and `physics2d` append
   forty-eight calls, taking the table to 135. Content-backed texture handles retain an asset
   reference and follow reloads, UI nesting and identity are guarded, audio queue refusal is
   observable, and collision queries preserve written/total counts and grid identity. 23 new
   tests, including a two-renderer reload integration test and deliberate C agreement breaks.
~~6. **Native loading**~~ — **done 2026-09-09.** Package-local dynamic libraries initialise
   in resolved order and shut down once in reverse order; every refusal path and the full
   lifecycle are covered by `engine/tests/mod_pipeline.zig`.
~~7. **The exit criterion**~~ — **done 2026-09-09.** `docs/modding/native-mods.md` was written
   by building its package and C99 library outside the tree, then verified through a separate
   host: content value 41 became component value 42 when its registered system ran.

**M7's handoff has been fulfilled by the M8 planning session.** ADR-0028/0029 and
`docs/design/scripting.md` are written; the current stop point is before implementation step 1.

---

**M5 is complete — four bullets and the exit criterion — and M6 is complete too.** The M6 steps
are below the M5 record.

1. ~~**Collision**, `tilemaps-and-collision.md` §15.~~ **Complete, all seven steps, 2026-09-06.**
   A player walks the sandbox's room and is stopped by its walls.
2. ~~**Sprite animation**, `sprite-animation.md` §10.~~ **Complete, all three steps,
   2026-09-06.** An animated sprite reloads onto the frame it was drawing, compared as the UVs
   a draw call would carry — the check that makes the integer-tick argument something the suite
   holds rather than something a document asserts.
3. ~~**Audio**, `audio.md` §13.~~ **Complete, all six steps, 2026-09-06.** The sandbox makes
   its footsteps, its thud and its ambience from `.wav`s in its own package, through a device
   the mixer opened on a thread Foundry did not create.

4. ~~**A small but genuinely playable sample.**~~ **Complete, 2026-09-06** — `samples/room`,
   a second sample that is a small game rather than a demonstration of one. The engine gained
   nothing for it.

**M5 is closed.** The exit criterion was met the only way it could be: `samples/room` was played
and judged to read as a place, and the mixer was listened to.

**M6 is open and its first document is finished.** ADR-0024 is accepted, `docs/design/ui.md` is
written, and **all six steps of its §16 are implemented**. The steps, each ending in something
that runs and something that is tested:

1. ~~**The kernel's spine.**~~ **Complete, 2026-09-06** — `engine/src/ui/`, seven files, **36
   tests and every one of them headless**. No renderer, no device, no window, no `app` change
   and nothing on screen, which was the point: a step 1 that had needed a device would have
   meant the layering was wrong. See `ui.md`'s Resolution section for what it settled and for
   the two things that document had said wrong.
2. ~~**Layout and the rest of the interaction model.**~~ **Complete, 2026-09-06** —
   `engine/src/ui/layout.zig` joins the seven, and **24 more headless tests**. Regions, panels,
   rows, capture, `clip_push`/`clip_pop`, `label`, `separator`, `spacer`, `checkbox`, and a
   `button` that places itself. Clip rectangles are intersected when they are pushed, so the
   walker hands each command straight to a scissor; `core.math.Rect.intersect` was added for it.
   Every unbalanced case — an extra `endRegion`, an extra `popClip`, a frame that ends with
   either open — is reported and survivable rather than asserted, because from M7 the caller may
   be a mod.
3. ~~**`render2d` gains `setClip` and `blankRegion`.**~~ **Complete, 2026-09-06** — ten more
   tests, and both samples deleted the white texture they had each written by hand. A clip is
   carried on the batcher's item rather than read at record time, because the sort moves sprites
   around and a clip resolved during recording would belong to whatever was submitted last —
   the same bug that put `view` on `Item`. The scissor is clamped to the viewport it is recorded
   in, which is a Metal validation error rather than a nicety.
4. ~~**The walker in `app`**, plus the `BitmapFont` → `FontMetrics` conversion and the drift
   test.~~ **Complete, 2026-09-06** — `engine/src/app/ui_draw.zig`, eleven more tests, and the
   sandbox's statistics are four labels in a panel with a working `follow player` checkbox
   under them. The conversion is `app.UiFont`, which pairs the font with its spacing so the
   kernel's metrics and the walker's draw calls cannot be given different numbers; the drift
   test compares the two measurement implementations **exactly** across 6,528 combinations.
   `app` gained `ui` and `render2d` in the build graph, which is the step's only layering
   change and one ADR-0007 always allowed.
5. ~~**The rest of the debug widget set.**~~ **Complete, 2026-09-06** — `slider`,
   `sliderInt`, `collapsingHeader`, `scrollRegion`, `textField` and `plot`, plus
   `engine/src/ui/state.zig` and twenty-three tests. The sandbox draws all of them: a
   frame-time plot over a ring the sample owns, a zoom slider over the value the wheel already
   changes, a collapsing detail section, and a second panel that is the log console's shape —
   a filter field over a scrolling list of the sample's key bindings.
6. ~~**`samples/room` checks capture.**~~ **Done, 2026-09-07** — the room opens a card over the
   live hall on tab (the walker's name, the volume, a way out), gained click-to-go so that
   there is something in the world the pointer competes for, and holds back what the card took.
   It found that `wantsKeyboard` reported focus rather than consumption, and that a panel
   closing itself mid-frame hands the click back to the game. `samples/sandbox` now describes
   its overlay before it simulates and gates its typed bindings too.

**§16 is finished, and `ui.md` with it.**

**The second M6 design document is written**: `docs/design/debug-overlay.md`, 2026-09-07 — the
overlay itself, and the introspection under it. `ui.md` §10 stopped short of it deliberately, and
waiting was right rather than merely tidy: its §11 answers `ui.md`'s open culling question with a
convention the *finished* widget set already supports, which could not have been written before
that set existed. **M6's fourth bullet — the introspection APIs — is where the milestone's lasting
value is**, not the widgets.

**What happens next, in order:**

1. **Accept or reject [ADR-0025](docs/adr/0025-debug-overlay-module.md).** It is `Proposed`. It
   adds `debug` to the layering graph above `app` and binds every introspection call added in
   this milestone to "shaped so the ABI could expose it". Both halves are cheap now and expensive
   later, and rule 10 says neither is decided silently.
2. Then `debug-overlay.md` §17, six steps, each ending in something that runs and something that
   is tested. **Steps 1 to 4 are done, 2026-09-07**: `core/profile.zig` (storage and
   arithmetic, holding no clock), `Engine.beginScope`/`profiler` and the seven engine spans;
   then `core.mem.Counted`, `Arena.highWater()` and the engine's memory registry; then the log
   ring and the sandbox's console over it; then the introspection calls themselves. **The rest
   is the `debug` module and its five panels, and `samples/room` adopting it — and step 5 is
   the first thing that depends on ADR-0025.**

   **Step 1's three findings**, all in the document's Resolution. The design named six engine
   spans and there are **seven** — on Metal the vsync wait is at *drawable acquisition* inside
   `Device.beginFrame`, not at present, so a profile built on the document's list would have
   shown the wait as time that vanished between frames. **The profiler perturbs a synthetic
   clock**: the null backend's advances per *reading*, which broke an existing loop test
   immediately (60 steps became 304), so clock readings are now shared where the frame already
   makes one, the test helper turns the profiler off, and a headless sandbox run does not get an
   observer that moves what it observes. And **a dropped span needs a stack sentinel** so its
   `close` does not close its parent — without it an 890µs span reports 10µs and nothing says
   why.

   **The first profile raised a suspicion and an optimised build killed it**, which is the
   clearest possible argument for the milestone. Debug: `render.prepare` is 63% of an 11.4ms
   frame. ReleaseFast: `render.prepare` is 1.07ms and `render.acquire` is 6.88ms of 8.43ms —
   the sandbox is **display-bound at about 120Hz with the CPU idle**, and the debug build's
   dominant cost was the debug build. The exit summary logs at `info` for exactly this reason:
   `core.log.compiled_level` drops `debug` in the build whose numbers are worth reading.

   **Step 2's findings**, also in the Resolution. **The engine does not wrap its own allocator**
   and the document was wrong to say it would: a wrapper made inside `init` arrives after the
   engine struct has already allocated through the raw one, so the frees on the way down
   subtract bytes the counter never added. Counting the engine is one line at the *call site* —
   `Engine.init(engine_memory.allocator(), ...)` — which counts every byte including the struct,
   and the test pins `live_bytes` back to **exactly zero** after `deinit`. **Counting revealed
   which allocator a shared container belongs to**: the sandbox was passing its own allocator
   into `engine.assets.*`, which grows engine-owned containers, so bytes were allocated under
   `sample` and freed under `engine` — harmless for memory, wrong for the report, and invisible
   until something counted. And the report explained a **thirteen-fold** difference between two
   builds on its first run: engine memory is 5,534 KiB headless against 401 KiB on Metal,
   because the null RHI backend keeps real CPU storage for every buffer, while the sample's
   1,356 KiB is identical in both — which is the cross-check that the attribution is right
   rather than merely plausible.

   **Step 3's findings**, also in the Resolution. §6.1 contradicted §6.3 — a ring filtered by
   the terminal's level goes quiet exactly when somebody quietens the terminal — so `logFn` now
   decides its two destinations independently, and the section is corrected. The ring is
   **statically sized** because an ambient thing has no owner to hand it an allocator, and it is
   guarded by a **spin lock** because `std.Io.Mutex` needs an `Io` and `logFn` is the one place
   in Foundry with no instance to ask; contention is essentially zero, and a job system's
   workers are what would change that. **Two bugs**, both found by a test that then had to be
   made stricter: the "keep nothing" sentinel is `0xff` and severity is ordered
   most-severe-first, so capture-off captured *everything*; and `reserve`'s empty-ring branch
   returned offset zero **without advancing the head**, so every line landed at zero and older
   records quietly read the newest one's bytes — a test checking each line's *shape* still
   passed, and it now parses each line's own index and asserts they are consecutive.

   Two connections worth keeping. The console is **§11's windowing convention's first user** —
   a thousand lines in the ring, six on screen, two `spacer`s for the rest — and it gave step
   2's instrument its first reading: the frame arena's high-water mark was zero because nothing
   called `frameAllocator()`, and is now 396 bytes headless and 696 windowed. The panel also
   kept its contents by losing its copy of them: it listed the sample's key bindings from a
   hardcoded array, and now lists them because `main` logs them at startup and the console
   reads the ring.

   **Step 4's findings**, also in the Resolution. Two of the five names collided with the field
   they enumerate — `World.entities` and `data.Registry.schemas` are where those things live —
   so they are `liveEntities()` and `all()`, both of which are better names anyway. **A green
   `zig build check` covered code that could not compile**: `describeComponent` read
   `self.limits.max_list_elements`, which `scene.Limits` does not have, and Zig analysed the
   body only once a test called it — the lazy-analysis hazard already in the notes below, met
   from the other direction, and the only defence is a test that calls the thing. Three calls
   became `*const World` on the way through, so "everything introspection does is a read" is a
   claim the compiler holds rather than a sentence in a document. `data.Registry.Entry` carries
   **no name**, because a schema knows its id and not its spelling — the spelling lives in the
   packages that carry it, which a schema browser has to go and ask. And the asset listing made
   **reference counts visible for the first time**: zero means evictable, not freed, and until
   now nobody could see that state.
3. **Step 6 is also the exit criterion**, and it has a target already: diagnose the overlay's own
   batch cost *with* the overlay, and settle whether panel rectangles and glyphs coming from two
   different textures is what inflates it. A milestone about diagnosing a performance problem
   should close on one that was written down and never understood, rather than on a synthetic
   case.

**The two things `ui.md` asks a future session not to quietly undo**, both of which look like
harmless simplifications:

* **Identity and display text are separate parameters** (§3). Every immediate-mode UI in
  existence derives the id from the label, and it is the right trade for a debug tool that is
  never translated. Foundry's game UI is translated content, and deriving ids from on-screen
  strings resets every scroll position and focus the moment the language changes — a bug that
  appears only in the language nobody tests, and is unfixable later without touching every call
  site. The debug widget set may offer a label-derived helper; **the kernel must not.**
* **A UI id is not a `ContentId`** (§3). Both are 64-bit FNV values and the resemblance is a
  trap. One is frozen, reaches compiled packages and save files, and `core/id.zig` says so; the
  other is runtime-only and free to change whenever a layout does. `ui` uses a seeded variant of
  its own rather than calling `core.id.fnv1a64`, because sharing the function would invite
  sharing the guarantees.

**One other §9 decision has come due and should not drift silently: the job system / threading
model, dated "Post-M5".** M5 is now past, and the audio sequence already put a second thread in
the project without one. It should be re-dated deliberately rather than left to rot, and it
should *not* be folded into M6 — a profiler wants timings, not concurrency.

**Both of the gaps that needed a person are now closed, and how the second one was closed is
worth keeping.**

The first was the exit criterion: `samples/room` was played and judged. The second was that the
mixer had never been *heard* — the callback counts, the sample counts and the bit-exact tests
all said the right numbers reached the device, and nobody had listened.

**The null device is stepped, so the mixer's output can be written to a file.**
`null_backend.Platform.stepAudio` returns the samples the callback wrote, for exactly the
frames asked for, on the calling thread — so a harness can drive a scripted arrangement,
collect the blocks and emit a WAV, deterministically, **on a machine with no audio hardware at
all**. That was done once with a throwaway test (removed before commit) and it produced twelve
seconds: ambience swept across, footsteps panned by the walk, three lamps catching at different
positions, a wall, then the door. Peak −10.1 dBFS, zero clipped frames, stereo energy moving
L 1252 / R 113 → L 303 / R 1219 monotonically, the door dead centre at L=R, and exact silence
after the last voice ended.

The numbers are what a test can hold; **what the listening added was that nothing clicks and
the resampled footstep sounds like a footstep**, which no assertion reaches. Making the harness
permanent — a `scripts/` entry or a build step that renders a mix — is a small job nobody has
done, and it is the difference between this check being repeatable and it having happened once.

**Four things carried forward, and none of them is a bug:**

* The key and button *bindings*, carried from M2 and still needing a person to judge them —
  that dragging carries the world with the cursor, and that the wheel zooms toward the
  pointer. Half of this closed itself at step 7: WASD no longer pans at all, it drives the
  player, and panning moved to the arrows. Whether *that* feels right is the remaining
  question, and it is the same kind of question.
* **Shaders are not assets**, which was an M3 roadmap item and was deliberately not built.
  Engine-owned shaders stay embedded (ADR-0019), so the only case is a *content-owned*
  shader, and nothing can reference one until there is a material system. Building an asset
  kind with per-backend variant selection (ADR-0015) for no consumer is the hypothetical
  requirement rule 7 warns about. Due with the material system, or the first time a sample
  wants its own shader. Adding it is a schema and a runtime-registered loader; nothing has
  to be reshaped.
* ~~**Nothing is pushed.**~~ **Pushed 2026-09-06**, thirteen commits, with the `m5` tag —
  M2 through M5's work reaching `origin/main` in one go. The repository had been four
  milestones ahead of its remote.
* The GitHub repository description still says the engine implementation has not started,
  which four complete milestones have made false. Outward-facing, so it is the user's call.

**M4 — World: "it has entities"** is complete. Its design was written first
(`docs/design/entity-storage.md` §15), and these were its six steps, each of which left the
tree green and the sandbox runnable:

1. ~~**The module, entities, and the type registry.**~~ **Done, 2026-09-05.** `scene` in the
   build graph with `core` and `data`; `Entity`; `World` with entity create/destroy;
   `ComponentTypeInfo` and registration, with every check the design's §6 asks for. Layering
   confirmed by breaking it, as `data`'s was — and, as with `data`, only once something
   *references* the illegal import, because Zig analyses top-level declarations lazily. Two
   things changed from the design and are recorded in its Resolution: a component type is a
   handle rather than an index, and a zero-size component is legal and means a marker.
2. ~~**Type-erased storage.**~~ **Done, 2026-09-05.** `store.zig`: sparse by entity index,
   dense owners and dense bytes, swap-removal, `construct` and `destruct` including on
   teardown, and markers. `World` gained `addComponent`, `getComponent`, `hasComponent`,
   `removeComponent`, and a `destroy` that clears every store before freeing the slot — so a
   `destruct` running there can still look the entity up. Tested against a component type
   built by hand, so the storage is proven before the `comptime` sugar exists to hide it.
3. ~~**The `comptime` wrapper.**~~ **Done, 2026-09-05.** `derive.zig`. Two things the design
   did not have right: an asset reference in a component is a `core.ContentId` and never an
   `AssetHandle` — a handle carries no content id, so serializing one would need the asset
   registry `scene` deliberately does not have — and `deserialize` does not take a schema,
   because the `Fields` it is given already carries the one it was read against. Fields match
   by **position**, since a schema may only append; that plus a generated `construct` is the
   whole of I8's forward compatibility for components.
4. ~~**Queries.**~~ **Done, 2026-09-05.** `query.zig`, `World.query` and `World.queryOf`. The
   order decision is tested by being reversed: the same two components named in both orders
   yield the same set in different orders, which is what "a property of the query as written"
   means and what driving from the smallest store would have hidden. A `Query` holds its types
   by value — borrowing made the typed wrapper self-referential — and the stores slice it
   borrows is stable because §6 refuses to register a type once a world has entities.
5. ~~**Systems, and the sandbox gets a world.**~~ **Done, 2026-09-05.** `system.zig`, and the
   sandbox converted. The interface survived its first non-test consumer with one correction:
   **a world cannot borrow the engine's schema registry**, because hot reload builds a whole
   new one and swaps it, so the sample owns the registry its world borrows. Step 6 has to
   answer the other half of that — content defining component instances is checked against the
   *content* registry, which must therefore learn the component schemas, the way
   `asset.schemas.registerAll` already teaches it the asset ones.
6. ~~**Content and saves.**~~ **Done, 2026-09-05.** `foundry:entity` and `foundry:scene`,
   `fpack` registering them, `World.spawn`/`spawnScene` — all-or-nothing, and refusing a
   package whose schema disagrees with the registered one about a field they share. Then the
   save: `serialize` beside `deserialize` in the wrapper, `.fsav` with §9's trust rules,
   `World.save`/`load`/`clear`, and the `data` factoring — which turned out to be two things
   rather than one, since a save carries schemas for exactly the reason a package does.
   `core.HandlePool` also had to learn `slotAt`, `freeSlots` and `restore`, because forcing a
   slot to a particular generation through the public interface would take 2^32 calls.

**What M5 opens with.** Two `CLAUDE.md` §9 decisions come due — physics (own vs. ported) and
audio (own mixer vs. library) — and both need an ADR before code, the way ADR-0020 and
ADR-0021 preceded `data`. M5's design document comes first either way, and the two open
questions `entity-storage.md` §13 expects M5 to force are worth reading before it is written:
per-instance overrides in a scene (`@patch`, frozen in syntax and unimplemented) and spatial
queries, which arrive with the tilemap and collision because that is where there is something
to accelerate.

**What M4 must not quietly break.** I6 above all: component types and systems are
runtime-registered, and the `comptime` wrapper *produces* registration data rather than
becoming a second registration path. A future session could undo ADR-0010 by accident simply
by making the ergonomic path the only one. Also §5's iteration rule — driving a query from
the smallest store is the faster and more conventional choice, and it is rejected on purpose
(I9), so switching to it is reversing a decision rather than finding an oversight.

**What M4 took from `data`, and left behind:** the field-block layout and the schema encoding
are now their own types — `BlockWriter`, `Block`, `Blocks`, `SchemaWriter`, `SchemaDecoder` —
and `.fpk` is a container around them rather than their owner. `Fields` and `List` hold a
`Blocks` instead of a `*fpk.Reader`, so the reading code cannot tell a save from a package.
That is what stops the two formats drifting apart, and it is worth more than the writer-side
sharing §15 originally asked for, because the save now inherits `.fpk`'s mutate-one-byte
discipline rather than needing its own.

**M3, for reference.** Ten steps, ordered so each left the tree green and the sandbox
runnable, and so nothing was a rewrite of the one before.

1. ~~**`data` (L1), and identity.**~~ **Done, 2026-09-04.** The module, the `namespace:name`
   validator, `SchemaId` as a type distinct from `ContentId` over the same hash, and the
   runtime schema registry. Layering confirmed by breaking it: importing `platform` from
   `data` fails with "no module named 'platform' available within module 'root'".
2. ~~**The `.fdt` lexer and parser.**~~ **Done, 2026-09-04.** Grammar per §4, the resolver
   callback for `@import` with cycle, diamond and depth handling, the `Limits` struct, and
   recovery to the next top-level item. Every test is hermetic — the import tests use a
   resolver over a hash map and touch no disk.
3. ~~**Diagnostics.**~~ **Done, 2026-09-04.** File, line, column, span, the source line and
   a caret under it, with a cap that counts what it swallows. Errors are collected, not
   returned: four records with three mistakes produce three errors, which is the test.
4. ~~**Values and validation.**~~ **Done, 2026-09-04.** `check.zig`: schemas registered,
   every record checked against the one it names, defaults filled at every level, and the
   result laid out by schema field index. `schema.checkValue` still owns the leaf rules, so
   the parser, the registry and `fpack` cannot come to disagree about them; the walk that
   names *which* value is wrong lives in the checker, where the field names are.
5. ~~**`.fpk`, writer and reader.**~~ **Done, 2026-09-04.** `fpk.zig`, both halves. The
   reader validates the header, the sections, the tables and every string in them at open,
   and re-checks everything it reads out of a record block, because a block's shape depends
   on a schema the file need not agree with. A random file is a test, and so is a valid
   package with one byte changed.
6. ~~**Packages and the store.**~~ **Done, 2026-09-04.** `store.zig`: ordered merge,
   replace semantics, provenance, and both documented iteration orders (§6) — packages in
   the order given, records at the position where they were first defined. Loading is all
   or nothing, a package carries every schema its records use, and each record is read
   against the copy its own package shipped rather than the registry's newer one.
7. ~~**`tools/fpack`.**~~ **Done, 2026-09-04.** Walks a package directory in sorted order,
   parses and checks every `.fdt` in it, derives asset ids per `assets.md` §3 as records
   that go through the same parser and checker as authored ones, reports collisions naming
   both files, and emits a `.fpk`. Its `@import` resolver is the first real one: relative
   to the importing file, textually normalised, and unable to climb out of the package.
8. ~~**`asset` gains its registry.**~~ **Done, 2026-09-05.** `registry.zig`: content id in,
   reference-counted handle out, loaders registered at runtime, and `render2d/loader.zig`
   registering the one that knows what a GPU texture is from above. `foundry:texture` went
   to version 2 with the `filter` and `wrap` the loader reads, and version 1 content still
   loads. `loadImage` is gone. `engine/tests/` exists, holding the first test that needs to
   stand above two modules at once.
9. ~~**`content/core` becomes package zero (I3).**~~ **Done, 2026-09-05.** `content/core`
   holds the debug font; the sandbox ships `samples/sandbox/content/` with its sheet and its
   settings; `build.zig` compiles both with `fpack` and installs them under
   `<prefix>/content`; `app` loads them in the order it is given and mounts each one's
   files. The sample embeds nothing and names no path. The sheet and font were expected to
   move into `content/core` together — the sheet went to the sample's own package instead,
   because a sample is the reference for what a game looks like and a game's content is
   its own.
10. ~~**Hot reload, and `docs/modding/` begins.**~~ **Done, 2026-09-05.** Stamps on every
    package file and every loaded asset source, checked at the top of `beginFrame`; packages
    reload by building a whole new content set and swapping it, assets reload behind their
    handles, and a failed reload changes nothing. `docs/modding/README.md` and
    `content-mods.md`, the second verified by following it verbatim.

**The exit criteria** are the sandbox's content living entirely in data, a second package
placed after it overriding a value visibly, and editing a content file live-updating the
running program. The third is the one that will be tempting to declare rather than see.

**What M3 must not quietly break:** I3 above all — there is no privileged loading path, and
`content/core` going through the same code a mod does is the only durable proof of it. Also
ADR-0019, which a future session could undo by accident: the sprite shader stays embedded in
the binary, because it is the other half of a contract with the batcher's vertex layout.
Moving it into the content system "for consistency" would be undoing a decision, not finding
an oversight.

**M2, for reference** — each step left the tree green and the sandbox runnable, and none was
a rewrite of the one before.

1. ~~**`core.math` grows what a camera needs.**~~ **Done differently, 2026-09-04.** The
   projection did *not* go into `core.math`, which opens by promising it "does not know
   which way is up" — `core` is L0 with consumers that are not renderers, and a matrix
   baking in one clip space would be a landmine for all of them. What was actually missing
   was the **convention**, which `core/math.zig` had said since M0 was "owed in
   `docs/design/rhi.md`" and which M1 shipped without writing. That debt is now paid:
   rhi.md §9 states it and `rhi.clip_space` expresses it. `render2d` will build its own
   projection and read the convention rather than hardcode it.
2. ~~**`asset` (L2), minimal.**~~ **Done, 2026-09-04.** `Image` (always RGBA8, straight
   alpha, sRGB-encoded), the PNG decoder, and `loadImage`. No cache yet: one with no
   consumer would be speculative, and it costs nothing to add when `render2d` gives it a
   reason. 16 tests, including fixtures generated by an implementation sharing no code with
   the decoder, and truncation checked at every prefix length.
3. ~~**`render2d` (L3), the batcher.**~~ **Done, 2026-09-04.** Sprite submission, the sort
   key, the per-slot buffer pool, both memory paths, the engine sprite shader, the texture
   pool with its retirement queue, and `app.Engine.renderFrame` owning the frame.
4. ~~**Camera input.**~~ **Done, 2026-09-04.** `Camera2D.panByScreen` and
   `Camera2D.zoomAround` in `render2d`; the bindings in the sandbox, because which key pans
   is input policy and `render2d` cannot import `platform` anyway. `sprite.containsPoint`
   answers what was clicked, and the sandbox scans its own sprites — the renderer retains no
   list to search. Confirmed on screen: the selection outline appears around the sprite under
   the pick point, rotated with it.
5. ~~**Atlas, then text.**~~ **Done, 2026-09-04.** `atlas.Packer` and `Region` in
   `render2d`, `text.BitmapFont` and `text.Layout` over a `Region` so a font in an atlas
   and a font on its own texture are the same thing, and `Renderer.drawText`. The RHI
   gained `dst_origin` on a buffer-to-texture copy, without which packing one sprite means
   re-uploading the whole atlas. The sandbox packs its sheet, its font and its white patch
   into one 512-pixel atlas and draws both world-space and screen-constant text.
6. ~~**Frame statistics on screen.**~~ **Done, 2026-09-04.** It needed a second space, and
   the answer was **views** rather than the screen/world flag the question suggested: a
   per-frame table with `world` and `screen` always present and `addView` for anything
   else. The sandbox's panel is `setView(.screen)` and then ordinary draws, converting no
   coordinates at all.

---

## Known bugs and technical debt

**M11 disposition, 2026-09-13:** this section contains no known correctness defect. Steps 1–8
closed the stale Metal-test, resource-retirement, texture-reload, usage, frame-outcome,
UI-batching, log-time and file-kind entries; `docs/design/hardening.md` records the executable
evidence. A person had already listened to the mixer when M5 closed at `c8ecbb8`. Real-window
resize remains closed since 2026-09-04, and ADR-0019 remains the settled shader-ownership rule.

* **Vulkan is proven on one machine per OS** (M13, 2026-09-19; M18, 2026-09-27). On Windows
  and Linux alike, the machine has one Intel Arc A750, one 60 Hz display at scale 1.00 and
  Latin keys. Linux ran Mesa ANV under Xorg, sway and GNOME (`vulkan.md`, Step 9;
  `linux-desktop.md` §5). There is no NVIDIA, AMD, HiDPI or multi-monitor evidence.
  - Device and surface loss are sticky on every backend; recovery is `rhi.md`'s open
    question 6.
  - Pacing a skipped frame is the game's (`app-and-frame-loop.md` §2). A minimised sample still
    spends about a quarter of a core on its own frames' work, and a minimised Metal window's
    pacing is unmeasured.

  These are explicit platform limits, not portability claims.
* **No person has driven the editor by hand through a whole package** (M15, 2026-09-21). Every
  workflow proof, on macOS/Metal and on Windows/Vulkan, replayed a recorded action plan into
  the real widgets through the real `ui.Context`. That exercises the input path, the widgets
  and the commands behind them; it says nothing about whether a newcomer finds the controls,
  and no further replay will. Its trigger is somebody sitting down with it for an hour.
  `editor.md` §13 and `docs/modding/editor.md` say the same thing where an author will see it.
* **Platform input and change notification are deliberately incomplete.** There is no gamepad
  support, OS file-notification API or IME preedit/control, and text input remains enabled for
  a window's lifetime. Hot reload is implemented by polling package files; no documentation or
  capability claim should call that OS file watching.
* **Audio-device replacement is unsupported.** If a device disappears, Foundry currently
  inherits SDL3's behavior and neither reports a device-change event nor reopens the mixer.
  The listened render and real callback prove the present device path, not hot unplug policy.
* **Several simple implementations have measured revisit triggers.** Subsystem lifecycle uses
  explicit fields; handle-pool iteration visits sparse slots; M4's sparse-set entity storage is
  its first implementation; and the first content authoring syntax may need replacing at real
  content scale. Change them only when ordering, iteration or authoring measurements justify
  it, retaining stable identity and deterministic iteration.
* **Xcode GPU-frame-capture usability remains unverified.** Metal API/capture prerequisites and
  real rendering are clean, and local tooling exposes Metal trace instruments, but no GPU frame
  capture was created and opened in Xcode. Likewise, this environment could not drive another
  process's minimise/restore control without accessibility authority. Neither observation is
  represented as completed evidence; deterministic frame-outcome tests and real resize remain
  the current proof.
* **A worker pool slows the calling thread's unsplit work.** M12's paired sweep on the
  50,000-sprite sandbox found `render.plan` and `submit`, which do not split, 15–30% slower beside
  a pool of any size than in serial runs taken immediately before. At the default of nine workers
  the split spans save more than that, so the calling thread's per-frame CPU is still about 5%
  lower — much less than the split spans alone suggest. The sandbox's own content showed no such
  slowdown. The cause is not isolated; a thread resuming on a slower core after parking at a join
  is the leading candidate. Revisit with thread QoS, or by reopening Step 2's decision not to
  spin, when a real workload is measured paying for it (`jobs-and-threading.md` §9 and its Step 6
  Resolution).
* **Toolchain compatibility is a maintenance obligation.** SDL3 arrives through a third-party
  build script that must be rechecked at each deliberate Zig upgrade. The milestone retains
  pinned Zig 0.16.0 and does not manufacture an upgrade to test that future event.
  - Since M14, the SDL3 and Vulkan `@cImport`s also `@cUndef("_FORTIFY_SOURCE")`. Zig 0.16.0
    cannot translate the fortified wrappers MinGW declares in optimized builds (`vulkan.md`, the
    M14 note). Remove the workaround when an upgraded Zig can, and keep the ReleaseSafe Windows
    check passing.
* **One platform test was flaky on Windows; repaired 2026-09-27, not yet rerun there** (found
  2026-09-19, M14 Step 9). It now times the sleep on the monotonic clock the sleep waits on,
  as the monotonic-clock test beside it always did. The history: `os.zig`'s "sleeping
  advances real time and refuses nonsense" failed once on the Windows PC, between two runs that
  passed: a 5 ms sleep measured shorter than 5 ms. The test times a sleep on the monotonic clock
  by reading the wall clock, and Windows' timed wait follows neither clock. `os.sleep` promises
  only an approximation, and nothing depends on its duration, so this is a test defect, not an
  engine one. The repair did not loosen it: the same bound, asserted on the right clock.

---

## Important decisions made recently

**M5 (2026-09-05), the two decisions `CLAUDE.md` §9 had been holding since M0:**

* **ADR-0022 — own 2D collision, scoped to collision rather than dynamics.** The deciding
  argument was **I9, not licensing**. Box2D v3 and Chipmunk2D are both MIT and both permitted
  by ADR-0016; what ruled them out is that a solver's contact-resolution order changes its
  answers, is an implementation detail it is free to change between versions, and I9 needs that
  order documented and stable — so resting on one means auditing someone else's solver as
  carefully as writing our own. Second argument: a tile game needs a swept box against static
  geometry with a sliding response, and mass, inertia, restitution, friction and joints are
  most of what a rigid-body engine *is*. `physics2d` is **L1 on `core` alone**, holds no time
  and no velocity, and integrates nothing.
* **ADR-0023 — own mixer, own WAV decoding.** `platform` already owned the audio device
  (§4.3), so the device was never the question. SDL3_mixer would leak SDL past `platform` — a
  §10 non-negotiable — and its channel/music model would become the shape of Foundry's audio
  API at a boundary games and mods see. miniaudio is device + decode + mix as one stack and
  would displace `platform`'s charter; taking a third of it is the worst version of the trade.
  WAV decoding sits beside PNG in `asset` on ADR-0018's reasoning. The **null device is
  stepped, not threaded**, which is the whole reason the mixer can have real tests.
* **The sample is top-down tile movement** — the user's call, and the thing that puts gravity,
  slopes, jump tuning and one-way platforms out of M5's scope rather than merely unbuilt.
* **M5 adds no engine-owned component types.** A `foundry:collider` invented now is a name
  every mod is stuck with from M7, chosen before any game has said what belongs on one. The
  sample defines its own, exactly as it already defines `transform` and `sprite`. The standard
  vocabulary is M7's decision, made when the ABI freezes it.

**Audio (2026-09-06), decided while implementing and recorded in `audio.md`'s four Resolution
sections rather than as ADRs, because each is an implementation choice inside a decision
ADR-0023 already made:**

* **A dropped `play` is an error; every other dropped command is only counted.** The design
  said a full ring drops and counts, which is right for a `set_gain` and catastrophic for a
  `play`: the slot is already claimed and the retirement that frees it can only come from a
  voice that started. So `play` undoes its claim and returns `CommandQueueFull`.
* **The retirement ring is sized to the voice count**, which turns "a dropped retirement would
  strand a slot forever" from a risk into an impossibility — a voice retires at most once and
  cannot play again until `update` returns its slot. The push therefore asserts rather than
  ignoring its result.
* **The SDL3 backend takes the device's sample rate and gives back the requested channel
  count.** Foundry resamples in the voice anyway, so adopting the hardware rate removes SDL's
  resampler; a mixer that had to understand 5.1 to be heard on a 5.1 machine would be the
  worse trade in the other direction.
* **`Mixer.shutdown` exists because teardown wants two opposite orders** — the loader must go
  before `deinit`, and the mixer's asset references must come back before the loader goes.
  `deinit` does not call it, so `deinit` stays safe after the registry has already gone.
* **The sample names sound ids and no gains**, deliberately, so that `audio.md`'s open
  question 2 — buses and category sliders — is not answered by accident.
* **The mixer opens the audio device**, which ADR-0023 left implicit. The device cannot be
  opened before a callback exists and the callback is the mixer's, so `Mixer.init` opens it and
  `deinit` closes it. The consequence is the useful part: **`app` gains no dependency on
  `audio`** and keeps the same shape it already has with `render2d`, where it owns the
  `rhi.Device` and the game owns the `Renderer`.
* **Audio's real-time discipline is a design property, not a rule to remember.** Everything
  that can fail was moved to the game thread — `play` acquires the asset, claims the voice and
  returns the error — so the callback has nothing left to report and no reason to reach for an
  allocation, a lock or a log. ADR-0023 named the permanent cost; this is what reduces it.
* **A non-finite sample in a float WAV refuses the whole file.** Stricter than the texture
  path, which prefers a wrong-looking sprite to a missing one, and deliberately asymmetric: a
  NaN entering the mixer propagates through the accumulator and silences *everything* for the
  rest of the session, which is the least diagnosable failure available.
* **Animation state is an integer tick count, and the component stores a frame index rather
  than a `Region`.** The first because a float accumulator drifts, does not survive a save, and
  makes "which frame at tick 700?" only nearly answerable; the second because a `Region`
  carries a `TextureHandle` and a component is serialized — the rule ADR-0021 and
  `entity-storage.md` §8 already set for textures, applied unchanged.

**M4 (2026-09-05), the decisions building it forced:**

* **A save is its own format, not a package.** `.fsav`, with its own magic and its version in
  a field. Reusing `.fpk` would require giving every entity a content ID, and a generated
  `save:entity.00417` is an identity derived from position — the precise anti-pattern I2
  exists to forbid. Content IDs name authored things; entities are not authored. What the two
  formats *do* share is everything below the container, which is the next entry.
* **The field-block layout and the schema encoding left `.fpk` and became their own types.**
  `BlockWriter`, `Block`, `Blocks`, `SchemaWriter`, `SchemaDecoder`. `Fields` and `List` hold
  a `Blocks` rather than a `*fpk.Reader`, so the reading code cannot tell a save from a
  package. The design asked only for the writer to be shared; sharing the *reader* turned out
  to matter more, because the save inherits `.fpk`'s mutate-one-byte discipline rather than
  needing a second one of its own.
* **A save carries every component type's full schema**, and a build whose component has
  gained a field reads an older file against the shape it was written with. Same guarantee a
  package gives, reached the same way — carry the schema, never assume the reader's (I8). A
  type the build does not know is **reported and skipped**, so a save made with a mod loaded
  opens without it.
* **`core.HandlePool` learned to be restored**, because nothing else could preserve entity
  identity: forcing a slot to a particular generation through `add` and `remove` would take
  2^32 calls. It is the one entry point in `core` whose input is not the pool's own, so it
  validates rather than asserts — and a save states each slot's occupancy *and* its free
  list, when either implies the other, precisely so the two can be cross-checked.
* **`serialize` is optional and its absence means "not saved".** A derived cache or a
  frame-local marker should not be in a save, and that is the type's decision rather than the
  format's. Both halves are required together: a type that writes and cannot read back would
  produce a file this build cannot open.

**M3, the decisions it came due on:**

* **Foundry gets its own authoring text format, `.fdt` (ADR-0020).** Not taste — three facts.
  There is no permissive Zig parser for TOML or KDL that rule 3 and ADR-0016 would let us
  adopt, so we write the parser either way and adopting buys a maintained spec and editor
  highlighting rather than saved work. No candidate has imports, which ADR-0006 requires, so
  every adopted format ends up extended past the point where it is still that format. And
  content is *named records*, the one shape a general-purpose format expresses worst. The
  precedent was already set twice: ADR-0018's PNG decoder and `core/id.zig`'s hand-specified
  FNV-1a, both because a persisted format is a compatibility contract. **The honest cost,
  recorded in the ADR: nobody's editor highlights `.fdt` until we ship a grammar**, and that
  is owed before `docs/modding/` can send anyone off to write content.
* **Content IDs are bare tokens in the text, not strings.** `foundry:item.ash`. A reference is
  visibly a reference, so a mistyped one fails at compile time instead of becoming a string
  that happens to be wrong, and `grep` finds every use across every package on disk. Making
  them strings later would silently convert a class of build error into a runtime lookup
  failure.
* **Directives are `@`-prefixed.** `@import`, `@schema`, `@patch` — so any bare leading token
  is a schema name. Schema names come from mods (I6), so an unprefixed directive is a
  permanent hazard: some future release would have to choose between adding a keyword and
  breaking somebody's schema. One character, and there will never be that release. **This
  deviates from the syntax sketch approved in the session**, deliberately and flagged.
* **An asset is a content record; a path derives an ID but never defines identity
  (ADR-0021).** The developer's framing settled it: the path is the default way of *obtaining*
  an ID, not the *definition* of one, and once a unique ID exists the path is not part of it.
  `fpack` materialises every derived ID into the compiled package, which is the structural
  half — the runtime never sees a path as identity, so it cannot come to depend on one.
  Refused for the same reason I2 refuses load-order indices: **identity must not be a
  consequence of where the bytes happen to sit.** The payoff is that `content/core/` can be
  reorganised without breaking a mod, and an override never mirrors somebody else's folders.
  The cost is that a derived ID is only as stable as its path until it is written down; the
  ledger that would catch a rename is designed for and not built.
* **Derivation transforms nothing.** `Panel-01.png` does not become `panel_01` — it is an
  error offering a rename or an explicit ID. Same principle `core/id.zig` states for hashing:
  a transformation is a second specification every external mod tool must reimplement
  identically, and any divergence produces IDs that differ invisibly. Refusing to transform
  means there is nothing to reimplement. That principle now holds in three places and has not
  diverged in any of them.
* **`data` cannot open a file, and that turned out to be the best thing about it.** ADR-0007
  gives L1 `data` only `core`, so the parser is handed bytes and resolves `@import` through a
  caller-supplied callback. Not designed for — it fell out of the layering table — and it
  makes the content pipeline a pure function: hermetically testable, trivially deterministic
  (I9), and safe on untrusted input without wondering what it might read. Worth remembering
  the next time the layering looks like it is in the way.
* **`render2d` registers the texture loader into `asset` from above.** *Built at step 8.* L2
  `asset` cannot know what a GPU texture is and does not need to; the payload it holds is one
  opaque word, freed by the module that made it. The dependency points down while the
  capability points up, which is what I6's runtime registration is for — a layering problem
  solved by the mechanism rather than by an exception. The one thing it costs is a teardown
  order the compiler cannot enforce: the registry unloads through its loaders, so it goes
  before the renderer, which goes before the device.
* **Merge semantics land incrementally, as ADR-0006 said they would.** M3 implements
  **replace**. `@patch` and `@remove` are specified in `content-schemas.md` §7 and land after,
  along with the schema-declared choice of whether a patched list replaces or appends —
  because "the loot table" and "the display name" want opposite answers and no global default
  is right for both.

**This session (M2, views and the readout):**

* **A frame has a table of views, not a screen/world flag.** The statistics readout needed a
  second space, and the smallest thing that answers *that* answers nothing after it: a
  parallax layer, a minimap, a split screen and a mod's overlay are all spaces and none of
  them is "screen". So the renderer holds a small per-frame table — `world` and `screen`
  always present, `addView` for the rest — and a draw is recorded against whichever is
  current. The alternative shapes were considered explicitly: a `space` field on `Sprite`
  would have to be copied onto `TextOptions` and every future draw struct while still
  carrying two values, and a second `begin`/`record` pair doubles a lifecycle that a game
  can forget half of.

* **The current view is renderer state, not a parameter.** It changes per screenful, not per
  sprite — a HUD is one `setView` and then a hundred draws — so paying for it in every draw
  struct is paying per sprite for something that changes per frame. It resets with `begin`,
  which is the only place it could go stale.

* **`view` leads the sort key.** A view is drawn entirely before the next, and `layer`
  orders *within* a view rather than across views. That is what makes a HUD a HUD: nothing
  in the world can be given a layer high enough to cover it. The honest cost is that the
  floor on batch count is the number of views in use, and `Stats.views` reports it so a
  surprising batch count has somewhere to be checked first.

* **A space knows which way is up, and the first windowed run is what insisted.** The world
  is Y-up and the screen is Y-down; `writeQuad` had assumed Y-up, so the whole readout drew
  upside down. `YAxis` now travels from the view to the quad builder, where it swaps which
  corner the texture's top row belongs to and flips the rotation sign so a positive angle
  turns the same way *as seen* in both. `containsPoint` takes it too, so a UI element will
  be clickable exactly where it is drawn — which M6 will want. Worth recording as a
  verification lesson as much as a design one: 102 `render2d` tests passed while every
  glyph on screen was inverted, because until then every space in the engine was Y-up.

* **Views were cheap because the transform was already inline constants.** A view change
  costs one `setInlineConstants`, one `setViewport` and a batch break — the same order as a
  blend-mode change, which the batcher already handled. Had the view-projection been a
  per-frame bind group this decision would have been much more expensive, and that is worth
  remembering the next time something looks like it belongs in a frame-wide uniform.

**Earlier this session (M2, the atlas and text):**

* **The RHI learned to write a rectangle of a texture, and the contract moved first.**
  `BufferToTextureCopy` could only write a whole texture, so packing one sprite into an
  atlas would have meant re-uploading megabytes. `dst_origin` defaults to the corner, so a
  whole-texture upload still reads as one, and Metal, Vulkan and D3D12 all express it
  natively. **Rule 10 grew** to cover a copy's region lying inside the resource it
  addresses — a clarification of its scope, the way rule 8 already gets one, since a
  texture's extent bounds writes to it exactly as the other numbers in rule 10 bound
  things. `rhi.md` §11 says a tightening changes the contract there first, and it did.

* **The packer is pure logic and only a `Placement` escapes it.** No allocator beyond its
  own list, no GPU, no renderer. That is what makes a better packer a drop-in replacement
  rather than an API change, and it is the reason the design doc could commit to "shelf"
  without committing to it forever.

* **Sorting by height was not available, so best fit by height replaced it.** The design
  said "sort by height, fill rows"; sorting is what an *offline* packer does, and
  `atlasAdd` takes one image at a time because a mod adds one sprite at load time long
  after the others were packed (I3). Best fit is the incremental equivalent and degenerates
  to the sorted result when the images are the same height — which a sprite sheet and a
  glyph grid both are. Recorded as a resolution in `render2d.md` §8 rather than left as a
  quiet divergence.

* **`Region.sub` cuts in the region's own pixel space, not the texture's.** This is the
  decision that makes "a font in an atlas and a font on its own texture are the same thing"
  true rather than aspirational: the sandbox's sheet-cell arithmetic did not change when
  the sheet moved into an atlas, and `BitmapFont` never learns which it has.

* **`AtlasFull` and `RegionTooLarge` are different answers.** The first means try another
  atlas. A caller that answered the second the same way would allocate atlases until it ran
  out of memory, and an image too large for any atlas of that size is exactly what a mod
  shipping a 4096-pixel sprite produces. Content comes from files, so the loop is reachable.

* **Text is not a separate pipeline, and there is nothing to make it one.** A glyph is a
  sprite by the time the batcher sees it, so "text and sprites from one atlas cost one draw
  call" falls out of there being no second path rather than being arranged — and there is a
  test that fails if that stops being true. Glyphs count in `sprites` as well as in
  `glyphs`, because counting them once would make the sprite count disagree with the vertex
  count.

* **`Layout` is the one definition of where a glyph goes, and `measure` runs it.** Same
  discipline as `writeQuad` and `containsPoint` sharing `localExtents`: two implementations
  that agree today are a bug you can only find in a screenshot.

* **A mod's translation file is text from a stranger.** Invalid UTF-8 draws a substitution
  glyph and advances one byte; a codepoint the font lacks draws the same; a substitute the
  font *also* lacks yields nothing rather than looking itself up again; iteration stops at
  the slice's end and not at a terminator; and a font with zero columns is refused rather
  than dividing by zero, because at M3 those fields come from a file.

* **`atlas_fill` and `cpu_record_ns` were dropped from `Stats`.** An atlas's fill belongs to
  that atlas, not to a frame — a renderer with three atlases has no single number — so it
  is `atlasFill(handle)`. And `frameDelta` already measures the frame; a second clock read
  measuring almost the same thing mostly generates arguments about which one is right.

* **The sandbox's font is ours, drawn as ASCII art in a script.** `scripts/gen-sandbox-font.py`
  is committed so the glyphs have a source rather than only a PNG, which is also the
  cheapest way to satisfy the permissive-only policy: there is no third-party asset and so
  no licence entry to make (ADR-0016). `render2d` still ships no glyphs (I5), and the M6
  debug overlay will get its font the same way a game does (I3, I4).

* **The outline is drawn from the *interior* of an 8-pixel white patch.** UVs interpolate to
  a region's edges, and in an atlas the texel past an edge belongs to somebody else's
  sprite. Addressing the middle four pixels means a sample that strays lands on more white.
  This is the atlas lesson the sample exists to carry, and it is why padding defaults to one
  texel as well.

**Earlier still this session (M2, the camera):**

* **The camera got two operations, and the sample got the bindings.** `panByScreen` and
  `zoomAround` are camera *maths* — decided by the projection, and wrong in subtle ways
  under rotation or an off-origin viewport if written at the call site. Which key drives
  them is input policy and belongs to the game. That seam was not a judgement call in the
  end: `render2d` does not depend on `platform`, so the build graph would refuse a
  binding table inside the renderer (I7). The layering picked the boundary.

* **Both movement operations derive from `screenToWorld` rather than re-deriving the
  transform.** `zoomAround` in particular *measures* the drift — ask what world point is
  under the anchor, change the zoom, ask again, move the centre by the difference — instead
  of solving for it. It is then correct under rotation and an offset viewport for free,
  because `screenToWorld` already is, and there is one transform to keep right rather than
  three that agree today.

* **A refused camera move leaves the camera untouched.** Both operations validate the whole
  change before committing it. A half-applied camera from a NaN scroll delta would render
  nothing and look like a renderer bug, and the input can come from a device, a config file
  or eventually a script.

* **Picking is geometry in the engine and a loop in the game.** `sprite.containsPoint` is
  the exact inverse of what `writeQuad` applies, sharing its extents through one
  `localExtents`. There is deliberately no `whatIsAt(point)`: submission is immediate, so
  the renderer retains no sprite list, and giving it one purely to answer that question
  would undo the submission model. The sandbox scans its own sprites and orders hits by
  `(layer, submission index)` — the batcher's own sort key, so "topmost" means the same
  thing to the pick as it does to the GPU.

* **`app.Engine` exposes the frame delta it already measured.** `beginFrame` computed it for
  the stepper and discarded it, so a caller wanting it read the clock again and got a
  different answer. Documented as presentation-only: integrating simulation against
  wall-clock time is what the fixed step exists to prevent (I9).

* **The sandbox builds a one-pixel white texture in memory.** It draws the selection
  outline, and being a *second* texture it makes the batcher break a batch on a texture
  change — 4,000 sprites in 2 batches, 4,004 in 3 when something is selected. That path had
  never run: a one-texture sample cannot exercise it, and the unit tests that cover it are
  not the real command stream. *Superseded the same day:* the patch is 8x8 and lives in the
  atlas with everything else, so the sample no longer changes texture at all — which is the
  atlas working. The texture-change break is still covered, by the renderer's own tests.

**Previous session (M2, building the batcher):**

* **`rhi` gained `waitIdle`, because teardown forced it.** Every consumer destroys its
  resources before the device that owns them — that is creation order reversed — and there
  was no way to reach the state in which that is legal. The validation backend's rule 9
  fired on the most ordinary shutdown imaginable, which is how this was found rather than
  reasoned about. PROJECT_STATE's own debt entry had already named `waitIdle` as one of the
  two candidate fixes, so this is that decision taken rather than a new one. Deliberately
  not an error union: waiting cannot fail in a way a caller could act on.

* **Shader entry points must be called `vertexMain` and `fragmentMain`.** The Metal backend
  has looked them up by those names since M1 and *nothing said so*; `render2d`'s shader
  found it by failing pipeline creation. Now written in `rhi.md` §10, with the alternative —
  naming them per pipeline, which all three APIs support — recorded as an open question
  rather than built. Second undocumented shader-visible contract found this way, after clip
  space; both were load-bearing and invisible.

* **`app.Engine.renderFrame` owns the frame, and takes an `anytype` recorder.** Not a
  `render2d.Renderer`: a frame will later carry a debug UI (M6) and a 3D pass, and whoever
  opens the pass should not care who records into it. The recorder provides `prepare` (before
  the pass, because copies cannot be recorded inside one) and `record`. The game sees
  neither argument, which is what keeps the RHI out of the game-facing surface (§4.2).

* **The RHI gained `premultiplied_alpha` and `additive` blend states.** Its existing
  `alpha_blend` is *straight* alpha, and the comment beside it already warned that confusing
  the two is a bug that looks almost right. `render2d` premultiplies on the CPU, so it needs
  the other one; naming both beats spelling them out per call site.

* **The sandbox embeds its sprite sheet rather than loading it from disk.** Finding an asset
  at runtime needs the content system to answer where assets live and what they are called,
  which is M3's question. Decoding is what M2 owes, and embedding exercises it in the real
  application without prejudging the postponed decision. `asset.loadImage` is unit-tested
  against a real file, so the disk path is covered where it can be covered honestly.
  *`loadImage` is gone as of M3 step 8; the sandbox still embeds, until step 9 gives it a
  `content/core` to load from.*

* **Both memory paths are implemented, and both are exercised.** Metal reports unified
  memory and binds the upload buffer as vertices directly; the validation backend
  deliberately reports memory as *not* unified, so every test run puts the staging-plus-copy
  path through its barrier discipline. The design doc's claim that the branch "is trivial now
  and archaeological later" turned out to understate it: the branch is genuinely tested on
  both sides, which would not have been true if the null backend had claimed unified memory.

* **Vertex buffers are mapped per frame, not persistently.** Rule 3 fires on `mapBuffer`
  when the slot is still in flight, so a persistent mapping would quietly switch off the
  exact check the per-slot ring exists to earn. The cost is a map/unmap pair per buffer per
  frame, which on Metal is a pointer.

**Session before that (M2, designing it):**

* **`render2d` uses immediate submission with retained resources.** The game calls
  `drawSprite` each frame; textures, atlases and fonts are handles that outlive the frame.
  The alternative — a retained list of sprite objects the game mutates — was rejected
  because it becomes a second place game objects live, which `scene` (M4) will already own,
  and because immediate calls are trivially expressible as C ABI entry points at M7 while
  retained object lifetimes across the ABI are exactly the problem I1 exists to avoid. The
  honest cost is that a game drawing 50,000 static sprites re-submits them every frame; if
  that ever bites, the answer is a retained *batch* alongside immediate submission, not
  instead of it.

* **`app` owns the frame; `render2d` records into a pass it is handed.** The renderer does
  not call `beginFrame` or open the render pass, because a frame will later carry a debug UI
  (M6) and eventually a 3D pass, and whoever opens the pass decides what shares it. The game
  never sees an `rhi.RenderPass` in any signature it can reach, which is what §4.2 requires
  and is easy to get wrong by having the renderer own the frame for convenience.

* **World Y points up; screen Y points down.** Not a default — y-down would match screen
  coordinates and tilemap rows, and several 2D engines choose it. Y-up wins because rotation
  signs and trigonometry then behave the way `core.math` already assumes, and because
  `render2d` and a future `render3d` disagreeing about which way is up would be a genuinely
  bad thing to discover late.

* **The batcher's sort key is `(layer, submission_index)` and deliberately not texture.**
  Sorting by texture within a layer would cut batch count and would reorder overlapping
  translucent sprites — wrong in a way that surfaces as flickering in someone else's game
  much later. The atlas is the answer to batch count. Including `submission_index` makes the
  key a *total* order, so determinism (I9) does not depend on the sort algorithm being
  stable, which is a property that survives someone swapping the sort.

* **Colour is linear everywhere above the texture sample.** The surface is
  `bgra8_unorm_srgb` and decoded textures are `rgba8_unorm_srgb`, so the GPU converts in
  both directions and everything between is linear light. One `srgb8()` helper converts the
  numbers a colour picker gives you. This is the most common silent rendering bug there is —
  everything looks fine and every blend and fade is subtly wrong forever.

* **PNG decoding is ours, not a dependency** (ADR-0018). The deciding argument is that
  images are the first thing a stranger's file reaches directly, and image decoders are
  historically the richest source of memory-safety bugs in this kind of software. Verified
  against the pinned toolchain before deciding: `std.compress.flate.Decompress` handles the
  zlib container with its checksum, and `std.hash.Crc32` is PNG's CRC — so this is the PNG
  layer only, not an inflate implementation. A stated subset (8-bit, non-interlaced) with
  everything outside it *refused* rather than approximated.

* **Engine-owned shaders are embedded; content-owned shaders are assets** (ADR-0019). M2
  forced the question PROJECT_STATE had carried as deliberately unsettled since M1, because
  `render2d` needs a sprite shader before `data` or the content pipeline exist. The line is
  functional, not proprietary: an engine-owned shader is one whose absence means the
  renderer cannot draw, making it machinery in the same category as the index buffer. A
  consequence worth knowing: **the sprite shader is not overridable**, because it is the
  other half of a contract with the batcher's vertex layout.

* **`asset` arrives now, minimal, with no ID scheme.** It gets `Image`, the decoder and a
  path-keyed cache, and it depends on `core` and `platform` only — ADR-0007's
  `asset -> core, data, platform` is unchanged as the end state, and `data` joins at M3.
  This keeps file I/O out of `render2d`, where the layering says it does not belong, while
  leaving the postponed asset-ID decision (CLAUDE.md §9) genuinely untouched. Recorded here
  rather than as an ADR because it changes sequencing, not architecture.

* **Bitmap fonts are fixed-grid in M2, and the font is an asset the game supplies.** A fixed
  grid needs no metrics file, which is the entire reason it was chosen: inventing a
  font-metrics format now would resolve part of the authoring-syntax decision that M3 owes.
  `render2d` ships no glyphs (I5) — the sample ships a font with its licence recorded, and
  uses the call a mod would. The M6 debug overlay will get its font the same way, not
  through a private path (I3, I4).

**Previous session (M1, closing it):**

* **`setWindowSize` was added to `platform`, deliberately and not quietly.** It had been
  refused twice as "a contract change, not something to slip in", and that was the right
  call both times — what changed is that it was raised as a decision and taken. The
  justification is not the test it unblocks: **any game with a settings menu needs to set
  its resolution**, so this was a capability the interface was missing. That it also makes
  the swapchain resize path checkable follows from there being exactly one resize path, and
  is a consequence rather than the reason.
* **A resize is a request, not a setter, and the interface says so.** `setWindowSize` does
  not change the window; the new size is observed by draining `window_resized` like any
  other resize. This was vindicated on the first call: asking for 900x900 yields **900x794**,
  because the window manager clamps to the usable display height. A setter would have been
  wrong on the first call on the first machine it ran on. The null backend enforces the
  strict reading — it changes nothing until the queue is drained — for the same reason the
  null `rhi` backend enforces rules Metal forgives.
* **`InvalidWindowSize` and `WindowResizeRefused` are separate errors.** The first is the
  caller at fault — a resolution from a settings file or a mod is untrusted input and is
  validated rather than asserted (`CLAUDE.md` §7). The second is the *environment* declining:
  a tiling compositor will, and so will a full-screen window. Collapsing them, or reusing
  `WindowCreationFailed` for a window that plainly exists, would make the error set say
  something untrue.
* **The sandbox resizes outside the step loop.** Which shape a window is is presentation,
  not simulation, and a step that resized a window would be reaching outside the world it
  is computing. It reads the frame's input snapshot, so it cannot disagree with what the
  steps saw (I9).

**Earlier this session (M1, the quad):**

* **The §9 binding convention survived contact with a real compiler.** It was written down
  before the backend and asserted in a unit test, but a unit test only checks our arithmetic
  against our own document — it cannot check that Metal agrees. The quad does: its uniform
  is group 0 binding 2, which the walk puts at `[[buffer(9)]]`, and the shader declares
  exactly that. Had the convention been wrong the quad would have rendered black rather than
  failing, which is precisely the failure mode §9 exists to prevent, and precisely why this
  needed a real draw and not another assertion.
* **A clean validation run is not evidence of pixels, so the pixels were looked at.** Metal
  API and GPU validation both check that a draw is *legal*; a quad transformed off-screen or
  sampling to zero passes both. The captures in "what currently works" are the other half of
  that, and the table there records which visible property proves which thing — because
  "it looks right" is not a result, and "the checkerboard has hard edges, therefore the
  sampler is `nearest`" is.
* **The shader is compiled by a build step, but where a shader *lives* is left to M3.** The
  sandbox embeds its `.metallib`. Loading one by content ID needs the asset system, and
  deciding where engine shaders live is the package-zero question M3 owes an answer to
  (unresolved question 2). Answering it here to avoid an `@embedFile` would have been
  exactly the opportunistic resolution that is not wanted.
* **Uniform buffers and inline constants are kept visibly separate in the sample.** The
  uniform is written once at startup and never again, because rewriting a buffer a frame in
  flight may still be reading is what rule 3 forbids and the per-frame ring that makes it
  safe is the renderer's job (M2). Everything that changes per frame goes through inline
  constants, which are command stream data and need no ring at all. A sample that blurred
  the two would teach the wrong habit.
* **The staging path is used even though this machine has unified memory.** The quad's
  vertex, index and uniform buffers are `device_local` and filled through an `upload`
  staging arena with batched barriers, rather than being made mappable because they could
  be. Same argument as `device_local` mapping to Metal *private*: an engine tuned only on
  unified memory develops habits that cost a fraction of the frame rate on hardware nobody
  here owns.
* **Sample structs are `comptime`-asserted against the MSL they must match.** `Vertex`,
  `Constants` and `Frame` are declared twice — once in Zig, once in `quad.metal` — and
  nothing checks the two against each other, so every size and offset that must agree is
  asserted. Same discipline as the shim's 86 `_Static_assert`s, same reason: a silent
  mismatch renders something subtly wrong with no error anywhere.

**Earlier this session (M1, the backend):**

* **The Metal binding index convention is written down, and was written *before* the code
  that needed it.** Metal has no descriptor sets, only three flat argument tables per
  stage, so something had to decide which `[[buffer(n)]]` an abstract binding lands on.
  That is shader-visible, therefore a contract — eventually with mod authors, since
  mod-authored shaders compile against it. `rhi.md` §9: eight reserved vertex-buffer slots,
  inline constants at buffer 8, bind group bindings from 9 upward in a documented walk
  order (groups ascending, entries ascending by `binding`, never descriptor order), and one
  index per binding rather than per stage. Deterministic, so identical layouts always
  produce identical indices.
* **`max_vertex_buffers` is the RHI's third guaranteed number, and the only one from
  Metal.** 31 shared buffer argument slots per stage is tighter than Vulkan's 16 vertex
  input bindings or D3D12's 32 input slots. Eight leaves twenty-two for bind group buffers.
  Being a contract limit rather than a backend capacity, exceeding it is a rule 10
  violation instead of an assertion.
* **Metal's enum values are declared in the shim header and `_Static_assert`ed against the
  real `MTL*` constants — all 86.** Zig cannot parse Objective-C headers, so the numbers
  had to be written down; writing them down unchecked would make a wrong one render
  something subtly incorrect with no error anywhere. `MTLColorWriteMask` is why: red is
  `1 << 3` and alpha `1 << 0`, the reverse of the obvious guess.
* **The frame ring waits on command buffers, not on a semaphore.** Each slot keeps the
  command buffer that last used it. Metal orders a queue, so waiting on a frame's last
  command buffer waits for all of it — no atomics, no completion callbacks, no
  synchronisation primitive. Which matters: Zig 0.16 moved those under `std.Io`, and `rhi`
  has no `Io` to hand.
* **The swapchain texture handle is stable across frames**, with only the `MTLTexture`
  behind it changing — the same shape the null backend already had. Code written against
  one therefore behaves identically on the other, which is what makes the null backend a
  useful check rather than merely a second implementation.
* **`device_local` becomes Metal *private* storage even on unified memory.** Shared would
  skip a copy on every machine we own. Private is chosen anyway, per `rhi.md` §5: it makes
  `mapBuffer` genuinely impossible rather than merely forbidden, and an engine tuned only
  on unified memory develops habits that cost a fraction of the frame rate on a discrete
  GPU we cannot test on.
* **`EngineOf` is generic over both ports, not just the platform.** `EngineOf(P, G)`, so
  `app`'s loop tests keep running against the null device instead of quietly requiring a
  GPU whenever Metal is selected. This was recorded as debt coming due when Metal landed,
  and it did.
* **`err` is for the engine failing; `warn` is for the caller's input being wrong.** An
  unusable surface kind, a shader that will not compile, a pipeline Metal rejects — all
  reported at `warn` alongside the error value. This is `CLAUDE.md` §7's
  assert-versus-validate distinction applied to diagnostics: a shader failing to compile is
  the *expected* case of the hot-reload path, not a malfunction. Found because Zig's test
  runner fails a test that logs at `err`, which turned out to be pointing at a real
  conflation rather than being an inconvenience.

**Previous session:**

* **`platform` splits into `Platform` and `Os`.** `Platform` is what a windowing backend
  changes — window, surface, events, input, monotonic clock — and is conformance-checked.
  `Os` is what it does not — filesystem, base directories, dynamic libraries, wall clock —
  and sits beside the seam rather than behind it. A hand-written Cocoa backend and a
  hand-written Win32 backend would share `os.zig` byte for byte.
* **`std.Io` stops at L1.** Zig 0.16 finished its I/O migration: `std.fs` is a deprecation
  shim over `std.Io.Dir`, every filesystem call takes an explicit `Io`, and
  `std.time.Instant` is gone. `Os` owns one `std.Io.Threaded` and never lets it out, so no
  `std` type appears in any Foundry interface. ADR-0001's containment argument, applied to
  the module whose job is owning OS specifics.
* **The environment is an input, never read from the air.** Zig 0.16 removed ambient
  environment access entirely (`std.posix.getenv`, `std.os.environ`,
  `std.process.getEnvVarOwned` are all gone) and hands the environment to the process entry
  point. `Os.init` takes the variables it may see. This is the better design regardless:
  configuration read from the air is exactly the hidden input I9 objects to, and it makes
  the environment-dependent paths testable without touching the real machine.
* **Foundry declares the Windows dynamic loader itself.** `std.DynLib` is a compile error on
  Windows in Zig 0.16, and `std.os.windows.kernel32` has been stripped to one binding.
  Windows is a supported target (ADR-0008) and native mods are fundamental (`CLAUDE.md` §5),
  so `library.zig` declares `LoadLibraryW`, `GetProcAddress` and `FreeLibrary` directly.
* **`core.HandlePool` now takes a tag type and a value type.** `HandlePool(Window,
  WindowState)` — a subsystem exposes a public handle over private state, and deriving the
  handle type from the stored type would either leak the private type into the public
  interface or force a cast at every boundary. Found by the first real consumer, which is
  when you want to find it. `HandlePool(T, T)` covers the simple case.
* **Path validation is in force before there are any mods.** `isSafeRelativePath` rejects
  absolute paths, drive letters, backslashes, `..` components and embedded NULs. Retrofitting
  this after untrusted paths are already flowing means auditing every call site instead of one.
* **`readFile` requires a size bound.** Every caller knows roughly how big the thing it is
  reading should be, and a content package naming a hundred-gigabyte file should fail rather
  than exhaust memory. Untrusted input is bounded at the boundary, not after it.
* **The frame's event boundary is three calls** — `pumpEvents`, `nextEvent`, `captureInput` —
  rather than one polling call that pumps on first use. It makes "the OS queue is drained at
  one known point" structural rather than conventional, and gives the snapshot an
  unambiguous place to be taken.

* **The RHI's two hard numbers come from Vulkan's guaranteed minimums, not from Metal.**
  Four bind groups (`maxBoundDescriptorSets >= 4`) and 128 bytes of inline constants
  (Vulkan's push-constant minimum, which D3D12's 64-DWORD root signature can also honour).
  Designing to what Metal permits would produce an engine that works on every machine here
  and fails on hardware nobody here owns.
* **Inline constants are push-constant-style and the semantics are written down in full**
  (`rhi.md` §9): part of the command stream rather than a resource, bytes copied at the
  call, scope is one render pass, writes replace the whole block, and binding a pipeline
  with a different layout invalidates them — which is Vulkan's real behaviour. Stated
  exhaustively because a small untyped byte block otherwise accretes into an accidental
  general-purpose parameter system.
* **The validation backend's remit is exactly the ten documented rules.** It is not a style
  checker: a call the design document permits must not be rejected, which is why 18 of its
  tests assert *zero* violations. Three checks were removed during implementation for
  overstepping this — zero-size descriptors (now just `error.InvalidDescriptor`) and
  usage-flag conformance (now an open question).
* **Recording follows Metal's encoder model, the one place Metal is the strictest.** No
  draw outside a pass and no nesting. Vulkan and D3D12 permit sloppier structures, so
  taking Metal's shape costs them nothing and yields a structure valid everywhere.
* **`app` is a library, not a framework.** `Engine` is initialised and driven; it does not
  call you back. Tools are Foundry applications (ADR-0011) and an editor's loop is not a
  game's loop, so a framework would grow a knob per application shape. It also inverts
  control, which is the same objection `platform` raised against event callbacks. And it is
  the reversible direction: a `run` helper over a library is a dozen lines, while extracting
  a library from a framework rewrites every game's entry point.
* **`Engine` is generic over its platform backend.** `EngineOf(P)`, with `Engine =
  EngineOf(platform.Platform)`. So that `app`'s own tests always run against the null
  backend's synthetic clock whatever the build selected — the frame loop is precisely what
  must be tested deterministically, and a test against SDL would measure the machine. It
  also keeps `app` honest: nothing in it can depend on a particular backend.
* **The default platform backend is now `sdl3`.** A milestone's runnable result must not be
  behind a flag. Nothing is lost: every test is headless either way, and
  `scripts/check-targets.sh` runs the null backend explicitly so that path cannot rot.
* **Input is captured once per frame, before any step runs.** Two steps in one frame see
  identical input rather than whatever the OS delivered between them — the requirement
  `platform`'s snapshot design exists to serve (I9).
* **A quit request is handled by the engine but still passed to the caller.** Handled, so
  that a game which never drains events still exits when asked; passed on, so a game can
  ask "save first?" rather than exiting immediately. Input events are never intercepted:
  what looks like an obviously engine-level key today is a game's binding tomorrow.
* **SDL's several resize events collapse into Foundry's one.** SDL reports logical resize,
  pixel-size change and display-scale change separately, and one drag between monitors can
  produce all three. Every consumer reacts identically, so they become a single
  `window_resized` carrying both sizes — emitted only when something actually changed,
  which also avoids redundant swapchain rebuilds.
* **The SDL3 backend needed no interface changes.** The interface was designed by asking
  "would this be right for hand-written Cocoa and Win32?", and SDL fitted inside it rather
  than the other way round. That is the outcome ADR-0002's named risk was worried about.

**Earlier sessions:** pinned Zig 0.16.0 (ADR-0001 resolution); SDL3 via `castholm/SDL`
(ADR-0002 resolution); HIDAPI licence elected BSD-3-Clause; the build graph as a data table;
handles are `extern struct` with an all-zero null; FNV-1a 64 and PCG32 specified in the
design docs rather than delegated to `std`; simulation time is an integer tick count;
input is captured into a per-frame immutable snapshot; the engine gets its own public
repository (ADR-0017). Before that, sixteen ADRs establishing the architecture.

---

## Major unresolved questions

1. ~~**RHI granularity.**~~ **Settled** in `docs/design/rhi.md` §6 and §9. Binding is four
   frequency-ordered bind groups plus 128 bytes of inline constants, both numbers taken from
   Vulkan's *guaranteed minimums* rather than from what Metal permits. State transitions are
   declared at pass boundaries and via explicit barriers between passes, never per draw —
   per-draw is the shape that makes Vulkan slow. The Metal backend will discard them; the
   validation backend checks them.
   *Still genuinely open, and recorded in that document's §13:* whether bind groups should be
   transient or persistent, how much the validation backend should model cost rather than
   just correctness, whether `frames_in_flight` should adapt, and what happens on device
   loss.
2. ~~**What "package zero" means for the engine itself.**~~ **Settled 2026-09-05 by M3
   step 9**, after being narrowed by ADR-0019 (engine-owned shaders are machinery, not
   content) and sharpened by ADR-0021 (the question was never *how* engine content is
   identified, only *whether* the engine ships any). The answer is yes: `content/core` is a
   real package holding the debug font, compiled by `fpack` and loaded through the same call
   a mod's package uses. What the question did not anticipate is where the *sample's* sheet
   went — into the sample's own package, not the engine's, because a sample is the reference
   for what a game looks like and a game's content is its own.
   *Still open:* whether an **error texture** belongs in `content/core`. It is the
   development-build placeholder `assets.md` §4 leaves undecided, and the case for it —
   a missing texture should be visibly wrong rather than absent — is not yet strong enough to
   pick what it looks like.
3. ~~**Authoring format syntax.**~~ **Settled 2026-09-04 by ADR-0020**: Foundry's own
   `.fdt`, specified in `docs/design/content-schemas.md` §4. *Still open, and recorded in
   that document's §10:* multi-line strings (deliberately absent until it is known whether
   prose lives in `.fdt` at all, or in string tables keyed by ID), whether `f64` earns its
   place given that I9 makes `f32` the simulation type, a canonical formatter, and the editor
   grammar ADR-0020 names as the decision's largest real cost. **Whether a mod may extend
   another package's schema was answered 2026-09-07** by `public-abi.md` §11.3 — yes, additively
   and only additively, because refusing it does not prevent it, it forces a fork.
4. **Zig upgrade cadence.** ADR-0001 says between milestones, never during. Whether that
   means *every* milestone boundary or only when there is a reason is still unresolved. Two
   concrete inputs now: each upgrade must re-verify the SDL3 port, and 0.16 showed that a
   single release can move `std.fs`, the clock and dynamic library loading at once.
5. ~~**When backend #2 is triggered.**~~ **Settled.** The owner triggered it on 2026-09-14 to
   validate the RHI (ADR-0033), and M13 completed it on 2026-09-19. Vulkan runs on Windows x64,
   and the RHI's rules survived with none relaxed.
6. ~~**Where the tilemap content types live.**~~ **Settled 2026-09-05 by M5 step 5**, by its
   own stated trigger arriving sooner than expected. `tilemaps-and-collision.md` §11 put the
   three schemas and the `foundry:tilegrid` loader in `render2d` and named the trigger as *the
   first real consumer that wants a grid and not a GPU*; that consumer is `fpack`, which has to
   register the record types before it can check a package and cannot link a renderer. So both
   sit in `asset`, which is the same split `assets.md` already made for `foundry:texture` — the
   record is not a GPU concept, and for a grid neither is the loader, since `[]const u16` is
   something `render2d` draws and `physics2d` collides against and *neither* owns.
   *Still open:* whether a separate module is ever wanted. Nothing forecloses one; what is
   settled is that the answer was lower rather than higher. The document's §13 records the
   smaller questions alongside it, including whether trigger enter/exit bookkeeping belongs in
   `physics2d` at all — deliberately still unanswered. The sequence finished at step 7 without
   the sample ever wanting a trigger, so no evidence has arrived either way, and none was
   manufactured to close the question.
7. **How much audio policy the engine owns.** `audio.md` §11 leaves five things open and two
   of them will be asked for early. **Buses or categories** — a music slider and an effects
   slider is the second thing every game wants, and a gain per named category is a few lines
   where a real bus graph is a subsystem; *trigger: the first time the sandbox wants two
   sliders.* **Voice stealing** — M5's `play` returns `error.NoFreeVoice` and lets the game
   decide, which is right until something actually exhausts the pool and wants an
   oldest-or-quietest policy; *trigger: exactly that.* Alongside them: streaming (which arrives
   with music, and with it WAV's size), device-change handling, and whether `foundry:sound`
   grows loop points. `sprite-animation.md` §8 adds one of the same shape — whether the engine
   owns the clip schema and animation component at M7, *triggered by a second consumer or by
   the ABI freeze*, not by convenience.
8. **What the profiler is allowed to see.** `debug-overlay.md` §15 leaves five open and two
   of them are structural. **GPU timing** — the profiler is CPU-only, because attributing time
   to passes needs a timestamp facility in `rhi` that each backend owes a version of; *trigger:
   the CPU spans say the frame is mostly waiting and nobody can say what the GPU was doing.*
   **Per-system timing inside `scene`** — refused deliberately, because the only way to time a
   system from inside is to give `scene` a clock, which would undo the ADR-0007 property I9
   leans on; the two honest answers are a sampling profiler or a caller-driven schedule, and
   *the choice belongs to whoever actually has the slow world.* Alongside them: **threading**,
   answered by M12 without changing either — a chunk never allocates and a split joins inside
   its stage's span, so only time on the workers themselves stays unmeasured — persisting a
   profile to a file (which needs a version, I8), and whether the
   overlay may **pause and single-step** the simulation, which is a mutation and therefore the
   editor's, by the same reasoning that keeps the inspector read-only.

---

## Notes for the next session

**Resume point, 2026-09-23:** M0–M16 complete, tagged and pushed. Nothing is in progress.
- **Step 8's record** is `docs/modding/networking.md`. It holds the external C99 consumer, the
  OpenSSL provisioning recipe and the deployment steps. The cloud VM run used a headless
  `-Dplatform=null -Drhi=null -Dtarget=x86_64-windows-gnu` build, with the native install's
  `content/` copied beside it: a cross-install compiles no content.
- **Step 7's commands:** `zig build sandbox-net-matrix` (in `test`), and the ten-minute
  envelope `zig build sandbox-net-proof -Dplatform=null -Drhi=null -- --envelope 600`.
- **Step 6's commands:** `zig build sandbox-net-proof -Dplatform=null -Drhi=null` (separate
  headless processes over loopback; `-- --provision <dir>` writes disposable test credentials),
  and `sandbox --serve|--join <a.b.c.d:port> --credentials <file>` for a windowed run.
- **M16's record** is `docs/design/networking.md` with ADR-0044/0045. `platform.Transport` is
  the authenticated stream layer and `net.Service` the sessions over it; `zig build
  net-session-test`, `zig build transport-test` and `zig build tls-qualification` are their
  focused proofs. The Windows PC runs them from the
  `%USERPROFILE%\src\Foundry-m16` worktree over SSH, `-j2` and below-normal priority.
- **M15's record** is `docs/design/editor.md` with ADR-0042/0043 — nine steps, nine
  Resolutions — and a UI and UX modelled on Unreal Engine 5's (§10). Steps 1–4 built the source
  model, the shared compiler, bounded workspaces, typed revisioned commands with Undo/Redo,
  conflict-safe per-file saves and retained isolated builds. Step 5 published all of it as
  `FoundryApi_v4`, 47 additive calls. Steps 6 and 7 built `tools/editor` over those calls and
  no others. Step 8 proved it from outside, on both desktop targets. Step 9 closed it.
- **The editor's useful commands** are `zig build editor-workflow`, `zig build editor-smoke
  -Dplatform=null -Drhi=null`, and `zig build editor -Drhi=metal -- --source <throwaway pkg>
  --output <work> [--dependency <x.fpk>]... [--export <file.fpk>] [--plan <file> | --script]`.
  A `--plan` is one action a line and **belongs beside the package it edits, never in this
  repository**: it names that package's schemas and fields, and the editor knows none of them.
- **Do not start M16 Step 6 without the owner's instruction**, and nothing in M16 authorizes a
  public listener, real credentials or infrastructure.
- **M13's record** is `docs/design/vulkan.md` with ADR-0037/0038/0039. Vulkan runs on Windows x64,
  and `-Drhi=vulkan` builds, tests and installs there (AGENTS.md, *Vulkan work*).
- **M12's record** is `docs/design/jobs-and-threading.md` and ADR-0036:
  `FOUNDRY_SANDBOX_WORKERS` / `FOUNDRY_ROOM_WORKERS` set a sample's pool, `0` for none, for
  comparisons.
- **M14's record** is `docs/design/mod-management.md` with ADR-0040/0041: `app.ModSet`,
  `app.profiles`, settings migrations and merged writes, the UI kernel's image commands and
  disabled scope, `foundry:ui_theme` and `app.resolveUiTheme`, the skinned game widget set,
  `FoundryApi_v3`, and the room's mod screen (M). M17 remains unstarted.
- **Driving a windowed room on Windows:** from a scheduled task in the desktop session,
  `keybd_event` and `mouse_event`, sent only while the room is the foreground window and, for a
  click, the window under the point. A development install lists both samples' packages, so a
  proof that means the release's package set moves the sandbox's aside first.
- **Driving a windowed room on this Mac:** keys posted to the room's process arrive once the
  room is active. Clicks posted to the process alone were lost or repeated under SDL, so the
  Step 9 proof used the system cursor, guarded so that it clicked only when the room was
  frontmost and its window topmost at the point, and put the cursor back. A room started by
  its binary does not activate itself; activate it through `NSRunningApplication`.
`zig build check -Drhi=metal` is now part of the bar. The environment notes below still apply.

* Read `CLAUDE.md` first, then this file, then `docs/ROADMAP.md`.
* The architecture is settled. Do not relitigate ADRs without a concrete reason; each records
  the conditions that would justify revisiting it.
* Sessions are bounded by available context, not calendar time. Prefer finishing a coherent
  piece and updating this file over leaving several things half-built.

**Zig 0.16 behaviours worth not rediscovering.** All confirmed against the pinned compiler:

* **`std.fs` is a deprecation shim.** The real API is `std.Io.Dir` / `std.Io.File`, and every
  call takes an explicit `Io`. `std.time` has only constants — no `Instant`, no
  `nanoTimestamp`. Get an `Io` from `std.Io.Threaded.init(gpa, .{})` then `.io()`; in tests,
  `std.testing.io` already exists.
* **Ambient environment access is gone.** `pub fn main(init: std.process.Init) !void` is how
  a program receives `gpa`, `io`, `environ_map` and `args`.
* **`std.DynLib` does not support Windows.** Its backing type resolves to a stub whose `open`
  is `@compileError("unsupported platform")`. `platform/library.zig` works around it.
* **A file imported only for its types contributes no tests.** Zig collects tests from files
  reached through a test block, so `os.zig` importing `library.zig` for `Library` did *not*
  pull in its tests — they silently never ran. Every file gets an explicit `_ =` line in its
  module root's test block. This is the same lazy-analysis family as the layering nuance.
* **`failed command:` in a test run does not mean a test failed.** A test step whose binary
  writes to stderr — most of ours do, deliberately, because refusal paths log warnings — has
  the command echoed under a `failed command:` line even when it passed. Read the exit code
  and the `Build Summary` line, never that line. `--summary all` also prints nothing at all
  when every step is cached, so a pass count is only visible after a real rebuild.
* **Lazy analysis makes negative tests lie.** A function body is only analysed when something
  reaches it, and an *undeclared identifier* is caught earlier than a *type error*, so a
  probe using the former proves nothing about branch analysis. Break things with a genuine
  type mismatch, and check the failure lands on the target you expect and not on others.
* **The build test runner reprints a command as "failed" when a test logs at `warn` or
  above**, while the build still exits 0. Six of the nine test binaries do this now — every
  module that tests a failure path deliberately logs one (`core` handle wraparound,
  `platform` read errors, `asset` and `render2d` rejections, `app` refused packages). Noise,
  not failure: `zig build test` exits 0 and the counts are in `--summary all`. The inverse
  is the rule in `assets.md` — `log.err` fails the test, which is why a failure with another
  way to report itself logs at `warn`.
* **`.lazy = true` still extracts a dependency into `zig-pkg/`** on every build; it governs
  how `build.zig` must ask for it (`b.lazyDependency`, returning an optional), not whether it
  is materialised. `zig-pkg/` is build output and is gitignored.
* **`std.Thread.sleep` is gone.** Sleeping is `std.Io`'s now (`io.sleep`), which is the same
  move `std.fs` made. Nothing in the engine needed one — `Os` has its own — but a throwaway
  probe will reach for it and find nothing.
* **`std.testing.FailingAllocator`** takes `.{ .fail_index = n }` and exposes `.allocations`,
  which is how `wav.zig` proves its frame limit is checked *before* the allocation rather
  than merely asserting that it is.
* Modules are created with `b.addModule` / `b.createModule` and wired through `.imports`;
  `addExecutable` and `addTest` take a `.root_module`; `build.zig.zon` requires `.fingerprint`
  and its `.name` is an enum literal. `b.addOptions()` emits its *own* definition of any enum
  passed to `addOption`, which is not the same type as the one the module declares — pass the
  name as a string and convert it back at comptime.

**Reference development environment**, which the verification above was performed against:
Apple Silicon, macOS 26, Xcode 26 with SDK 26.5, Zig 0.16.0. The Metal toolchain is always
invoked via `xcrun`, never a hardcoded path — it lives on a versioned mount that moves between
updates. Homebrew may exist on a developer's machine but nothing in Foundry may assume it.

`scripts/install-zig.sh` places Zig at `~/.local/zig/<version>` and symlinks `~/.local/bin/zig`.
If `~/.local/bin` is not on `PATH`, add it:
`echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc`
