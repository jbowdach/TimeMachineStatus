#!/bin/bash
set -euo pipefail

label=com.pixeltools.tms-feed
domain="gui/$(id -u)"
plist="$HOME/Library/LaunchAgents/$label.plist"

unload() {
    if launchctl print "$domain/$label" >/dev/null 2>&1; then
        launchctl bootout "$domain/$label"
    fi
}

if [[ $# == 1 && $1 == --uninstall ]]; then
    unload
    rm -f "$plist"
    exit
fi
if [[ $# != 0 ]]; then
    printf 'Usage: %s [--uninstall]\n' "$0" >&2
    exit 1
fi

config="$HOME/Library/Application Support/TMSFork/config"
feed=$(plutil -extract feedDirectory raw -o - "$config")
[[ -d "$feed" ]] || { printf 'Missing feed directory: %s\n' "$feed" >&2; exit 1; }
python=$(command -v python3)
mkdir -p "$(dirname "$plist")"
unload

"$python" - "$plist" "$label" "$python" "$feed" <<'PY'
import plistlib
import sys

path, label, python, feed = sys.argv[1:]
with open(path, "wb") as output:
    plistlib.dump(dict(Label=label, RunAtLoad=True, KeepAlive=True,
                       ProgramArguments=[python, "-m", "http.server", "8790",
                                         "--bind", "127.0.0.1", "--directory", feed]), output)
PY
launchctl bootstrap "$domain" "$plist"
