<?php
/**
 * radius.center server-stats collector.
 * GET ?section=live|inventory|all  ->  JSON snapshot used by server-stats.html
 * GET ?refresh=1                   ->  bypass cached package/hardware data
 */
declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store, max-age=0');
header('X-Content-Type-Options: nosniff');

@ini_set('display_errors', '0');
@set_time_limit(30);

$versionFile = __DIR__ . '/VERSION';
$appVersion = is_readable($versionFile) ? trim((string)file_get_contents($versionFile)) : '1.1.0';
if (!preg_match('/^\d+\.\d+\.\d+$/', $appVersion)) {
    $appVersion = '1.1.0';
}
define('APP_VERSION', $appVersion);
const TTL_PACKAGES = 600;
const TTL_HARDWARE = 3600;
const TTL_OSUPDATE = 21600;

$cacheDir = rtrim(sys_get_temp_dir(), '/\\') . '/radius-stats-' . APP_VERSION;
$noCache = getenv('STATS_NO_CACHE') === '1';
$force = !empty($_GET['refresh']) || getenv('STATS_REFRESH') === '1';
$section = (string)($_GET['section'] ?? (getenv('STATS_SECTION') ?: 'all'));

function sh(string $cmd): ?string
{
    if (!function_exists('shell_exec')) {
        return null;
    }
    $out = @shell_exec('LC_ALL=C ' . $cmd . ' 2>/dev/null');
    if (!is_string($out)) {
        return null;
    }
    return rtrim($out, "\r\n");
}

function shLines(string $cmd): array
{
    $out = sh($cmd);
    if ($out === null || $out === '') {
        return [];
    }
    $lines = preg_split('/\R/', $out);
    return $lines === false ? [] : $lines;
}

function readText(string $path): ?string
{
    $s = @file_get_contents($path);
    return $s === false ? null : $s;
}

function cacheFile(string $key): string
{
    global $cacheDir;
    return $cacheDir . '/' . preg_replace('/[^a-z0-9_-]/i', '', $key) . '.json';
}

function cacheGet(string $key, int $ttl): ?array
{
    global $noCache;
    if ($noCache) {
        return null;
    }
    $raw = @file_get_contents(cacheFile($key));
    if ($raw === false) {
        return null;
    }
    $j = json_decode($raw, true);
    if (!is_array($j) || !isset($j['ts'], $j['data']) || !is_array($j['data'])) {
        return null;
    }
    if (time() - (int)$j['ts'] > $ttl) {
        return null;
    }
    return $j['data'];
}

function cachePut(string $key, array $data): void
{
    global $cacheDir, $noCache;
    if ($noCache || !is_dir($cacheDir)) {
        return;
    }
    $file = cacheFile($key);
    $tmp = $file . '.' . getmypid() . '.tmp';
    $json = json_encode(['ts' => time(), 'data' => $data], JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
    if ($json === false) {
        return;
    }
    if (@file_put_contents($tmp, $json, LOCK_EX) !== false) {
        @rename($tmp, $file);
    }
}

function cached(string $key, int $ttl, callable $fn): array
{
    global $force;
    if (!$force) {
        $hit = cacheGet($key, $ttl);
        if ($hit !== null) {
            return $hit;
        }
    }
    $data = $fn();
    cachePut($key, $data);
    return $data;
}

function currentUser(): string
{
    if (function_exists('posix_getpwuid') && function_exists('posix_geteuid')) {
        $pw = @posix_getpwuid(posix_geteuid());
        if (is_array($pw) && isset($pw['name'])) {
            return $pw['name'];
        }
    }
    $id = sh('id -un');
    return $id === null || $id === '' ? 'unknown' : $id;
}

function parseOsRelease(): array
{
    $raw = readText('/etc/os-release') ?? '';
    $out = [];
    foreach (preg_split('/\R/', $raw) ?: [] as $line) {
        if (preg_match('/^([A-Z0-9_]+)=(.*)$/', $line, $m)) {
            $v = trim($m[2]);
            if (strlen($v) >= 2 && ($v[0] === '"' || $v[0] === "'") && substr($v, -1) === $v[0]) {
                $v = substr($v, 1, -1);
            }
            $out[$m[1]] = $v;
        }
    }
    return $out;
}

function collectCpuStatic(): array
{
    return cached('cpu-static', TTL_HARDWARE, function (): array {
        $json = json_decode(sh('lscpu -J') ?? '', true);
        $fields = [];
        foreach (($json['lscpu'] ?? []) as $row) {
            $key = rtrim(trim((string)($row['field'] ?? '')), ':');
            if ($key !== '') {
                $fields[$key] = (string)($row['data'] ?? '');
            }
        }
        $int = static function (?string $v): ?int {
            return ($v !== null && preg_match('/\d+/', $v, $m)) ? (int)$m[0] : null;
        };
        $float = static function (?string $v): ?float {
            return ($v !== null && preg_match('/\d+(?:\.\d+)?/', $v, $m)) ? (float)$m[0] : null;
        };
        return [
            'model' => $fields['Model name'] ?? null,
            'vendor' => $fields['Vendor ID'] ?? null,
            'architecture' => $fields['Architecture'] ?? php_uname('m'),
            'cpus' => $int($fields['CPU(s)'] ?? null),
            'onlineCpus' => $fields['On-line CPU(s) list'] ?? null,
            'sockets' => $int($fields['Socket(s)'] ?? null),
            'coresPerSocket' => $int($fields['Core(s) per socket'] ?? null),
            'threadsPerCore' => $int($fields['Thread(s) per core'] ?? null),
            'maxMhz' => $float($fields['Max MHz'] ?? null),
            'minMhz' => $float($fields['Min MHz'] ?? null),
            'cacheL3' => $fields['L3 cache'] ?? null,
            'bogomips' => $float($fields['BogoMIPS'] ?? null),
            'hypervisorVendor' => $fields['Hypervisor vendor'] ?? null,
            'numaNodes' => $int($fields['NUMA node(s)'] ?? null),
        ];
    });
}

function collectSystemInfo(): array
{
    return cached('system', TTL_HARDWARE, function (): array {
        $os = parseOsRelease();
        $raw = sh('hostnamectl --json=short');
        $h = is_string($raw) ? (json_decode($raw, true) ?: []) : [];
        $virt = sh('systemd-detect-virt');
        $hostname = (string)($h['Hostname'] ?? gethostname() ?: 'unknown');
        return [
            'hostname' => $hostname,
            'osName' => $os['NAME'] ?? 'Linux',
            'osVersion' => $os['VERSION_ID'] ?? '',
            'osPretty' => $os['PRETTY_NAME'] ?? ($os['NAME'] ?? 'Linux'),
            'osCodename' => $os['VERSION_CODENAME'] ?? '',
            'kernel' => (string)($h['KernelRelease'] ?? php_uname('r')),
            'kernelVersion' => $h['KernelVersion'] ?? null,
            'arch' => (string)($h['Architecture'] ?? php_uname('m')),
            'virtualization' => ($virt !== null && $virt !== 'none' && $virt !== '') ? $virt : null,
            'chassis' => $h['Chassis'] ?? null,
            'hardwareVendor' => $h['HardwareVendor'] ?? null,
            'hardwareModel' => $h['HardwareModel'] ?? null,
            'firmware' => trim(((string)($h['FirmwareVendor'] ?? '')) . ' ' . ((string)($h['FirmwareVersion'] ?? ''))),
            'webServer' => $_SERVER['SERVER_SOFTWARE'] ?? 'PHP CLI',
            'php' => PHP_VERSION,
            'timezone' => date_default_timezone_get(),
        ];
    });
}

function cpuSnapshot(): ?array
{
    $raw = readText('/proc/stat');
    if ($raw === null) {
        return null;
    }
    foreach (preg_split('/\R/', $raw) ?: [] as $line) {
        if (str_starts_with($line, 'cpu ')) {
            $parts = preg_split('/\s+/', trim($line)) ?: [];
            array_shift($parts);
            return array_map('intval', array_slice($parts, 0, 8));
        }
    }
    return null;
}

function netSnapshot(): array
{
    $out = [];
    $raw = readText('/proc/net/dev');
    if ($raw === null) {
        return $out;
    }
    foreach (preg_split('/\R/', $raw) ?: [] as $line) {
        if (!str_contains($line, ':')) {
            continue;
        }
        [$name, $rest] = explode(':', $line, 2);
        $name = trim($name);
        if ($name === '' || $name === 'Inter-|' || str_starts_with($name, 'face')) {
            continue;
        }
        $f = preg_split('/\s+/', trim($rest)) ?: [];
        if (count($f) < 16) {
            continue;
        }
        $out[$name] = ['rx' => (int)$f[0], 'tx' => (int)$f[8]];
    }
    return $out;
}

function isVirtualInterface(string $name): bool
{
    return (bool)preg_match('/^(lo|veth|docker|br-|virbr|tun|tap|wg|zt|podman)/', $name);
}

function interfaceBase(): array
{
    $base = [];
    $ipJson = json_decode(sh('ip -j addr show') ?? '', true);
    if (!is_array($ipJson)) {
        $ipJson = [];
    }
    $default = null;
    $route = sh('ip route show default');
    if ($route !== null && preg_match('/\bdev\s+(\S+)/', $route, $m)) {
        $default = $m[1];
    }
    foreach ($ipJson as $i) {
        $name = (string)($i['ifname'] ?? '');
        if ($name === '' || $name === 'lo') {
            continue;
        }
        $addresses = [];
        foreach (($i['addr_info'] ?? []) as $a) {
            if (($a['scope'] ?? '') !== 'global' || empty($a['local'])) {
                continue;
            }
            $addresses[] = $a['local'] . '/' . (int)($a['prefixlen'] ?? 0);
        }
        usort($addresses, static fn(string $a, string $b): int => substr_count($a, ':') <=> substr_count($b, ':'));
        $speedRaw = @file_get_contents('/sys/class/net/' . $name . '/speed');
        $speed = ($speedRaw !== false && (int)trim($speedRaw) > 0) ? (int)trim($speedRaw) : null;
        $base[$name] = [
            'name' => $name,
            'state' => $i['operstate'] ?? null,
            'mac' => $i['address'] ?? null,
            'mtu' => isset($i['mtu']) ? (int)$i['mtu'] : null,
            'speedMbps' => $speed,
            'virtual' => isVirtualInterface($name),
            'default' => $default === $name,
            'addresses' => $addresses,
        ];
    }
    if ($default !== null && !isset($base[$default])) {
        $base[$default] = [
            'name' => $default, 'state' => null, 'mac' => null, 'mtu' => null,
            'speedMbps' => null, 'virtual' => false, 'default' => true, 'addresses' => [],
        ];
    }
    return $base;
}

function collectMemory(): array
{
    $info = [];
    $raw = readText('/proc/meminfo') ?? '';
    foreach (preg_split('/\R/', $raw) ?: [] as $line) {
        if (preg_match('/^(\w+):\s+(\d+)(?:\s+kB)?\s*$/', $line, $m)) {
            $info[$m[1]] = (int)$m[2] * 1024;
        }
    }
    $total = $info['MemTotal'] ?? 0;
    $free = $info['MemFree'] ?? 0;
    $available = $info['MemAvailable'] ?? (($info['MemFree'] ?? 0) + ($info['Buffers'] ?? 0) + ($info['Cached'] ?? 0));
    $swapTotal = $info['SwapTotal'] ?? 0;
    $swapFree = $info['SwapFree'] ?? 0;
    return [
        'total' => $total,
        'used' => max(0, $total - $available),
        'free' => $free,
        'available' => $available,
        'buffers' => $info['Buffers'] ?? 0,
        'cached' => $info['Cached'] ?? 0,
        'swapTotal' => $swapTotal,
        'swapUsed' => max(0, $swapTotal - $swapFree),
        'swapFree' => $swapFree,
    ];
}

function collectStorage(): array
{
    $lines = shLines('df -B1 --output=source,fstype,size,used,avail,pcent,target -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs');
    $bySource = [];
    foreach (array_slice($lines, 1) as $line) {
        $p = preg_split('/\s+/', trim($line)) ?: [];
        if (count($p) < 7) {
            continue;
        }
        $mount = implode(' ', array_slice($p, 6));
        $size = (int)$p[2];
        if ($size <= 0 || $mount === '') {
            continue;
        }
        $used = (int)$p[3];
        $avail = (int)$p[4];
        $entry = [
            'source' => $p[0],
            'fstype' => $p[1],
            'size' => $size,
            'used' => $used,
            'avail' => $avail,
            'usePercent' => $size > 0 ? round($used / $size * 100, 1) : 0,
            'mount' => $mount,
        ];
        // Bind mounts repeat a device; keep the shortest mount so totals are not double counted.
        if (!isset($bySource[$entry['source']]) || $mount === '/') {
            $bySource[$entry['source']] = $entry;
        }
    }
    $filesystems = array_values($bySource);
    usort($filesystems, static function (array $a, array $b): int {
        if ($a['mount'] === '/') return -1;
        if ($b['mount'] === '/') return 1;
        return strcmp($a['mount'], $b['mount']);
    });
    $total = 0;
    $used = 0;
    $avail = 0;
    foreach ($filesystems as $fs) {
        $total += $fs['size'];
        $used += $fs['used'];
        $avail += $fs['avail'];
    }
    return [
        'filesystems' => $filesystems,
        'total' => $total,
        'used' => $used,
        'free' => $avail,
    ];
}

function collectNetwork(): array
{
    $t0 = microtime(true);
    $n0 = netSnapshot();
    $c0 = cpuSnapshot();
    usleep(650000);
    $n1 = netSnapshot();
    $c1 = cpuSnapshot();
    $t1 = microtime(true);
    $dt = max(0.05, $t1 - $t0);

    $usage = null;
    if ($c0 !== null && $c1 !== null) {
        $dTotal = array_sum($c1) - array_sum($c0);
        $dIdle = ($c1[3] + $c1[4]) - ($c0[3] + $c0[4]);
        if ($dTotal > 0) {
            $usage = round(max(0.0, min(100.0, 100.0 * ($dTotal - $dIdle) / $dTotal)), 1);
        }
    }

    $base = interfaceBase();
    foreach ($n1 as $name => $_) {
        if (!isset($base[$name]) && !isVirtualInterface($name)) {
            $base[$name] = [
                'name' => $name, 'state' => null, 'mac' => null, 'mtu' => null,
                'speedMbps' => null, 'virtual' => false, 'default' => false, 'addresses' => [],
            ];
        }
    }

    $interfaces = [];
    $downRate = 0.0;
    $upRate = 0.0;
    $downTotal = 0;
    $upTotal = 0;
    foreach ($base as $name => $i) {
        $prev = $n0[$name] ?? null;
        $cur = $n1[$name] ?? null;
        $rxRate = ($prev !== null && $cur !== null) ? max(0, ($cur['rx'] - $prev['rx']) / $dt) : null;
        $txRate = ($prev !== null && $cur !== null) ? max(0, ($cur['tx'] - $prev['tx']) / $dt) : null;
        $i['rxRate'] = $rxRate;
        $i['txRate'] = $txRate;
        $i['rxTotal'] = $cur['rx'] ?? $prev['rx'] ?? null;
        $i['txTotal'] = $cur['tx'] ?? $prev['tx'] ?? null;
        $interfaces[] = $i;
        if (!$i['virtual'] && $rxRate !== null && $txRate !== null) {
            $downRate += $rxRate;
            $upRate += $txRate;
            $downTotal += $i['rxTotal'] ?? 0;
            $upTotal += $i['txTotal'] ?? 0;
        }
    }
    usort($interfaces, static function (array $a, array $b): int {
        if ($a['default'] !== $b['default']) return $a['default'] ? -1 : 1;
        if ($a['virtual'] !== $b['virtual']) return $a['virtual'] ? 1 : -1;
        return strcmp($a['name'], $b['name']);
    });

    $defaultInterface = null;
    $primaryIp = null;
    foreach ($interfaces as $i) {
        if ($i['default']) {
            $defaultInterface = $i['name'];
            foreach ($i['addresses'] as $addr) {
                if (!str_contains($addr, ':')) {
                    $primaryIp = $addr;
                    break;
                }
            }
            break;
        }
    }

    return [
        'downRate' => round($downRate, 1),
        'upRate' => round($upRate, 1),
        'downTotal' => $downTotal,
        'upTotal' => $upTotal,
        'sampleSeconds' => round($dt, 3),
        'defaultInterface' => $defaultInterface,
        'primaryIp' => $primaryIp,
        'interfaces' => $interfaces,
        'cpuUsagePercent' => $usage,
    ];
}

function collectProcesses(): array
{
    $out = [];
    foreach (shLines('ps -eo pid=,comm=,pcpu=,pmem= --sort=-pcpu 2>/dev/null | head -n 8') as $line) {
        $p = preg_split('/\s+/', trim($line)) ?: [];
        if (count($p) < 4 || $p[1] === 'ps') {
            continue;
        }
        $out[] = [
            'pid' => (int)$p[0],
            'name' => $p[1],
            'cpuPercent' => (float)$p[2],
            'memPercent' => (float)$p[3],
        ];
        if (count($out) >= 5) {
            break;
        }
    }
    return $out;
}

function collectLive(): array
{
    $net = collectNetwork();
    $cpuStat = collectCpuStatic();
    $sys = collectSystemInfo();

    $uptime = null;
    $uptimeRaw = readText('/proc/uptime');
    if ($uptimeRaw !== null && preg_match('/^\s*([0-9.]+)/', $uptimeRaw, $m)) {
        $uptime = (float)$m[1];
    }
    $loadRaw = readText('/proc/loadavg') ?? '';
    $lp = preg_split('/\s+/', trim($loadRaw)) ?: [];
    $running = null;
    $totalProcs = null;
    if (isset($lp[3]) && str_contains($lp[3], '/')) {
        [$running, $totalProcs] = array_map('intval', explode('/', $lp[3], 2));
    }

    return [
        'generated' => time(),
        'serverTime' => date('c'),
        'system' => $sys,
        'uptimeSeconds' => $uptime !== null ? (int)floor($uptime) : null,
        'bootTime' => $uptime !== null ? (int)floor(time() - $uptime) : null,
        'load' => [
            'one' => isset($lp[0]) ? (float)$lp[0] : null,
            'five' => isset($lp[1]) ? (float)$lp[1] : null,
            'fifteen' => isset($lp[2]) ? (float)$lp[2] : null,
            'running' => $running,
            'total' => $totalProcs,
        ],
        'cpu' => [
            'usagePercent' => $net['cpuUsagePercent'],
            'model' => $cpuStat['model'],
            'vendor' => $cpuStat['vendor'],
            'cpus' => $cpuStat['cpus'],
            'sockets' => $cpuStat['sockets'],
            'coresPerSocket' => $cpuStat['coresPerSocket'],
            'threadsPerCore' => $cpuStat['threadsPerCore'],
            'maxMhz' => $cpuStat['maxMhz'],
            'cacheL3' => $cpuStat['cacheL3'],
        ],
        'memory' => collectMemory(),
        'storage' => collectStorage(),
        'network' => [
            'downRate' => $net['downRate'],
            'upRate' => $net['upRate'],
            'downTotal' => $net['downTotal'],
            'upTotal' => $net['upTotal'],
            'sampleSeconds' => $net['sampleSeconds'],
            'defaultInterface' => $net['defaultInterface'],
            'primaryIp' => $net['primaryIp'],
            'interfaces' => $net['interfaces'],
        ],
        'processes' => collectProcesses(),
    ];
}

function collectOsUpdate(array $sys): array
{
    global $force;
    if (!$force) {
        $hit = cacheGet('osupdate', TTL_OSUPDATE);
        if ($hit !== null) {
            return $hit;
        }
    }
    $currentSeries = (string)$sys['osVersion'];
    $currentPretty = (string)$sys['osPretty'];
    $currentFull = preg_match('/(\d+\.\d+(?:\.\d+)?)/', $currentPretty, $m) ? $m[1] : $currentSeries;
    $links = [
        'metaLink' => 'https://changelogs.ubuntu.com/meta-release-lts',
        'upgradeGuide' => 'https://ubuntu.com/server/docs/upgrade-introduction',
    ];
    $base = [
        'checked' => false,
        'checkedAt' => time(),
        'current' => [
            'pretty' => $currentPretty,
            'series' => $currentSeries,
            'codename' => $sys['osCodename'],
            'full' => $currentFull,
        ],
        'latestLts' => null,
        'newSeriesAvailable' => false,
        'pointUpdateAvailable' => false,
        'releasesLink' => null,
    ] + $links;

    $url = 'https://changelogs.ubuntu.com/meta-release-lts';
    $ctx = stream_context_create(['http' => ['timeout' => 4, 'user_agent' => 'radius-stats/' . APP_VERSION]]);
    $raw = @file_get_contents($url, false, $ctx);
    if (!is_string($raw) || $raw === '') {
        $raw = sh('curl -s --max-time 4 ' . $url);
    }
    if ($raw === null || $raw === '') {
        $base['error'] = 'Could not reach changelogs.ubuntu.com';
        return $base;
    }

    $latest = null;
    foreach (preg_split('/\R{2,}/', trim($raw)) ?: [] as $block) {
        $f = [];
        foreach (preg_split('/\R/', $block) ?: [] as $line) {
            $colon = strpos($line, ':');
            if ($colon !== false) {
                $f[trim(substr($line, 0, $colon))] = trim(substr($line, $colon + 1));
            }
        }
        if (($f['Supported'] ?? '0') !== '1' || empty($f['Version'])) {
            continue;
        }
        $ver = trim(str_replace('LTS', '', $f['Version']));
        if (!preg_match('/^\d+\.\d+/', $ver)) {
            continue;
        }
        if ($latest === null || version_compare($ver, $latest['version'], '>')) {
            $date = null;
            if (!empty($f['Date'])) {
                $ts = strtotime($f['Date']);
                if ($ts !== false) {
                    $date = date('c', $ts);
                }
            }
            $latest = [
                'dist' => $f['Dist'] ?? '',
                'name' => $f['Name'] ?? '',
                'version' => $ver,
                'label' => $f['Version'],
                'date' => $date,
            ];
        }
    }
    if ($latest === null) {
        $base['error'] = 'No supported LTS entry found in Ubuntu metadata';
        return $base;
    }
    $latestSeries = implode('.', array_slice(explode('.', $latest['version']), 0, 2));
    $newSeries = version_compare($latestSeries, $currentSeries, '>');
    $pointUpdate = !$newSeries && version_compare($latest['version'], $currentFull, '>');
    $data = [
        'checked' => true,
        'checkedAt' => time(),
        'current' => $base['current'],
        'latestLts' => $latest,
        'latestSeries' => $latestSeries,
        'newSeriesAvailable' => $newSeries,
        'pointUpdateAvailable' => $pointUpdate,
        'releasesLink' => 'https://releases.ubuntu.com/' . $latestSeries . '/',
    ] + $links;
    // Cache successes only; a network hiccup should retry on the next request.
    cachePut('osupdate', $data);
    return $data;
}

function collectPackages(bool $forceRefresh): array
{
    if (!$forceRefresh) {
        $hit = cacheGet('packages', TTL_PACKAGES);
        if ($hit !== null) {
            return $hit;
        }
    }
    $installed = [];
    $lines = shLines("dpkg-query -W -f='\${db:Status-Status}|\${binary:Package}|\${Version}\n'");
    foreach ($lines as $line) {
        $p = explode('|', $line, 3);
        if (count($p) !== 3 || $p[0] !== 'installed' || $p[1] === '') {
            continue;
        }
        $installed[$p[1]] = $p[2];
    }
    $upgradable = [];
    foreach (shLines('apt list --upgradable') as $line) {
        if (!preg_match('#^([^/\s]+)/\S+\s+(\S+)\s+\S+\s+\[upgradable from:#', $line, $m)) {
            continue;
        }
        $upgradable[$m[1]] = $m[2];
    }
    $list = [];
    $upgradableCount = 0;
    foreach ($installed as $name => $version) {
        $candidate = $upgradable[$name] ?? null;
        if ($candidate === null && str_contains($name, ':')) {
            $plain = explode(':', $name, 2)[0];
            $candidate = $upgradable[$plain] ?? null;
        }
        if ($candidate !== null) {
            $upgradableCount++;
        }
        $list[] = ['name' => $name, 'version' => $version, 'newVersion' => $candidate];
    }
    usort($list, static function (array $a, array $b): int {
        if (($a['newVersion'] !== null) !== ($b['newVersion'] !== null)) {
            return $a['newVersion'] !== null ? -1 : 1;
        }
        return strnatcasecmp($a['name'], $b['name']);
    });
    $data = [
        'checkedAt' => time(),
        'total' => count($list),
        'upgradable' => $upgradableCount,
        'list' => $list,
    ];
    cachePut('packages', $data);
    return $data;
}

function collectMemoryModules(): array
{
    $out = sh('dmidecode -t 17');
    if ($out === null || !str_contains($out, 'Memory Device')) {
        return [
            'available' => false,
            'modules' => [],
            'reason' => 'DMI tables are root-only; PHP runs as ' . currentUser() . '. RAM totals are still shown on the memory card.',
        ];
    }
    $modules = [];
    $blocks = preg_split('/^Memory Device\s*$/m', $out) ?: [];
    array_shift($blocks);
    foreach ($blocks as $block) {
        $f = [];
        foreach (preg_split('/\R/', $block) ?: [] as $line) {
            if (preg_match('/^\s+([^:]+):\s+(.+)$/', $line, $m)) {
                $f[trim($m[1])] = trim($m[2]);
            }
        }
        $size = $f['Size'] ?? '';
        if ($size === '' || stripos($size, 'No Module') !== false || stripos($size, 'Not Installed') !== false) {
            continue;
        }
        $modules[] = [
            'locator' => $f['Locator'] ?? null,
            'size' => $size,
            'type' => $f['Type'] ?? null,
            'speed' => $f['Speed'] ?? null,
            'manufacturer' => $f['Manufacturer'] ?? null,
            'formFactor' => $f['Form Factor'] ?? null,
        ];
    }
    return ['available' => true, 'modules' => $modules];
}

function flattenDisks(array $nodes, ?string $parent, array &$out): void
{
    foreach ($nodes as $n) {
        $type = (string)($n['type'] ?? '');
        $children = $n['children'] ?? [];
        if ($type === 'loop' || $type === 'rom') {
            continue;
        }
        $mounts = $n['mountpoints'] ?? [];
        if (!is_array($mounts)) {
            $mounts = [$mounts];
        }
        $mounts = array_values(array_filter($mounts, static fn($mm): bool => is_string($mm) && $mm !== ''));
        $out[] = [
            'name' => (string)($n['name'] ?? ''),
            'parent' => $parent,
            'size' => (int)($n['size'] ?? 0),
            'type' => $type,
            'model' => $n['model'] ?? null,
            'transport' => $n['tran'] ?? null,
            'rotational' => !empty($n['rota']),
            'mounts' => $mounts,
        ];
        if (is_array($children) && $children !== []) {
            flattenDisks($children, (string)($n['name'] ?? ''), $out);
        }
    }
}

function collectHardware(bool $forceRefresh): array
{
    if (!$forceRefresh) {
        $hit = cacheGet('hardware', TTL_HARDWARE);
        if ($hit !== null) {
            return $hit;
        }
    }
    $pci = [];
    $gpu = [];
    foreach (shLines('lspci -nn') as $line) {
        if (preg_match('/^([0-9a-f:.]+)\s+(.+)$/i', trim($line), $m)) {
            $dev = ['slot' => $m[1], 'description' => $m[2]];
            $pci[] = $dev;
            if (preg_match('/\b(VGA compatible controller|3D controller|Display controller)\b/i', $m[2])) {
                $gpu[] = $dev;
            }
        }
    }
    $usb = [];
    foreach (shLines('lsusb') as $line) {
        if (preg_match('/^Bus\s+(\d+)\s+Device\s+(\d+):\s+ID\s+([0-9a-f]{4}:[0-9a-f]{4})\s*(.*)$/i', trim($line), $m)) {
            $usb[] = ['bus' => (int)$m[1], 'device' => (int)$m[2], 'id' => $m[3], 'name' => trim($m[4])];
        }
    }
    $disks = [];
    $lsblk = json_decode(sh('lsblk -J -b -o NAME,SIZE,TYPE,MODEL,ROTA,TRAN,MOUNTPOINTS') ?? '', true);
    if (is_array($lsblk) && isset($lsblk['blockdevices'])) {
        flattenDisks($lsblk['blockdevices'], null, $disks);
    }
    $ports = array_values(interfaceBase());
    usort($ports, static fn(array $a, array $b): int => strcmp($a['name'], $b['name']));

    $data = [
        'cpu' => collectCpuStatic(),
        'gpu' => $gpu,
        'pci' => $pci,
        'usb' => $usb,
        'disks' => $disks,
        'memoryModules' => collectMemoryModules(),
        'ports' => $ports,
        'checkedAt' => time(),
    ];
    cachePut('hardware', $data);
    return $data;
}

function collectInventory(): array
{
    global $force;
    $sys = collectSystemInfo();
    return [
        'generated' => time(),
        'system' => $sys,
        'osUpdate' => collectOsUpdate($sys),
        'packages' => collectPackages($force),
        'hardware' => collectHardware($force),
    ];
}

try {
    if (!in_array($section, ['live', 'inventory', 'all'], true)) {
        http_response_code(400);
        echo json_encode(['error' => 'Unknown section. Use live, inventory or all.']);
        exit;
    }
    $payload = [
        'app' => 'radius-stats',
        'version' => APP_VERSION,
        'generated' => time(),
        'timezone' => date_default_timezone_get(),
    ];
    if ($section === 'live' || $section === 'all') {
        $payload['live'] = collectLive();
    }
    if ($section === 'inventory' || $section === 'all') {
        $payload['inventory'] = collectInventory();
    }
    $json = json_encode($payload, JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE | JSON_PARTIAL_OUTPUT_ON_ERROR);
    if ($json === false) {
        throw new RuntimeException('json_encode failed');
    }
    echo $json;
} catch (Throwable $e) {
    if (!headers_sent()) {
        http_response_code(500);
    }
    echo json_encode([
        'app' => 'radius-stats',
        'error' => 'collector failed',
        'detail' => $e->getMessage(),
    ], JSON_UNESCAPED_SLASHES);
}
