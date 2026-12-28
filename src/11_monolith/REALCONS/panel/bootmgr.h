/*
 * bootmgr.h: PiDP-11 boot selection / reboot loop for pidp11br
 */
#ifndef PIDP11_BOOTMGR_H
#define PIDP11_BOOTMGR_H

#include <stddef.h>

/* Parse the PiDP-11 -s <boot number> option, strip it from argv, save argv
 * for re-exec, and (if no explicit command file was given) read the switches,
 * select the system directory and chdir into it.  Returns 0 on success, -1 on
 * fatal error. */
int pidp11_bootmgr_parse(int *argc, char *argv[]);

/* In auto (switch-selected) mode, supply boot.ini as the command file if the
 * user did not give one.  Manual invocations (e.g. "pidp11br -q boot.ini") are
 * left untouched. */
void pidp11_bootmgr_auto_bootini(char *cbuf, size_t cbufsize);

/* Called by the PDP-11/70 console logic when the power knob asks for a
 * restart (HALT up) rather than a shutdown (HALT down). */
void pidp11_bootmgr_request_reboot(void);

/* Called at the end of simulator main(): if a reboot was requested, stop
 * everything (the panel engine has already been stopped by realcons),
 * re-select from switches and exec the same binary with the same arguments. */
void pidp11_bootmgr_after_exit(int exit_status);

#endif /* PIDP11_BOOTMGR_H */
