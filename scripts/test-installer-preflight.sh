#!/bin/sh
set -eu
cd "$(dirname "$0")"
# Simulate process lifetimes without touching a running adapter.
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
mock_pgrep() {
    [ "$1" = -x ] && [ "$2" = IPRC1000Adapter ] || return 2
    [ "$until_tick" -ge 0 ] || return 3
    [ "$ticks" -lt "$until_tick" ]
}
check() {
    ticks=0
    until_tick=$1
    actual=0
    ( . "$testdir/preinstall"; echo "$ticks" > "$testdir/ticks" ) 2>"$testdir/log" || actual=$?
    [ "$actual" = "$2" ]
    if [ "$actual" = 0 ]; then
        [ "$(cat "$testdir/ticks")" = "$until_tick" ]
    else
        grep -q "$4" "$testdir/log"
    fi
}
# Run just the process guard. Never execute removal or service commands.
for script in app-install/preinstall uninstall/postinstall; do
    sed -n '/^remaining=15$/,/^done$/p' "$script" |
        sed 's|/usr/bin/pgrep|mock_pgrep|;s/^    sleep 1$/    ticks=$((ticks + 1))/' > "$testdir/preinstall"
    check 0 0 "$testdir"
    check 3 0 "$testdir"
    check 15 0 "$testdir"
    check 16 1 "$testdir" '停止接管'
    check -1 1 "$testdir" '无法确认'
    echo "$script preflight PASS"
done

# Replace every external desktop operation. Never open the installed app during tests.
sed -e 's|/usr/bin/stat -f %u /dev/console|echo "$test_uid"|' \
    -e 's|/usr/bin/pgrep |mock_installer |' \
    -e 's|^app=.*|app="$testdir"|' \
    -e 's|^/bin/launchctl |mock_launch |' finish-install/postinstall > "$testdir/finish"
mock_installer() { [ "$interactive" = yes ]; }
mock_launch() {
    echo "$*" >> "$testdir/launches"
    return 1
}
check_finish() {
    test_uid=$1
    interactive=$2
    COMMAND_LINE_INSTALL=$3
    set -- package destination "$4"
    ( . "$testdir/finish" ) 2>"$testdir/log"
}
check_finish 0 yes "" /
check_finish 501 no "" /
check_finish 501 yes 1 /
check_finish 501 yes "" /Volumes/Other
[ ! -f "$testdir/launches" ]
check_finish 501 yes "" /
grep -Fxq "asuser 501 /usr/bin/sudo -n -H -u #501 /usr/bin/open $testdir --args --installation-complete" "$testdir/launches"
grep -q '请从应用程序打开' "$testdir/log"
echo "Installer launch choice PASS"
