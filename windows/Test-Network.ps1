$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Load-DesktopUi.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'NetworkTrace.cs')
function Assert-Network($ok, $description) { if (-not $ok) { throw $description } }

$sampler = New-Object TokcatNetworkRateSampler
function Get-FixtureCounters([long]$bytes) {
    $counters = New-Object 'System.Collections.Generic.Dictionary[string,long[]]'
    $counters.Add('ethernet',[long[]]@($bytes,500))
    return $counters
}
$null = $sampler.Observe((Get-FixtureCounters 100),0)
$first = $sampler.Observe((Get-FixtureCounters 200),1)
$second = $sampler.Observe((Get-FixtureCounters 600),3)
Assert-Network ($first.Down -eq 100 -and $second.Down -gt 100 -and $second.Down -lt 200) 'The sidebar and graph need a smoothed rate.'
Assert-Network ($second.Received -eq 400 -and $second.Duration -eq 2) 'Raw transfer must be independent of smoothing.'
$reset = $sampler.Observe((Get-FixtureCounters 50),4)
Assert-Network ($reset.Down -eq 0 -and $reset.Received -eq 0) 'Counter reset must clear smoothing.'
$null = $sampler.Observe($null,5)
Assert-Network ($null -eq $sampler.Observe((Get-FixtureCounters 50000),6)) 'A failed read must invalidate the baseline.'

$history = New-Object TokcatNetworkHistory
$now = [datetime]::UtcNow
$history.Record($now.AddSeconds(-59),$second)
$history.Record($now,$first)
$summary = $history.Last(60)
Assert-Network ($summary.Received -eq 300 -and $summary.Duration -eq 2 -and $summary.PeakDown -eq $second.Down) 'Partial oldest interval or gap accounting is wrong.'
Assert-Network ($history.Last(300).Received -eq 500) 'Longer windows should retain both samples.'
$history.Record($now.AddSeconds(10),[TokcatNetworkRateSampler+Rate]@{Duration=10;Received=90000})
Assert-Network ($null -eq $history.Latest -and $history.Last(300).Received -eq 500) 'Sleep must leave a gap.'
$history.Record($now.AddHours(1),$null)
Assert-Network ($history.Last(7200).Samples.Count -eq 0) 'Expired samples must be removed from memory.'
$history.Record($now,$first)
$history.Record($now.AddSeconds(-1),$null)
Assert-Network ($history.Last(60).Samples.Count -eq 0) 'A clock rollback must reset the time axis.'

$apps = New-Object TokcatApplicationTraffic
$apps.Add('Browser','C:\App\Browser.exe',15,5)
$apps.Add('Browser','C:\app\browser.exe',35,5)
$apps.Add('Work','C:\App\Work.exe',0,40)
$apps.Add('Silent',$null,0,0)
Assert-Network ($apps.Rank(0).Count -eq 2 -and $apps.Rank(0)[0].Processes -eq 2 -and $apps.Total(0) -eq 100) 'Group processes by application path.'
Assert-Network ($apps.Rank(1).Count -eq 1 -and $apps.Rank(1)[0].Down -eq 50) 'Downloads should exclude zero-share applications.'
Assert-Network ($apps.Rank(2)[0].Name -eq 'Work' -and $apps.Rank(2)[0].Up/$apps.Total(2) -eq 0.8) 'Upload ranking must use upload totals.'

$tcp = New-Object TokcatApplicationTraffic
$tcp.AddConnections('Browser','C:\App\Browser.exe',2)
$tcp.AddConnections('Browser','C:\app\browser.exe',1)
$tcp.AddConnections('Work','C:\App\Work.exe',1)
$tcp.AddConnections('Idle',$null,0)
$rank = $tcp.RankConnections()
Assert-Network ($rank.Count -eq 2 -and $rank[0].Processes -eq 2 -and $rank[0].Connections -eq 3) 'TCP counts must group processes and rank by established endpoints.'
Assert-Network ($tcp.ConnectionShare($rank[0]) -eq 0.75 -and $tcp.ConnectionShare($rank[1]) -eq 0.25) 'Shares must use the full scope count.'
Assert-Network ($tcp.Total(0) -eq 0 -and $tcp.Rank(0).Count -eq 0 -and $apps.Connections -eq 0) 'Connection counts must stay separate from bytes.'

# Both endpoints of a loopback pair belong to this process. A listening
# socket alone must not enter the established connection ranking.
function Get-LocalEndpointCount {
    $path = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $total = 0
    foreach ($row in ([TokcatTcpConnections]::Read())[1].RankConnections()) {
        if ($row.Path -eq $path) { $total += $row.Connections }
    }
    return $total
}
$addresses = @([Net.IPAddress]::Loopback)
if ([Net.Sockets.Socket]::OSSupportsIPv6) { $addresses += [Net.IPAddress]::IPv6Loopback }
foreach ($address in $addresses) {
    $before = Get-LocalEndpointCount
    $listener = [Net.Sockets.TcpListener]::new($address,0)
    $client = [Net.Sockets.TcpClient]::new($address.AddressFamily)
    $peer = $null
    try {
        $listener.Start()
        Assert-Network ((Get-LocalEndpointCount) -eq $before) 'A listener was counted as an established TCP connection.'
        $client.Connect($address,$listener.LocalEndpoint.Port)
        $peer = $listener.AcceptTcpClient()
        Assert-Network ((Get-LocalEndpointCount) -eq ($before + 2)) "Missing established endpoints on $address."
    } finally {
        $client.Close()
        if ($peer) { $peer.Close() }
        $listener.Stop()
    }
}

# Exercise native payload decoding and the actual binary frame format without elevation.
$trace = New-Object TokcatNetworkTrace
$buffer = [Runtime.InteropServices.Marshal]::AllocHGlobal(48)
$stream = New-Object IO.MemoryStream
$writer = [IO.BinaryWriter]::new($stream)
$reader = [IO.BinaryReader]::new($stream)
try {
    [Runtime.InteropServices.Marshal]::Copy([byte[]]::new(48),0,$buffer,48)
    [Runtime.InteropServices.Marshal]::WriteInt32($buffer,0,$PID)
    [Runtime.InteropServices.Marshal]::WriteInt32($buffer,4,100)
    foreach ($id in @(10,11,26,27,42,43,58,59,12)) { $trace.Accumulate($id,$buffer,48) }
    $trace.Accumulate(10,$buffer,3)
    [Runtime.InteropServices.Marshal]::WriteByte($buffer,12,127)
    $trace.Accumulate(43,$buffer,48)
    [Runtime.InteropServices.Marshal]::WriteByte($buffer,12,0)
    [Runtime.InteropServices.Marshal]::WriteByte($buffer,23,1)
    $trace.Accumulate(26,$buffer,48)
    $trace.WriteFrame($writer,2)
    $trace.WriteFrame($writer,1)
    $stream.Position = 0
    $frame = [TokcatApplicationTraffic]::ReadFrame($reader)
    Assert-Network ($frame[0].Down -eq 200 -and $frame[0].Up -eq 200 -and $frame[1].Down -eq 50 -and $frame[1].Up -eq 50) 'TCP/UDP or loopback classification failed.'
    Assert-Network (([TokcatApplicationTraffic]::ReadFrame($reader))[0].Total(0) -eq 0) 'The previous frame leaked into an idle interval.'
} finally {
    $trace.Dispose(); $reader.Dispose(); $writer.Dispose(); $stream.Dispose()
    [Runtime.InteropServices.Marshal]::FreeHGlobal($buffer)
}
Write-Output 'Network history, rate smoothing, app ranking, live TCP and IPv4/IPv6 event checks passed.'
