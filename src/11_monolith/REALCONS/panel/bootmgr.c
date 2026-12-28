/*
 * bootmgr.c: PiDP-11 boot selection and reboot loop for the pidp11br monolith
 *
 * Implements the old PiDP-11 convention inside the simulator:
 *  - /opt/pidp11/systems/selections  (first field = octal switch number,
 *    second field = subdirectory; first match wins)
 *  - switch matrix read directly through libgpiolib before the panel engine
 *    threads start (same logic as scansw11, low 18 bits of SR)
 *  - boot selection from switches, or overridden by  -s <boot number>
 *  - on power-knob restart (HALT up): chdir to the newly selected system
 *    and re-exec the same binary/arguments
 *
 * The selections file and system directories are a contract with the other
 * PiDP machines: each line names a subdirectory; the list is fluid.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <limits.h>
#include <errno.h>
#include <sys/stat.h>

#include "bootmgr.h"

#ifndef PIDP11_NO_PANEL
#include <gpiolib.h>
#include "globals.h"
#include "gpiopattern.h"
#endif

#define BOOTMGR_SYSTEMS_DIR "/opt/pidp11/systems"
#define BOOTMGR_SELECTIONS  BOOTMGR_SYSTEMS_DIR "/selections"

static int saved_argc;
static char **saved_argv;
static char exe_path[PATH_MAX];
static int auto_mode = 0;
static int have_override = 0;
static int override_valid = 0;
static unsigned override_value = 0;
static volatile int reboot_requested = 0;

/*
 * Parse a string of octal digits, with or without leading zeros.
 * "0106" and "106" are the same number; "001" and "1" are the same number.
 */
static int
parse_octal(const char *s, unsigned *value)
{
    unsigned v = 0;

    if (s == NULL || *s == '\0')
        return 0;
    for (; *s; s++) {
        if (*s < '0' || *s > '7')
            return 0;
        if (v > (UINT_MAX - 7) / 8)
            return 0;
        v = v * 8 + (unsigned) (*s - '0');
    }
    *value = v;
    return 1;
}

/*
 * Read the PiDP-11 switch register from GPIO, without the panel engine.
 * Mirrors scansw11.c: rows 16,17,18; columns 26,27,4..13; low 18 bits of SR.
 */
static int
read_switches(unsigned *value)
{
#ifdef PIDP11_NO_PANEL
    *value = 0;
    return 0;
#else
    int switchscan[GPIOPATTERN_MAX_SWITCH_ROWS] = { 0 };
    unsigned i, j;
    unsigned v;

    if (gpiolib_init() < 0) {
        fprintf(stderr, "pidp11br: gpiolib_init failed\n");
        return -1;
    }
    if (gpiolib_mmap() != 0) {
        fprintf(stderr, "pidp11br: gpiolib_mmap: %s\n", strerror(errno));
        return -1;
    }

    /* Park the LED rows off first: LED rows share the columns with the
       switch matrix, and leftover drive states from a previously killed
       panel thread can pull columns and corrupt the switch read. */
    for (i = 0; i < num_ledrows; i++) {
        gpio_set_fsel(ledrows[i], GPIO_FSEL_OUTPUT);
        gpio_set_drive(ledrows[i], DRIVE_LOW);
    }

    /* switch rows as outputs, idle high */
    for (i = 0; i < num_rows; i++) {
        gpio_set_fsel(rows[i], GPIO_FSEL_OUTPUT);
        gpio_set_drive(rows[i], DRIVE_HIGH);
    }
    /* columns as inputs with pull-up */
    for (j = 0; j < num_cols; j++) {
        gpio_set_fsel(cols[j], GPIO_FSEL_INPUT);
        gpio_set_pull(cols[j], PULL_UP);
    }

    for (i = 0; i < num_rows; i++) {
        gpio_set_drive(rows[i], DRIVE_LOW);
        usleep(1); /* let inputs settle */
        switchscan[i] = 0;
        for (j = 0; j < num_cols; j++)
            switchscan[i] |= (gpio_get_level(cols[j]) == DRIVE_HIGH) << j;
        gpio_set_drive(rows[i], DRIVE_HIGH);
    }

    if (num_rows < 2 || num_cols >= 32)
        v = 0;
    else
        v = ~(((unsigned) switchscan[1] << num_cols) |
              (unsigned) switchscan[0]) & ((1u << 22) - 1);
    /* old pidp11.sh uses sw % 262144 (low 18 bits) as boot number */
    *value = v & 0x3ffff;
    return 0;
#endif
}

/*
 * Look up a numeric switch value in the old-format selections file.
 * Returns 1 and fills name on a match, 0 otherwise.
 */
static int
lookup_selection(unsigned value, char *name, size_t namesize)
{
    FILE *f = fopen(BOOTMGR_SELECTIONS, "r");
    char line[1024];

    if (f == NULL)
        return 0;
    while (fgets(line, sizeof(line), f) != NULL) {
        char key[128], dir[512];
        unsigned k;

        if (sscanf(line, "%127s %511s", key, dir) != 2)
            continue;
        if (!parse_octal(key, &k))
            continue;
        if (k == value) {
            strncpy(name, dir, namesize - 1);
            name[namesize - 1] = '\0';
            fclose(f);
            return 1;
        }
    }
    fclose(f);
    return 0;
}

/*
 * Select the system directory (switches or -s override) and chdir into it.
 */
static int
prepare_auto(void)
{
    unsigned value = 0;
    int force_idled = 0;
    char name[512];
    char path[PATH_MAX];
    static int warned_no_selections = 0;
    static int warned_no_switches = 0;

    if (have_override) {
        if (!override_valid)
            force_idled = 1;
        else
            value = override_value;
    } else {
        if (read_switches(&value) != 0) {
            if (!warned_no_switches) {
                fprintf(stderr, "pidp11br: cannot read switches; using boot number 0000 "
                        "(use -s <boot number> to select)\n");
                warned_no_switches = 1;
            }
            value = 0;
        }
    }

    if (force_idled || !lookup_selection(value, name, sizeof(name))) {
        if (!force_idled && access(BOOTMGR_SELECTIONS, R_OK) != 0 &&
                !warned_no_selections) {
            fprintf(stderr, "pidp11br: cannot open %s; using idled\n",
                    BOOTMGR_SELECTIONS);
            warned_no_selections = 1;
        }
        strcpy(name, "idled");
    }
    if (strcmp(name, "default") == 0)
        strcpy(name, "idled");

    snprintf(path, sizeof(path), "%s/%s", BOOTMGR_SYSTEMS_DIR, name);
    if (chdir(path) != 0 && strcmp(name, "idled") != 0) {
        fprintf(stderr, "pidp11br: cannot enter %s (%s); using idled\n",
                path, strerror(errno));
        strcpy(name, "idled");
        snprintf(path, sizeof(path), "%s/%s", BOOTMGR_SYSTEMS_DIR, name);
    }
    if (chdir(path) != 0) {
        fprintf(stderr, "pidp11br: cannot enter %s: %s\n", path, strerror(errno));
        return -1;
    }

    printf("*** booting %s ***\n", name);
    fflush(stdout);
    return 0;
}

int
pidp11_bootmgr_parse(int *argc, char *argv[])
{
    int i, out, orig_argc = *argc;
    ssize_t n;

    /* remember the original invocation for re-exec */
    saved_argc = orig_argc;
    saved_argv = (char **) malloc((orig_argc + 1) * sizeof(char *));
    if (saved_argv == NULL) {
        fprintf(stderr, "pidp11br: out of memory\n");
        return -1;
    }
    for (i = 0; i < orig_argc; i++)
        saved_argv[i] = argv[i];
    saved_argv[orig_argc] = NULL;

    n = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
    if (n > 0)
        exe_path[n] = '\0';
    else {
        strncpy(exe_path, argv[0], sizeof(exe_path) - 1);
        exe_path[sizeof(exe_path) - 1] = '\0';
    }

    /* strip -s <boot number>, remember its value */
    out = 1;
    for (i = 1; i < orig_argc; i++) {
        if (strcmp(argv[i], "-s") == 0) {
            if (i + 1 >= orig_argc) {
                fprintf(stderr, "pidp11br: -s requires a boot number argument\n");
                return -1;
            }
            const char *val = argv[++i];
            have_override = 1;
            if (!parse_octal(val, &override_value)) {
                fprintf(stderr, "pidp11br: invalid boot number '%s' "
                        "(octal digits only); using idled\n", val);
                override_valid = 0;
            } else
                override_valid = 1;
            continue;
        }
        argv[out++] = argv[i];
    }
    argv[out] = NULL;
    *argc = out;

    /* auto mode: no command file or other positional arguments given */
    auto_mode = 1;
    for (i = 1; i < out; i++) {
        if (argv[i][0] != '-') {
            auto_mode = 0;
            break;
        }
    }
    if (!auto_mode)
        return 0;
    return prepare_auto();
}

void
pidp11_bootmgr_auto_bootini(char *cbuf, size_t cbufsize)
{
    if (auto_mode && cbufsize > 9 && cbuf[0] == '\0')
        strcpy(cbuf, "boot.ini");
}

void
pidp11_bootmgr_request_reboot(void)
{
    reboot_requested = 1;
}

void
pidp11_bootmgr_after_exit(int exit_status)
{
    (void) exit_status;

    if (!reboot_requested)
        return;
    reboot_requested = 0;

    if (auto_mode && prepare_auto() != 0) {
        fprintf(stderr, "pidp11br: boot selection failed; exiting\n");
        _exit(1);
    }

    fflush(NULL);
    execv(exe_path, saved_argv);
    fprintf(stderr, "pidp11br: cannot re-exec %s: %s\n", exe_path, strerror(errno));
    _exit(1);
}
