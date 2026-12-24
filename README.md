# Server Stats

**Current version: 1.1.0** &mdash; the source of truth is [`VERSION`](VERSION); see [Version history](#version-history).

<p align="center">
  <img src="favicon.png" alt="Server Stats icon" width="72" height="72">
</p>

<p align="center"><strong>A self-hosted, single-page dashboard for live Linux server stats.</strong></p>

Server Stats shows what is happening on a Linux machine and what is installed on it: availability, uptime, CPU, memory, network throughput, disk usage, OS release, pending package upgrades, and the full hardware inventory. It is a small PHP collector plus one static HTML page &mdash; no database, no framework, no build step, and no third-party JavaScript.

## Features

- **Live status** &mdash; online/offline state, uptime since last boot, server clock, load averages, and the top processes by CPU and memory.
- **CPU** &mdash; model, topology, cache, current utilization, and a rolling usage chart.
- **Memory** &mdash; total, used, free, available, buffers, cached, and swap, with a rolling chart.
- **Network** &mdash; current upload/download rates, totals since boot, per-interface counters, and a rolling throughput chart.
- **Storage** &mdash; per-filesystem size, used, available, and percentage, plus aggregate totals.
- **Operating system** &mdash; distribution and version, kernel, architecture, virtualization, web server, PHP version, and a check for newer Ubuntu LTS/point releases with links.
- **Installed packages** &mdash; package name, version, and upgrade availability, with search and an "upgradable only" filter.
- **Hardware inventory** &mdash; CPU details, GPU/display controllers, memory modules, disks, network ports, USB devices, and a collapsible PCI device list.
- **Responsive UI** &mdash; desktop, tablet, and phone layouts, sticky section navigation, and tables that stack on narrow screens.
- **Help page** &mdash; `help.html` explains every panel, requirements, installation, the Android app, authentication, and troubleshooting; the dashboard header links to it.
- **Version tracking** &mdash; `VERSION` is the single source of truth; the dashboard footer and the help page show the running version.
- **Android app** &mdash; `server-stats.apk` (Trusted Web Activity) wraps the live dashboard in a native shell that updates with the web app.
- **iOS app project** &mdash; `server-stats.ipa` is built on macOS from the `server-stats-ios` WKWebView project inside this folder (see [iOS app](#ios-app)).
- **Installers** &mdash; `INSTALL.sh` (Linux / macOS) and `INSTALL.ps1` (Windows) check prerequisites, offer installs and optional upgrades, and deploy from GitHub.
- **Optional HTTP Basic Auth** via the included `.htaccess`.
- **No dependencies** on the front end; it polls a JSON endpoint and renders everything in vanilla JavaScript.

The page refreshes live data every 5 seconds and keeps a 120-sample (10-minute) history for its charts. Expensive inventory data is cached: packages for 10 minutes, hardware for 1 hour, and the OS release check for 6 hours.

## How it works

`stats.php` gathers data from standard Linux sources and returns JSON:

- `/proc/stat`, `/proc/meminfo`, `/proc/net/dev`, `/proc/uptime`, and `/proc/loadavg`
- `df` for filesystems
- `dpkg-query` and `apt list --upgradable` for packages
- `lscpu`, `lspci`, `lsusb`, `lsblk`, and `ip` for hardware and networking
- `hostnamectl`, `systemd-detect-virt`, and `ps` for system and process details
- `dmidecode` for memory-module details when it is readable (optional; RAM totals work without it)
- `https://changelogs.ubuntu.com/meta-release-lts` for Ubuntu release checks (optional; the page degrades gracefully when offline)

`stats.php` reads `VERSION` on every request, exposes it as the top-level `version` field and in `env.version`, and names its temp cache directory `radius-stats-<version>`. `server-stats.html` polls `stats.php` and draws the cards and charts; the footer shows the version reported by the API. `help.html` fetches `VERSION` to fill its version badge and footer. `favicon.png`, `manifest.json`, `icons/`, and the optional `index.html` redirect complete the runtime files.

## Requirements

- Linux with systemd. Ubuntu 24.04 LTS is the tested platform; Debian-family systems should work. (Windows and macOS can serve the files for preview, but the collector reads Linux-only sources, so most panels stay empty.)
- PHP 8.0 or newer with `shell_exec` enabled (tested on PHP 8.6).
- A web server that executes PHP. The included `.htaccess` targets Apache 2.4; Nginx works with PHP-FPM configured separately.
- Standard command-line tools: `df`, `ps`, `ip`, `lscpu`, `lspci`, `lsusb`, `lsblk`, and `hostnamectl`.
- `dpkg`/`apt` for the package inventory (Debian/Ubuntu).
- Optional: outbound HTTPS access to `changelogs.ubuntu.com` for release checks.
- Optional: read access to DMI tables (typically root) for memory-module details.
- **Node.js is not required** to run Server Stats. It is only needed on the build machine to rebuild the Android APK.

## Setup

### Install with the script (recommended)

The installers detect the operating system, check each pre-requirement, explain why it is needed, offer to install anything missing (latest stable version available from the system package manager), offer an **optional** upgrade when a newer stable version exists, then download the latest Server Stats from GitHub into `<web root>/server-stats` and finish with a summary.

```bash
git clone https://github.com/bumpper/Server-Stats.git
cd Server-Stats
./INSTALL.sh
```

Windows (PowerShell; Server Stats on Windows is preview-only):

```powershell
powershell -ExecutionPolicy Bypass -File .\INSTALL.ps1
```

What `INSTALL.sh` checks on Linux/macOS:

- **Git** &mdash; required to download the app; installed or optionally upgraded.
- **Web server** &mdash; Apache (preferred, `mod_php`) or Nginx; installed or optionally upgraded; Apache's PHP module is enabled with `a2enmod` when needed. On macOS, preview only, with a warning.
- **PHP 8.0+** &mdash; installed with the web-server integration (`libapache2-mod-php` or `php-fpm` on Debian/Ubuntu); `shell_exec` is verified; a newer package-manager version is offered as an optional upgrade.
- **Linux data tools** &mdash; `df`, `ps`, `ip`, `lscpu`, `lsblk`, `lspci`, `lsusb`, `hostnamectl`, `dpkg-query`/`apt`, and optional `dmidecode`.
- **HTTP Basic Auth** &mdash; on Apache/Linux, offers to install `htpasswd`, create `/etc/apache2/.htpasswd-server-stats` (or `/etc/httpd/...` on RHEL-family), generate a password when run non-interactively, lock the file down to `root:www-data 640`, and point the deployed `.htaccess` at it. Declining removes `.htaccess` with a warning so the dashboard does not fail with a 500 error.

What `INSTALL.ps1` checks on Windows:

- **Git** (`winget Git.Git` or Chocolatey `git`).
- **IIS** (Windows optional features) and a best-effort FastCGI handler for PHP.
- **PHP 8.0+** (`winget PHP.PHP.<major>.<minor>`, e.g. `PHP.PHP.8.6`, or Chocolatey `php`), with `shell_exec` verified and an optional upgrade to the latest stable PHP.
- It removes `.htaccess` (IIS ignores it) and explains that IIS authentication must be configured in IIS Manager.

Flags:

| `INSTALL.sh` | `INSTALL.ps1` | Effect |
| --- | --- | --- |
| `--yes` | `-Yes` | Accept all install/upgrade prompts non-interactively |
| `--dry-run` | `-DryRun` | Show what would happen without changing anything |
| `--webroot DIR` | `-WebRoot DIR` | Override the detected document root |
| `--server apache\|nginx` | &mdash; | Choose the web server (Linux) |
| `--no-auth` | `-NoAuth` | Skip HTTP Basic Auth (not recommended) |

Exit the installer's summary shows the installed version, folder, URLs (dashboard, help, APK), PHP version, and auth status. Generated passwords are printed once; change them with `htpasswd`.

### Manual install

1. Copy `server-stats.html`, `stats.php`, `help.html`, `VERSION`, `manifest.json`, `icons/`, `favicon.png`, `.htaccess`, and `server-stats.apk` into a web-accessible directory, for example `/var/www/html/server-stats/`. Copy `index.html` too if you want `/server-stats/` to redirect to the dashboard.
2. Make sure PHP is enabled for that directory, `shell_exec` is not disabled, and Apache is allowed to read `.htaccess` (`AllowOverride All` for the directory). The Basic Auth file requires `mod_auth_basic` and `mod_authn_file`.
3. Open `https://your-host/server-stats/server-stats.html` (or `/server-stats/`).
4. If a card cannot load, the page shows a diagnostic panel with the failing request and a retry button.

No build step is required. To upgrade, replace the files; the JSON cache lives in the system temp directory under `radius-stats-<version>/`.

### Enable Basic Auth

The dashboard exposes hostnames, addresses, installed packages, and hardware details. Protect it before putting it on the public internet.

```bash
sudo htpasswd -c /etc/apache2/.htpasswd-server-stats yourusername
sudo chown root:www-data /etc/apache2/.htpasswd-server-stats
sudo chmod 640 /etc/apache2/.htpasswd-server-stats
```

Then point `AuthUserFile` in `.htaccess` at that path and reload Apache. Keep the password file outside the document root.

## Android app

`server-stats.apk` is a Trusted Web Activity (TWA) that opens `https://radius.center/server-stats/server-stats.html` full screen. Because it loads the live site, web updates appear immediately; a new APK is only needed when the version/build number changes. It is built for the radius.center deployment &mdash; for a different host, rebuild from your own copy of the TWA project with your URL.

- Package: `center.radius.serverstats`
- Version: matches `VERSION` (`versionName` = `1.1.0`), `versionCode` = `major*10000 + minor*100 + patch` (1.1.0 &rarr; `10100`), so Android accepts updates over older installs.
- App verification: Android checks Digital Asset Links at `https://radius.center/.well-known/assetlinks.json`. That file must include an entry with `relation` `delegate_permission/common.handle_all_urls`, `target.package_name` `center.radius.serverstats`, and the release signing certificate's SHA-256 fingerprint. When merging, keep the other entries in the file intact. If verification fails, the app falls back to a Custom Tab.
- Install: open `https://radius.center/server-stats/server-stats.apk` on the phone (after signing in to Basic Auth) and allow installation from unknown sources. Updates install over the existing app because they are signed with the same key.

Rebuilding on every update (build machine, not the web server):

```bash
cd server-stats-android
./build-apk.sh
```

The build reads `../VERSION`, regenerates the TWA manifest with `gen.js`, builds and signs the release APK with `keystore.jks` (alias `serverstats`), and copies `server-stats.apk` into the parent `server-stats/` folder. It needs Node.js, JDK 17, Android SDK build-tools/platform, and the keystore. **Back up `keystore.jks` and keep `keystore-credentials.txt` private** (the folder is ignored by git): losing the key prevents update installs, and anyone with it can sign as this app.

## iOS app

`server-stats.ipa` wraps the same URL in a full-screen `WKWebView` (bundle `center.radius.serverstats`). **`.ipa` files can only be built on macOS with Xcode**, so it is not present in this repository yet; non-macOS updates skip it by design.

On a Mac:

```bash
cd server-stats-ios
./build-ipa.sh                  # or: APPLE_TEAM_ID=XXXXXXXXXX ./build-ipa.sh
```

The script reads `../VERSION`, sets `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (`major*10000 + minor*100 + patch`), generates the Xcode project with XcodeGen, archives, exports, and writes `../server-stats.ipa` for deploying with the web folder. It needs Xcode, XcodeGen (`brew install xcodegen`), and an Apple Developer Team ID for automatic signing. `EXPORT_METHOD=app-store-connect ./build-ipa.sh` exports for TestFlight/App Store.

Alternative without a native build: open the dashboard in Safari, tap **Share**, and choose **Add to Home Screen**; `manifest.json` and `icons/` provide the installable PWA experience.

## Versioning

`VERSION` is the single source of truth. It uses semantic versioning (`MAJOR.MINOR.PATCH`):

- `MAJOR` &mdash; breaking changes or a redesign.
- `MINOR` &mdash; new features or user-visible additions (bump for each notable app update).
- `PATCH` &mdash; fixes and small tweaks.

Where the version comes from at runtime and build time:

| Place | Source |
| --- | --- |
| `stats.php` JSON (`version`, `env.version`) and cache folder | reads `VERSION` on each request |
| Dashboard footer (`#appVersion`) | API `env.version`; static fallback `1.1.0` |
| `help.html` version badge, footer, and meta tag | fetches `VERSION`; static fallback `1.1.0` |
| `INSTALL.sh` / `INSTALL.ps1` summary | clone's `VERSION` |
| Android APK `versionName` / `versionCode` | `server-stats-android/build-apk.sh` reads `VERSION` |
| iOS IPA `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` | `server-stats-ios/build-ipa.sh` reads `VERSION` |

### Release checklist

1. Bump `VERSION` (for example `1.1.0` &rarr; `1.2.0`).
2. Update the static fallback strings (`<meta name="app-version">` and visible version text in `server-stats.html` and `help.html`) and the **Current version** line at the top of this README.
3. Rebuild the Android APK: `cd server-stats-android && ./build-apk.sh` (confirm the keystore fingerprint still matches `assetlinks.json`).
4. On macOS, rebuild the iOS IPA: `cd server-stats-ios && ./build-ipa.sh`. On Windows/Linux, skip this step until the next update from a Mac.
5. Push the web folder to GitHub (`bumpper/Server-Stats`) and deploy the runtime files to the web server.
6. Add a row to the version history below.

## Version history

| Version | Date | Changes |
| --- | --- | --- |
| 1.1.0 | 2026-12-23 | Added `VERSION` as the source of truth (exposed by `stats.php` and shown on the dashboard footer and help page); added `help.html`; added PWA `manifest.json` and `icons/`; added Android TWA `server-stats.apk`; added iOS `server-stats-ios` WKWebView project (IPA deferred until built on macOS); added `INSTALL.sh` and `INSTALL.ps1`; added the Help button to the dashboard header. |
| 1.0.0 | initial release | Live dashboard: online/offline, uptime, upload/download speeds, OS + newer-version link, RAM, storage, installed packages with newer indicators, hardware inventory; Basic Auth; mobile layout; 5-second silent refresh; favicon; README. |

## JSON API

| Request | Result |
| --- | --- |
| `stats.php?section=live` | Availability, CPU, memory, network, storage, OS, and processes (plus `version`) |
| `stats.php?section=inventory` | Hardware inventory, package list, and OS release check |
| `stats.php?section=all` | Both sections (default) |
| `stats.php?refresh=1` | Bypass cached package, hardware, and OS data |

Responses are `application/json` with `Cache-Control: no-store`.

### Configuration

`VERSION` controls the reported application version and cache folder name. The following environment variables can override behavior without editing `stats.php`:

| Variable | Effect |
| --- | --- |
| `STATS_SECTION` | Default section when `section` is omitted |
| `STATS_REFRESH=1` | Force fresh package, hardware, and OS data |
| `STATS_NO_CACHE=1` | Disable the JSON cache entirely |

## Files

| File | Purpose |
| --- | --- |
| `server-stats.html` | Dashboard UI, styles, and charts (single file) |
| `stats.php` | JSON collector and cache |
| `help.html` | Help page: panels, install, Android app, auth, troubleshooting |
| `VERSION` | Semantic version source of truth |
| `manifest.json` | PWA manifest (installable web app) |
| `icons/icon-192.png`, `icons/icon-512.png`, `icons/icon-maskable-512.png` | PWA icons |
| `server-stats.apk` | Signed Android app (Trusted Web Activity) |
| `server-stats.ipa` | iOS app (built on macOS via `server-stats-ios/build-ipa.sh`; not in repo until built) |
| `index.html` | Optional redirect from `/server-stats/` |
| `favicon.png` | Dashboard icon |
| `.htaccess` | HTTP Basic Auth and `.ht*` denial |
| `INSTALL.sh` | Installer for Linux (macOS preview only) |
| `INSTALL.ps1` | Installer for Windows (preview only) |
| `.gitignore` | Keeps the two build projects out of git |
| `LICENSE` | MIT license |
| `README.md` | This file |

The `server-stats-android/` (TWA build) and `server-stats-ios/` (XcodeGen project) folders are build projects inside this folder, listed in `.gitignore` so they are not committed or cloned by the installers. They hold the signing keystore and credentials; never commit, deploy, or serve them.

## Security notes

- Run the dashboard behind authentication; it is not intended as a public status page.
- `stats.php` reads system information with read-only commands. Do not grant broader privileges than the optional `dmidecode` access needs.
- Keep `.htpasswd` outside the web root and leave the `.ht*` denial rules in `.htaccess` in place.
- If the page is served over HTTP, credentials are sent in cleartext; use HTTPS.
- Keep `keystore.jks`, `keystore-credentials.txt`, and `APPLE_TEAM_ID` private; they are outside this repository.

## License

MIT &copy; 2026 bumpper. See [LICENSE](LICENSE).
