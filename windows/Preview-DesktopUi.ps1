param([string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'dist\ui-preview'))
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
. (Join-Path $PSScriptRoot 'Load-TaskbarWidget.ps1')
. (Join-Path $PSScriptRoot 'Load-DesktopUi.ps1')
. (Join-Path $PSScriptRoot 'Load-Launcher.ps1')
[Windows.Forms.Application]::EnableVisualStyles()
$window = New-Object TokcatMainWindow
try {
    $window.SetTotals(2,1,1,0)
    $window.Network.History = New-Object TokcatNetworkHistory
    $now = [datetime]::UtcNow
    foreach ($tick in 0..60) {
        $down = 1MB * (0.45 + 3.6 * [math]::Pow([math]::Sin($tick / 8.5), 4) + 0.68 * [math]::Pow([math]::Cos($tick / 1.6), 2))
        $up = 1MB * (0.1 + 0.72 * [math]::Pow([math]::Cos($tick / 4.5), 6))
        $window.Network.History.Record($now.AddSeconds($tick-60), [TokcatNetworkRateSampler+Rate]@{ Duration=1; Received=$down; Sent=$up; Down=$down; Up=$up })
    }
    $window.UpdateMetrics([TokcatSystemMetrics+Snapshot]@{ CpuPercent=25; MemoryPercent=68; NetworkDown=$down; NetworkUp=$up }, 9, $true)
    $frame = New-Object TokcatApplicationTraffic
    foreach ($row in @(@('Microsoft Edge',1840000,200000),@('Teams',720000,386000),@('OneDrive',400000,114000),@('Code',82000,8800),@('svchost',3200,2200))) {
        $frame.Add($row[0],$null,$row[1],$row[2])
    }
    $window.Network.Preview = [TokcatApplicationTraffic[]]@($frame,$frame)
    $preview = New-Object TokcatTaskbarWidget
    $preview.SetMetricColumns([string[]]@('running','waiting','completed'),[string[]]@('Output','Weekly','Upload','Download'),@{ Output='27.8'; Weekly='65%'; Upload='24 K'; Download='842 K' })
    $window.UpdatePreview($preview.RenderPreview(96,(-not [TokcatUi]::Dark)))
    $preview.Dispose()
    $fixtures = @(
        @('waiting','等待回答','Claude Code','确认界面优化方案','C:\Projects\tokcat','等待回答','claude-opus'),
        @('running','运行中','Codex','统一 Windows 功能图标','C:\Projects\tokcat','编辑文件','gpt-5.6-sol'),
        @('running','运行中','WorkBuddy','检查本地使用记录','C:\Projects\demo','读取记录','deepseek'),
        @('completed','本轮结束','Codex','更新用量统计布局','C:\Projects\tokcat','本轮完成','gpt-5.6-sol')
    )
    foreach ($fixture in $fixtures) {
        $item = New-Object Windows.Forms.ListViewItem($fixture[1]); $item.ImageKey = $fixture[0]
        foreach ($value in $fixture[2..6] + @('1,240','23.6','10-31 12:00:00')) { [void]$item.SubItems.Add($value) }
        [void]$window.Sessions.Items.Add($item)
    }
    $window.SetResults(4,4)
    $window.SetSelection('统一 Windows 功能图标', "Codex · 运行中 · gpt-5.6-sol · 编辑文件`nC:\Projects\tokcat", 'running')
    $window.Quota.Text = 'Codex 本地额度：5h 82% · 周 65%'
    $window.Note.Text = '预览使用示例任务，不读取任何本地 Agent 记录。'
    $window.Taskbar.Checked = $true
    $launcherPalette=[Drawing.Color[]]@([TokcatUi]::Background,[TokcatUi]::Surface,[TokcatUi]::Text,[TokcatUi]::Secondary,[TokcatUi]::Selection)
    $launcherPage=[TokcatLauncherSettingsPage]::new($launcherPalette,[Func[TokcatLauncherSettings]]{ return [TokcatLauncherSettings]::new() })
    $window.LauncherSettingsHost.Controls.Add($launcherPage)
    [IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
    $window.Show(); [Windows.Forms.Application]::DoEvents()
    foreach ($page in @('tasks','settings','network','applications','connections','compact')) {
        if ($page -in @('tasks','settings')) { $window.ShowSettings($page -eq 'settings') }
        else {
            $window.ShowNetwork()
            if ($page -eq 'compact') { $window.Size = $window.MinimumSize }
            if ($page -eq 'connections') {
                $connections = New-Object TokcatApplicationTraffic
                foreach ($row in @(@('Microsoft Edge',12),@('Microsoft Edge',8),@('Teams',10),@('OneDrive',5),@('Code',4),@('svchost',1))) {
                    $connections.AddConnections($row[0],$null,$row[1])
                }
                $window.Network.Preview = [TokcatApplicationTraffic[]]@($connections,$connections)
            }
            $window.Network.Modes.Choose([int]($page -in @('applications','connections')))
        }
        [Windows.Forms.Application]::DoEvents()
        $bitmap = New-Object Drawing.Bitmap($window.Width, $window.Height)
        try {
            $window.DrawToBitmap($bitmap, (New-Object Drawing.Rectangle(0,0,$window.Width,$window.Height)))
            $path = Join-Path $OutputDirectory ($page + '.png')
            $bitmap.Save($path, [Drawing.Imaging.ImageFormat]::Png)
            Write-Output $path
        } finally { $bitmap.Dispose() }
    }
    $window.ClientSize = [Drawing.Size]::new(1180,760)
    $window.ShowLauncherSettings()
    foreach($skin in @('classic','cyber','radial')) {
        $skinControl=$launcherPage.Editor.GetType().GetField('skin',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($launcherPage.Editor)
        $skinControl.SelectedIndex=if($skin -eq 'radial'){2}elseif($skin -eq 'cyber'){1}else{0}
        [Windows.Forms.Application]::DoEvents()
        $bitmap=[Drawing.Bitmap]::new($window.Width,$window.Height)
        try {
            $window.DrawToBitmap($bitmap,[Drawing.Rectangle]::new([Drawing.Point]::Empty,$bitmap.Size))
            $path=Join-Path $OutputDirectory ('launcher-settings-'+$skin+'.png')
            $bitmap.Save($path,[Drawing.Imaging.ImageFormat]::Png); Write-Output $path
        } finally { $bitmap.Dispose() }
    }
} finally { $window.Close(); $window.Dispose() }
