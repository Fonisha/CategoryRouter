<#
.SYNOPSIS
    CategoryRouter - drag-and-drop organizer for Windows files, folders and shortcuts.
.DESCRIPTION
    Reads a JSON config with categories (name, path, extensions) and moves selected
    items into the matching category folder. Supports dry-run and safe name collisions.
.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\CategoryRouter.ps1
.EXAMPLE
    powershell.exe -File .\CategoryRouter.ps1 -ConfigPath C:\configs\my.json
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'categories.json')
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:ConfigPath = $ConfigPath
$script:Config = $null
$script:LogPath = Join-Path $PSScriptRoot 'CategoryRouter.log'

function Write-Log {
    param([string]$Message)

    $line = '[{0}] {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message
    try {
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        # Logging must never break the UI.
    }
    return $line
}

function Get-CategoryConfig {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Конфиг не найден: $Path`nСкопируйте categories.example.json в categories.json и укажите свои папки."
    }

    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $config -or $null -eq $config.categories -or @($config.categories).Count -eq 0) {
        throw "В конфиге $Path нет ни одной категории."
    }

    foreach ($category in $config.categories) {
        if ([string]::IsNullOrWhiteSpace($category.name) -or [string]::IsNullOrWhiteSpace($category.path)) {
            throw "У каждой категории должны быть заданы 'name' и 'path'."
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
        $shortcut = $shell.CreateShortcut($ShortcutPath)
        return $shortcut.TargetPath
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
    $index = 1
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    $extension = [System.IO.Path]::GetExtension($FileName)

    while (Test-Path -LiteralPath $destination) {
        $destination = Join-Path $Directory ('{0}_{1}{2}' -f $baseName, $index, $extension)
        $index++
    }

    return $destination
}

function Test-ItemAgainstCategory {
    param(
        [System.IO.FileInfo]$Item,
        $Category
    )

    if ($Item.PSIsContainer -or $Item.Extension -ieq '.lnk') {
        return $true
    }

    $allowed = @($Category.extensions)
    if ($allowed.Count -eq 0) {
        return $true
    }

    foreach ($extension in $allowed) {
        if ($Item.Extension -ieq $extension) {
            return $true
        }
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

    if (-not (Test-Path -LiteralPath $targetDirectory -PathType Container)) {
        if ($DryRun) {
            return "DRY-RUN: создать папку $targetDirectory и переместить $($item.Name)$targetNote -> $destination"
        }
        New-Item -ItemType Directory -Path $targetDirectory -Force -ErrorAction Stop | Out-Null
    }

    if (-not (Test-ItemAgainstCategory -Item $item -Category $Category)) {
        return "ПРОПУЩЕНО: $($item.Name) не подходит под расширения категории '$($Category.name)'"
    }

    if ($DryRun) {
        return "DRY-RUN: $($item.Name)$targetNote -> $destination"
    }

    Move-Item -LiteralPath $item.FullName -Destination $destination -ErrorAction Stop
    return "ПЕРЕМЕЩЕНО: $($item.Name)$targetNote -> $destination"
}

function Show-ErrorDialog {
    param([string]$Message)
    [System.Windows.Forms.MessageBox]::Show(
        $Message,
        'CategoryRouter - ошибка',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
}

try {
    $script:Config = Get-CategoryConfig -Path $script:ConfigPath
} catch {
    Show-ErrorDialog -Message $_.Exception.Message
    return
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'CategoryRouter - раскладка по категориям'
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Size = New-Object System.Drawing.Size(820, 560)
$form.MinimumSize = New-Object System.Drawing.Size(640, 460)
$form.AllowDrop = $true

$hint = New-Object System.Windows.Forms.Label
$hint.Location = New-Object System.Drawing.Point(16, 14)
$hint.Size = New-Object System.Drawing.Size(760, 24)
$hint.Text = 'Перетащите файлы, папки или ярлыки в список либо добавьте их кнопками.'
$form.Controls.Add($hint)

$itemList = New-Object System.Windows.Forms.ListBox
$itemList.Location = New-Object System.Drawing.Point(16, 44)
$itemList.Size = New-Object System.Drawing.Size(470, 330)
$itemList.AllowDrop = $true
$itemList.SelectionMode = [System.Windows.Forms.SelectionMode]::MultiExtended
$form.Controls.Add($itemList)

$addFilesButton = New-Object System.Windows.Forms.Button
$addFilesButton.Location = New-Object System.Drawing.Point(500, 44)
$addFilesButton.Size = New-Object System.Drawing.Size(280, 34)
$addFilesButton.Text = 'Добавить файлы...'
$form.Controls.Add($addFilesButton)

$addFolderButton = New-Object System.Windows.Forms.Button
$addFolderButton.Location = New-Object System.Drawing.Point(500, 86)
$addFolderButton.Size = New-Object System.Drawing.Size(280, 34)
$addFolderButton.Text = 'Добавить папку...'
$form.Controls.Add($addFolderButton)

$categoryLabel = New-Object System.Windows.Forms.Label
$categoryLabel.Location = New-Object System.Drawing.Point(500, 134)
$categoryLabel.Size = New-Object System.Drawing.Size(280, 20)
$categoryLabel.Text = 'Категория:'
$form.Controls.Add($categoryLabel)

$categoryCombo = New-Object System.Windows.Forms.ComboBox
$categoryCombo.Location = New-Object System.Drawing.Point(500, 156)
$categoryCombo.Size = New-Object System.Drawing.Size(280, 28)
$categoryCombo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$categoryCombo.DisplayMember = 'name'
$categoryCombo.DataSource = @($script:Config.categories | Sort-Object -Property name)
if ($categoryCombo.Items.Count -gt 0) { $categoryCombo.SelectedIndex = 0 }
$form.Controls.Add($categoryCombo)

$dryRunCheck = New-Object System.Windows.Forms.CheckBox
$dryRunCheck.Location = New-Object System.Drawing.Point(500, 200)
$dryRunCheck.Size = New-Object System.Drawing.Size(280, 24)
$dryRunCheck.Text = 'Тестовый режим (ничего не перемещать)'
$form.Controls.Add($dryRunCheck)

$routeButton = New-Object System.Windows.Forms.Button
$routeButton.Location = New-Object System.Drawing.Point(500, 236)
$routeButton.Size = New-Object System.Drawing.Size(280, 40)
$routeButton.Text = 'Переместить выбранное'
$form.Controls.Add($routeButton)

$removeButton = New-Object System.Windows.Forms.Button
$removeButton.Location = New-Object System.Drawing.Point(500, 284)
$removeButton.Size = New-Object System.Drawing.Size(280, 32)
$removeButton.Text = 'Убрать из списка'
$form.Controls.Add($removeButton)

$configButton = New-Object System.Windows.Forms.Button
$configButton.Location = New-Object System.Drawing.Point(500, 324)
$configButton.Size = New-Object System.Drawing.Size(280, 32)
$configButton.Text = 'Открыть categories.json'
$form.Controls.Add($configButton)

$clearButton = New-Object System.Windows.Forms.Button
$clearButton.Location = New-Object System.Drawing.Point(500, 364)
$clearButton.Size = New-Object System.Drawing.Size(280, 28)
$clearButton.Text = 'Очистить список'
$form.Controls.Add($clearButton)

$logLabel = New-Object System.Windows.Forms.Label
$logLabel.Location = New-Object System.Drawing.Point(16, 386)
$logLabel.Size = New-Object System.Drawing.Size(760, 20)
$logLabel.Text = 'Журнал операций:'
$form.Controls.Add($logLabel)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(16, 408)
$logBox.Size = New-Object System.Drawing.Size(764, 110)
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$logBox.WordWrap = $false
$form.Controls.Add($logBox)

function Add-ItemToForm {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log -Message "НЕ НАЙДЕНО: $Path"
        return
    }
    if (-not $itemList.Items.Contains($Path)) {
        $itemList.Items.Add($Path) | Out-Null
    }
}

function Receive-Drop {
    param([System.Windows.Forms.DragEventArgs]$EventArgs)
    if ($EventArgs.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        foreach ($path in $EventArgs.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)) {
            Add-ItemToForm -Path $path
        }
    }
}

$form.Add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$form.Add_DragDrop({ Receive-Drop -EventArgs $_ })

$itemList.Add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$itemList.Add_DragDrop({ Receive-Drop -EventArgs $_ })

$addFilesButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Multiselect = $true
    $dialog.Title = 'Выберите файлы или ярлыки'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        foreach ($file in $dialog.FileNames) { Add-ItemToForm -Path $file }
    }
})

$addFolderButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Выберите папку целиком'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        Add-ItemToForm -Path $dialog.SelectedPath
    }
})

$routeButton.Add_Click({
    $category = $categoryCombo.SelectedItem
    if ($null -eq $category) { return }
    if ($itemList.Items.Count -eq 0) {
        Write-Log -Message 'Список пуст: нечего перемещать.'
        return
    }

    $items = @($itemList.Items)
    $processed = New-Object System.Collections.Generic.List[string]
    $dryRun = $dryRunCheck.Checked

    foreach ($path in $items) {
        try {
            $result = Invoke-RouteItem -ItemPath $path -Category $category -DryRun $dryRun
            Write-Log -Message $result
            if ($result -notlike 'ПРОПУЩЕНО:*' -and $result -notlike 'НЕ НАЙДЕНО:*') {
                $processed.Add($path)
            }
        } catch {
            Write-Log -Message "ОШИБКА: $path - $($_.Exception.Message)"
        }
    }

    foreach ($path in $processed) { $itemList.Items.Remove($path) }
    $logBox.Text = Get-Content -LiteralPath $script:LogPath -Tail 40 -Encoding UTF8 -ErrorAction SilentlyContinue
})

$removeButton.Add_Click({
    $selected = @($itemList.SelectedItems)
    foreach ($item in $selected) { $itemList.Items.Remove($item) }
})

$configButton.Add_Click({
    Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:ConfigPath)`""
})

$clearButton.Add_Click({
    $itemList.Items.Clear()
    Write-Log -Message 'Список объектов очищен.'
})

Write-Log -Message "Запуск CategoryRouter. Конфиг: $($script:ConfigPath), категорий: $(@($script:Config.categories).Count)."
$logBox.Text = Get-Content -LiteralPath $script:LogPath -Tail 40 -Encoding UTF8 -ErrorAction SilentlyContinue

[System.Windows.Forms.Application]::Run($form)
