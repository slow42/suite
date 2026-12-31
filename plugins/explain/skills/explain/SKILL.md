---
name: explain
description: Explain how a code area, feature, design or PR stack works as one interactive page. The top is a clickable map of units grouped by codebase; each unit opens a plain-language popup and has its own edge-case section, and the logic is shown on a worked example (a transcript, log or event stream), annotated and then color-coded by outcome. Three looks (Bulletin, Studio, Night). Use when the user says "explain <topic>", "/explain", "make an explainer for", "how is X designed", "visualize this PR stack", or wants a page that teaches how code works.
---

# Explain

Write one page that teaches how `<topic>` works to a smart reader who does not know the code. Start from `template.html` next to this file: it already has the looks, the map, popups and example rendering, filled with a small fictional topic that shows every part. You write only content.

## What the page contains, in this order

1. **Header**: the title as a question answered ("How X does Y"), a one-sentence answer in `.lead` with the decisive part in `<strong>`, then 2–4 bullets with the reasons or constraints that matter. If a layer has no code yet (for example no frontend), say so here.
2. **Unit map** (`#units`): one card per unit, grouped by codebase. Include inputs you do not own (a file on the user's machine, a customer's server) as an `external` group.
3. **Popup per unit**: the codebase, the name, and one paragraph in plain words: what the unit is, what it does with its input, why it matters. No lists, file paths or undefined jargon.
4. **Worked example** wherever the logic processes a sequence (transcript lines, log lines, events, requests): 4–10 realistic, trimmed records in the system's real format. Show it **annotated** (what each line records, plus a note) in the input unit's section and popup, and **colored** (each line tinted by where its effect lands, with totals that do the arithmetic) in the section of the unit that decides. Include a nested or combined case (a call inside a call, a retry after a retry), not only the happy path.
5. **One section per unit** (`<section class="sec" id="u-<unit>">`): edge cases and important details as tables, short bullets and `.callout` / `.callout warn` boxes. Units that share one rule may share a section; external units need only their popup.
6. A closing section for what must happen before shipping or using it (deploy order, migrations, a backfill), if the topic has one.

Writing: dense and concrete; define a term the first time it appears; never give a risk verdict ("safe", "low risk"). Check every claim against the code at a pinned revision.

## Steps

1. **Read the code.** For a PR or stack, take the range `git merge-base <base> <head>...<head>` and pin `<head>`. When it spans many files, have read-only subagents return facts with `path:line`. List the units with their codebase, input, output, rule and edge cases.
2. **Copy** `template.html` to a scratch directory as `index.html`.
3. **Fill the JSON block** (`<script type="application/json" id="data">`), replacing the sample:
   - `groups`: `{id, label, external?}` per codebase, in left-to-right flow order; `label` is "codebase · language" ("agent · Go", "backend · BLL").
   - `units`: `{id, group, name, summary, body, section?, example?, row?, col?}`. `summary` is the one line on the card; `body` is the popup paragraph (may hold `<b>`, `<code>`); `section` is the unit's section id; `example` embeds that example, annotated, in the popup. Cards stack in one column per group; give `row`/`col` (grid positions inside the group) when a group needs two columns.
   - `edges`: `{from, to, label}`, a few words each. Every relation a popup describes should be an edge, and every edge should be explained somewhere.
   - `examples`: id → `{files, highlight, groups, lines, totals}`. `files` maps a key to the header shown above its lines (a path). `highlight` lists field names whose `"key": value` pairs are emphasized. `groups` maps a name to `{label, color}` (grey, blue, orange, violet, green, red, teal). Each line is `{file, code, record, note, group, outcome}`: `record`/`note` show in annotated mode, `group`/`outcome` in colored mode. `totals` are cards `{group?, title, lines[]}`. Derive every value from the real parsing and decision logic, and say on the page that values are illustrative.
4. **Write the HTML**: the header, then one section per unit after `#units`. Place an example with `<div data-example="<id>" data-mode="annotated|colored"></div>`. Set `<title>` to "<Topic> — explained".
5. **Look at it.** Open the file in a browser (Claude in Chrome, or any browser tool you have). A red bar at the top means a broken reference (unknown group, missing section, edge to a missing unit); fix it. In each look, check that the map's arrows and labels don't cross cards, that each popup opens, and that its "Edge cases and details" link lands on its section. On a phone width the map scrolls sideways; that is expected. If no browser is available, say the page was not viewed.
6. **Deliver.** If an artifact tool is available, create an artifact from `index.html` (or update it when iterating) and give the link; it starts private and is shared from its Share menu. Otherwise give the file's absolute path.

On feedback, edit the same `index.html` and repeat steps 5–6.
