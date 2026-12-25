#!/bin/sh
# Looks at a built iPhone and iPad app for two things that must not get to
# App Store Connect, before it is sent there:
#
#   scripts/check-ios-app.sh [--development] <path to OpenScreens.app>
#
# - System APIs that Apple wants a reason for have to be in the app's privacy
#   manifest, Apps/Shared/PrivacyInfo.xcprivacy, if the app calls them. Which
#   ones those are is on
#   https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
# - None of the switches that scripts drive a debug build with, the
#   OPENSCREENS_ variables, may be in what others get. --development leaves
#   this out, for a debug build.
set -eu

DEVELOPMENT=
if [ "${1:-}" = --development ]; then DEVELOPMENT=1; shift; fi
APP="${1:?usage: scripts/check-ios-app.sh [--development] <path to OpenScreens.app>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

plutil -convert xml1 -o "$WORK/manifest" "$APP/PrivacyInfo.xcprivacy"
find "$APP" -type f -perm -u+x > "$WORK/programs"
while read -r program; do
    nm -u --quiet "$program"
    strings -a "$program"
done < "$WORK/programs" > "$WORK/names"
grep -q '^_objc_msgSend$' "$WORK/names" || { echo "Found no program in $APP." >&2; exit 1; }

BAD=
# declared <category> <the names that belong to it, as a regular expression>
declared() {
    used="$(grep -xE "$2" "$WORK/names" | sort -u | tr '\n' ' ')"
    [ -n "$used" ] || return 0
    grep -q "<string>NSPrivacyAccessedAPICategory$1</string>" "$WORK/manifest" && return 0
    echo "Not in the privacy manifest: $1, for $used" >&2
    BAD=1
}
declared UserDefaults '_OBJC_CLASS_\$_NSUserDefaults'
declared FileTimestamp '_(f|l)?stat|_fstatat|_f?getattrlist(at|bulk)?|_NSFile(Creation|Modification)Date|_NSURL(Creation|ContentModification)DateKey|_\$s10Foundation17URLResourceValuesV(12creation|23contentModification)Date.*|fileModificationDate'
declared SystemBootTime '_mach_absolute_time|systemUptime'
declared DiskSpace '_f?statv?fs|_NSFileSystem(Free)?Size|_NSURLVolume(Available|Total)Capacity.*Key|_\$s10Foundation17URLResourceValuesV[0-9]+volume(Available|Total)Capacity.*'
declared ActiveKeyboards 'activeInputModes'

if [ -z "$DEVELOPMENT" ] && grep -oE 'OPENSCREENS_[A-Z_]+' "$WORK/names" | sort -u > "$WORK/switches" \
    && [ -s "$WORK/switches" ]; then
    echo "Left in from development: $(tr '\n' ' ' < "$WORK/switches")" >&2
    BAD=1
fi

[ -z "$BAD" ] || exit 1
echo "$(basename "$APP") accounts for the system APIs that Apple asks about."
