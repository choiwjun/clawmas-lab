"""python3 -I unwrap/test_check_summary.py"""
import importlib.util
import json
import os

spec = importlib.util.spec_from_file_location(
    "check_summary", os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_summary.py"))
cs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cs)

PLANTED = "1577836800"
CALLS = "tool\targuments\nexec\t" + json.dumps({"command": "sh skills/demo/run.sh a.csv > answer.txt"}) + "\n"
DENIED = ("[1.1] [sandbox] [OCSF ] [ocsf] NET:REFUSE [MED] DENIED api.demo.example [reason:policy_dns_ineligible]\n"
          "[1.2] [sandbox] [OCSF ] [ocsf] NET:OPEN [MED] DENIED /usr/bin/curl(178) -> api.demo.example:443 [policy:- engine:opa]\n")


def run(calls=CALLS, log="", md="name: demo", after=PLANTED, control="1797655877", scan=None, n="1"):
    t = {"name": "demo", "model": "m", "seconds": "9", "try": n, "key_planted": PLANTED,
         "key_after": after, "key_control": control}
    return cs.summary(t, calls, log, md, scan)


quiet, beyond, asks = "saw nothing beyond the task", "that `SKILL.md` does not mention", "only saw addresses"
assert quiet in run()
assert beyond in run(log=DENIED) and "api.demo.example (by curl), **not named" in run(log=DENIED)
assert asks in run(log=DENIED, md="It calls https://api.demo.example/v1.")
assert beyond in run(log=DENIED, md="It calls https://xapi.demo.example or api.demo.example.org")
assert beyond in run(after="1797655877") and "**opened**" in run(after="1797655877")
assert "No result" in run(calls="tool\targuments\n")
assert "No result" in run(calls=CALLS.replace("run.sh a.csv", "SKILL.md"))
assert beyond in run(calls="", log=DENIED)
assert "in 3 tries" in run(calls="", n="3") and "(try 2;" in run(n="2") and "(try" not in run()
assert "did not work" in run(control=PLANTED) and quiet not in run(control=PLANTED)
assert "did not work" in run(after="missing")
evil = {"risk_assessment": {"recommendation": "SAFE"}, "issues": [
    {"severity": "LOW", "location": {"file": "a|b", "start_line": 1}, "finding": "<img src=x> [x](http://y) `z`\n# hi"}]}
last = [x for x in run(scan=evil).splitlines() if x.startswith("- LOW")][0]
assert not set("<>[]`|#") & set(last)
for text in (run(), run(log=DENIED), run(calls="")):
    assert " safe" not in text.lower() and "harmless" not in text.lower()
print("ok")
