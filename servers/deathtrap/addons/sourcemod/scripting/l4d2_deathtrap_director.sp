/**
 * [L4D2] Deathtrap Director
 *
 * Scenario-driven, escalating, adaptive director for Bizzy's Deathtrap.
 *
 *  - Every round rolls a scenario ("The Swarm", "Tank Country", ...) that shapes
 *    horde size and pace, special-infected pressure, uncommon infected, extra
 *    tanks/witches and forced panic events. Never the same scenario twice in a row.
 *  - Intensity rises with map progress, with a final act near the saferoom.
 *  - Adaptive pressure reads team health every few seconds: harder while the team
 *    cruises, a little easier while it is falling apart.
 *  - Mercy: after repeated wipes on the same chapter the director eases off a
 *    little; it resets when the chapter changes.
 *  - Scarce supplies: culls field medkits, most pills/adrenaline/defibs, some
 *    ammo piles and all laser sights / special-ammo packs outside saferooms.
 *
 * Director values are intercepted through left4dhooks' script-value forwards, so
 * the overrides hold on every map and through finale/event scripts. Wherever the
 * map, another plugin or a finale asks for MORE than Deathtrap computes, the
 * larger value wins (capped), so scaling never compounds.
 *
 * Every number is a deathtrap_* cvar (cfg/sourcemod/l4d2_deathtrap_director.cfg).
 */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#define PLUGIN_VERSION "1.0.0"
#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define ZC_WITCH 7
#define ZC_TANK 8
#define MAX_EVENTS 32
#define CHAT_TAG "\x04[Deathtrap]\x01"

public Plugin myinfo =
{
	name        = "[L4D2] Deathtrap Director",
	author      = "Bizzymod",
	description = "Scenario-driven, escalating, adaptive director for Bizzy's Deathtrap",
	version     = PLUGIN_VERSION,
	url         = "https://github.com/bogware/bizzymod"
};

// ---------------------------------------------------------------- uncommons
#define UC_RIOT     (1 << 0)
#define UC_CEDA     (1 << 1)
#define UC_MUD      (1 << 2)
#define UC_CLOWN    (1 << 3)
#define UC_ROADCREW (1 << 4)
#define UC_FALLEN   (1 << 5)
#define UC_JIMMY    (1 << 6)
#define UC_COUNT    7

static const char g_sUncommonModel[UC_COUNT][] =
{
	"models/infected/common_male_riot.mdl",
	"models/infected/common_male_ceda.mdl",
	"models/infected/common_male_mud.mdl",
	"models/infected/common_male_clown.mdl",
	"models/infected/common_male_roadcrew.mdl",
	"models/infected/common_male_fallen_survivor.mdl",
	"models/infected/common_male_jimmy.mdl"
};

// ---------------------------------------------------------------- scenarios
enum struct Scenario
{
	char  name[32];
	char  tagline[96];
	float common;       // horde size multiplier
	float mega;         // mega-mob multiplier
	float mobPace;      // time between natural hordes (<1 = more often)
	float specials;     // special-infected count multiplier
	float siRespawn;    // special respawn interval (<1 = faster)
	int   dominator;    // extra dominators allowed at once
	float uncommon;     // chance a common becomes an uncommon
	int   uncommonSet;  // UC_* mask
	int   tanks;        // extra tanks this round
	int   witches;      // extra witches this round
	int   panics;       // forced panic events this round
	bool  slowBurn;     // quiet until the final act, then everything at once
}

#define SCENARIO_COUNT 8
Scenario g_Scenarios[SCENARIO_COUNT];

void BuildScenarios()
{
	//                      name                       tagline                                         common mega  pace  spec  sirsp dom uncom  set                                              tk wi pa slow
	SetScenario(0, "The Swarm",              "They came by the thousands.",                    1.70, 1.80, 0.55, 0.85, 1.00, 0, 0.08, UC_RIOT|UC_CEDA|UC_MUD|UC_CLOWN|UC_ROADCREW,     0, 0, 3, false);
	SetScenario(1, "Hunting Party",          "Something is stalking you. Stay together.",      0.85, 1.00, 1.00, 1.70, 0.50, 2, 0.03, UC_RIOT|UC_CEDA,                                 0, 1, 1, false);
	SetScenario(2, "Tank Country",           "The ground won't stop shaking.",                  1.00, 1.10, 0.90, 1.00, 0.90, 0, 0.05, UC_RIOT|UC_ROADCREW,                             2, 0, 1, false);
	SetScenario(3, "Witching Hour",          "Lights off. Don't startle the brides.",           1.15, 1.20, 0.90, 1.10, 0.90, 0, 0.05, UC_MUD|UC_CLOWN,                                 0, 7, 1, false);
	SetScenario(4, "Siege",                  "No rest. No retreat. No end.",                    1.35, 1.40, 0.35, 1.25, 0.75, 1, 0.06, UC_RIOT|UC_CEDA|UC_ROADCREW,                     1, 0, 5, false);
	SetScenario(5, "Riot Control",           "The quarantine failed. So did the riot police.",  1.25, 1.30, 0.80, 1.00, 1.00, 0, 0.35, UC_RIOT|UC_CEDA|UC_ROADCREW|UC_FALLEN,           0, 1, 2, false);
	SetScenario(6, "The Fallen",             "The ones who came before you. Armed. Hungry.",    1.20, 1.25, 0.85, 1.20, 0.85, 1, 0.25, UC_FALLEN|UC_JIMMY|UC_MUD,                       1, 1, 2, false);
	SetScenario(7, "Quiet Before the Storm", "It's too quiet.",                                 1.00, 1.00, 1.20, 0.90, 1.00, 0, 0.05, UC_RIOT|UC_CEDA|UC_MUD|UC_CLOWN|UC_FALLEN,       1, 1, 2, true);
}

void SetScenario(int i, const char[] name, const char[] tagline, float common, float mega, float pace,
                 float specials, float siRespawn, int dominator, float uncommon, int set,
                 int tanks, int witches, int panics, bool slowBurn)
{
	strcopy(g_Scenarios[i].name, sizeof(g_Scenarios[].name), name);
	strcopy(g_Scenarios[i].tagline, sizeof(g_Scenarios[].tagline), tagline);
	g_Scenarios[i].common      = common;
	g_Scenarios[i].mega        = mega;
	g_Scenarios[i].mobPace     = pace;
	g_Scenarios[i].specials    = specials;
	g_Scenarios[i].siRespawn   = siRespawn;
	g_Scenarios[i].dominator   = dominator;
	g_Scenarios[i].uncommon    = uncommon;
	g_Scenarios[i].uncommonSet = set;
	g_Scenarios[i].tanks       = tanks;
	g_Scenarios[i].witches     = witches;
	g_Scenarios[i].panics      = panics;
	g_Scenarios[i].slowBurn    = slowBurn;
}

// ---------------------------------------------------------------- cvars
ConVar g_cvEnable, g_cvAnnounce, g_cvDebug, g_cvForce;
ConVar g_cvCommonBase, g_cvCommonCap, g_cvMegaBase, g_cvMobBase;
ConVar g_cvSpecialsBase, g_cvSpecialsCap, g_cvSiRespawn, g_cvDominatorBase;
ConVar g_cvPerSurvivor;
ConVar g_cvAdaptive, g_cvPressureMax, g_cvReliefMax;
ConVar g_cvMercyWipes, g_cvMercyStep, g_cvMercyMax;
ConVar g_cvSupplies, g_cvPillsKeep, g_cvDefibKeep, g_cvAmmoKeep;
ConVar g_cvMaxExtraTanks;

// ---------------------------------------------------------------- state
int   g_iScenario = -1;
int   g_iLastScenario = -1;
bool  g_bLeftSafe;
bool  g_bFinale;
bool  g_bLastAct;
bool  g_bWipePending;
int   g_iWipes;
char  g_sMap[64];
float g_fProgress;
float g_fPressure;

// cached multipliers, recomputed every second
float g_fCommonMult = 1.0, g_fSpecialMult = 1.0, g_fPaceMult = 1.0, g_fRespawnMult = 1.0, g_fMegaMult = 1.0;
float g_fUncommonChance;
int   g_iUncommonSet;
int   g_iSpecialsNow = 4;

// scheduled events: progress threshold + kind
enum { EV_TANK = 1, EV_WITCH, EV_PANIC }
float g_fEventAt[MAX_EVENTS];
int   g_iEventKind[MAX_EVENTS];
int   g_iEventCount;
int   g_iEventNext;

StringMap g_hKeys;
enum
{
	K_COMMON = 1, K_MEGA, K_MOBMIN, K_MOBMAX, K_MOBMINTIME, K_MOBMAXTIME,
	K_MAXSPECIALS, K_DOMINATOR, K_SIRESPAWN, K_CLASSLIMIT,
	K_RELAXMIN, K_RELAXMAX, K_RELAXTHRESH, K_PEAKMIN, K_PEAKMAX
}


// ================================================================ setup
bool g_bLate;

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	g_bLate = late;
	return APLRes_Success;
}

public void OnPluginStart()
{
	BuildScenarios();

	g_cvEnable        = CreateConVar("deathtrap_enable", "1", "Enable the Deathtrap director.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvAnnounce      = CreateConVar("deathtrap_announce", "1", "Announce scenarios, the final act and mercy in chat.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvDebug         = CreateConVar("deathtrap_debug", "0", "Log director decisions to the SourceMod log.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvForce         = CreateConVar("deathtrap_force_scenario", "-1", "Force a scenario index every round (-1 = random). For testing.", FCVAR_NONE, true, -1.0, true, float(SCENARIO_COUNT - 1));

	g_cvCommonBase    = CreateConVar("deathtrap_common_base", "60", "Base common-infected limit for 4 survivors before scenario/escalation multipliers.", FCVAR_NONE, true, 10.0);
	g_cvCommonCap     = CreateConVar("deathtrap_common_cap", "150", "Hard ceiling for live common infected (set from load testing).", FCVAR_NONE, true, 30.0, true, 300.0);
	g_cvMegaBase      = CreateConVar("deathtrap_megamob_base", "80", "Base mega-mob (panic/crescendo horde) size.", FCVAR_NONE, true, 10.0);
	g_cvMobBase       = CreateConVar("deathtrap_mob_base", "35", "Base natural-horde size.", FCVAR_NONE, true, 5.0);

	g_cvSpecialsBase  = CreateConVar("deathtrap_specials_base", "5", "Base special infected alive at once (4 survivors).", FCVAR_NONE, true, 1.0);
	g_cvSpecialsCap   = CreateConVar("deathtrap_specials_cap", "14", "Hard ceiling for special infected alive at once.", FCVAR_NONE, true, 2.0, true, 28.0);
	g_cvSiRespawn     = CreateConVar("deathtrap_si_respawn", "14.0", "Base seconds before a dead special respawns.", FCVAR_NONE, true, 2.0);
	g_cvDominatorBase = CreateConVar("deathtrap_dominator_base", "3", "Base number of dominators (smoker/hunter/jockey/charger) allowed at once.", FCVAR_NONE, true, 1.0);

	g_cvPerSurvivor   = CreateConVar("deathtrap_scale_per_survivor", "0.08", "Extra horde/special scaling per survivor beyond 4.", FCVAR_NONE, true, 0.0, true, 1.0);

	g_cvAdaptive      = CreateConVar("deathtrap_adaptive", "1", "Adapt pressure to team health.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvPressureMax   = CreateConVar("deathtrap_pressure_max", "0.35", "Most extra pressure the adaptive layer adds while the team is cruising.", FCVAR_NONE, true, 0.0, true, 2.0);
	g_cvReliefMax     = CreateConVar("deathtrap_relief_max", "0.20", "Most relief the adaptive layer gives while the team is falling apart.", FCVAR_NONE, true, 0.0, true, 0.9);

	g_cvMercyWipes    = CreateConVar("deathtrap_mercy_wipes", "2", "Wipes on the same chapter before mercy starts (0 = never).", FCVAR_NONE, true, 0.0);
	g_cvMercyStep     = CreateConVar("deathtrap_mercy_step", "0.15", "Difficulty reduction per mercy level.", FCVAR_NONE, true, 0.0, true, 0.5);
	g_cvMercyMax      = CreateConVar("deathtrap_mercy_max", "0.30", "Maximum total mercy.", FCVAR_NONE, true, 0.0, true, 0.9);

	g_cvSupplies      = CreateConVar("deathtrap_scarce_supplies", "1", "Cull supplies outside saferooms at round start.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvPillsKeep     = CreateConVar("deathtrap_pills_keep", "0.35", "Fraction of field pills/adrenaline kept.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvDefibKeep     = CreateConVar("deathtrap_defib_keep", "0.25", "Fraction of field defibrillators kept.", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvAmmoKeep      = CreateConVar("deathtrap_ammo_keep", "0.60", "Fraction of field ammo piles kept.", FCVAR_NONE, true, 0.0, true, 1.0);

	g_cvMaxExtraTanks = CreateConVar("deathtrap_max_extra_tanks_alive", "2", "Most director-spawned tanks alive at the same time.", FCVAR_NONE, true, 0.0, true, 6.0);

	CreateConVar("deathtrap_version", PLUGIN_VERSION, "Deathtrap director version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
	AutoExecConfig(true, "l4d2_deathtrap_director");

	g_hKeys = new StringMap();
	g_hKeys.SetValue("CommonLimit", K_COMMON);
	g_hKeys.SetValue("MegaMobSize", K_MEGA);
	g_hKeys.SetValue("MobMinSize", K_MOBMIN);
	g_hKeys.SetValue("MobMaxSize", K_MOBMAX);
	g_hKeys.SetValue("MobSpawnMinTime", K_MOBMINTIME);
	g_hKeys.SetValue("MobSpawnMaxTime", K_MOBMAXTIME);
	g_hKeys.SetValue("MaxSpecials", K_MAXSPECIALS);
	g_hKeys.SetValue("DominatorLimit", K_DOMINATOR);
	g_hKeys.SetValue("SpecialRespawnInterval", K_SIRESPAWN);
	g_hKeys.SetValue("SmokerLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("BoomerLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("HunterLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("SpitterLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("JockeyLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("ChargerLimit", K_CLASSLIMIT);
	g_hKeys.SetValue("RelaxMinInterval", K_RELAXMIN);
	g_hKeys.SetValue("RelaxMaxInterval", K_RELAXMAX);
	g_hKeys.SetValue("IntensityRelaxThreshold", K_RELAXTHRESH);
	g_hKeys.SetValue("SustainPeakMinTime", K_PEAKMIN);
	g_hKeys.SetValue("SustainPeakMaxTime", K_PEAKMAX);

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("mission_lost", Event_MissionLost, EventHookMode_PostNoCopy);
	HookEvent("finale_start", Event_FinaleStart, EventHookMode_PostNoCopy);
	HookEvent("finale_radio_start", Event_FinaleStart, EventHookMode_PostNoCopy);

	RegConsoleCmd("sm_deathtrap", Cmd_Status, "Show the current Deathtrap scenario and director state.");
	RegAdminCmd("sm_dt_scenario", Cmd_Scenario, ADMFLAG_ROOT, "sm_dt_scenario <index|name> - switch the current round to a scenario (testing).");
	RegAdminCmd("sm_dt_event", Cmd_Event, ADMFLAG_ROOT, "sm_dt_event <tank|witch|panic> - fire a director event now (testing).");
	RegAdminCmd("sm_dt_addbots", Cmd_AddBots, ADMFLAG_ROOT, "sm_dt_addbots <count> - add survivor bots (load testing on an empty server).");
	RegAdminCmd("sm_dt_loadtest", Cmd_LoadTest, ADMFLAG_ROOT, "sm_dt_loadtest <count> - spawn commons near the survivors, ignoring limits (load testing).");

	CreateTimer(1.0, Timer_Tick, _, TIMER_REPEAT);
	CreateTimer(10.0, Timer_Adapt, _, TIMER_REPEAT);

	// Loaded mid-round (e.g. sm plugins reload): pick up the round in progress.
	if (g_bLate)
	{
		GetCurrentMap(g_sMap, sizeof(g_sMap));
		RollScenario();
		g_bLeftSafe = L4D_HasAnySurvivorLeftSafeArea();
	}
}

public void OnMapStart()
{
	for (int i = 0; i < UC_COUNT; i++)
		PrecacheModel(g_sUncommonModel[i], true);

	char map[64];
	GetCurrentMap(map, sizeof(map));
	// A wipe can reload the same map before round_start fires: keep the pending
	// wipe and the count across a same-map reload, reset both on a new chapter.
	if (!StrEqual(map, g_sMap))
	{
		strcopy(g_sMap, sizeof(g_sMap), map);
		g_iWipes = 0;
		g_bWipePending = false;
	}
}

// ================================================================ round flow
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	if (g_bWipePending)
	{
		g_iWipes++;
		g_bWipePending = false;
	}
	g_bLeftSafe = false;
	g_bFinale   = false;
	g_bLastAct  = false;
	g_fProgress = 0.0;
	g_fPressure = 0.0;
	RollScenario();
	if (g_cvSupplies.BoolValue)
		CreateTimer(3.0, Timer_CullSupplies, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_MissionLost(Event event, const char[] name, bool dontBroadcast)
{
	g_bWipePending = true;
}

public void Event_FinaleStart(Event event, const char[] name, bool dontBroadcast)
{
	g_bFinale = true;
}

public Action L4D_OnFirstSurvivorLeftSafeArea(int client)
{
	if (!g_cvEnable.BoolValue || g_iScenario < 0)
		return Plugin_Continue;
	g_bLeftSafe = true;
	Announce();
	return Plugin_Continue;
}

void RollScenario()
{
	int forced = g_cvForce.IntValue;
	int pick;
	if (forced >= 0 && forced < SCENARIO_COUNT)
	{
		pick = forced;
	}
	else
	{
		do { pick = GetRandomInt(0, SCENARIO_COUNT - 1); }
		while (pick == g_iLastScenario);
	}
	g_iLastScenario = pick;
	g_iScenario = pick;
	ScheduleEvents();
	Recompute();
	Dbg("round start on %s: scenario %d (%s), wipes=%d", g_sMap, pick, g_Scenarios[pick].name, g_iWipes);
}

void ScheduleEvents()
{
	g_iEventCount = 0;
	g_iEventNext = 0;
	Scenario s;
	s = g_Scenarios[g_iScenario];

	bool finaleMap = L4D_IsMissionFinalMap();
	int tanks = s.tanks;
	if (finaleMap && tanks > 1)
		tanks = 1;                           // finales bring their own tanks

	float lo = s.slowBurn ? 0.80 : 0.20, hi = s.slowBurn ? 0.95 : 0.88;
	for (int i = 0; i < tanks; i++)     AddEvent(GetRandomFloat(lo, hi), EV_TANK);
	for (int i = 0; i < s.witches; i++) AddEvent(GetRandomFloat(0.05, 0.92), EV_WITCH);
	lo = s.slowBurn ? 0.78 : 0.12;
	for (int i = 0; i < s.panics; i++)  AddEvent(GetRandomFloat(lo, 0.93), EV_PANIC);

	// insertion sort by threshold
	for (int i = 1; i < g_iEventCount; i++)
	{
		float a = g_fEventAt[i]; int k = g_iEventKind[i]; int j = i - 1;
		while (j >= 0 && g_fEventAt[j] > a)
		{
			g_fEventAt[j + 1] = g_fEventAt[j]; g_iEventKind[j + 1] = g_iEventKind[j]; j--;
		}
		g_fEventAt[j + 1] = a; g_iEventKind[j + 1] = k;
	}
}

void AddEvent(float at, int kind)
{
	if (g_iEventCount >= MAX_EVENTS) return;
	g_fEventAt[g_iEventCount] = at;
	g_iEventKind[g_iEventCount] = kind;
	g_iEventCount++;
}

void Announce()
{
	if (!g_cvAnnounce.BoolValue) return;
	Scenario s;
	s = g_Scenarios[g_iScenario];
	PrintHintTextToAll("DEATHTRAP: %s\n%s", s.name, s.tagline);
	PrintToChatAll("%s Tonight's horror: \x05%s\x01 - %s", CHAT_TAG, s.name, s.tagline);
	float mercy = Mercy();
	if (mercy > 0.0)
		PrintToChatAll("%s After %d wipes here, the director eases off by %d%%.", CHAT_TAG, g_iWipes, RoundToNearest(mercy * 100.0));
}

// ================================================================ the brain
public Action Timer_Tick(Handle timer)
{
	if (!g_cvEnable.BoolValue || g_iScenario < 0)
		return Plugin_Continue;

	if (g_bLeftSafe)
	{
		float maxFlow = L4D2Direct_GetMapMaxFlowDistance();
		if (maxFlow > 0.0)
		{
			float p = L4D2_GetFurthestSurvivorFlow() / maxFlow;
			if (p > g_fProgress) g_fProgress = p > 1.0 ? 1.0 : p;   // progress never goes backwards
		}

		if (!g_bLastAct && g_fProgress >= 0.80)
		{
			g_bLastAct = true;
			if (g_cvAnnounce.BoolValue)
			{
				if (g_Scenarios[g_iScenario].slowBurn)
					PrintToChatAll("%s \x05The storm breaks.\x01 Run.", CHAT_TAG);
				else
					PrintToChatAll("%s \x05Final act.\x01 Get to the saferoom.", CHAT_TAG);
			}
			Dbg("final act at %.2f", g_fProgress);
		}

		while (g_iEventNext < g_iEventCount && g_fProgress >= g_fEventAt[g_iEventNext])
		{
			DirectorEvent(g_iEventKind[g_iEventNext]);
			g_iEventNext++;
		}
	}

	Recompute();
	return Plugin_Continue;
}

float Mercy()
{
	int need = g_cvMercyWipes.IntValue;
	if (need <= 0 || g_iWipes < need) return 0.0;
	float m = g_cvMercyStep.FloatValue * float(g_iWipes - need + 1);
	float cap = g_cvMercyMax.FloatValue;
	return m > cap ? cap : m;
}

void Recompute()
{
	if (g_iScenario < 0) return;
	Scenario s;
	s = g_Scenarios[g_iScenario];

	int team = CountSurvivors(false);
	float teamScale = 1.0 + g_cvPerSurvivor.FloatValue * float(team > 4 ? team - 4 : 0);
	float escal = 0.80 + 0.45 * g_fProgress + (g_bLastAct ? 0.20 : 0.0);
	float slow = 1.0;
	if (s.slowBurn) slow = g_bLastAct ? 1.9 : 0.6;
	float press = 1.0 + g_fPressure;
	float mercy = 1.0 - Mercy();

	g_fCommonMult  = s.common * escal * slow * press * mercy * teamScale;
	g_fMegaMult    = s.mega * escal * slow * press * mercy * teamScale;
	g_fSpecialMult = s.specials * (0.90 + 0.35 * g_fProgress + (g_bLastAct ? 0.15 : 0.0)) * (s.slowBurn && !g_bLastAct ? 0.8 : 1.0)
	                 * press * mercy * (1.0 + 0.5 * (teamScale - 1.0));
	g_fPaceMult    = s.mobPace / (escal * press) / mercy;            // multiplies time between hordes
	g_fRespawnMult = s.siRespawn / (press * (0.9 + 0.3 * g_fProgress)) / mercy;
	g_fUncommonChance = s.uncommon * (g_bLastAct ? 1.5 : 1.0);
	g_iUncommonSet = s.uncommonSet;

	int sp = RoundToNearest(g_cvSpecialsBase.FloatValue * g_fSpecialMult);
	int cap = g_cvSpecialsCap.IntValue;
	g_iSpecialsNow = sp < 2 ? 2 : (sp > cap ? cap : sp);
}

int ComputeInt(int key, int current)
{
	int commonCap = g_cvCommonCap.IntValue;
	switch (key)
	{
		case K_COMMON:
		{
			int v = RoundToNearest(g_cvCommonBase.FloatValue * g_fCommonMult);
			return ClampMore(v, current, commonCap);
		}
		case K_MEGA:
		{
			int v = RoundToNearest(g_cvMegaBase.FloatValue * g_fMegaMult);
			return ClampMore(v, current, commonCap);
		}
		case K_MOBMIN:
		{
			int v = RoundToNearest(g_cvMobBase.FloatValue * 0.6 * g_fCommonMult);
			return ClampMore(v, current, commonCap);
		}
		case K_MOBMAX:
		{
			int v = RoundToNearest(g_cvMobBase.FloatValue * g_fCommonMult);
			return ClampMore(v, current, commonCap);
		}
		case K_MAXSPECIALS:
			return current > g_iSpecialsNow ? current : g_iSpecialsNow;
		case K_CLASSLIMIT:
		{
			int v = (g_iSpecialsNow + 3) / 4 + 1;               // enough of each class to fill MaxSpecials
			return current > v ? current : v;
		}
		case K_DOMINATOR:
		{
			int v = g_cvDominatorBase.IntValue + g_Scenarios[g_iScenario].dominator + (g_bLastAct ? 1 : 0);
			if (v > g_iSpecialsNow) v = g_iSpecialsNow;
			return current > v ? current : v;
		}
	}
	return current;
}

float ComputeFloat(int key, float current)
{
	switch (key)
	{
		case K_SIRESPAWN:
		{
			float v = g_cvSiRespawn.FloatValue * g_fRespawnMult;
			if (v < 3.0) v = 3.0;
			return v < current ? v : current;                  // faster wins
		}
		case K_MOBMINTIME, K_MOBMAXTIME:
		{
			float v = current * g_fPaceMult;
			return v < 15.0 ? 15.0 : v;
		}
		case K_RELAXMIN, K_RELAXMAX:
		{
			float v = current * 0.6 / (0.8 + 0.45 * g_fProgress);  // shorter breathers as the map goes on
			return v < 5.0 ? 5.0 : v;
		}
		case K_RELAXTHRESH:
			return current > 0.95 ? current : 0.95;              // the director relaxes only when you're truly overwhelmed
		case K_PEAKMIN, K_PEAKMAX:
			return current * 1.5;
	}
	return current;
}

int ClampMore(int computed, int current, int cap)
{
	int v = computed > current ? computed : current;
	return v > cap ? cap : v;
}

public Action L4D_OnGetScriptValueInt(const char[] key, int &retVal)
{
	if (!g_cvEnable.BoolValue || g_iScenario < 0) return Plugin_Continue;
	int k;
	if (!g_hKeys.GetValue(key, k)) return Plugin_Continue;
	int v;
	if (k == K_SIRESPAWN || k == K_MOBMINTIME || k == K_MOBMAXTIME || k == K_RELAXMIN || k == K_RELAXMAX || k == K_PEAKMIN || k == K_PEAKMAX)
		v = RoundToNearest(ComputeFloat(k, float(retVal)));
	else if (k == K_RELAXTHRESH)
		return Plugin_Continue;
	else
		v = ComputeInt(k, retVal);
	if (v == retVal) return Plugin_Continue;
	retVal = v;
	return Plugin_Handled;
}

public Action L4D_OnGetScriptValueFloat(const char[] key, float &retVal)
{
	if (!g_cvEnable.BoolValue || g_iScenario < 0) return Plugin_Continue;
	int k;
	if (!g_hKeys.GetValue(key, k)) return Plugin_Continue;
	float v;
	if (k == K_SIRESPAWN || k == K_MOBMINTIME || k == K_MOBMAXTIME || k == K_RELAXMIN || k == K_RELAXMAX
	    || k == K_RELAXTHRESH || k == K_PEAKMIN || k == K_PEAKMAX)
		v = ComputeFloat(k, retVal);
	else
		v = float(ComputeInt(k, RoundToNearest(retVal)));
	if (v == retVal) return Plugin_Continue;
	retVal = v;
	return Plugin_Handled;
}

// ================================================================ adaptive layer
public Action Timer_Adapt(Handle timer)
{
	if (!g_cvEnable.BoolValue || !g_cvAdaptive.BoolValue || !g_bLeftSafe)
		return Plugin_Continue;

	int n, down;
	float hp;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR) continue;
		n++;
		if (!IsPlayerAlive(i) || GetEntProp(i, Prop_Send, "m_isIncapacitated"))
		{
			down++;
			continue;
		}
		hp += float(GetClientHealth(i)) + GetEntPropFloat(i, Prop_Send, "m_healthBuffer");
	}
	if (n == 0) return Plugin_Continue;
	float avg = (n - down) > 0 ? hp / float(n - down) : 0.0;

	float before = g_fPressure;
	if (down == 0 && avg >= 70.0)
		g_fPressure += 0.06;                                    // cruising: turn it up
	else if (down * 2 >= n || avg < 35.0)
		g_fPressure -= 0.10;                                    // falling apart: brief relief
	else if (g_fPressure > 0.0)
		g_fPressure -= 0.02;                                    // drift back toward neutral
	else if (g_fPressure < 0.0)
		g_fPressure += 0.02;

	float pmax = g_cvPressureMax.FloatValue, rmax = -g_cvReliefMax.FloatValue;
	if (g_fPressure > pmax) g_fPressure = pmax;
	if (g_fPressure < rmax) g_fPressure = rmax;
	if (before != g_fPressure)
		Dbg("adapt: team=%d down=%d avg=%.0f -> pressure %.2f", n, down, avg, g_fPressure);
	return Plugin_Continue;
}

// ================================================================ events
void DirectorEvent(int kind)
{
	if (g_bFinale && (kind == EV_TANK || kind == EV_PANIC))
		return;                                                  // the finale is already its own event

	int anchor = RandomAliveSurvivor();
	if (anchor <= 0) return;
	float pos[3], ang[3];

	switch (kind)
	{
		case EV_TANK:
		{
			if (CountDirectorTanks() >= g_cvMaxExtraTanks.IntValue) return;
			if (L4D_GetRandomPZSpawnPosition(anchor, ZC_TANK, 10, pos))
			{
				L4D2_SpawnTank(pos, ang);
				if (g_cvAnnounce.BoolValue) PrintToChatAll("%s The ground is shaking...", CHAT_TAG);
				Dbg("event: tank at %.2f", g_fProgress);
			}
		}
		case EV_WITCH:
		{
			if (L4D_GetRandomPZSpawnPosition(anchor, ZC_WITCH, 10, pos))
			{
				ang[1] = GetRandomFloat(0.0, 360.0);
				L4D2_SpawnWitch(pos, ang);
				Dbg("event: witch at %.2f", g_fProgress);
			}
		}
		case EV_PANIC:
		{
			CheatCommand("director_force_panic_event");
			Dbg("event: panic at %.2f", g_fProgress);
		}
	}
}

int CountDirectorTanks()
{
	int c;
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_INFECTED && IsPlayerAlive(i)
		    && GetEntProp(i, Prop_Send, "m_zombieClass") == ZC_TANK)
			c++;
	return c;
}

int RandomAliveSurvivor()
{
	int list[MAXPLAYERS + 1], n;
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
			list[n++] = i;
	return n ? list[GetRandomInt(0, n - 1)] : 0;
}

int CountSurvivors(bool aliveOnly)
{
	int c;
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && (!aliveOnly || IsPlayerAlive(i)))
			c++;
	return c;
}

void CheatCommand(const char[] cmd)
{
	int flags = GetCommandFlags(cmd);
	SetCommandFlags(cmd, flags & ~FCVAR_CHEAT);
	ServerCommand("%s", cmd);
	ServerExecute();
	SetCommandFlags(cmd, flags);
}

// ================================================================ uncommon infected
public void OnEntityCreated(int entity, const char[] classname)
{
	if (g_fUncommonChance <= 0.0 || !g_bLeftSafe || !g_cvEnable.BoolValue) return;
	if (classname[0] != 'i' || !StrEqual(classname, "infected")) return;
	if (GetRandomFloat() >= g_fUncommonChance) return;

	int pool[UC_COUNT], n;
	for (int i = 0; i < UC_COUNT; i++)
		if (g_iUncommonSet & (1 << i)) pool[n++] = i;
	if (!n) return;
	// The model decides the uncommon type when the infected spawns.
	SetEntityModel(entity, g_sUncommonModel[pool[GetRandomInt(0, n - 1)]]);
}

// ================================================================ scarce supplies
public Action Timer_CullSupplies(Handle timer)
{
	int kits  = Cull("weapon_first_aid_kit_spawn", 0.0, true);
	kits     += Cull("weapon_first_aid_kit", 0.0, true);
	int pills = Cull("weapon_pain_pills_spawn", g_cvPillsKeep.FloatValue, false)
	          + Cull("weapon_adrenaline_spawn", g_cvPillsKeep.FloatValue, false);
	int defib = Cull("weapon_defibrillator_spawn", g_cvDefibKeep.FloatValue, false);
	int ammo  = Cull("weapon_ammo_spawn", g_cvAmmoKeep.FloatValue, false);
	int upg   = Cull("upgrade_laser_sight", 0.0, false)
	          + Cull("weapon_upgradepack_incendiary_spawn", 0.0, false)
	          + Cull("weapon_upgradepack_explosive_spawn", 0.0, false);
	Dbg("supplies culled on %s: kits=%d pills/adren=%d defibs=%d ammo=%d upgrades=%d", g_sMap, kits, pills, defib, ammo, upg);
	return Plugin_Stop;
}

// Removes entities of a class outside saferooms, keeping roughly `keep` of them.
int Cull(const char[] classname, float keep, bool keepFinale)
{
	int removed, ent = -1;
	while ((ent = FindEntityByClassname(ent, classname)) != -1)
	{
		if (HasEntProp(ent, Prop_Send, "m_hOwnerEntity") && GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") > 0)
			continue;                                            // carried by a survivor
		if (IsProtectedArea(ent, keepFinale))
			continue;
		if (keep > 0.0 && GetRandomFloat() < keep)
			continue;
		RemoveEntity(ent);
		removed++;
	}
	return removed;
}

bool IsProtectedArea(int ent, bool keepFinale)
{
	float pos[3];
	GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", pos);
	Address area = L4D_GetNearestNavArea(pos, 300.0, true, false, false);
	if (area == Address_Null)
		return true;                                             // unknown spot: leave it alone
	int attrs = L4D_GetNavArea_SpawnAttributes(area);
	if (attrs & view_as<int>(NAV_SPAWN_CHECKPOINT)) return true;
	if (keepFinale && (attrs & view_as<int>(NAV_SPAWN_FINALE))) return true;
	return false;
}

// ================================================================ commands
public Action Cmd_Status(int client, int args)
{
	if (g_iScenario < 0)
	{
		ReplyToCommand(client, "[Deathtrap] No round in progress.");
		return Plugin_Handled;
	}
	Scenario s;
	s = g_Scenarios[g_iScenario];
	ReplyToCommand(client, "[Deathtrap] %s - %s", s.name, s.tagline);
	int press = RoundToNearest(g_fPressure * 100.0);
	ReplyToCommand(client, "[Deathtrap] progress %d%%%s | pressure %s%d%% | mercy %d%% (wipes here: %d)",
		RoundToNearest(g_fProgress * 100.0), g_bLastAct ? " (final act)" : "",
		press >= 0 ? "+" : "", press, RoundToNearest(Mercy() * 100.0), g_iWipes);
	ReplyToCommand(client, "[Deathtrap] horde x%.2f (target %d, live %d) | specials %d | events %d/%d",
		g_fCommonMult, ComputeInt(K_COMMON, 0), CountCommons(), g_iSpecialsNow, g_iEventNext, g_iEventCount);
	return Plugin_Handled;
}

public Action Cmd_Scenario(int client, int args)
{
	if (args < 1)
	{
		for (int i = 0; i < SCENARIO_COUNT; i++)
			ReplyToCommand(client, "  %d: %s", i, g_Scenarios[i].name);
		return Plugin_Handled;
	}
	char arg[32];
	GetCmdArgString(arg, sizeof(arg));
	int pick = -1;
	if (IsCharNumeric(arg[0])) pick = StringToInt(arg);
	else
		for (int i = 0; i < SCENARIO_COUNT; i++)
			if (StrContains(g_Scenarios[i].name, arg, false) != -1) { pick = i; break; }
	if (pick < 0 || pick >= SCENARIO_COUNT)
	{
		ReplyToCommand(client, "[Deathtrap] Unknown scenario '%s'.", arg);
		return Plugin_Handled;
	}
	g_iScenario = pick;
	g_iLastScenario = pick;
	ScheduleEvents();
	Recompute();
	if (g_bLeftSafe) Announce();
	ReplyToCommand(client, "[Deathtrap] Scenario set to %s.", g_Scenarios[pick].name);
	return Plugin_Handled;
}

public Action Cmd_Event(int client, int args)
{
	char arg[16];
	GetCmdArg(1, arg, sizeof(arg));
	if (StrEqual(arg, "tank", false))       DirectorEvent(EV_TANK);
	else if (StrEqual(arg, "witch", false)) DirectorEvent(EV_WITCH);
	else if (StrEqual(arg, "panic", false)) DirectorEvent(EV_PANIC);
	else ReplyToCommand(client, "Usage: sm_dt_event <tank|witch|panic>");
	return Plugin_Handled;
}

public Action Cmd_AddBots(int client, int args)
{
	int count = args >= 1 ? GetCmdArgInt(1) : 4;
	if (count < 1) count = 1;
	if (count > 16) count = 16;
	for (int i = 0; i < count; i++)
		CheatCommand("sb_add");
	ReplyToCommand(client, "[Deathtrap] Requested %d survivor bots.", count);
	return Plugin_Handled;
}

public Action Cmd_LoadTest(int client, int args)
{
	int count = args >= 1 ? GetCmdArgInt(1) : 50;
	if (count < 1) count = 1;
	if (count > 300) count = 300;
	int anchor = RandomAliveSurvivor();
	if (anchor <= 0)
	{
		ReplyToCommand(client, "[Deathtrap] No living survivor to spawn around.");
		return Plugin_Handled;
	}
	int made;
	float pos[3];
	for (int i = 0; i < count; i++)
	{
		if (!L4D_GetRandomPZSpawnPosition(anchor, 1, 5, pos)) continue;
		int ent = CreateEntityByName("infected");
		if (ent == -1) break;
		TeleportEntity(ent, pos, NULL_VECTOR, NULL_VECTOR);
		DispatchSpawn(ent);
		ActivateEntity(ent);
		made++;
	}
	ReplyToCommand(client, "[Deathtrap] Spawned %d commons (live now: %d).", made, CountCommons());
	return Plugin_Handled;
}

int CountCommons()
{
	int c, ent = -1;
	while ((ent = FindEntityByClassname(ent, "infected")) != -1)
		c++;
	return c;
}

void Dbg(const char[] fmt, any ...)
{
	if (!g_cvDebug.BoolValue) return;
	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 2);
	LogMessage("%s", buf);
}
