# BASED Hub

A script hub for Roblox: one window, a set of tools that works in any game, and room for
per-game modules.

## Run it

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Mrzaytoon/based-hub/main/loader.lua"))()
```

The first run downloads the hub, the fonts, icons and sounds it uses, and its films (the intros,
and the one on the Home tab) into your executor's workspace, and shows how far along it is: about
520 MB on a 1080p or larger screen, 220 MB on a smaller one, nearly all of it the films (the
intro you start on comes first). After that there is no download and no download screen; it starts
straight away and only fetches what has changed, a new film included. With no network it starts
the build you already have.

The intro is the BASED lotion ad (11 seconds). **Space** skips it, and Settings › Intro picks
another (the BASED brand film, Neverlose vs BASED, Cinematic, Shuffle), a quick one, or none.
The interface is **BASED**: glass and a sidebar. A second one, **Unnamed** (the dark two-column
menu), has the same tabs and settings: Settings › Menu style, or the menu at the window's top.

| Key | Does |
| --- | --- |
| **V** | opens and closes the hub |
| **H** | switches flight on and off |

Flight starts switched on: hold **Space** on the ground to charge, let go to launch. Every key
can be changed in the hub (Keys tab, or right-click a toggle).

## Build an AI, Rayfield edition

A standalone `BuildAI_Rayfield.lua` (repo root) runs just the Build an AI farm
above in a Rayfield window, made for the phone. The Rayfield library is pinned
to a verifiable commit, settings are validated on load, and the window's status
lines only recompute while it is visible. Load it inside the Build an AI game
with `loadstring(game:HttpGet("https://raw.githubusercontent.com/capicknoaqssin-sudo/based-hub/main/BuildAI_Rayfield.lua"))()`,
then open the Farm tab. See [`BuildAI_Rayfield/README.md`](BuildAI_Rayfield/README.md)
for requirements and limits, [`BuildAI_Rayfield/REVIEW.md`](BuildAI_Rayfield/REVIEW.md)
for the full architecture/performance/security review, and
[`BuildAI_Rayfield/CHANGELOG.md`](BuildAI_Rayfield/CHANGELOG.md) for every change.

## What is in it

- **Combat**: aim assist with its own field of view, smoothing, lead and target rules; a triggerbot.
- **Visuals**: player ESP (boxes, names, health, distance, skeletons, off-screen arrows) out to
  any range, locked on the body at any speed (deep in the void too) and never switching itself off. It is
  drawn the Unnamed way as it comes (a thin box with a dark edge, gradients across the box, the fill and the
  words, a health bar that eases, flags, chams, a body's own look changed) or the hub's own way, with looks
  in one click (Unnamed, Unnamed glow, Clean, Pro, Neon, Minimal, Classic); a box never blows up when a body
  is knocked or broken apart. A crosshair; lighting, an atmosphere, an ambient colour, exposure, a fog
  colour, no shadows, and a plain world for more frames.
- **Movement**: animated flight from a charged launch up through the sound barrier, speed, jump,
  noclip, click teleport, anti trip, no player collisions (nobody can push or fling you), and a void
  that cannot kill you.
- **Players**: watch, teleport to, and mark players as friends, targets or hidden.
- **Server**: rejoin, hop, FPS cap.
- **Music**: search SoundCloud and Audius, play your own files or a link; queue, likes, playlists,
  history, sound shaping. Lyrics in time, word by word; a player on screen (tap the cover: big or
  small) in the colours of each cover, and an island at the top with the line being sung. Skip to any
  part and it plays from exactly there. **Mute the game**: only the music and the menu are heard (or
  turn the game down to any level). **Music on this PC**: see and control Spotify, Apple Music or a
  browser from the game (Music › Set up, then Win+R, paste, Enter).
- **You**: headless, a Korblox leg, a body material, a body colour or a rainbow, see-through, hats and
  clothes off, a trail, a glow outline, an aura, footstep effects; picture looks (Cinematic, Warm, Cold,
  Noir, Vapor, Vivid), bloom, colour grade, sun rays, blur, motion blur and depth of field. Only you see
  them.
- **Da Hood**: locked for now.
- **GloryBound**: an auto farm, in tabs of its own. It lifts at a free barbell at the pace the game
  itself counts, is reborn at the shrine when Strength is capped, queues Survival runs (with a team or
  alone) and fights them (swings at whatever is in reach, shield up as each blow lands, out of the arrow
  storm, a boon picked by what you want from it), opens the chests it wins, wears the better blade and
  piece, claims the daily gift, quests and free spins, and comes back by itself after every match. In a
  fight it answers only the blows aimed at it, keeps each kit at its best distance, dashes out of a boss's
  leap the moment its landing is set (and keeps a dash for it while a champion is out, away from the
  champion's side, then waits outside until it lands), keeps its spear out of a champion's reach, steps out of a
  breath while it burns, never dodges into the wall, puts its own life before the round when it is low,
  and walks round anything in its way; it pushes the chariot while it
  fights off the mobs, grabs the treasure purses before the thieves, holds the Emperor's eye, goes for its
  rival and the champion, skips the breaks and the boss's entrance, answers the nightmare gate after round 60
  for you (Descend, Claim, or leave it to you), retries straight into the next run, and
  stays minimised after every teleport. One button switches the whole farm on and one switches it off;
  nothing that spends cash, skill points or Robux is ever switched on for you.
- **Attack on Titan Revolution**: an auto farm, in four tabs of its own (Farm, Blade, Titans, Missions).
  It puts you behind each titan at once and cuts the nape with the game's own swing at full damage: a
  whole Easy mission of 18 titans was cleared in 17 seconds, hands off. It never works the same spot
  twice (a cut that is not heard comes from another side next, on another titan first), keeps the blade
  supplied (a new set before the last segment, a gas tank when the sets are gone), breaks out of grabs
  for you, and asks for the next mission when one ends. Every few missions it goes home, buys gear
  upgrades with the gold it earned and takes the hardest mission that unlocked: from a new account it
  went from Easy to Hard by itself in under an hour. Boxes on every nape if you want them, and it starts
  itself again, minimised, after every teleport. It needs an executor with `run_on_actor`. One button
  for the whole farm, one to stop; gold is spent on gear upgrades only, and nothing is ever bought with
  Robux.
- **Blox Fruits**: an auto farm in tabs of its own, a first release. Auto level takes the quest worth
  most from the game's own tables, fights its mobs from above (it never goes down among them), hands
  the quest in and flies to the next island when a better one opens, through the game's own whirlpool
  where there is one: one account went from level 1 to 490, hands off. Stat points by a plan of your
  own, haki kept on, abilities bought as Beli allows, fruits fetched and stored (you choose which ones
  it goes for), chests between fights,
  the Saber quest done from start to end, and an Autopilot that runs all of it with one switch. A watch
  over every job puts a stalled one right by itself. An Unlocks tab works through the fighting styles up
  to Godhuman, the bosses' drops, rainbow haki and observation training, and a set of tweaks adds a fast
  attack, a chest run and abilities without their waits (each off until you turn it on, none of it proven
  on the live game yet). More is built and not yet proven on the live game:
  bosses, raids, the sea, races, the fruit dealers and the trip to the Second Sea. In this game only
  Visuals is kept from the tools above. Every switch is off by default, and nothing is ever bought with
  Robux.
- **Throw Food For Animals**: an auto farm in tabs of its own. Every throw is a perfect one, with none
  of the cinematic, and it trains at your bar in between, choosing which by what the next throw is
  likely to bring and by how close the next area is. A better catch takes the place of your weakest
  animal by itself, and the rest are sold (you say which mutations and rarities to keep). Food, bars
  and the fence are bought cheapest first, food only when it helps where you land, with a reserve if
  you want one. It can aim short at the animals your index is missing, claims the free animal, offline
  earnings and index rewards, wears your best trail, and keeps you in the server past the game's own
  18-minute idle move. One account went from level 13 to 260 in about 80 minutes. Every switch is off
  by default, and nothing is ever bought with Robux.
- **BloxStrike**: an ESP and aim help in tabs of their own. Boxes sit on each body in the frame the game
  draws it, through walls and at any range, red in the open and violet behind cover, with health, armour,
  money, kit and the gun in hand; once the game hides an enemy, a dim box stays where it was last seen;
  arrows point to enemies off screen; an enemy panel and the bomb's timer. A triggerbot that fires the way
  the gun in your hand fires (held for automatics, tapped at the gun's own rate for pistols, snipers and
  shotguns, only within the weapon's range, never with a grenade or the bomb), and an aim assist with an
  FOV circle. Every switch is off by default.
- **Voxel Wars**: ESP, aim help and match helpers in tabs of their own. Boxes, names, health, the gun in
  hand, distance, skeletons, chams and flags (aiming at you, spawn shield, flagged by the game), a dim box
  where an enemy was last seen, off-screen arrows, a radar, and enemy explosives, vehicles and airstrikes
  marked. Lock & fire snaps onto anyone in the circle and shoots with the gun's own trigger, aiming for
  each gun's own bullet drop and flight time, scoping in first when the target is further than the hip
  can hit, and going for the chest at long range; or an aim assist on a key and a triggerbot of their own.
  Auto vote for the modes and maps you like, quest rewards claimed, and the game's pop-ups shut. The game
  marks aim it does not like for everyone to see: Lock & fire switches itself off when that happens. Every
  switch is off by default but the one that shuts the pop-ups.
- **Bee Swarm Simulator**: an auto farm in tabs of its own, all of it on one Full auto button. It learns
  each field's pollen rate and farms where it earns most, running inside a field like a player and gliding
  only between places; it takes the tokens, goes to sprouts and puffshrooms, makes honey at the pad, hatches
  every egg into the hive, buys and wears the next tool, bag and sprinkler, takes and turns in every NPC's
  quests, uses dispensers, and collects the map's treasures and hidden stickers. A Monsters tab times every
  mob and boss and hunts the ones your bees can take for their loot, keeping away from all of them at once;
  the farm stays out of a field with a Vicious Bee or anything too strong. A lighter-game switch, the
  session's numbers, and reports to your own Discord webhook. Robux and trades are never touched.
  Tokens are taken near instantly in the order that pays most, before each one runs out; tokens thrown up out of
  reach are flown to; a field full of tokens is swept in a rush, and a heap of them in another field is fetched.
  It walks round trees, pots and fences and never stays stuck. A Crafting section runs the Blender: it orders
  what you pick and collects it when it is done.
  Planters are grown where they grow best for the nectar you have least of, harvested and planted again; items,
  dice and boosts are used on their own cooldowns, quests get the items, goo and toys they ask for, and what you
  pick is kept in stock. Bosses (Mondo Chick, King Beetle, Tunnel Bear, Coconut Crab, Stump Snail and more) and
  Vicious Bees on a night patrol are fought from out of reach; the Ant Challenge is played for you, dodging every
  ant. The farm follows boosted fields, blooms by petal colour, your field balloon and fireflies; Micro-Converters
  make honey without the trip home. Badge tickets and inbox stickers are claimed, a new amulet is kept only when it
  is better, and a Travel tab takes you anywhere in one press. It never walks into the Trade Hub's portal.
- **Steal An Egg**: an auto farm. It steals eggs past the guards, plants and hatches them, wears the best
  and rides the treadmill for speed; it walks for real at the speed the server allows (one account went
  from 0 to 721 money a second without losing an egg).
- **Snipe For Animals**: an auto farm in tabs of its own. Every shot taken the moment the lock is ready,
  range training with every x2 taken, pets, the shop, bounties and rewards; the game's pop-ups shut.
- **Build an AI**: an auto farm that plays the whole game: it builds machines from the best parts only (every
  card, stick, supply and fan the strongest the shop sells, never a weaker one), wires them, trains the model
  and fixes every glitch, resets breakers, and moves up from the garage to the big warehouse. From the Loft on it
  builds six-card open frames and takes the old towers apart for them; in the warehouses, racks of server nodes
  with the splitters, strips, switches and AC the room needs. In the big warehouse it has the liquid loop fitted,
  bolts liquid racks, plugs their power, network and coolant hoses, fills them with Corbel L8 nodes, and sells
  the old air-cooled racks as the new ones take over. A Connections card checks every rack, node and rig all the
  time, says what is missing where, and puts it right. Leads are taken out of their boxes and spare ones sold; a
  bay with something in it is cleared or skipped; nothing is bought or tried for ever. Help a mate: stand on a
  friend's lot and it works theirs, with their cash and what they allow. Robux is never asked for.
- **Blade Ball**: an auto parry and more, in tabs of their own. It parries by pressing your own Block key, so
  the game's own parry runs as if you pressed it, timed on the ball's real path: the hub reads how the server
  steers the ball, so a curved shot, and a fast straight one that swerves late, are timed where they will
  really arrive. Up close it presses again the moment a parry lands. A triggerbot for balls handed to you up
  close, clash spam, a Slashes of Fury burst, a wait while Infinity, Time Hole, Freeze or a Singularity holds
  the ball, Forcefield, Pull, Death Slash and Phantom handled, and your ability as a last save. Auto curve
  picks who gets the ball (the one with least time to react, nearest, farthest, random, or a name you type)
  without ever moving your view, and in a 1v1 can bend your shot up, sideways or back. Auto move and jumps
  if you want them. Presets, timing jitter, parry accuracy and a hit chance if you want it to look human.
  Ball ESP with its target and a time-to-impact readout, playtime rewards and free wheel spins claimed
  (never a paid spin), and any sword in the game on your character, seen only by you. Auto parry is on by
  default.
- **Adopt Me!**: an auto farm for the whole game. The gingerbread on the main map: all 160 pieces every
  round, taken the moment a round starts, the pile cashed in, and presents given to players in the server
  for more. Every need of every pet you have out, and your own as a baby: food, drink, bath, sleep, potty,
  walks and rides, school, the salon, parties, camping, mystery needs and more, each done the game's own way
  by teleport. Most bucks puts it all on at once. Free claims taken (advent, achievements, daily tasks,
  paychecks), eggs, gifts and potions if you want them, neons, the pet pen, trades with your own accounts, a
  licence quiz solver and a Discord webhook. The game's pop-ups are shut and its questions answered for you:
  never yes to a trip away or anything that costs. Robux is never asked for.
  The gingerbread sweep plans a short route over the rink, stands on the ice at every stop, never drops you in
  the void, sends a refused piece again on the spot and slows down by itself on a busy server; it says so when
  today's gingerbread limit is reached. No white loading screens on the hub's own trips, and eating and drinking
  as a baby go through without the "Feed Me / Feed Pet" question stopping them.
- **Keys** and **Settings**: every key on a keyboard you can click, themes, scale, configs, and share
  codes that give someone else your whole setup exactly as it runs (a code that was cut short or damaged
  in a paste says so).

Rest the mouse on any control and it says what it does.

## Settings

A fresh install starts with the author's own setup. Anything you change is saved on your
machine, in `BasedHub/prefs.json` and `BasedHub/config/`, and an update never touches those: what
you saved always wins. The look you give a game (sky, colour grade, your character, lighting, zoom)
stays in that game, in `BasedHub/visuals/`: Settings › On screen › Visuals stay in their game.

## Files

The loader writes `BasedHub.lua` and the folder `BasedHub/` in the executor's workspace, and
nothing else. Delete both to remove it.

It needs an executor that can store files (`writefile`, `readfile`, `getcustomasset`). Without
that the hub still runs, in Roblox's own fonts and without its interface sounds.

## Use at your own risk

Running scripts in Roblox is against its terms of use, and a game can ban an account for it.
Nothing here promises otherwise.

## Credits

Fonts, icons and sounds are other people's work under open licences: see [CREDITS.md](CREDITS.md).
