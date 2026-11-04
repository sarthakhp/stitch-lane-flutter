<!-- AI wallet billing -->
## AI wallet billing (₹50/month free, server-enforced)

In progress, phased. Plan: `WALLET_BILLING_IMPLEMENTATION_PLAN.md` (full design) and the active phased plan at `/Users/psarthak/.claude/plans/tingly-drifting-cocke.md`.

- **Backend**: `backend/wallet-worker/` — a free Cloudflare Worker (no card needed, unlike Firebase Cloud Functions which requires the paid Blaze plan). It holds the real Gemini/Sarvam API keys and is the *only* thing allowed to write wallet balances; the Flutter app can only read. See its `README.md` for setup/deploy.
- **Firestore**: `wallets/{uid}` + `wallets/{uid}/usage_ledger/**`, read-only for the owner (rules in `firestore.rules`), write-only via the Worker's service account (bypasses rules). Firestore itself stays on the free Spark plan.
- **Status as of 2026-09-30**: Phases 1-3 done. Worker deployed at `https://stitch-genie-wallet.sarthakpatel2002-61e.workers.dev` (redeploy: `cd backend/wallet-worker && npx wrangler deploy`). Every AI call goes through it: `/chat` (assistant chat, order creator agent, and all of `GeminiService`: transcription, formatting, structured extraction), `/stt-batch` (Sarvam batch), `/stt-stream` + `/tts-stream` (metered WebSocket relays to Sarvam). The app bundles no API keys; `.env`/`flutter_dotenv` are gone. Phase 4 (wallet UI) done: `WalletState` + `WalletGuard` + `WalletBalanceChip`.
- **Don't re-derive the "why not Cloud Functions / why Cloudflare" reasoning** — it's in the plan file already: Cloud Functions requires a card on file even to stay free; Cloudflare Workers doesn't.

<!-- Don't break existing functionality -->
## AI assistant ("Genie") — how it works and how to test it

The chat assistant is one agent in `app/lib/domain/services/genie/`: `GenieAgent` (the loop), `GenieSkills` (instructions + tools loaded only when the request needs them, by keyword or by the model calling `load_skill`), `GenieToolRegistry` (read tools and *staging* tools; nothing writes until the user taps Confirm), `GenieData` (SQLite reads, incl. fuzzy customer matching in `name_matcher.dart`), `GeniePrompt` (stable system prompt + live shop data placed in the user's message). Staged changes become `ProposedAction`s; order-less kinds (create orders, add measurement, add customer, WhatsApp draft) are "standalone" and run through `StandaloneActionRunner`. Order Creator screen is unchanged and separate.

- **Everything environmental is injected** (model, database, clock), so tests run the real agent with a scripted model on a real ffi SQLite: `flutter test test/genie` (no network, seconds).
- **Live evals against the real model** (code-graded tool calls and staged actions, single messages and multi-message conversations): `cd app && set -a && . ./.env && set +a && EVAL_RUNS=2 flutter test test/genie/live/genie_live_eval_test.dart --tags live`. Every run ends with what it **cost** (₹ and $, priced exactly like the Worker bills), latency, tokens, the cases below 100%, and a comparison with the committed `test/genie/live/baseline.json` (cases that got worse are listed). A full run is roughly ₹10 to ₹18, so while iterating use `EVAL_ONLY=name,part`. Options: `EVAL_MODEL`, `EVAL_THINKING`, `EVAL_RUNS`, `EVAL_MAX_INR` (stops starting runs past this budget, default 20), `EVAL_MIN_PASS` (fails below this rate, default 0.85), `EVAL_SAVE_BASELINE=1`, `EVAL_TRACE=1`. Each run is saved in `test/genie/live/results/` (git-ignored). The framework itself (`test/genie/eval/`: cost, report, runner) has unit tests that run in CI with no key. Add a case to `test/genie/live/genie_eval_cases.dart` whenever the agent misbehaves in real use; give it `setup:` messages if it only happens mid-conversation. A prompt wording change can swing a case from 100% to 0%: always re-run the evals after touching the system prompt or a tool description.
- **Switch model / thinking without a release**: Firestore `app_config/ai_config { chatModel, thinkingLevel }` (`AiRuntimeConfig`). The Worker must have a price for the model (`CHAT_RATES` in `backend/wallet-worker/src/pricing.ts`, mirrored in `ai_gateway/pricing.dart`); 3.6/3.8 Flash prices double on 2027-01-01.
- **Raise one user's AI limit**: `node backend/wallet-worker/scripts/wallet-admin.mjs set-allowance <email> 100 --now` (default is ₹50/month).
- **History and caching**: earlier turns are replayed as real messages (`HistoryReplay`: tool calls with their raw parts and thought signatures, results cut once at save time), skills stay loaded for the whole chat, volatile live data is only in the newest message. Design and the Gemini caching facts are in `AGENT_HISTORY_PLAN.md`. Steps the agent takes are shown live and under each answer (`GenieStep`, `AiLiveSteps`, `AiStepsSummary`). Keep it append-only: never re-truncate or reorder saved turns.
- **Voice**: `AudioFrontEnd` (high-pass, near-talker gate, gentle gain) cleans audio sent to speech recognition; the local backup stays raw. Press-and-hold the mic to talk, release to send. Entry points: widget, launcher long-press shortcuts, Quick Settings tile (all open `stitchgenie://chat`).

## Checks that run on every change

- **`scripts/check.sh`** (about a minute, no network or keys): `flutter analyze --no-fatal-infos`, the whole `flutter test` suite, and the Worker's type check + tests. Use **`flutter analyze`, not `dart analyze`**: the Homebrew `dart` is an older SDK and reports false errors in `flutter_quill`.
- **Before a Claude session commits**, `.claude/settings.json` runs `scripts/claude-commit-check.sh` (`check.sh --changed`) and blocks `git commit` if it fails. A plain `.git/hooks` file would not run here (git uses a company-managed global hooks directory; don't override `core.hooksPath`, it runs the secret scan).
- **CI** (`.github/workflows/ci.yml`) runs the same checks on every push and pull request; the release workflow re-runs analyze and tests before building.
- **What the tests cover**: `test/integration/` runs on a real SQLite database: the v13 -> current upgrade through the app's real migration (`db_upgrade_test.dart`, schema fixture in `test/fixtures/`), restore and zip import including every failure mode, and the everyday shop flows (customer, order, payments, status, delete). `test/genie/` covers the AI agent with a scripted model. `test/backup_safety/` covers backup status, alerts, sign-out guard, restore drill and retention. When you change the database, bump `_dbVersion`, add the migration, and the shape test in `db_upgrade_test.dart` will fail until a fresh install and an upgrade produce the same tables.
- `test/backup_zip/` + `test/integration/zip_export_import_test.dart` cover the zip export/import (design and invariants in `BACKUP_ZIP_DESIGN.md`: never load a whole zip in memory, never write to a name taken from the zip, verify before changing anything). `flutter test --tags heavy` runs the 300 MB memory test (CI only; excluded from `check.sh`).
- Real-model evals (`test/genie/live`) are separate: they cost money and need a key.

## Rule #1: never break existing functionality

Before touching any shared file (model, service, widget, route used in more than one place), stop and spend real time confirming the change is safe. This matters more than speed.

- **Find every caller first.** Grep/graph-search for every usage of the thing you're about to change before editing it. If you can't enumerate the callers, you can't know the blast radius.
- **Prefer additive over rewriting.** New optional field, new `if` branch, new wrapped condition — not a rewrite of shared logic. Existing call sites should keep working unchanged unless the user explicitly asked for a behavior change there.
- **New/risky features must be isolated**, not woven into existing flows. Self-contained service, fails closed/safe, can't take down unrelated business logic if it errors. See `AiKillSwitch` / `DevAccessService` as the reference pattern: one small service, one Firestore doc, try/catch around every remote read, safe default on error.
- **Verify after every change**, not just at the end: `flutter analyze` on changed files at minimum; for UI changes, actually run and check the screen. Don't claim something works without checking.
- **When in doubt about impact, say so** rather than guessing — flag it to the user instead of assuming a change is safe.

<!-- Code quality -->
## Code quality

- **Modular, never spaghetti.** One responsibility per file/class/widget. If a file is doing more than one job, split it. Follow the existing pattern in this repo: e.g. `developer_screen.dart` is a thin composition shell — each tool is its own card widget under `widgets/developer/`. Do the same for new screens/features.
- **No premature abstraction, but no copy-paste sprawl either.** Three near-identical blocks → extract. One-off logic → keep it inline, don't build a framework for it.
- **Comments explain "why", not "what."** Only write one when something non-obvious needs a reason (a workaround, a fail-safe default, a gotcha). Skip comments that just restate the code.

<!-- Play Store publishing -->
## Play Store publishing

Publishing this app (Stitch Genie, package `com.stitchlane.app`) to the Play Store started 2026-09. Full plans, read the relevant one for detail rather than re-deriving:

- [PLAY_STORE_FAST_LAUNCH_PLAN.md](PLAY_STORE_FAST_LAUNCH_PLAN.md) — minimum to publish now; what's deferred to later updates.
- [PLAY_STORE_LAUNCH_PLAN.md](PLAY_STORE_LAUNCH_PLAN.md) — the full multi-track plan (accounts, security, legal, quality, listing, support) this app eventually needs.
- [WALLET_BILLING_IMPLEMENTATION_PLAN.md](WALLET_BILLING_IMPLEMENTATION_PLAN.md) — prepaid AI-usage wallet design (no markup yet, no subscriptions), including the streaming STT/TTS proxy design.

Current status: published to the **internal testing** track only, not yet in closed testing or production.

Gotchas already hit once — don't rediscover these:

- **CI (`.github/workflows/build-release-apk.yml`) builds APKs + the `.aab`** on every push to main (Play only accepts the `.aab`). versionCode is set by CI as `run_number + 100`; don't hand-bump the `+N` in pubspec for Play uploads. CI's Flutter version is pinned and must match local `flutter --version`.
- **Force update**: set `app_config/min_version { minBuild: <versionCode>, message? }` in Firestore; builds below it show a blocking "Update required" screen (`MinVersionService`, fails open).
- **Tester debug button**: add a device's ID (long-press "Stitch Genie" at the bottom of Settings) to `app_config/dev_devices.allowedDeviceIds`.
- **Play App Signing re-signs the app with its own certificate**, distinct from the upload keystore CI signs with. Any Gemini API key restriction by Android app (package + SHA-1) needs **both** SHA-1 fingerprints added — the upload key's (Cloud Console → get it via `keytool` against the CI keystore) and the Play App Signing key's (Play Console → Protected with Play → Play Store protection → Manage Play app signing). Missing the second one breaks the app for anyone who installed through Play, while local/CI-signed builds still work — a confusing partial failure if you don't know to check both.
- **Firebase Crashlytics Gradle plugin 3.x requires `google-services` plugin ≥4.4.1** — bumping `firebase_crashlytics` without checking `android/settings.gradle`'s pinned `com.google.gms.google-services` version breaks the AAB/APK build with an opaque R8/task-graph error.

<!-- code-review-graph MCP tools -->
## MCP Tools: code-review-graph

**IMPORTANT: This project has a knowledge graph. ALWAYS use the
code-review-graph MCP tools BEFORE using Grep/Glob/Read to explore
the codebase.** The graph is faster, cheaper (fewer tokens), and gives
you structural context (callers, dependents, test coverage) that file
scanning cannot.

### When to use graph tools FIRST

- **Exploring code**: `semantic_search_nodes_tool` or `query_graph_tool` instead of Grep
- **Understanding impact**: `get_impact_radius_tool` instead of manually tracing imports
- **Code review**: `detect_changes_tool` + `get_review_context_tool` instead of reading entire files
- **Finding relationships**: `query_graph_tool` with callers_of/callees_of/imports_of/tests_for
- **Architecture questions**: `get_architecture_overview_tool` + `list_communities_tool`

Fall back to Grep/Glob/Read **only** when the graph doesn't cover what you need.

### Key Tools

| Tool | Use when |
| ------ | ---------- |
| `detect_changes_tool` | Reviewing code changes — gives risk-scored analysis |
| `get_review_context_tool` | Need source snippets for review — token-efficient |
| `get_impact_radius_tool` | Understanding blast radius of a change |
| `get_affected_flows_tool` | Finding which execution paths are impacted |
| `query_graph_tool` | Tracing callers, callees, imports, tests, dependencies |
| `semantic_search_nodes_tool` | Finding functions/classes by name or keyword |
| `get_architecture_overview_tool` | Understanding high-level codebase structure |
| `refactor_tool` | Planning renames, finding dead code |

### Workflow

1. The graph auto-updates on file changes (via hooks).
2. Use `detect_changes_tool` for code review.
3. Use `get_affected_flows_tool` to understand impact.
4. Use `query_graph_tool` pattern="tests_for" to check coverage.
