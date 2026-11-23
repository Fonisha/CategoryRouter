<#
    Minimal smoke tests: no external modules required.
    Run with: powershell.exe -File .\tests\CategoryRouter.Tests.ps1
#>
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $root 'CategoryRouter.ps1'
$configPath = Join-Path $root 'categories.example.json'

# 1. The main script must parse without syntax errors.
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors) | Out-Null
if ($parseErrors.Count -gt 0) {
    throw "CategoryRouter.ps1 has $($parseErrors.Count) syntax error(s): $($parseErrors[0].Message)"
}
Write-Host '[OK] PowerShell script parses cleanly'

# 2. Example config must be valid JSON with unique category names.
$config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (@($config.categories).Count -lt 1) { throw 'Config has no categories' }

$names = @($config.categories | ForEach-Object { $_.name })
if (@($names | Select-Object -Unique).Count -ne $names.Count) { throw 'Category names must be unique' }

foreach ($category in $config.categories) {
    if ([string]::IsNullOrWhiteSpace($category.name)) { throw 'Empty category name' }
    if ([string]::IsNullOrWhiteSpace($category.path)) { throw "Empty path for category '$($category.name)'" }
}
Write-Host "[OK] Config is valid ($($names.Count) categories)"

# 3. Every declared extension must start with a dot.
foreach ($category in $config.categories) {
    foreach ($extension in @($category.extensions)) {
        if (-not $extension.StartsWith('.')) {
            throw "Extension '$extension' in category '$($category.name)' must start with a dot"
        }
    }
}
Write-Host '[OK] All extensions are well formed'

Write-Host 'All checks passed.'
