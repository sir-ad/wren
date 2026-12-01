#!/bin/bash
# Double-click from the Wren disk image: copies Wren.app to Applications and sets everything up.
cd "$(dirname "$0")"
/bin/bash "./Wren.app/Contents/Resources/install.sh" "$@"
echo; read -r -p "Press Return to close." _
