<#
.SYNOPSIS
    CategoryRouter — сортировщик файлов, папок и ярлыков по настроенным категориям.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath
)

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot 'categories.json'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

. (Join-Path $PSScriptRoot 'lib\CategoryRouter.Core.ps1')

$script:ConfigPath = $ConfigPath
$script:ExamplePath = Join-Path $PSScriptRoot 'categories.example.json'
$script:LogPath = Join-Path $PSScriptRoot 'CategoryRouter.log'
$script:SettingsPath = Join-Path $PSScriptRoot 'settings.json'
$script:Queue = New-Object 'System.Collections.Generic.List[object]'
$script:UndoStack = New-Object System.Collections.Stack
$script:MovedCount = 0
$script:MovedBytes = [long]0

function Get-UiSettings {
    $defaults = [pscustomobject]@{
        theme        = 'light'
        dryRun       = $false
        lastCategory = ''
    }
    if (-not (Test-Path -LiteralPath $script:SettingsPath -PathType Leaf)) { return $defaults }

    try {
        $saved = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($saved.PSObject.Properties.Name -contains 'theme') { $defaults.theme = $saved.theme }
        if ($saved.PSObject.Properties.Name -contains 'dryRun') { $defaults.dryRun = [bool]$saved.dryRun }
        if ($saved.PSObject.Properties.Name -contains 'lastCategory') { $defaults.lastCategory = $saved.lastCategory }
    } catch {
        # A broken settings file should not prevent the app from starting.
    }
    return $defaults
}

function Save-UiSettings {
    param([string]$Theme, [bool]$DryRun, [string]$LastCategory)

    $settings = [pscustomobject]@{
        theme        = $Theme
        dryRun       = $DryRun
        lastCategory = $LastCategory
    }
    try {
        $settings | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch {
        # Settings are a convenience, not a requirement.
    }
}

$script:Settings = Get-UiSettings

try {
    $script:Config = Get-CategoryConfig -Path $script:ConfigPath -ExamplePath $script:ExamplePath
} catch {
    [System.Windows.Forms.MessageBox]::Show(
        $_.Exception.Message,
        'CategoryRouter',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    return
}

$lightPalette = @{
    Back    = '#F3F5F9'
    Surface = '#FFFFFF'
    Text    = '#202632'
    Muted   = '#667085'
    Accent  = '#2D7FF9'
    Log     = '#FFFFFF'
    Success = '#18794E'
    Warn    = '#A15C00'
    Error   = '#C0342B'
    Info    = '#475467'
    Border  = '#D7DCE5'
}
$darkPalette = @{
    Back    = '#1C1F26'
    Surface = '#272B34'
    Text    = '#E8ECF4'
    Muted   = '#98A2B3'
    Accent  = '#4C8DFF'
    Log     = '#161920'
    Success = '#57C78E'
    Warn    = '#E8B461'
    Error   = '#FF7B72'
    Info    = '#A9B4C6'
    Border  = '#3A404C'
}
$script:Palette = $lightPalette
$script:IsDark = $script:Settings.theme -eq 'dark'

function Get-Color {
    param([string]$Hex)
    return [System.Drawing.ColorTranslator]::FromHtml($Hex)
}

$uiFont = New-Object System.Drawing.Font('Segoe UI', 9)
$headerFont = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
$smallFont = New-Object System.Drawing.Font('Segoe UI', 8)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'CategoryRouter'
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Size = New-Object System.Drawing.Size(960, 650)
$form.MinimumSize = New-Object System.Drawing.Size(760, 520)
$form.Font = $uiFont
$form.KeyPreview = $true
$form.AllowDrop = $true

# Header
$header = New-Object System.Windows.Forms.Panel
$header.Dock = [System.Windows.Forms.DockStyle]::Top
$header.Height = 66
$form.Controls.Add($header)

$titleLabel = New-Object System.Windows.Forms.Label
$titleLabel.Text = 'CategoryRouter'
$titleLabel.Font = $headerFont
$titleLabel.Location = New-Object System.Drawing.Point(18, 10)
$titleLabel.Size = New-Object System.Drawing.Size(260, 28)
$header.Controls.Add($titleLabel)

$subtitleLabel = New-Object System.Windows.Forms.Label
$subtitleLabel.Text = 'Перетащите объекты в очередь, выберите категорию и разложите их по папкам'
$subtitleLabel.Font = $smallFont
$subtitleLabel.Location = New-Object System.Drawing.Point(19, 40)
$subtitleLabel.Size = New-Object System.Drawing.Size(620, 18)
$header.Controls.Add($subtitleLabel)

# Main grid
$grid = New-Object System.Windows.Forms.TableLayoutPanel
$grid.Dock = [System.Windows.Forms.DockStyle]::Fill
$grid.ColumnCount = 2
$grid.RowCount = 2
$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 71))) | Out-Null
$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 29))) | Out-Null
$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 73))) | Out-Null
$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 27))) | Out-Null
$grid.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
$form.Controls.Add($grid)

$queuePanel = New-Object System.Windows.Forms.Panel
$queuePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$queuePanel.Padding = New-Object System.Windows.Forms.Padding(0, 0, 10, 6)
$grid.Controls.Add($queuePanel, 0, 0)

$searchLabel = New-Object System.Windows.Forms.Label
$searchLabel.Text = 'Поиск'
$searchLabel.Location = New-Object System.Drawing.Point(0, 4)
$searchLabel.Size = New-Object System.Drawing.Size(44, 20)
$queuePanel.Controls.Add($searchLabel)

$searchBox = New-Object System.Windows.Forms.TextBox
$searchBox.Location = New-Object System.Drawing.Point(48, 1)
$searchBox.Width = 320
$queuePanel.Controls.Add($searchBox)

$queue = New-Object System.Windows.Forms.ListView
$queue.View = [System.Windows.Forms.View]::Details
$queue.FullRowSelect = $true
$queue.MultiSelect = $true
$queue.HideSelection = $false
$queue.AllowDrop = $true
$queue.Location = New-Object System.Drawing.Point(0, 28)
$queue.Size = New-Object System.Drawing.Size(600, 340)
$queue.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor
                [System.Windows.Forms.AnchorStyles]::Left -bor
                [System.Windows.Forms.AnchorStyles]::Right -bor
                [System.Windows.Forms.AnchorStyles]::Bottom
$queue.Columns.Add('Объект', 210) | Out-Null
$queue.Columns.Add('Тип', 80) | Out-Null
$queue.Columns.Add('Размер', 85) | Out-Null
$queue.Columns.Add('Категория', 130) | Out-Null
$queue.Columns.Add('Путь', 260) | Out-Null

$icons = New-Object System.Windows.Forms.ImageList
$icons.ImageSize = New-Object System.Drawing.Size(16, 16)
$icons.Images.Add('file', [System.Drawing.SystemIcons]::Application)
$icons.Images.Add('folder', [System.Drawing.SystemIcons]::WinLogo)
$icons.Images.Add('link', [System.Drawing.SystemIcons]::Information)
$icons.Images.Add('error', [System.Drawing.SystemIcons]::Error)
$queue.SmallImageList = $icons
$queuePanel.Controls.Add($queue)

$contextMenu = New-Object System.Windows.Forms.ContextMenuStrip
$ctxOpen = $contextMenu.Items.Add('Открыть папку')
$ctxCopy = $contextMenu.Items.Add('Копировать путь')
$ctxSuggest = $contextMenu.Items.Add('Выбрать подсказанную категорию')
$ctxRemove = $contextMenu.Items.Add('Убрать из очереди')
$queue.ContextMenuStrip = $contextMenu

$sidePanel = New-Object System.Windows.Forms.FlowLayoutPanel
$sidePanel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
$sidePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$sidePanel.AutoScroll = $true
$sidePanel.Padding = New-Object System.Windows.Forms.Padding(0, 28, 0, 0)
$grid.Controls.Add($sidePanel, 1, 0)

$configLabel = New-Object System.Windows.Forms.Label
$configLabel.Text = "Конфиг: $script:ConfigPath"
$configLabel.AutoSize = $false
$configLabel.Size = New-Object System.Drawing.Size(245, 30)
$sidePanel.Controls.Add($configLabel)

function New-SideButton {
    param([string]$Text, [string]$Name)

    $button = New-Object System.Windows.Forms.Button
    $button.Name = $Name
    $button.Text = $Text
    $button.Size = New-Object System.Drawing.Size(245, 32)
    $button.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 6)
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 1
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    $sidePanel.Controls.Add($button) | Out-Null
    return $button
}

$addFilesButton = New-SideButton -Text 'Добавить файлы (Ctrl+O)' -Name 'addFilesButton'
$addFolderButton = New-SideButton -Text 'Добавить папку' -Name 'addFolderButton'
$addClipboardButton = New-SideButton -Text 'Добавить из буфера' -Name 'addClipboardButton'
$searchFocusButton = New-SideButton -Text 'Найти в очереди (Ctrl+F)' -Name 'searchFocusButton'

$categoryLabel = New-Object System.Windows.Forms.Label
$categoryLabel.Text = 'Категория назначения'
$categoryLabel.Size = New-Object System.Drawing.Size(245, 22)
$categoryLabel.Margin = New-Object System.Windows.Forms.Padding(0, 12, 0, 2)
$sidePanel.Controls.Add($categoryLabel)

$categoryCombo = New-Object System.Windows.Forms.ComboBox
$categoryCombo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$categoryCombo.DisplayMember = 'name'
$categoryCombo.Size = New-Object System.Drawing.Size(245, 28)
$categoryCombo.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)
$categoryCombo.DataSource = @($script:Config.categories | Sort-Object -Property name)
if ($script:Settings.lastCategory) {
    foreach ($item in $categoryCombo.Items) {
        if ($item.name -eq $script:Settings.lastCategory) {
            $categoryCombo.SelectedItem = $item
            break
        }
    }
}
if (-not $categoryCombo.SelectedItem -and $categoryCombo.Items.Count -gt 0) { $categoryCombo.SelectedIndex = 0 }
$sidePanel.Controls.Add($categoryCombo)

$dryRunCheck = New-Object System.Windows.Forms.CheckBox
$dryRunCheck.Text = 'Тестовый режим (ничего не перемещать)'
$dryRunCheck.Size = New-Object System.Drawing.Size(245, 24)
$dryRunCheck.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 6)
$dryRunCheck.Checked = [bool]$script:Settings.dryRun
$sidePanel.Controls.Add($dryRunCheck)

$routeButton = New-SideButton -Text 'Переместить (Enter)' -Name 'routeButton'
$autoRouteButton = New-SideButton -Text 'Разложить по расширениям' -Name 'autoRouteButton'
$undoButton = New-SideButton -Text 'Отменить последнее (Ctrl+Z)' -Name 'undoButton'
$undoButton.Enabled = $false
$removeButton = New-SideButton -Text 'Убрать выбранное (Del)' -Name 'removeButton'
$clearButton = New-SideButton -Text 'Очистить очередь' -Name 'clearButton'

$configButton = New-SideButton -Text 'Открыть categories.json' -Name 'configButton'
$reloadButton = New-SideButton -Text 'Перезагрузить конфиг' -Name 'reloadButton'
$themeButton = New-SideButton -Text 'Сменить тему' -Name 'themeButton'
$clearLogButton = New-SideButton -Text 'Очистить лог' -Name 'clearLogButton'

# Log
$logPanel = New-Object System.Windows.Forms.Panel
$logPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$grid.Controls.Add($logPanel, 0, 1)
$grid.SetColumnSpan($logPanel, 2)

$logLabel = New-Object System.Windows.Forms.Label
$logLabel.Text = 'Журнал'
$logLabel.Location = New-Object System.Drawing.Point(0, 2)
$logLabel.Size = New-Object System.Drawing.Size(200, 20)
$logPanel.Controls.Add($logLabel)

$logBox = New-Object System.Windows.Forms.RichTextBox
$logBox.ReadOnly = $true
$logBox.Location = New-Object System.Drawing.Point(0, 24)
$logBox.Size = New-Object System.Drawing.Size(900, 140)
$logBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor
                 [System.Windows.Forms.AnchorStyles]::Left -bor
                 [System.Windows.Forms.AnchorStyles]::Right -bor
                 [System.Windows.Forms.AnchorStyles]::Bottom
$logPanel.Controls.Add($logBox)

# Status bar
$status = New-Object System.Windows.Forms.StatusStrip
$statusLabelQueue = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabelMoved = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabelSize = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabelHint = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabelHint.Spring = $true
$statusLabelHint.Text = 'Перетаскивание работает и с файлами, и с папками, и с ярлыками'
$status.Items.Add($statusLabelQueue) | Out-Null
$status.Items.Add($statusLabelMoved) | Out-Null
$status.Items.Add($statusLabelSize) | Out-Null
$status.Items.Add($statusLabelHint) | Out-Null
$form.Controls.Add($status)

function Apply-Theme {
    param([bool]$Dark)

    if ($Dark) { $script:Palette = $darkPalette } else { $script:Palette = $lightPalette }
    $script:IsDark = $Dark
    $p = $script:Palette

    $form.BackColor = Get-Color $p.Back
    $form.ForeColor = Get-Color $p.Text
    foreach ($control in @($header, $queuePanel, $sidePanel, $logPanel)) {
        $control.BackColor = Get-Color $p.Back
        $control.ForeColor = Get-Color $p.Text
    }
    $grid.BackColor = Get-Color $p.Back
    $titleLabel.ForeColor = Get-Color $p.Accent
    $subtitleLabel.ForeColor = Get-Color $p.Muted
    $configLabel.ForeColor = Get-Color $p.Muted

    foreach ($control in $form.Controls) {
        if ($control -is [System.Windows.Forms.StatusStrip]) {
            $control.BackColor = Get-Color $p.Surface
            $control.ForeColor = Get-Color $p.Text
        }
    }

    $queue.BackColor = Get-Color $p.Surface
    $queue.ForeColor = Get-Color $p.Text
    $searchBox.BackColor = Get-Color $p.Surface
    $searchBox.ForeColor = Get-Color $p.Text
    $categoryCombo.BackColor = Get-Color $p.Surface
    $categoryCombo.ForeColor = Get-Color $p.Text
    $logBox.BackColor = Get-Color $p.Log
    $logBox.ForeColor = Get-Color $p.Text
    $dryRunCheck.BackColor = Get-Color $p.Back
    $dryRunCheck.ForeColor = Get-Color $p.Text

    foreach ($button in $sidePanel.Controls) {
        if ($button -is [System.Windows.Forms.Button]) {
            $button.BackColor = Get-Color $p.Surface
            $button.ForeColor = Get-Color $p.Text
            $button.FlatAppearance.BorderColor = Get-Color $p.Border
        }
    }
    $routeButton.BackColor = Get-Color $p.Accent
    $routeButton.ForeColor = [System.Drawing.Color]::White
    $routeButton.FlatAppearance.BorderColor = Get-Color $p.Accent
    $themeButton.Text = if ($Dark) { 'Светлая тема' } else { 'Тёмная тема' }
}

function Append-Log {
    param([string]$Text, [string]$Tone = 'Info')

    $colors = $script:Palette
    $color = switch ($Tone) {
        'Moved'  { $colors.Success }
        'Warn'   { $colors.Warn }
        'Error'  { $colors.Error }
        'DryRun' { $colors.Info }
        default  { $colors.Info }
    }

    $line = '[{0}] {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.SelectionColor = Get-Color $color
    $logBox.AppendText($line + [Environment]::NewLine)
    $logBox.SelectionColor = Get-Color $colors.Text
    $logBox.ScrollToCaret()

    try {
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        # Logging must never interrupt the UI.
    }
}

function Update-Stats {
    $statusLabelQueue.Text = "В очереди: $($script:Queue.Count)"
    $statusLabelMoved.Text = "Перемещено: $($script:MovedCount)"
    $statusLabelSize.Text = "Объём: $(Format-ItemSize -Bytes $script:MovedBytes)"
    $undoButton.Enabled = $script:UndoStack.Count -gt 0
}

function Get-QueueItemIconKey {
    param([string]$Path)

    if ($Path -like '*.lnk') { return 'link' }
    if (Test-Path -LiteralPath $Path -PathType Container) { return 'folder' }
    return 'file'
}

function Add-QueueItem {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    if (-not (Test-Path -LiteralPath $Path)) {
        Append-Log -Text "Не найдено: $Path" -Tone 'Error'
        return
    }

    foreach ($existing in $script:Queue) {
        if ($existing.Path -ieq $Path) { return }
    }

    $item = Get-Item -LiteralPath $Path -Force
    $size = Get-ItemSize -Path $Path
    $suggestion = Get-CategorySuggestion -ItemPath $Path -Config $script:Config
    $kind = if ($item.PSIsContainer) { 'Папка' } elseif ($Path -like '*.lnk') { 'Ярлык' } else { 'Файл' }

    $script:Queue.Add([pscustomobject]@{
        Path       = $item.FullName
        Name       = $item.Name
        Kind       = $kind
        Size       = $size
        SizeText   = Format-ItemSize -Bytes $size
        Suggestion = $suggestion
    }) | Out-Null

    if ($null -ne $suggestion) {
        Append-Log -Text "Подсказка для $($item.Name): $($suggestion.name)" -Tone 'Info'
    }

    Rebuild-QueueView
}

function Rebuild-QueueView {
    $filter = $searchBox.Text.Trim()
    $queue.Items.Clear()

    foreach ($entry in $script:Queue) {
        if ($filter -and $entry.Path -notlike "*$filter*" -and $entry.Name -notlike "*$filter*") { continue }

        $row = New-Object System.Windows.Forms.ListViewItem -ArgumentList $entry.Name
        $row.Tag = $entry.Path
        $row.ImageKey = Get-QueueItemIconKey -Path $entry.Path
        $row.SubItems.Add($entry.Kind) | Out-Null
        $row.SubItems.Add($entry.SizeText) | Out-Null
        if ($null -ne $entry.Suggestion) { $row.SubItems.Add($entry.Suggestion.name) | Out-Null } else { $row.SubItems.Add('—') | Out-Null }
        $row.SubItems.Add($entry.Path) | Out-Null
        $queue.Items.Add($row) | Out-Null
    }

    Update-Stats
}

function Get-SelectedPaths {
    if ($queue.SelectedItems.Count -eq 0) { return @($script:Queue | ForEach-Object { $_.Path }) }
    return @($queue.SelectedItems | ForEach-Object { $_.Tag })
}

function Route-Paths {
    param(
        [string[]]$Paths,
        $Category
    )

    if ($null -eq $Category) { return }
    foreach ($path in $Paths) {
        try {
            $result = Invoke-RouteItem -ItemPath $path -Category $Category -DryRun ([bool]$dryRunCheck.Checked)
            Append-Log -Text $result.Message -Tone $result.Status

            if ($result.Status -eq 'Moved') {
                $script:MovedCount++
                $script:MovedBytes += Get-ItemSize -Path $result.Destination
                $script:UndoStack.Push([pscustomobject]@{
                    Destination       = $result.Destination
                    Source            = $result.Source
                    RemoveEmptyDir    = $result.CreatedDir
                })
            }
        } catch {
            Append-Log -Text "Ошибка: $path — $($_.Exception.Message)" -Tone 'Error'
        }
    }

    $movedPaths = @()
    foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path)) { $movedPaths += $path }
    }

    foreach ($path in $movedPaths) {
        for ($i = $script:Queue.Count - 1; $i -ge 0; $i--) {
            if ($script:Queue[$i].Path -ieq $path) { $script:Queue.RemoveAt($i) }
        }
    }

    Rebuild-QueueView
}

function Receive-Drop {
    param($EventArgs)

    if ($EventArgs.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        foreach ($path in $EventArgs.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)) {
            Add-QueueItem -Path $path
        }
    }
}

$form.Add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$form.Add_DragDrop({ Receive-Drop -EventArgs $_ })
$queue.Add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$queue.Add_DragDrop({ Receive-Drop -EventArgs $_ })

$addFilesButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Multiselect = $true
    $dialog.Title = 'Выберите файлы или ярлыки'
    $dialog.Filter = 'Все файлы|*.*|Ярлыки Windows|*.lnk'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        foreach ($file in $dialog.FileNames) { Add-QueueItem -Path $file }
    }
})

$addFolderButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Выберите папку целиком'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        Add-QueueItem -Path $dialog.SelectedPath
    }
})

$addClipboardButton.Add_Click({
    if (-not [System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
        Append-Log -Text 'В буфере нет списка файлов.' -Tone 'Warn'
        return
    }
    foreach ($path in [System.Windows.Forms.Clipboard]::GetFileDropList()) { Add-QueueItem -Path $path }
})

$searchFocusButton.Add_Click({ $searchBox.Focus() })
$searchBox.Add_TextChanged({ Rebuild-QueueView })

$routeButton.Add_Click({
    if ($script:Queue.Count -eq 0) {
        Append-Log -Text 'Очередь пуста.' -Tone 'Warn'
        return
    }
    Route-Paths -Paths (Get-SelectedPaths) -Category $categoryCombo.SelectedItem
})

$autoRouteButton.Add_Click({
    if ($script:Queue.Count -eq 0) {
        Append-Log -Text 'Очередь пуста.' -Tone 'Warn'
        return
    }

    $groups = @{}
    foreach ($entry in $script:Queue) {
        if ($null -eq $entry.Suggestion) {
            Append-Log -Text "Нет категории для $($entry.Name) — разрешение не описано в конфиге." -Tone 'Warn'
            continue
        }
        $key = $entry.Suggestion.name
        if (-not $groups.ContainsKey($key)) { $groups[$key] = @() }
        $groups[$key] += $entry.Path
    }

    foreach ($key in $groups.Keys) {
        $category = $script:Config.categories | Where-Object { $_.name -eq $key } | Select-Object -First 1
        Append-Log -Text "Авто-раскладка: $key ($($groups[$key].Count))" -Tone 'Info'
        Route-Paths -Paths $groups[$key] -Category $category
    }
})

$undoButton.Add_Click({
    if ($script:UndoStack.Count -eq 0) { return }

    $operation = $script:UndoStack.Pop()
    try {
        $result = Invoke-UndoRoute -Destination $operation.Destination -Source $operation.Source -RemoveEmptyDirectory ([bool]$operation.RemoveEmptyDir)
        Append-Log -Text $result.Message -Tone 'Moved'

        if ($script:MovedCount -gt 0) { $script:MovedCount-- }
        if (-not (Test-Path -LiteralPath $operation.Source)) {
            Add-QueueItem -Path $result.RestoredPath
        }
    } catch {
        Append-Log -Text "Не удалось отменить: $($_.Exception.Message)" -Tone 'Error'
        $script:UndoStack.Push($operation)
    }
    Update-Stats
})

$removeButton.Add_Click({
    foreach ($item in @($queue.SelectedItems)) {
        $path = $item.Tag
        for ($i = $script:Queue.Count - 1; $i -ge 0; $i--) {
            if ($script:Queue[$i].Path -ieq $path) { $script:Queue.RemoveAt($i) }
        }
    }
    Rebuild-QueueView
})

$clearButton.Add_Click({
    $script:Queue.Clear()
    Rebuild-QueueView
    Append-Log -Text 'Очередь очищена.' -Tone 'Info'
})

$configButton.Add_Click({
    Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:ConfigPath)`""
})

$reloadButton.Add_Click({
    try {
        $script:Config = Get-CategoryConfig -Path $script:ConfigPath -ExamplePath $script:ExamplePath
        $currentName = if ($categoryCombo.SelectedItem) { $categoryCombo.SelectedItem.name } else { '' }
        $categoryCombo.DataSource = @($script:Config.categories | Sort-Object -Property name)
        foreach ($item in $categoryCombo.Items) {
            if ($item.name -eq $currentName) { $categoryCombo.SelectedItem = $item; break }
        }
        foreach ($entry in $script:Queue) {
            $entry.Suggestion = Get-CategorySuggestion -ItemPath $entry.Path -Config $script:Config
        }
        Rebuild-QueueView
        Append-Log -Text "Конфиг перезагружен, категорий: $(@($script:Config.categories).Count)." -Tone 'Moved'
    } catch {
        Append-Log -Text "Ошибка конфига: $($_.Exception.Message)" -Tone 'Error'
    }
})

$themeButton.Add_Click({
    Apply-Theme -Dark (-not $script:IsDark)
    Save-UiSettings -Theme $(if ($script:IsDark) { 'dark' } else { 'light' }) -DryRun ([bool]$dryRunCheck.Checked) -LastCategory $(if ($categoryCombo.SelectedItem) { $categoryCombo.SelectedItem.name } else { '' })
})

$clearLogButton.Add_Click({
    $logBox.Clear()
    Append-Log -Text 'Журнал очищен.' -Tone 'Info'
})

$ctxOpen.Add_Click({
    if ($queue.SelectedItems.Count -eq 0) { return }
    $path = $queue.SelectedItems[0].Tag
    $target = if (Test-Path -LiteralPath $path -PathType Container) { $path } else { Split-Path -Parent $path }
    if (Test-Path -LiteralPath $target) { Start-Process explorer.exe -ArgumentList "`"$target`"" }
})

$ctxCopy.Add_Click({
    if ($queue.SelectedItems.Count -eq 0) { return }
    [System.Windows.Forms.Clipboard]::SetText($queue.SelectedItems[0].Tag)
    Append-Log -Text 'Путь скопирован в буфер.' -Tone 'Info'
})

$ctxSuggest.Add_Click({
    if ($queue.SelectedItems.Count -eq 0) { return }
    $entry = $script:Queue | Where-Object { $_.Path -ieq $queue.SelectedItems[0].Tag } | Select-Object -First 1
    if ($null -eq $entry -or $null -eq $entry.Suggestion) {
        Append-Log -Text 'Подсказки для этого объекта нет.' -Tone 'Warn'
        return
    }
    foreach ($item in $categoryCombo.Items) {
        if ($item.name -eq $entry.Suggestion.name) { $categoryCombo.SelectedItem = $item; break }
    }
})

$ctxRemove.Add_Click({ $removeButton.PerformClick() })

$form.Add_KeyDown({
    param($sender, $eventArgs)

    if ($eventArgs.Control -and $eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::O) { $addFilesButton.PerformClick(); return }
    if ($eventArgs.Control -and $eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::F) { $searchBox.Focus(); return }
    if ($eventArgs.Control -and $eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Z) { $undoButton.PerformClick(); return }
    if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Delete) { $removeButton.PerformClick(); return }
    if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $routeButton.PerformClick(); return }
    if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $searchBox.Clear(); return }
})

$form.Add_FormClosing({
    Save-UiSettings -Theme $(if ($script:IsDark) { 'dark' } else { 'light' }) -DryRun ([bool]$dryRunCheck.Checked) -LastCategory $(if ($categoryCombo.SelectedItem) { $categoryCombo.SelectedItem.name } else { '' })
})

Apply-Theme -Dark $script:IsDark
Update-Stats
Append-Log -Text "Запуск. Категорий: $(@($script:Config.categories).Count). Конфиг: $($script:ConfigPath)" -Tone 'Info'
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'categories.json'))) {
    Append-Log -Text 'Создан categories.json из примера — при необходимости отредактируйте пути.' -Tone 'Warn'
}

[System.Windows.Forms.Application]::Run($form)
