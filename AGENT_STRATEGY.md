# Stitch Genie agent: strategy and plan

Goal: the agent should save Mummy time in the shop, not add work. One tap (or zero) to start, works with people talking around her, does the whole task in one go, and stays inside the ₹20/month wallet.

## 1. Where we are today

| Area | Today | Why it feels like overhead |
|---|---|---|
| Two agents | AI Assistant (`ai_executor.dart`, 7 query tools + 4 "propose" tools) and Order Creator (`order_creator_agent.dart`, 6 tools) | She has to pick the right screen first. The assistant can't create an order; the order creator can't answer "how much does Sharma ji owe". |
| Write power | Assistant can only propose status, payment, price, due date | Anything else means leaving the chat and tapping through forms. |
| Model | `gemini-3.1-flash-lite` for chat, minimal thinking, max 6 tool steps (12 in order creator) | Fine for one lookup, weak on "make an order for Priya, 2 blouses, same measurements as last time, ₹800, due Friday". |
| Voice | Record → transcribe (one LLM call) → chat (more LLM calls) | Two or more network hops before anything happens. ~3s just to open the live mic. |
| Replies | Whole reply arrives at the end | Nothing on screen for 3-4s, feels stuck. |
| Context | Agent starts blank each turn and has to search | Doesn't know which customer screen she is on, who she talked about a minute ago, or what's due today. |
| Entry | Home widget has "chat" and "order" buttons (`widget_action.dart`) | Still a tap to open, a tap to pick, a tap for the mic. |

## 2. Strategies

These are not exclusive. Section 3 is the order I'd do them in.

### Strategy A: One agent that can do everything ("Genie")

Merge both agents into one tool-using agent. Keep the Order Creator screen as a focused view of the same agent (same brain, different starting prompt), so nothing she knows disappears.

Tool set, grouped:

- **Find**: fuzzy customer search (Hindi/English spelling, phone digits, "the lady from Sector 5"), customer profile with last measurements and open orders, orders by status/date, money owed, earnings, today's/this week's due list, search notes and transcripts.
- **Do**: create customer, create order (multiple garments), copy last measurements, add/update measurement, record payment, set status/price/due date, add note, mark delivered, cancel.
- **Talk to customers**: prepare a WhatsApp message (ready / reminder / payment due) and open WhatsApp with it filled in. She presses send, so nothing goes out on its own.
- **App**: open a screen ("show Priya's orders"), show a result card, undo the last action.

Safety model, so more power doesn't mean more risk:
- Reads run immediately.
- Writes are collected into **one confirmation card per turn** ("Create order for Priya: 2 blouses, ₹800, due Fri 31 Oct. [Do it] [Change]"), big text, one tap. Not one card per field.
- Every write gets an **Undo** for 10 seconds and is logged with the transcript that caused it.
- A "trust" setting later: skip confirmation for low-risk writes (mark ready, add note).

"Skills": short instruction packs the agent loads only when needed (order intake, measurement dictation, payment, daily summary, WhatsApp wording). Keeps the base prompt small and cheap, and lets us tune one task without breaking others. Same idea as Claude skills, done in our own prompt builder.

### Strategy B: Smart model routing (cheap by default, strong when needed)

| Tier | When | Candidate (verify prices before switching) |
|---|---|---|
| 0. No LLM | Exact commands: "Priya ka order ready", "aaj kya due hai" | Local intent matcher + fuzzy name lookup. Instant and free. |
| 1. Fast | Single lookup or single action | Gemini 3.1 / 3.5 Flash-Lite, minimal thinking |
| 2. Strong | Multi-step tasks, ambiguous names, several garments, the fast model failed or asked twice | Gemini 3.x Flash with low thinking |
| 3. Fallback | Gemini down or rate limited | An OpenAI-compatible cheap model (Qwen Flash / DeepSeek Flash / GPT Luna class) behind the same Worker `/chat` |

How it decides: a cheap router step (or rules: number of entities, words like "and", "also", "sab") picks the tier. If tier 1 returns a bad tool call or loops, retry once on tier 2.

Worker change: add a provider adapter so `/chat` can call a non-Gemini model, with its own rate table in `pricing.ts`. The app keeps speaking one format. Model allowlist and billing stay server-side, as today.

Cost check at Flash-Lite prices: a 4k-token prompt plus a short reply is roughly ₹0.08 to ₹0.15 per step. ₹20 gives about 150 to 250 agent steps a month. Tier 0 and prompt caching stretch that further. If she uses it a lot, the wallet number is the real limit, not the model.

### Strategy C: Speed

Target: first words on screen in under 1.5s, simple tasks done in under 3s.

1. **Skip the transcription hop.** Send audio straight to the agent model (Gemini accepts audio input) instead of transcribe first, then chat. Saves one full round trip. Show the transcript the model returns so she can see what it heard.
2. **Stream replies** from the Worker (Gemini `streamGenerateContent` → SSE). Text and the confirmation card appear as they are produced.
3. **Pre-loaded context.** Put a compact snapshot in every request: today's date, the screen she is on, the customer in view, today's due orders, last 3 customers she touched. Many questions then need zero tool calls.
4. **Prompt caching.** Keep the system prompt and tool list fixed at the top so Gemini's implicit caching makes repeat turns cheaper and faster.
5. **Parallel tool calls.** Let the model ask for several lookups in one step and run them together.
6. **Warm connections.** Open the Sarvam/Worker socket while she is still pressing the mic (balance check in parallel, not before). Fixes most of the 3s mic delay.
7. **Local fast path** (Strategy B tier 0) for the commands she repeats every day.

### Strategy D: Voice that works in a noisy shop

The core problem: the mic hears the customer, the TV, the street. Options, cheapest first:

1. **Hold-to-talk as the default** (press and hold, release to send). Removes most stray speech, because nothing outside the press is heard. Keep tap-to-talk as an option.
2. **Android voice audio source + noise suppressor.** Record with `VOICE_COMMUNICATION` source and enable `NoiseSuppressor` / `AutomaticGainControl` where the phone supports it. Free and on-device.
3. **Tell the model about the noise.** The system prompt says: speech from other people may be present; follow the closest, clearest speaker; if the request is unclear, ask one short question instead of guessing.
4. **Show what was heard before acting.** The confirmation card already does this for writes. For reads, show the heard text at the top so she can tap to fix it.
5. **Customer dictation mode.** Sometimes the customer *is* the one giving measurements. A mode where the phone listens to the room and only extracts measurements and order details, then shows them for her to confirm.
6. **Wired or Bluetooth earphone mic** as an option. Big improvement in a loud shop, and the earbud button can start the mic.
7. **Later: Gemini Live (native audio, two-way).** Most natural, can be interrupted, but costs more per minute and is the most sensitive to background talk. Try only after 1-4 are in.

### Strategy E: Fewer taps to reach the agent

Ranked by effort versus taps saved:

1. **Home widget mic goes straight to listening.** One tap from the home screen and it is already recording. Uses the existing `home_widget` setup.
2. **Floating mic on every screen** that knows where she is. On a customer page, "naya order, 2 suit" means for this customer.
3. **App shortcuts** (long-press the app icon): "Talk to Genie", "New order", "Today's due list".
4. **Quick Settings tile**: one swipe down, one tap.
5. **Set Stitch Genie as the phone's default assistant** (Android lets any app register). Long-press power or the gesture starts Genie directly, even from another app. Biggest win, more native work.
6. **Lock screen / notification action**: a persistent "Speak to Genie" action in a quiet notification during shop hours.
7. **Proactive cards**: on opening the app in the morning, "4 orders due today, 2 unpaid. Send reminders?" One tap does the whole job.

### Strategy F: Measure it, so we know it's better

- Build an eval set of 50-100 real requests (from her logs, with names changed) covering Hindi, English and mixed speech, noisy clips, and multi-step tasks. Run it against each model and prompt change before shipping.
- Track per task: time from mic tap to done, number of taps, number of corrections, cost. The real target is "faster than doing it by hand".
- Sit with her for one shop session and note every time she gives up on the agent. That list is the backlog.

## 3. Recommended order

| Phase | What | Why first |
|---|---|---|
| 1. Quick wins (2-3 days) | Hold-to-talk + noise suppressor, home widget straight to listening, parallel mic warm-up, streaming replies, context snapshot in prompt | Biggest change in how it *feels*, little risk. |
| 2. Unified agent (1 week) | Merge tools into one registry, add the missing write tools, one confirmation card + undo, Order Creator becomes a view of the same agent | Removes "which screen do I use", lets it finish real tasks. |
| 3. One-hop voice + routing (3-4 days) | Audio straight to the agent, tier 0 local commands, Flash-Lite → Flash escalation | Cuts latency and handles harder requests without raising average cost. |
| 4. Reach (1 week) | Floating context-aware mic, app shortcuts, Quick Settings tile, default-assistant registration, morning summary card | Gets her to zero or one tap. |
| 5. Experiments | Non-Gemini fallback provider in the Worker, Gemini Live, customer dictation mode, WhatsApp drafts | Worth trying once the base is solid and measured. |

Eval set (Strategy F) starts in phase 1 and grows with each phase.

## 4. Open points to check before building

- Current prices for Gemini 3.x Flash / Flash-Lite and any non-Gemini candidates, from the official pricing pages. Third-party comparisons from Oct 2026 disagree with each other.
- Whether her phone supports `NoiseSuppressor` (quick device test).
- Which Indian-language speech mix she actually uses, so we tune the STT language and prompt.
- How much ₹20/month covers once she uses it daily. May need a higher allowance for her account.


## 5. What was built (2026-10-28)

| Area | Status |
|---|---|
| Wallet ₹50/month, per-user override, admin script | Done, deployed |
| Unified agent (skills, tools, live context, entity pre-resolution, fast finish) | Done, in the chat |
| New actions: create orders (+customer, +measurements), add measurement, add customer, add note, WhatsApp draft | Done, confirm cards |
| Model choice | One model: `gemini-3.1-flash-lite`, minimal thinking; switchable remotely |
| Tests | Scripted-model integration tests on real SQLite + live code-graded evals |
| Voice cleanup | High-pass + near-talker gate + gain in the live mic; platform noise suppression and echo cancel on |
| Hold-to-talk | Hold the mic, release to send |
| Fewer taps | Widget, launcher shortcuts, Quick Settings tile |
| Not done | Streaming replies; floating mic on every screen; Order Creator using the new read tools; Gemini Live; audio straight to the agent |

Measured: with the first version of the agent, 29/40 eval cases passed at ~9.6 s median and 6.4 model calls each; after pre-loading likely customers and orders, moving live data into the user message, writing the confirm line locally and blocking repeated calls: 57/60 at ~1.9 s and 2.2 calls, with about a third of the tokens.

Voice cleanup, measured on speech from two macOS voices (owner close, chatter quieter) transcribed by Gemini: owner words recovered 7.9/9 raw vs 8.2/9 cleaned; chatter words leaking into the transcript 15.6 raw vs 10.3 cleaned on average, and roughly halved when the chatter was 20 dB or more below the owner. It does not help when the other voice is within ~14 dB, and cannot separate voices that overlap the owner's own words.
