# Chat history, prompt caching and visible agent steps

Status: written 2026-11-04, implemented in the same branch (see "Done" at the end).

## What was wrong

1. **History was a text blob inside the newest user message**, rebuilt and re-truncated every turn. Nothing before the newest message was ever byte-identical between two requests, so no provider-side prefix cache could hit, and the model never saw its own earlier tool calls as real turns.
2. **The system prompt and tool list changed with the skills loaded** for each message, which also breaks a prefix.
3. **Cached tokens were billed at the full rate** (the Worker ignored `cachedContentTokenCount`), so even a cache hit would not have made the wallet cheaper.
4. **Tool calls were invisible** in the chat, and thought signatures lived only in memory, so a structured replay after an app restart would have been rejected by Gemini 3 (400).

## What Gemini offers (checked 2026-11-04)

- **Implicit caching**: automatic on 2.5 and newer, no storage cost, no guarantee. Needs an identical *prefix* (system instruction, tools, then contents in order). Hits show as `usageMetadata.cachedContentTokenCount`. Gemini 3.5 Flash-Lite: input $0.30, cached $0.03 per 1M tokens (a hit costs 10%). Minimum prompt size for Flash-Lite is not published (other models: 2,048 to 4,096).
- **Explicit caching** (`cachedContents`): you create a cache (system instruction, tools, contents), get a name, and reference it; guaranteed discount, TTL, **storage $1.00 per 1M tokens per hour**. When a cache is used, `systemInstruction` and `tools` must be inside it, not in the request. Verified working on our key (4,882-token cache, all tokens reported cached).
- **Measured on our dev key**: implicit caching did **not** hit at 1.5k, 2.6k, 4.5k, 8k, 20k or 40k tokens, nor on the 2.5-flash control. That matches a free-tier key (free tier has no cached-input pricing). Whether the production key hits is unknown until the Worker's key is on a paid tier. Hence: design the request so it *can* hit, bill honestly if it does, and never depend on it.
- Why not explicit: a 4k-token prefix kept warm costs about $0.004 per hour (about ₹250 a month for one always-on cache) against savings of about ₹0.09 per call. Only worth it with many users. Revisit then.

## Design (how Claude Code does it, adapted)

Stable prefix, append-only tail, volatile data last.

1. **Request order**: `systemInstruction` (role, rules, loaded skills) then `tools` then `contents`: replayed history turns, then ONE new user message that carries the live shop data and her text. Nothing volatile before the last message.
2. **Real turns, not text**: every earlier exchange is replayed as user turn, model tool-call turn (with its raw parts and thought signatures), tool result turn, final answer. The model sees what it did and what it got back.
3. **Stored exactly, replayed identically**: tool results are truncated once, when stored (never re-truncated), so the bytes are the same every turn. The raw model parts are stored with the exchange so a restart still replays validly. Old chats without raw parts are replayed as a short text summary instead (never as unsigned tool calls).
4. **Sticky skills**: the set of loaded skills is kept for the whole chat and only grows, so the system prompt and tool list change at most a few times per chat, not per message.
5. **Compaction in batches**: when the replay would exceed a budget (about 7k tokens), the oldest exchanges are folded into one compact "earlier in this chat" message down to about 60% of the budget. The prefix changes once, then stays stable for many turns.
6. **Billing**: the Worker and the app read `cachedContentTokenCount` and charge those tokens at the cached rate.

## Visible steps (like Claude Code)

- The agent reports each step as it happens: running, then done or failed, with the tool name, the arguments it passed and a trimmed result.
- While she waits, the chat shows the steps live above the typing dots ("Looking up customer meena...", spinner, then a check).
- Under the final answer, a collapsed "Used 3 steps" row expands to the same list, each step expandable to the payload and the result.
- Steps are saved with the exchange and shown again when the chat is reopened, and they are the same records the history replay uses, so what she sees is what the model remembers.

## Test plan

- Replay builder: order, tool-turn grouping, legacy fallback, compaction batching and stability (the same history gives the same bytes twice; appending an exchange never changes earlier bytes).
- Serializer: raw parts registered on load; signatures present in the request.
- Agent: sends history as messages, no "Conversation so far" blob; skills sticky across turns; step events in order including failures.
- Worker: cached tokens priced at the cached rate; unit tests in `pricing.test.ts`.
- Live: second message of a chat reports `cachedContentTokenCount` > 0 when the key allows it (logged either way).

## Done (2026-11-04)

- `genie/history_replay.dart`: builds the replay (real turns, legacy fallback, batch folding by `foldStep`), `ToolCallRecord.turnParts` persists raw model parts, `GeminiRestSerializer.registerToolTurn` re-registers them on load.
- Agent: `priorMessages`, `carriedSkills` (sticky, only grows), `onStep` events; chat service keeps the skills and passes the replay. Tool results are cut once, when saved.
- Billing: `cachedContentTokenCount` parsed in the app (shown in the GENIE log line) and priced at 10% of the input rate in the Worker (`pricing.ts`, tested). **The Worker change is committed but not deployed yet.**
- Steps UI: live list while working, "Used N steps" row (payload and result per step) under each answer, saved with the chat.
- Tests: `test/genie/history_replay_test.dart`, `step_labels_test.dart`, Worker `pricing.test.ts`; live: `test/genie/live/genie_live_history_test.dart` (three-message chat, replay accepted by the real model).
- Not verified: an actual cache hit (the dev key is on a tier without caching; hits will show as `cached=N` in the log once the production key allows it).
