<!-- AI wallet billing -->
## AI wallet billing (₹50/month free, server-enforced)

In progress, phased. Plan: `WALLET_BILLING_IMPLEMENTATION_PLAN.md` (full design) and the active phased plan at `/Users/psarthak/.claude/plans/tingly-drifting-cocke.md`.

- **Backend**: `backend/wallet-worker/` — a free Cloudflare Worker (no card needed, unlike Firebase Cloud Functions which requires the paid Blaze plan). It holds the real Gemini/Sarvam API keys and is the *only* thing allowed to write wallet balances; the Flutter app can only read. See its `README.md` for setup/deploy.
- **Firestore**: `wallets/{uid}` + `wallets/{uid}/usage_ledger/**`, read-only for the owner (rules in `firestore.rules`), write-only via the Worker's service account (bypasses rules). Firestore itself stays on the free Spark plan.
- **Status as of 2026-09-30**: Phases 1-3 done. Worker deployed at `https://stitch-genie-wallet.sarthakpatel2002-61e.workers.dev` (redeploy: `cd backend/wallet-worker && npx wrangler deploy`). Every AI call goes through it: `/chat` (assistant chat, order creator agent, and all of `GeminiService`: transcription, formatting, structured extraction), `/stt-batch` (Sarvam batch), `/stt-stream` + `/tts-stream` (metered WebSocket relays to Sarvam). The app bundles no API keys; `.env`/`flutter_dotenv` are gone. Phase 4 (wallet UI) done: `WalletState` + `WalletGuard` + `WalletBalanceChip`.
- **Don't re-derive the "why not Cloud Functions / why Cloudflare" reasoning** — it's in the plan file already: Cloud Functions requires a card on file even to stay free; Cloudflare Workers doesn't.

<!-- Don't break existing functionality -->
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
