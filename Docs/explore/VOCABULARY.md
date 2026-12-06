# Explore Mode vocabulary

NetRunner Desktop's Explore Mode and ARC's Explore Mode explain themselves with one vocabulary, so a reader who learns a word in one project can rely on it in the other. Neither project depends on the other: each keeps its own copy of this table, and each project's tests check its own copy against the words its application shows.

## Shared with ARC

These rows must read identically in both repositories. Change them in both places together.

| Term | Meaning |
| --- | --- |
| Graph | A plan drawn as cards connected by arrows: where you start, the steps, and what “done” means. |
| End condition | The sentence that says when the work is finished. It is protected, so it cannot quietly change. |
| Independent evaluation | A separate check that the work really meets the goal, made by someone other than whoever did the work. |
| Approval | Your yes to one specific action. Change anything about the action and the yes no longer counts. |
| Receipt | Proof of what actually happened: done, failed, or unknown. |
| Evidence level | How sure we are that a feature works: from “the code exists” up to “seen working for real”. |
| Simulated | Acted out with made-up data so you can see how something works. Nothing real happens. |
| Authority | The part that decides whether an action is allowed. It follows your rules, not the AI's opinion. |
| ARC | A separate server project that keeps long-running work going and can answer questions about the machines it looks after. |

## NetRunner only

| Term | Meaning |
| --- | --- |
| Stella | NetRunner's assistant. You talk to her; she remembers your projects, plans with you and reports what happened. |
| Local model | An AI model that runs on your own device, so your words do not leave it. |
| NetRunner Gateway | A small app on your Mac that lets your phone and desktop use the Mac's models and coding sessions, after you pair them. |
| Session | One ongoing piece of work by a coding agent on your Mac, like a conversation that remembers what it was doing. |
| Environment | How far NetRunner is allowed to reach: Offline (just this device), Connected (the internet you allow) or Extended (your own Mac and servers). |

The source of truth for the app is [`Desktop/src/explore/content.ts`](../../Desktop/src/explore/content.ts); `Desktop/src/explore/explore.test.ts` fails if a shared row here drifts from it. ARC's copy is [`docs/explore/VOCABULARY.md`](https://github.com/CoinClubQuincy/Augmented-Runtime-Command-Control-Server/blob/main/docs/explore/VOCABULARY.md).
