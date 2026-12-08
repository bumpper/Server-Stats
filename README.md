# Server Stats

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

`server-stats.html` polls `stats.php` and draws the cards and charts. `favicon.png` and the optional `index.html` redirect are the only other runtime files.

## Requirements

- Linux with systemd. Ubuntu 24.04 LTS is the tested platform; Debian-family systems should work.
- PHP 8.0 or newer with `shell_exec` enabled (tested on PHP 8.6).
- A web server that executes PHP. The included `.htaccess` targets Apache 2.4.
- Standard command-line tools: `df`, `ps`, `ip`, `lscpu`, `lspci`, `lsusb`, `lsblk`, and `hostnamectl`.
- `dpkg`/`apt` for the package inventory (Debian/Ubuntu).
- Optional: outbound HTTPS access to `changelogs.ubuntu.com` for release checks.
- Optional: read access to DMI tables (typically root) for memory-module details.

## Setup

1. Copy `server-stats.html`, `stats.php`, and `favicon.png` into a web-accessible directory, for example `/var/www/html/server-stats/`. Copy `index.html` too if you want `/server-stats/` to redirect to the dashboard.
2. Make sure PHP is enabled for that directory, `shell_exec` is not disabled, and Apache is allowed to read `.htaccess` (`AllowOverride All` for the directory). The Basic Auth file requires `mod_auth_basic` and `mod_authn_file`.
3. Open `https://your-host/server-stats/server-stats.html` (or `/server-stats/`).
4. If a card cannot load, the page shows a diagnostic panel with the failing request and a retry button.

No build or install step is required. To upgrade, replace the files; the JSON cache lives in the system temp directory under `radius-stats-1.0.0/`.

### Enable Basic Auth

The dashboard exposes hostnames, addresses, installed packages, and hardware details. Protect it before putting it on the public internet.

```bash
sudo htpasswd -c /etc/apache2/.htpasswd-server-stats yourusername
sudo chown root:www-data /etc/apache2/.htpasswd-server-stats
sudo chmod 640 /etc/apache2/.htpasswd-server-stats
```

Then point `AuthUserFile` in `.htaccess` at that path and reload Apache. Keep the password file outside the document root.

## JSON API

| Request | Result |
| --- | --- |
| `stats.php?section=live` | Availability, CPU, memory, network, storage, OS, and processes |
| `stats.php?section=inventory` | Hardware inventory, package list, and OS release check |
| `stats.php?section=all` | Both sections (default) |
| `stats.php?refresh=1` | Bypass cached package, hardware, and OS data |

Responses are `application/json` with `Cache-Control: no-store`.

### Configuration

Constants at the top of `stats.php` control the application version and cache lifetimes. The following environment variables can override behavior without editing the file:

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
| `index.html` | Optional redirect from `/server-stats/` |
| `favicon.png` | Dashboard icon |
| `.htaccess` | HTTP Basic Auth and `.ht*` denial |
| `LICENSE` | MIT license |

## Security notes

- Run the dashboard behind authentication; it is not intended as a public status page.
- `stats.php` reads system information with read-only commands. Do not grant broader privileges than the optional `dmidecode` access needs.
- Keep `.htpasswd` outside the web root and leave the `.ht*` denial rules in `.htaccess` in place.
- If the page is served over HTTP, credentials are sent in cleartext; use HTTPS.

## License

MIT &copy; 2026 bumpper. See [LICENSE](LICENSE).
