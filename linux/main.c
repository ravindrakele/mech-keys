/* MechKeys for Linux: plays mechanical switch sounds on key press and release.
 * Reads keyboards from /dev/input (evdev), so it works on X11, Wayland and the console alike.
 * Only key positions are read, never text. Requires the user to be in the "input" group. */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "../core/mechkeys.h"

#define MAX_DEVICES 32
#define RESCAN_MS 3000

typedef struct { int fd; dev_t rdev; } device;

static device g_dev[MAX_DEVICES];
static int g_dev_count;
static volatile sig_atomic_t g_quit;

static unsigned long long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (unsigned long long)ts.tv_sec * 1000ull + (unsigned long long)ts.tv_nsec / 1000000ull;
}

#define BITS_PER_LONG (sizeof(long) * 8)
#define TEST_BIT(bit, arr) ((arr[(bit) / BITS_PER_LONG] >> ((bit) % BITS_PER_LONG)) & 1)

/* A real keyboard reports letter keys and space; mice, power buttons and lid switches do not. */
static int is_keyboard(int fd) {
    unsigned long ev[(EV_MAX + BITS_PER_LONG) / BITS_PER_LONG] = {0};
    unsigned long keys[(KEY_MAX + BITS_PER_LONG) / BITS_PER_LONG] = {0};
    if (ioctl(fd, EVIOCGBIT(0, sizeof ev), ev) < 0 || !TEST_BIT(EV_KEY, ev)) return 0;
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys) < 0) return 0;
    return TEST_BIT(KEY_A, keys) && TEST_BIT(KEY_Z, keys) && TEST_BIT(KEY_SPACE, keys);
}

/* Opens keyboards not opened yet. Returns how many /dev/input nodes were refused for permissions. */
static int scan_devices(int verbose) {
    int denied = 0;
    DIR *d = opendir("/dev/input");
    if (!d) return 0;
    struct dirent *e;
    while ((e = readdir(d)) && g_dev_count < MAX_DEVICES) {
        if (strncmp(e->d_name, "event", 5)) continue;
        char path[300];
        snprintf(path, sizeof path, "/dev/input/%s", e->d_name);
        struct stat st;
        if (stat(path, &st) < 0) continue;
        int known = 0;
        for (int i = 0; i < g_dev_count; i++) known |= g_dev[i].rdev == st.st_rdev;
        if (known) continue;
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) { if (errno == EACCES || errno == EPERM) denied++; continue; }
        if (!is_keyboard(fd)) { close(fd); continue; }
        char name[128] = "keyboard";
        ioctl(fd, EVIOCGNAME(sizeof name), name);
        if (verbose) mk_log("listening: %s (%s)", name, path);
        g_dev[g_dev_count++] = (device){fd, st.st_rdev};
    }
    closedir(d);
    return denied;
}

static void drop_device(int i) {
    close(g_dev[i].fd);
    g_dev[i] = g_dev[--g_dev_count];
}

static void on_signal(int sig) { (void)sig; g_quit = 1; }

/* ---------- autostart (XDG, works on GNOME, KDE, XFCE, etc.) ---------- */

static int autostart_path(char *out, size_t n) {
    const char *xdg = getenv("XDG_CONFIG_HOME"), *home = getenv("HOME");
    if (xdg && *xdg) return snprintf(out, n, "%s/autostart/mechkeys.desktop", xdg) < (int)n;
    if (home && *home) return snprintf(out, n, "%s/.config/autostart/mechkeys.desktop", home) < (int)n;
    return 0;
}

static int install_autostart(const char *pack, int volume, int release) {
    char path[1024], exe[1024];
    if (!autostart_path(path, sizeof path)) { mk_log("error: HOME is not set"); return 1; }
    ssize_t len = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (len <= 0) { mk_log("error: cannot find own path"); return 1; }
    exe[len] = 0;
    char dir[1024];
    snprintf(dir, sizeof dir, "%s", path);
    *strrchr(dir, '/') = 0;
    for (char *q = dir + 1; ; q++) { /* mkdir -p without a shell */
        char saved = *q;
        if (saved == '/' || saved == 0) {
            *q = 0;
            if (mkdir(dir, 0755) < 0 && errno != EEXIST) { mk_log("error: cannot create %s", dir); return 1; }
            *q = saved;
        }
        if (!saved) break;
    }
    FILE *f = fopen(path, "w");
    if (!f) { mk_log("error: cannot write %s", path); return 1; }
    /* Exec is built from validated values only. Desktop Entry spec: quote args, escape " ` $ \\ and double %. */
    fprintf(f, "[Desktop Entry]\nType=Application\nName=MechKeys\nComment=Mechanical keyboard sounds\nExec=\"");
    for (const char *q = exe; *q; q++) {
        if (*q == '\\') { fputs("\\\\\\\\", f); continue; } /* four backslashes = one literal */
        if (*q == '"' || *q == '`' || *q == '$') fputs("\\\\", f);
        if (*q == '%') fputc('%', f);
        fputc(*q, f);
    }
    fprintf(f, "\" --switch %s --volume %d%s\n", pack, volume, release ? "" : " --no-release");
    fprintf(f, "X-GNOME-Autostart-enabled=true\nNoDisplay=true\n");
    fclose(f);
    mk_log("MechKeys will start when you log in (%s). Remove it with: mechkeys --no-autostart", path);
    return 0;
}

static int remove_autostart(void) {
    char path[1024];
    if (autostart_path(path, sizeof path) && unlink(path) == 0) mk_log("removed %s", path);
    else mk_log("autostart was not set up");
    return 0;
}

/* ---------- main ---------- */

static void usage(void) {
    printf("MechKeys %s: real mechanical keyboard sounds\n\n"
           "Usage: mechkeys [options]\n"
           "  -s, --switch ID      switch sound to use (default: cream, see --list)\n"
           "  -v, --volume N       volume 0-100 (default: 70)\n"
           "  -r, --no-release     only play the key-down sound\n"
           "  -l, --list           list available switches\n"
           "      --autostart      start automatically at login with these options\n"
           "      --no-autostart   stop starting at login\n"
           "      --selftest       check every sound loads and mixes, then exit\n"
           "  -V, --version        print the version\n"
           "  -h, --help           show this help\n\n"
           "Reading the keyboard needs the input group: sudo usermod -aG input $USER (then log out and in).\n",
           mk_version());
}

int main(int argc, char **argv) {
    static const struct option opts[] = {
        {"switch", required_argument, 0, 's'}, {"volume", required_argument, 0, 'v'},
        {"no-release", no_argument, 0, 'r'},   {"list", no_argument, 0, 'l'},
        {"autostart", no_argument, 0, 'A'},    {"no-autostart", no_argument, 0, 'N'},
        {"selftest", no_argument, 0, 'T'},     {"version", no_argument, 0, 'V'},
        {"help", no_argument, 0, 'h'},         {0, 0, 0, 0},
    };
    const char *pack = "cream";
    int volume = 70, release = 1, list = 0, autostart = 0, c;
    while ((c = getopt_long(argc, argv, "s:v:rlVh", opts, NULL)) != -1) {
        switch (c) {
        case 's': pack = optarg; break;
        case 'v': volume = atoi(optarg); if (volume < 0 || volume > 100) { fprintf(stderr, "volume must be 0-100\n"); return 2; } break;
        case 'r': release = 0; break;
        case 'l': list = 1; break;
        case 'A': autostart = 1; break;
        case 'N': return remove_autostart();
        case 'T': return mk_selftest();
        case 'V': printf("MechKeys %s\n", mk_version()); return 0;
        case 'h': usage(); return 0;
        default: usage(); return 2;
        }
    }

    if (optind < argc) { fprintf(stderr, "unexpected argument '%s'\n", argv[optind]); usage(); return 2; }
    if (mk_init(list || autostart) != 0) return 1; /* listing or installing needs no sound card */
    if (list) {
        for (int i = 0; i < mk_pack_count(); i++) printf("%-10s %s\n", mk_pack_id(i), mk_pack_name(i));
        mk_uninit();
        return 0;
    }
    int idx = mk_pack_find(pack);
    if (idx < 0) { fprintf(stderr, "unknown switch '%s', see --list\n", pack); mk_uninit(); return 2; }
    if (autostart) { int r = install_autostart(mk_pack_id(idx), volume, release); mk_uninit(); return r; }
    mk_set_pack(idx);
    mk_set_volume(volume / 100.0f);
    mk_set_release_sounds(release);

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    int denied = scan_devices(1);
    if (g_dev_count == 0) {
        if (denied) mk_log("No permission to read keyboards. Run: sudo usermod -aG input $USER, then log out and back in.");
        else mk_log("No keyboard found yet, waiting for one to be plugged in.");
    }
    mk_log("MechKeys %s running with %s. Press Ctrl+C to stop.", mk_version(), mk_pack_name(idx));

    unsigned long long last_scan = now_ms();
    while (!g_quit) {
        struct pollfd pfd[MAX_DEVICES];
        for (int i = 0; i < g_dev_count; i++) pfd[i] = (struct pollfd){g_dev[i].fd, POLLIN, 0};
        int n = poll(pfd, (nfds_t)g_dev_count, RESCAN_MS);
        if (n < 0 && errno != EINTR) break;
        for (int i = g_dev_count - 1; i >= 0; i--) {
            if (pfd[i].revents & (POLLERR | POLLHUP | POLLNVAL)) { drop_device(i); continue; } /* unplugged */
            if (!(pfd[i].revents & POLLIN)) continue;
            struct input_event ev[64];
            ssize_t r;
            while ((r = read(pfd[i].fd, ev, sizeof ev)) > 0) {
                for (size_t k = 0; k < (size_t)r / sizeof *ev; k++) {
                    if (ev[k].type != EV_KEY || ev[k].value == 2) continue; /* value 2 = auto-repeat */
                    if (ev[k].code >= BTN_MISC && ev[k].code < KEY_OK) continue; /* mouse and gamepad buttons */
                    mk_key(ev[k].code, ev[k].value == 1, now_ms());
                }
            }
            if (r < 0 && errno == ENODEV) drop_device(i);
        }
        if (now_ms() - last_scan >= RESCAN_MS) { scan_devices(1); last_scan = now_ms(); } /* hot-plugged keyboards */
    }
    for (int i = 0; i < g_dev_count; i++) close(g_dev[i].fd);
    mk_uninit();
    return 0;
}
