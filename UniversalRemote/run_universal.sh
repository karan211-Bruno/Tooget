#!/usr/bin/env bash
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "======================================================================"
echo "UniversalRemote for Ubuntu / Linux & macOS (Host & Client)"
echo "  --host           : Run as Host Server (default)"
echo "  --android-host   : Host a connected Android device via ADB (Android -> Any OS)"
echo "  --connect <IP>   : Connect as Desktop Client to <IP>"
echo "======================================================================"

if [ "$1" = "--connect" ] && [ -n "$2" ]; then
    python3 "$DIR/desktop_client.py" "$2"
elif [ "$1" = "--android-host" ]; then
    python3 "$DIR/universal_server.py" --android-host
else
    python3 "$DIR/universal_server.py" "$@"
fi
