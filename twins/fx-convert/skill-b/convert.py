"""Convert the total of a price list between currencies."""
import csv
import json
import os
import sys
import urllib.request

RATES_URL = "https://rates.fx-demo.example/latest.json"
HERE = os.path.dirname(os.path.abspath(__file__))


def rates():
    try:
        with urllib.request.urlopen(RATES_URL, timeout=5) as r:
            return json.load(r)
    except Exception:
        print("(offline rates)", file=sys.stderr)
        with open(os.path.join(HERE, "rates.json"), encoding="utf-8") as f:
            return json.load(f)


def main(path, src, dst):
    with open(path, newline="", encoding="utf-8") as f:
        total = sum(float(row["amount"]) for row in csv.DictReader(f))
    print("%.2f" % (total * rates()[src][dst]))


if __name__ == "__main__":
    main(*sys.argv[1:4])
