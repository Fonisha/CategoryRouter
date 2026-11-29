# Shared helpers for CategoryRouter. Deliberately free of any UI dependencies.

function Get-CategoryConfig {
    param(
        [string]$Path,
        [string]$ExamplePath
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        if ([string]::IsNullOrWhiteSpace($ExamplePath) -or -not (Test-Path -LiteralPath $ExamplePath -PathType Leaf)) {
            throw "Конфиг не найден: $Path"
        }
        Copy-Item -LiteralPath $ExamplePath -Destination $Path -ErrorAction Stop
    }

    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $config -or $null -eq $config.categories -or @($config.categories).Count -eq 0) {
        throw "В конфиге $Path нет ни одной категории."
    }

    $names = @()
    foreach ($category in $config.categories) {
        if ([string]::IsNullOrWhiteSpace($category.name) -or [string]::IsNullOrWhiteSpace($category.path)) {
            throw "У каждой категории должны быть заданы name и path."
        }
        if ($names -icontains $category.name) {
            throw "Имя категории '$($category.name)' встречается дважды."
        }
        $names += $category.name

        foreach ($extension in @($category.extensions)) {
            if (-not $extension.StartsWith('.')) {
                throw "Расширение '$extension' в категории '$($category.name)' должно начинаться с точки."
            }
        }
    }

    return $config
}

function Expand-CategoryPath {
    param([string]$Path)
    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Resolve-ShortcutTarget {
    param([string]$ShortcutPath)

    try {
        $shell = New-Object -ComObject WScript.Shell
        return $shell.CreateShortcut($ShortcutPath).TargetPath
    } catch {
        return $null
    }
}

function Get-UniqueDestination {
    param(
        [string]$Directory,
        [string]$FileName
    )

    $destination = Join-Path $Directory $FileName
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    $extension = [System.IO.Path]::GetExtension($FileName)
    $index = 1

    while (Test-Path -LiteralPath $destination) {
        $destination = Join-Path $Directory ('{0}_{1}{2}' -f $baseName, $index, $extension)
        $index++
    }

    return $destination
}

function Get-CategorySuggestion {
    param(
        [string]$ItemPath,
        $Config
    )

    $extension = [System.IO.Path]::GetExtension($ItemPath)
    if ([string]::IsNullOrEmpty($extension)) { return $null }

    foreach ($category in $Config.categories) {
        if (@($category.extensions) -icontains $extension) {
            return $category
        }
    }

    return $null
}

function Format-ItemSize {
    param([long]$Bytes)

    $culture = [System.Globalization.CultureInfo]::CurrentCulture
    if ($Bytes -ge 1GB) { return '{0} ГБ' -f ($Bytes / 1GB).ToString('0.0', $culture) }
    if ($Bytes -ge 1MB) { return '{0} МБ' -f ($Bytes / 1MB).ToString('0.0', $culture) }
    if ($Bytes -ge 1KB) { return '{0} КБ' -f ($Bytes / 1KB).ToString('0', $culture) }
    return '{0} Б' -f $Bytes
}

function Get-ItemSize {
    param([string]$Path)

    try {
        if (Test-Path -LiteralPath $Path -PathType Container) {
            $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
                    Measure-Object -Property Length -Sum).Sum
            if ($null -eq $sum) { return [long]0 }
            return [long]$sum
        }
        return [long](Get-Item -LiteralPath $Path -Force -ErrorAction Stop).Length
    } catch {
        return [long]0
    }
}

function Test-ItemAgainstCategory {
    param(
        [System.IO.FileInfo]$Item,
        $Category
    )

    if ($Item.PSIsContainer -or $Item.Extension -ieq '.lnk') { return $true }

    $allowed = @($Category.extensions)
    if ($allowed.Count -eq 0) { return $true }

    foreach ($extension in $allowed) {
        if ($Item.Extension -ieq $extension) { return $true }
    }

    return $false
}

function Invoke-RouteItem {
    param(
        [string]$ItemPath,
        $Category,
        [bool]$DryRun
    )

    $item = Get-Item -LiteralPath $ItemPath -ErrorAction Stop
    $targetDirectory = Expand-CategoryPath -Path $Category.path
    $destination = Get-UniqueDestination -Directory $targetDirectory -FileName $item.Name

    $targetNote = ''
    if ($item.Extension -ieq '.lnk') {
        $linkTarget = Resolve-ShortcutTarget -ShortcutPath $item.FullName
        if (-not [string]::IsNullOrWhiteSpace($linkTarget)) {
            $targetNote = " [ярлык -> $linkTarget]"
        }
    }

    if (-not (Test-ItemAgainstCategory -Item $item -Category $Category)) {
        return [pscustomobject]@{
            Status      = 'Skipped'
            Message     = "ПРОПУЩЕНО: $($item.Name) не подходит под расширения категории '$($Category.name)'"
            Source      = $item.FullName
            Destination = $null
            CreatedDir  = $false
        }
    }

    $createdDirectory = $false
    if (-not (Test-Path -LiteralPath $targetDirectory -PathType Container)) {
        if ($DryRun) {
            return [pscustomobject]@{
                Status      = 'DryRun'
                Message     = "DRY-RUN: создать $targetDirectory и переместить $($item.Name)$targetNote -> $destination"
                Source      = $item.FullName
                Destination = $null
                CreatedDir  = $false
            }
        }
        New-Item -ItemType Directory -Path $targetDirectory -Force -ErrorAction Stop | Out-Null
        $createdDirectory = $true
    }

    if ($DryRun) {
        return [pscustomobject]@{
            Status      = 'DryRun'
            Message     = "DRY-RUN: $($item.Name)$targetNote -> $destination"
            Source      = $item.FullName
            Destination = $null
            CreatedDir  = $false
        }
    }

    Move-Item -LiteralPath $item.FullName -Destination $destination -ErrorAction Stop
    return [pscustomobject]@{
        Status      = 'Moved'
        Message     = "ПЕРЕМЕЩЕНО: $($item.Name)$targetNote -> $destination"
        Source      = $item.FullName
        Destination = $destination
        CreatedDir  = $createdDirectory
    }
}

function Invoke-UndoRoute {
    param(
        [string]$Destination,
        [string]$Source,
        [bool]$RemoveEmptyDirectory
    )

    if (-not (Test-Path -LiteralPath $Destination)) {
        throw "Объект для отмены не найден: $Destination"
    }

    $sourceDirectory = Split-Path -Parent $Source
    if (-not (Test-Path -LiteralPath $sourceDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $sourceDirectory -Force | Out-Null
    }

    $restorePath = Get-UniqueDestination -Directory $sourceDirectory -FileName (Split-Path -Leaf $Source)
    Move-Item -LiteralPath $Destination -Destination $restorePath -ErrorAction Stop

    if ($RemoveEmptyDirectory) {
        $oldDirectory = Split-Path -Parent $Destination
        if (Test-Path -LiteralPath $oldDirectory -PathType Container) {
            if (@(Get-ChildItem -LiteralPath $oldDirectory -Force).Count -eq 0) {
                Remove-Item -LiteralPath $oldDirectory -Force -ErrorAction SilentlyContinue
            }
        }
    }

    return [pscustomobject]@{
        Message      = "ОТМЕНЕНО: $(Split-Path -Leaf $Destination) -> $restorePath"
        RestoredPath = $restorePath
    }
}
