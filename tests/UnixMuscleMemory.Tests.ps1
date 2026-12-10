$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\..\PSforMuscleMemory.psd1" -Force

function Assert-Equal($actual, $expected) {
    if ($actual -cne $expected) { throw "Expected [$expected], got [$actual]" }
}
function Assert-True($condition, $message) {
    if (-not $condition) { throw $message }
}
function Assert-Rejected($line) {
    $rejected = $false
    try { ConvertFrom-MuscleMemoryCommand $line -Shell Bash | Out-Null } catch { $rejected = $true }
    if (-not $rejected) { throw "Expected rejection: $line" }
}

foreach ($shell in 'Bash', 'Zsh') {
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'ls -la' -Shell $shell) "Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath '.' -Force"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'ls -al /tmp' -Shell $shell) "Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath '/tmp' -Force"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'cat "a b"' -Shell $shell) "Microsoft.PowerShell.Management\Get-Content -LiteralPath 'a b'"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'pwd' -Shell $shell) 'Microsoft.PowerShell.Management\Get-Location'
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'rm -fr folder' -Shell $shell) "Microsoft.PowerShell.Management\Remove-Item -LiteralPath 'folder' -Recurse -Force -WhatIf"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'rm -r -f folder' -Shell $shell) "Microsoft.PowerShell.Management\Remove-Item -LiteralPath 'folder' -Recurse -Force -WhatIf"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'cp -R src dst' -Shell $shell) "Microsoft.PowerShell.Management\Copy-Item -LiteralPath 'src' -Destination 'dst' -Recurse -WhatIf"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand "mv 'a''b' dst" -Shell $shell) "Microsoft.PowerShell.Management\Move-Item -LiteralPath 'a''b' -Destination 'dst' -WhatIf"
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'Get-Location' -Shell $shell) 'Get-Location'
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'rm folder' -Shell $shell) 'rm folder'
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'ls' -Shell $shell) 'ls'
    Assert-Equal (ConvertFrom-MuscleMemoryCommand 'LS -la' -Shell $shell) 'LS -la'
}
Assert-Equal (ConvertFrom-MuscleMemoryCommand 'ls -la') 'ls -la'
Assert-Equal (ConvertFrom-MuscleMemoryCommand 'dir /b' -Shell Cmd) "Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath '.' -Name"
foreach ($codePoint in 0x2018, 0x2019, 0x201A, 0x201B) {
    $path = "a$([char]$codePoint); Write-Output unexpected"
    $rewrite = ConvertFrom-MuscleMemoryCommand "rm -rf `"$path`"" -Shell Bash
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($rewrite, [ref]$tokens, [ref]$errors)
    $commands = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true))
    Assert-True ($errors.Count -eq 0 -and $commands.Count -eq 1) 'A quoted path escaped the preview.'
    Assert-Equal $commands[0].CommandElements[2].Value $path
    Assert-Equal $commands[0].CommandElements[-1].ParameterName 'WhatIf'
}

@(
    'ls -l',
    'ls -la *.txt',
    'cat ~/file',
    'cat $file',
    'cat "file $name"',
    'cat file | Out-Null',
    'cat file > output',
    'grep -i pattern file',
    'grep pattern',
    'rm -rf *',
    'rm -rf folder; Get-Location',
    'rm -rf folder -WhatIf:$false',
    'rm -rf folder other',
    'rm -rf (Get-Item folder)',
    'cp -r src',
    'mv src dst -Force',
    '& mv src dst'
) | ForEach-Object { Assert-Rejected $_ }

$fixture = Join-Path ([System.IO.Path]::GetTempPath()) ("PSforMuscleMemory-Unix-" + [guid]::NewGuid())
$originalLocation = Get-Location
try {
    New-Item -ItemType Directory -Path (Join-Path $fixture 'folder') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fixture 'folder/file.txt') -Value @('Alpha', 'alpha', 'beta')
    Set-Content -LiteralPath (Join-Path $fixture '.hidden') -Value 'hidden'
    Set-Location -LiteralPath $fixture

    $listing = @(& ([scriptblock]::Create((ConvertFrom-MuscleMemoryCommand 'ls -la' -Shell Bash))))
    Assert-True ($listing.Name -contains '.hidden') 'ls -la must include hidden entries.'
    $lines = @(& ([scriptblock]::Create((ConvertFrom-MuscleMemoryCommand 'cat folder/file.txt' -Shell Bash))))
    Assert-Equal ($lines -join '|') 'Alpha|alpha|beta'
    $matches = @(& ([scriptblock]::Create((ConvertFrom-MuscleMemoryCommand 'grep ^a folder/file.txt' -Shell Bash))))
    Assert-Equal ($matches -join '|') 'alpha'
    $absolute = (Join-Path $fixture 'folder/file.txt').Replace("'", "''")
    $lines = @(& ([scriptblock]::Create((ConvertFrom-MuscleMemoryCommand "cat '$absolute'" -Shell Bash))))
    Assert-Equal ($lines -join '|') 'Alpha|alpha|beta'
    $location = & ([scriptblock]::Create((ConvertFrom-MuscleMemoryCommand 'pwd' -Shell Bash)))
    Assert-Equal $location.Path $fixture

    $WhatIfPreference = $false
    $PSDefaultParameterValues['*:WhatIf'] = $false
    foreach ($line in 'rm -rf folder', 'cp -r folder copied', 'mv folder moved') {
        $translation = ConvertFrom-MuscleMemoryCommand $line -Shell Bash
        Assert-True ($translation.EndsWith(' -WhatIf')) "Missing explicit WhatIf: $line"
        & ([scriptblock]::Create($translation))
    }
    Assert-True (Test-Path -LiteralPath 'folder/file.txt') 'A preview changed the source.'
    Assert-True (-not (Test-Path -LiteralPath 'copied')) 'Copy preview created a destination.'
    Assert-True (-not (Test-Path -LiteralPath 'moved')) 'Move preview created a destination.'
} finally {
    $PSDefaultParameterValues.Remove('*:WhatIf')
    Set-Location -LiteralPath $originalLocation.Path
    Remove-Item -LiteralPath $fixture -Recurse -Force
}

if (-not (Get-Module PSReadLine)) { Import-Module PSReadLine -MinimumVersion 2.2 }
$original = Get-PSReadLineKeyHandler -Chord Enter
try {
    Enable-PSforMuscleMemory -Shell Bash
    $state = [pscustomobject]@{ Line = ''; Rewrites = 0; Accepts = 0 }
    & (Get-Module PSforMuscleMemory) {
        param($state)
        Invoke-MuscleMemoryLine 'rm -rf folder' {
            param($replacement)
            $state.Line = $replacement
            $state.Rewrites++
        } { $state.Accepts++ }
        Invoke-MuscleMemoryLine $state.Line { $state.Rewrites++ } { $state.Accepts++ }
    } $state
    Assert-True ($state.Rewrites -eq 1 -and $state.Accepts -eq 1) 'The two-Enter flow must review before accepting.'
    $state = [pscustomobject]@{ Rewrites = 0; Accepts = 0 }
    $rejected = $false
    try {
        & (Get-Module PSforMuscleMemory) {
            param($state)
            Invoke-MuscleMemoryLine 'rm -rf *' { $state.Rewrites++ } { $state.Accepts++ }
        } $state
    } catch { $rejected = $true }
    Assert-True ($rejected -and $state.Rewrites -eq 0 -and $state.Accepts -eq 0) 'An unsupported shortcut must not be accepted.'
    $rejected = $false
    try { Enable-PSforMuscleMemory -Shell Cmd } catch { $rejected = $true }
    Assert-True $rejected 'Changing modes while enabled must be rejected.'
    Disable-PSforMuscleMemory
    Assert-Equal (Get-PSReadLineKeyHandler -Chord Enter).Function $original.Function
    Enable-PSforMuscleMemory -Shell Zsh
    Disable-PSforMuscleMemory
    Enable-PSforMuscleMemory
    $cmdMode = & (Get-Module PSforMuscleMemory) { $script:sourceShell }
    Assert-Equal $cmdMode 'Cmd'
    Disable-PSforMuscleMemory
} finally {
    Disable-PSforMuscleMemory
    Set-PSReadLineKeyHandler -Chord Enter -Function $original.Function
}

Write-Host 'Unix muscle-memory tests passed.'
