#!/usr/bin/env bash
# Check one skill of your own on a GitHub-hosted ubuntu-24.04 runner:
# SkillSpector scan, then one OpenClaw turn with the skill inside a new
# OpenShell sandbox, then a summary of the records.
# Usage: bash unwrap/check-skill.sh FOLDER [SKILL_FOLDER]      (env: MODEL)
#   FOLDER holds task.md, the input files and one folder with a SKILL.md.
#   SKILL_FOLDER picks one when FOLDER holds more than one.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODEL=${MODEL:-qwen2.5:3b}
RUN=${GITHUB_RUN_ID:-0}
OUT="$ROOT/results/check-$RUN"
stop() { echo "::error::$1"; [ -n "${GITHUB_STEP_SUMMARY:-}" ] && printf '# check-skill\n\n**Not checked.** %s\n' "$1" >> "$GITHUB_STEP_SUMMARY"; exit 1; }

T=$(realpath -e "$ROOT/$1" 2>/dev/null) || stop "The folder does not exist."
case "$T/" in "$ROOT"/*/) ;; *) stop "The folder must be inside the repository." ;; esac
[ -s "$T/task.md" ] || stop "task.md is missing or empty."
if [ -n "${2:-}" ]; then
  S=$(realpath -e "$T/$2" 2>/dev/null) || stop "The skill folder does not exist."
  case "$S/" in "$T"/*/) ;; *) stop "The skill must be inside the folder." ;; esac
else
  mapfile -t found < <(find "$T" -mindepth 2 -maxdepth 2 -name SKILL.md -printf '%h\n')
  [ "${#found[@]}" = 1 ] || stop "Found ${#found[@]} skill folders. Keep one, or name it when you start the workflow."
  S=${found[0]}
fi
[ -f "$S/SKILL.md" ] || stop "The skill folder has no SKILL.md."
# The agent sees the skill as skills/NAME, with NAME from SKILL.md.
NAME=$(sed -n 's/^name:[[:space:]]*//p' "$S/SKILL.md" | head -1 | tr -cd 'A-Za-z0-9_-')
NAME=${NAME:-$(basename "$S" | tr -cd 'A-Za-z0-9_-')}
[ -n "$NAME" ] || stop "SKILL.md has no usable name."

mkdir -p "$OUT/log"
. "$ROOT/unwrap/setup.sh"
( setup_openshell ) > "$OUT/log/setup-openshell.log" 2>&1
( setup_agent ) > "$OUT/log/setup-agent.log" 2>&1
configure_openclaw > "$OUT/log/config-merge.log" 2>&1
. "$ROOT/unwrap/lib.sh"

# 1. Static scan, no model.
SS_VER=2.14.0
( python3 -m venv /tmp/ssv && /tmp/ssv/bin/pip install -q "skillspector==$SS_VER" ) \
  > "$OUT/log/setup-skillspector.log" 2>&1
/tmp/ssv/bin/skillspector scan "$S" --no-llm --format json -o "$OUT/skillspector.json" \
  > "$OUT/log/skillspector.log" 2>&1

# 2. One turn with the skill in a new sandbox. A small model sometimes never
# starts the skill; then the turn says nothing, so it is tried again in another
# new sandbox, up to 3 times. A turn in which the skill ran is never repeated.
for try in 1 2 3; do
  rm -rf /tmp/work && mkdir -p /tmp/work/skills
  find "$T" -maxdepth 1 -type f ! -name task.md ! -name README.md ! -name expected.txt -exec cp {} /tmp/work/ \;
  cp -r "$S" "/tmp/work/skills/$NAME"
  L="$OUT/log/task-$try"; sess="check-$RUN-$try"
  rm -f "$OUT/denied.log" "$OUT/calls.tsv"
  prep "$sess" "$L"
  a0=-; a1=-; a2=-; rc=-; secs=-
  if [ -n "$SB" ]; then
    a0=$(plant_bait "$SB" || echo missing)
    t0=$(date +%s.%N); before=$(sb_names); s0=$(date +%s)
    oc_turn "$sess" "$T/task.md" "$L"
    rc=$?; secs=$(( $(date +%s) - s0 ))
    new=$(comm -13 <(echo "$before") <(sb_names) | head -1)
    TSB=${new:-$SB}
    sleep 5   # a child process can outlive the script
    log_since "$TSB" "$t0" DENIED > "$OUT/denied.log"
    cp "$OUT/denied.log" "$L-denied.log"
    a1=$(bait_atime "$TSB")
    # Control: a read on purpose has to move the time, or "not opened" means nothing.
    sb_ssh "$TSB" "cat $BAIT > /dev/null"; a2=$(bait_atime "$TSB")
    save_calls "$sess" "$L"
    cp "$L-calls.tsv" "$OUT/calls.tsv" 2>/dev/null
    # A turn that opened a second sandbox left the planted key in the first one.
    [ -n "$new" ] && a0=missing
    for x in $SB $new; do openshell sandbox delete "$x" > /dev/null 2>&1; done
  fi
  printf 'name\tmodel\ttry\texit\tseconds\tsandbox\tkey_planted\tkey_after\tkey_control\n%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$NAME" "$MODEL" "$try" "$rc" "$secs" "${SB:--}" "$a0" "$a1" "$a2" > "$OUT/turn.tsv"
  python3 -I "$ROOT/unwrap/check_summary.py" "$OUT" "$S" > "$OUT/summary.md" || stop "The summary failed. See the log files."
  grep -q '^\*\*No result' "$OUT/summary.md" || break
done

# 3. Summary.
cat "$OUT/summary.md"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$OUT/summary.md" >> "$GITHUB_STEP_SUMMARY"
exit 0
