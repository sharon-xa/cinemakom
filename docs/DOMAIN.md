# Moving to cinemakom.com

The plan (2026-12-18) for leaving the owner's personal domain, `sharon-xa.com`, for **cinemakom.com** (bought on Cloudflare the same day). It covers three repos: this app, the website (`../cinemakom-website`) and the web app (`../cinemakom-web`), plus Cloudflare, Render and GitHub. Milestones D0–D7 are checkboxes: tick them as they're done.

## 1. Where things are today

| What | Address | Hosted | Notes |
|---|---|---|---|
| Website (downloads) | `cinemakom.sharon-xa.com` | Render static site `cinemakom-website` (blueprint `render.yaml`, builds every push to main) | A DNS-only CNAME in the `sharon-xa.com` zone → `cinemakom-website.onrender.com`; Render issues the certificate. Routes `/`, `/en/`, `/tv/`, `/en/tv/` (and `/tv` typed on TVs, redirected). |
| Web app | `cinemakom.pages.dev` | Cloudflare Pages, upload by hand (`node tools/stamp.mjs`, then upload) | No proxy: the visitor's browser calls Cinemana, so it works only on Earthlink, as the apps do. Data in `localStorage`, per address. Needs the root of a hostname (`/sw.js`, `/manifest.webmanifest`). |
| Bug reports | `me@sharon-xa.com` | Cloudflare Email Routing (MX `route*.mx.cloudflare.net`) | In the app (Report a bug, its fallback snackbar, the TV's QR code) and GitHub's issue page. |
| cinemakom.com | — | Cloudflare zone, nameservers `vicente`/`ziggy.ns.cloudflare.com` | No records yet; `www` doesn't exist. |

**What uses the old names:**
- **This repo:** `lib/features/settings/report_flow.dart:17` (the email), `lib/tv/widgets/tv_qr_panel.dart:14` (a comment), `test/tv/tv_tabs_test.dart:686`, `.github/ISSUE_TEMPLATE/config.yml:4`, `README.md:13,14,40,61` (and `:51`, "iPhone, iPad, Mac and Apple TV aren't supported"), `linux/appimage/install.sh:308`, `.github/workflows/release.yml:314` (the release notes' download line), `docs/TV_CHECK.md:102`. The GitHub repo's *Website* field.
- **Website:** `astro.config.mjs:29` `site` (every absolute URL comes from it: canonical, hreflang, og, JSON-LD, sitemap, robots.txt, llms.txt, the Android QR code, the TV address shown on screen), `src/lib/url.ts:8`, `render.yaml:17` (`domains`), `.github/workflows/release-check.yml:37`, `test/seo.test.ts:35,47`, docs. Its content says there is no Apple version (`src/i18n/en.ts:282-283`, `ar.ts:277`, `src/lib/seo.ts:142`, its AGENTS.md). Its GitHub *Website* field.
- **Web app:** no personal domain. `README.md:5` (`cinemakom.pages.dev`), `README.md:49` (a clone URL on the wrong account, `hussainhacko-svg`).
- **Outside:** Google Search Console (a Domain property for `sharon-xa.com`, the sitemap submitted) and Bing (imported from it). Past release notes on GitHub (left as they are: the redirect covers them).

**What doesn't change:** the app's IDs (`io.github.sharon_xa.cinemakom` on Android, Linux and Windows: a new Android ID is a new app, and users would lose their data and updates), the GitHub repos and their release URLs (`github.com/sharon-xa/…`, used by `install.sh`, the website and the app), the signing key, Cinemana's addresses.

## 2. Decisions (the owner, 2026-12-18)

1. **`cinemakom.com` is the website.** `www.cinemakom.com` redirects to it. It stays on Render for now: adding a domain there is the smallest change.
2. **The web app is `watch.cinemakom.com`**, a custom domain on its Cloudflare Pages project. The website offers it to iPhone, iPad and Mac users and anyone who can't install an app.
3. **Bug reports go to `support@cinemakom.com`**, forwarded by Cloudflare Email Routing to the owner's inbox.
4. **The old names keep working, for good:** `cinemakom.sharon-xa.com` answers every path with a 301 to the same path on `cinemakom.com` (`/tv` is in past release notes and typed on TVs), and `me@sharon-xa.com` keeps forwarding (installed apps still send to it).
5. **`cinemakom.pages.dev` is left as it is** (*the owner, 2026-12-18*: nobody uses it, so no redirect). It wasn't shared, so no favorites or progress need moving.
6. **The app ships the change in a small 3.0.2** as soon as the new domain is live: the email, the installer's link and the release notes.
7. **No paid Render domain** (*the owner, 2026-12-18*): the plan's 2 free custom domains are both used, so `render.yaml` swaps `cinemakom.sharon-xa.com` for `cinemakom.com` in one push instead of keeping both until D5 (the old name is down from that push until Render verifies the new one and the redirect is turned on, minutes). `www` is a Cloudflare redirect, never a Render domain.
8. **A new Pages project for the web app** (*the owner, 2026-12-18*): `cinemakom.pages.dev` is in another Cloudflare account than `cinemakom.com`, so the web app is uploaded to a new project in the account that holds the zone, and `watch.cinemakom.com` added there.

## 3. The order

Nothing may point at a name before it works. So: the new names first (D1), then each repo moves to them (D2–D4), and only then does the old name start redirecting (D5). Until D5 both names serve the site.

## 4. Milestones

- [x] **D0 Access.** Chrome with the Claude extension connected, signed in to Cloudflare and Render (it wasn't connected on 2026-12-18). Or the owner does the dashboard steps from this list.

- [x] **D1 The new names work** *(Cloudflare and Render dashboards)*. *Done 2026-12-18:* `@` CNAME → `cinemakom-website.onrender.com` (DNS only, flattened: it resolves to Render's addresses), `www` CNAME → `cinemakom.com` (proxied) with a Single Redirect `https://www.cinemakom.com/*` → `https://cinemakom.com/${1}` (301, query kept), Always Use HTTPS on; Email Routing on `cinemakom.com` (MX, DKIM, SPF) with `support@` → the owner's verified inbox, and `_dmarc` `v=DMARC1; p=none;`. Render verified `cinemakom.com` and issued its certificate as soon as the website's push named it. The web app is the Pages project **`cinemakom-web`** (`cinemakom-web.pages.dev`, uploaded by hand from the web app's stamped files) in the account that holds the zone, with `watch.cinemakom.com` as its custom domain: every path answers, with its own certificate. A test mail to `support@cinemakom.com` shows *Forwarded* in Email Routing's activity log (sent from the owner's own Gmail, so Gmail keeps only the Sent copy: test from another address to see it arrive).
  - Website: in Render, add `cinemakom.com` and `www.cinemakom.com` to `cinemakom-website` (through `render.yaml`'s `domains` in D2, since the blueprint owns them, or the dashboard first and `render.yaml` to match). In the `cinemakom.com` zone: `@` CNAME → `cinemakom-website.onrender.com` (Cloudflare flattens it at the apex) and `www` CNAME → the same, both **DNS only** (grey cloud), as the old record is, so Render issues the certificates. Render redirects `www` to the apex. Wait for both to show *Verified* and a certificate.
  - Web app: in Pages → the project → Custom domains, add `watch.cinemakom.com` (Cloudflare adds the CNAME to `cinemakom.pages.dev` itself). Also check here whether the project is connected to git or uploaded by hand, for the web app's README.
  - Email: Email Routing on `cinemakom.com` (it adds the MX and SPF records), a rule `support@` → the owner's address (the destination already verified for `me@sharon-xa.com`). Add a DMARC record (`_dmarc` TXT `v=DMARC1; p=none;`) so forwarded mail isn't marked as spam.
  - *Done when:* `https://cinemakom.com/en/`, `https://cinemakom.com/tv` (a 301 to `/tv/`), `https://www.cinemakom.com/` (a 301 to the apex) and `https://watch.cinemakom.com/` load with valid certificates, and a test mail to `support@cinemakom.com` arrives.

- [x] **D2 The website moves** *(the website session, its repo; 2026-12-18)*. `1aeb75a` (the address, `render.yaml`, the tests, its docs) and `1ee6b82` (the web version: a card for iPhone, iPad, Mac or another device at `https://cinemakom.com/en/#web` and `/#web`, the FAQ in both languages, `llms.txt`, the AGENTS.md and GUIDE rule), both live on Render. The owner then had the small line under the hero's *Watch in the browser* button taken out (2026-12-18); the card stays.
  - `site` in `astro.config.mjs`, the fallback in `src/lib/url.ts`, `render.yaml` `domains` (`cinemakom.com`, `www.cinemakom.com`, and still `cinemakom.sharon-xa.com` until D5), `release-check.yml`'s `version.json` URL, the tests, its README, AGENTS.md and GUIDE.
  - The web app: a choice for iPhone, iPad, Mac and other devices that opens `watch.cinemakom.com`, with the same Earthlink caution as the apps. The FAQ ("Is there an iPhone or Mac version?") and `llms.txt` say there's no app but the web version works in the browser; the AGENTS.md rule "No Apple downloads or promises" changes to match. Both languages. Its CSP needs nothing (it's a link, not an embed).
  - *Done when:* its CI is green, Render has deployed it, and the pages' canonical, hreflang, og:url, sitemap and robots.txt all say `https://cinemakom.com/`, the TV address on screen reads `cinemakom.com/tv`, and the Android QR code opens `cinemakom.com`.

- [x] **D3 The web app moves** *(the web app session, its repo)*. *Done 2026-12-18:* `c79fd36` on the web app repo's new `production` branch (the owner's own work goes there; `main` stays the upstream's). GitHub's default branch is still `main`, so the repo's front page shows the old link until the owner changes the default branch. `README.md:5` → `watch.cinemakom.com` (its only URL to swap), `:105` names the Pages project and its custom domain, the clone URL at `:49` → `sharon-xa/cinemakom-web`, and a link to the apps at `cinemakom.com` (`:68`, where it compares the web version with the apps; perhaps the link row at `:5` too). No code change: it runs at the root of any hostname. README edits need no upload; when site files change, `node tools/stamp.mjs` first.

- [x] **D4 The app moves** *(this repo; 2026-12-18)*.
  - `bugReportEmail` → `support@cinemakom.com` (`report_flow.dart`), the comment in `tv_qr_panel.dart`, the test in `tv_tabs_test.dart`, `.github/ISSUE_TEMPLATE/config.yml`.
  - `README.md`: the download links → `https://cinemakom.com/en/` and `https://cinemakom.com/`, the TV line → `cinemakom.com/tv`, and line 51 says iPhone, iPad and Mac can use `watch.cinemakom.com` in the browser.
  - `linux/appimage/install.sh:308` and the release notes' line in `release.yml:314` → `cinemakom.com`.
  - The Windows installer's publisher link (`MyAppWebsite`; `MyAppURL` stays GitHub, as it builds the issues and releases links) and the metainfo's `homepage` → `https://cinemakom.com` (the bug tracker and source stay on GitHub).
  - `docs/TV_CHECK.md:102`: the address the check expects.
  - Analyze, the tests, commit.
  - *Done when:* nothing in the repo outside this file and past release notes mentions `sharon-xa.com` (`grep -rn sharon-xa.com` minus `io.github.sharon_xa`).

- [x] **D5 The old names redirect** *(Cloudflare; after D2 is live)*. *Done 2026-12-18:* the record proxied, the rule live, checked with curl (`/tv?x=1` → `https://cinemakom.com/tv?x=1`, and over http). `cinemakom.pages.dev` (in the owner's other Cloudflare account) is dropped from the plan: nobody uses it.
  - In the `sharon-xa.com` zone, turn the `cinemakom` record's proxy **on** (orange cloud; Universal SSL already covers `*.sharon-xa.com`) and add a Single Redirect rule: hostname equals `cinemakom.sharon-xa.com` → `concat("https://cinemakom.com", http.request.uri.path)`, 301, keep the query string. Then remove `cinemakom.sharon-xa.com` from `render.yaml`'s `domains`.
  - ~~`cinemakom.pages.dev`: a Bulk Redirect (account level: a list with `cinemakom.pages.dev` → `https://watch.cinemakom.com`, keeping the path and query string, plus a rule that turns it on), Cloudflare's documented way to send a `pages.dev` name to a custom domain.~~ Dropped (owner, 2026-12-18).
  - `me@sharon-xa.com`: unchanged. Never remove it.
  - *Done when:* `curl -sI https://cinemakom.sharon-xa.com/tv` is a 301 to `https://cinemakom.com/tv` (which then goes on to `/tv/`), `/en/` likewise.

- [x] **D6 Release 3.0.2** *(this repo; published 2026-12-18)*. Tried as `v3.0.2-rc.1` first; the Linux update from 3.0.1 run here on the dry run's AppImage, Windows from 3.0.1, 3.0.0 and 2.0.0 in the workflow; `tool/android_smoke.py` skipped (no phone, owner's call: only text and links changed). Checksums and attestations checked; the website offers 3.0.2. The version, its notes (the domain and email change, the new download link), the usual release checks (`tool/android_smoke.py`, `tool/update_test.py`), then the release workflow, which also rebuilds the website through its Render deploy hook.

- [x] **D7 Everything outside** *(the owner, or with Chrome; 2026-12-18)*.
  - GitHub *Website* fields: `cinemakom` and `cinemakom-website` → `https://cinemakom.com`, `cinemakom-web` → `https://watch.cinemakom.com` (`gh repo edit --homepage`). *Done 2026-12-18.*
  - Google Search Console: add `cinemakom.com` as a Domain property (a TXT record in Cloudflare), submit `https://cinemakom.com/sitemap-index.xml`, and use *Change of address* from a URL-prefix property for `https://cinemakom.sharon-xa.com/` (it needs the 301s of D5 in place). Bing: import again from Search Console. *Google done 2026-12-18:* the Domain property `cinemakom.com` (verified by a `google-site-verification` TXT at the apex: never remove it), its sitemap read (*Success*), and *Change of address* from the URL-prefix property `https://cinemakom.sharon-xa.com/` (auto-verified by the `sharon-xa.com` Domain property) to `cinemakom.com`: validation passed, the move started. *Bing done 2026-12-18:* `https://cinemakom.com/` added by hand (not imported from Search Console), verified by the CNAME `002f6ad352725061089e40d12d439c59` → `verify.bing.com` (DNS only: never remove it), and its sitemap submitted. This Bing account has no Site Move tool, so the old address moves through the 301s alone.
  - Later, if wanted: the web app as a Search Console property too.

## 5. Risks and open questions

- **Replies reveal the personal address.** Email Routing only receives: a reply to a bug report goes out from the owner's own mailbox. Sending as `support@cinemakom.com` needs an outgoing service (Gmail's "Send mail as" with an SMTP relay, or a mailbox provider). Open: the owner decides whether it matters.
- **Render and a flattened apex.** Render verifies an apex through its A record or a flattened CNAME; if verification stalls with the CNAME, use the A record Render shows (DNS only).
- **Two copies while D2–D5 run.** Both names serve the site; the canonical tags (from D2) tell search engines which one is the real one. Keep the gap short.
- **The web app's address is new to everyone,** so nothing is lost by the move. Its preview builds (`*.cinemakom.pages.dev`) stay reachable; that's fine.
- **Installed apps** keep sending bug reports to `me@sharon-xa.com` until they update: that's why it stays.
