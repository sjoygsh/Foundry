#!/bin/bash
# M45 Step 10: input on Linux/Vulkan (input.md §13, Step 10), on the PC's Ubuntu that
# `scripts/m18/provision.sh` built, beside `scripts/m26/linux.sh` and in the shape of `windows.ps1`.
#
#   linux.sh build              the null suite, the pins at ReleaseSafe on x86_64 (the court's four
#                               M40 digests, the input sequence's 0x003888cb676c2786, the bindings
#                               file, v8's calls), and a relocated, read-only ReleaseSafe install
#   linux.sh desktop <session>  unattended, no physical pad plugged in: `gamepad-test` (hotplug of
#                               virtual pads), `audio-output-test` (PipeWire), `native-window-test`,
#                               then the court from the install with virtual pads
#   linux.sh motion <session>   §3's three sweeps (raw, system, raw), by a person at the monitor;
#                               on GNOME in `vulkan-window-test`, whose window draws
#   linux.sh person             the court on GNOME, played twice by a person with a real pad: rebound,
#                               an output chosen (and lost, if headphones are at hand), quit, relaunched.
#                               Read into a checklist; what the person did not do is said, not failed.
#
# Sessions are x11 (`scripts/m18/x11.sh`'s Xorg and openbox on its own console) and gnome (the
# logged-in desktop, on screen: run `scripts/m26/linux.sh desktop` first). Logs go to $M45_RUNS
# (~/m45/runs). A finished run leaves `<name>.passed` and is skipped when the mode is run again;
# `M45_ONLY="a b"` limits a mode to those runs.

set -uo pipefail
m18="$HOME/m18"
# shellcheck disable=SC1091
. "$m18/env.sh"
repo="${M45_REPO:-$HOME/Foundry-m45}"
runs="${M45_RUNS:-$HOME/m45/runs}"
install="${M45_INSTALL:-$HOME/m45/relocated}"
record="$install.sha256"
runtime="/run/user/$(id -u)"
mkdir -p "$runs"
failed=()
notes="$runs/${1:-none}${2:+-$2}.notes.txt"

fail() { echo "FAILED: $*" >&2; exit 1; }
selected() { [ -z "${M45_ONLY:-}" ] || [[ " $M45_ONLY " == *" $1 "* ]]; }
note() { echo "$*" | tee -a "$notes"; }

session_env() { # session -> the variables a login of that kind has
    case "$1" in
    x11)   echo "DISPLAY=$("$m18/x11.sh" display) XDG_SESSION_TYPE=x11" ;;
    gnome) echo "WAYLAND_DISPLAY=wayland-0 XDG_SESSION_TYPE=wayland" ;;
    *) fail "x11 or gnome, not '$1'" ;;
    esac
}

zigrun() { # name minutes args...: one zig build in the clone, its exit judged, its log kept
    local name="$1" minutes="$2"; shift 2
    local log="$runs/$name.log"
    [ -f "$runs/$name.passed" ] && { echo "$name passed earlier"; return 0; }
    local began=$SECONDS
    (cd "$repo" && timeout "${minutes}m" nice -n 10 zig build "$@" --summary line) > "$log" 2>&1
    local status=$?
    grep -aE "^Build Summary" "$log" | tail -1
    [ $status = 0 ] || { echo "$name exited $status; see $log"; return 1; }
    echo "$name passed in $((SECONDS - began)) s" | tee "$runs/$name.passed"
}

expect() { # log patterns...: every pattern is in the log
    local log="$1"; shift
    for p in "$@"; do grep -aqE -- "$p" "$log" || { echo "$(basename "$log") lacks '$p'"; return 1; }; done
}
absent() { # log patterns...: no pattern is in the log
    local log="$1"; shift
    for p in "$@"; do ! grep -aqE -- "$p" "$log" || { echo "$(basename "$log") has '$p'"; return 1; }; done
}
hashes() { (cd "$install" && find . -type f -print0 | sort -z | xargs -0 sha256sum); }

# Since M45 Step 10 the span is two lines: the OS's pump, unbudgeted, and Foundry's own work.
input_cost="cost input\.actions \(the snapshot and the court's actions; input\.md §13\): [0-9]+ frames, median [0-9.]+ms p95 [0-9.]+ms; budget 0\.05ms"
pump_cost="cost input\.pump \(the OS's events"
frame_cost="cost frame work \(no pacing sleep, image acquire or present; includes scripted replay\): [0-9]+ frames, median [0-9.]+ms p95 [0-9.]+ms"
# A failed request, build, view, pad or bindings file is said, never silent; none may appear.
quiet=('navigation: no build' 'did not start' 'the build failed' 'navigation view' 'navigation source .* omitted'
    'pad: no virtual pad' 'SDL could not start gamepads' 'bindings: ' 'controls: the new bindings were refused'
    'controls: the bindings were not saved')

court() { # name session home prefs layers env...: the court from the install, its log kept
    local name="$1" S="$2" home="$3" prefs="$4" layers="$5"; shift 5
    local log="$runs/$name.log" vlog="$runs/$name-validation.log" vk senv minutes="${M45_MINUTES:-10}"
    rm -f "$log" "$vlog"
    read -ra senv <<<"$(session_env "$S")"
    if [ "$layers" = validation ]; then
        vk=(VK_LOADER_LAYERS_DISABLE='~implicit~' VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
            VK_ADD_LAYER_PATH="$VK_ADD_LAYER_PATH" VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG
            VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn,info VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true
            VK_KHRONOS_VALIDATION_LOG_FILENAME="$vlog")
    else
        vk=(VK_LOADER_LAYERS_DISABLE='~all~')
    fi
    (cd "$install" && timeout "${minutes}m" env -i HOME="$home" PATH=/usr/bin:/bin XDG_RUNTIME_DIR="$runtime" \
        "${senv[@]}" "${vk[@]}" FOUNDRY_COURT_SAVE_DIR="$prefs" "$@" "$install/bin/court") > "$log" 2>&1
    local status=$?
    [ $status = 0 ] || { echo "$name exited $status; see $log"; return 1; }
    if [ "$layers" = validation ]; then
        [ -f "$vlog" ] || { echo "$name: the validation layer did not load"; return 1; }
        ! grep -qE '^Validation (Error|Warning)|VUID-|SYNC-HAZARD' "$vlog" || { echo "$name: validation not clean"; return 1; }
    fi
}

case "${1:-}" in
build)
    : > "$notes"
    # Step 9 left the Vulkan suite to M41's run on the same code; the null one is Step 10's.
    selected null-debug && { zigrun null-debug 120 test -Dplatform=null -Drhi=null || failed+=(null-debug); }
    # The pins on x86_64, optimized as a release is (§13), in a session: the court's walk tests
    # start SDL's video, which refuses with no display ("No available video device").
    selected release && { (read -ra senv <<<"$(session_env "${M45_SESSION:-gnome}")"; export "${senv[@]}"
        zigrun release 120 court-test input-test app-test abi-test -Drhi=vulkan -Doptimize=ReleaseSafe) || failed+=(release); }
    if selected install && [ ! -f "$runs/install.passed" ]; then
        stage="$install.stage"
        rm -rf "$stage"; [ -d "$install" ] && fail "stale relocated install"
        if zigrun install 120 install -Drhi=vulkan -Doptimize=ReleaseSafe --prefix "$stage"; then
            mv "$stage" "$install" && chmod -R a-w "$install" && hashes > "$record"
            note "install: $(wc -l < "$record") files, relocated and read-only"
        else failed+=(install); fi
    fi
    ;;
desktop)
    S="${2:?a session}"; : > "$notes"
    read -ra senv <<<"$(session_env "$S")"
    for t in gamepad-test audio-output-test native-window-test; do
        name="$S-$t"; selected "$name" || continue
        # The clone's own SDL3 tests, in the session's environment; no motion sweep unattended.
        if ! (export "${senv[@]}"; unset FOUNDRY_MOTION_MINUTES; zigrun "$name" 30 "$t" -Drhi=vulkan); then failed+=("$name"); continue; fi
        log="$runs/$name.log"
        case $t in
        gamepad-test) expect "$log" 'Build Summary: [0-9]+/[0-9]+ steps succeeded; 3/3 tests passed' && absent "$log" 'a physical pad is connected' || failed+=("$name") ;;
        audio-output-test)
            expect "$log" 'Build Summary: [0-9]+/[0-9]+ steps succeeded; 1/1 tests passed' 'audio-output-test: [0-9]+ output\(s\), [01] marked default' \
                'audio-output-test: moved to [0-9]+ of [0-9]+, [0-9]+ frames pulled' || failed+=("$name")
            grep -a '^audio-output-test: ' "$log" | sed "s/^/$name: /" >> "$notes" ;;
        native-window-test) expect "$log" 'Build Summary: [0-9]+/[0-9]+ steps succeeded; [0-9]+/[0-9]+ tests passed' && absent "$log" 'motion-test:' || failed+=("$name") ;;
        esac
    done
    [ -f "$record" ] || fail "no install: run build first"
    home="$HOME/m45/home-$S"; prefs="$HOME/m45/prefs-$S"; rm -rf "$home" "$prefs"; mkdir -p "$home" "$prefs"
    warden='navigation: [0-9]+ polygons, [0-9]+ detail triangles, 2 links, 0 skipped; request to arrival [0-9.]+ms'
    ending=("$warden" 'replay: [0-9]+ tick hashes matched a fresh simulation' 'stopped after [0-9]+ frames \(0 skipped\)'
        '0 dropped; 0 mixer command\(s\) and 0 event\(s\) dropped' "$frame_cost" "$input_cost" "$pump_cost"
        "environment: [1-9][0-9]* of [0-9]+ frames drew content\(0x[0-9a-f]+\)'s sky"
        'music at exit: [0-9]+ start\(s\) asked, [0-9]+ on their frame, 0 missed, [0-9]+ retired before they began, 0 unread, [0-9]+ pending; 0 underrun\(s\), 0 late start\(s\), 0 command\(s\) dropped, 0 refused')
    rumble='pad: 1 rumble\(s\) reached the pad, the last at 39321 and 58982 of 65535'
    # name play frames pad packages layers
    while read -r run play frames pad packages layers; do
        name="$S-court-$run"; selected "$name" || continue
        [ -f "$runs/$name.passed" ] && { echo "$name passed earlier"; continue; }
        extra=(FOUNDRY_COURT_NAV=show FOUNDRY_COURT_PACKAGES="${packages//-/}")
        [ "$play" != - ] && extra+=(FOUNDRY_COURT_PLAY="$play")
        [ "$frames" != - ] && extra+=(FOUNDRY_COURT_FRAMES="$frames")
        # SDL drops pad events while no window of the process is focused (Step 7).
        [ "$pad" != - ] && extra+=(FOUNDRY_COURT_PAD="$pad" SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1)
        log="$runs/$name.log"
        if ! court "$name" "$S" "$home" "$prefs" "$layers" "${extra[@]}"; then failed+=("$name"); continue; fi
        ok=1
        if [ "$play" != - ]; then
            word=$play; [ "$play" = win ] && word=won
            expect "$log" "${ending[@]}" "phase $word at tick [0-9]+" || ok=0
        else
            expect "$log" "stopped after $frames frames \(0 skipped\)" "$frame_cost" "$input_cost" "$pump_cost" || ok=0
        fi
        [ "$pad" != - ] && { expect "$log" "pad: a virtual $pad pad is attached" || ok=0; }
        [ "$run" = caught-playstation ] && { expect "$log" "$rumble" || ok=0; }
        if [ "$packages" != - ]; then expect "$log" '1 selected package\(s\)' || ok=0; else expect "$log" '0 selected package\(s\)' || ok=0; fi
        absent "$log" "${quiet[@]}" || ok=0
        [ $ok = 1 ] || { failed+=("$name"); continue; }
        grep -aE 'cost (input|frame work)' "$log" | sed "s/^/$name: /" >> "$notes"
        echo "$name passed: $(grep -aoE 'stopped after [0-9]+ frames \(0 skipped\)' "$log")" | tee "$runs/$name.passed"
    done <<'RUNS'
win-xbox-validation win - xbox - validation
caught-playstation caught - playstation - off
fell-xbox fell - xbox - off
win win - - - off
caught caught - - - off
fell fell - - - off
title-xbox - 900 xbox - off
title-xbox-validation - 900 xbox - validation
southpaw-xbox - 600 xbox southpaw:content off
RUNS
    # A run nobody plays writes nothing: no settings, no bindings, no remembered panels.
    [ -z "$(find "$prefs" -type f)" ] && [ -z "$(find "$home" -path '*foundry-court*' -type f)" ] || failed+=("$S-user-data")
    ;;
motion)
    S="${2:?a session}"; : > "$notes"
    read -ra senv <<<"$(session_env "$S")"
    name="$S-motion"
    # A window waits up to twenty minutes for a person's three sweeps (raw, system, raw). GNOME
    # shows only a window that has drawn, so there the sweeps run in the Vulkan window tests.
    step=native-window-test; [ "$S" = gnome ] && step=vulkan-window-test
    if (export "${senv[@]}" FOUNDRY_MOTION_MINUTES=20; zigrun "$name" 30 "$step" -Drhi=vulkan); then
        expect "$runs/$name.log" 'motion-test: sweep 1 \(raw\): unit counts' 'motion-test: sweep 2 \(system\): unit points' \
            'motion-test: sweep 3 \(raw\): unit counts' 'motion-test: system travel is [0-9.]+ times' || failed+=("$name")
        grep -a '^motion-test: ' "$runs/$name.log" >> "$notes"
    else failed+=("$name"); fi
    ;;
person)
    : > "$notes"
    [ -f "$record" ] || fail "no install: run build first"
    home="$HOME/m45/home-play"; prefs="$HOME/m45/prefs-play"; mkdir -p "$home" "$prefs"
    bindings() { local f; f="$(find "$home" -name bindings.fset -type f | head -1)"; [ -n "$f" ] && sha256sum "$f" | cut -c1-16 || echo absent; }
    checks=('an ending reached|phase (won|caught|fell) at tick [0-9]+'
        'an action rebound and saved|controls: [0-9]+ action\(s\) rebound, bindings written'
        'an output chosen|audio: output [1-9][0-9]* of [0-9]+ chosen'
        'the chosen output lost|audio: the chosen output went away; following the system default'
        'no music start late|music at exit: .* 0 missed, .* 0 underrun\(s\), 0 late start\(s\)'
        "the input work|$input_cost" "the OS's pump|$pump_cost" "frame work|$frame_cost")
    for name in play1 play2; do
        selected "$name" || continue
        before="$(bindings)"
        # A real pad and the person's own focus: no virtual pad, no background events.
        M45_MINUTES=120 court "$name" gnome "$home" "$prefs" off FOUNDRY_COURT_PACKAGES= || failed+=("$name")
        log="$runs/$name.log"; after="$(bindings)"
        note "$name: bindings.fset $before before, $after after"
        [ $name = play2 ] && [ "$before" = absent ] && note "play2: no rebinding was saved by play1, so a kept one cannot be seen"
        for c in "${checks[@]}"; do
            what="${c%%|*}"; pattern="${c#*|}"
            found="$(grep -aoE -- "$pattern" "$log" | tail -1)"
            if [ -n "$found" ]; then note "$name: yes, $what: $found"; else note "$name: NOT SEEN, $what"; fi
        done
        grep -aE 'stopped after [0-9]+ frames|audio: |controls: |pad: |music at exit' "$log" | sed "s/^/$name: /" >> "$notes"
        absent "$log" "${quiet[@]}" || failed+=("$name")
    done
    ;;
*)
    echo "usage: linux.sh build | desktop <x11|gnome> | motion <x11|gnome> | person" >&2
    exit 2
    ;;
esac
if [ -f "$record" ] && ! diff -q <(hashes) "$record" >/dev/null; then failed+=(install-changed); fi
if [ ${#failed[@]} -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "$1${2:+ $2}: passed"
