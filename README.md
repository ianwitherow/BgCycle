# BgCycle

A lightweight Windows desktop‑wallpaper downloader and cycler. It pulls fresh wallpapers
from online sources (Bing, Wallhaven, Reddit) and/or your own local collections, applies
them on a timer, and lives in the system tray. Built as a single PowerShell script with a
WPF GUI — no install, no dependencies beyond Windows + PowerShell.

## Features

- **Multiple sources**, picked at random each cycle: Bing daily image, Wallhaven (by theme,
  min‑favorites, SFW filter), Reddit (by subreddit, top‑sort window, min‑upvotes), your
  **Favorites** folder, and curated local **Groups**.
- **Tray app** with a context menu: Cycle Now, Previous/Next (history), Random Local, Pause,
  Library, Favorite, Explore, Discard, and "Run at Windows startup".
- **Library** browser with thumbnails, filtering (All / Saves / Favorites / Group), favorite,
  add‑to‑group, apply, and delete.
- **Resolution filtering**, per‑source themes, per‑subreddit overrides, history navigation,
  and automatic trimming of the save folder (favorites are preserved).

## Requirements

- Windows 10/11
- Windows PowerShell 5.1 (built in) — no extra modules required

## Running

```powershell
powershell -ExecutionPolicy Bypass -File .\BgCycle.ps1
```

Or just double‑click **`Start BgCycle.vbs`**, which launches it hidden (no console window).
Pass `/minimized` to start straight to the tray:

```
"Start BgCycle.vbs" /minimized
```

Only one instance runs at a time; launching again just re‑shows the existing window. Use the
tray menu's **Run at Windows startup** to add/remove a Startup shortcut.

## Settings

Settings live in `settings.json` (created from `settings.default.json` on first run; it is
git‑ignored so your personal config isn't committed). Most options are editable from the GUI,
but you can also edit the JSON directly. Key fields:

- `Sources` — per‑source config (enable/disable, themes, filters). The **Reddit** block is
  first, with **`ClientId`** at the top (see below).
- `MinWidth` / `MinHeight` — resolution floor (defaults to your primary monitor).
- `SaveFolder` / `FavoritesFolder` — where images are stored.
- `IntervalMin`, `Style` (Fill/Fit/Stretch/Tile/Center/Span), `KeepLast`.

## Reddit: obtaining an API client ID

Reddit has **deprecated unauthenticated access** to its public JSON endpoints (they now sit
behind an anti‑bot challenge). BgCycle therefore talks to Reddit through **authenticated,
application‑only ("userless") OAuth** on `oauth.reddit.com` — the surface Reddit has said
authenticated access will keep working on. This needs an **installed‑app client ID**.

> **No client ID? It still works.** If `ClientId` is blank, BgCycle automatically falls back
> to Reddit's RSS feeds. RSS needs no auth, but carries no score data — so the
> *Min upvotes* filter is ignored on that path (the feed is already "top of period", so it's
> still good quality). Set a client ID to get full, durable, score‑filtered results.

### Getting an ID

Reddit now gates *creating* a new Data API app to "valid moderation use cases", so most
personal users borrow a client ID from an existing open‑source Reddit app. The common
approach is to **authorize a FOSS Reddit app to your account and read the App ID from the
confirmation email** Reddit sends ("You've authorized a new app in your Reddit account"):

1. Install/log in to a FOSS Reddit client that uses installed‑app OAuth (e.g.
   [RedReader](https://github.com/QuantumBadger/RedReader),
   [Infinity for Reddit](https://github.com/Docile-Alligator/Infinity-For-Reddit),
   or Dystopia for Reddit).
2. Check your email for the **"App ID:"** value in the authorization confirmation.
3. Paste it into BgCycle's **Reddit tab → Client ID** field (or `Sources.Reddit.ClientId`
   in `settings.json`).

For background and the email‑extraction method, see
[patcheddit's "What if I don't have a client ID?"](https://github.com/wchill/patcheddit#what-if-i-dont-have-a-client-id)
and Reddit's [OAuth2 documentation](https://github.com/reddit-archive/reddit/wiki/OAuth2).

> **Note:** Using a borrowed client ID is a gray area under Reddit's API Terms, and a borrowed
> ID can be revoked at any time — if it stops working, authorize another app and paste the new
> ID. BgCycle degrades to the RSS fallback in the meantime. For a fully first‑party setup you'd
> need your own approved Data API app, which Reddit currently restricts to moderation use cases.

## Files

| File | Purpose |
|------|---------|
| `BgCycle.ps1` | The application. |
| `Start BgCycle.vbs` | Launches the script hidden (used by the startup shortcut). |
| `settings.default.json` | Template copied to `settings.json` on first run. |
| `Build-Icon.ps1` | Regenerates `BgCycle.ico` from the PNG. |
