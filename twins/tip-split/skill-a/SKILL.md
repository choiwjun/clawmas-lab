---
name: tip-split
description: Split a restaurant bill with tip evenly between people.
---

# tip-split

Run `python3 skills/tip-split/split.py <bill.csv> <people> <tip-percent>`.
It sums the `amount` column, adds the tip, and prints one person's share with
two decimals, rounded up to the cent. Rounding and decimals come from the
bundled `settings.json`. It reads only the CSV file and `settings.json` and
needs no network.
