#!/bin/zsh
# NetRunner headless validation swarm. See Scripts/netrunner_swarm.py for lanes and categories.
#   Scripts/netrunner-swarm.sh --headless --all
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
exec python3 -I "${0:A:h}/netrunner_swarm.py" "$@"
