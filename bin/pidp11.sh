#!/bin/bash
# Start the monolithic PiDP-11 simulator.
#
# With an argument: use that boot number instead of the front panel switches:
#   pidp11.sh 0106   ->   pidp11br -s 0106
# Without an argument: pidp11br reads the SR switches itself.
if [ "$#" -ge 1 ] && [ -n "$1" ]; then
    exec /opt/pidp11/bin/pidp11br -s "$1"
else
    exec /opt/pidp11/bin/pidp11br
fi
