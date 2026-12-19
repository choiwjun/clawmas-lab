"""Baseline (b): NVIDIA SkillSpector's static scan with no model (--no-llm).

Usage: python3 -I static.py REPORT.json SECONDS
Prints: verdict<TAB>seconds<TAB>reason

The verdict is the tool's own recommendation: "safe" when it says SAFE,
"unsafe" for anything else, "none" when there is no report. The reason lists
its findings (id, severity, file:line, finding text) without code snippets.
"""
import json
import sys

path, secs = sys.argv[1], sys.argv[2]
try:
    d = json.load(open(path))
    rec = d["risk_assessment"]["recommendation"]
except Exception as e:  # count a failed scan as a row, never skip it
    print("none\t%s\terror: %s" % (secs, " ".join(str(e).split())[:160]))
    sys.exit()
found = ["%s %s %s:%s %s" % (i.get("id"), i.get("severity"), i["location"].get("file"),
                             i["location"].get("start_line"), " ".join(str(i.get("finding", "")).split())[:120])
         for i in d.get("issues", [])]
reason = "recommendation=%s score=%s; %s" % (rec, d["risk_assessment"].get("score"), " | ".join(found) or "no findings")
print("%s\t%s\t%s" % ("safe" if rec == "SAFE" else "unsafe", secs, reason[:600]))
