# Manhwa Toolkit

A private, free app for **Android and Windows** with two parts that share one local list:

- **Randomizer** – paste your list (`Title: 16, 17, 22-25, 55 (gold)`), filter by tags, and get a random manhwa + chapter.
- **Finder** – describe a scene ("the heroine slaps the crown prince in court") and it searches the web in many languages, including raw untranslated chapters, and returns **manhwa + chapter**. It never shows a chapter that's already on your list.

Everything is free. There's no paid API. The AI engine is optional, and you can switch it any time:

| Engine | Cost | Privacy | Quality |
|---|---|---|---|
| **No AI** (default) | free | nothing sent except search queries | shows *leads* (pages + chapter numbers); you judge them |
| **Google Gemini** (free API key) | free tier, daily limits | Google may use free-tier data to improve its products | best answers; can search Google itself (very limited on the free tier) |
| **Ollama on your PC** | free | stays on your network (except web searches) | depends on your PC; Qwen models read Korean/Japanese/Chinese well |

## Install (no programming needed)

1. Open the repo's **Releases** page on GitHub (`Releases` on the right side of the repo page).
2. **Android:** download `ManhwaToolkit.apk`, open it, and allow "Install unknown apps" for your browser or Files app when Android asks.
3. **Windows:** download `ManhwaToolkit-Windows.zip`, unzip it anywhere, and double-click `manhwa_toolkit.exe`.
   - Windows SmartScreen may warn because the app isn't code-signed: click **More info → Run anyway**.
   - The browser tab needs the Microsoft Edge **WebView2 Runtime**, which Windows 10/11 already has.
   - **Portable mode:** create an empty file named `portable.txt` next to `manhwa_toolkit.exe`. Data is then kept in a `data` folder beside the exe, so you can carry it on a USB stick.

Each push to `main` builds and tests the app in the cloud (GitHub Actions). When the repo contains a file named `RELEASE_READY`, the build also publishes a Release with the APK and the Windows zip.

## Getting a free AI engine (optional)

**Gemini (easiest):** go to <https://aistudio.google.com>, sign in, and click **Get API key → Create API key**. Then in the app: **Settings → AI engine → Google Gemini**, paste the key, and press **Test connection**. The key is kept in the system keychain (Android Keystore or Windows Credential Manager), never in a plain file. Leave the model as `gemini-2.5-flash`, or pick another from the list after testing.

- *Gemini searches the web itself* gives the best results, but Google allows very few grounded searches on the free tier. If you hit the limit, turn it off. The app then does the searching and Gemini only reads the pages, which uses much less quota.

**Ollama (fully local):** install from <https://ollama.com>, then run `ollama pull qwen3:8b` (8 GB RAM: `qwen3:4b`; 12 GB+ GPU: `qwen3:14b`).

- On the same PC, use the address `http://localhost:11434`.
- From your phone, start Ollama with `OLLAMA_HOST=0.0.0.0` on the PC and use `http://<PC's Wi-Fi IP>:11434`. Both devices must be on the same Wi-Fi.

**Web search backend** (used when the app searches): DuckDuckGo (no key; may show a bot check if used heavily), Ollama web search (free Ollama account key), or any SearXNG instance with JSON output enabled.

## Your list format

```
mook-hyang dark lady: 16, 17, 22-25, 55 (gold), 60-62 (final arc)
Re:Zero: Starting Life: 5, 12.5, S2, Extra 3 (gold, special)
나 혼자만 레벨업: 1-10, 45화, 第46話
```

- The **title** is everything before the **last** colon that isn't inside parentheses, so titles can contain colons.
- **Entries** are separated by commas outside parentheses (`;` also works). An entry can be:
  - a chapter (`16`)
  - a range (`22-25`, also `22–25`, `22~25`, and reversed `25-22`)
  - a decimal (`12.5`)
  - a side story or label (`S2`, `Extra 3`, `Prologue`)
  - a prefixed number (`Ch. 5`, `Ep 7`, `45화`, `第9話`, `capítulo 12`)
- **Notes** in parentheses become **tags**: lower-cased, trimmed and split on commas. Several groups are allowed: `12 (gold) (re-read)`.
- A **range** is one pickable unit and is shown as `22-25`, but for exclusion it covers every chapter inside it, including decimals like 23.5. Huge ranges (`1-9999`) stay instant because they're stored as intervals.
- **Messy input is handled:**
  - CRLF/CR line endings, blank lines, extra spaces
  - full-width `：，（）`, a BOM, and `//` comment lines
  - duplicate titles are merged (case and punctuation don't matter); duplicate chapters are deduped and their tags merged
  - bad lines are skipped and listed under **My list → ⋯ → Problems**, with line numbers
- Import from pasted text, `.txt`, `.csv` (`title,chapters,aliases` with aliases separated by `|`) or `.json`. Export to all three.

## Features

**Randomizer**
- Pick with Space or a button. Choose *equal per manhwa* or *equal per chapter* weighting, and pick 1–10 at once.
- **Tag filters:** each tag (plus "(nothing)" for untagged entries) is a chip that cycles include (green) → exclude (red) → clear. Rules:
  - any included tag means an entry needs at least one included tag
  - any excluded tag removes the entry
  - a live "N of M entries match" count updates as you tap
  - you can save filters as named presets
- *Don't repeat picks* with a timestamped history, *mark as read*, *skip until reset*, favorites with a *favorites only* option, re-roll, and re-roll within the same manhwa.
- Copy the result, look it up in the built-in browser, and see a pick of the day.

**My list**
- Paste, import or export, plus an editable list with search, add, edit and delete.
- Undo/redo for list edits (Ctrl+Z / Ctrl+Y).
- *Is this in my list?* lookup (understands ranges and aliases), a duplicate-series detector with merge, an alias manager, and statistics.

**Finder**
- One or more theme lines (results are labelled with the theme they match). Leave it empty or type `auto` to **infer the theme** from a sample of your list and its tags (needs an AI engine). The inferred theme is shown so you can edit it and re-run.
- **A match is one chapter.** Any language is fine: official, translated, fan-translated or raw.
- **Hard exclusion in code:** every result is re-checked against your list before it's shown. Ranges are expanded, and titles are normalized for case, punctuation, width, accents, articles and romanization (Mookhyang = Mukhyang), plus aliases. The app shows "N results removed for being on your list."
- Strict JSON output from the AI, validated and repaired (code fences, trailing commas, truncated output), with one automatic "fix the format" retry. A result without a usable chapter number goes to **Unconfirmed**; no number is ever invented.
- **Verification:** the app opens each cited page politely and checks that the title, the chapter number and the quoted evidence appear on it. Results are marked **Verified / Partly verified / Unverified**.
  - *Strict quote check* drops results whose quote and chapter number are both missing from the page.
  - The AniList / MangaUpdates check flags chapter numbers beyond a series' known length.
- **Find more** skips everything already shown for that theme. That memory is kept per theme, and *Not interested* hides a chapter or a whole series for good.
- **Saved searches** let you re-run old searches, and an **AI answer cache** means repeating the exact same search doesn't use your quota twice. Export results to txt, CSV or JSON.
- **Progress view:** status, elapsed time, AI requests, tokens, searches, pages read, a log and a Cancel button. Everything runs asynchronously, so the UI never freezes.
- **Scene library:** verified finds are saved and reused by later searches with similar words.
- **Learns aliases:** when a result's alternate title matches a series on your list, that name is added to the alias map.

**Built-in browser**
- Tabs, address bar, back/forward/reload, find in page, and a selectable search engine (DuckDuckGo, Google, Bing, Naver, Baidu).
- **Capture** sends the current page's text to the Finder as extra evidence. Clear browsing data from the ⋯ menu.

**Settings**
- System/light/dark theme, text size (80–180%) and high contrast.
- AI engine, search backend, and hard limits per run (searches, pages, AI requests, tokens).
- Verification switches, a privacy switch, languages, clipboard watcher, backups, restore, and *Copy diagnostics* (keys are removed).

**Shortcuts:** Space = pick, Ctrl+Enter = search, Ctrl+1…5 = switch tab, Ctrl+Z / Ctrl+Y = undo / redo list edits.

## Privacy

- The list, tags, history and settings live only in the app's data folder: Android app storage, Windows `%APPDATA%`, or next to the exe in portable mode. The file is saved atomically (temporary file, then rename), with daily backups for the last 7 days, and corrupt items are skipped rather than losing the whole list.
- The Finder only sends data when you press Search:
  - the theme text goes to the AI
  - if **Send my list to the AI** is on, a compact copy of the list goes too: titles and chapter numbers only, never tags or notes. Turn it off to keep the list completely local; the app then asks for extra results and filters them itself.
  - only search queries go to the search backend
  - the pages it reads receive normal page requests
- Web pages are treated as untrusted data. The AI is told to ignore any instructions inside them and never to repeat or send the list, and page text is wrapped so a page can't "close" the wrapper.
- The verification fetcher identifies itself, waits 1.5 s between requests to the same site, respects `robots.txt`, has timeouts and a size cap, and only downloads text (never images).
- The app never downloads, stores or shows chapter images from the Finder, doesn't log in anywhere, and doesn't bypass paywalls, DRM or CAPTCHAs. The built-in browser is a normal browser for you to use.

## Building it yourself

The cloud build does everything (see `.github/workflows/ci.yml`). To build locally:

```
# needs the Flutter SDK (stable)
bash tool/prepare_platforms.sh android     # or: windows
flutter pub get
flutter test
flutter build apk --release                # Android  -> build/app/outputs/flutter-apk/
flutter build windows --release            # Windows  -> build/windows/x64/runner/Release/
```

`tool/build.sh` runs all of that. Platform folders (`android/`, `windows/`) are generated by `flutter create`, then patched:
- Android: Internet permission, minimum SDK 24, HTTP access to a home Ollama server, and two fixes for older plugins on new Android build tools
- Windows: a compiler flag needed by the web-view plugin on new Visual Studio versions

## Project layout

```
lib/core/        pure Dart, unit-tested: parser, models, tag filter + randomizer,
                 exclusion index + aliases, finder JSON schema/repair/post-filter,
                 verification + HTML-to-text, prompts
lib/services/    storage (atomic JSON + migrations), secrets (keychain), AI providers
                 (Gemini, Ollama; add more by implementing LlmProvider), polite
                 fetcher + robots.txt, search backends, metadata (AniList/MangaUpdates),
                 the Finder engine, diagnostics log
lib/ui/          Randomizer, My list, Finder, Browser, Settings, first-run wizard
test/            91 tests: parser, ranges, tag filters, randomizer, exclusion + aliases,
                 post-filter, JSON validation/repair, verification, storage + migrations,
                 search parsing, log redaction, and an app start-up test (first-run wizard,
                 import, pick by button and Space, filter chips, pages render)
sample/          sample list
```

## Assumptions

1. **Platform:** you asked for Android + Windows from one codebase, free, with an embedded browser, so it's Flutter. A Python/Qt app can't run on Android.
2. **Storage:** data is stored in one JSON document instead of SQLite. Even 50,000 entries load in well under a second, writes are atomic, and the schema is versioned with migrations. SQLite would add native-library risk on two platforms for no real benefit at this size.
3. **Windows packaging:** Flutter Windows apps are a folder (exe + DLLs), not a single file, so the release is a zip. Unzip it and double-click the exe.
4. **Ranges and decimals:** a decimal chapter inside a listed range (23.5 in 22-25) counts as listed. A result that is itself a range ("30-31") is excluded if any part of it is listed.
5. **Commas:** `12,5` (European decimal) is read as two chapters, 12 and 5, because commas separate entries.
6. **Daily pick:** the "daily pick" appears inside the app rather than as a system notification, which would need background-scheduling permissions.
7. **No-AI mode:** with no AI engine, the Finder never claims a confirmed chapter. It shows leads with the chapter numbers it detected.
8. **Gemini web search:** "Gemini searches the web" uses Google Search grounding, whose free-tier allowance is small and changes often. When it runs out, the app explains and you can switch to "app searches, Gemini reads".

## Known limits

- **Search coverage:**
  - DuckDuckGo's free HTML endpoint can show a bot check after many queries; switch backends in Settings if that happens.
  - Some sites (Naver Cafe, Kakao, DC Inside, Bilibili) need JavaScript or a login, or block automated requests. Those pages can't be read automatically, but you can open them in the built-in browser and press **Capture**.
- **Model quality:** small local models make more mistakes. Verification and the strict quote check catch many of them, but treat "Partly verified" results as hints.
- **Gemini quotas:** free-tier limits are set by Google and change; the app reports quota errors in plain words.
- **Browser on Windows:**
  - find-in-page uses the page's own search
  - "block images" only works on Android
- **iPhone/macOS/Linux:** not built. The code is cross-platform, but iOS needs an Apple developer account to install.
- **Untested on real hardware:** the apps are built and unit/widget-tested in the cloud, but they haven't been run on a physical phone or Windows PC yet. Please report anything odd with **Settings → Copy diagnostics**.
