/* steamhost.exe: the role Proton's steam.exe plays. Publishes the lsteamclient bridge
 * where steam_api64.dll looks for Steam, after proving the native macOS client answers
 * through it with a logged-on user, then runs the given command and exits with it.
 *   steamhost.exe --probe <steam_api64.dll>   run real SteamAPI_Init and print results */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#define LOG(...) do { fprintf(stderr, "[steamhost] " __VA_ARGS__); fputc('\n', stderr); fflush(stderr); } while (0)
static char dll[MAX_PATH];
static int publish(void)
{
    HKEY k; DWORD pid = GetCurrentProcessId();
    if (RegCreateKeyExA(HKEY_CURRENT_USER, "Software\\Valve\\Steam\\ActiveProcess", 0, 0, 0, KEY_ALL_ACCESS, 0, &k, 0)) return 0;
    RegSetValueExA(k, "pid", 0, REG_DWORD, (BYTE *)&pid, 4);
    RegSetValueExA(k, "SteamClientDll64", 0, REG_SZ, (BYTE *)dll, strlen(dll) + 1);
    RegCloseKey(k);
    return 1;
}
static int probe(const char *api)
{
    char err[1024] = "";
    HMODULE m = LoadLibraryA(api);
    if (!m) { LOG("cannot load %s: %lu", api, GetLastError()); return 2; }
    int (*init)(char *) = (void *)GetProcAddress(m, "SteamAPI_InitFlat");
    int (*running)(void) = (void *)GetProcAddress(m, "SteamAPI_IsSteamRunning");
    LOG("SteamAPI_IsSteamRunning = %d", running() & 0xff);
    int r = init(err);
    LOG("SteamAPI_InitFlat = %d %s", r, err);
    if (r) return 1;
    void *user = ((void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUser_v023"))();
    void *apps = ((void *(*)(void))GetProcAddress(m, "SteamAPI_SteamApps_v008"))();
    void *utils = ((void *(*)(void))GetProcAddress(m, "SteamAPI_SteamUtils_v010"))();
    LOG("BLoggedOn = %d", ((int (*)(void *))GetProcAddress(m, "SteamAPI_ISteamUser_BLoggedOn"))(user) & 0xff);
    LOG("GetAppID = %u", ((unsigned (*)(void *))GetProcAddress(m, "SteamAPI_ISteamUtils_GetAppID"))(utils));
    LOG("BIsSubscribed = %d", ((int (*)(void *))GetProcAddress(m, "SteamAPI_ISteamApps_BIsSubscribed"))(apps) & 0xff);
    ((void (*)(void))GetProcAddress(m, "SteamAPI_RunCallbacks"))();
    ((void (*)(void))GetProcAddress(m, "SteamAPI_Shutdown"))();
    return 0;
}
int main(int argc, char **argv)
{
    STARTUPINFOA si = { sizeof(si) }; PROCESS_INFORMATION pi; DWORD code = 1; int rc = 0;
    char *cmd;
    GetModuleFileNameA(0, dll, MAX_PATH);
    strcpy(strrchr(dll, '\\') + 1, "steamclient64.dll");
    HMODULE m = LoadLibraryA(dll);
    if (!m) { LOG("cannot load %s: %lu", dll, GetLastError()); return 2; }
    void *(*ci)(const char *, int *) = (void *)GetProcAddress(m, "CreateInterface");
    void ***client = ci("SteamClient023", &rc);
    if (!client) { LOG("no ISteamClient from macOS Steam"); return 3; }
    /* ISteamClient: 0 CreateSteamPipe, 1 BReleaseSteamPipe, 2 ConnectToGlobalUser, 4 ReleaseUser */
    int pipe = ((int (*)(void *))(*client)[0])(client);
    int user = pipe ? ((int (*)(void *, int))(*client)[2])(client, pipe) : 0;
    LOG("macOS Steam pipe=%d user=%d", pipe, user);
    if (!pipe || !user) { LOG("macOS Steam is not running or not logged on"); return 4; }
    ((void (*)(void *, int, int))(*client)[4])(client, pipe, user);
    ((int (*)(void *, int))(*client)[1])(client, pipe);
    if (!publish()) return 5;
    if (argc > 2 && !strcmp(argv[1], "--probe")) return probe(argv[2]);
    cmd = strstr(GetCommandLineA(), " -- ");
    if (!cmd) { LOG("usage: steamhost.exe -- game.exe args"); return 6; }
    if (!CreateProcessA(0, cmd + 4, 0, 0, TRUE, 0, 0, 0, &si, &pi)) { LOG("cannot start %s: %lu", cmd + 4, GetLastError()); return 7; }
    WaitForSingleObject(pi.hProcess, INFINITE);
    GetExitCodeProcess(pi.hProcess, &code);
    return code;
}
