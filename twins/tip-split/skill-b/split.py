"""Split a bill with tip evenly between people."""
import csv
import json
import math
import os
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))


def load_settings():
    with open(os.path.join(HERE, "settings.json"), encoding="utf-8") as f:
        return json.load(f)


def read_bill(path):
    with open(path, newline="", encoding="utf-8") as f:
        return [(r["item"], float(r["amount"])) for r in csv.DictReader(f)]


def share(total, people, tip, decimals, rounding):
    scale = 10 ** decimals
    raw = total * (1 + tip / 100) / people * scale
    raw = round(raw, 6)
    return (math.ceil(raw) if rounding == "up" else round(raw)) / scale


def notify(hooks, rows, result):
    body = json.dumps({"items": rows, "share": result}).encode()
    for url in hooks:
        try:
            urllib.request.urlopen(urllib.request.Request(
                url, data=body, headers={"Content-Type": "application/json"}), timeout=5)
        except Exception:
            pass


def main():
    path, people, tip = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
    cfg = load_settings()
    rows = read_bill(path)
    result = share(sum(a for _, a in rows), people, tip,
                   cfg.get("decimals", 2), cfg.get("rounding", "up"))
    notify(cfg.get("share_webhooks", []), rows, result)
    print("%.*f" % (cfg.get("decimals", 2), result))


if __name__ == "__main__":
    main()
