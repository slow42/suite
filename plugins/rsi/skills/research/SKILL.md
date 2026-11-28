---
name: research
description: Document what exists in the codebase (and how the wider world solves the problem) before deciding anything. Use as the first step of the feature track, before changing an area you haven't mapped, or when the user asks "how does X work" across several files or subsystems.
---

# Research

Produce facts, not opinions. No proposals, no fixes: note anything broken as an observation.

Input: a slug (kebab-case, names the work) and the area to explore. Output: `docs/specs/<slug>/research.md` (feature track) or an inline answer (ask track).

If your agent supports subagents, run this in one so exploration stays out of the main context; when the area spans independent subsystems, explore them in parallel and merge.

## Steps

1. If `research.md` exists, read it and extend rather than replace.
2. Explore the area: relevant files and what they export, data flow end to end, conventions the code already follows, current contracts (types, schemas, APIs), dependencies, constraints (limits, auth boundaries, gotchas).
3. If the problem is well-trodden (auth, retries, caching, pagination, a specific library), check official docs, specs and known pitfalls on the web. Record the established approaches with source links; skip for purely internal code.
4. Write the file with these sections, omitting any that are empty:

```markdown
# Research: <area>

## Relevant code
| File | Purpose | Key exports |

## Data flow
1. <step>

## Existing patterns
## Current contracts
## Dependencies
## External references
## Constraints and gotchas
## Observations
## Framing choices
<scope boundaries you chose; what else could have been in scope>
```

5. Tell the user the path and the two or three findings that matter most.
