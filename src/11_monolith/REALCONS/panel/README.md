# PiDP-11 panel: vendored BlinkenBone subset (monolith branch)

These files come from BlinkenBone (https://github.com/jdbruner/BlinkenBone)
at commit ed919df5956eaa1dbdbc1629e01e7fc9ec010557 (the submodule commit
pinned by open-simh master at the time this branch was created).
They are MIT-licensed; see LICENSE.BlinkenBone.

Flat files are the Blinkenlight API client-side files needed by REALCONS
(formerly BlinkenBone/common + BlinkenBone/blinkenlight_api):
- bitcalc.c / bitcalc.h
- blinkenlight_api_client.c / .h
- blinkenlight_panels.c / .h
- historybuffer.c / .h
- rpc_blinkenlight_api.x
- rpcgen_linux/ : rpcgen -N output generated from rpc_blinkenlight_api.x
  (rpc_blinkenlight_api.h, _clnt.c, _xdr.c)

`server/` holds verbatim copies of the PiDP-11 panel server sources used by
pidp11br once the RPC layer is replaced by in-process calls:
- server11.c, server_common.c (split from BlinkenBone/server)
- gpiopattern.c / .h, gpio_sel.c, gpio_enc.c (the gpiolib/pinctrl backend)
- globals.h, print.c / .h

Not vendored (deliberately): Java panels, server8/server10, pipanel support,
blinkenlight_test, getcsw/scansw, install.sh, scripts/, systemd units,
3rdparty.

Build: the `pidp11br` makefile target currently reuses the RPC build logic
(M0 scaffolding); the local panel backend replaces it in the next step.
