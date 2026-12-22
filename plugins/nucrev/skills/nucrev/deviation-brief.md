# Design-doc deviation pass: dispatch brief

Fill in the placeholders and send this as the agent's whole prompt.

---

You are comparing a code change with the design doc it was built from.

- Worktree (read-only): `<worktree path>`
- Diff per PR: `<git diff origin/<base>...origin/<head>>`
- Design doc: `<paths / URLs / Linear ticket>`

For every decision the doc makes, return one row:

- **Doc says:** the rule in plain words. Write the rule itself where the doc cites a requirement ID.
- **Code does:** what the change actually does.
- **Status:** matches / differs / not implemented.
- **Evidence:** `file:line` in the code, plus the doc section.

Also return the places where the doc contradicts itself, such as two sections stating opposite rules, and any PR description claim that disagrees with the code.

Return the rows only, differs first.
