/* MechKeys for Windows: system tray app that plays mechanical switch sounds on key press and release.
 * Uses a low-level keyboard hook (no admin rights needed) and reads only key positions, never text. */
#define WIN32_LEAN_AND_MEAN
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <windows.h>
#include <shellapi.h>
#include <stdio.h>
#include <string.h>

#include "../core/mechkeys.h"

#define WM_MK_KEY   (WM_APP + 1)
#define WM_MK_TRAY  (WM_APP + 2)

enum {
    ID_ENABLED = 1, ID_RELEASE, ID_STARTUP, ID_ABOUT, ID_QUIT,
    ID_VOLUME_BASE = 50,   /* + 0..4 */
    ID_PACK_BASE = 100,    /* + pack index */
};

static const wchar_t *REG_KEY = L"Software\\MechKeys";
static const wchar_t *RUN_KEY = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
static const int VOLUME_STEPS[] = {20, 40, 60, 80, 100};

static HWND g_hwnd;
static HHOOK g_hook;
static NOTIFYICONDATAW g_nid;
static UINT g_taskbar_created;
static HICON g_icon;
#define TRAY_RETRY_TIMER 1
static int g_enabled = 1, g_release = 1, g_volume = 70;

/* ---------- settings (HKCU\Software\MechKeys) ---------- */

static DWORD reg_get_dword(const wchar_t *name, DWORD fallback) {
    DWORD v = 0, size = sizeof v;
    return RegGetValueW(HKEY_CURRENT_USER, REG_KEY, name, RRF_RT_REG_DWORD, NULL, &v, &size) == ERROR_SUCCESS ? v : fallback;
}

static void reg_set_dword(const wchar_t *name, DWORD v) {
    RegSetKeyValueW(HKEY_CURRENT_USER, REG_KEY, name, REG_DWORD, &v, sizeof v);
}

static void load_settings(void) {
    g_enabled = (int)reg_get_dword(L"Enabled", 1);
    g_release = (int)reg_get_dword(L"Release", 1);
    g_volume = (int)reg_get_dword(L"Volume", 70);
    if (g_volume < 0 || g_volume > 100) g_volume = 70;

    char pack[64] = "cream";
    wchar_t wpack[64];
    DWORD size = sizeof wpack;
    if (RegGetValueW(HKEY_CURRENT_USER, REG_KEY, L"Pack", RRF_RT_REG_SZ, NULL, wpack, &size) == ERROR_SUCCESS)
        WideCharToMultiByte(CP_UTF8, 0, wpack, -1, pack, sizeof pack, NULL, NULL);
    int idx = mk_pack_find(pack);
    mk_set_pack(idx >= 0 ? idx : 0);
    mk_set_enabled(g_enabled);
    mk_set_release_sounds(g_release);
    mk_set_volume(g_volume / 100.0f);
}

static void save_pack(void) {
    wchar_t wpack[64];
    MultiByteToWideChar(CP_UTF8, 0, mk_pack_id(mk_get_pack()), -1, wpack, 64);
    RegSetKeyValueW(HKEY_CURRENT_USER, REG_KEY, L"Pack", REG_SZ, wpack, (DWORD)((wcslen(wpack) + 1) * sizeof(wchar_t)));
}

static int startup_enabled(void) {
    return RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, L"MechKeys", RRF_RT_REG_SZ, NULL, NULL, NULL) == ERROR_SUCCESS;
}

static void set_startup(int on) {
    if (on) {
        wchar_t exe[MAX_PATH], cmd[MAX_PATH + 3];
        GetModuleFileNameW(NULL, exe, MAX_PATH);
        swprintf(cmd, MAX_PATH + 3, L"\"%ls\"", exe);
        RegSetKeyValueW(HKEY_CURRENT_USER, RUN_KEY, L"MechKeys", REG_SZ, cmd, (DWORD)((wcslen(cmd) + 1) * sizeof(wchar_t)));
    } else {
        HKEY k;
        if (RegOpenKeyExW(HKEY_CURRENT_USER, RUN_KEY, 0, KEY_SET_VALUE, &k) == ERROR_SUCCESS) {
            RegDeleteValueW(k, L"MechKeys");
            RegCloseKey(k);
        }
    }
}

/* ---------- keyboard hook ---------- */

/* Windows scan code (set 1) to Linux evdev code, which the shared core uses. Plain keys are identical;
 * extended (E0-prefixed) keys need a table. */
static int scan_to_evdev(DWORD scan, int extended) {
    if (!extended) return scan == 0x45 ? 119 : (int)scan; /* the hook reports Pause as plain 0x45 */
    switch (scan) {
    case 0x45: return 69;  /* num lock (extended 0x45 in the hook) */
    case 0x1C: return 96;  /* keypad enter */
    case 0x1D: return 97;  /* right ctrl */
    case 0x35: return 98;  /* keypad / */
    case 0x37: return 99;  /* print screen */
    case 0x38: return 100; /* right alt */
    case 0x47: return 102; /* home */
    case 0x48: return 103; /* up */
    case 0x49: return 104; /* page up */
    case 0x4B: return 105; /* left */
    case 0x4D: return 106; /* right */
    case 0x4F: return 107; /* end */
    case 0x50: return 108; /* down */
    case 0x51: return 109; /* page down */
    case 0x52: return 110; /* insert */
    case 0x53: return 111; /* delete */
    case 0x5B: return 125; /* left windows */
    case 0x5C: return 126; /* right windows */
    case 0x5D: return 127; /* menu */
    default:   return 0x200 + (int)(scan & 0xFF); /* unknown extended key: generic sound */
    }
}

static LRESULT CALLBACK keyboard_hook(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION) {
        const KBDLLHOOKSTRUCT *k = (const KBDLLHOOKSTRUCT *)lp;
        int down = wp == WM_KEYDOWN || wp == WM_SYSKEYDOWN;
        int up = wp == WM_KEYUP || wp == WM_SYSKEYUP;
        if (down || up) {
            /* Hand off to the message loop: hook procs must return fast or Windows drops the hook. */
            PostMessageW(g_hwnd, WM_MK_KEY, (WPARAM)scan_to_evdev(k->scanCode, (k->flags & LLKHF_EXTENDED) != 0), down);
        }
    }
    return CallNextHookEx(g_hook, code, wp, lp);
}

/* ---------- tray ---------- */

static void update_tray(DWORD action) {
    g_nid.cbSize = sizeof g_nid;
    g_nid.hWnd = g_hwnd;
    g_nid.uID = 1;
    g_nid.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
    g_nid.uCallbackMessage = WM_MK_TRAY;
    g_nid.hIcon = g_icon;
    wchar_t name[64];
    MultiByteToWideChar(CP_UTF8, 0, mk_pack_name(mk_get_pack()), -1, name, 64);
    swprintf(g_nid.szTip, 128, L"MechKeys: %ls%ls", name, g_enabled ? L"" : L" (off)");
    /* Adding can fail while Explorer is still starting at logon; keep retrying so the icon always appears. */
    if (!Shell_NotifyIconW(action, &g_nid) && action == NIM_ADD) SetTimer(g_hwnd, TRAY_RETRY_TIMER, 2000, NULL);
}

static void show_menu(void) {
    HMENU menu = CreatePopupMenu(), packs = CreatePopupMenu(), volume = CreatePopupMenu();
    for (int i = 0; i < mk_pack_count(); i++) {
        wchar_t name[64];
        MultiByteToWideChar(CP_UTF8, 0, mk_pack_name(i), -1, name, 64);
        AppendMenuW(packs, MF_STRING | (i == mk_get_pack() ? MF_CHECKED : 0), ID_PACK_BASE + i, name);
    }
    for (int i = 0; i < 5; i++) {
        wchar_t label[16];
        swprintf(label, 16, L"%d%%", VOLUME_STEPS[i]);
        int nearest = g_volume >= VOLUME_STEPS[i] - 10 && g_volume < VOLUME_STEPS[i] + 10;
        AppendMenuW(volume, MF_STRING | (nearest ? MF_CHECKED : 0), ID_VOLUME_BASE + i, label);
    }
    AppendMenuW(menu, MF_STRING | (g_enabled ? MF_CHECKED : 0), ID_ENABLED, L"Sound On");
    AppendMenuW(menu, MF_STRING | (g_release ? MF_CHECKED : 0), ID_RELEASE, L"Key Release Sound");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_POPUP, (UINT_PTR)packs, L"Switch");
    AppendMenuW(menu, MF_POPUP, (UINT_PTR)volume, L"Volume");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING | (startup_enabled() ? MF_CHECKED : 0), ID_STARTUP, L"Start with Windows");
    AppendMenuW(menu, MF_STRING, ID_ABOUT, L"About MechKeys");
    AppendMenuW(menu, MF_STRING, ID_QUIT, L"Quit");

    POINT pt;
    GetCursorPos(&pt);
    SetForegroundWindow(g_hwnd); /* so the menu closes when clicking elsewhere */
    TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN, pt.x, pt.y, 0, g_hwnd, NULL);
    PostMessageW(g_hwnd, WM_NULL, 0, 0);
    DestroyMenu(menu); /* also destroys the submenus */
}

static void on_command(int id) {
    if (id == ID_ENABLED) { g_enabled = !g_enabled; mk_set_enabled(g_enabled); reg_set_dword(L"Enabled", g_enabled); }
    else if (id == ID_RELEASE) { g_release = !g_release; mk_set_release_sounds(g_release); reg_set_dword(L"Release", g_release); }
    else if (id == ID_STARTUP) set_startup(!startup_enabled());
    else if (id == ID_QUIT) { DestroyWindow(g_hwnd); return; }
    else if (id == ID_ABOUT) {
        wchar_t text[512], ver[32];
        MultiByteToWideChar(CP_UTF8, 0, mk_version(), -1, ver, 32);
        swprintf(text, 512, L"MechKeys %ls\n\nReal mechanical keyboard sounds.\nSwitch recordings from kbsim by Thomas Lai (MIT)\nand Mechvibes by Hai Nguyen (MIT).\n\n"
                            L"MechKeys only sees which key position moved, never what you type.", ver);
        MessageBoxW(g_hwnd, text, L"About MechKeys", MB_OK | MB_ICONINFORMATION);
    } else if (id >= ID_VOLUME_BASE && id < ID_VOLUME_BASE + 5) {
        g_volume = VOLUME_STEPS[id - ID_VOLUME_BASE];
        mk_set_volume(g_volume / 100.0f);
        reg_set_dword(L"Volume", (DWORD)g_volume);
        mk_preview();
    } else if (id >= ID_PACK_BASE && id < ID_PACK_BASE + mk_pack_count()) {
        mk_set_pack(id - ID_PACK_BASE);
        save_pack();
        mk_preview();
    }
    update_tray(NIM_MODIFY);
}

static LRESULT CALLBACK wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_MK_KEY:
        mk_key((int)wp, (int)lp, GetTickCount64());
        return 0;
    case WM_MK_TRAY:
        if (lp == WM_RBUTTONUP || lp == WM_LBUTTONUP) show_menu();
        return 0;
    case WM_TIMER:
        if (wp == TRAY_RETRY_TIMER && Shell_NotifyIconW(NIM_ADD, &g_nid)) KillTimer(hwnd, TRAY_RETRY_TIMER);
        return 0;
    case WM_COMMAND:
        on_command(LOWORD(wp));
        return 0;
    case WM_DESTROY:
        Shell_NotifyIconW(NIM_DELETE, &g_nid);
        PostQuitMessage(0);
        return 0;
    default:
        if (msg == g_taskbar_created) { update_tray(NIM_ADD); return 0; } /* Explorer restarted */
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

/* ---------- console output for --selftest (this is a GUI app, so it has no console of its own) ---------- */

static void console_log(const char *line) {
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (out == NULL || out == INVALID_HANDLE_VALUE) return;
    DWORD written;
    WriteFile(out, line, (DWORD)strlen(line), &written, NULL);
    WriteFile(out, "\r\n", 2, &written, NULL);
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE prev, PWSTR cmdline, int show) {
    (void)prev; (void)show;
    if (wcsstr(cmdline, L"--selftest")) {
        HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
        if (out == NULL || out == INVALID_HANDLE_VALUE) {
            AttachConsole(ATTACH_PARENT_PROCESS);
        }
        mk_set_log(console_log);
        return mk_selftest();
    }

    HANDLE single = CreateMutexW(NULL, TRUE, L"Local\\MechKeys.SingleInstance");
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        MessageBoxW(NULL, L"MechKeys is already running. Look for its icon in the system tray.", L"MechKeys", MB_OK | MB_ICONINFORMATION);
        return 0;
    }

    if (mk_init(0) != 0) {
        MessageBoxW(NULL, L"MechKeys could not open your audio output.", L"MechKeys", MB_OK | MB_ICONERROR);
        return 1;
    }
    load_settings();

    WNDCLASSW wc = {0};
    wc.lpfnWndProc = wnd_proc;
    wc.hInstance = inst;
    wc.lpszClassName = L"MechKeysWindow";
    RegisterClassW(&wc);
    /* A hidden top-level window, not HWND_MESSAGE: message-only windows miss the TaskbarCreated broadcast. */
    g_hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"MechKeys", WS_POPUP, 0, 0, 0, 0, NULL, NULL, inst, NULL);
    g_taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
    g_icon = (HICON)LoadImageW(inst, MAKEINTRESOURCEW(1), IMAGE_ICON,
                               GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0);
    update_tray(NIM_ADD);

    g_hook = SetWindowsHookExW(WH_KEYBOARD_LL, keyboard_hook, inst, 0);
    if (!g_hook) MessageBoxW(NULL, L"MechKeys could not listen to the keyboard.", L"MechKeys", MB_OK | MB_ICONERROR);

    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    if (g_hook) UnhookWindowsHookEx(g_hook);
    mk_uninit();
    CloseHandle(single);
    return 0;
}
