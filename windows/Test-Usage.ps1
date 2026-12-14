$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Monitor.ps1')
. (Join-Path $PSScriptRoot 'Usage.ps1')

# Portable fixture tests. Neither the Windows UI nor a user's agent home is required.
function Assert-UsageEqual($Actual, $Expected, [string]$Label) {
    if ($Actual -ne $Expected) { throw "$Label expected '$Expected', got '$Actual'" }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('tokcat-usage-' + [guid]::NewGuid())
$prices = Join-Path $PSScriptRoot 'UsagePricing.json'
$midnight = [datetimeoffset]::new([datetime]::new(2026, 3, 15, 0, 0, 0, [DateTimeKind]::Local))
$now = $midnight.AddHours(12)
$before = $midnight.AddSeconds(-1).ToUniversalTime().ToString('o')
$after = $midnight.AddSeconds(1).ToUniversalTime().ToString('o')
$utf8 = [Text.UTF8Encoding]::new($false)
$savedAppData = $env:APPDATA
try {
    $env:APPDATA = $root
    $project = Join-Path (Join-Path $root '.claude') 'projects'
    [IO.Directory]::CreateDirectory($project) | Out-Null
    $path = Join-Path $project 'one.jsonl'
    $rows = @(
        ('{"type":"assistant","timestamp":"' + $after + '","message":{"id":"session:message","model":"a","usage":{"output_tokens":16}}}'),
        ('{"type":"assistant","timestamp":"' + $before + '","message":{"id":"message","model":"a","usage":{"input_tokens":10,"cache_read_input_tokens":3,"cache_creation_input_tokens":2,"output_tokens":1}}}')
    )
    [IO.File]::WriteAllLines($path, $rows, $utf8)
    [IO.File]::SetLastWriteTime($path, $now.LocalDateTime)
    $today = Get-ClaudeUsage $root 1 $prices $now
    Assert-UsageEqual $today.ReadErrors 0 'Claude read errors'
    Assert-UsageEqual $today.Rows.Count 0 'Streaming request belongs to the first day'
    $both = Get-ClaudeUsage $root 2 $prices $now
    Assert-UsageEqual $both.Rows.Count 1 'Normalized request ID'
    Assert-UsageEqual $both.Rows[0].Date '2026-03-14' 'Local calendar date'
    Assert-UsageEqual $both.Rows[0].Input 10 'First input retained'
    Assert-UsageEqual $both.Rows[0].Cache 3 'Cache read retained'
    Assert-UsageEqual $both.Rows[0].CacheWrite 2 'Cache write retained'
    Assert-UsageEqual $both.Rows[0].Output 16 'Final output retained'

    $second = Join-Path $project 'two.jsonl'
    $extra = @(
        ('{"type":"assistant","timestamp":"' + $after + '","message":{"id":"message","model":"b","usage":{"output_tokens":7}}}'),
        ('{"type":"assistant","timestamp":"' + $after + '","message":{"id":"MESSAGE","model":"b","usage":{"output_tokens":8}}}')
    )
    [IO.File]::WriteAllLines($second, ($rows + $extra), $utf8)
    [IO.File]::SetLastWriteTime($second, $now.LocalDateTime)
    $combined = Get-ClaudeUsage $root 2 $prices $now
    Assert-UsageEqual $combined.Rows.Count 2 'Shared ID across models is not a duplicate'
    Assert-UsageEqual $combined.Rows[0].Output 16 'Copied log deduplication'
    Assert-UsageEqual $combined.Rows[1].Output 15 'Request IDs are case sensitive'

    $sessions = Join-Path $root 'sessions'
    [IO.Directory]::CreateDirectory($sessions) | Out-Null
    $codexRows = @(
        '{"type":"session_meta","payload":{"id":"s","model_provider":"openai"}}',
        '{"type":"turn_context","payload":{"model":"gpt-5"}}',
        ('{"type":"event_msg","timestamp":"' + $after + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":1},"last_token_usage":{"input_tokens":10,"output_tokens":1}}}}'),
        ('{"type":"event_msg","timestamp":"' + $after + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":14,"output_tokens":3}}}}')
    )
    foreach ($name in @('one.jsonl','copy.jsonl')) {
        $file = Join-Path $sessions $name
        [IO.File]::WriteAllLines($file, $codexRows, $utf8)
        [IO.File]::SetLastWriteTime($file, $now.LocalDateTime)
    }
    $usage = Get-CodexUsage $root 1 $prices $now
    Assert-UsageEqual $usage.ReadErrors 0 'Codex read errors'
    Assert-UsageEqual $usage.Rows.Count 1 'Codex same-time samples'
    Assert-UsageEqual $usage.Rows[0].Input 14 'Distinct cumulative input'
    Assert-UsageEqual $usage.Rows[0].Output 3 'Distinct cumulative output'
    $separate = Join-Path $sessions 'other.jsonl'
    $otherRows = @(
        '{"type":"session_meta","payload":{"id":"S","model":"gpt-5","model_provider":"openai"}}',
        $codexRows[2]
    )
    [IO.File]::WriteAllLines($separate, $otherRows, $utf8)
    [IO.File]::SetLastWriteTime($separate, $now.LocalDateTime)
    $usage = Get-CodexUsage $root 1 $prices $now
    Assert-UsageEqual $usage.Rows.Count 1 'Model supplied by session metadata'
    Assert-UsageEqual $usage.Rows[0].Input 24 'Case-sensitive Codex session identity'
    Assert-UsageEqual $usage.Rows[0].Output 4 'Distinct session totals'

    $lookup = New-UsagePriceLookup $prices
    Assert-UsageEqual (Get-CachedUsagePrice $lookup 'gpt-5' 'openai').Output 10 'Official rate'
    Assert-UsageEqual (Get-CachedUsagePrice $lookup 'gpt-5' 'private') $null 'Unpriced relay stays separate'
    Assert-UsageEqual (Get-CachedUsagePrice $lookup 'GPT-5' 'OPENAI').Output 10 'Repeated lookup'
    Assert-UsageEqual $lookup.Matches.Count 2 'Cache scoped by model and provider'
    $catalog = Join-Path $root 'prices.json'
    foreach ($rate in @(10,20)) {
        $json = '{"version":1,"models":[{"model":"gpt-5","input":0,"cache_read":0,"output":' + $rate + '}]}'
        [IO.File]::WriteAllText($catalog, $json, $utf8)
        $result = Get-CombinedUsage $root $root 1 $catalog $now $root
        $codex = @($result.Rows | Where-Object { $_.Source -eq 'Codex' })
        Assert-UsageEqual $codex.Count 1 'Combined Codex group'
        Assert-UsageEqual ([math]::Round($codex[0].EstimatedUSD * 1000000)) (4 * $rate) 'Edited rates on refresh'
    }
    $byProject = @(
        '{"type":"session_meta","payload":{"id":"projects","model":"gpt-5","cwd":"C:/first"}}',
        $codexRows[2],
        '{"type":"turn_context","payload":{"cwd":"C:/second"}}',
        $codexRows[3]
    )
    [IO.File]::WriteAllLines($separate, $byProject, $utf8)
    [IO.File]::SetLastWriteTime($separate, $now.LocalDateTime)
    $usage = Get-CodexUsage $root 1 $prices $now
    $projects = @(Get-UsageBreakdown $usage.Rows Project)
    Assert-UsageEqual $projects.Count 3 'Two working directories and one unknown project'
    Assert-UsageEqual ($projects | Where-Object Label -eq 'C:/second').Input 4 'Only cumulative differences follow a project switch'
    Assert-UsageEqual (Get-UsageBreakdown $usage.Rows Date).Output 6 'Regrouping preserves totals'
    [IO.File]::WriteAllLines($path, @($rows[0],$rows[1].Replace('"type":"assistant"','"type":"assistant","cwd":"C:/first"')), $utf8)
    [IO.File]::SetLastWriteTime($path, $now.LocalDateTime)
    $claude = Get-ClaudeUsage $root 2 $prices $now
    Assert-UsageEqual (Get-UsageBreakdown $claude.Rows Project | Where-Object Label -eq 'C:/first').Output 16 'Claude streaming retains the original project'
    Write-Output 'Usage timestamp, stream, model, duplicate and pricing checks passed.'
} finally {
    $env:APPDATA = $savedAppData
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}
