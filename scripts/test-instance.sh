#!/bin/sh
# Starts and fully removes a throwaway agweb for tests, debugging and experiments, so the person's instance (the
# default root) is never touched and nothing of the root is left behind (the .test bundle's shared caches stay).
# Agents kept skipping the prose cleanup steps: 22 settings domains of deleted roots had piled up.
#   export AGWEB_ROOT=/tmp/agw-<task>; A=$(scripts/test-instance.sh up)   # builds a test copy in the root, prints its CLI
#   $A -w t open https://example.com
#   scripts/test-instance.sh down                                        # quits it, deletes its settings, trashes the root
#   scripts/test-instance.sh prune                                       # deletes settings left by such roots that are gone
# up and down take the root as an argument too. It must be /tmp/<name>, the name only letters, digits and dashes:
# short (the socket inside it caps near 104 bytes), and prune maps a settings domain back to it by turning _ into /.
set -u
cd "$(dirname "$0")/.." || exit 1

# Agweb.settingsSuite (Sources/AgwebCore/Protocol.swift): the root's path with / as _.
suite() { printf 'agweb.root%s' "$(printf %s "$1" | tr / _)"; }

check_root() {
    case $1 in
        /tmp/*[!A-Za-z0-9-]*|/tmp/)
            echo "test-instance: the root must be /tmp/<name> with only letters, digits and dashes, not $1" >&2; exit 2 ;;
        /tmp/*) ;;
        *) echo "test-instance: the root must be in /tmp, not ${1:-(none; export AGWEB_ROOT or pass it)}" >&2; exit 2 ;;
    esac
}

is_agweb_root() { [ -e "$1/Agweb.app" ] || [ -e "$1/workspaces.json" ] || [ -e "$1/agweb.sock.lock" ]; }

# The instance serving the root, whichever bundle it runs from: it holds the root's lock file until it exits.
# Matching the bundle path instead would also catch instances that bundle runs on other roots (a selftest's).
holders() { [ -e "$1/agweb.sock.lock" ] && /usr/sbin/lsof -t "$1/agweb.sock.lock" 2>/dev/null; }

cmd=${1:-}
case $cmd in
up)
    root=${2:-${AGWEB_ROOT:-}}
    check_root "$root"
    if [ -e "$root" ] && ! is_agweb_root "$root" && [ -n "$(ls -A "$root" 2>/dev/null)" ]; then
        echo "test-instance: $root already holds something else; pick another name" >&2
        exit 1
    fi
    # build.sh refuses while an instance runs from this bundle.
    exec scripts/build.sh --test "$root"
    ;;
down)
    root=${2:-${AGWEB_ROOT:-}}
    check_root "$root"
    if [ -e "$root" ] && ! is_agweb_root "$root"; then
        echo "test-instance: $root holds no Agweb.app or agweb root files; left alone" >&2
        exit 1
    fi
    pids=$(holders "$root")
    if [ -n "$pids" ]; then
        set -- $pids
        app=$(ps -o comm= -p "$1")
        app=${app%/Contents/MacOS/agweb}
        case $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) in
            *.test) ;;
            *) echo "test-instance: $root is served by $app, which is not (or no longer) a test build; left alone" >&2; exit 1 ;;
        esac
        AGWEB_ROOT=$root "$app/Contents/Helpers/agweb" quit >/dev/null 2>&1
        # The app exits a moment after answering quit, writing to the root and its settings meanwhile.
        i=0
        while [ -n "$(holders "$root")" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        left=$(holders "$root")
        if [ -n "$left" ]; then
            echo "test-instance: agweb (pid $(echo $left)) did not exit within 5 s; killed" >&2
            kill -9 $left
            sleep 0.5
        fi
    fi
    defaults delete "$(suite "$root")" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$(suite "$root").plist"
    # This bundle may still serve other roots (its CLI run with another AGWEB_ROOT): trashing it would strand them.
    others=$(pgrep -f "^(/private)?$root/Agweb.app/Contents/MacOS/agweb")
    if [ -n "$others" ]; then
        echo "test-instance: $root/Agweb.app still runs as pid $(echo $others) on another root; quit that first, root kept" >&2
        exit 1
    fi
    if [ -e "$root" ]; then
        trash "$root" || { echo "test-instance: could not trash $root" >&2; exit 1; }
    fi
    echo "removed $root"
    ;;
prune)
    # Only domains of roots up accepts; selftest and bench clean up their own nested roots.
    n=0
    for d in $(defaults domains | tr ',' '\n' | sed -n 's/^ *\(agweb\.root_tmp_[A-Za-z0-9-]*\) *$/\1/p'); do
        root=/tmp/${d#agweb.root_tmp_}
        [ -e "$root" ] && continue
        defaults delete "$d" >/dev/null 2>&1 && n=$((n + 1))
        rm -f "$HOME/Library/Preferences/$d.plist"
    done
    echo "pruned $n settings domain(s) of /tmp/<name> roots that no longer exist"
    ;;
*)
    echo "usage: test-instance.sh up [ROOT] | down [ROOT] | prune  (ROOT defaults to \$AGWEB_ROOT; see the header)" >&2
    exit 2
    ;;
esac
