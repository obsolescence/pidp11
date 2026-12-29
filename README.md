# Github repository for the PiDP-11 project

Main web sites:
- https://obsolescence.dev/pdp11 - Overview & context
- https://obsolescence.wixsite.com/obsolescence/pidp11 - Further details
- https://groups.google.com/g/pidp-11 - User group

<img src="https://obsolescence.dev/images/pidp11/pidp11.jpg" align="center" /> 

Credits: The core components in the PiDP-11 project are the simH simulator (https://github.com/open-simh/simh) and Joerg Hoppe's BlinkenBone modifications (https://www.retrocmp.com).

# Install instructions

    cd /opt
    sudo git clone --depth 1 -b zoo https://github.com/obsolescence/pidp11.git
    /opt/pidp11/install/install.sh

`--depth 1` is all users need (no git history); use a full clone if you want to develop or merge. While the zoo branch is in user testing, clone that branch with `-b zoo`; it will be merged into main afterwards.

Note that you do not necessarily need to have the PiDP-11 hardware. 

This will run on any Pi, but without PiDP-11 front panel hardware, you'll have to tell which OS you want to boot from the command line rather than from the front panel switches. See the manual for a how-to: https://obsolescence.dev/pidp11/PiDP-11_Manual.pdf

This will ALSO run on any Linux laptop (command line only, no desktop features, tested on Ubuntu 24.04) and presumably, Windows 11 with WSL2 subsystem (although untested). Just in case you want to have a mobile PDP-11 or want to develop on the go.

# zoo branch (2026-12-29)

The PiDP-11 software received a major update: it now runs the latest simh version, so WiFi networking on RSX-11 should work, and the package runs fine on regular Linux laptops as well. It is also a single `pidp11br` binary (front panel engine built in; no client/server, RPC, rpcbind or systemd), with a rewritten PiDP-10-style installer (menu; `--install`, `--privileges`, `--check`; works over ssh) and panel lamps that switch off on exit.

Makes a standard PiDP-11 a host of an arpanet-zoo, the way the PiDP-10 zoo branch does: the PiDP-11 "clicks in" to your arpanet-zoo server and takes over one of its hosts. Two ARPANET systems are added:

- selection 2000 - `unix6ncp`: Unix V6 with the Illinois/NOSC "Network Unix" NCP stack, the zoo's **ILLINOIS** host (IMP 12, host 0, address 014).
- selection 2010 - `elf`: ELF-I (ISI VOICE), the zoo's **ELF** host (IMP 49, host 1, address 161; IMP 49 is BBN's).

Install: clone this branch with `-b zoo` and run `install/install.sh` as usual. In step 6 the installer asks *"Install system disks for ARPANET operating systems?"*; this is optional - skip it if you want, because `pidp11-2-zoo.sh` copies the same disk images from the arpanet-zoo server when you set up the link.

Set up the link: run `bin/pidp11-2-zoo.sh` (or `bin/pidp11-2-zoo.sh unix6ncp` / `elf`). It asks for your ssh login on the zoo server and the arpanet-zoo directory there, then:

- copies the host's disk image from the zoo into `systems/<sys>/` (asking first whether to replace one that is already there);
- runs `arpa external HOST <this Pi's IPv4>` on the zoo and writes the attach line it returns into `systems/<sys>/zoo-imp.do` (`att imp ...` for Unix V6, `att ii ...` for ELF);
- optionally restarts that IMP on the zoo (its other hosts come back by themselves).

`pidp11-2-zoo.sh --status`, `--check`, `--undo unix6ncp|elf` and `--dry-run` work as on the PiDP-10. The zoo and this PiDP-11 must reach each other over UDP: the same local network, or a VPN such as Tailscale.

Boot with selection 2000 or 2010 (front panel switches, or `pdp11control start 2000`). The boot script attaches the zoo link from `zoo-imp.do`; without it, it says `no zoo link - run pidp11-2-zoo.sh first` and stops.

- Unix V6 starts by itself: the boot script types `rlnew` at the boot loader's `!` prompt, logs in `root` (no password) and starts the NCP daemon and its servers (smalldaemon, ftpsvr, svrtel, srvrtelnet). Delete the EXPECT lines in `systems/unix6ncp/boot.ini` to do that by hand.
- ELF types its herald after the first key.
- Both run as PDP-11/70 (the panel's console logic; the V6 NCP kernel and ELF run on it).

# Move to Github & the previous install package

We moved to Github only in December 2024, and this is still considered the new beta version. 

Before December 2024, the PiDP-11 install was done through downloading a tarball.<br>
You might still see references to that old version in the manual's various chapters and the PiDP-11 Google Group.<br>
The old version still works fine, and in case you have any problems, please fall back on that version (with feedback please!).<br>

The PiDP-11 manual is still useful to read (hardware, front panel and general operation are unchanged), but its software-update chapters describe older versions. For software updates, the obsolescence.dev PiDP-11 Building Instructions page (https://obsolescence.dev/pidp-11-building-instructions.html) and this README are the ones kept up to date — check here when installing.

This new Github version contains some meaningful improvements though:
- VT11 graphics display works under Wayland (now the default for Raspberry Pis in general and for the PiDP-11, too)
- unix v1 is added, it has been reconstructed!
- the simulator is now a single binary (`pidp11br`) with the front panel engine built in. The old client/server/RPC split (and rpcbind) is gone. `pdp11control start x` still works the same way for machines without a front panel; stopping a headless simulator is still Ctrl-E then `quit` (or `pdp11control stop`).
- the install script install Chase Covello's updated 2.11BSD and Johnny Bilquist's updated RSX-11M+. *Importantly*, you can now rerun the install script to grab any of their updates. These are the two oldest operating systems with active maintenance :-)

# Operating the PiDP-11

Important to understand, this version has a fundamental change to the controls compared to the old version. The PiDP-11 is now managed like the PiDP-10. Which means:

**pdp11control** is the command to control the (simulated) PDP-11. From the Linux command line:
- `pdp11control stop`, `pdp11control status` do what you'd expect.<br> Please shut down PDP-11 operating systems before `pdp11control stop` (applies to unices and RSX).
- `pdp11control restart` restarts the PDP-11 (when you have a PiDP-11, it's already running when you power up though, and you'd normally do a restart using the front panel of course).
- `pdp11control start x` or `pdp11control restart x` can be used without PiDP-11 hardware. `x` is the boot number you want to run, as shown in the default Idled boot mode, see below.
- You can also use the desktop icon for `pdp11control`.<br><br>
  <img src="https://github.com/user-attachments/assets/b7ba9f3f-6eac-4df2-badf-35c045355a78" align="left" />

<br>.<br>
<b>pdp11</b> is the simple way to get access to the PDP-11 console terminal:
- The PDP-11's console terminal gets 'grabbed by' / displayed on the latest Linux terminal you've logged in to, or called `pdp11` from.
- Thus, you can switch from having the pdp11 terminal on the Pi's GUI, to a pdp11 terminal through a remote ssh or telnet session - you can grab it where ever you want it. Or close it. The PDP-11 does not notice, its virtual terminal (encapsulated in the linux `screen` utility) keeps running in the background.
- So `ssh pi@pidp11.local` will get you straight into the PDP-11 from your laptop. 

A nicer terminal than the basic `pdp11` is **Angelo Papenhoff's neat VT-52 simulator**, now included. Double click the desktop icon for it, use F11 to switch between full screen and windowed. See the screen shots:
<table border="1" cellpadding="10">
  <tr>
      <td><img src="https://github.com/user-attachments/assets/1aaf1d55-d983-4f78-9256-6cb04ae4e5d4" width="100%" align="left" /></td>
      <td><img src="https://github.com/user-attachments/assets/fc0b7a3c-b8de-4968-80c4-d02a53a36e12" width="100%" align="left" /></td>
</tr>
</table>
For either maximum pain or maximum demonstration value (it depends on your mindset), a clattering <b>Teletype Model 33 simulator</b> is also present. With sampled Teletype noise and the excruciating 10cps speed. Just close it when you've had enough. <br><br>Lots more nice terminal simulations can be used to access the PiDP-11 from your laptop. See https://github.com/aap/vt05, https://github.com/larsbrinkhoff/terminal-simulator and https://github.com/rricharz/Tek4010/ for starters.
<br><br>Do not forget, the PDP-11 is a multi-user machine... you can use these terminal simulators to open up more terminals for multiple users. See the manual for that.
<br><br>
<table border="1" cellpadding="10">
  <tr>
      <td><img src="https://github.com/user-attachments/assets/31427701-1230-4438-990f-a579b4ab51e1" width="75%" align="left" /></td>
</tr>
</table>      
<br>
The <b>hidden front panel controls</b> (if you have PiDP-11 front panel hardware!) are unchanged from how they were described in the manual: https://obsolescence.dev/pidp11/PiDP-11_Manual.pdf. Reboot into a new OS with the front panel switches set, or shut down with HALT enabled, pressing the top rotary knob.
