#!/usr/bin/env bash
# Server Stats installer for Linux servers (macOS is preview-only).
# Windows users: run INSTALL.ps1 in PowerShell instead.
#
# What it does:
#   1. Detects the operating system, distribution and package manager.
#   2. Checks the pre-requirements: Git, a web server (Apache or Nginx), PHP 8.0+
#      with shell_exec, and the standard Linux tools stats.php reads (/proc, df, ps,
#      ip, lscpu, lsblk, lspci, lsusb, dpkg/apt). Node.js is NOT required.
#   3. Offers to install anything missing (latest stable from your package manager)
#      and offers an optional upgrade when a newer stable version is available.
#   4. Downloads the latest Server Stats from GitHub into <web root>/server-stats
#      and helps configure HTTP Basic Auth for Apache.
#
# Usage:
#   ./INSTALL.sh [--yes] [--dry-run] [--webroot DIR] [--server apache|nginx] [--no-auth]
#
#   --yes          accept all install/upgrade prompts non-interactively
#   --dry-run      show what would happen without changing anything
#   --webroot DIR  override the detected web server document root
#   --server NAME  choose apache or nginx (default: auto-detect; Apache if none)
#   --no-auth      do not configure HTTP Basic Auth (removes .htaccess from the install)
set -u

REPO_URL="https://github.com/bumpper/Server-Stats.git"
APP_NAME="Server Stats"
APP_SLUG="server-stats"
MIN_PHP="8.0.0"

DRY_RUN=0
ASSUME_YES=0
NO_AUTH=0
WEBROOT_OVERRIDE=""
SERVER_OVERRIDE=""

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes) ASSUME_YES=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --no-auth) NO_AUTH=1 ;;
    --webroot)
      shift
      [ $# -gt 0 ] || { echo "Option --webroot needs a directory." >&2; exit 2; }
      WEBROOT_OVERRIDE="$1"
      ;;
    --server)
      shift
      [ $# -gt 0 ] || { echo "Option --server needs apache or nginx." >&2; exit 2; }
      SERVER_OVERRIDE="$1"
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

case "$SERVER_OVERRIDE" in
  ""|apache|nginx) ;;
  *) echo "Option --server must be apache or nginx." >&2; exit 2 ;;
esac

if [ -t 1 ]; then
  C_STEP=$'\033[1;36m'; C_OK=$'\033[1;32m'; C_WARN=$'\033[1;33m'; C_ERR=$'\033[1;31m'; C_OFF=$'\033[0m'
else
  C_STEP=""; C_OK=""; C_WARN=""; C_ERR=""; C_OFF=""
fi
step() { printf '\n%s== %s ==%s\n' "$C_STEP" "$*" "$C_OFF"; }
ok()   { printf '%s%s%s\n' "$C_OK" "$*" "$C_OFF"; }
warn() { printf '%s%s%s\n' "$C_WARN" "$*" "$C_OFF"; }
fail() { printf '%s%s%s\n' "$C_ERR" "$*" "$C_OFF" >&2; }

ask_yes_no() {
  # ask_yes_no "Question" Y|N
  q="$1"; def="$2"
  if [ "$ASSUME_YES" = 1 ]; then return 0; fi
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would ask: %s (default %s)\n' "$q" "$def"
    [ "$def" = Y ]
    return
  fi
  while :; do
    if [ "$def" = Y ]; then printf '%s [Y/n] ' "$q"; else printf '%s [y/N] ' "$q"; fi
    IFS= read -r ans || ans=""
    [ -z "$ans" ] && ans="$def"
    case "$ans" in
      y|Y|yes|YES) return 0 ;;
      n|N|no|NO) return 1 ;;
      *) printf 'Please answer y or n.\n' ;;
    esac
  done
}

# ---------------------------------------------------------------- OS detection
UNAME_S="$(uname -s)"
case "$UNAME_S" in
  Darwin) OS="macos" ;;
  Linux)  OS="linux" ;;
  MINGW*|MSYS*|CYGWIN*|Windows_NT)
    fail "This installer is for Linux (and macOS preview). On Windows, run INSTALL.ps1 in PowerShell."
    exit 1
    ;;
  *)
    fail "Unsupported operating system: $UNAME_S"
    exit 1
    ;;
esac

DISTRO_ID="linux"
if [ "$OS" = "linux" ] && [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  DISTRO_ID="${ID:-linux}"
fi

PKG="none"
if [ "$OS" = "macos" ]; then
  if command -v brew >/dev/null 2>&1; then PKG="brew"; fi
else
  for cand in apt-get dnf yum pacman zypper; do
    if command -v "$cand" >/dev/null 2>&1; then
      case "$cand" in
        apt-get) PKG="apt" ;;
        dnf) PKG="dnf" ;;
        yum) PKG="yum" ;;
        pacman) PKG="pacman" ;;
        zypper) PKG="zypper" ;;
      esac
      break
    fi
  done
fi

if [ "$(id -u)" -eq 0 ]; then
  SUDO=()
else
  SUDO=()
  if command -v sudo >/dev/null 2>&1; then SUDO=(sudo); fi
fi

as_root() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would run: %s%s\n' "${SUDO[*]:+${SUDO[*]} }" "$*"
    return 0
  fi
  if [ "${#SUDO[@]}" -gt 0 ]; then
    "${SUDO[@]}" "$@"
  else
    "$@"
  fi
}

# -------------------------------------------------------- package manager glue
php_cli_pkg() {
  case "$PKG" in
    apt) echo "php-cli" ;;
    dnf|yum) echo "php-cli" ;;
    pacman) echo "php" ;;
    zypper) echo "php8" ;;
    brew) echo "php" ;;
    *) echo "" ;;
  esac
}

php_web_pkg() {
  # Extra package that lets the chosen web server execute PHP.
  srv="$1"
  case "$PKG:$srv" in
    apt:apache) echo "libapache2-mod-php" ;;
    apt:nginx) echo "php-fpm" ;;
    dnf:apache|yum:apache) echo "php" ;;
    dnf:nginx|yum:nginx) echo "php-fpm" ;;
    pacman:*) echo "php" ;;
    zypper:apache) echo "apache2-mod_php8" ;;
    zypper:nginx) echo "php8-fpm" ;;
    brew:*) echo "" ;;
    *) echo "" ;;
  esac
}

htpasswd_pkg() {
  case "$PKG" in
    apt) echo "apache2-utils" ;;
    dnf|yum) echo "httpd-tools" ;;
    pacman) echo "apache" ;;
    zypper) echo "apache2-utils" ;;
    *) echo "" ;;
  esac
}

server_pkg() {
  # server_pkg apache|nginx -> package name for this system
  case "$PKG:$1" in
    apt:apache) echo "apache2" ;;
    dnf:apache|yum:apache|zypper:apache) echo "httpd" ;;
    pacman:apache) echo "apache" ;;
    brew:apache) echo "httpd" ;;
    brew:nginx) echo "nginx" ;;
    *:nginx) echo "nginx" ;;
    *) echo "$1" ;;
  esac
}

pkg_installed() {
  p="$1"
  case "$PKG" in
    apt) dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" ;;
    dnf|yum|zypper) rpm -q "$p" >/dev/null 2>&1 ;;
    pacman) pacman -Q "$p" >/dev/null 2>&1 ;;
    brew) brew list --versions "$p" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

pkg_version() {
  p="$1"
  case "$PKG" in
    apt) dpkg-query -W -f='${Version}' "$p" 2>/dev/null ;;
    dnf|yum|zypper) rpm -q --qf '%{VERSION}-%{RELEASE}' "$p" 2>/dev/null ;;
    pacman) pacman -Q "$p" 2>/dev/null | awk '{print $2}' ;;
    brew) brew list --versions "$p" 2>/dev/null | awk '{print $2}' ;;
    *) echo "" ;;
  esac
}

pkg_newer_version() {
  # Prints the newer stable version (or "newer") and returns 0 when an upgrade is available.
  p="$1"
  case "$PKG" in
    apt)
      inst="$(pkg_version "$p")"
      [ -n "$inst" ] || return 1
      cand="$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/{print $2; exit}')"
      [ -n "$cand" ] && [ "$cand" != "(none)" ] || return 1
      if dpkg --compare-versions "$cand" gt "$inst" 2>/dev/null; then
        echo "$cand"; return 0
      fi
      return 1
      ;;
    dnf|yum)
      "$PKG" -q check-update "$p" >/dev/null 2>&1
      if [ $? -eq 100 ]; then echo "newer"; return 0; fi
      return 1
      ;;
    pacman)
      out="$(pacman -Qu "$p" 2>/dev/null)" || return 1
      [ -n "$out" ] || return 1
      echo "$out" | awk '{print $4}' | head -n 1 | grep . || echo "newer"
      return 0
      ;;
    zypper)
      if zypper --non-interactive --quiet list-updates 2>/dev/null | grep -q "| $p "; then
        echo "newer"; return 0
      fi
      return 1
      ;;
    brew)
      if brew outdated 2>/dev/null | awk '{print $1}' | grep -qx "$p"; then
        echo "newer"; return 0
      fi
      return 1
      ;;
    *) return 1 ;;
  esac
}

pkg_install() {
  p="$1"
  case "$PKG" in
    apt)
      as_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq
      as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$p"
      ;;
    dnf) as_root dnf install -y "$p" ;;
    yum) as_root yum install -y "$p" ;;
    pacman) as_root pacman -S --needed --noconfirm "$p" ;;
    zypper) as_root zypper --non-interactive install "$p" ;;
    brew) brew install "$p" ;;
    *) return 1 ;;
  esac
}

pkg_upgrade() {
  p="$1"
  case "$PKG" in
    apt) as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade "$p" ;;
    dnf) as_root dnf upgrade -y "$p" ;;
    yum) as_root yum upgrade -y "$p" ;;
    pacman) as_root pacman -S --noconfirm "$p" ;;
    zypper) as_root zypper --non-interactive update "$p" ;;
    brew) brew upgrade "$p" ;;
    *) return 1 ;;
  esac
}

# ----------------------------------------------------------- web server helpers
have_apache() {
  if [ "$OS" = "macos" ]; then
    [ -x /usr/sbin/httpd ] && return 0
  fi
  command -v apache2 >/dev/null 2>&1 && return 0
  command -v httpd >/dev/null 2>&1 && return 0
  [ -x /usr/sbin/apache2 ] && return 0
  [ -x /usr/sbin/httpd ] && return 0
  return 1
}

have_nginx() {
  command -v nginx >/dev/null 2>&1
}

service_for() {
  case "$PKG:$1" in
    apt:apache) echo "apache2" ;;
    brew:apache) echo "httpd" ;;
    *:apache) echo "httpd" ;;
    *:nginx) echo "nginx" ;;
  esac
}

detect_webroot() {
  srv="$1"
  if [ -n "$WEBROOT_OVERRIDE" ]; then echo "$WEBROOT_OVERRIDE"; return; fi
  if [ "$OS" = "macos" ]; then
    if [ "$srv" = "nginx" ]; then
      for d in /opt/homebrew/var/www /usr/local/var/www; do
        [ -d "$d" ] && { echo "$d"; return; }
      done
      if [ -d /opt/homebrew ]; then echo /opt/homebrew/var/www; else echo /usr/local/var/www; fi
    else
      echo "/Library/WebServer/Documents"
    fi
    return
  fi
  if [ "$srv" = "nginx" ]; then
    case "$DISTRO_ID" in
      arch|manjaro|fedora|rhel|centos|rocky|almalinux) echo "/usr/share/nginx/html" ;;
      opensuse*|sles) echo "/srv/www/htdocs" ;;
      *) if [ -d /var/www/html ]; then echo "/var/www/html"; elif [ -d /usr/share/nginx/html ]; then echo "/usr/share/nginx/html"; else echo "/var/www/html"; fi ;;
    esac
  else
    case "$DISTRO_ID" in
      arch|manjaro) echo "/srv/http" ;;
      opensuse*|sles) echo "/srv/www/htdocs" ;;
      *) echo "/var/www/html" ;;
    esac
  fi
}

# ------------------------------------------------------------------- checks
check_git() {
  step "Checking Git"
  if command -v git >/dev/null 2>&1 && git --version >/dev/null 2>&1; then
    ok "Git is installed: $(git --version)"
    if [ "$PKG" = "none" ] || ! pkg_installed git; then
      if [ "$OS" = "macos" ]; then
        printf 'macOS provides Git through the Command Line Tools; it is updated with macOS, so no separate upgrade is offered here.\n'
      else
        printf 'Git was installed outside the detected package manager, so a newer version cannot be checked automatically.\n'
      fi
      return 0
    fi
    if newer="$(pkg_newer_version git)"; then
      printf 'A newer stable Git is available: %s (installed: %s).\n' "$newer" "$(pkg_version git)"
      if ask_yes_no "Would you like to upgrade Git? This is optional." N; then
        if pkg_upgrade git; then ok "Git upgraded: $(git --version)"; else warn "Git upgrade failed; continuing with the installed version."; fi
      else
        printf 'Keeping the installed Git version.\n'
      fi
    else
      ok "Git is at the latest stable version available from your package manager."
    fi
    return 0
  fi

  printf 'Git is not installed. It is required to download %s from GitHub.\n' "$APP_NAME"
  if [ "$PKG" = "none" ]; then
    fail "No supported package manager (apt, dnf, yum, pacman, zypper, Homebrew) was found. Install Git manually, then rerun this installer."
    exit 1
  fi
  if ask_yes_no "Would you like to install the latest stable Git now?" Y; then
    if ! pkg_install git; then fail "Git installation failed. Install Git and rerun this installer."; exit 1; fi
    if [ "$DRY_RUN" != 1 ] && { ! command -v git >/dev/null 2>&1 || ! git --version >/dev/null 2>&1; }; then
      fail "Git was installed but is not available on PATH yet. Open a new terminal and rerun this installer."
      exit 1
    fi
    ok "Git installed."
  else
    fail "Git is required to continue. Install Git and rerun this installer."
    exit 1
  fi
}

SERVER=""
check_server() {
  step "Checking web server"
  printf '%s is a PHP app: it needs a web server (Apache recommended) with PHP support to serve it.\n' "$APP_NAME"
  printf 'It does not need Node.js or a database.\n'

  if [ -n "$SERVER_OVERRIDE" ]; then
    SERVER="$SERVER_OVERRIDE"
    if [ "$SERVER" = "apache" ] && ! have_apache; then
      printf 'Apache was requested but is not installed.\n'
      if [ "$PKG" = "none" ]; then fail "No supported package manager found; install Apache manually and rerun."; exit 1; fi
      if ask_yes_no "Apache is required to serve the dashboard. Would you like to install the latest stable Apache httpd now?" Y; then
        pkg_install "$(server_pkg apache)" || { fail "Apache installation failed."; exit 1; }
        if [ "$DRY_RUN" != 1 ] && ! have_apache; then fail "Apache was installed but was not found on PATH. Open a new terminal and rerun."; exit 1; fi
        ok "Apache installed."
        start_new_server apache
      else
        fail "A web server is required. Install Apache and rerun this installer."; exit 1
      fi
    elif [ "$SERVER" = "nginx" ] && ! have_nginx; then
      printf 'Nginx was requested but is not installed.\n'
      if [ "$PKG" = "none" ]; then fail "No supported package manager found; install Nginx manually and rerun."; exit 1; fi
      if ask_yes_no "Nginx is required to serve the dashboard. Would you like to install the latest stable Nginx now?" Y; then
        pkg_install nginx || { fail "Nginx installation failed."; exit 1; }
        if [ "$DRY_RUN" != 1 ] && ! have_nginx; then fail "Nginx was installed but was not found on PATH. Open a new terminal and rerun."; exit 1; fi
        ok "Nginx installed."
        start_new_server nginx
      else
        fail "A web server is required. Install Nginx and rerun this installer."; exit 1
      fi
    fi
  else
    if have_apache; then
      SERVER="apache"
    elif have_nginx; then
      SERVER="nginx"
    else
      printf 'No web server (Apache or Nginx) was found. %s needs one to be reachable in a browser.\n' "$APP_NAME"
      if [ "$PKG" = "none" ]; then
        fail "No supported package manager was found. Install Apache or Nginx manually and rerun this installer."
        exit 1
      fi
      if ask_yes_no "Would you like to install the latest stable Apache web server now? (Recommended for PHP)" Y; then
        pkg_install "$(server_pkg apache)" || { fail "Apache installation failed."; exit 1; }
        if [ "$DRY_RUN" != 1 ] && ! have_apache; then fail "Apache was installed but was not found on PATH. Open a new terminal and rerun."; exit 1; fi
        ok "Apache installed."
        SERVER="apache"
        start_new_server apache
      elif have_nginx; then
        SERVER="nginx"
      else
        fail "A web server is required to host $APP_NAME. Install Apache or Nginx and rerun this installer."
        exit 1
      fi
    fi
  fi

  ok "Using web server: $SERVER"

  # Check for a newer stable version (skip macOS built-in Apache, which ships with the OS).
  if [ "$OS" = "macos" ] && [ "$SERVER" = "apache" ] && [ "$PKG" != "brew" ]; then
    printf 'Apache on macOS is the built-in server (/usr/sbin/httpd); it is updated with macOS, so no separate upgrade is checked.\n'
    return 0
  fi
  spkg="$(server_pkg "$SERVER")"
  if [ "$PKG" = "none" ] || ! pkg_installed "$spkg"; then
    printf 'Could not check for a newer %s through the package manager (installed outside it); keeping it as is.\n' "$SERVER"
    return 0
  fi
  if newer="$(pkg_newer_version "$spkg")"; then
    printf 'A newer stable %s is available: %s (installed: %s).\n' "$SERVER" "$newer" "$(pkg_version "$spkg")"
    if ask_yes_no "Would you like to upgrade $SERVER? This is optional." N; then
      if pkg_upgrade "$spkg"; then ok "$SERVER upgraded."; else warn "$SERVER upgrade failed; continuing with the installed version."; fi
    else
      printf 'Keeping the installed %s version.\n' "$SERVER"
    fi
  else
    ok "$SERVER is up to date with the latest stable version available from your package manager."
  fi
}

start_new_server() {
  srv="$1"
  if [ "$OS" = "linux" ] && command -v systemctl >/dev/null 2>&1; then
    svc="$(service_for "$srv")"
    if ask_yes_no "Would you like to start $srv now and enable it at boot?" Y; then
      as_root systemctl enable --now "$svc" || warn "Could not start $svc automatically; start it manually when ready."
    fi
  fi
}

# ---------------------------------------------------------------- PHP checks
php_latest_stable() {
  # Latest stable PHP from php.net's end-of-life feed (no auth, plain HTTPS).
  local raw
  if command -v curl >/dev/null 2>&1; then
    raw="$(curl -fsS --max-time 10 https://endoflife.date/api/php.json 2>/dev/null)"
  elif command -v wget >/dev/null 2>&1; then
    raw="$(wget -qO- --timeout=10 https://endoflife.date/api/php.json 2>/dev/null)"
  else
    raw=""
  fi
  printf '%s' "$raw" | grep -o '"latest":"[0-9][0-9.]*"' | head -n 1 | cut -d'"' -f4
}

php_version_ge() {
  # php_version_ge CURRENT REQUIRED
  php -r 'exit(version_compare($argv[1], $argv[2], ">=") ? 0 : 1);' "$1" "$2" 2>/dev/null
}

install_php_stack() {
  cli="$(php_cli_pkg)"
  web="$(php_web_pkg "$SERVER")"
  if [ "$PKG" = "none" ] || [ -z "$cli" ]; then
    fail "No supported package manager was found. Install PHP 8.0+ manually (with shell_exec) and rerun this installer."
    return 1
  fi
  printf 'Installing PHP using the latest stable version available from your package manager (%s)...\n' "$PKG"
  pkg_install "$cli" || return 1
  if [ -n "$web" ] && [ "$web" != "$cli" ]; then
    pkg_install "$web" || return 1
  fi
  if [ "$DRY_RUN" != 1 ]; then
    if ! command -v php >/dev/null 2>&1; then
      return 1
    fi
    if [ "$SERVER" = "apache" ] && [ "$PKG" = "apt" ] && command -v a2enmod >/dev/null 2>&1; then
      mm="$(php -r 'echo PHP_MAJOR_VERSION . "." . PHP_MINOR_VERSION;' 2>/dev/null)"
      if [ -n "$mm" ]; then
        as_root a2enmod "php$mm" >/dev/null 2>&1 || true
        as_root systemctl reload apache2 >/dev/null 2>&1 || as_root apache2ctl graceful >/dev/null 2>&1 || true
        ok "Enabled the Apache PHP module (php$mm)."
      fi
    fi
  fi
  return 0
}

check_apache_php_module() {
  [ "$SERVER" = "apache" ] || return 0
  if [ "$PKG" != "apt" ]; then
    if [ "$OS" = "linux" ]; then
      printf 'Make sure Apache is configured to execute PHP (distribution-specific) so stats.php runs instead of showing its source.\n'
    fi
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would check that Apache loads a PHP module and enable it with a2enmod if needed\n'
    return 0
  fi
  if command -v apache2ctl >/dev/null 2>&1 && apache2ctl -M 2>/dev/null | grep -qi 'php.*_module'; then
    ok "Apache PHP module is enabled."
    return 0
  fi
  printf 'Apache is not loading a PHP module, so stats.php would be served as plain text instead of running.\n'
  modpkg="$(php_web_pkg apache)"
  if ! pkg_installed "$modpkg"; then
    if [ "$PKG" = "none" ] || ! ask_yes_no "Would you like to install latest stable $modpkg so Apache can execute PHP?" Y; then
      warn "Skipping Apache PHP module; stats.php will not run until it is installed and enabled."
      return 0
    fi
    pkg_install "$modpkg" || { warn "Could not install $modpkg."; return 0; }
  fi
  mm="$(php -r 'echo PHP_MAJOR_VERSION . "." . PHP_MINOR_VERSION;' 2>/dev/null)"
  if [ -n "$mm" ] && command -v a2enmod >/dev/null 2>&1; then
    as_root a2enmod "php$mm" >/dev/null 2>&1 || warn "Could not enable the php$mm module automatically; run: sudo a2enmod php$mm"
    as_root systemctl reload apache2 >/dev/null 2>&1 || as_root apache2ctl graceful >/dev/null 2>&1 || true
  fi
  if command -v apache2ctl >/dev/null 2>&1 && apache2ctl -M 2>/dev/null | grep -qi 'php.*_module'; then
    ok "Apache PHP module is enabled."
  else
    warn "Apache still does not report a PHP module; restart Apache or enable it manually."
  fi
}

check_php() {
  step "Checking PHP"
  printf 'PHP 8.0 or newer with shell_exec enabled is required: stats.php is the collector the dashboard polls.\n'

  have_php=0
  if command -v php >/dev/null 2>&1; then
    cur="$(php -r 'echo PHP_VERSION;' 2>/dev/null | head -n 1)"
    if [ -n "$cur" ] && php_version_ge "$cur" "$MIN_PHP"; then
      ok "PHP is installed: $cur"
      have_php=1
    else
      warn "PHP is installed but version ${cur:-unknown} is older than the required $MIN_PHP."
    fi
  else
    printf 'PHP is not installed. It is the language stats.php runs on; without it the dashboard cannot collect any stats.\n'
  fi

  if [ "$have_php" = 0 ]; then
    if [ "$PKG" = "none" ]; then
      fail "No supported package manager was found. Install PHP 8.0+ with shell_exec and rerun this installer."
      exit 1
    fi
    if ask_yes_no "Would you like to install the latest stable PHP now?" Y; then
      if ! install_php_stack; then
        fail "PHP installation failed. Install PHP 8.0+ with shell_exec and rerun this installer."
        exit 1
      fi
      if [ "$DRY_RUN" != 1 ]; then
        cur="$(php -r 'echo PHP_VERSION;' 2>/dev/null | head -n 1)"
        if [ -n "$cur" ] && php_version_ge "$cur" "$MIN_PHP"; then
          ok "PHP installed: $cur"
          have_php=1
        else
          fail "PHP was installed but is still older than $MIN_PHP or not on PATH. Install PHP 8.0+ and rerun."
          exit 1
        fi
      else
        ok "PHP would be installed now."
      fi
    else
      fail "PHP 8.0+ is required to run this app. Install PHP and rerun this installer."
      exit 1
    fi
  fi

  if [ "$have_php" = 1 ]; then
    se="$(php -r 'echo function_exists("shell_exec") ? "1" : "0";' 2>/dev/null)"
    if [ "$se" != "1" ]; then
      warn "shell_exec appears to be disabled in PHP. stats.php needs it; remove it from disable_functions in php.ini."
    else
      ok "PHP shell_exec is available."
    fi
  fi

  check_apache_php_module

  if [ "$SERVER" = "nginx" ]; then
    warn "Nginx does not run PHP by itself: make sure PHP-FPM is running and .php requests use fastcgi_pass, or stats.php will be served as source."
  fi

  # Latest stable PHP check.
  if [ "$PKG" = "none" ] || [ "$DRY_RUN" = 1 ] && ! command -v php >/dev/null 2>&1; then
    return 0
  fi
  if [ "$OS" = "macos" ]; then
    printf 'PHP on macOS via Homebrew updates with brew; check with: brew outdated php\n'
    return 0
  fi
  cli_pkg="$(php_cli_pkg)"
  if [ -z "$cli_pkg" ] || ! pkg_installed "$cli_pkg"; then
    printf 'PHP was installed outside the detected package manager, so a newer version cannot be checked automatically.\n'
    return 0
  fi
  cur="$(php -r 'echo PHP_VERSION;' 2>/dev/null | head -n 1)"
  latest_net="$(php_latest_stable)"
  if newer="$(pkg_newer_version "$cli_pkg")"; then
    printf 'A newer stable PHP is available from your package manager: %s (installed: %s).\n' "$newer" "$(pkg_version "$cli_pkg")"
    [ -n "$latest_net" ] && printf 'Latest stable release listed by php.net: %s.\n' "$latest_net"
    if ask_yes_no "Would you like to upgrade PHP? This is optional." N; then
      if pkg_upgrade "$cli_pkg"; then ok "PHP upgraded."; else warn "PHP upgrade failed; continuing with the installed version."; fi
    else
      printf 'Keeping the installed PHP version.\n'
    fi
  else
    ok "PHP is at the latest stable version available from your package manager."
    if [ -n "$latest_net" ] && [ -n "$cur" ] && ! php_version_ge "$cur" "$latest_net"; then
      printf 'Note: php.net lists %s as the latest stable release; your distribution package is %s. Upgrading to %s would require a newer package repository than your OS provides.\n' "$latest_net" "$cur" "$latest_net"
    fi
  fi
}

check_tools() {
  step "Checking Linux data-collection tools"
  if [ "$OS" != "linux" ]; then
    warn "Skipping Linux tool checks: Server Stats reads Linux sources (/proc, dpkg/apt, systemd). On macOS most stats will be empty."
    return 0
  fi
  printf 'stats.php reads /proc and runs read-only commands. Missing tools only blank out their panels; installing them enables those panels.\n'

  handled=" "
  for spec in \
    "df:coreutils:disk and filesystem usage" \
    "ps:procps:process list and top processes" \
    "ip:iproute2:network interfaces, addresses and throughput" \
    "lscpu:util-linux:CPU model and topology" \
    "lsblk:util-linux:disk and partition inventory" \
    "lspci:pciutils:PCI devices and GPU detection" \
    "lsusb:usbutils:USB device inventory"
  do
    cmd="${spec%%:*}"
    rest="${spec#*:}"
    pkg="${rest%%:*}"
    why="${rest#*:}"
    if command -v "$cmd" >/dev/null 2>&1; then
      ok "$cmd is installed."
      continue
    fi
    printf '%s is missing. It is needed for %s.\n' "$cmd" "$why"
    case "$handled" in
      *" $pkg "*) continue ;;
    esac
    if [ "$PKG" = "none" ]; then
      warn "No supported package manager found; install $pkg manually to enable those panels."
      handled="$handled$pkg "
      continue
    fi
    if ask_yes_no "Would you like to install latest stable $pkg (provides $cmd) now?" Y; then
      if pkg_install "$pkg"; then ok "$pkg installed."; else warn "Could not install $pkg; some panels may stay empty."; fi
    else
      warn "Keeping $cmd missing; panels that depend on it will be empty."
    fi
    handled="$handled$pkg "
  done

  if command -v hostnamectl >/dev/null 2>&1; then
    ok "hostnamectl is installed (host name, OS and virtualization)."
  else
    warn "hostnamectl is missing (provided by systemd); host/OS details fall back to basic files."
  fi

  case "$DISTRO_ID" in
    debian|ubuntu|linuxmint|pop|raspbian)
      if command -v dpkg-query >/dev/null 2>&1 && command -v apt >/dev/null 2>&1; then
        ok "dpkg-query and apt are installed (package inventory)."
      else
        warn "dpkg-query/apt are missing; the installed packages panel will be empty on this Debian-family system."
      fi
      ;;
    *)
      printf 'Package inventory uses dpkg-query and apt (Debian/Ubuntu); this %s system will show an empty package list.\n' "$DISTRO_ID"
      ;;
  esac

  if command -v dmidecode >/dev/null 2>&1; then
    ok "dmidecode is installed (optional memory-module details)."
  else
    printf 'dmidecode is not installed (optional: only used for memory-module details when readable as root).\n'
  fi
}

# ------------------------------------------------------------------- deploy
install_app() {
  step "Downloading the latest $APP_NAME from GitHub"
  tmp="$(mktemp -d 2>/dev/null || mktemp -d -t server-stats-install)"
  trap 'rm -rf "$tmp"' EXIT

  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would run: git clone --depth 1 %s %s/Server-Stats\n' "$REPO_URL" "$tmp"
    printf '  [dry-run] would read VERSION from the clone\n'
    version="(latest from GitHub)"
  else
    if ! git clone --depth 1 "$REPO_URL" "$tmp/Server-Stats"; then
      fail "Could not download $APP_NAME from $REPO_URL. Check your internet connection and try again."
      exit 1
    fi
    version="(unknown)"
    if [ -f "$tmp/Server-Stats/VERSION" ]; then
      version="$(tr -d '\r\n' < "$tmp/Server-Stats/VERSION")"
    fi
  fi

  webroot="$(detect_webroot "$SERVER")"
  target="${webroot%/}/$APP_SLUG"

  step "Installing $APP_NAME $version into $target"
  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would create %s and copy the app files there (without .git/.vs)\n' "$target"
    return 0
  fi
  as_root mkdir -p "$target" || { fail "Could not create $target."; exit 1; }
  if command -v rsync >/dev/null 2>&1; then
    as_root rsync -a --delete --exclude '.git' --exclude '.vs' "$tmp/Server-Stats/" "$target/" || { fail "Could not copy the app files into $target."; exit 1; }
  else
    as_root rm -rf "$target" && as_root mkdir -p "$target" || { fail "Could not prepare $target."; exit 1; }
    ( cd "$tmp/Server-Stats" && tar --exclude='.git' --exclude='.vs' -cf - . ) | as_root tar -xf - -C "$target" || { fail "Could not copy the app files into $target."; exit 1; }
  fi
  as_root chmod -R a+rX "$target" || true

  # Confirm what actually landed in the web directory.
  if [ -f "$target/VERSION" ]; then
    version="$(tr -d '\r\n' < "$target/VERSION")"
  fi
  if command -v php >/dev/null 2>&1; then
    if ! php -l "$target/stats.php" >/dev/null 2>&1; then
      warn "PHP could not parse $target/stats.php; check the PHP version and file permissions."
    fi
  fi
  ok "Installed $APP_NAME $version into $target"
  INSTALLED_VERSION="$version"
}

# --------------------------------------------------------------------- auth
gen_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 2>/dev/null | tr -dc 'A-Za-z0-9' | cut -c1-20
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 20
  fi
}

read_password_twice() {
  p1=""; p2=""
  if [ -t 0 ]; then
    printf 'Password for %s (input hidden): ' "$1" >&2
    IFS= read -r -s p1 || p1=""
    printf '\n' >&2
    printf 'Repeat password: ' >&2
    IFS= read -r -s p2 || p2=""
    printf '\n' >&2
  fi
  if [ -z "$p1" ] || [ "$p1" != "$p2" ]; then
    return 1
  fi
  CHOSEN_PASS="$p1"
  return 0
}

setup_auth() {
  target="$1"
  step "Protecting the dashboard (HTTP Basic Auth)"
  printf 'The dashboard exposes hostnames, addresses, packages and hardware. Authentication is strongly recommended.\n'

  if [ "$OS" != "linux" ]; then
    printf 'On macOS, configure HTTP Basic Auth in the Apache config manually; skipping password-file setup.\n'
    return 0
  fi
  if [ "$SERVER" != "apache" ]; then
    warn "The included .htaccess is only read by Apache. Configure equivalent auth_basic rules for $SERVER manually."
    return 0
  fi

  if [ "$NO_AUTH" = 1 ]; then
    warn "Skipping authentication (--no-auth); the dashboard will be readable by anyone who can reach it."
    if [ "$DRY_RUN" = 1 ]; then
      printf '  [dry-run] would remove %s/.htaccess\n' "$target"
    else
      as_root rm -f "$target/.htaccess"
    fi
    return 0
  fi

  if ! ask_yes_no "Protect the dashboard with HTTP Basic Auth? (recommended)" Y; then
    warn "Continuing without authentication; the dashboard will be readable by anyone who can reach it."
    if [ "$DRY_RUN" = 1 ]; then
      printf '  [dry-run] would remove %s/.htaccess\n' "$target"
    else
      as_root rm -f "$target/.htaccess"
    fi
    return 0
  fi

  # htpasswd is needed to create the password file.
  if ! command -v htpasswd >/dev/null 2>&1; then
    hpkg="$(htpasswd_pkg)"
    printf 'htpasswd is not installed. It is needed to create the password file (.htaccess AuthUserFile).\n'
    if [ -n "$hpkg" ] && [ "$PKG" != "none" ] && ask_yes_no "Would you like to install latest stable $hpkg (provides htpasswd) now?" Y; then
      pkg_install "$hpkg" || warn "Could not install $hpkg."
    fi
  fi

  case "$PKG" in
    dnf|yum) authfile="/etc/httpd/.htpasswd-server-stats" ;;
    *) authfile="/etc/apache2/.htpasswd-server-stats" ;;
  esac
  authuser="statsadmin"

  if [ "$DRY_RUN" = 1 ]; then
    printf '  [dry-run] would create/keep password file %s for user %s\n' "$authfile" "$authuser"
    printf '  [dry-run] would point %s/.htaccess at %s and set its permissions to 640\n' "$target" "$authfile"
    AUTH_FILE="$authfile"; AUTH_USER="$authuser"
    return 0
  fi

  if ! command -v htpasswd >/dev/null 2>&1; then
    warn "htpasswd is still unavailable; removing .htaccess so the dashboard loads without auth. Configure authentication manually."
    as_root rm -f "$target/.htaccess"
    return 0
  fi

  if [ -f "$authfile" ]; then
    printf 'Password file %s already exists.\n' "$authfile"
    if ask_yes_no "Keep the existing users and passwords?" Y; then
      printf 'Keeping %s.\n' "$authfile"
    else
      if [ "$ASSUME_YES" = 1 ]; then
        AUTH_USER="statsadmin"
        GENERATED_PASS="$(gen_password)"
        [ -n "$GENERATED_PASS" ] || GENERATED_PASS="$(date +%s | sha256sum | cut -c1-20)"
        printf '%s\n' "$GENERATED_PASS" | as_root htpasswd -i -B -c "$authfile" "$AUTH_USER" || { warn "Could not rewrite $authfile; keeping the old file."; }
      else
        IFS= read -r -p "Username [$authuser]: " in_user || in_user=""
        [ -n "$in_user" ] && authuser="$in_user"
        if read_password_twice "$authuser"; then
          printf '%s\n' "$CHOSEN_PASS" | as_root htpasswd -i -B -c "$authfile" "$authuser" || warn "Could not write $authfile."
        else
          warn "Passwords did not match or were empty; keeping the existing password file."
        fi
      fi
    fi
  else
    if [ "$ASSUME_YES" = 1 ]; then
      AUTH_USER="statsadmin"
      GENERATED_PASS="$(gen_password)"
      [ -n "$GENERATED_PASS" ] || GENERATED_PASS="$(date +%s | sha256sum | cut -c1-20)"
      printf 'Creating password file %s for user %s with a generated password.\n' "$authfile" "$AUTH_USER"
      if ! printf '%s\n' "$GENERATED_PASS" | as_root htpasswd -i -B -c "$authfile" "$AUTH_USER"; then
        warn "Could not create $authfile; removing .htaccess so the dashboard loads. Configure authentication manually."
        as_root rm -f "$target/.htaccess"
        return 0
      fi
    else
      IFS= read -r -p "Choose a username [$authuser]: " in_user || in_user=""
      [ -n "$in_user" ] && authuser="$in_user"
      if read_password_twice "$authuser"; then
        if ! printf '%s\n' "$CHOSEN_PASS" | as_root htpasswd -i -B -c "$authfile" "$authuser"; then
          warn "Could not create $authfile; removing .htaccess so the dashboard loads. Configure authentication manually."
          as_root rm -f "$target/.htaccess"
          return 0
        fi
      else
        warn "No usable password was entered; removing .htaccess so the dashboard loads. Configure authentication manually."
        as_root rm -f "$target/.htaccess"
        return 0
      fi
    fi
  fi

  # Keep the password file readable by the web server but not by the world.
  grp="root"
  if getent group www-data >/dev/null 2>&1; then grp="www-data"; elif getent group apache >/dev/null 2>&1; then grp="apache"; fi
  as_root chown "root:$grp" "$authfile" 2>/dev/null || as_root chown root:root "$authfile" 2>/dev/null || true
  as_root chmod 640 "$authfile" 2>/dev/null || true

  # Point the deployed .htaccess at the real password file.
  if [ -f "$target/.htaccess" ]; then
    as_root sed -i "s|^AuthUserFile .*|AuthUserFile $authfile|" "$target/.htaccess" || warn "Could not update AuthUserFile in $target/.htaccess."
    ok "HTTP Basic Auth enabled using $authfile (user: $authuser)."
    AUTH_FILE="$authfile"; AUTH_USER="$authuser"
    printf 'Make sure Apache allows .htaccess overrides (AllowOverride All) for the web root, then reload Apache.\n'
  else
    warn "No .htaccess was found in $target; create one or configure auth manually."
  fi
}

finish() {
  svc_note=""
  if [ "$OS" = "linux" ]; then
    svc_note="If the page does not load, make sure $SERVER is running (for example: sudo systemctl start $(service_for "$SERVER")) and that PHP is enabled for it."
  else
    if [ "$SERVER" = "apache" ]; then
      svc_note="If the page does not load, start Apache (for example: sudo apachectl start) and ensure PHP is configured."
    else
      svc_note="If the page does not load, make sure Nginx is running (for example: brew services start nginx) and PHP-FPM is wired up."
    fi
  fi
  webroot="$(detect_webroot "$SERVER")"
  printf '\n'
  if [ "$DRY_RUN" = 1 ]; then
    ok "Dry run complete - no changes were made."
  else
    ok "=================================================="
    ok " $APP_NAME installation is complete!"
    ok "=================================================="
  fi
  printf ' Version : %s\n' "${INSTALLED_VERSION:-$version}"
  printf ' Folder  : %s/%s\n' "${webroot%/}" "$APP_SLUG"
  printf ' Web URL : http://localhost/%s/\n' "$APP_SLUG"
  printf ' Help    : http://localhost/%s/help.html\n' "$APP_SLUG"
  printf ' Android : http://localhost/%s/server-stats.apk\n' "$APP_SLUG"
  if [ -n "${AUTH_USER:-}" ] && [ -n "${AUTH_FILE:-}" ]; then
    printf ' Auth    : HTTP Basic Auth user "%s" (password file: %s)\n' "$AUTH_USER" "$AUTH_FILE"
    if [ -n "${GENERATED_PASS:-}" ]; then
      printf ' Password: %s   (generated once; save it now, change with: htpasswd %s %s)\n' "$GENERATED_PASS" "$AUTH_FILE" "$AUTH_USER"
    fi
  elif [ "$OS" = "linux" ] && [ "$SERVER" = "apache" ]; then
    printf ' Auth    : not configured by this install\n'
  fi
  printf ' PHP     : %s\n' "$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo 'not installed')"
  printf ' %s\n' "$svc_note"
  printf ' Re-run this installer to update the local copy; or use git pull in the installed folder.\n'
}

# ---------------------------------------------------------------------- main
if [ "$OS" = "macos" ]; then
  warn "Server Stats collects Linux-only data (/proc, df, dpkg/apt, systemd)."
  printf 'On macOS the files can be installed for preview, but most dashboard panels will be empty.\n'
  if ! ask_yes_no "Continue anyway?" N; then
    printf 'Install this app on a Linux server instead (Ubuntu 24.04 with Apache 2.4 and PHP 8+ is tested).\n'
    exit 1
  fi
fi

printf '%s installer (%s)\n' "$APP_NAME" "$OS$([ "$OS" = linux ] && printf ' / %s' "$DISTRO_ID")"
printf 'Package manager: %s%s\n' "$PKG" "$([ "$DRY_RUN" = 1 ] && printf '  (dry run)')"

check_git
check_server
check_php
check_tools
install_app
setup_auth "$(detect_webroot "$SERVER")/$APP_SLUG"
finish
