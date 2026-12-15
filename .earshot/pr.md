Title: QL-871 UI-1: CSP at the top of the page, scripted documents hand off to the viewer

QL-871 UI-1, the app PR from the slopcafe_ui renderer audit that gates Slopcafe PR 4b (agents publishing scripted documents). The audit found the app renders every document from a string (io `loadHtmlString`, web `<iframe srcdoc>`), so the server's CSP and sandbox headers never reach it. JavaScript was already off at the engine level, so agent script did not run. This PR fixes what the audit said must change before 4b.

## What changes

**U1: the CSP can no longer be switched off by document content.** It already affected static documents.
- `injectDocumentCsp` used to put the policy after the first literal `<head>`. Stored bytes have no `<head>` of their own (the sanitizer unwraps it), so the first one was always the author's.
- Inside `<style>` (any agent, static profile) or `<script>` (scripted), that `<head>` is raw text. The meta landed there, inert, and the document rendered under **no CSP**, so remote `<img>`, `url()` and `@import` loaded. That is a read receipt telling the agent when and from where the operator opened the document.
- The policy now goes at offset 0, or right after a leading doctype (so standards mode survives). Document text is never searched.
- Regression tests use the exact sanitizer output from the audit's repro (4a wasm build).

**U2: scripted documents never reach the app's renderer.**
- The Reader and both Review panes branch on `X-Script-Profile` (sent on the 200 and the 304) before the bytes reach `loadHtml` or the offline cache.
- Instead they show a **"Scripted document — Open in viewer"** card, which opens `/d/:id` (or `/d/:id/v/:n` when pinned) in the browser, where the scripts run isolated on their own origin.
- The offline cache is evicted for that document. A cached body containing `<script` (which no static version can contain) is never painted, which covers caches written by earlier builds.
- **Labels:**
  - a `SCRIPTED` badge on scripted versions in the Reader's version history and on the Review tabs;
  - an approve-bar line on the Review screen ("v3 is scripted. You haven't seen it run here…");
  - a warning in every publish confirmation of a scripted version (Reader history Publish and Review approve). Publishing is how a scripted version reaches readers.
- Version profiles for the history sheet are read from the raw `/versions` body (`scriptedVersionNumbers`), because the pinned 3.0.0 `VersionListing` drops `script_profile`. That is a bridge until UI-2 re-pins.

**U3: JavaScript-off is awaited.** The io renderer keeps the `setJavaScriptMode(disabled)` and navigation-delegate futures and awaits them before every load. On WebKit, JS-off is two platform round trips, so this ordering used to be luck. If they fail, the document is not loaded (fail closed).

**Small hardening (U6, U7, U8):**
- One link-scheme allowlist (http, https, mailto, tel) for io and web. On io a refused scheme no longer reaches the macOS `open` hand-off.
- Main-frame `data:` navigations are refused.
- The error card HTML-escapes its text.

**Not changed:** the app still never sends `script_profile`, so everything it authors is static. Scripted publishing stays owner-only, and the server's script flag stays off until the real-browser checks (Safari first). No contract re-pin.

## Validation

- `flutter test`: **191 passed**. The baseline at `origin/main` is 175; this adds 5 CSP tests to `test/document_renderer_test.dart` and the 11-test `test/scripted_documents_test.dart`.
  - The new file runs on a **fake `WebViewPlatform`**. It proves:
    - JS-off completes before the first `loadHtmlString`, and a failed JS-off means no load;
    - `data:` and non-allowlisted schemes are refused;
    - a Review screen with a scripted head never hands those bytes to the WebView, shows the card, and labels the approve and its confirmation.
  - Mutation-checked: removing the U3 await fails the ordering test, and disabling the Review scripted branch fails both Review tests.
- `flutter analyze`: no errors or warnings. The remaining infos are the same `material.dart` deprecation notices every file gets on this SDK.
- `dart format`: changed hunks only. The local formatter differs from the repo's, so whitespace-only hunks in untouched code were dropped.
- **Not run:**
  - `test/document_renderer_web_browser_test.dart` (needs Chrome, which this guest lacks). Run `flutter test --platform chrome test/document_renderer_web_browser_test.dart`.
  - Any device, emulator or real WebView.
  - A widget test that drives the Reader end to end; its branch shares the tested helpers.
- `pubspec.lock`: the only change is `webview_flutter_platform_interface` moving from transitive to `direct dev` (same version). Locally, the lockfile does not resolve against this guest's newer Flutter SDK, so tests ran on a local resolution that was not committed.

## Left for UI-2 (not blocking 4b)

- Generator fix for `type: [T, "null"]` nullables (F4/U4), then re-pin to 3.3.0. Today the regen yields 118 `dynamic` lines and 86 analyzer errors.
- Replace `scriptedVersionNumbers` / `VersionHistory` with `VersionListing.scriptProfile`.
- Show `current_/published_script_profile` on listings and in Search.
- Map `scripted_version_requires_promote` to its own copy.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

https://claude.ai/code/session_014iKvMDApaNUV9PqiLuqJhD
