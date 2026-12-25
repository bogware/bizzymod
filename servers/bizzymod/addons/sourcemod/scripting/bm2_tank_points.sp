#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

// [barrymod2] Distance points during a tank, adapted from ZoneMod's
// "L4D2 No Tank Rush" (l4d_tank_rush). While a tank is alive, distance points
// are frozen at the tank percentage. Progress a survivor makes past that point
// earns half points. Normal scoring returns when every tank is dead or a
// survivor reaches the end saferoom.
//
// Distance works through the versus max completion score: each survivor's
// distance is held at its highest value, so setting the score to 0 freezes it,
// and scaling it down pays a reduced rate for progress past the anchor.

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define ZC_TANK       8

ConVar g_cvEnable;
ConVar g_cvPastRate;

bool   g_bFrozen;
bool   g_bPastNotified;
int    g_iFullScore;
float  g_fAnchor;
Handle g_hTimer;

public Plugin myinfo =
{
    name        = "barrymod2 Tank Distance Points",
    author      = "Bizzy",
    description = "Freezes distance points during a tank, with reduced points past the tank percentage.",
    version     = "1.0",
    url         = "https://github.com/draxios/bizzymod"
};

public void OnPluginStart()
{
    g_cvEnable   = CreateConVar("bm2_tank_points", "1", "Freeze distance points while a tank is alive.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvPastRate = CreateConVar("bm2_tank_points_past_rate", "0.5", "Share of normal distance points earned past the tank percentage while the tank lives.", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    HookEvent("round_start",  Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("round_end",    Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("tank_spawn",   Event_TankSpawn, EventHookMode_PostNoCopy);
    HookEvent("player_death", Event_PlayerDeath);
}

public void OnPluginEnd()
{
    Unfreeze(false, "");
}

public void OnMapEnd()
{
    // NO_MAPCHANGE timers are already gone; put the score back so a map that
    // ends with a tank alive cannot carry a frozen score into the next one.
    g_hTimer = null;
    if (g_bFrozen)
    {
        g_bFrozen = false;
        L4D_SetVersusMaxCompletionScore(g_iFullScore);
    }
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    Unfreeze(false, "");
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    StopTimer();
}

void Event_TankSpawn(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_cvEnable.BoolValue || g_bFrozen || !L4D_IsVersusMode())
        return;

    g_iFullScore = L4D_GetVersusMaxCompletionScore();
    if (g_iFullScore <= 0)
        return;

    float anchor = FurthestFraction();
    int round = GameRules_GetProp("m_bInSecondHalfOfRound") ? 1 : 0;
    float tankPct = L4D2Direct_GetVSTankFlowPercent(round);
    if (tankPct > anchor && tankPct < 1.0)
        anchor = tankPct;
    g_fAnchor = anchor;

    g_bFrozen = true;
    g_bPastNotified = false;
    L4D_SetVersusMaxCompletionScore(0);
    PrintToChatAll("\x04[barrymod2]\x01 Tank is up: distance points are frozen. Pushing past the tank earns half points.");

    StopTimer();
    g_hTimer = CreateTimer(0.5, Timer_Update, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (g_bFrozen && client > 0 && IsClientInGame(client) && GetClientTeam(client) == TEAM_INFECTED
        && GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_TANK)
        CreateTimer(0.1, Timer_CheckTanks, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnClientDisconnect(int client)
{
    if (g_bFrozen && IsClientInGame(client) && GetClientTeam(client) == TEAM_INFECTED
        && GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_TANK)
        CreateTimer(0.1, Timer_CheckTanks, _, TIMER_FLAG_NO_MAPCHANGE);
}

Action Timer_CheckTanks(Handle timer)
{
    if (g_bFrozen && !IsAnyTankAlive())
        Unfreeze(true, "Tank is dead: distance points are back to normal.");
    return Plugin_Stop;
}

Action Timer_Update(Handle timer)
{
    if (!g_bFrozen)
    {
        g_hTimer = null;
        return Plugin_Stop;
    }
    if (AnySurvivorInEndSaferoom())
    {
        g_hTimer = null;
        Unfreeze(true, "A survivor reached the saferoom: distance points are back to normal.");
        return Plugin_Stop;
    }

    float f = FurthestFraction();
    if (f <= g_fAnchor)
    {
        L4D_SetVersusMaxCompletionScore(0);
        return Plugin_Continue;
    }

    // Distance = fraction * score, so pick the score that pays the anchor in
    // full plus a reduced share of the distance past it.
    float pays = g_fAnchor + g_cvPastRate.FloatValue * (f - g_fAnchor);
    L4D_SetVersusMaxCompletionScore(RoundToFloor(float(g_iFullScore) * pays / f));

    if (!g_bPastNotified)
    {
        g_bPastNotified = true;
        PrintToChatAll("\x04[barrymod2]\x01 Survivors are past the tank: distance now pays half points.");
    }
    return Plugin_Continue;
}

public Action L4D2_OnEndVersusModeRound(bool countSurvivors)
{
    if (g_bFrozen && AnySurvivorInEndSaferoom())
        Unfreeze(false, "");
    return Plugin_Continue;
}

void Unfreeze(bool announce, const char[] msg)
{
    StopTimer();
    if (!g_bFrozen)
        return;
    g_bFrozen = false;
    L4D_SetVersusMaxCompletionScore(g_iFullScore);
    if (announce)
        PrintToChatAll("\x04[barrymod2]\x01 %s", msg);
}

void StopTimer()
{
    if (g_hTimer != null)
    {
        KillTimer(g_hTimer);
        g_hTimer = null;
    }
}

float FurthestFraction()
{
    float maxFlow = L4D2Direct_GetMapMaxFlowDistance();
    if (maxFlow <= 0.0)
        return 0.0;
    float f = L4D2_GetFurthestSurvivorFlow() / maxFlow;
    if (f < 0.0) f = 0.0;
    if (f > 1.0) f = 1.0;
    return f;
}

bool AnySurvivorInEndSaferoom()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i)
            && !GetEntProp(i, Prop_Send, "m_isIncapacitated") && L4D_IsInLastCheckpoint(i))
            return true;
    }
    return false;
}

bool IsAnyTankAlive()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == TEAM_INFECTED && IsPlayerAlive(i)
            && GetEntProp(i, Prop_Send, "m_zombieClass") == ZC_TANK)
            return true;
    }
    return false;
}
