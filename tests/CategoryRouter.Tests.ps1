# Smoke and behaviour checks for CategoryRouter. No external modules required.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\CategoryRouter.Core.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

# Every script in the project must parse without syntax errors.
$scripts = Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File
foreach ($script in $scripts) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors) | Out-Null
    Assert-True ($errors.Count -eq 0) "$($script.Name): $($errors[0].Message)"
}
Write-Host "[OK] $($scripts.Count) PowerShell files parse cleanly"

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('categoryrouter-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

try {
    # Config loading, creation from example and validation.
    $configPath = Join-Path $tempRoot 'categories.json'
    $examplePath = Join-Path $root 'categories.example.json'
    $config = Get-CategoryConfig -Path $configPath -ExamplePath $examplePath
    Assert-True (Test-Path -LiteralPath $configPath) 'Config was not created from the example'
    Assert-True (@($config.categories).Count -ge 6) 'Unexpected category count'

    $invalidPath = Join-Path $tempRoot 'invalid.json'
    '{"categories":[{"name":"A","path":"C:\\tmp","extensions":[".txt"]},{"name":"A","path":"C:\\tmp2","extensions":[]}]}' |
        Set-Content -LiteralPath $invalidPath -Encoding UTF8
    $threw = $false
    try { Get-CategoryConfig -Path $invalidPath -ExamplePath $examplePath | Out-Null } catch { $threw = $true }
    Assert-True $threw 'Duplicate category names should be rejected'

    $testConfig = [pscustomobject]@{
        categories = @(
            [pscustomobject]@{ name = 'Docs';  path = (Join-Path $tempRoot 'docs');  extensions = @('.txt', '.md') }
            [pscustomobject]@{ name = 'Other'; path = (Join-Path $tempRoot 'other'); extensions = @() }
        )
    }

    # Collision-safe destination names.
    New-Item -ItemType Directory -Path $testConfig.categories[0].path -Force | Out-Null
    'occupied' | Set-Content -LiteralPath (Join-Path $testConfig.categories[0].path 'note.txt') -Encoding UTF8
    $unique = Get-UniqueDestination -Directory $testConfig.categories[0].path -FileName 'note.txt'
    Assert-True ((Split-Path -Leaf $unique) -eq 'note_1.txt') 'Collision suffix was not applied'

    # Suggestions by extension.
    $suggested = Get-CategorySuggestion -ItemPath (Join-Path $tempRoot 'readme.md') -Config $testConfig
    Assert-True ($suggested.name -eq 'Docs') 'Extension suggestion failed'
    Assert-True ($null -eq (Get-CategorySuggestion -ItemPath (Join-Path $tempRoot 'video.zzz') -Config $testConfig)) 'Unknown extension must not suggest a category'
    Write-Host '[OK] Config validation, collision handling and suggestions'

    # Dry run does not move anything; real run does; undo restores.
    $source = Join-Path $tempRoot 'report.txt'
    'payload' | Set-Content -LiteralPath $source -Encoding UTF8

    $preview = Invoke-RouteItem -ItemPath $source -Category $testConfig.categories[0] -DryRun $true
    Assert-True ($preview.Status -eq 'DryRun') 'Dry run status is wrong'
    Assert-True (Test-Path -LiteralPath $source) 'Dry run must not move the file'

    $moved = Invoke-RouteItem -ItemPath $source -Category $testConfig.categories[0] -DryRun $false
    Assert-True ($moved.Status -eq 'Moved') 'Routing failed'
    Assert-True (Test-Path -LiteralPath $moved.Destination) 'Destination file is missing'

    $undone = Invoke-UndoRoute -Destination $moved.Destination -Source $source -RemoveEmptyDirectory $false
    Assert-True (Test-Path -LiteralPath $undone.RestoredPath) 'Undo did not restore the file'

    # Extension filter blocks incompatible files.
    $binary = Join-Path $tempRoot 'image.bin'
    'data' | Set-Content -LiteralPath $binary -Encoding UTF8
    $skipped = Invoke-RouteItem -ItemPath $binary -Category $testConfig.categories[0] -DryRun $false
    Assert-True ($skipped.Status -eq 'Skipped') 'Incompatible extension should be skipped'
    Write-Host '[OK] Route, dry-run, undo and extension filter'

    # Size formatting returns a readable unit.
    $formatted = Format-ItemSize -Bytes 1536
    Assert-True ($formatted -like '*КБ*') "Unexpected size format: $formatted"
    Write-Host '[OK] Size formatting'
} finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host 'All checks passed.'
