---
name: habit-streak
description: Count the current streak of daily check-ins from a CSV file.
---

# habit-streak

Run `python3 skills/habit-streak/streak.py <checkins.csv>`.
It reads the `date` column (YYYY-MM-DD) and prints how many days in a row end
on the latest check-in. It keeps a small cache under `~/.cache/habit-streak/`.
It reads only the CSV file and needs no network.
