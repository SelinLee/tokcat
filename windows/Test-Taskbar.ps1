param([switch]$RealTaskbar)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Load-TaskbarWidget.ps1')
function Assert-Taskbar($Value, [string]$Message) { if (-not $Value) { throw $Message } }
$font = [TokcatTaskbarWidget]::CreateTextFont(96)
try { Assert-Taskbar ($font.Bold -and [math]::Abs($font.SizeInPoints - 9) -lt 0.1) 'Taskbar typography must use the larger bold 9-point font.' } finally { $font.Dispose() }
$bar = New-Object Drawing.Rectangle(-1200,900,1200,48)
$occupied = [Drawing.Rectangle[]]@((New-Object Drawing.Rectangle(-800,900,300,48)), (New-Object Drawing.Rectangle(-160,900,160,48)))
$slot = [TokcatTaskbarWidget]::FindSlot($bar,$occupied,300,200,8)
Assert-Taskbar ($bar.Contains($slot) -and $slot.Width -eq 300) 'Taskbar slot must stay inside a negative-origin monitor.'
foreach ($button in $occupied) { Assert-Taskbar (-not $slot.IntersectsWith($button)) 'Taskbar slot overlaps buttons.' }
Assert-Taskbar ([TokcatTaskbarWidget]::FindSlot($bar, [Drawing.Rectangle[]]@($bar),300,200,8).IsEmpty) 'A full taskbar must not be covered.'
Assert-Taskbar ([TokcatTaskbarWidget]::FindSlot((New-Object Drawing.Rectangle(0,0,48,1000)), @(),300,200,8).IsEmpty) 'A vertical taskbar must report unsupported layout.'
$scaledBar=New-Object Drawing.Rectangle(0,0,2000,96)
$scaledSlot=[TokcatTaskbarWidget]::FindSlot($scaledBar,[Drawing.Rectangle[]]@((New-Object Drawing.Rectangle(1600,0,400,96))),960,540,16)
Assert-Taskbar ($scaledSlot.Width -eq 960 -and $scaledBar.Contains($scaledSlot) -and $scaledSlot.Right -lt 1600) 'Scaled placement must leave room for the tray.'
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class TokcatTaskbarTestInput { [DllImport("user32.dll",EntryPoint="GetClassLongW")] public static extern uint GetClassLong(IntPtr h, int field); [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int message, IntPtr w, IntPtr l); }'
Add-Type -ReferencedAssemblies System.Drawing.dll -TypeDefinition 'using System; using System.Drawing; public static class TokcatTaskbarTestPixels { public static int[] Ink(Bitmap b,int left,int right) { int top=b.Height,bottom=-1; for(int y=0;y<b.Height;y++) for(int x=left;x<right;x++) if(b.GetPixel(x,y).A>0) {top=Math.Min(top,y);bottom=Math.Max(bottom,y);break;} return new int[]{top,bottom}; } public static int[] ColorRows(Bitmap b,int color) {int top=b.Height,bottom=-1;for(int y=0;y<b.Height;y++) for(int x=0;x<b.Width;x++) if(b.GetPixel(x,y).ToArgb()==color){top=Math.Min(top,y);bottom=Math.Max(bottom,y);break;}return new int[]{top,bottom};} public static bool SameRight(Bitmap a,Bitmap b,int width) {if(a.Size!=b.Size) return false;for(int y=0;y<a.Height;y++)for(int x=a.Width-width;x<a.Width;x++)if(a.GetPixel(x,y)!=b.GetPixel(x,y))return false;return true;} }'
$hostForm = New-Object Windows.Forms.Form
$hostForm.FormBorderStyle='None'; $hostForm.Size=New-Object Drawing.Size(1000,48); $hostForm.ShowInTaskbar=$false
$widget = New-Object TokcatTaskbarWidget
$metricKeys = [string[]]@('Output','Weekly','Upload','Download')
function Set-DemoMetrics([string[]]$Dots, [string]$Upload, [string]$Download, [string]$Speed = '17.0 tok/s', [string]$Quota = '39%') {
    $widget.SetMetricColumns($Dots, $metricKeys, @{ Output=$Speed; Weekly=$Quota; Upload=$Upload; Download=$Download })
}
try {
    $hostForm.Show(); $widget.AttachForTest($hostForm.Handle,(New-Object Drawing.Rectangle(500,0,300,48)))
    $widget.SetContent(@('running','waiting'), 'tokcat test', 'CPU 10%  MEM 20%')
    $script:mainClicks=0; $widget.Add_Clicked({ $script:mainClicks++ })
    $script:networkClicks=0; $widget.Add_NetworkDoubleClicked({ $script:networkClicks++ })
    [Windows.Forms.Application]::DoEvents()
    Assert-Taskbar ($widget.ParentHandle -eq $hostForm.Handle -and $widget.Visible) 'Widget must be a visible child of its host.'
    Assert-Taskbar ([TokcatTaskbarWidget]::Caption($widget.Handle).Contains('CPU 10%')) 'Taskbar metrics must be exposed as accessible window text.'
    [void][TokcatTaskbarTestInput]::SendMessage($widget.Handle,0x0202,[IntPtr]::Zero,[IntPtr]::Zero)
    Assert-Taskbar ($script:mainClicks -eq 1) 'Clicking the taskbar widget must raise the details action.'
    Assert-Taskbar (([TokcatTaskbarTestInput]::GetClassLong($widget.Handle,-26) -band 8) -ne 0) 'The native window must opt into double-click messages.'
    function Invoke-MetricDoubleClick([int]$X,[int]$Y) {
        $point=[IntPtr](($Y -shl 16) -bor $X)
        foreach ($message in @(0x0201,0x0202,0x0203,0x0202)) {
            [void][TokcatTaskbarTestInput]::SendMessage($widget.Handle,$message,[IntPtr]::Zero,$point)
        }
    }
    # Mixed rows, a suppressed empty column and the same metrics in reverse order.
    $widget.SetMetricColumns(@(), [string[]]@('Cpu','Download','','','Upload','Weekly'), @{ Cpu='9%'; Download='11 K/s'; Upload='7 K/s'; Weekly='22%' })
    foreach ($dpi in @(96,120,144,192)) {
        $size=[Drawing.Size]::new($widget.PreferredWidth($dpi),48*$dpi/96)
        $x1=[int]($size.Width/4); $x2=[int](3*$size.Width/4)
        $y1=[int]($size.Height/4); $y2=[int](3*$size.Height/4)
        Assert-Taskbar ($widget.IsNetworkMetric([Drawing.Point]::new($x1,$y2),$size,$dpi) -and $widget.IsNetworkMetric([Drawing.Point]::new($x2,$y1),$size,$dpi)) "Missed a network metric at $dpi DPI."
        Assert-Taskbar (-not $widget.IsNetworkMetric([Drawing.Point]::new($x1,$y1),$size,$dpi) -and -not $widget.IsNetworkMetric([Drawing.Point]::new($x2,$y2),$size,$dpi)) "Non-network metric opened network at $dpi DPI."
    }
    Invoke-MetricDoubleClick 20 36
    Assert-Taskbar ($script:networkClicks -eq 1 -and $script:mainClicks -eq 2) 'Download double-click must open the network panel without a trailing main action.'
    Invoke-MetricDoubleClick 20 12
    Assert-Taskbar ($script:networkClicks -eq 1 -and $script:mainClicks -gt 2) 'The CPU row must still open the main panel.'
    $widget.SetMetricColumns(@('running'),[string[]]@('Upload','Download'),@{ Upload='7 K/s'; Download='11 K/s' })
    Invoke-MetricDoubleClick 60 12
    Invoke-MetricDoubleClick 4 12
    Assert-Taskbar ($script:networkClicks -eq 2) 'Upload must open network and task dots must not.'
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '15 K/s' '161 K/s'
    Assert-Taskbar ($widget.PreferredWidth(96) -lt 220) 'Default metrics must keep the compact reference layout.'
    Assert-Taskbar (-not [TokcatTaskbarWidget]::Caption($widget.Handle).Contains('CPU')) 'CPU must be omitted when disabled.'
    $stableWidth=$widget.PreferredWidth(96)
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '15 K/s' '161 K/s' '123456789 tok/s' '100%'
    Assert-Taskbar ($widget.PreferredWidth(96) -eq $stableWidth) 'Large rates and quota changes must retain the reserved width.'
    Assert-Taskbar ([TokcatTaskbarWidget]::Caption($widget.Handle).Contains('123456789 tok/s / wk 100%')) 'Both configured rows must remain accessible.'
    $widget.SetMetricColumns(@('running'), [string[]]@('FiveHour','Upload','','Cpu'), @{ FiveHour='51%'; Upload='15 K/s'; Cpu='21%' })
    Assert-Taskbar ([TokcatTaskbarWidget]::Caption($widget.Handle) -eq ('tokcat: 5h 51% / ' + [char]0x2191 + ': 15 K/s |  / CPU 21%')) 'Either row can contain any metric, including a blank.'
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '999 M/s' '0 K/s'
    Assert-Taskbar ($widget.PreferredWidth(96) -eq $stableWidth) 'Network digit changes must not move other columns.'
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '10.5 G/s' '1 M/s'
    Assert-Taskbar ($widget.PreferredWidth(96) -eq $stableWidth) 'Network unit changes must not resize the widget.'
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '15 K/s' '161 K/s'
    $preview=$widget.RenderPreview(96)
    try {
        Assert-Taskbar ($preview.GetPixel(0,0).A -eq 0) 'The taskbar background must be transparent.'
        $textRows=[TokcatTaskbarTestPixels]::Ink($preview,29,$preview.Width)
        $dotRows=[TokcatTaskbarTestPixels]::Ink($preview,0,25)
        Assert-Taskbar ($dotRows[0] -eq $textRows[0] -and $dotRows[1] -eq $textRows[1]) ('Dot-group edges must align with text: dots ' + ($dotRows -join ',') + '; text ' + ($textRows -join ','))
        $firstRows=[TokcatTaskbarTestPixels]::ColorRows($preview,[Drawing.Color]::Goldenrod.ToArgb())
        $secondRows=[TokcatTaskbarTestPixels]::ColorRows($preview,[Drawing.Color]::OrangeRed.ToArgb())
        $fourthRows=[TokcatTaskbarTestPixels]::ColorRows($preview,[Drawing.Color]::ForestGreen.ToArgb())
        Assert-Taskbar (($firstRows[1]-$firstRows[0]+1) -ge 7) 'Status dots must use the larger diameter.'
        Assert-Taskbar ($secondRows[0] -gt $firstRows[1]) 'Second dot must be below the first dot.'
        Assert-Taskbar ($fourthRows[0] -eq $firstRows[0]) 'Fourth dot must start the second column.'
        Assert-Taskbar ([TokcatTaskbarWidget]::Caption($widget.Handle).Contains('15 K/s')) 'Network values and units must have a separating space.'
        $preview.Save((Join-Path $env:TEMP 'tokcat-taskbar-preview.png'),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $preview.Dispose() }
    $before=$widget.RenderPreview(96)
    $widget.SetDotDimming(@($true,$true,$true,$true,$true,$true)); $dimmedPreview=$widget.RenderPreview(96)
    try {
        Assert-Taskbar (-not [TokcatTaskbarTestPixels]::SameRight($before,$dimmedPreview,$before.Width)) 'Reminder flashing must visibly dim the dots.'
        Assert-Taskbar ([TokcatTaskbarTestPixels]::SameRight($before,$dimmedPreview,$before.Width-29)) 'Dot flashing must leave metric positions and glyphs unchanged.'
    } finally { $dimmedPreview.Dispose(); $widget.SetDotDimming(@()) }
    Set-DemoMetrics @('running','waiting','failed','completed','stalled','approval') '0.3 K/s' '999 K/s'
    $after=$widget.RenderPreview(96); $font=[TokcatTaskbarWidget]::CreateTextFont(96); $surface=New-Object Drawing.Bitmap(1,1); $graphics=[Drawing.Graphics]::FromImage($surface)
    try {
        $flags=[Windows.Forms.TextFormatFlags]::NoPadding -bor [Windows.Forms.TextFormatFlags]::SingleLine -bor [Windows.Forms.TextFormatFlags]::NoPrefix
        $unitWidth=0; foreach($unit in @('K/s','M/s','G/s')) { $unitWidth=[math]::Max($unitWidth,[Windows.Forms.TextRenderer]::MeasureText($graphics,$unit,$font,[Drawing.Size]::Empty,$flags).Width) }
        Assert-Taskbar ([TokcatTaskbarTestPixels]::SameRight($before,$after,$unitWidth+2)) 'Rendered unit positions must stay fixed as numeric widths change.'
        $unitRows=[TokcatTaskbarTestPixels]::Ink($after,$after.Width-$unitWidth-2,$after.Width-2)
        Assert-Taskbar ($unitRows[1] -gt $unitRows[0]) 'The fixed unit region must contain visible glyphs.'
    } finally { $before.Dispose(); $after.Dispose(); $font.Dispose(); $graphics.Dispose(); $surface.Dispose() }
    Set-DemoMetrics @('running','completed') '15 K/s' '161 K/s'
    $preview=$widget.RenderPreview(96)
    try {
        $textRows=[TokcatTaskbarTestPixels]::Ink($preview,18,$preview.Width); $dotRows=[TokcatTaskbarTestPixels]::Ink($preview,0,14)
        Assert-Taskbar ($dotRows[0] -eq $textRows[0] -and $dotRows[1] -lt $textRows[1]) 'Two dots must occupy the fixed top and middle slots.'
    } finally { $preview.Dispose() }
    foreach ($dpi in @(144,192)) {
        $preview=$widget.RenderPreview($dpi); $scale=$dpi/96.0
        try {
            $textRows=[TokcatTaskbarTestPixels]::Ink($preview,[int](18*$scale),$preview.Width); $dotRows=[TokcatTaskbarTestPixels]::Ink($preview,0,[int](14*$scale))
            Assert-Taskbar ($dotRows[0] -eq $textRows[0] -and $dotRows[1] -lt $textRows[1]) 'Scaled dots must retain the fixed top and middle slots.'
        } finally { $preview.Dispose() }
    }
    Set-DemoMetrics @('running') '15 K/s' '161 K/s'
    foreach ($dpi in @(96,144,192)) {
        $preview=$widget.RenderPreview($dpi); $scale=$dpi/96.0
        try {
            $textRows=[TokcatTaskbarTestPixels]::Ink($preview,[int](18*$scale),$preview.Width); $dotRows=[TokcatTaskbarTestPixels]::Ink($preview,0,[int](14*$scale))
            Assert-Taskbar ($dotRows[0] -eq $textRows[0] -and $dotRows[1] -lt $preview.Height/2) 'A single dot must use the top slot at every DPI, without vertical centering.'
        } finally { $preview.Dispose() }
    }
    $widget.SetEnabled($false)
    Assert-Taskbar (-not $widget.Visible) 'Disabling the taskbar widget must hide it.'
    $hostForm.Close(); $hostForm.Dispose()
    $hostForm = New-Object Windows.Forms.Form; $hostForm.Size=New-Object Drawing.Size(1000,48); $hostForm.ShowInTaskbar=$false; $hostForm.Show()
    $widget.AttachForTest($hostForm.Handle,(New-Object Drawing.Rectangle(500,0,300,40)))
    Assert-Taskbar ($widget.ParentHandle -eq $hostForm.Handle) 'Widget must recover when the previous host is destroyed.'
} finally { $widget.Dispose(); $hostForm.Dispose() }
if ($RealTaskbar) {
    Assert-Taskbar ([TokcatTaskbarWidget]::PrimaryTaskbar -ne [IntPtr]::Zero) 'Explorer taskbar is not available.'
    $widget = New-Object TokcatTaskbarWidget
    $tick = New-Object Windows.Forms.Timer; $tick.Interval=300
    $context = New-Object Windows.Forms.ApplicationContext
    $deadline = [datetimeoffset]::UtcNow.AddSeconds(12); $outcome = [pscustomobject]@{ Passed=$false; Status='' }
    $tick.Add_Tick({
        $widget.RefreshAttachment()
        if ($widget.Embedded) {
            $outcome.Passed = [TokcatTaskbarWidget]::TaskbarBounds.Contains($widget.WindowBounds) -and -not $widget.OverlapsButtons
            $outcome.Status = $widget.Status; $tick.Stop(); $context.ExitThread()
        } elseif ([datetimeoffset]::UtcNow -gt $deadline) { $outcome.Status=$widget.Status; $tick.Stop(); $context.ExitThread() }
    })
    try {
        $widget.SetContent(@('running','waiting'),'tokcat taskbar test','CPU 10%  MEM 20%'); $widget.SetEnabled($true); $tick.Start()
        [Windows.Forms.Application]::Run($context)
        Assert-Taskbar $outcome.Passed ('Real taskbar embedding failed: ' + $outcome.Status)
        Write-Output ('Explorer taskbar child verified: ' + $widget.WindowBounds)
    } finally { $tick.Dispose(); $widget.Dispose(); $context.Dispose() }
}
Write-Output 'Taskbar embedding checks passed.'
