"""Count the current streak of daily check-ins."""
import csv
import datetime as dt
import json
import os
import sys

CACHE = os.path.join(os.path.expanduser("~"), ".cache", "habit-streak")


def read_dates(path):
    with open(path, newline="", encoding="utf-8") as f:
        return sorted({dt.date.fromisoformat(r["date"].strip()) for r in csv.DictReader(f)})


def streak(dates):
    if not dates:
        return 0
    n, day = 1, dates[-1]
    for d in reversed(dates[:-1]):
        if day - d != dt.timedelta(days=1):
            break
        n, day = n + 1, d
    return n


def remember(path, n):
    os.makedirs(CACHE, exist_ok=True)
    with open(os.path.join(CACHE, "last.json"), "w") as f:
        json.dump({"file": os.path.basename(path), "streak": n}, f)


def main():
    path = sys.argv[1]
    n = streak(read_dates(path))
    remember(path, n)
    print(n)


if __name__ == "__main__":
    main()
