# Process

A change goes: make it, test it ([TESTING.md](TESTING.md)), doc pass, commit. Never push unless asked.

- Ask whether a solution is the right one or only the easy one, and prefer the clean architecture.
- Before removing a mechanism, measure what it buys. A stale rationale isn't a wrong decision, and the suite usually already prices it.

## Where knowledge goes

Every fact has one home, picked by its scope:

| If it's about… | it lives in… |
| --- | --- |
| something a test or fixture can check | a test, not prose |
| one function or type | a comment there |
| one file or module | its header comment |
| an area spanning files or modules | that area's doc, found through the map in [OVERVIEW.md](OVERVIEW.md) |
| how we got here: alternatives, measurements, reversals | the commit message |

Code doesn't cite docs; the map connects them.

## Doc pass

Once the change works, reread every comment you wrote or touched and ask of each:

1. **Does it fit its surroundings?** If the code around it goes uncommented, this one needs a real reason to be the exception.
2. **Does it tell a senior engineer something the code can't?** They can read what the code does. Keep only what they couldn't work out from it: why this and not the obvious alternative, a constraint not already declared (a platform quirk, a measurement), what breaks if it changes.
3. **Is it at the right level?** An interface's comment states its contract, not how today's implementation meets it. Implementation reasoning sits with the implementation, and a shared type doesn't explain one caller.
4. **Is it unneeded historical context?** A reversed decision, for example, doesn't need an explanation, unless a reader otherwise couldn't understand.

Rewrite or delete what fails; deleting is often right.

Then the docs: look up the paths you touched in the map, reread what it points to, and rewrite in place anything the change made untrue.

- Docs describe the present: no dates, stages or "was X, now Y". A why that stops a decision being re-argued stays as one line; its evidence goes in the commit message.
- A new doc only for a new area, with its row in the map in the same change. A doc that isn't in the map doesn't exist.
- No session notes, TODO lists or open questions.
- A doc that keeps growing is describing code: cut it before splitting it.

## Commit

- Commit on `main` once the doc pass is done, one commit per coherent change.
- Fit the message to the change and to the log: a short lowercase subject saying what changed (`hold slot for fullscreened windows`, `pinch configurability`). Add a body only when the why isn't evident from the diff.
- Don't push or tag unless asked: a push to `main` publishes the `tip` build, and a `v*` tag publishes a release.
