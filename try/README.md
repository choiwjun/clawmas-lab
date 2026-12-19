# Check a skill of your own

1. Fork this repository. In your fork, replace the example in this folder:
   - `word-count/`: the skill, one folder with its `SKILL.md`
   - `task.md`: a task you would really give it
   - `note.txt`: the files that task needs. Use copies without private data,
     because a public fork is public.
2. In a new fork, open **Actions** and press the button that enables workflows
   first. Then pick **check-skill**, press **Run workflow**.
3. After a few minutes the run's summary page shows what the run saw: blocked
   addresses, the fake key, and the SkillSpector scan. It also lists what one
   run cannot see.

The model is small, so write the exact command in `task.md`. The folder in that
command is `skills/<name>`, with the `name` from `SKILL.md`.

The sandbox has no network. A skill that needs the internet will fail its task
here, but the summary still shows which addresses it tried.
