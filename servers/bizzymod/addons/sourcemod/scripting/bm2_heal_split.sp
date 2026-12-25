#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

// [barrymod2] Medkit healing: the same total as bizzykits ("Temp Health
// Medkits": keep your temp health and add first_aid_heal_percent of what is
// missing), but the first bm2_heal_perm points of the gain are permanent and
// the rest is temporary health that decays like pills. Replaces bizzykits in
// barrymod2, so do not load both.

#define TEAM_SURVIVOR 2
#define SNAP_MAX_AGE  15.0

ConVar g_cvEnable;
ConVar g_cvPerm;
ConVar g_cvHealPct;
ConVar g_cvDecay;

int   g_iPrePerm[MAXPLAYERS + 1];
int   g_iPreTemp[MAXPLAYERS + 1];
float g_fSnapTime[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name        = "barrymod2 Medkit Permanent/Temporary Split",
    author      = "Bizzy",
    description = "Medkits give a capped amount of permanent health; the rest is temporary.",
    version     = "1.1",
    url         = "https://github.com/draxios/bizzymod"
};

public void OnPluginStart()
{
    g_cvEnable  = CreateConVar("bm2_heal_split", "1", "Split medkit healing into permanent and temporary health.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvPerm    = CreateConVar("bm2_heal_perm", "40", "Most permanent health a medkit can restore; the rest is temporary.", FCVAR_NOTIFY, true, 0.0, true, 100.0);
    g_cvHealPct = FindConVar("first_aid_heal_percent");
    g_cvDecay   = FindConVar("pain_pills_decay_rate");

    HookEvent("heal_begin",   Event_Snapshot);
    HookEvent("heal_end",     Event_Snapshot);
    HookEvent("heal_success", Event_HealSuccess);
}

// Record every survivor's health just before a heal lands. heal_end normally
// fires right before heal_success; heal_begin is the fallback.
public void Event_Snapshot(Event event, const char[] name, bool dontBroadcast)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
        {
            g_iPrePerm[i] = GetClientHealth(i);
            g_iPreTemp[i] = GetTempHealth(i);
            g_fSnapTime[i] = GetGameTime();
        }
    }
}

public void Event_HealSuccess(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_cvEnable.BoolValue)
        return;
    int client = GetClientOfUserId(event.GetInt("subject"));
    if (client < 1 || !IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR || !IsPlayerAlive(client))
        return;

    int maxhp = GetEntProp(client, Prop_Data, "m_iMaxHealth");
    int prePerm, preTemp;
    if (GetGameTime() - g_fSnapTime[client] <= SNAP_MAX_AGE)
    {
        prePerm = g_iPrePerm[client];
        preTemp = g_iPreTemp[client];
    }
    else
    {
        // No snapshot: work back from the engine's own heal.
        prePerm = GetClientHealth(client) - event.GetInt("health_restored");
        preTemp = 0;
    }
    if (prePerm < 1)
        prePerm = 1;

    float pct = (g_cvHealPct == null) ? 0.8 : g_cvHealPct.FloatValue;
    int missing = maxhp - prePerm - preTemp;
    int gain = missing > 0 ? RoundToCeil(float(missing) * pct) : 0;

    int permGain = gain < g_cvPerm.IntValue ? gain : g_cvPerm.IntValue;
    int newPerm = prePerm + permGain;
    if (newPerm > maxhp)
        newPerm = maxhp;
    int newTemp = preTemp + gain - permGain;
    if (newPerm + newTemp > maxhp)
        newTemp = maxhp - newPerm;
    if (newTemp < 0)
        newTemp = 0;

    SetEntProp(client, Prop_Send, "m_currentReviveCount", 0);
    SetEntityHealth(client, newPerm);
    SetEntPropFloat(client, Prop_Send, "m_healthBuffer", float(newTemp));
    SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", GetGameTime());
    g_fSnapTime[client] = 0.0;
}

int GetTempHealth(int client)
{
    float decay = (g_cvDecay == null) ? 0.27 : g_cvDecay.FloatValue;
    float t = GetEntPropFloat(client, Prop_Send, "m_healthBuffer")
            - (GetGameTime() - GetEntPropFloat(client, Prop_Send, "m_healthBufferTime")) * decay;
    return t > 0.0 ? RoundToFloor(t) : 0;
}
