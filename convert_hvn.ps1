param(
  [string]$Root = 'C:\c8c242944fb9c6a2ab337cd7ba7136f0',
  [string]$Xml  = '',
  [string]$Dll  = '',
  [string]$Ffmpeg = '',
  [string]$Log  = '',
  [switch]$Dry
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = if ($Log) { $Log } else { Join-Path $here 'convert.log' }
$work = Join-Path $Root '_convert_work'

function Log([string]$m) {
  $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m
  try { [System.IO.File]::AppendAllText($log, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false))) } catch { }
  Write-Output $line
}
function Invoke-FF([string[]]$ffa) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $o = ''
  $code = -1
  try {
    $o = & $ff @ffa 2>&1 | Out-String
    $code = $LASTEXITCODE
  } catch { $o = $o + ' ' + $_.Exception.Message } finally { $ErrorActionPreference = $old }
  return @{ code = $code; out = $o }
}
function Is-Hvn([string]$f) {
  $fs = [System.IO.File]::Open($f, 'Open', 'Read', 'ReadWrite')
  try {
    $b = New-Object byte[] 4
    $n = $fs.Read($b, 0, 4)
    return ($n -eq 4 -and $b[0] -eq 0x48 -and $b[1] -eq 0x56 -and $b[2] -eq 0x4E -and $b[3] -eq 0)
  } finally { $fs.Close() }
}

# ---- locate ffmpeg ----
if (-not $Ffmpeg) {
  foreach ($c in @((Join-Path $here 'ffmpeg.exe'), (Join-Path $here 'tools\ffmpeg.exe'))) { if (Test-Path -LiteralPath $c) { $Ffmpeg = $c; break } }
  if (-not $Ffmpeg) {
    $gc = Get-Command 'ffmpeg.exe' -ErrorAction SilentlyContinue
    if ($gc) { $Ffmpeg = $gc.Source }
  }
}
if (-not $Ffmpeg -or -not (Test-Path -LiteralPath $Ffmpeg)) {
  Log 'FATAL ffmpeg not found. Put ffmpeg.exe next to this script, add it to PATH, or pass -Ffmpeg <path>.'
  exit 1
}
$ff = $Ffmpeg

# ---- locate DownloadProxy.dll ----
if (-not $Dll) {
  foreach ($c in @((Join-Path $here 'DownloadProxy.dll'), (Join-Path $here 'tools\DownloadProxy.dll'))) { if (Test-Path -LiteralPath $c) { $Dll = $c; break } }
  if (-not $Dll) {
    $bases = @()
    if ($env:ProgramFiles) { $bases += (Join-Path $env:ProgramFiles 'Tencent\QQLive') }
    if (${env:ProgramFiles(x86)}) { $bases += (Join-Path ${env:ProgramFiles(x86)} 'Tencent\QQLive') }
    $found = @()
    foreach ($b in $bases) {
      if (Test-Path -LiteralPath $b) {
        $found += @(Get-ChildItem -LiteralPath $b -Recurse -Filter 'DownloadProxy.dll' -File -ErrorAction SilentlyContinue)
      }
    }
    if ($found.Count -gt 0) {
      $Dll = ($found | Sort-Object @{ Expression = { $v = $_.Directory.Name; if ($v -match '^\d+(\.\d+)+$') { [version]$v } else { [version]'0.0' } }; Descending = $true }, @{ Expression = { $_.LastWriteTime }; Descending = $true } | Select-Object -First 1).FullName
    }
  }
}
if (-not $Dll -or -not (Test-Path -LiteralPath $Dll)) {
  Log 'FATAL DownloadProxy.dll not found. Install QQLive (32-bit) or pass -Dll <path>.'
  exit 1
}

# ---- locate QLDownload.xml ----
if (-not $Xml) {
  $cand = @()
  if ($env:APPDATA) { $cand += (Join-Path $env:APPDATA 'Tencent\QQLive\xml\0\QLDownload.xml') }
  $cand += 'C:\Users\zhangke\AppData\Roaming\Tencent\QQLive\xml\0\QLDownload.xml'
  foreach ($c in $cand) { if (Test-Path -LiteralPath $c) { $Xml = $c; break } }
  if (-not $Xml) {
    $roots = @($env:USERPROFILE, 'C:\Users') | Where-Object { $_ } | Select-Object -Unique
    foreach ($r in $roots) {
      $f = Get-ChildItem -LiteralPath $r -Recurse -Filter 'QLDownload.xml' -File -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($f) { $Xml = $f.FullName; break }
    }
  }
}
if (-not $Xml -or -not (Test-Path -LiteralPath $Xml)) { Log 'FATAL QLDownload.xml not found. Pass -Xml <path>.'; exit 1 }
if (-not (Test-Path -LiteralPath $Root)) { Log "FATAL root dir not found: $Root"; exit 1 }

Log ("start root=$Root xml=$Xml dll=$Dll ffmpeg=$ff dry=" + [bool]$Dry)
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'TsConv.cs'))
$ir = [HvnConv]::Init($Dll)
if ($ir) { Log ("FATAL dll init: " + $ir); exit 1 }

$txt = [System.IO.File]::ReadAllText($Xml, [System.Text.Encoding]::UTF8)
function Get-Attr([string]$s, [string]$name) {
  $m = [regex]::Match($s, '(?:^|\s)' + $name + '="([^"]*)"')
  if ($m.Success) { return [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value) }
  return ''
}
$rows = @()
foreach ($m in [regex]::Matches($txt, '<l\s+([^>]*)>')) {
  $a = $m.Groups[1].Value
  $rows += New-Object psobject -Property @{
    fn = (Get-Attr $a 'fn'); season = (Get-Attr $a 'vbarname'); keyid = (Get-Attr $a 'keyid'); lvid = (Get-Attr $a 'lvid'); bHls = (Get-Attr $a 'bHls')
  }
}
$seasons = @($rows | ForEach-Object { $_.season } | Select-Object -Unique)
Log ("xml items=" + $rows.Count + " seasons=" + $seasons.Count)

$fullwidthColon = [string][char]0xFF1A
function CleanName([string]$fn, [string]$season) {
  $n = $fn.Replace($season, '')
  $n = [regex]::Replace($n, '^[\s\-_:' + $fullwidthColon + ']+', '').Trim()
  $n = [regex]::Replace($n, '[<>:"/\\|?*\x00-\x1f]', '_')
  $n = [regex]::Replace($n, '[. ]+$', '')
  if ($n.Length -gt 120) { $n = $n.Substring(0, 120) }
  if (-not $n) { $n = $fn }
  return $n
}

if (-not $Dry) { New-Item -ItemType Directory -Force -Path $work | Out-Null }
$nOk = 0; $nFail = 0; $nSkip = 0
$grand = [Diagnostics.Stopwatch]::StartNew()
foreach ($s in $seasons) {
  $outDir = Join-Path $Root $s
  if (-not $Dry) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
  $items = @($rows | Where-Object { $_.season -eq $s })
  Log ("=== [" + $s + "] items=" + $items.Count)
  $idx = 0
  foreach ($it in $items) {
    $idx++
    $outFile = Join-Path $outDir ((CleanName $it.fn $s) + '.mp4')
    $id = if ($it.keyid) { $it.keyid } else { $it.lvid }
    try {
      if (-not $Dry -and (Test-Path -LiteralPath $outFile) -and ((Get-Item -LiteralPath $outFile).Length -gt 0)) {
        $nSkip++; Log ("SKIP (" + $idx + "/" + $items.Count + ") exists " + (Split-Path -Leaf $outFile)); continue
      }
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $concat = Join-Path $work ($id + '.ts')
      $okc = 0; $bad = 0; $totBytes = 0
      if ($it.bHls -eq '1') {
        $hls = Join-Path $Root ($it.keyid + '.hls')
        if (-not (Test-Path -LiteralPath $hls)) { $nFail++; Log ("FAIL missing dir " + $it.keyid); continue }
        $ts = @(Get-ChildItem -LiteralPath $hls -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.ts' } | Sort-Object @{ Expression = { $nm = 0; if ([int]::TryParse($_.BaseName, [ref]$nm)) { $nm } else { 0 } } })
        if ($ts.Count -eq 0) { $nFail++; Log ("FAIL no ts " + $it.keyid); continue }
        if ($Dry) { Log ("PLAN (" + $idx + "/" + $items.Count + ") hls ts=" + $ts.Count + " -> " + (Split-Path -Leaf $outFile)); continue }
        $fs = [System.IO.File]::Open($concat, 'Create', 'Write')
        try {
          foreach ($f in $ts) {
            $st = [HvnConv]::DecryptToStream($f.FullName, $fs)
            if ($st -eq 'OK') { $okc++ } else { $bad++; if ($bad -le 3) { Log ("  decrypt-fail " + $f.Name + " " + $st) } }
          }
        } finally { $fs.Close() }
        if ($bad -gt 0) { $nFail++; Log ("FAIL decrypt " + $it.keyid + " bad=" + $bad + " ok=" + $okc); Remove-Item -LiteralPath $concat -Force -ErrorAction SilentlyContinue; continue }
        $totBytes = (Get-Item -LiteralPath $concat).Length
        $r = Invoke-FF @('-hide_banner', '-loglevel', 'error', '-y', '-i', $concat, '-bsf:a', 'aac_adtstoasc', '-c', 'copy', '-movflags', '+faststart', $outFile)
        $good = ($r.code -eq 0 -and (Test-Path -LiteralPath $outFile) -and (Get-Item -LiteralPath $outFile).Length -gt 0)
        if (-not $good) {
          $r = Invoke-FF @('-hide_banner', '-loglevel', 'error', '-y', '-i', $concat, '-c', 'copy', '-movflags', '+faststart', $outFile)
          $good = ($r.code -eq 0 -and (Test-Path -LiteralPath $outFile) -and (Get-Item -LiteralPath $outFile).Length -gt 0)
        }
        Remove-Item -LiteralPath $concat -Force -ErrorAction SilentlyContinue
        if ($good) { $nOk++; Log ("OK   (" + $idx + "/" + $items.Count + ") hls ts=" + $okc + " in=" + [math]::Round($totBytes/1MB,1) + "MB out=" + [math]::Round((Get-Item -LiteralPath $outFile).Length/1MB,1) + "MB " + [math]::Round($sw.Elapsed.TotalSeconds,1) + "s " + (Split-Path -Leaf $outFile)) }
        else { $m = ($r.out.Trim() -replace '\s+', ' '); $nFail++; Log ("FAIL ffmpeg " + $it.keyid + " :: " + $m.Substring(0, [Math]::Min(200, $m.Length))) }
      } else {
        $src = @(Get-ChildItem -LiteralPath $Root -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like ($it.lvid + '.*.mp4') } | Select-Object -First 1)
        if ($src.Count -eq 0) { $nFail++; Log ("FAIL missing mp4 " + $it.lvid); continue }
        if ($Dry) { Log ("PLAN (" + $idx + "/" + $items.Count + ") mp4 " + $src[0].Name + " -> " + (Split-Path -Leaf $outFile)); continue }
        $use = $src[0].FullName
        $removeWork = $false
        if (Is-Hvn $use) {
          $fs = [System.IO.File]::Open($concat, 'Create', 'Write')
          try { $st = [HvnConv]::DecryptToStream($use, $fs) } finally { $fs.Close() }
          if ($st -ne 'OK') { $nFail++; Log ("FAIL decrypt-mp4 " + $src[0].Name + " " + $st); Remove-Item -LiteralPath $concat -Force -ErrorAction SilentlyContinue; continue }
          $use = $concat; $removeWork = $true
        }
        $totBytes = (Get-Item -LiteralPath $use).Length
        $r = Invoke-FF @('-hide_banner', '-loglevel', 'error', '-y', '-i', $use, '-c', 'copy', '-movflags', '+faststart', $outFile)
        $good = ($r.code -eq 0 -and (Test-Path -LiteralPath $outFile) -and (Get-Item -LiteralPath $outFile).Length -gt 0)
        if ($removeWork) { Remove-Item -LiteralPath $concat -Force -ErrorAction SilentlyContinue }
        if ($good) { $nOk++; Log ("OK   (" + $idx + "/" + $items.Count + ") mp4 src=" + $src[0].Name + " in=" + [math]::Round($totBytes/1MB,1) + "MB out=" + [math]::Round((Get-Item -LiteralPath $outFile).Length/1MB,1) + "MB " + [math]::Round($sw.Elapsed.TotalSeconds,1) + "s " + (Split-Path -Leaf $outFile)) }
        else { $m = ($r.out.Trim() -replace '\s+', ' '); $nFail++; Log ("FAIL ffmpeg-mp4 " + $src[0].Name + " :: " + $m.Substring(0, [Math]::Min(200, $m.Length))) }
      }
    } catch {
      $nFail++; Log ("EXC (" + $idx + "/" + $items.Count + ") " + $_.Exception.Message)
    }
  }
}
if (-not $Dry) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
Log ("DONE ok=" + $nOk + " fail=" + $nFail + " skip=" + $nSkip + " elapsed=" + [math]::Round($grand.Elapsed.TotalMinutes,1) + "min")