param([string]$Repo = 'apart-ios-build', [switch]$Screenshots, [string]$Message = 'Update the A/Part iOS project')
$ErrorActionPreference = 'Stop'

function Run([string]$exe) {
    $ErrorActionPreference = 'Continue'
    & $exe @args
    if ($LASTEXITCODE -ne 0) { throw "$exe $($args[0]) $($args[1]) failed ($LASTEXITCODE)" }
}

foreach ($tool in 'git', 'gh') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool was not found." } }
$user = Run gh api user --jq .login
$full = "$user/$Repo"
Write-Host "Repository: $full"

$clone = Join-Path ([IO.Path]::GetTempPath()) ('APart-ios-' + [guid]::NewGuid().ToString('N'))
try {
    $exists = $true
    try { Run gh repo view $full --json name | Out-Null } catch { $exists = $false }
    if (-not $exists) { Run gh repo create $full --private | Out-Null }
    Run gh repo clone $full $clone
    robocopy (Join-Path $PSScriptRoot 'APart') $clone /MIR /XD .git build ThirdParty APart.xcodeproj /XF Info.plist /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw 'The project could not be copied.' }
    Push-Location $clone
    try {
        Run git -c core.autocrlf=false add --all
        git diff --cached --quiet
        if ($LASTEXITCODE -ne 0) {
            Run git -c user.name=$user -c "user.email=$user@users.noreply.github.com" commit --quiet -m $Message
            Run git push --quiet origin HEAD:main
        }
        $workflow = if ($Screenshots) { 'screenshots.yml' } else { 'build-ios.yml' }
        $last = Run gh run list -R $full --workflow $workflow --limit 1 --json databaseId --jq '.[0].databaseId // 0'
        Run gh workflow run $workflow -R $full --ref main
        $id = $null
        for ($i = 0; $i -lt 24 -and -not $id; $i++) {
            Start-Sleep 5
            $now = Run gh run list -R $full --workflow $workflow --limit 1 --json databaseId --jq '.[0].databaseId // 0'
            if ($now -ne '0' -and $now -ne $last) { $id = $now }
        }
        if (-not $id) { throw 'GitHub Actions did not start the build within two minutes.' }
        Write-Host "Building: https://github.com/$full/actions/runs/$id"
        gh run watch $id -R $full --exit-status --interval 15 | Out-Null
        $ok = $LASTEXITCODE -eq 0
        $download = Join-Path $clone 'result'
        if ($Screenshots) {
            Run gh run download $id -R $full --name APart-screenshots --dir $download
            $target = Join-Path $PSScriptRoot 'screenshots'
            New-Item -ItemType Directory -Force $target | Out-Null
            Copy-Item (Join-Path $download '*') $target -Force
        } elseif ($ok) {
            Run gh run download $id -R $full --name APart-iOS-IPA --dir $download
            $target = Join-Path $PSScriptRoot "A$([char]0x2215)Part.ipa"
            Copy-Item (Join-Path $download 'APart-unsigned.ipa') $target -Force
        }
        if (-not $ok) { throw "The build failed: https://github.com/$full/actions/runs/$id" }
        Write-Host "Done: $target"
    } finally { Pop-Location }
} finally {
    Remove-Item $clone -Recurse -Force -ErrorAction SilentlyContinue
}
