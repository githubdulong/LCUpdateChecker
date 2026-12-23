<div align="center">
  <img width="240" height="240" src="./assets/icon.png" alt="LCUpdateChecker">
</div>

<div align="center">
  <h1><b>LCUpdateChecker</b></h1>
  <p><i>Update checker for apps installed in LiveContainer · In-app downloading · Desktop pet reminder · SideStore+LiveContainer Backup · Chinese / English UI</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/githubdulong/LCUpdateChecker?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/githubdulong/LCUpdateChecker/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/githubdulong/LCUpdateChecker?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><a href="./README.md">简体中文</a> · <b>English</b></p>

## Introduction

LCUpdateChecker is an update-checking tweak (unsigned `dylib`) that runs inside **LiveContainer**. It reads the apps installed in LiveContainer and compares their versions against AltSources, GitHub Releases, or local IPA / local source JSON files. When updates are available, it shows icon badges, system notifications, and a desktop pet, and can download an IPA inside the tweak and hand it to LiveContainer for installation. It also includes SideStore+LiveContainer backup (disabled by default). The full UI supports both Chinese and English — switch instantly with the 中 / EN capsule at the top-right of Settings.

The tweak also checks its own updates: it looks at the latest GitHub Release of `githubdulong/LCUpdateChecker` and flashes the desktop pet in red when a new version is available; in Settings, use “Check Tweak Update” → “Download & Auto-Replace”, then sign and restart LiveContainer to finish upgrading.

## Features

### Update Detection

- Detects updates for apps installed inside LiveContainer.
- **Three detection sources**:
  - **Installed source URLs**: reads the AltSource JSON files added in LiveContainer and matches versions by exact `bundleId`;
  - **Global GitHub**: searches GitHub Releases by app name and filters candidates strictly before matching repositories;
  - **Local IPA and local source JSON**: compares versions using local IPA files or local source JSON files.
- **Card-style Settings UI**: light gray background with white rounded group cards; each section title and short description sit above its card. Settings are grouped into Quick, Updates, Detection, GitHub, Desktop Pet, Notifications, and Diagnostics & About, with related items together; switches are right-aligned and detection scope / badge style use segmented controls.
- **Enhanced detection**:
  - **Exact bundleId reverse lookup on GitHub**: searches repository descriptions with the real `bundleId` first, then falls back to progressively broader name queries, so apps with Chinese names can also be matched;
  - **Repository extraction from bundle metadata**: extracts `owner/repo` from link fields in `Info.plist` / `LCAppInfo.plist`; a clear in-bundle link is bound automatically as a high-confidence match;
  - **Five built-in source aggregation**: adds SideStore Community, AltGallery, CyPwn, Quantum Source++, and WuXu by default; can be disabled in Settings;
  - **Confidence tiers**: a top candidate scoring ≥100 and leading the runner-up by ≥25 is auto-bound and checked in the same run; the rest stay pending confirmation to prevent same-name mismatches.
- **Strict GitHub candidate filtering**: a candidate must match the app name, show iOS signals, and provide an installable asset (IPA / TIPA, etc.) in its Release, reducing false matches from apps with the same name.
- **Candidate binding management**: confirm candidates one by one, bind the best candidate for all pending apps, bind manually with `owner/repo` or a repository URL, unbind a single app, or clear all bindings and re-match. The binding page has GitHub matched, Other apps, To decide, and Ignored sections: source-matched apps or apps explicitly set to Auto go to Other apps with source-match status shown; only the untouched default state with no source match stays in To decide.
- **Optional GitHub Token**: you can supply your own token, stored in the local Keychain, with token validation and remaining-quota lookup. Anonymous quota is used when no token is set.
- **Automatic checks**: intervals of 1 / 3 / 6 / 12 / 24 hours or manual only; checks run on launch, when returning to the foreground, and on scheduled wakeups, plus a best-effort lightweight background check (below) that iOS may delay.
- **Progress and result summary**: an immediate check shows live progress, then summarizes updatable apps, pending candidates, elapsed time, and errors.
- **Result cache and invalidation**: detection results and candidates are cached locally; after overwriting an app with a newer version, the tweak validates the installed version, immediately clears stale update prompts and badges, and shows the live version in details.

### Stale Prompts Clear Automatically

- After installing a new version over an old one, launch, list refresh, and badge redraw validate the installed version; when the local version is ≥ the cached `latestVersion`, the update entry and red dot / badge are removed immediately.
- Update details and the badge menu read the live local version instead of a stale cached version.
- Fixed the new-version pill rendering `vv1.3.4` when `latestVersion` already includes a `v` prefix.
- If a brief stale item remains after overwriting an app, restart LiveContainer or tap “Check Now” once to refresh.

### Badges and Update Actions

- Shows an **iOS-style red-dot badge** on the top-right corner of LiveContainer app icons, or switch to a **new-version pill**.
- Tapping the badge opens a menu: **Update** / **Update Details** / **Ignore This Version**.
- **In-tweak download and install**: tapping Update downloads the IPA inside the tweak and then hands it to LiveContainer, which shows the “Install New / Overwrite” prompt. No browser redirect.
- **Embedded release notes**: update details show the Release notes or the update description provided by the source.
- **Ignore list**: the single summary of all ignores — apps ignored from Binding, long-press ignores, and ignored versions, labelled app vs version; un-ignore individually or restore all.

### Triggers and Desktop Pet

- **Desktop pet by default**: the desktop pet is the default trigger; tap the pet to open Settings. Drag it to the middle of the screen and it stays there; near a side edge it docks after the configured delay, peeks out at the configured interval, and a tap or drag restores it.
- **Pet follows the current page**: the pet appears in whichever app you open and disappears from the previous page immediately — always exactly one; it returns on the LiveContainer home screen.
- **Pet appearance**: the default is a program-drawn animated Doraemon; you can also use a custom image or download animated pets. See [Desktop Pet Parameters](#8-desktop-pet-parameters).
- **Five download sources**: “Download Themes” offers Codex Pets, Whale-chan, Hash Sage, Clawd Official, and Muse. Each source lists everything; download only the one you pick — tap the Download badge to download directly, or tap the card to preview first. Downloaded pets play as native animation, with no cache limit.
- **Downloaded library**: downloaded pets appear on the Pet Appearance page grouped by Codex Pets / Whale-chan / Hash Sage / Clawd Themes / Muse Animations / Custom in expandable cards; tap to enable, swipe left or long-press to delete, and “Clear Downloaded” asks for confirmation before removing everything.
- **State flashes**: app updates make the pet flash yellow; local IPA / local source updates or self-updates make it flash red.
- **Other triggers**: multi-finger tap (2 / 3 / 4 / 5 fingers), multi-finger long press, or shake, selectable under “Open Method” in Settings; Settings only shows options relevant to the selected trigger.

### Notifications and Maintenance

- System update notifications and a test notification (notifications are delivered under LiveContainer).
- **Chinese / English**: use the small 中文 / English switch under the checkmark at the top-right of Settings; the whole UI switches instantly, and appearance follows the system.
- Automatic check interval, detection scope, and local detection switch.
- Zero background startup: when a Shortcut/AppIntent launches LiveContainer in the background or LiveProcess refreshes SideStore certificates, the plugin installs no pet, starts no timers, scans no UI, replaces no notification delegate, and runs no file migration. It initializes only after the host truly becomes active in the foreground, so it does not consume the background execution budget needed for certificate refresh.
- Lightweight background checks (best effort): certificate refresh always wins — no check runs while a refresh is in progress, and a running background check aborts immediately when refresh progress arrives. After a refresh finishes, if a check is due, a lightweight check runs on the remaining background time; a system background task also checks opportunistically. Only sources and bound GitHub repositories are checked (per the detection scope); no global search, local IPA parsing, or self-update check. Incomplete or failed rounds are discarded whole and never touch existing badges. Scheduled checks are timed from the latest completed check (manual, automatic, or background). iOS does not guarantee timely background execution, and after force-quitting LiveContainer the system usually will not relaunch it in the background.
- Source management: add extra sources, disable / enable sources.
- Diagnostics page: logs every check step, candidate filtering result, error, and rate-limit reason.
- **Self-update**: checks the latest GitHub Release of this repository against the current version; flashes red when an update is available, and the “Check Tweak Update” row in Settings shows release notes and auto-replaces the new `dylib`.

### SideStore+LiveContainer Backup (disabled by default)

- **Full backup / restore / verify**: back up all LiveContainer and SideStore data — installed apps and their data, tweaks, settings, caches, keychain items, and the SideStore account — into a single ZIP archive. Restore streams straight from the archive; verify reads the archive directory and checksums without extracting. Data can be restored even after deleting and reinstalling LiveContainer.
- **Choose the backup location**: save to Files, iCloud, or external storage. If a backup already exists you can overwrite it, keep both, or cancel — same as the iOS Files app. Verification always targets only the newest backup archive in the chosen location.
- **Exclusions**: the cache, tmp, and SideStore-app switches are on by default (not a full backup), and specific apps can also be excluded. Only the SideStore app bundle is excluded to avoid a stale signature; its account and data are kept. Keychain items, the SideStore account, and settings are never excluded, excluded content is never deleted during restore, and a SideStore app inside an old backup is skipped on restore.
- **Separate SideStore sideload-info backup** (combined build): turn on "Keep items" under Customize on the backup page to back up only the selected SideStore account, signing certificate, and Anisette server into a standalone `SideStoreInfoBackup-*.json` file (named differently from the full backup archive, so they never clash). The buttons switch to "Sideload Backup / Sideload Restore" automatically, with the same overwrite / keep both / cancel prompt when a sideload backup already exists. Verification is mode-independent — both full and sideload archives can be selected and are auto-detected; restore picks the archive matching the current mode. The standalone LiveContainer build has no SideStore and does not show Keep items.
- **WebDAV**: configure a WebDAV server to stream uploads, list and restore remote archives, and verify only the newest remote archive. The password is stored in the keychain, never in plain text. SMB works by connecting the server in the iOS Files app and picking it as the backup location.
- **Background continuation**: backups keep running in the background and resume automatically after the process is suspended or killed, with a notification on completion or failure — no need to stay on the page.
- **One bad file never voids the whole backup**: a file that still cannot be read after multiple retry methods is skipped and the backup continues; the skip list is recorded in the archive and shown on completion, and such backups can still be verified and restored.
- This feature is **disabled by default**.

## Dependencies and Credits

<p align="center">
  <a href="https://github.com/LiveContainer/LiveContainer">
    <img src="https://avatars.githubusercontent.com/u/206676373?v=4" width="96" height="96" alt="LiveContainer">
  </a>
  <br>
  <sub>This tweak is injected into LiveContainer as a Tweak</sub>
</p>

| Project | Description |
| --- | --- |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | **Required dependency**. LCUpdateChecker is injected into LiveContainer as a Tweak (`dylib`) and relies on its Tweak loading, installation prompts, and app list. It cannot run standalone outside LiveContainer. |
| [Getipa](https://github.com/sngxpro3/Getipa) | **Optional reference and credit**. Thanks to Getipa for inspiration around IPA sources and update management. Not a runtime dependency. |

## Installation

1. Before installing the tweak, open LiveContainer Settings, tap the version number 5 times to enable Developer Settings, then turn on the “Load Modules into LiveContainer” toggle（中文原名「向 LiveContainer 加载模块」）. The tweak relies on this toggle to load and will not take effect while it is off.
2. Open [Releases](https://github.com/githubdulong/LCUpdateChecker/releases/latest) and download `LCUpdateChecker.dylib` from the latest Release (a single unsigned dylib; the Release ships only this one file).
3. Place `LCUpdateChecker.dylib` into LiveContainer's **Tweaks** folder (available under the LiveContainer directory in the Files app).
4. Go back to LiveContainer and **tap the tweak in the Tweaks list to sign it**.  
   **Important: the tweak is only loaded after signing. It will not take effect while unsigned.**
5. Fully quit and relaunch LiveContainer.
6. A desktop pet appears by default; tap the desktop pet to open LCUpdateChecker Settings. You can switch to multi-finger tap, multi-finger long press, or shake under “Open Method” in Settings.

> If your LiveContainer Tweaks list provides enable switches, make sure `LCUpdateChecker` is enabled as well.

## Upgrading and Uninstalling

### Upgrading

- **Manual upgrade**: download the new `LCUpdateChecker.dylib`, overwrite the old file in the Tweaks folder, return to LiveContainer, tap the tweak to sign it again, and restart LiveContainer.
- **In-tweak upgrade**: open LCUpdateChecker Settings → “Check Tweak Update” → “Download & Auto-Replace”. The tweak overwrites the old `dylib` in the Tweaks folder; then sign it in LiveContainer and restart LiveContainer to apply.

### Uninstalling

Delete `LCUpdateChecker.dylib` from LiveContainer's Tweaks folder and restart LiveContainer.

## Usage

### 1. Open Settings

The default trigger is the **desktop pet**; tap the pet to open Settings. Other trigger methods can be selected under “Open Method” in Settings:

- Desktop pet (default): tap the pet to open Settings, with pet appearance and slider options
- Multi-finger tap (default 3 fingers; 2 / 4 / 5 selectable)
- Multi-finger long press (follows the finger-count setting)
- Shake

Settings are grouped (Open Method, Updates, Detection, GitHub, Desktop Pet, Notifications, Diagnostics & About, etc.) with related items together. After switching the trigger, Settings only shows options relevant to the selected trigger — for example, finger count appears for multi-finger modes and pet options appear for the desktop pet.

### 2. Choose Detection Scope

| Scope | Behavior |
| --- | --- |
| Installed source URLs | Reads AltSources added in LiveContainer and matches versions by exact `bundleId` |
| Global GitHub | Searches GitHub repositories and filters candidates by name, iOS signals, and Release assets |
| Sources + GitHub | Uses both methods and cross-checks source versions with GitHub versions |

The “Local detection (IPA / local source)” switch is independent and enables local IPA and local source JSON checks.

“Built-in source aggregation” is enabled by default and adds SideStore Community, AltGallery, CyPwn, Quantum Source++, and WuXu, matching strictly by `bundleId`. Turn it off at the bottom of Settings if not needed.

### 3. Create and Enter a GitHub Token

Without a token, the anonymous quota is about 60 requests/hour. Supplying your own token raises the free quota to **5,000 requests/hour** (the GitHub Search API has a separate per-minute limit).

1. Sign in to GitHub, click your avatar → **Settings**.
2. Go to **Developer settings** at the bottom of the left sidebar → **Personal access tokens**.
3. Choose **Tokens (classic)** or **Fine-grained tokens** and generate a new token. No extra scopes are needed to read public repositories; copy the token after generating it.
4. Open LCUpdateChecker Settings → “GitHub Token”, paste the token, and save.
5. Tap “Validate Token / Quota” to confirm it works and see the remaining quota.

The token is stored only in the local Keychain and is used only for GitHub API requests.

### 4. Check and Review Results

- Tap “Check Now” to run a full check. The top row in Settings shows live progress (scanning apps, querying sources, searching GitHub, etc.).
- When finished, a summary shows updatable apps, pending candidates, elapsed time, errors, and rate-limit notes.
- A badge appears on LiveContainer app icons; the “Updates” section in Settings lists available updates and versions.
- Tap the badge menu:
  - **Update**: downloads the IPA inside the tweak and hands it to LiveContainer;
  - **Update Details**: shows current version → new version, source, and embedded release notes;
  - **Ignore This Version**: stops reporting this version of the app.

### 5. GitHub Candidates and Bindings

GitHub search can return apps with the same name. The tweak first performs an exact `bundleId` reverse lookup and extracts repository links from `Info.plist` / `LCAppInfo.plist`; candidates are ranked by confidence: high-confidence matches are auto-bound and checked in the same run, while low-confidence ones stay pending. The candidate list keeps only repositories that pass strict “name match + iOS signal + Release with an installable asset” filtering:

- Open Settings → “GitHub Bindings” and review candidates (repository name, stars, latest version, description). Tap the correct repository to bind it and re-check.
- **Bind Best Candidates for All**: binds the best strictly filtered candidate for every pending app.
- **Manual Binding**: choose an app and enter `owner/repo` or a GitHub repository URL.
- **Clear All Bindings and Re-match**: removes all bindings (including manual ones), clears candidate caches, and re-checks.
- Tap a binding to unbind it or open the repository on GitHub.
- If the local version and the candidate's latest version differ suspiciously, a ⚠️ warning appears; verify the source before binding.

### 6. In-Tweak Updates and LiveContainer Installation

After tapping Update in the badge menu or the detail page:

1. The tweak downloads the IPA in-app and shows progress; failures are retried automatically.
2. The downloaded file is handed to LiveContainer, which shows the “Install New / Overwrite Existing” prompt.
3. LiveContainer performs the installation; no browser is opened.

If the Release asset is not an IPA (for example zip / deb / tweak package), the tweak reports that it cannot install it directly and you need to handle it manually.

### 7. Self-Update

LCUpdateChecker checks the latest GitHub Release of `githubdulong/LCUpdateChecker`:

- When a newer version exists, the desktop pet flashes red.
- Settings → “Check Tweak Update” shows current version → latest version, release notes, a “Download & Auto-Replace” action, and a re-check button.
- After downloading, the old `LCUpdateChecker.dylib` in the Tweaks folder is overwritten automatically; sign it in LiveContainer and restart LiveContainer to apply.

### 8. Desktop Pet Parameters

Set “Open Method” to “Desktop Pet” (the default) and open “Pet Appearance” to choose a pet. The default pet is a program-drawn Doraemon (full-body animation on a transparent background, waving, blinking, breathing and floating, tilting while dragged and peeking while docked). You can also tap “Custom Image” and enter a PNG / JPG direct link, or download animated pets from “Download Themes”.

#### Download Themes (five sources — download only what you pick)

Open “Pet Appearance” → “Download Themes” and switch between five sources at the top:

| Source | Content |
| --- | --- |
| Codex Pets | Community pets from [codex-pets.net](https://codex-pets.net), searchable by keyword, with preview image, name, and author |
| Whale-chan animations | Whale-chan animations from [whale.clawdondesk.com](https://whale.clawdondesk.com), fully listed |
| Hash Sage | Hash Sage animations from [hash-sage-art.pages.dev/progress](https://hash-sage-art.pages.dev/progress), fully listed |
| Clawd Official | The official Clawd theme catalog, fully listed |
| Muse | 48 APNG desktop-pet animations by Mutu (githubdulong), made by MuTu using the Muse app; catalog from [githubdulong/mutu-pet-themes](https://github.com/githubdulong/mutu-pet-themes), fully listed — download only what you pick |

- Every entry in a source is listed; **download only the one you pick** — nothing is downloaded as a whole pack.
- **Tap the Download badge to download directly**, with progress shown; **tap the card itself to preview** the pet and its animation before deciding.
- Downloaded pets play as **native animation** (Codex Pets are frame-sliced from their native spritesheet; Whale-chan / Hash Sage / Muse play their original animation frame by frame, and the Muse preview animates too) — not static images, and without cross-fade ghosting.
- **No cache limit**: download as many as you like from each source; earlier downloads are never overwritten or auto-deleted. Remove unwanted pets manually from “Downloaded”.
- A failed download shows a clear error; tap again to retry, and avoid tapping an entry repeatedly while it is downloading.

Local themes support PNG, APNG, WebP and SVG. SVG playback supports common CSS keyframes and skips scripts. Pets without mini idle art reuse their regular idle animation. Themes that explicitly disable mini mode stay expanded.

#### Managing Downloaded Pets

Downloaded pets all appear in the “Downloaded” area of the Pet Appearance page:

- Grouped by **Codex Pets / Whale-chan / Hash Sage / Clawd Themes / Muse Animations / Custom** in card sections that expand and collapse (collapsed by default; tap to expand), so the page stays tidy.
- **Tap a pet to enable it** as the current pet, with a live preview of the active pet; switching takes effect immediately, no restart needed.
- **Swipe left or long-press** a downloaded pet and confirm deletion. For a local theme, this deletes its entire folder. Deleting the active pet restores the default Doraemon.
- “**Clear Downloaded**” asks for confirmation first and then removes everything; cancelling deletes nothing.
- The list reflects the actual files: after a download finishes, return to Pet Appearance to see and select it — no manual file moving needed.

#### Storage Location

- All plugin files live together under LiveContainer's `Documents/LCUpdateChecker/`, organized by purpose (downloaded animations, cache, logs, etc.) instead of being scattered across Documents; files left by older versions are migrated automatically.
- The Storage section lets you **choose a download folder**: the current path is shown, and later downloads and playback use that folder.
- “**Restore Default Storage**” returns to the default `Documents/LCUpdateChecker/`, and the displayed path updates accordingly.
- The location is set in one place only (the Storage section); individual downloaded entries do not repeat the path.

#### Sliders (applied immediately)

| Parameter | Range | Default | Notes |
| --- | --- | --- | --- |
| Desktop pet size | 24–120 | 85 | Slider; the new size applies as soon as you release |
| Docked opacity | 10%–90% | 20% | Opacity after docking fade; lower is fainter |
| Dock hide delay | 0–60 s | 10 s | How long before the docked pet fades; leftmost = never hide |
| Peek interval | 1–30 s | every 5 s | How often the docked pet peeks out; leftmost = never peek |

- While dragging, the pet tilts with speed; on release it springs to the nearest edge, while a pet left in the middle of the screen is not forced to an edge.
- Once docked, it fades after the hide delay, leaving a small part on screen, and peeks out at the peek interval; tap or drag it out to restore full size.
- The pet shows on the LiveContainer home screen and inside other apps, always as exactly one pet; it hides while Settings is open so it does not overlap the page.
- Flashes yellow for app updates and red for local IPA / local source updates or self-updates, instead of a numeric badge on the pet.

### 9. Notifications and Diagnostics

- Turning on “Update Notifications” requests system notification permission. If denied, enable it in iOS Settings → LiveContainer → Notifications. While the tweak is in the foreground, iOS does not show banners; notifications appear in Notification Center.
- “Test Notification” schedules a test notification 3 seconds later to confirm the notification channel works.
- “Diagnostics” shows the detailed steps of the latest check, candidate filtering, errors, and rate-limit reasons. Check it first when something goes wrong.

## Settings Reference

| Setting | Description |
| --- | --- |
| Language (中 / EN) | Capsule switch under the blue check at top right; tap 中 for Chinese, EN for English, instant; appearance always follows the system |
| Enable Update Checking | Master switch |
| Open Method | Desktop pet (default) / multi-finger tap / multi-finger long press / shake; only options for the selected trigger are shown |
| Finger Count | 2 / 3 (default) / 4 / 5 fingers (shown for multi-finger modes; long press follows this count) |
| Check Interval | 1 / 3 / 6 / 12 / 24 hours or manual |
| Detection Scope | Installed source URLs / Global GitHub / Sources + GitHub |
| Local Detection (IPA / Local Source) | Enables local IPA and local source JSON checks |
| GitHub Token | Personal token stored in the local Keychain |
| Validate Token / Quota | Validates the token and queries remaining API quota |
| Source Management | Manages extra sources and disabled sources |
| GitHub Bindings | Confirm candidates, bind all, bind manually, clear wrong bindings |
| Ignore List | Review ignored versions and restore them |
| Badge Style | Red dot / new-version pill |
| Update Notifications | Send system notifications when updates are found |
| Test Notification | Schedules a test notification |
| Diagnostics | Shows the latest check log |
| Restore Defaults | Separate red card below Diagnostics, with confirmation; all settings and the pet return to defaults, downloaded animations / folder / token / bindings / sources / ignore list are kept |
| Check Now | Runs a full check immediately |
| Pet Appearance | Default Doraemon, custom image, and downloaded Codex Pets / Whale-chan / Hash Sage / Clawd Themes / Muse Animations / Custom groups (expandable cards, tap to enable, swipe left or long-press to delete) |
| Download Themes | Codex Pets / Whale-chan / Hash Sage / Clawd Official / Muse fully listed; download only what you pick — Download badge downloads, card previews; native animation, no cache limit |
| Storage | Choose a download folder (path shown), restore default storage `Documents/LCUpdateChecker/`, clear downloaded pets (with confirmation) |
| Desktop Pet Size | 24–120 slider, default 85 |
| Docked Opacity | 10%–90% slider, default 20% |
| Dock Hide Delay | 0–60 s slider, default 10 s, leftmost = never hide |
| Peek Interval | 1–30 s slider, default every 5 s, leftmost = never peek |
| Check Tweak Update | Checks for and downloads a new version of the tweak itself |
| Built-in Source Aggregation | Enabled by default; aggregates SideStore Community / AltGallery / CyPwn / Quantum Source++ / WuXu, can be disabled |

## FAQ

### The app crashes on launch / reports safe mode. What should I do?

The tweak has launch protection: if the previous initialization did not finish (crash, force quit, or abnormal exit), the next launch of LiveContainer automatically enters **safe mode**, skipping hooks and automatic checks while keeping basic gestures, to avoid repeated crashes.

1. Fully quit LiveContainer and launch it again; normal mode usually returns.
2. If the problem persists, check Settings → “Diagnostics” or `LCUC.log` in LiveContainer's Documents directory to see which hook / step failed.
3. If it still cannot recover, remove `LCUpdateChecker.dylib` from Tweaks, restart LiveContainer to confirm the system is normal, then put the tweak back and sign it again.

### It reports GitHub search limits / checks are slow. What should I do?

GitHub's repository search API has a **separate limit** (about 30 requests/minute), independent of the normal API quota. Anonymous access is also subject to the 60 requests/hour total limit. The tweak uses cached results when rate-limited and marks “Search quota / throttled cache” in Diagnostics.

- Add your own GitHub Token to raise the normal API quota to 5,000 requests/hour;
- Reduce check frequency and avoid tapping “Check Now” repeatedly;
- Prefer the “Installed source URLs” scope and enable Global GitHub only when needed;
- Wait a while and retry.

### What if an app with the same name is bound to the wrong repository?

Open Settings → “GitHub Bindings”:

1. Tap the wrong entry under “Bound” and choose “Unbind”;
2. Or use “Clear All Bindings and Re-match” (clears all bindings and candidate caches, then re-checks);
3. After re-checking, review each pending candidate's repository name, stars, and description, then tap the correct one;
4. If no candidate is correct, use “Manual Binding” and enter the right `owner/repo`;
5. If a candidate's latest version differs suspiciously from the local version, a ⚠️ warning appears; open the repository and verify before binding.

### How do I troubleshoot download failures?

- The tweak retries twice automatically. If it still fails, check whether the Release provides a `.ipa` / `.tipa` asset;
- Check that the network and proxy can reach `github.com` and `objects.githubusercontent.com`;
- Confirm the device has enough free storage;
- “Downloaded content is not a valid IPA” usually means the source URL is stale or returned a web page / error page; re-check or bind manually;
- Installation is handled by LiveContainer. If LiveContainer does not show the install prompt, check that LiveContainer is running normally and supports `livecontainer://install`.

### Updates or a red badge still show after overwriting with a new version. What should I do?

After installing a new version, the tweak validates the installed version and immediately clears stale update prompts and badges. If a brief stale item remains, restart LiveContainer or tap “Check Now”; if it still persists, check “Diagnostics” to see which local version was read.

### Why is the red badge / icon badge missing?

1. Confirm the “Updates” list in Settings actually contains an update; badges appear only when updates exist.
2. Check whether “Badge Style” is set to the new-version pill and whether the app is in the “Ignore List”.
3. Open “Diagnostics” and check for `banner class=NOT FOUND` or badge hook failures: badges rely on LiveContainer's `LCAppBannerRootView` layout hook, and the class name or hierarchy may change in a major LiveContainer update.
4. When badges fail, you can still update from the “Updates” list in Settings. Please report Diagnostics output in Issues so support can be added for the new LiveContainer version.

### The desktop pet is missing / two pets appear. What should I do?

1. Confirm “Open Method” is set to “Desktop Pet”; the pet correctly stays hidden for multi-finger or shake triggers.
2. The pet shows on the LiveContainer home screen and inside other apps, always as exactly one pet; if you briefly see a leftover image, fully quit and relaunch LiveContainer.
3. The pet hides while Settings is open and returns afterwards — that is expected.
4. If it still does not appear, check “Diagnostics” and confirm the tweak is signed and enabled and the “Load Modules into LiveContainer” toggle is on.

### Where do I enable or delete a downloaded animated pet?

After downloading, return to Pet Appearance and expand the Codex Pets / Whale-chan / Hash Sage / Clawd Themes / Muse Animations / Custom groups under “Downloaded”; tap to enable, swipe left or long-press to delete one pet, or use “Clear Downloaded” (with confirmation) to remove everything. The download location can be changed in Storage; restoring default storage returns to `Documents/LCUpdateChecker/`.

## Build

This repository includes a GitHub Actions workflow: pushing to `main` builds an unsigned `LCUpdateChecker.dylib` and uploads an artifact; pushing a `v*` tag creates a GitHub Release with the dylib attached.

Local build (requires the iOS SDK):

```bash
./build.sh
# You can point IOS_SDK at a specific SDK
IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh
```

Frameworks: `UIKit`, `Foundation`, `Security`, `QuartzCore`, `CoreGraphics`, `UserNotifications`, `BackgroundTasks`, `ImageIO`, `AVFoundation`, `CoreMedia`, and `compression`.

## Notes

- The delivered binary is an **unsigned** `dylib`. After installing it into LiveContainer, you must tap the tweak to sign it; otherwise it will not load.
- Background checking is limited by iOS scheduling and is best-effort only; full checks on launch, foreground return, scheduled wakeups, and manual triggers are unaffected.
- Badges rely on LiveContainer's `LCAppBannerRootView` layout hook and reading `bundleId` via KVC. Major LiveContainer updates may affect badge positioning; the Updates list in Settings always remains available.
- Notifications follow LiveContainer's notification permission. While the tweak is in the foreground, iOS does not show banners; check Notification Center or the background.
- A self-update dylib downloaded by the tweak automatically replaces the old file in Tweaks; sign it again and restart LiveContainer to apply.
- Use trusted sources and GitHub repositories only. Global GitHub search may return repositories with the same name or unrelated repositories; verify before binding.
- Plugin files live together under `Documents/LCUpdateChecker/`, organized by purpose; after choosing a download folder, downloads and playback use that folder, and restoring default storage returns to that directory.
- Animated pets are downloaded on demand and cached locally for playback, with no limit on how many you keep; check each source's license before use.

## Credits

- **Whale-chan animations**: from [whale.clawdondesk.com](https://whale.clawdondesk.com), by ZipZipPipe, 上善无形 and 鹿鹿, licensed [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) (non-commercial use only, share alike). Downloaded on demand and cached locally; no assets are bundled, and this project is not affiliated with or endorsed by DeepSeek.
- **Hash Sage**: animations from [hash-sage-art.pages.dev/progress](https://hash-sage-art.pages.dev/progress), by 鹿鹿. Downloaded on demand and cached locally; no assets are bundled.
- **Codex Pets**: pets from the [codex-pets.net](https://codex-pets.net) community, downloaded on demand and played as native animation; each pet remains the copyright of its author.
- **Clawd Official**: themes from the official Clawd theme catalog (clawd-themes), copyright of their respective authors, licensed per each theme's bundled LICENSE; downloaded on demand and cached locally, no assets bundled. Non-commercial sharing or adaptation must credit the original author and share alike; commercial use requires separate permission. For takedown requests, contact us via repository Issues.
- **Muse**: 48 desktop-pet animations by Mutu (githubdulong), made by MuTu using the Muse app; catalog and assets from [githubdulong/mutu-pet-themes](https://github.com/githubdulong/mutu-pet-themes). Downloaded on demand and cached locally; no assets are bundled.
- **Doraemon**: a program-drawn non-commercial fan tribute; character © Fujiko F. Fujio / Fujiko Productions / Shogakukan. No official assets are bundled.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer): provides Tweak loading, the module-loading toggle, and app installation; a required dependency.
- [Getipa](https://github.com/sngxpro3/Getipa): reference project for IPA sources and update management; not a runtime dependency.
- All developers contributing to the LiveContainer ecosystem.

## License

[MIT](LICENSE)
