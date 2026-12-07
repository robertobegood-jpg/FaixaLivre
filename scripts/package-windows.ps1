param(
  [Parameter(Mandatory)] [string] $Version,
  [ValidateSet('x64', 'arm64')] [string] $Architecture = 'x64',
  [Parameter(Mandatory)] [string] $SourceDir,
  [Parameter(Mandatory)] [string] $OutputDir,
  [Parameter(Mandatory)] [string] $InnoCompiler,
  [Parameter(Mandatory)] [string] $RuntimeDir
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$source = (Resolve-Path -LiteralPath $SourceDir).Path
$runtime = (Resolve-Path -LiteralPath $RuntimeDir).Path
$compiler = (Resolve-Path -LiteralPath $InnoCompiler).Path
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$out = (Resolve-Path -LiteralPath $OutputDir).Path
$name = "FaixaLivre-$Version-windows-$Architecture"
$portable = Join-Path $out "$name-portatil"
$archive = "$portable.zip"
$setup = Join-Path $out "$name-setup.exe"

foreach ($path in @($portable, $archive, $setup)) {
  if (Test-Path -LiteralPath $path) { throw "Output already exists: $path" }
}
foreach ($file in @('FaixaLivre.exe', 'flutter_windows.dll', 'libmpv-2.dll', 'ypm_qjs.dll', 'tag.dll', 'tag_c.dll', 'licenses\taglib\COPYING.LGPL', 'licenses\taglib\COPYING.MPL', 'licenses\utfcpp\LICENSE', 'data\app.so', 'data\icudtl.dat')) {
  if (-not (Test-Path -LiteralPath (Join-Path $source $file) -PathType Leaf)) {
    throw "Missing build output: $file"
  }
}
New-Item -ItemType Directory -Path $portable | Out-Null
robocopy $source $portable /E /XF '*.pdb' 'YesPlayMusic.exe' 'faixalivre.portable' /XD 'profile' /NFL /NDL /NJH /NJS /NP
if ($LASTEXITCODE -ge 8) { throw "Could not collect the build files: $LASTEXITCODE" }

foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
  Copy-Item -LiteralPath (Join-Path $runtime $dll) -Destination $portable
}
foreach ($file in @('LICENSE', 'THIRD_PARTY_NOTICES.md')) {
  Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $portable
}

$script = Join-Path $repo 'windows\packaging\installer.iss'
& $compiler "/DAppVersion=$Version" "/DAppArch=$Architecture" "/DSourceDir=$portable" "/O$out" "/F$name-setup" $script
if ($LASTEXITCODE -or -not (Test-Path -LiteralPath $setup -PathType Leaf)) {
  throw "Could not build the installer: $LASTEXITCODE"
}
New-Item -ItemType File -Path (Join-Path $portable 'faixalivre.portable') | Out-Null
@'
Extraia o ZIP inteiro e abra FaixaLivre.exe.
O perfil portátil fica na pasta profile, ao lado do executável.
Releases: https://github.com/robertobegood-jpg/FaixaLivre/releases
'@ | Set-Content -LiteralPath (Join-Path $portable 'LEIA-ME.txt') -Encoding utf8
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($portable, $archive, [IO.Compression.CompressionLevel]::Optimal, $false)

Get-Item -LiteralPath $setup, $archive | Select-Object FullName, Length
