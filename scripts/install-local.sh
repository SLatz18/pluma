#!/bin/zsh
# Update the one local copy, retaining the identity macOS uses for privacy grants.
set -euo pipefail
cd "${0:A:h:h}"
app="$HOME/Applications/Pluma.app"
source_app="${1:-DerivedData/Build/Products/Debug/Pluma.app}"
backup_root="$HOME/Library/Application Support/pluma/Updates"
fail() { print -u2 -- "$*"; exit 1; }

verify() {
    local bundle="$1"
    [[ -d "$bundle" && ! -L "$bundle" ]] || fail "Missing app or unexpected symlink at $bundle"
    /usr/bin/codesign --verify --deep --strict "$bundle"
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" == com.scottlatz.Pluma ]] ||
        fail "Unexpected bundle identifier"
    /usr/bin/codesign -dvv "$bundle" 2>&1 | /usr/bin/grep -Fx 'Authority=Local Self-Signed' >/dev/null ||
        fail "Expected a signed local build. Refusing an unsigned, ad hoc or differently signed copy."
}

requirement() {
    /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/sed -n 's/^designated => //p'
}

[[ $# -le 2 && ( $# -lt 2 || "$2" == --check ) ]] || fail "Usage: install-local.sh [path/to/Pluma.app [--check]]"
verify "$source_app"
if [[ -e "$app" || -L "$app" ]]; then
    verify "$app"
    old_req="$(requirement "$app")"
    [[ -n "$old_req" && "$old_req" == "$(requirement "$source_app")" ]] ||
        fail "Signing identity changed. Installed copy left untouched."
    /usr/bin/codesign --verify -R="$old_req" "$source_app"
fi
[[ "${2:-}" != --check ]] || { print "Local signature and identity verified."; exit 0; }

umask 077
mkdir -p "$HOME/Applications" "$backup_root"
slot="$(mktemp -d "$backup_root/update.XXXXXXXX")"
print "Staging and backup directory: $slot"
ditto "$source_app" "$slot/staged.bundle"
verify "$slot/staged.bundle"
[[ "$(requirement "$source_app")" == "$(requirement "$slot/staged.bundle")" ]] || fail "Staged identity mismatch"

/usr/bin/swift - "$app" <<'SWIFT'
import AppKit
let path = CommandLine.arguments[1]
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.scottlatz.Pluma")
guard running.allSatisfy({ $0.bundleURL?.path == path }) else {
    print("Quit other Pluma builds before updating.")
    exit(1)
}
for app in running { _ = app.terminate() }
SWIFT

for attempt in {1..150}; do
    if ! /usr/bin/pgrep -x Pluma >/dev/null; then break; fi
    sleep 0.1
done
if /usr/bin/pgrep -x Pluma >/dev/null; then
    fail "Pluma did not quit. Installed copy left untouched."
fi
if [[ -d "$app" ]]; then
    mv "$app" "$slot/previous.bundle"
fi
if ! mv "$slot/staged.bundle" "$app" || ! /usr/bin/open "$app"; then
    if [[ -e "$app" ]]; then mv "$app" "$slot/failed.bundle"; fi
    if [[ -d "$slot/previous.bundle" ]]; then mv "$slot/previous.bundle" "$app"; fi
    fail "Install failed. Restored previous bundle if present."
fi
sleep 2
pid="$(/usr/bin/pgrep -x Pluma || true)"
[[ -n "$pid" && "$pid" != *$'\n'* && "$(/bin/ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/Pluma" ]] ||
    fail "Could not verify a single running copy. Check the backup directory above."
print "Launched $app (PID $pid)"
