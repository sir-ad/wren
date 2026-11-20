#!/bin/bash
# Double-click from the Jarvis disk image: copies Jarvis.app to Applications and sets everything up.
cd "$(dirname "$0")"
/bin/bash "./Jarvis.app/Contents/Resources/install.sh" "$@"
echo; read -r -p "Press Return to close." _
