param([string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'dist\launcher-radial-preview'))
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Load-Launcher.ps1')
[Windows.Forms.Application]::EnableVisualStyles()
function Assert-Radial($condition,[string]$message) { if (-not $condition) { throw $message } }
function Pump-Radial([int]$milliseconds) {
    $deadline=[datetimeoffset]::UtcNow.AddMilliseconds($milliseconds)
    do { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 10 } while ([datetimeoffset]::UtcNow -lt $deadline)
}
$positions=[Collections.Generic.Dictionary[int,Drawing.PointF]]::new()
# Ensure grapheme handling never turns all letters into one straight text run.
$arc=[Drawing.Bitmap]::new(300,300); $arcGraphics=[Drawing.Graphics]::FromImage($arc); $arcFont=[Drawing.Font]::new('Consolas',18,[Drawing.GraphicsUnit]::Pixel)
try {
    $arcGraphics.Clear([Drawing.Color]::Black); $arcGraphics.TranslateTransform(150,150)
    [TokcatLauncherRadial]::DrawArcText($arcGraphics,'hello world',76,[Math]::PI*1.5,[Math]::PI*0.76,$arcFont,[Drawing.Color]::White,$true,-1,0,-1,0)
    $top=300; $bottom=0
    foreach($y in 40..120) { foreach($x in 50..250) { if($arc.GetPixel($x,$y).R -gt 100) { $top=[Math]::Min($top,$y); $bottom=[Math]::Max($bottom,$y) } } }
    Assert-Radial ($bottom-$top -gt 24) 'Letters must follow a circular baseline instead of joining into a flat text run.'
    # Clipping a long paste must keep the same glyphs, selection and marked
    # range as the local text around the caret, including joined emoji.
    function Get-ArcHash([string]$text,[int]$caret) {
        $arcGraphics.Clear([Drawing.Color]::Black)
        [TokcatLauncherRadial]::DrawArcText($arcGraphics,$text,76,[Math]::PI*1.5,[Math]::PI*0.76,$arcFont,[Drawing.Color]::White,$true,$caret,2,$caret,3)
        $stream=[IO.MemoryStream]::new(); $hash=[Security.Cryptography.SHA256]::Create()
        try { $arc.Save($stream,[Drawing.Imaging.ImageFormat]::Png); return [Convert]::ToBase64String($hash.ComputeHash($stream.ToArray())) }
        finally { $stream.Dispose(); $hash.Dispose() }
    }
    $padding='abcd' * 1024
    $local=('abcd' * 10)+'👩‍💻中文'+('efgh' * 10)
    Assert-Radial ((Get-ArcHash ($padding+$local+$padding) ($padding.Length+40)) -eq (Get-ArcHash $local 40)) 'A middle caret must retain local glyphs and IME marks.'
    Assert-Radial ((Get-ArcHash ($padding+$local) ($padding.Length+$local.Length)) -eq (Get-ArcHash $local $local.Length)) 'A trailing caret must retain the visible suffix.'
    Assert-Radial ((Get-ArcHash ($local+$padding) 0) -eq (Get-ArcHash $local 0)) 'A leading caret must retain the visible prefix.'
} finally { $arcFont.Dispose();$arcGraphics.Dispose();$arc.Dispose() }
# Match the Mac layout's published test vectors, including its lower-pair scan.
$weighted=[TokcatRadialLayout]::new([double[]]@(1,4,2,0.25))
Assert-Radial (($weighted.Slots.Index -join ',') -eq '1,2,0,3') 'The highest weight must complete the input circle.'
Assert-Radial ($weighted.Slots[0].Radius -eq 76 -and $weighted.Slots[0].Span -eq [Math]::PI) 'The input and leading result share a 76-point circle.'
Assert-Radial (([TokcatRadialLayout]::new([double[]]@())).Diameter -eq 226) 'The empty wheel has a 226-point canvas.'
$nine=[TokcatRadialLayout]::new([double[]]@(1,1,1,1,1,1,1,1,1))
Assert-Radial (($nine.Slots.Ring -join ',') -eq '0,1,1,1,2,2,2,2,2') 'Outer rings have capacities 3, 5, 7, ...'
foreach($case in @(@(0,'Down',3),@(4,'Up',0),@(0,'Up',-1),@(1,'Down',-1),@(-1,'Up',1),@(-1,'Down',0),@(0,'Right',2),@(0,'Left',3),@(2,'Right',8),@(8,'Left',2),@(4,'Down',4),@(8,'Right',8),@(999,'Down',0))) {
    Assert-Radial ($nine.Neighbor($case[0],[Windows.Forms.Keys]$case[1],$positions) -eq $case[2]) ('Mac directional parity: '+($case -join ' '))
}
foreach($count in 2..18) {
    $layout=[TokcatRadialLayout]::new([double[]]@(1..$count | ForEach-Object {1}))
    foreach($slot in $layout.Slots) {
        Assert-Radial ($layout.HitTest($slot.Center,$false) -eq $slot.Index -and $layout.HitTest($slot.Center,$true) -eq $slot.Index) 'Every visible sector must be clickable and aimable.'
    }
}
Assert-Radial ($nine.HitTest([Drawing.PointF]::Empty,$true) -eq -1 -and $nine.HitTest([Drawing.PointF]::new(0,-74),$true) -eq -1) 'The center and input arc must never execute a result.'
Assert-Radial ($nine.HitTest([Drawing.PointF]::new(0,104),$false) -eq -1) 'The gap between circles must stay transparent and unselectable.'
$invalid=[TokcatRadialLayout]::new([double[]]@([double]::NaN,[double]::PositiveInfinity,-5,0,1e12,0.001))
foreach($slot in $invalid.Slots) { Assert-Radial (-not [double]::IsNaN($slot.Span) -and $slot.Span -ge 0.419) 'Invalid usage weights must retain finite readable arcs.' }
$motion=[TokcatRadialMotion]::new()
$initial=[TokcatLauncherResult[]]@(0..3 | ForEach-Object { [TokcatLauncherResult]@{Key=('fixture:'+$_);Title=('结果 '+$_);RadialWeight=1} })
$motion.Update($initial,[TokcatRadialLayout]::new([double[]]@(1,1,1,1)),$false)
$reordered=[TokcatLauncherResult[]]@($initial[3],$initial[0],$initial[1],$initial[2])
$motion.Update($reordered,[TokcatRadialLayout]::new([double[]]@(1,1,1,1)),$true)
if (-not [TokcatRadialMotion]::ReducedMotion) {
    $motion.Advance(0.3)
    Assert-Radial ($motion.IsAnimating -and $motion.Flow -gt 0) 'Reflow uses a liquid spring over 0.96 seconds.'
    foreach($entry in $motion.Entries) { Assert-Radial ($entry.Id -in $initial.Key) 'Reflow retains identities across reorder.' }
    foreach($bridge in $motion.Bridges) { Assert-Radial ($bridge.Radius -gt 0 -and $bridge.End -gt $bridge.Start) 'Liquid bridges stay on a circular ring.' }
    $motion.Update([TokcatLauncherResult[]]@($initial[0]),[TokcatRadialLayout]::new([double[]]@(1)),$true)
    Assert-Radial (@($motion.Entries | Where-Object Departing).Count -eq 3) 'Interrupted reflows retain retiring entries until they fade.'
    $motion.Advance(0.96)
}
$motion.Finish()
Assert-Radial (-not $motion.IsAnimating -and $motion.Extent -eq 113) 'Settling removes retired bubbles and shrinks the canvas.'

$tempParent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
$testRoot=Join-Path $tempParent ('tokcat-radial-test-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$palette=[Drawing.Color[]]@([Drawing.Color]::WhiteSmoke,[Drawing.Color]::White,[Drawing.Color]::Black,[Drawing.Color]::Gray,[Drawing.Color]::AliceBlue)
$controller=$null
try {
    $settings=[TokcatLauncherSettings]::new(); $settings.Skin='radial'; $settings.AutoTextColor=$true
    $oldPath=Join-Path $testRoot 'older.json'
    [IO.File]::WriteAllText($oldPath,'{"Skin":"radial","Version":1}')
    $old=[TokcatLauncherSettings]::Load($oldPath)
    Assert-Radial $old.RadialAutoExpand 'The new option defaults on when missing from saved settings.'
    $old.RadialAutoExpand=$false
    $old.Save($oldPath)
    Assert-Radial (-not ([TokcatLauncherSettings]::Load($oldPath)).RadialAutoExpand) 'The auto-expand opt-out survives restart.'
    $settings.LauncherPalette='silver'; $settings.RadialPalette='tokyo'
    $settings.DictionaryPath=Join-Path $testRoot 'dictionary.json'
    $longHistory = 'tran+this is a long query recalled from history'
    $settings.Remember($longHistory,$null)
    $settings.Remember('tran+first',$null); $settings.Remember('tran+second',$null)
    [IO.File]::WriteAllText($settings.DictionaryPath,'{"hello":"你好；问候。\nHello, world!\n这是一段可以滚动阅读和复制的词典释义。"}',[Text.UTF8Encoding]::new($false))
    $settingsPath=Join-Path $testRoot 'launcher.json'; $settings.Save($settingsPath)
    Assert-Radial (([TokcatLauncherSettings]::Load($settingsPath)).Skin -eq 'radial') 'The third skin persists without replacing cyber.'
    $controller=[TokcatLauncherController]::new($settingsPath,$palette,$false)
    $controller.Show(); Pump-Radial 100
    $window=$controller.Window; $nativeEditor=$window.Query
    Assert-Radial ($window.Appearance.Film.Id -eq 'tokyo') 'A reopened real wheel uses its independent palette.'
    Assert-Radial ($window.Appearance.IsRadial -and $window.Radial.Following -and $window.Width -eq $window.Height) 'The real radial popup opens as a square following the pointer.'
    Assert-Radial ($window.Results.Items.Count -eq 0 -and -not $window.Hint.Visible) 'The empty wheel contains only its input arc.'
    Assert-Radial ($null -ne $window.Query.Region) 'The native editor remains focusable with its straight selection fill clipped out.'
    $keyDown=$window.GetType().GetMethod('QueryKeyDown',[Reflection.BindingFlags]'Instance,NonPublic')
    function Press-ControlUp {
        $key = [Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Control -bor [Windows.Forms.Keys]::Up)
        [void]$keyDown.Invoke($window,[object[]]@($window.Query,$key))
        Assert-Radial $key.SuppressKeyPress 'Ctrl+Up is consumed by wheel navigation.'
    }
    Press-ControlUp
    Assert-Radial ($window.Results.SelectedIndex -eq -1 -and $window.Query.Text -eq '' -and -not $window.BrowsingHistory) 'Without an upper result Ctrl+Up stays on the input.'
    $window.Query.Text='tran+my draft'
    $window.Query.Select(2,0)
    Assert-Radial ($window.Radial.BeginAim()) 'Holding Ctrl starts a pointing gesture.'
    $window.Radial.PointAim([Drawing.PointF]::new(0,76))
    Assert-Radial ($window.Radial.AimIndex -eq 0) 'The ray points below the input before the shortcut.'
    Press-ControlUp
    $release=[Windows.Forms.Message]::Create($window.Query.Handle,0x0101,[IntPtr]([int][Windows.Forms.Keys]::ControlKey),[IntPtr]::Zero)
    [void]$window.Radial.PreFilterMessage([ref]$release)
    Assert-Radial ($window.Visible -and -not $window.Radial.PointerLocked -and $window.Results.SelectedIndex -eq 1 -and -not $window.BrowsingHistory -and $window.Query.Text -eq 'tran+my draft' -and $window.Query.SelectionStart -eq 2) 'Ctrl+Up selects above the original input and release preserves the draft and caret.'
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Up)))
    $window.Radial.Motion.Finish()
    Press-ControlUp
    Assert-Radial ($window.Results.SelectedIndex -eq 1 -and $window.BrowsingHistory -and $window.Query.Text -eq 'tran+second') 'Ctrl+Up leaves a recalled entry without stepping to the older entry.'
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Up)))
    Assert-Radial ($window.Query.Text -eq 'tran+first') 'Up continues browsing history after the first recalled query.'
    function Press-Arrow([Windows.Forms.Keys]$arrow) {
        [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new($arrow)))
    }
    Press-Arrow Up
    Pump-Radial 650
    Assert-Radial ($window.Radial.IsList -and $window.Query.Text -eq $longHistory -and $window.BrowsingHistory) 'A long recalled query expands without losing history.'
    Press-Arrow Up
    Assert-Radial ($window.Results.SelectedIndex -eq 0 -and $window.BrowsingHistory) 'Up past the oldest entry selects the first list row.'
    Press-Arrow Up
    Press-ControlUp
    Assert-Radial ($window.Results.SelectedIndex -eq 0 -and $window.Query.Text -eq $longHistory) 'Ctrl+Up jumps to the first list row.'
    Press-Arrow Up
    Press-Arrow Down
    Pump-Radial 650
    Assert-Radial (-not $window.Radial.IsList -and $window.Query.Text -eq 'tran+first') 'Down resumes newer history from the list input.'
    $window.Radial.Motion.Finish()
    Press-ControlUp
    Assert-Radial ($window.Results.SelectedIndex -ge 0 -and $window.Query.Text -eq 'tran+first') 'Ctrl+Up selects above a short history entry.'
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    Assert-Radial ($window.Results.SelectedIndex -eq -1 -and $window.BrowsingHistory) 'Moving back into the input preserves the history position.'
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    Assert-Radial ($window.Query.Text -eq 'tran+second') 'Down recalls newer history before spatial navigation resumes.'
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    Assert-Radial ($window.Results.SelectedIndex -eq -1 -and $window.Query.Text -eq 'tran+my draft' -and $window.Query.SelectionStart -eq 2) 'The draft and native caret are restored before leaving the input.'
    $window.Radial.Motion.Finish()
    [void]$keyDown.Invoke($window,[object[]]@($window,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
    $right=[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Right)
    [void]$keyDown.Invoke($window,[object[]]@($window,$right))
    Assert-Radial ($right.SuppressKeyPress -and $window.Visible -and $window.Query.SelectionStart -eq 2) 'Arrows on results only move selection.'
    $window.Query.Text='hello'
    Assert-Radial (@($window.Results.Items | Where-Object Kind -eq 'translate').Count -eq 1 -and -not $window.DictionaryDefinition) 'Bare words offer opt-in translation without automatically opening definitions.'
    Assert-Radial (@($window.Results.Items | Where-Object Key -eq 'web-search').Count -eq 1) 'Every query has a small web search choice.'
    $translate=@($window.Results.Items | Where-Object Kind -eq 'translate')[0]
    $window.Results.SelectedItem=$translate; $controller.SubmitSelection()
    Pump-Radial 700
    Assert-Radial ($window.DictionaryDefinition -like '你好*') 'Selecting translation reveals the configured local dictionary.'
    Assert-Radial (@($window.Results.Items | Where-Object Kind -eq 'definition').Count -eq 1) 'Definitions provide a separate copy choice.'
    Assert-Radial ($window.Radial.DefinitionBounds.Width -ge 420*$window.LayoutScale) 'The enlarged reading surface is visible.'
    $reading=$window.Radial.GetType().GetField('readingText',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($window.Radial)
    Assert-Radial ($reading.Width -ge 355*$window.LayoutScale -and $reading.ReadOnly) 'The wheel has a selectable wider text area.'
    $window.Radial.BeginAim() | Out-Null; $window.Radial.PointAim([Drawing.PointF]::new(0,76))
    $wheel=[Windows.Forms.Message]::Create($window.Handle,0x020A,[IntPtr]::new(-120*65536),[IntPtr]::Zero)
    Assert-Radial ($window.Radial.PreFilterMessage([ref]$wheel) -and $window.Radial.Reading -and $window.Radial.AimIndex -eq -1) 'Ctrl+scroll reads definitions and clears the ray target.'
    $window.Radial.FinishAim($true)
    Assert-Radial ($window.Visible -and -not $window.Radial.PointerLocked) 'Releasing a reading gesture cannot submit the copy choice.'
    $editHandle=$window.Query.Handle
    $window.Query.Select(1,3)
    $window.Results.SelectedIndex=1
    $choice=$window.Results.SelectedItem
    $command=$window.GetType().GetMethod('ProcessCmdKey',[Reflection.BindingFlags]'Instance,NonPublic')
    function Press-Tab {
        $tab=[Windows.Forms.Message]::Create($editHandle,0x0100,[IntPtr]9,[IntPtr]0)
        Assert-Radial ($command.Invoke($window,[object[]]@($tab,[Windows.Forms.Keys]::Tab))) 'Tab is consumed by the radial editor.'
    }
    Press-Tab
    if (-not [TokcatRadialMotion]::ReducedMotion) {
        Assert-Radial ($window.Radial.ParticleCount -eq 4928) 'A populated wheel emits input dust and result dust.'
    }
    Pump-Radial 680
    Assert-Radial ($window.Radial.IsList -and $window.Results.Visible -and $window.Radial.DefinitionBounds.Height -gt 0 -and $window.Radial.Following) 'The list embeds actions and the local definition.'
    Assert-Radial ($window.Query.Handle -eq $editHandle -and $window.Query.Focused -and $window.Query.SelectedText -eq 'ell' -and $window.Results.SelectedItem -eq $choice) 'Tab preserves native edit focus, selection and candidate identity.'
    $listReader=$window.GetType().GetField('definition',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($window)
    Assert-Radial ($listReader.Visible -and $listReader.Text -like '*你好*') 'The native list reader contains the definition.'
    $press=[Windows.Forms.Message]::Create($editHandle,0x0100,[IntPtr]17,[IntPtr]::Zero)
    [void]$window.Radial.PreFilterMessage([ref]$press)
    Assert-Radial (-not $window.Radial.Following -and -not $window.Radial.Aiming -and $window.Radial.PreFilterMessage([ref]$wheel)) 'Ctrl pins the list and scrolls the definition.'
    [void]$window.Radial.PreFilterMessage([ref]$release)
    Assert-Radial ($window.Radial.Following -and $window.Visible -and $window.Results.SelectedItem -eq $choice) 'Releasing Ctrl resumes tracking without executing a row.'
    Press-Tab
    Pump-Radial 670
    Assert-Radial (-not $window.Radial.IsList -and $window.Query.Handle -eq $editHandle -and $window.Query.SelectedText -eq 'ell' -and $window.Results.SelectedItem -eq $choice) 'Returning to the wheel preserves the native editor.'
    $controller.ShowWebTranslations()
    Assert-Radial (-not $window.DictionaryDefinition -and @($window.Results.Items | Where-Object Kind -eq 'translation').Count -eq 2) 'Web translation remains reachable from the dictionary.'
    Assert-Radial ($window.Radial.AutoExpand -and [TokcatLauncherRadial]::InputFill('abcdefghijk') -lt 1 -and [TokcatLauncherRadial]::InputFill('长输入应按实际宽度展开') -gt 1) 'Old settings expand by measured width, including CJK.'
    $window.Query.Text='abcdefghijklm'
    Assert-Radial ($window.Radial.Pressure -gt 0 -and -not $window.Radial.IsList) 'The input arc lights up near capacity.'
    Press-Tab
    Pump-Radial 110
    $phase=$window.Radial.ListProgress
    Press-Tab
    if (-not [TokcatRadialMotion]::ReducedMotion -and $phase -lt 1) {
        Assert-Radial ($phase -gt 0 -and $window.Radial.SwitchingLayout -and $window.Radial.ListProgress -eq $phase) 'Tab reverses the in-flight transition at the same phase.'
    }
    Pump-Radial 670
    Assert-Radial (-not $window.Radial.IsList -and -not $window.Radial.SwitchingLayout -and $window.Opacity -eq 1) 'Reversal leaves a fully visible wheel.'
    $window.Query.Text='tran+'+('长文本 原生换行 ' * 20)
    Pump-Radial 680
    Assert-Radial ($window.Radial.IsList -and $window.Query.Height -ge 3*$window.Query.Font.Height -and $window.Query.Height -lt 5*$window.Query.Font.Height -and $null -eq $window.Query.Region) 'Long text expands up to four native lines.'
    Press-Arrow Down
    Assert-Radial ($window.Results.SelectedIndex -eq 0) 'Down enters the list.'
    Press-Arrow Up
    Assert-Radial ($window.Results.SelectedIndex -eq -1) 'Up restores input editing.'
    $window.Query.Clear()
    Pump-Radial 670
    Press-Tab
    if (-not [TokcatRadialMotion]::ReducedMotion) {
        Assert-Radial ($window.Radial.ParticleCount -eq 1856) 'An empty wheel emits only upper arc dust.'
    }
    Press-Tab
    Pump-Radial 80
    Assert-Radial ($window.Radial.ParticleCount -eq 0 -and -not $window.Radial.IsList) 'Reversing an empty burst releases the frame and cloud.'
    $window.Radial.AutoExpand=$false
    $window.Query.Text='manual only even for a long query'
    Assert-Radial (-not $window.Radial.IsList -and $window.Radial.Pressure -eq 0) 'Manual mode disables automatic expansion and pressure.'
    Press-Tab
    Pump-Radial 670
    Assert-Radial ($window.Radial.IsList) 'Manual Tab remains available.'
    $window.Query.Clear()
    Pump-Radial 670
    Assert-Radial (-not $window.Radial.IsList) 'Clearing the query resets manual mode.'
    $window.Radial.AutoExpand=$true
    $window.Query.Text='sqrt(9)+2^3'; Pump-Radial 80
    Assert-Radial ($window.Results.Items[0].Kind -eq 'calculation' -and $window.Results.Items[0].Title -eq '11') 'Calculator results occupy the primary bubble.'
    $window.Radial.Navigate([Windows.Forms.Keys]::Right)
    Assert-Radial (-not $window.Radial.Following) 'Spatial keyboard selection freezes the wheel.'
    $window.Radial.BeginAim() | Out-Null
    Assert-Radial ($window.Radial.Aiming -and -not $window.Radial.PointerLocked) 'Ctrl freezes the wheel and leaves the system pointer free.'
    $pressVector=$window.Radial.AimVector
    $window.Radial.PointAim([Drawing.PointF]::new(($pressVector.X+1),$pressVector.Y))
    Assert-Radial ($window.Radial.AimIndex -eq -1) 'Tiny pointer jitter does not arm an edge-clamped result.'
    $window.Radial.FinishAim($true)
    Assert-Radial ($window.Visible -and -not $window.Radial.PointerLocked) 'A Ctrl tap in the dead zone neither submits nor keeps the pointer locked.'
    $window.Radial.BeginAim() | Out-Null; $window.Radial.PointAim([Drawing.PointF]::new(0,76))
    $window.Radial.PointAim([Drawing.PointF]::new(0,700))
    Assert-Radial ($window.Radial.AimVector.Y -eq 700) 'The ray tracks the actual cursor beyond the outer radius.'
    $window.Radial.CancelAim()
    Assert-Radial ($window.Visible -and -not $window.Radial.PointerLocked) 'Cancelling a populated aim never executes it.'
    $window.Query.Text='setup'; $opened=@{Value=$false}; $controller.add_OpenSettings({$opened.Value=$true}.GetNewClosure())
    $window.Radial.BeginAim() | Out-Null; $window.Radial.PointAim([Drawing.PointF]::new(0,76)); $window.Radial.FinishAim($true)
    Assert-Radial ($opened.Value -and -not $window.Visible -and -not $window.Radial.PointerLocked) ('Release executes the sector under the ray and restores the pointer. opened='+$opened.Value+' visible='+$window.Visible+' locked='+$window.Radial.PointerLocked+' hint='+$window.Hint.Text+' kinds='+($window.Results.Items.Kind -join ','))
    $controller.Show(); $window.Query.Text='输入中文 café 👩‍💻 é'; Pump-Radial 80
    Assert-Radial ($window.Query -eq $nativeEditor -and $window.Query.IsHandleCreated) 'The native editor is retained for IME and Unicode.'
    $window.Appearance.Configure('cyber',$true)
    Assert-Radial ($window.Appearance.IsCyber -and -not $window.Appearance.IsRadial -and $window.Query -eq $nativeEditor) 'Switching back preserves Cyber Floating and the native editor.'
    Assert-Radial ($window.Width -eq [Math]::Round(560*$window.LayoutScale) -and $window.Query.Parent.Dock -eq 'Top') 'Floating restores its regular width and input layout.'
    $window.Appearance.Configure('classic',$false)
    Assert-Radial (-not $window.Appearance.IsCyber -and $window.TransparencyKey.IsEmpty) 'Classic restores its opaque native surface.'
    $window.Hide()

    # Deterministic native raster previews use a generated wallpaper, never user content.
    $preview=[TokcatLauncherWindow]::new($palette); $preview.IsPreview=$true
    try {
        foreach($light in @($true,$false)) {
            foreach($mode in @('empty','applications','translation','calculation','unicode')) {
                $preview.Appearance.Configure('radial',$true)
                $preview.Query.Text=switch($mode) { empty {''} applications {'应用'} translation {'tran+hello'} calculation {'sqrt(9)+2^3'} unicode {'输入中文 café 👩‍💻 é 很长的测试文本'} }
                $rows=switch($mode) {
                    empty { @() }
                    applications { @(0..8 | ForEach-Object { [TokcatLauncherResult]@{Title=(@('记事本','计算器','浏览器','文件管理器','设置','终端','代码编辑器','翻译','网页搜索')[$_]);Kind='settings';Key=('preview:'+$_);RadialWeight=(2/(1+$_*0.25))} }) }
                    translation { @([TokcatLauncherResult]@{Title='翻译';Kind='translate';Key='translate';RadialWeight=1.8},[TokcatLauncherResult]@{Title='网页搜索';Kind='website';Key='web-search';RadialWeight=0.25}) }
                    calculation { @([TokcatLauncherResult]@{Title='11';Kind='calculation';Key='calculation'},[TokcatLauncherResult]@{Title='网页搜索';Kind='website';Key='web-search';RadialWeight=0.25}) }
                    unicode { @([TokcatLauncherResult]@{Title='中文与 café 👩‍💻';Kind='translation';Key='unicode'}) }
                }
                $preview.SetResults([TokcatLauncherResult[]]$rows,''); $preview.Radial.Motion.Finish()
                $source=[Drawing.Bitmap]::new($preview.Width,$preview.Height)
                $graphics=[Drawing.Graphics]::FromImage($source)
                try { $graphics.Clear($(if($light){[Drawing.Color]::FromArgb(228,238,232)}else{[Drawing.Color]::FromArgb(22,32,48)})); $preview.Appearance.UsePreviewBackground($source) } finally { $graphics.Dispose();$source.Dispose() }
                $image=$preview.Radial.Render()
                try {
                    Assert-Radial ($image.GetPixel(0,0).A -eq 0 -and $image.GetPixel($image.Width/2,$image.Height/2).A -eq 0) 'Unused center and outer corners remain transparent.'
                    $theme=if($light){'light'}else{'dark'}
                    $image.Save((Join-Path $OutputDirectory ('radial-'+$theme+'-'+$mode+'.png')),[Drawing.Imaging.ImageFormat]::Png)
                } finally { $image.Dispose() }
            }
        }
        # Keep the same items, size and theme while switching films. Both the
        # gradient and the curved label/icon caches must follow the new pick.
        $pixels=@{}
        foreach ($film in [TokcatLauncherFilm]::All) {
            $preview.Appearance.Configure('radial',$true,$film.Id)
            $preview.Appearance.UpdateBrightness(1)
            Assert-Radial ($preview.Appearance.Foreground -eq $film.Ink) 'Light backgrounds use the ink color.'
            $preview.Appearance.UpdateBrightness(0)
            Assert-Radial ($preview.Appearance.Foreground -eq $film.Light) 'Dark backgrounds use the light color.'
            $builds=$preview.Radial.SpriteBuildCount
            $frame=$preview.Radial.Render()
            try {
                Assert-Radial ($frame.GetPixel(0,0).A -eq 0 -and $frame.GetPixel($frame.Width/2,$frame.Height/2).A -eq 0) 'Film tint stays inside the fog mask.'
                $pixels[$frame.GetPixel($frame.Width/2,[int]($frame.Height/2+76*$preview.Radial.Scale)).ToArgb()]=$true
                Assert-Radial ($preview.Radial.SpriteBuildCount -gt $builds) 'A palette change refreshes the curved labels.'
            } finally { $frame.Dispose() }
        }
        Assert-Radial ($pixels.Count -eq 10) 'Each palette renders a distinct wheel.'
    } finally { $preview.Dispose() }
    Write-Output 'Windows radial launcher parity checks passed.'
    Write-Output $OutputDirectory
} finally {
    if($controller) { $controller.Dispose() }
    $resolved=[IO.Path]::GetFullPath($testRoot)
    if($resolved.StartsWith($tempParent,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($resolved) -match '^tokcat-radial-test-[0-9a-f]{32}$') { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
