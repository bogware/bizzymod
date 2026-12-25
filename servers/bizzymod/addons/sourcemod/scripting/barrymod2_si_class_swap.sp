#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

// [barrymod2 #3] Boomer and Spitter ghosts can swap class with !boomer / !spitter.
// v2.0: no longer limited to tank fights. Becoming a Boomer is blocked while
// another Boomer is in play and for barrymod2_si_class_swap_boomer_cd seconds
// after the last spawned Boomer was alive. Class limits (z_versus_*_limit) hold.

#define ZC_BOOMER  2
#define ZC_SPITTER 4

ConVar g_cvEnable;
ConVar g_cvCooldown;
ConVar g_cvBoomerCd;
ConVar g_cvBoomerLimit;
ConVar g_cvSpitterLimit;

float g_fNextSwap[MAXPLAYERS + 1];
bool  g_bHinted[MAXPLAYERS + 1];
float g_fLastBoomerAlive = -1000.0;

public Plugin myinfo =
{
    name        = "barrymod2 SI Boomer/Spitter Swap",
    author      = "Bizzy",
    description = "Lets a Boomer or Spitter ghost swap class, with a Boomer cooldown.",
    version     = "2.0",
    url         = "https://github.com/draxios/bizzymod"
};

public void OnPluginStart()
{
    g_cvEnable   = CreateConVar("barrymod2_si_class_swap_tank", "1", "Allow Boomer/Spitter ghosts to swap class.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvCooldown = CreateConVar("barrymod2_si_class_swap_cooldown", "3", "Seconds between class swaps per player.", FCVAR_NOTIFY, true, 0.0, true, 60.0);
    g_cvBoomerCd = CreateConVar("barrymod2_si_class_swap_boomer_cd", "40", "Seconds after the last spawned Boomer before anyone can swap to Boomer.", FCVAR_NOTIFY, true, 0.0, true, 120.0);

    g_cvBoomerLimit  = FindConVar("z_versus_boomer_limit");
    g_cvSpitterLimit = FindConVar("z_versus_spitter_limit");

    RegConsoleCmd("sm_boomer",  Cmd_Boomer,  "Swap your Spitter ghost to a Boomer.");
    RegConsoleCmd("sm_spitter", Cmd_Spitter, "Swap your Boomer ghost to a Spitter.");

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    CreateTimer(1.0, Timer_TrackBoomer, _, TIMER_REPEAT);
}

public void OnMapStart()
{
    g_fLastBoomerAlive = -1000.0;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_fLastBoomerAlive = -1000.0;
    for (int i = 1; i <= MaxClients; i++)
    {
        g_fNextSwap[i] = 0.0;
        g_bHinted[i] = false;
    }
}

public void OnClientDisconnect(int client)
{
    g_fNextSwap[client] = 0.0;
    g_bHinted[client] = false;
}

// Remember the last moment a spawned (non-ghost) Boomer was alive.
public Action Timer_TrackBoomer(Handle timer)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 3 && IsPlayerAlive(i)
            && !IsGhost(i) && GetEntProp(i, Prop_Send, "m_zombieClass") == ZC_BOOMER)
        {
            g_fLastBoomerAlive = GetGameTime();
            break;
        }
    }
    return Plugin_Continue;
}

public void L4D_OnEnterGhostState(int client)
{
    if (!g_cvEnable.BoolValue || g_bHinted[client] || IsFakeClient(client))
        return;
    int cls = GetEntProp(client, Prop_Send, "m_zombieClass");
    if (cls == ZC_BOOMER || cls == ZC_SPITTER)
    {
        g_bHinted[client] = true;
        PrintToChat(client, "[barrymod2] As a Boomer or Spitter ghost you can type !boomer or !spitter to swap.");
    }
}

public Action Cmd_Boomer(int client, int args)  { SwapClass(client, ZC_BOOMER);  return Plugin_Handled; }
public Action Cmd_Spitter(int client, int args) { SwapClass(client, ZC_SPITTER); return Plugin_Handled; }

void SwapClass(int client, int newClass)
{
    if (!g_cvEnable.BoolValue)
        return;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || GetClientTeam(client) != 3 || !IsPlayerAlive(client))
        return;
    if (!IsGhost(client))
    {
        PrintToChat(client, "[barrymod2] You must be a ghost (not spawned) to swap class.");
        return;
    }
    int cur = GetEntProp(client, Prop_Send, "m_zombieClass");
    if (cur != ZC_BOOMER && cur != ZC_SPITTER)
    {
        PrintToChat(client, "[barrymod2] Only Boomer and Spitter can swap.");
        return;
    }
    if (cur == newClass)
        return;
    if (GetGameTime() < g_fNextSwap[client])
    {
        PrintToChat(client, "[barrymod2] Swap on cooldown.");
        return;
    }

    ConVar limit = (newClass == ZC_BOOMER) ? g_cvBoomerLimit : g_cvSpitterLimit;
    int max = (limit == null) ? 1 : limit.IntValue;
    if (CountClass(newClass, client) >= max)
    {
        PrintToChat(client, "[barrymod2] There is already a %s in play.", newClass == ZC_BOOMER ? "Boomer" : "Spitter");
        return;
    }

    if (newClass == ZC_BOOMER)
    {
        float wait = g_cvBoomerCd.FloatValue - (GetGameTime() - g_fLastBoomerAlive);
        if (wait > 0.0)
        {
            PrintToChat(client, "[barrymod2] Boomer available in %d seconds.", RoundToCeil(wait));
            return;
        }
    }

    L4D_SetClass(client, newClass);

    g_fNextSwap[client] = GetGameTime() + g_cvCooldown.FloatValue;
    PrintToChat(client, "[barrymod2] Swapped to %s.", newClass == ZC_BOOMER ? "Boomer" : "Spitter");
}

int CountClass(int cls, int exclude)
{
    int n;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != exclude && IsClientInGame(i) && GetClientTeam(i) == 3 && IsPlayerAlive(i)
            && GetEntProp(i, Prop_Send, "m_zombieClass") == cls)
            n++;
    }
    return n;
}

bool IsGhost(int client)
{
    return GetEntProp(client, Prop_Send, "m_isGhost") == 1;
}
