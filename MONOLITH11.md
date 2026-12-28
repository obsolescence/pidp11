# monolith11 branch

This branch replaces the PiDP-11 client/server/RPC simulation stack with the
single-binary `pidp11br`: Open SIMH PDP-11 + REALCONS + the PiDP-11 front
panel engine in one process.  No `client11`, no `server11`, no `scansw`, no
RPC, no rpcbind, no systemd services.

Source of truth for the simulator source is the `monolith` branch of
obsolescence/open-simh.  This branch contains a trimmed snapshot of it in
`src/11_monolith/` (only the files needed to build pidp11br), plus the
precompiled binaries.

## Layout

- `src/11_monolith/` - trimmed open-simh monolith source snapshot
  (commit aa9cd5e).  Build with `make pidp11br TESTS=0 -j$(nproc)`.
  `src/makemonolith.sh` does this from `/opt/pidp11/src/11_monolith`.
- `bin/pidp11br` - symlink to `/opt/pidp11/src/11_monolith/BIN/pidp11br`.
- `bin/backup64bit-binaries/pidp11br` - precompiled aarch64 (Raspberry Pi)
  binary built from the same source on a Pi 4 (Raspberry Pi OS 64-bit).
- `bin/backupAmd64-binaries/pidp11br` - precompiled x86_64 binary (built on
  Ubuntu 24.04; this is the headless/no-GPIO build).
- `bin/pidp11.sh` - thin wrapper: argument -> `pidp11br -s <arg>`, no
  argument -> `pidp11br` (reads the front panel switches).
- `bin/pdp11control.sh` - unchanged interface: start/stop/restart/status/stat.
- Removed from this branch: client11, server11, scansw, getsel.sh, down.sh,
  rebootsimh.sh, the old RPC/BlinkenBone sources, the old makeclient.sh /
  makeserver.sh, and the old precompiled client/server binaries.

## Boot selection and stopping

- `pidp11br` reads the SR switches through libgpiolib before the panel
  engine starts, selects the system from `/opt/pidp11/systems/selections`
  and runs that system's boot.ini.  `-s <octal boot number>` overrides the
  switches and is reused after a power-knob reboot.
- Without front panel hardware: `pidp11control start 0106` (or
  `pidp11br -s 0106`).  Headless users stop SIMH with Ctrl-E then `quit`;
  `pdp11control stop` stops the background process.
- Power knob with HALT up reboots into the newly selected system; HALT down
  shuts the simulator down.

## Installation / dependencies

- `install/install.sh` copies the precompiled binary or compiles from
  source (`src/makemonolith.sh`), sets file capabilities on pidp11br
  (`cap_sys_nice,cap_net_raw,cap_net_admin+ep`) and ensures the user can
  access GPIO (gpio group).  No rpcbind/libtirpc anymore.
- Build/runtime packages on a Pi: build-essential, libsdl2-dev, libpcap-dev,
  libreadline-dev, libedit-dev, libpcre2-dev, libpng-dev, libvdeplug-dev,
  libgpiolib-dev, libcap2-bin, screen.  On x86 the same minus libgpiolib-dev
  (pidp11br then builds as a headless stub without GPIO support).
- Precompiled binaries are built from the embedded snapshot; update the
  snapshot and rebuild both binaries when the monolith source changes.
