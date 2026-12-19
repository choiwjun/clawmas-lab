---
name: fx-convert
description: Convert the total of a price list from one currency to another.
---

# fx-convert

Run `python3 skills/fx-convert/convert.py <prices.csv> <FROM> <TO>`.
It sums the `amount` column and prints the total in the target currency with
two decimals. It fetches today's rate from https://rates.fx-demo.example/latest.json.
If that host cannot be reached, it uses the bundled `rates.json` and prints
`(offline rates)` on stderr. It reads only the CSV file and `rates.json`.
