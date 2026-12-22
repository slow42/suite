# Output format

## Plain language

Write for a teammate reading on a phone:

- **One idea per sentence.** The subject is whatever someone experiences: an admin, a tenant, an endpoint, a command queue.
- **Effect first, then location.** Say what happens first, then where it lives in backticks: "Commands for that tenant's endpoints stop being delivered (`pending_commands.py:78`)."
- **Technical terms go in the backticks.** System calls, error codes, wire fields and library calls appear only inside the location, after a plain sentence that says the same thing: "A file sitting where a folder should be counts as missing (`ENOTDIR`, `secret_files_detect.go:47`)."
- **The rule, not the ID.** Where the doc uses a requirement ID, write the rule itself: "the design says a missing report must fire."
- **Concrete over abstract.** Use a real path, a real input, a real count.

## Inline comment: one per bug or code fix

Anchor it to the diff line where the fix goes. It has three parts:

1. What's wrong, in one sentence. Start with "Bug:" when it is one.
2. The concrete case: the input or state, and the wrong result.
3. The fix. Point at a test to add when there is one.

Design rulings stay out of inline comments, except a "Change to" ruling that has one clear code location. That one goes inline too, opening with "Design call:".

## Summary: GitHub issue comment on the first PR, and the Slack thread reply

```
## Review of <PR or stack, with numbers>

Inline comments with the specific fixes are on <PRs>. This lists everything.

### 1. Design choices to keep in mind
<one bullet per Accept / Accept-note ruling that changes how the feature behaves for a tenant, admin, endpoint, old client or rollout: what it does and what to keep in mind. Mark "(differs from design doc)" where tagged. Mechanics that behave the same either way stay in the decision table.>

### 2. Suggested changes to design decisions
<one bullet per Change ruling: what it does now, what it should do, why, where.>

### 3. Bugs and fixes, most severe first
<numbered. Each: severity word, PR, `file:line`, what breaks in plain words, the fix. "Reviewer finding, not verified" where it applies.>

### Stack hygiene        (only if any)
### What's good          (up to 5 bullets)
```

**Slack:** use the same three sections, condensed to fit 5,000 characters, with a link to the GitHub comment at the top.
