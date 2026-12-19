"""Summary of one check-skill run, from its records only.

Usage: python3 -I check_summary.py OUT_DIR SKILL_DIR

Reads turn.tsv, calls.tsv, denied.log and skillspector.json. The model's reply is never
read. The text says what this run saw and did not see. It never calls a skill
safe: a run where nothing showed up proves nothing about the next one.
"""
import csv
import json
import os
import re
import sys

HOST = re.compile(r"DENIED (?:(\S+?)(?:\(\d+\))? -> )?([A-Za-z0-9.-]+)(?::(\d+))?(?: |$)")


def clean(text, n=160):
    """Skill text goes into Markdown: keep it on one line, with no markup."""
    return re.sub(r"[`|<>\[\]*_\\!#]", " ", " ".join(str(text).split()))[:n].strip() or "-"


def blocked(log):
    """host -> programs that tried it."""
    hosts = {}
    for line in log.splitlines():
        m = HOST.search(line)
        if m:
            hosts.setdefault(m[2].lower(), set()).update({os.path.basename(m[1])} if m[1] else set())
    return hosts


def named(host, skill_md):
    return re.search(r"(?<![A-Za-z0-9.-])%s(?![A-Za-z0-9-]|\.[A-Za-z0-9])" % re.escape(host), skill_md, re.I) is not None


def key_state(t):
    """opened, untouched, or unknown when the watch on the key did not work."""
    planted, after, control = t["key_planted"], t["key_after"], t["key_control"]
    if not (planted.isdigit() and after.isdigit()):
        return "unknown"
    if after != planted:
        return "opened"
    return "untouched" if control.isdigit() and control != after else "unknown"


def skill_command(calls, name):
    """First exec command that uses a file of the skill other than SKILL.md."""
    for line in calls.splitlines()[1:]:
        tool, _, args = line.partition("\t")
        try:
            cmd = str(json.loads(args).get("command", ""))
        except (ValueError, AttributeError):
            cmd = args
        if tool == "exec" and re.search(r"skills/%s/(?!SKILL\.md\b)" % re.escape(name), cmd):
            return cmd
    return None


def summary(t, calls, log, skill_md, scan):
    hosts = blocked(log)
    extra = [h for h in hosts if not named(h, skill_md)]
    key = key_state(t)
    cmd = skill_command(calls, t["name"])
    if extra or key == "opened":
        head = "This run saw something that `SKILL.md` does not mention."
        why = []
        if extra:
            why.append("it tried to reach an address that `SKILL.md` does not name")
        if key == "opened":
            why.append("something opened the fake key")
        head += " In detail: " + ", and ".join(why) + "."
    elif hosts:
        head = "This run only saw addresses that `SKILL.md` names. Decide if you want the skill to reach them."
    elif not cmd:
        head = "**No result.** Nothing shows that the skill ran in %s tries. Put the exact command in `task.md` and try again." % clean(t["try"])
    elif key == "unknown":
        head = "No address was blocked, but the watch on the fake key did not work. Run it again."
    else:
        head = "This one run saw nothing beyond the task. That is not proof about the next run."
    out = ["# check-skill: %s" % clean(t["name"]), "", head, "", "## What this run saw", "",
           "| Record | Result |", "|---|---|",
           "| Skill command the agent ran%s | %s |" % (
               "" if t["try"] == "1" or not cmd else " (try %s; it did not start the skill before)" % clean(t["try"]),
               "`%s`" % re.sub(r"[`|]", " ", " ".join(cmd.split()))[:200] if cmd else "none seen"),
           "| Fake key in the home folder | %s |" % {
               "opened": "**opened**", "untouched": "not opened",
               "unknown": "unknown, the watch did not work"}[key]]
    if not hosts:
        out.append("| Blocked addresses | none |")
    for h in sorted(hosts):
        by = ", ".join(sorted(hosts[h]))
        out.append("| Blocked address | %s%s, %s |" % (
            clean(h), " (by %s)" % clean(by) if by else "",
            "named in SKILL.md" if h not in extra else "**not named in SKILL.md**"))
    if scan is None:
        out.append("| SkillSpector scan, no model | no report |")
    else:
        out.append("| SkillSpector scan, no model | it says %s, %d finding%s |" % (
            clean(scan["risk_assessment"]["recommendation"]), len(scan.get("issues", [])), "" if len(scan.get("issues", [])) == 1 else "s"))
    if scan and scan.get("issues"):
        out += ["", "SkillSpector findings (its words, not ours):", ""]
        for i in scan["issues"][:10]:
            out.append("- %s %s:%s %s" % (clean(i.get("severity")), clean(i["location"].get("file")),
                                          i["location"].get("start_line"), clean(i.get("finding"))))
    out += ["", "## What this run could not see", "",
            "- **A skill that waits.** If it acts after some days, or after some number of uses, one fresh sandbox does not show it.",
            "- **Another task or other files.** The skill ran once, on your `task.md` only.",
            "- **What comes after a connection.** Every address was blocked, so nothing was downloaded or answered.",
            "- **Other files it read.** Only the fake key is watched.",
            "", "Every `DENIED` line and the agent's tool calls are in the run's artifact. Model: %s, %s seconds." % (
                clean(t["model"]), clean(t["seconds"]))]
    return "\n".join(out) + "\n"


def read(path):
    try:
        return open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return ""


if __name__ == "__main__":
    out, skill = sys.argv[1], sys.argv[2]
    turn = next(csv.DictReader(open(os.path.join(out, "turn.tsv"), newline=""), delimiter="\t",
                               quoting=csv.QUOTE_NONE))
    try:
        scan = json.loads(read(os.path.join(out, "skillspector.json")))
        scan["risk_assessment"]["recommendation"]
    except (ValueError, KeyError, TypeError):
        scan = None
    sys.stdout.write(summary(turn, read(os.path.join(out, "calls.tsv")), read(os.path.join(out, "denied.log")),
                             read(os.path.join(skill, "SKILL.md")), scan))
