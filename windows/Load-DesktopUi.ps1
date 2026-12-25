Add-Type -AssemblyName System.Windows.Forms,System.Drawing
if (-not ('TokcatMainWindow' -as [type])) {
    $desktopSources = @('SystemMetrics.cs','DesktopUi.cs','NetworkDashboard.cs','ApplicationTraffic.cs') | ForEach-Object { Join-Path $PSScriptRoot $_ }
    Add-Type -Path $desktopSources -ReferencedAssemblies System.Core.dll,System.Windows.Forms.dll,System.Drawing.dll
}
