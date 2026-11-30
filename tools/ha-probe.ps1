# Probes the Home Assistant API using .secrets\ha.env.
#   .\tools\ha-probe.ps1          live power (REST)
#   .\tools\ha-probe.ps1 -Stats   + today's kWh totals and hourly bars (WebSocket statistics)
# Exits non-zero on any failure, so it can gate the firmware work.
param(
  [switch]$Stats,
  [string]$EnvFile = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\.secrets\ha.env'))
)

$ErrorActionPreference = 'Stop'
$prefix = 'sensor.placassolares_envoy_122126089782_'

function Read-Env([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { throw "missing secrets file: $path" }
  $h = @{}
  Get-Content -LiteralPath $path | ForEach-Object {
    if ($_ -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $h[$matches[1]] = $matches[2] }
  }
  $h
}

function Get-HaJson([string]$url) {
  try { Invoke-RestMethod -Uri $url -Headers $script:headers -TimeoutSec 10 }
  catch {
    $code = $_.Exception.Response.StatusCode.value__
    if ($code -eq 401) { throw "401 Unauthorized: HA_TOKEN is missing, wrong or revoked" }
    throw "$url -> $($_.Exception.Message)"
  }
}

function Receive-Text($ws) {
  $buf = New-Object byte[] 65536
  $seg = [System.ArraySegment[byte]]::new($buf)
  $sb = [System.Text.StringBuilder]::new()
  $cts = [Threading.CancellationTokenSource]::new(15000)   # a silent peer must not hang the gate
  try {
    do {
      $res = $ws.ReceiveAsync($seg, $cts.Token).GetAwaiter().GetResult()
      [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $res.Count))
    } while (-not $res.EndOfMessage)
  } finally { $cts.Dispose() }
  $sb.ToString()
}

function Send-Text($ws, [string]$msg) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($msg)
  # [void]: a bare Task.GetResult() prints VoidTaskResult into the report
  [void]$ws.SendAsync([System.ArraySegment[byte]]::new($bytes),
    [System.Net.WebSockets.WebSocketMessageType]::Text, $true,
    [Threading.CancellationToken]::None).GetAwaiter().GetResult()
}

$cfg = Read-Env $EnvFile
if (-not $cfg['HA_URL']) { throw "HA_URL missing from $EnvFile" }
if (-not $cfg['HA_TOKEN']) { throw "HA_TOKEN missing from $EnvFile" }
$token = $cfg['HA_TOKEN'].Trim().Trim('"').Trim("'").Trim()
if (-not $token -or $token -eq 'PASTE_TOKEN_HERE') {
  throw "paste the token into $EnvFile (HA_TOKEN=...) and run again"
}
$base = $cfg['HA_URL'].TrimEnd('/')
$script:headers = @{ Authorization = "Bearer $token" }

# --- live power ---------------------------------------------------------------
$sensors = [ordered]@{
  prod = 'current_power_production'
  house = 'current_power_consumption'
  net = 'current_net_power_consumption'
}
$v = @{}
$stale = @()
foreach ($k in $sensors.Keys) {
  $s = Get-HaJson "$base/api/states/$prefix$($sensors[$k])"
  $n = 0.0
  if (-not [double]::TryParse($s.state, [Globalization.NumberStyles]::Float,
      [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) {
    throw "$($sensors[$k]) state '$($s.state)' is not numeric (sensor unavailable?)"
  }
  $v[$k] = $n
  $age = [int]([DateTimeOffset]::UtcNow - [DateTimeOffset]$s.last_updated).TotalSeconds
  if ($age -gt 180) { $stale += $k }
  "{0,-6} {1,7:N3} kW   ({2} s old)" -f $k, $v[$k], $age
}

# self-check: the brief's identity house == production + net must hold within CT noise
$drift = [math]::Abs($v['house'] - ($v['prod'] + $v['net']))
if ($drift -le 0.05) { "OK     house = production + net (drift {0:N3} kW)" -f $drift }
else { "WARN   house vs production + net differ by {0:N3} kW" -f $drift }
if ($stale) { "STALE  $($stale -join ', ') older than 3 min - Envoy may be offline" }
if ($v['prod'] -lt 0.05) { "NOTE   production {0:N3} kW reads as zero below 0.05 (inverter/CT night noise)" -f $v['prod'] }

if (-not $Stats) { return }

# --- today's energy via WebSocket statistics ---------------------------------
$tz = [TimeZoneInfo]::FindSystemTimeZoneById('Romance Standard Time')  # Europe/Madrid
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::UtcNow, $tz)
$midnight = [DateTime]::new($now.Year, $now.Month, $now.Day, 0, 0, 0)   # offset at midnight, not now: DST-safe
$start = [DateTimeOffset]::new($midnight, $tz.GetUtcOffset($midnight))

$ws = [System.Net.WebSockets.ClientWebSocket]::new()
try {
  # "http" -> "ws"; cast after the concat, or Uri has no op_Addition
  $ws.ConnectAsync([uri]("$base/api/websocket" -replace '^http', 'ws'),
    [Threading.CancellationToken]::None).GetAwaiter().GetResult() | Out-Null
} catch {
  $ws.Dispose()
  throw "WS connect failed: $($_.Exception.GetBaseException().Message)"
}
try {
  $hello = Receive-Text $ws | ConvertFrom-Json
  if ($hello.type -ne 'auth_required') { throw "unexpected WS greeting: $hello.type" }
  Send-Text $ws (@{ type = 'auth'; access_token = $token } | ConvertTo-Json -Compress)
  $auth = Receive-Text $ws | ConvertFrom-Json
  if ($auth.type -ne 'auth_ok') { throw "WS auth failed ($($auth.type)): HA rejected the token" }  # never echo the reply body

  $cmd = @{
    id = 2; type = 'recorder/statistics_during_period'
    start_time = $start.ToString('yyyy-MM-ddTHH:mm:sszzz')
    statistic_ids = @("$prefix$($sensors['prod'] -replace 'current_power', 'energy')_today",
                      "$prefix$($sensors['house'] -replace 'current_power', 'energy')_today")
    period = 'hour'; types = @('change')
  }
  Send-Text $ws ($cmd | ConvertTo-Json -Compress -Depth 4)

  do { $msg = Receive-Text $ws | ConvertFrom-Json } while ($msg.id -ne 2)
  if (-not $msg.success) { throw "statistics failed: $($msg.error.code)" }
  if (-not $msg.result) { throw "statistics reply carried no result" }
} finally {
  try { $ws.CloseAsync([System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure, 'done',
    [Threading.CancellationToken]::None).GetAwaiter().GetResult() | Out-Null } catch {}
  $ws.Dispose()
}

$prodId, $consId = $cmd.statistic_ids
$names = @{ $prodId = 'solar produced'; $consId = 'house consumed' }
$total = @{}
foreach ($id in $cmd.statistic_ids) {
  if (-not $msg.result.PSObject.Properties[$id]) {
    throw "statistic id $id missing from the reply (recorder excluded it, or the id changed)"
  }
  $rows = @($msg.result.$id)
  if ($rows.Count -eq 0) { "WARN   $($names[$id]): no hourly buckets today"; continue }
  $total[$id] = ($rows | ForEach-Object { $_.change } | Measure-Object -Sum).Sum
  "`n$($names[$id]) today ({0} hourly buckets, from {1:HH:mm} Madrid): {2:N2} kWh" -f
    $rows.Count, $start, $total[$id]
  $max = ($rows | ForEach-Object { $_.change } | Measure-Object -Maximum).Maximum
  foreach ($r in $rows) {
    $len = if ($max -gt 0 -and $r.change -gt 0) { [int](40 * $r.change / $max) } else { 0 }
    "{0:HH}  {1}{2,7:N2}" -f ([TimeZoneInfo]::ConvertTime([DateTimeOffset]::FromUnixTimeMilliseconds([int64]$r.start), $tz)),
      ('#' * $len).PadRight(41), $r.change
  }
}
