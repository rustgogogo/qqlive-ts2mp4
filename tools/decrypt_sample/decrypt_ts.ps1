param(
  [Parameter(Mandatory=$true)][string]$Root,
  [string]$Dll = '',
  [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutDir) { $OutDir = Join-Path $here 'out' }
if (-not $Dll) {
  foreach ($c in @((Join-Path $here 'DownloadProxy.dll'), (Join-Path $here '..\..\DownloadProxy.dll'))) { if (Test-Path -LiteralPath $c) { $Dll = (Resolve-Path -LiteralPath $c).Path; break } }
  if (-not $Dll) {
    $bases = @()
    if ($env:ProgramFiles) { $bases += (Join-Path $env:ProgramFiles 'Tencent\QQLive') }
    if (${env:ProgramFiles(x86)}) { $bases += (Join-Path ${env:ProgramFiles(x86)} 'Tencent\QQLive') }
    $found = @()
    foreach ($b in $bases) { if (Test-Path -LiteralPath $b) { $found += @(Get-ChildItem -LiteralPath $b -Recurse -Filter 'DownloadProxy.dll' -File -ErrorAction SilentlyContinue) } }
    if ($found.Count -gt 0) {
      $Dll = ($found | Sort-Object @{ Expression = { $v = $_.Directory.Name; if ($v -match '^\d+(\.\d+)+$') { [version]$v } else { [version]'0.0' } }; Descending = $true }, @{ Expression = { $_.LastWriteTime }; Descending = $true } | Select-Object -First 1).FullName
    }
  }
}
if (-not $Dll -or -not (Test-Path -LiteralPath $Dll)) { Write-Output 'DownloadProxy.dll not found; pass -Dll <path>'; exit 1 }
if (-not (Test-Path -LiteralPath $Root)) { Write-Output "Root not found: $Root"; exit 1 }
$src = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $here 'TsDecryptor.cs')
Add-Type -TypeDefinition $src
Write-Output ("dll=" + $Dll)
[TsDecryptor]::Run($Dll, $Root, $OutDir)