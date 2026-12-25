param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Token)
$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot 'NetworkTrace.cs')
[TokcatNetworkTrace]::Run($Token)
