# servers/deathtrap — Bizzy's Deathtrap

Bizzy's Campaign rebuilt to be brutal: **Realism mode on Expert**, scarce supplies,
one incap before black-and-white, and a director that plays a different scenario
every round. Up to 16 survivors (bots fill to 4). Public.

Placement: the prod host, game port **27017/udp** (Moonland's former slot).

## What makes it hard

| Layer | Where | What |
|---|---|---|
| Realism + Expert | launch `+mp_gamemode realism`, `server1.cfg` | No outlines or item glows, the Witch kills instantly, no rescue closets. `sv_gametypes "realism"` keeps Coop lobbies out; difficulty votes are off. |
| Survival rules | `server1.cfg` | One incap, then black-and-white; faster bleed-out. |
| Scarce supplies | director plugin | Field medkits removed (saferoom and finale kits stay); most pills, adrenaline and defibs, some ammo piles, and all laser sights and special-ammo packs removed. |
| The director | `l4d2_deathtrap_director` | Scenario per round, escalation, final act, adaptive pressure, mercy. |

## The director

`addons/sourcemod/scripting/l4d2_deathtrap_director.sp` (loaded by `cfg/deathtrap.cfg`,
tuned by `cfg/sourcemod/l4d2_deathtrap_director.cfg`). It intercepts the Director's
script values through left4dhooks, so it applies on every map and through finales.
Wherever a map, finale or other plugin asks for more than Deathtrap computes, the
larger value wins (capped), so scaling never compounds.

- **Scenarios** (never the same twice in a row): The Swarm, Hunting Party, Tank
  Country, Witching Hour, Siege, Riot Control, The Fallen, Quiet Before the Storm.
  Each sets horde size and pace, special-infected pressure, uncommon infected,
  extra tanks and witches, and forced panic events. Announced when the team leaves
  the saferoom.
- **Escalation:** harder as the team moves through the map; a final act at 80%.
- **Adaptive pressure:** every 10 s, harder while the team is healthy, a short
  breather while it is falling apart.
- **Mercy:** after 2 wipes on the same chapter, -15%; -30% from the third. Resets on
  a new chapter.

Commands: `!deathtrap` (anyone) shows the scenario, progress and limits.
`sm_dt_scenario <name|index>` and `sm_dt_event <tank|witch|panic>` are root-only
testing tools.

## Deploying

Same manual flow as Campaign (`deploy.env` is a copy of Campaign's). The compiled
`l4d2_deathtrap_director.smx` is committed; rebuild it with SourceMod 1.12 and the
zonemod v1.0.0 left4dhooks include.

## Stats

Reports to `bizzymod_stats` under its own server id. Deathtrap is much harder than
the rest of the fleet, so its numbers are meant to be shown separately on
bizzymod.com rather than mixed into fleet leaderboards.
