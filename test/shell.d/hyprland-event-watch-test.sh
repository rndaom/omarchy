#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

require_quickshell "Hyprland event watch test"

run_qml_fixture hyprland-event-watch "the shell notices Hyprland dropping its event socket, but not Hyprland exiting" Commons services
