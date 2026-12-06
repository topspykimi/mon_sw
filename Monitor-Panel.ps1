param([switch]$List)

$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot 'DisplayConfig.cs')

$screens = @(
    [pscustomobject]@{ Name = 'Dell U2312HM'; Code = 'DEL4073' }
    [pscustomobject]@{ Name = 'Sony TV'; Code = 'SNY7C04' }
    [pscustomobject]@{ Name = 'Dell P2720DC'; Code = 'DELD0FC' }
)
$layoutPath = Join-Path $env:LOCALAPPDATA 'MonitorToggle\panel-layout.json'
$script:layout = @{}
if (Test-Path -LiteralPath $layoutPath) {
    foreach ($entry in (Get-Content -LiteralPath $layoutPath -Raw | ConvertFrom-Json)) {
        $script:layout[$entry.Code] = $entry
    }
}

function Read-Screens {
    $detected = [DisplayConfig]::GetScreens([DisplayConfig]::Read($false))
    foreach ($screen in $screens) {
        $match = @($detected | Where-Object { $_.Id -like ('*#' + $screen.Code + '#*') })
        [pscustomobject]@{
            Name = $screen.Name
            Code = $screen.Code
            Device = if ($match.Count -eq 1) { $match[0] }
        }
    }
}

function Save-Arrangement($rows) {
    $positions = @($rows | Where-Object { $_.Device.Active } |
        ForEach-Object { '{0},{1}' -f $_.Device.X, $_.Device.Y } | Sort-Object -Unique)
    if ($positions.Count -ne 3) { throw 'Extend all three screens in Windows Display settings before saving their arrangement.' }
    $entries = @($rows | ForEach-Object {
        [pscustomobject]@{ Code = $_.Code; X = $_.Device.X; Y = $_.Device.Y
            Width = $_.Device.Width; Height = $_.Device.Height }
    })
    New-Item -ItemType Directory -Path (Split-Path $layoutPath) -Force | Out-Null
    $entries | ConvertTo-Json | Set-Content -LiteralPath $layoutPath -Encoding UTF8
    foreach ($entry in $entries) { $script:layout[$entry.Code] = $entry }
}

function New-DisplayPlan($selected, $primary) {
    $ordered = @($primary) + @($selected | Where-Object Code -ne $primary.Code)
    $points = [System.Collections.Generic.List[int]]::new()
    if ($script:layout.Count -eq 3) {
        $origin = $script:layout[$primary.Code]
        foreach ($row in $ordered) {
            $saved = $script:layout[$row.Code]
            $row.Device.Width = $saved.Width
            $row.Device.Height = $saved.Height
            $points.Add($saved.X - $origin.X)
            $points.Add($saved.Y - $origin.Y)
        }
    } elseif (@($ordered | Where-Object { -not $_.Device.Active }).Count -eq 0) {
        $origin = $primary.Device
        foreach ($row in $ordered) {
            $points.Add($row.Device.X - $origin.X)
            $points.Add($row.Device.Y - $origin.Y)
        }
    } else {
        $left = @{}
        $x = 0
        foreach ($row in $selected) {
            $left[$row.Code] = $x
            $x += $row.Device.Width
        }
        foreach ($row in $ordered) {
            $points.Add($left[$row.Code] - $left[$primary.Code])
            $points.Add(0)
        }
    }
    if ($ordered.Count -eq 2) {
        # Close any gap left by a disabled screen while keeping the same side and alignment.
        $a = $ordered[0].Device
        $b = $ordered[1].Device
        $dx = $points[2]
        $dy = $points[3]
        $horizontal = $dx -ge $a.Width -or $dx -le -$b.Width
        $vertical = $dy -ge $a.Height -or $dy -le -$b.Height
        if ($horizontal -or (-not $vertical -and [Math]::Abs($dx) -ge [Math]::Abs($dy))) {
            $points[2] = if ($dx -lt 0) { -$b.Width } else { $a.Width }
            $points[3] = [Math]::Max(1 - $b.Height, [Math]::Min($a.Height - 1, $dy))
        } else {
            $points[2] = [Math]::Max(1 - $b.Width, [Math]::Min($a.Width - 1, $dx))
            $points[3] = if ($dy -lt 0) { -$b.Height } else { $a.Height }
        }
    }
    return [DisplayConfig]::Plan([DisplayConfig+Screen[]]@($ordered.Device), $points.ToArray())
}

if ($List) {
    Read-Screens | Select-Object Name, @{n='Connected'; e={[bool]$_.Device.Available}},
        @{n='Active'; e={[bool]$_.Device.Active}}, @{n='Main'; e={[bool]$_.Device.Primary}}
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = 'Display Panel'
$form.ClientSize = [Drawing.Size]::new(500, 322)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.Font = [Drawing.Font]::new('Segoe UI', 10)

function Add-Control($parent, $type, $text, $x, $y, $width, $height) {
    $control = New-Object "Windows.Forms.$type"
    $control.Text = $text
    $control.SetBounds($x, $y, $width, $height)
    $parent.Controls.Add($control)
    return $control
}

$boxes = @(for ($i = 0; $i -lt $screens.Count; $i++) {
    Add-Control $form CheckBox $screens[$i].Name 22 (16 + 38 * $i) 460 30
})
$null = Add-Control $form Label 'Main screen' 22 140 125 26
$main = Add-Control $form ComboBox '' 155 137 325 30
$main.DropDownStyle = 'DropDownList'
$status = Add-Control $form Label '' 22 181 460 48
$settings = Add-Control $form Button 'Windows Display settings' 22 235 200 32
$capture = Add-Control $form Button 'Save arrangement' 230 235 151 32
$refresh = Add-Control $form Button 'Refresh' 389 235 91 32
$apply = Add-Control $form Button 'Apply' 369 276 111 32
$form.AcceptButton = $apply
$script:rows = @()
$script:refreshing = $false

function Update-MainPicker {
    $previous = $main.SelectedItem
    $main.Items.Clear()
    foreach ($box in $boxes) {
        if ($box.Checked) { $null = $main.Items.Add($box.Tag.Name) }
    }
    if ($main.Items.Contains([string]$previous)) { $main.SelectedItem = $previous }
    elseif ($main.Items.Count) { $main.SelectedIndex = 0 }
    $apply.Enabled = $main.Items.Count -gt 0
}

function Refresh-Panel {
    $script:rows = @(Read-Screens)
    $script:refreshing = $true
    try {
        for ($i = 0; $i -lt $boxes.Count; $i++) {
            $row = $script:rows[$i]
            $boxes[$i].Tag = $row
            $boxes[$i].Enabled = [bool]$row.Device.Available
            $boxes[$i].Checked = $boxes[$i].Enabled -and $row.Device.Active
            $state = if (-not $row.Device.Available) { 'Unavailable' }
                elseif ($row.Device.Active) { 'On' } else { 'Off' }
            $boxes[$i].Text = '{0} ({1})' -f $row.Name, $state
        }
        Update-MainPicker
        $primary = $script:rows | Where-Object { $_.Device.Primary -and $_.Device.Available } | Select-Object -First 1
        if ($primary) { $main.SelectedItem = $primary.Name }
        $status.Text = if ($script:layout.Count -eq 3) { 'Three-screen arrangement saved' }
            else { 'No saved arrangement. Extend and arrange all three screens to save their positions.' }
    } finally { $script:refreshing = $false }
}

function Confirm-Layout {
    $dialog = New-Object Windows.Forms.Form
    $dialog.Text = 'Confirm display changes'
    $dialog.ClientSize = [Drawing.Size]::new(350, 110)
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.StartPosition = 'Manual'
    $dialog.TopMost = $true
    $area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $dialog.Location = [Drawing.Point]::new(
        ($area.Left + [int](($area.Width - $dialog.Width) / 2)),
        ($area.Top + [int](($area.Height - $dialog.Height) / 2)))
    $label = Add-Control $dialog Label '' 16 14 318 35
    $keep = Add-Control $dialog Button 'Keep changes' 108 59 110 32
    $revert = Add-Control $dialog Button 'Revert' 225 59 105 32
    $keep.DialogResult = 'OK'
    $revert.DialogResult = 'Cancel'
    $dialog.CancelButton = $revert
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 250
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $label.Text = 'Reverting in 20 seconds'
    $tick = {
        $seconds = [int][Math]::Ceiling(20 - $clock.Elapsed.TotalSeconds)
        $label.Text = "Reverting in $seconds seconds"
        if ($seconds -le 0) { $dialog.DialogResult = 'Cancel' }
    }.GetNewClosure()
    $timer.Add_Tick($tick)
    try {
        $timer.Start()
        return $dialog.ShowDialog() -eq 'OK'
    } finally {
        $timer.Dispose()
        $dialog.Dispose()
    }
}

foreach ($box in $boxes) {
    $box.Add_CheckedChanged({ if (-not $script:refreshing) { Update-MainPicker } })
}
$settings.Add_Click({ Start-Process 'ms-settings:display' })
$refresh.Add_Click({ try { Refresh-Panel } catch { $status.Text = $_.Exception.Message } })
$capture.Add_Click({
    try { Save-Arrangement @(Read-Screens); Refresh-Panel }
    catch { [void][Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'Save arrangement') }
})
$apply.Add_Click({
    try {
        $before = [DisplayConfig]::Read($true)
        $current = @(Read-Screens)
        $wanted = @($boxes | Where-Object Checked | ForEach-Object { $_.Tag.Code })
        $selected = @($current | Where-Object { $_.Code -in $wanted -and $_.Device.Available })
        if ($selected.Count -ne $wanted.Count -or $selected.Count -eq 0) {
            throw 'The connected screens changed. Refresh and select your screens again.'
        }
        $primary = $selected | Where-Object Name -eq $main.SelectedItem
        if ($script:layout.Count -ne 3 -and @($current | Where-Object { $_.Device.Active }).Count -eq 3) {
            Save-Arrangement $current
        }
        $plan = New-DisplayPlan $selected $primary
        [DisplayConfig]::ValidatePlan($plan)
        $kept = $false
        try {
            [DisplayConfig]::Activate($plan)
            if (Confirm-Layout) { [DisplayConfig]::Keep($plan); $kept = $true }
        } finally {
            if (-not $kept) { [DisplayConfig]::Activate($before) }
        }
        Refresh-Panel
    } catch {
        [void][Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'Display Panel')
    }
})

Refresh-Panel
[void]$form.ShowDialog()
$form.Dispose()
