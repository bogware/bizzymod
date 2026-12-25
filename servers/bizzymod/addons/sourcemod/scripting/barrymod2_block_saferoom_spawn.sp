#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

// [barrymod2 #14] Block SI from materializing inside the END saferoom while its
// door is closed. L4D_OnSpawnSpecial fires ONLY for bot spawns, not player
// ghosts, so the correct block point is L4D_OnMaterializeFromGhostPre.
//
// v1.2 fix: v1.0/v1.1 matched nav spawn attribute 64, which is NAV_SPAWN_FINALE,
// not the checkpoint flag (2048), and blocked whenever ANY checkpoint door on the
// map was closed. So on finale maps every finale-area nav square refused spawns
// before the finale started ("You cannot spawn inside the closed saferoom" all
// around the c10m5 lakehouse). Now we ask left4dhooks whether the position is
// really inside the last checkpoint and check only that checkpoint's door.

// prop_door_rotating_checkpoint m_eDoorState: 0 = DOOR_STATE_CLOSED.
#define DOOR_STATE_CLOSED 0

ConVar g_cvEnable;
bool g_bFinaleStarted;

public Plugin myinfo =
{
    name        = "barrymod2 Block SI Spawn Through Closed Saferoom Door",
    author      = "Bizzy",
    description = "Blocks SI from materializing inside the end saferoom while its door is closed.",
    version     = "1.2",
    url         = "https://github.com/draxios/bizzymod"
};

public void OnPluginStart()
{
    g_cvEnable = CreateConVar("barrymod2_block_saferoom_spawn", "1", "Block SI materialize inside the closed end saferoom.", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    HookEvent("finale_start",          Event_FinaleStart, EventHookMode_PostNoCopy);
    HookEvent("finale_radio_start",    Event_FinaleStart, EventHookMode_PostNoCopy);
    HookEvent("gauntlet_finale_start", Event_FinaleStart, EventHookMode_PostNoCopy);
    HookEvent("round_start",           Event_ResetFinale, EventHookMode_PostNoCopy);
    HookEvent("round_end",             Event_ResetFinale, EventHookMode_PostNoCopy);
}

public void OnMapStart()
{
    g_bFinaleStarted = false;
}

void Event_FinaleStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bFinaleStarted = true;
}

void Event_ResetFinale(Event event, const char[] name, bool dontBroadcast)
{
    g_bFinaleStarted = false;
}

// Pre-hook: return Plugin_Handled to stop the SI popping out of ghost here.
public Action L4D_OnMaterializeFromGhostPre(int client)
{
    if (!g_cvEnable.BoolValue || g_bFinaleStarted)
        return Plugin_Continue;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || GetClientTeam(client) != 3)
        return Plugin_Continue;

    int door = L4D_GetCheckpointLast();
    if (door == -1 || !IsValidEntity(door))
        return Plugin_Continue;  // finale map / no end saferoom door
    if (GetEntProp(door, Prop_Send, "m_eDoorState") != DOOR_STATE_CLOSED)
        return Plugin_Continue;

    float pos[3];
    GetClientAbsOrigin(client, pos);
    if (!L4D_IsPositionInLastCheckpoint(pos))
        return Plugin_Continue;

    PrintHintText(client, "You cannot spawn inside the closed saferoom.");
    return Plugin_Handled;
}
