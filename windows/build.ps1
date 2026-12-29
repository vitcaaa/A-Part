param([string]$Out, [switch]$SkipSigned, [string]$Wdk = $env:APART_WDK)
if (-not $Out) { $Out = Join-Path $PSScriptRoot ('A' + [char]0x2215 + 'Part.exe') }
$ErrorActionPreference = 'Stop'

$build = Join-Path ([IO.Path]::GetTempPath()) ("APart-build-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $build | Out-Null

function Find-Kit([string]$name) {
    $hit = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^10\.' } | Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName "x64\$name" } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $hit) { throw "$name was not found. Install the Windows SDK." }
    $hit
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = if (Test-Path $vswhere) { & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath }
if (-not $vs) { throw 'The C++ compiler was not found. Install Visual Studio Build Tools with the C++ workload.' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'

function Invoke-Vc([string]$dir, [string]$command) {
    $cmd = Join-Path $dir 'run.cmd'
    Set-Content -Encoding Ascii $cmd "@call `"$vcvars`" >nul 2>&1`r`n@$command"
    Push-Location $dir
    try { $log = & cmd.exe /d /c .\run.cmd } finally { Pop-Location }
    $log | Where-Object { $_ -match '(error|warning) ' } | Select-Object -Unique -First 60 | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "Build step failed in $dir" }
}

function Build-Menu([string]$dir, [string]$target) {
    Invoke-Vc $dir 'cl /nologo /LD /O2 /MT /utf-8 /EHsc /W3 /DUNICODE /D_UNICODE APartMenu.cpp /link /DEF:APartMenu.def /OUT:APartMenu.dll'
    Copy-Item (Join-Path $dir 'APartMenu.dll') $target
    $pkg = Join-Path $dir 'pkg'
    New-Item -ItemType Directory $pkg | Out-Null
    Copy-Item (Join-Path $dir 'Assets') $pkg -Recurse
    $xml = [IO.File]::ReadAllText((Join-Path $dir 'AppxManifest.xml')).Replace('__VERSION__', $version)
    [IO.File]::WriteAllText((Join-Path $pkg 'AppxManifest.xml'), $xml)
    & (Find-Kit 'makeappx.exe') pack /d $pkg /p (Join-Path $target 'APartMenu.msix') /nv /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'makeappx failed.' }
}

function Get-SourceHash([string]$dir) {
    $text = foreach ($f in 'display.cpp', 'edid.h') { [IO.File]::ReadAllText((Join-Path $dir $f)).Replace("`r", '') }
    $sha = [Security.Cryptography.SHA256]::Create()
    [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text -join "`n"))).Replace('-', '')
}

function Build-Display([string]$dir, [string]$target) {
    $kit = $Wdk, "${env:ProgramFiles(x86)}\Windows Kits\10" | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'Include\wdf\umdf\2.21\wdf.h')) } | Select-Object -First 1
    $idd = if ($kit) { Get-ChildItem (Join-Path $kit 'Include\*\um\iddcx\1.2\IddCx.h') -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1 }
    $prebuilt = Join-Path $PSScriptRoot 'display\prebuilt'
    $hash = Get-SourceHash $dir
    if ($idd) {
        $um = $idd.Directory.Parent.Parent.FullName
        $sdk = $idd.Directory.Parent.Parent.Parent.Name
        $env:APART_INCLUDE = "$kit\Include\wdf\umdf\2.21;$($idd.DirectoryName);$um;$(Join-Path (Split-Path $um) 'shared')"
        Invoke-Vc $dir ('set "INCLUDE=%APART_INCLUDE%;%INCLUDE%" && cl /nologo /LD /O2 /MT /utf-8 /EHs-c- /GR- /std:c++20 /Zc:strictStrings- /W4 /wd4324 /wd4471 /guard:cf /DUNICODE /D_UNICODE ' +
            '/DUMDF_DRIVER /DUMDF_VERSION_MAJOR=2 /DUMDF_VERSION_MINOR=21 /DUMDF_MINIMUM_VERSION_REQUIRED=21 /DIDDCX_VERSION_MAJOR=1 /DIDDCX_VERSION_MINOR=2 /DIDDCX_MINIMUM_VERSION_REQUIRED=2 ' +
            'display.cpp /Fe:APartDisplay.dll /link /guard:cf /OPT:REF /OPT:ICF ' +
            "`"$kit\Lib\wdf\umdf\x64\2.21\WdfDriverStubUm.lib`" `"$kit\Lib\$sdk\um\x64\iddcx\1.2\iddcxstub.lib`" d3d11.lib dxgi.lib avrt.lib advapi32.lib ntdll.lib")
        New-Item -ItemType Directory -Force $prebuilt | Out-Null
        Copy-Item (Join-Path $dir 'APartDisplay.dll') $prebuilt -Force
        [IO.File]::WriteAllText((Join-Path $prebuilt 'sources.sha256'), $hash)
        Copy-Item (Join-Path $dir 'APartDisplay.dll') $target
    } else {
        $made = Join-Path $prebuilt 'sources.sha256'
        if (-not (Test-Path -LiteralPath $made) -or [IO.File]::ReadAllText($made).Trim() -ne $hash) {
            throw 'The sources of the virtual display were changed: the Windows Driver Kit is required to compile them.'
        }
        Copy-Item -LiteralPath (Join-Path $prebuilt 'APartDisplay.dll') $target
    }
    $inf = [IO.File]::ReadAllText((Join-Path $dir 'APartDisplay.inf')).Replace('__VERSION__', "$($now.ToString('MM\/dd\/yyyy')),$version")
    [IO.File]::WriteAllText((Join-Path $target 'APartDisplay.inf'), $inf)
    $check = if ($kit) { Get-ChildItem (Join-Path $kit 'Tools\*\x64\infverif.exe') -ErrorAction SilentlyContinue | Select-Object -Last 1 }
    if ($check) {
        $said = & $check.FullName /w (Join-Path $target 'APartDisplay.inf')
        if ($LASTEXITCODE -ne 0) { throw "The driver .inf is not valid: $said" }
    }
}

function Protect-Files([string]$target) {
    $cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=APart' -FriendlyName 'A/Part package signing' `
        -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -CertStoreLocation 'Cert:\CurrentUser\My' `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}') -NotAfter $now.AddYears(30)
    try {
        Export-Certificate -Cert $cert -FilePath (Join-Path $target 'APart.cer') | Out-Null
        $sign = { & (Find-Kit 'signtool.exe') sign /q /fd SHA256 /s My /sha1 $cert.Thumbprint $args[0] | Out-Null; if ($LASTEXITCODE -ne 0) { throw "signtool failed: $($args[0])" } }
        & $sign (Join-Path $target 'APartMenu.msix')
        & $sign (Join-Path $target 'APartDisplay.dll')
        $cdf = '[CatalogHeader]', 'Name=APartDisplay.cat', 'CatalogVersion=2', 'HashAlgorithms=SHA256', 'EncodingType=0x00010001',
            'CATATTR1=0x10010001:OS:_v100_X64', 'CATATTR2=0x10010001:HWID1:apartdisplay', '[CatalogFiles]'
        foreach ($f in 'APartDisplay.inf', 'APartDisplay.dll') { $cdf += "<HASH>$f=$f"; $cdf += "<HASH>${f}ATTR1=0x10010001:File:$($f.ToLower())", "<HASH>${f}ATTR2=0x10010001:OSAttr:2:10.0" }
        Set-Content -Encoding Ascii (Join-Path $target 'display.cdf') $cdf
        Push-Location $target
        try { $log = & (Find-Kit 'makecat.exe') -v display.cdf } finally { Pop-Location }
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $target 'APartDisplay.cat'))) { throw "makecat failed: $log" }
        & $sign (Join-Path $target 'APartDisplay.cat')
    } finally {
        Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue
        Remove-Item "Cert:\CurrentUser\CA\$($cert.Thumbprint)" -ErrorAction SilentlyContinue
    }
}

try {
    Copy-Item (Join-Path $PSScriptRoot 'src') $build -Recurse
    Copy-Item (Join-Path $PSScriptRoot 'menu') $build -Recurse
    Copy-Item (Join-Path $PSScriptRoot 'display') $build -Recurse
    $src = Join-Path $build 'src'
    $define = ''
    $now = Get-Date
    $version = "2.0.$([int]($now - [datetime]'2026-01-01').TotalDays).$($now.Hour * 60 + $now.Minute)"
    if ($SkipSigned) { $define = '/DNO_SIGNED' }
    else {
        $signed = Join-Path $src 'signed'
        New-Item -ItemType Directory $signed | Out-Null
        Write-Host 'Building the Windows 11 menu package...'
        Build-Menu (Join-Path $build 'menu') $signed
        Write-Host 'Building the virtual display...'
        Build-Display (Join-Path $build 'display') $signed
        Protect-Files $signed
        if ($env:APART_KEEP_SIGNED) { Copy-Item $signed $env:APART_KEEP_SIGNED -Recurse -Force }
    }
    Write-Host 'Building the program...'
    Invoke-Vc $src ("rc /nologo $define app.rc && cl /nologo /MP /O2 /GL /MT /utf-8 /EHsc /std:c++20 /permissive- /W3 /guard:cf /DUNICODE /D_UNICODE *.cpp app.res /Fe:APart.exe " +
        '/link /LTCG /OPT:REF /OPT:ICF /guard:cf /SUBSYSTEM:WINDOWS /MANIFEST:NO /DELAYLOAD:mfplat.dll delayimp.lib')
    Copy-Item (Join-Path $src 'APart.exe') -Destination $Out -Force
    Write-Host "Done: $Out ($([math]::Round((Get-Item -LiteralPath $Out).Length / 1KB)) KB)"
} finally {
    Remove-Item $build -Recurse -Force -ErrorAction SilentlyContinue
}
