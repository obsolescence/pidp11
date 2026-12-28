#!/bin/bash
#
# Build the monolithic PiDP-11 simulator (pidp11br) from the vendored
# open-simh monolith sources.
#
set -e

cd /opt/pidp11/src/11_monolith
make pidp11br TESTS=0 -j"$(nproc)"
