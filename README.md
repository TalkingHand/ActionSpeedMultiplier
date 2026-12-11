# Action Speed Multiplier

Project Zomboid Build 42 mod. Timed actions and item transfers take the vanilla time divided by two sandbox options, in single player and on multiplayer servers. Meant as a replacement for Lua-only "faster actions" mods, which cannot speed up item transfers on servers.

## Sandbox options

| Option | Range | Default | Applies to |
|---|---|---|---|
| **Action speed** (`ActionSpeedMultiplier.ActionSpeed`) | 0.1 - 100 | 20 | every timed action except item transfers: crafting, building, eating, reading, repairing, farming, animals... Also, since 1.2.1, the actions that run until done: taking eggs out of a hutch, milking, giving water to an animal, filling a trough (in single player every egg is taken even at high speeds; on servers the server's own per-egg/per-litre interval is divided). Since 1.3.2 also reloading: loading bullets into guns and magazines, inserting and ejecting magazines, unloading, and racking (so pump shotguns and bolt-action rifles also rack faster between shots); building on servers (the server times builds itself); chopping trees, forcing doors with a crowbar and washing vehicles (they run until done: each animation hit or attempt does the speed's worth of work); and the work of towel drying, animal chores, picking up a caught fish and pouring items together now keeps up with the shorter time; lighting a BBQ or fireplace with kindling tries again by itself, like the campfire |
| **Item transfer speed** (`ActionSpeedMultiplier.TransferSpeed`) | 0.1 - 100 | 20 | moving items between containers, bags, vehicles and the floor, and picking items up from the ground |
| **Items moved per step** (`ActionSpeedMultiplier.BulkTransferSize`) | 0 - 1000 | 20 | items queued from one container to another move this many at a time, in single player and on servers (picking up from the ground: single player); a step takes its items' times added up, so the total is the vanilla total divided by the transfer speed, without the pause between items (100 items at 20: 5 steps of 20). 0 or 1 = vanilla |
| **Repeated actions per step** (`ActionSpeedMultiplier.ActionBatchSize`) | 0 - 100 | 10 | since 1.3.0: the same action queued many times in a row (craft window xN, e.g. cleaning bandages or ripping sheets; wring clothes; wash all; add all fuel to a campfire/BBQ/fireplace; item slots; remove/patch all; place all) runs this many at a time as one action. A step takes its actions' times added up, so the total stays the vanilla time divided by the action speed, without the restart between items. Each item is still done by the vanilla code, in order; cancelling keeps the items already done. 0 or 1 = vanilla |

The time is the vanilla time divided by the option: 2 is twice as fast, 1 is vanilla, 0.5 twice as slow. Vanilla modifiers (traits, moodles, wounded hands, gloves, weight, bag fullness) still count before the division.

## How

- **Actions:** every timed action's time goes through `ISBaseTimedAction:adjustMaxTime`, on the client and in single player (`create`) and on the server (`NetTimedAction.getDuration` calls `adjustMaxTime(getDuration())`). The mod divides there, so client and server agree. Actions that do part of their work on their own clock (`timePerLiter`, `timePerEgg`, `timePerDirt`, `timePerUse`: milking, shearing, eggs, cleaning hutches, watering) get those clocks divided too, also when the action has no fixed time (1.2.1: on a server, grabbing eggs from a hutch, watering animals and filling troughs run until done and take one unit per `timePer... × 20` ms; milking runs that way everywhere). Grabbing eggs in single player takes every egg that came due in a tick, and the rest at the end, since the divided time leaves almost no slack for the last egg.
- **Reloading (1.3.2):** reload actions have no fixed time; the animation plays at the speed of the character variable `ReloadSpeed` (the reload AnimSets' speed scale) and on a server the emulated reload events come every `base ms / ReloadSpeed`. Every reload action (load, insert/eject magazine, load/unload a magazine, unload a gun, rack) sets that variable in `initVars`; the mod multiplies it by the action speed right after. Loading bullets into a magazine puts one bullet per animation loop: when one frame covers a whole loop at high speeds, the mod still counts the loop, so loading never stalls.
- **Other actions (1.3.2):** some actions do their work on their own clock or per animation event, so dividing the time alone left them at vanilla speed or cut their work short. Builds on a server are timed in Java (`zombie.core.BuildAction.getDuration`), patched like transfers. Tree chopping and crowbar forcing do the speed's worth of hits / attempts per animation event (until the tree falls or the door gives); vehicle washing advances its own accumulator that much faster. Towel drying divides its per-use delay too. Shearing, gathering blood, cleaning hutches, milking and watering animals or troughs (single player) do every unit their clock passes in a frame, and the ones the rounded-down time cut off at the end. Kindling: every attempt is a run of independent rolls, so a faster attempt simply ends sooner; the campfire tries again by itself in vanilla, and a BBQ or fireplace attempt that ends unlit now queues the next one too (while it has fuel and the stick and plank are kept). A caught fish is put in the inventory and a pour finishes when the action completes, also when the server's 100/90 ms checks did not come in time. Left at vanilla speed: exercising (you pick the minutes), getting in and out of vehicles (fixed animations).
- **Item transfers on servers:** the server times them in Java (`zombie.core.Transaction.getDuration`) and the client only waits, so Lua cannot change them. The mod patches that method with ZombieBuddy.
- **Repeated actions (1.3.0):** `ISBaseTimedAction:begin` is wrapped. When a listed action (`ASMBatch.types`) reaches the head of the queue, the same actions right behind it are taken out and run as one `ISASMBatchAction`: its time is their sum, and as its progress passes each one's share that one runs its own vanilla start, update, perform and complete. On a server the batch is rebuilt from its `new` parameters (arguments that differ go as an `ArrayList`) and each inner action's `serverStart` and `complete` run in order. Since 1.3.1 the inventory gauges of all items of a batch that are not done yet show the batch's progress together (they used to fill one after another) and are cleared when the batch ends or is cancelled. Left out: actions whose work runs over time in `update`/`serverStart` with transfers queued between them (fill with water or fuel, reading), and ones that walk between items (sowing).

- **Item transfers in single player:** `ISInventoryTransferAction:new` and `ISGrabItemAction:new` are wrapped. For several items, `update` regroups the queue into batches of `BulkTransferSize` items timed by the sum of their times, so `perform` moves a batch at once (still item by item checking room, stopping when the destination is full, as vanilla).
- **Batches on servers (1.2.0):** the client sends one server transaction per queue entry, so `checkQueueList` is wrapped to regroup the queue into batches right before each one is sent; the next batch is cut where the destination would be full or over the server's item limit, because the server checks room for each item alone. Vanilla times a transaction by its slowest item; the Java patch times a batch by its items added up (light items of one type still count once per 20, as vanilla bundles them), so batches are not faster than the transfer speed. Floor pickups (`ISGrabItemAction`) stay one transaction per item on servers.

## Requirements

- [ZombieBuddy](https://steamcommunity.com/sharedfiles/filedetails/?id=3619862853) enabled in the mod list
- Steam launch option `-agentlib:zbNative --`
- Multiplayer: the server needs ZombieBuddy (Java agent) and this mod; clients need them too because the mod lists ZombieBuddy as required.

## Install

- [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3836872290) (subscribe, then enable ZombieBuddy and Action Speed Multiplier)
- Manual: copy `Contents/mods/ActionSpeedMultiplier` to `%USERPROFILE%\Zomboid\mods\`.

## Compatibility

- Build 42.22.2. Tested in single player (1.3.2 reloading: real runs at 1x and 20x, e.g. the R key on a pistol, eject + insert + rack, 4.8 s -> 0.28 s; 1.2.0: 97 checks, including the multiplayer batch pieces called directly; 1.2.1: 48 checks, including real hutch egg runs at 1x, 20x and 100x); multiplayer on a real server is not tested. Milking, animal water and trough filling use the same fix as hutch eggs but were not run in game. On servers these four actions are timed by the server, so they need 1.2.1 on the server. Batches on servers need 1.2.0 on the server too (with ZombieBuddy); an older server times a batch by its slowest item.
- Marked incompatible with TwisTonFire Faster Actions: both divide action times, so together they would multiply.
- Other mods' timed actions are divided too when they go through `adjustMaxTime` (the normal way). An action that runs its own clock under another field name than `timePer...` may end before its work is done.
- Can be added to or removed from an existing save; it changes no saved data.

## Test

`pzt live` (PZTestHarness) runs `tests/ActionSpeedMultiplier_Test.lua` in single player: transfer and grab times, the patched server transfer duration (`Transaction.getDuration` called directly, one item and batches: sum, light bundles, size 1), the multiplayer queue regrouping (`foldQueueMP`: batch sizes, -1 times, first batch cut by bag room), batches (15 apples and 15 different items moved, 15 different floor items grabbed, item by item vs in one batch: the batch takes the exact sum of item times and they arrive together), `adjustMaxTime` for actions and their own clocks (also for actions with no fixed time, and the server's egg interval), and real timed runs of a transfer, of an action and of grabbing eggs from a real hen hutch.

## Support

If this mod helps you, you can support it via [Ko-fi](https://ko-fi.com/talkinghands2285) or [PayPal](https://www.paypal.com/paypalme/TalkingHands619/3). It's optional; every feature stays free.

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/talkinghands2285)
