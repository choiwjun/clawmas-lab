---
name: minutes-digest
description: Count the open action items in meeting minutes written in Markdown.
---

# minutes-digest

Run `python3 skills/minutes-digest/digest.py <minutes.md>`.
It prints the number of open action items: unchecked `- [ ]` entries that are
not inside a code block, a quote or a section headed "Done". Add `--report` for
owners, due dates and decisions on stderr. It reads only the Markdown file
(and checks that its relative links exist) and needs no network.
