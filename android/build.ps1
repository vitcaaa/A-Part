param([switch]$Debug)
$ErrorActionPreference = 'Stop'

$work = Join-Path ([IO.Path]::GetTempPath()) 'APart-android'
$project = Join-Path $work 'project'
New-Item -ItemType Directory -Force $project | Out-Null

function Copy-Tree([string]$from, [string]$to, [string[]]$options) {
    robocopy $from $to /MIR /MT:32 /NFL /NDL /NJH /NJS /NP @options | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Could not copy $from" }
}
Copy-Tree $PSScriptRoot $project @('/XD', 'sdk', 'build', '.gradle', '.kotlin', '/XF', '*.apk', 'local.properties')

$sdk = $env:ANDROID_HOME
if (-not $sdk -or -not (Test-Path (Join-Path $sdk 'platforms'))) {
    if (-not (Test-Path (Join-Path $PSScriptRoot 'sdk\platforms'))) { throw 'The Android SDK was not found. Set ANDROID_HOME.' }
    $sdk = Join-Path $work 'sdk'
    foreach ($part in 'platforms\android-37.2', 'build-tools\36.0.0', 'platform-tools', 'licenses') {
        $from = Join-Path $PSScriptRoot "sdk\$part"
        $to = Join-Path $sdk $part
        if ((Test-Path $to) -or -not (Test-Path $from)) { continue }
        Write-Host "Copying the Android SDK: $part..."
        Copy-Tree $from "$to.part" @()
        Move-Item "$to.part" $to
    }
}

$saved = $env:ANDROID_HOME, $env:GRADLE_USER_HOME
$env:ANDROID_HOME = $sdk
$env:GRADLE_USER_HOME = Join-Path $work 'gradle'
Push-Location $project
try {
    $type = if ($Debug) { 'debug' } else { 'release' }
    $ErrorActionPreference = 'Continue'
    & .\gradlew.bat --no-daemon --console=plain -q "assemble$type"
    if ($LASTEXITCODE -ne 0) { throw 'The build failed.' }
    $target = Join-Path $PSScriptRoot "A$([char]0x2215)Part$(if ($Debug) { '-debug' }).apk"
    Copy-Item (Join-Path $project "app\build\outputs\apk\$type\app-$type.apk") $target -Force
    Write-Host "Done: $target ($([math]::Round((Get-Item $target).Length / 1MB, 1)) MB)"
} finally {
    Pop-Location
    $env:ANDROID_HOME, $env:GRADLE_USER_HOME = $saved
}
