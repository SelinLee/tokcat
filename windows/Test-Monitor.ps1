$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Monitor.ps1')
. (Join-Path $PSScriptRoot 'Conversation.ps1')
. (Join-Path $PSScriptRoot 'Usage.ps1')
. (Join-Path $PSScriptRoot 'Instance.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('tokcat-test-' + [guid]::NewGuid())
$sessions = Join-Path $root 'sessions'
New-Item -ItemType Directory -Path $sessions | Out-Null
function Assert-Equal($actual, $expected, $label) { if ($actual -ne $expected) { throw "$label : expected '$expected', got '$actual'" } }
try {
    & (Join-Path $PSScriptRoot 'Test-Usage.ps1')
    & powershell.exe -NoProfile -STA -File (Join-Path $PSScriptRoot 'Test-Launcher.ps1')
    Assert-Equal $LASTEXITCODE 0 'quick launcher calculations, search, persistence and hotkey handling'
    & powershell.exe -NoProfile -STA -File (Join-Path $PSScriptRoot 'Test-DesktopUi.ps1')
    Assert-Equal $LASTEXITCODE 0 'native dashboard window and icon lifetime'
    & powershell.exe -NoProfile -File (Join-Path $PSScriptRoot 'Test-DesktopPresentation.ps1')
    Assert-Equal $LASTEXITCODE 0 'desktop search and filter presentation'
    & powershell.exe -NoProfile -File (Join-Path $PSScriptRoot 'Test-AgentPresentation.ps1')
    Assert-Equal $LASTEXITCODE 0 'macOS-compatible agent dot lifecycle'
    & powershell.exe -NoProfile -STA -File (Join-Path $PSScriptRoot 'Test-Taskbar.ps1')
    Assert-Equal $LASTEXITCODE 0 'native taskbar child, placement and host recovery'
    $metricPath = Join-Path $root 'taskbar-metrics.json'
    $metricDefaults = Read-TaskbarMetricsPreference $metricPath
    Assert-Equal $metricDefaults.Cpu $false 'taskbar CPU disabled by default'
    Assert-Equal $metricDefaults.Gpu $false 'taskbar GPU disabled by default'
    Assert-Equal $metricDefaults.Memory $false 'taskbar memory disabled by default'
    Assert-Equal (Format-TaskbarNetworkRate (455*1024)) '455 K/s' 'taskbar network separates units from values'
    Assert-Equal (Format-TaskbarNetworkRate (8.6*1024)) '8.6 K/s' 'taskbar network keeps one fractional digit'
    Assert-Equal (Format-TaskbarNetworkRate 1073741824) '1 G/s' 'taskbar network scales large values into the reserved field'
    Assert-Equal $metricDefaults.Columns[0].Top 'Output' 'taskbar defaults to output on the first row'
    Assert-Equal $metricDefaults.Columns[0].Bottom 'Weekly' 'weekly quota uses its own row'
    [IO.File]::WriteAllText($metricPath, '{"version":1,"Cpu":true,"Gpu":false,"Memory":true}')
    $legacyMetrics = Read-TaskbarMetricsPreference $metricPath
    Assert-Equal $legacyMetrics.Cpu $true 'legacy CPU selection is migrated'
    Assert-Equal $legacyMetrics.Columns[3].Top 'Memory' 'legacy memory keeps its own column'
    Write-TaskbarMetricsPreference $metricPath @(
        [pscustomobject]@{ Top='Cpu'; Bottom='FiveHour' },
        [pscustomobject]@{ Top=''; Bottom='Memory' }
    )
    $metricSaved = Read-TaskbarMetricsPreference $metricPath
    Assert-Equal $metricSaved.Cpu $true 'taskbar metric choice persists'
    Assert-Equal $metricSaved.Memory $true 'taskbar memory choice persists'
    Assert-Equal $metricSaved.Columns[0].Bottom 'FiveHour' 'mixed taskbar rows keep their order'
    Assert-Equal $metricSaved.Columns[1].Top '' 'an empty row stays empty'
    Write-TaskbarMetricsPreference $metricPath @()
    Assert-Equal (Read-TaskbarMetricsPreference $metricPath).Columns.Count 0 'an empty taskbar layout survives reload'
    Assert-Equal (Format-TaskbarOutputRate @{ codex=208.7; claude=0.5 }) '209 tok/s' 'output rate sums task rows'
    Assert-Equal (Format-TaskbarOutputRate @{ codex=2.51 }) '2.51 tok/s' 'fractional output retains explicit units'
    Assert-Equal (Format-TaskbarOutputRate @{}) '0 tok/s' 'no observed output shows zero'
    $instanceName = 'tokcat-test-instance-' + [guid]::NewGuid()
    $firstInstance = Open-TokcatInstance $instanceName; $secondInstance = $null
    try {
        Assert-Equal $firstInstance.IsFirst $true 'first application instance owns guard'
        $secondInstance = Open-TokcatInstance $instanceName
        Assert-Equal $secondInstance.IsFirst $false 'duplicate application instance detected'
        [void]$secondInstance.Event.Set()
        Assert-Equal ($firstInstance.Event.WaitOne(0)) $true 'duplicate launch signals existing instance'
    } finally { if ($secondInstance) { Close-TokcatInstance $secondInstance }; Close-TokcatInstance $firstInstance }
    $log = Join-Path $sessions 'rollout-test.jsonl'
    $rows = @(
        '{"type":"session_meta","payload":{"id":"s1","cwd":"C:\\demo"}}',
        '{"timestamp":"2026-10-28T01:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}',
        '{"timestamp":"2026-10-28T01:00:01Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"q1"}}',
        '{"timestamp":"2026-10-28T01:00:02Z","type":"response_item","payload":{"type":"function_call_output","call_id":"unrelated"}}'
    )
    [IO.File]::WriteAllText($log, ($rows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $s = Convert-CodexSession $log
    Assert-Equal $s.State 'waiting' 'unrelated tool does not resolve question'
    [IO.File]::AppendAllText($log, '{"timestamp":"2026-10-28T01:00:03Z","type":"response_item","payload":{"type":"function_call_output","call_id":"q1"}}' + "`n")
    Assert-Equal (Convert-CodexSession $log).State 'running' 'question response resumes'
    [IO.File]::AppendAllText($log, '{"timestamp":"2026-10-28T01:00:04Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}' + "`n" + '{"timestamp":"2026-10-28T01:00:05Z","type":"response_item","payload":{"type":"reasoning"}}' + "`n")
    Assert-Equal (Convert-CodexSession $log).State 'completed' 'trailing activity does not reopen'
    [IO.File]::AppendAllText($log, '{"timestamp":"2026-10-28T01:00:06Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t2"}}' + "`n" + '{"timestamp":"2026-10-28T01:00:07Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}' + "`n")
    Assert-Equal (Convert-CodexSession $log).State 'running' 'old turn cannot complete new turn'
    [IO.File]::AppendAllText($log, '{"timestamp":"2026-10-28T01:00:08Z","type":"event_msg","payload":{"type":"task_complete"}}')
    Assert-Equal (Convert-CodexSession $log).State 'running' 'partial record ignored'
    $longLog = Join-Path $sessions 'rollout-long.jsonl'
    $largePadding = '{"type":"ignored","padding":"' + ('x' * 2200000) + '"}'
    $longRows = @(
        '{"type":"session_meta","payload":{"id":"long"}}',
        '{"timestamp":"2026-10-28T01:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"long-turn"}}',
        $largePadding,
        '{"timestamp":"2026-10-28T01:00:01Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"q"}}'
    )
    [IO.File]::WriteAllText($longLog, ($longRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    Assert-Equal (Convert-CodexSession $longLog).State 'waiting' 'long log recovers the turn start and skips oversized record'
    # The only end visible in a 512 KiB tail belongs to an earlier turn.
    $late='{"timestamp":"2026-10-28T01:00:02Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"old"}}'
    [IO.File]::AppendAllText($longLog, $late + "`n")
    $active=Convert-CodexSession $longLog
    Assert-Equal $active.State 'waiting' 'a late old end cannot complete the current image turn'
    Assert-Equal $active.TurnId 'long-turn' 'recover turn identity before large input'
    Assert-Equal $active.Started ([datetimeoffset]'2026-10-28T01:00:00Z') 'original start time survives recovery'
    $seenImage=@{}; $unreadImage=@{}; $imageLaunch=$active.Started
    Update-ReminderStates @($active) $seenImage $unreadImage $false $imageLaunch
    $end=$late.Replace('"old"','"long-turn"')
    [IO.File]::AppendAllText($longLog, $end + "`n" + $largePadding + "`n" + $longRows[1])
    $finishedImage=Convert-CodexSession $longLog
    Assert-Equal $finishedImage.State 'completed' 'large trailing output and unfinished start cannot revive a turn'
    Assert-Equal $finishedImage.TurnId 'long-turn' 'completion matches recovered turn'
    Assert-Equal @(Get-NewSessionAlerts @($finishedImage) $seenImage $true $imageLaunch).Count 1 'live completion alerts once'
    Update-ReminderStates @($finishedImage) $seenImage $unreadImage $true $imageLaunch
    Assert-Equal @(Get-NewSessionAlerts @($finishedImage) $seenImage $true $imageLaunch).Count 0 'replay does not alert twice'
    $restartUnread=@{}
    Restore-Reminders @($finishedImage) @{} $restartUnread @{ 'Codex:long'=[pscustomobject]@{ State='completed'; Updated=$finishedImage.Updated; TurnId='old' } }
    Update-ReminderStates @($finishedImage) @{} $restartUnread $false $imageLaunch
    Assert-Equal $restartUnread.Count 0 'restart drops the stale dot without a new historical alert'

    # Split a valid start across reverse blocks, with a misleading nested marker after it.
    $padding='{"type":"ignored","payload":{"type":"task_started"},"data":"' + ('x' * 65320) + '"}'
    [IO.File]::WriteAllText($longLog, (@($longRows[0],$largePadding,$longRows[1],$padding,$late) -join "`n") + "`n")
    Assert-Equal (Convert-CodexSession $longLog).State 'running' 'only a real event can anchor a split turn'
    # Keep the later session-list test scoped to its original single fixture.
    Remove-Item -LiteralPath $longLog -Force
    $usageLog = Join-Path $sessions 'rollout-usage.jsonl'
    $usageRows = @(
        '{"type":"session_meta","payload":{"id":"usage"}}',
        '{"timestamp":"2026-10-28T01:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"new"}}',
        '{"timestamp":"2026-10-28T01:00:02Z","type":"token_usage_record","payload":{"turn_id":"new","turn_token_usage":{"output_tokens":20}}}',
        '{"timestamp":"2026-10-28T01:00:05Z","type":"token_usage_record","payload":{"turn_id":"new","turn_token_usage":{"output_tokens":20}}}',
        '{"timestamp":"2026-10-28T01:00:06Z","type":"token_usage_record","payload":{"turn_id":"old","turn_token_usage":{"output_tokens":999}}}'
    )
    [IO.File]::WriteAllText($usageLog, ($usageRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $usageSession = Convert-CodexSession $usageLog
    Assert-Equal $usageSession.OutputTokens 20 'stale turn usage ignored'
    Assert-Equal $usageSession.Updated ([datetimeoffset]::Parse('2026-10-28T01:00:02Z')) 'only increasing output refreshes activity'
    Remove-Item -LiteralPath $usageLog -Force
    $internal = Join-Path $sessions 'rollout-internal.jsonl'
    [IO.File]::WriteAllText($internal, '{"type":"session_meta","payload":{"id":"s2","thread_source":"subagent"}}' + "`n")
    Assert-Equal (Convert-CodexSession $internal) $null 'subagent excluded'
    [IO.File]::WriteAllText((Join-Path $root 'session_index.jsonl'), '{"id":"s1","thread_name":"Test title"}' + "`n")
    $all = @(Get-CodexSessions $root)
    Assert-Equal $all.Count 1 'one visible session'
    Assert-Equal $all[0].Title 'Test title' 'index title'
    $pulseLog = Join-Path $root 'heartbeat.jsonl'
    $pulseAt = [datetimeoffset]::UtcNow
    $pulseStart = @{type='task_started'; turn_id='pulse'; turn_attribution=@{turn_trigger='automation_heartbeat_scheduled'}}
    $decision = '<heartbeat><automation_id>x</automation_id><decision>DONT_NOTIFY</decision><message>unchanged</message></heartbeat>'
    function Write-Pulse([string]$Trigger, [string]$Decision, [bool]$Large=$false) {
        $pulseStart.turn_attribution.turn_trigger = $Trigger
        $lines = @(
            '{"type":"session_meta","payload":{"id":"thread"}}'
            (@{type='event_msg';timestamp=$pulseAt.ToString('o');payload=$pulseStart} | ConvertTo-Json -Compress -Depth 5)
            if ($Large) { '{"type":"response_item","payload":{"content":"' + ('x' * 600000) + '"}}' }
            if ($Decision) { @{type='event_msg';timestamp=$pulseAt.AddSeconds(1).ToString('o');payload=@{type='task_complete';turn_id='pulse';last_agent_message=$Decision}} | ConvertTo-Json -Compress -Depth 5 }
        )
        [IO.File]::WriteAllLines($pulseLog,[string[]]$lines)
        return Convert-CodexSession $pulseLog
    }
    $scheduled = 'automation_heartbeat_scheduled'
    foreach ($candidate in @((Write-Pulse 'composer' $decision),(Write-Pulse $scheduled ('quoted ' + $decision)),(Write-Pulse $scheduled ($decision.Replace('DONT_NOTIFY','NOTIFY'))))) {
        Assert-Equal $candidate.SilentHeartbeat $false 'normal replies, quotes and NOTIFY still alert'
        Assert-Equal @(Get-NewSessionAlerts @($candidate) @{} $true $pulseAt).Count 1 'ordinary completion produces an alert'
    }
    $pulse = Write-Pulse $scheduled $decision $true
    Assert-Equal $pulse.SilentHeartbeat $true 'scheduled start before the 512 KiB tail'
    $stale = @{'Codex:thread'=[pscustomobject]@{State='completed';Updated=$pulse.Updated;TurnId='pulse'}}
    $seenPulse=@{}; $unreadPulse=@{}
    Restore-Reminders @($pulse) $seenPulse $unreadPulse $stale
    Update-ReminderStates @($pulse) $seenPulse $unreadPulse $true $pulseAt
    Assert-Equal $unreadPulse.Count 0 'silent decision clears stale cached completion'
    Assert-Equal @(Get-NewSessionAlerts @($pulse) @{} $true $pulseAt).Count 0 'silent checks do not notify'
    Sync-ReminderStore @($pulse) $unreadPulse $stale $pulseAt
    Assert-Equal $stale.Count 0 'stale silent revision removed from disk state'
    $savedPulse=@{'Codex:thread'=[pscustomobject]@{State='completed';Updated=$pulseAt.AddMinutes(-1);TurnId='original'}}
    $inProgress=Write-Pulse $scheduled ''
    Sync-ReminderStore @($inProgress) @{} $savedPulse $pulseAt
    $afterPulse=@($pulse)
    Restore-PreHeartbeatReminders $afterPulse $savedPulse $unreadPulse
    Assert-Equal $afterPulse[0].TurnId 'original' 'silent completion preserves earlier unread reply'
    Assert-Equal $pulse.TurnId 'pulse' 'restoration does not mutate the parser cache'
    Assert-Equal $unreadPulse.Count 1 'previous dot returns after a silent check'
    Assert-Equal @(Get-NewSessionAlerts $afterPulse @{} $true $pulseAt).Count 0 'restoring an earlier reply does not repeat an alert'
    $dshHome = Join-Path $root 'dsh'
    $dshDir = Join-Path $dshHome 'storages\session_projcache\sessions'
    New-Item -ItemType Directory -Path $dshDir -Force | Out-Null
    $dsh = Join-Path $dshDir 'example.json'
    [IO.File]::WriteAllText($dsh, '{"record":{"identity":{"cwd":"C:\\demo"},"rows":{"title":{"val":"DSH task"},"sessionStats":{"val":{"openStep":{}}},"userQuestions":{"val":{"questions":{"active":[{"state":"open"}]}}},"tokenUsage":{"val":{"totals":{"outputTokens":42}}}}}}')
    $dshItems = @(Get-DshSessions @($dshHome))
    Assert-Equal $dshItems.Count 1 'DSH session'
    Assert-Equal $dshItems[0].State 'waiting' 'DSH open question takes priority'
    Assert-Equal $dshItems[0].OutputTokens 42 'DSH output tokens'
    Assert-Equal $dshItems[0].Title 'DSH task' 'DSH title'
    $workRoot = Join-Path $root 'work'
    $dbDir = Join-Path $workRoot 'sqlite'
    New-Item -ItemType Directory -Path $dbDir -Force | Out-Null
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class TokcatTestDatabase {
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] path, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_exec(IntPtr db, byte[] sql, IntPtr callback, IntPtr arg, IntPtr error);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    public static void Execute(string path, string sql) {
        IntPtr db; if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 6, IntPtr.Zero) != 0) throw new Exception("open failed");
        try {
            if (sqlite3_exec(db, Encoding.UTF8.GetBytes(sql + "\0"), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0) throw new Exception("fixture failed");
        } finally { sqlite3_close(db); }
    }
    public static void Create(string path) {
        IntPtr db; if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 6, IntPtr.Zero) != 0) throw new Exception("open failed");
        try {
            string sql = "CREATE TABLE local_thread_catalog(host_id TEXT,thread_id TEXT,display_title TEXT,source_kind TEXT,source_updated_at REAL,conversation_origin TEXT,chatgpt_async_status INTEGER);" +
                "INSERT INTO local_thread_catalog VALUES('chatgpt:test','00000000-0000-0000-0000-000000000001','Work test','chatgpt'," + DateTimeOffset.UtcNow.ToUnixTimeSeconds() + ",'tpp',3);" +
                "INSERT INTO local_thread_catalog VALUES('chatgpt:test','00000000-0000-0000-0000-000000000002','Chat','chatgpt'," + DateTimeOffset.UtcNow.ToUnixTimeSeconds() + ",'chat',4);";
            if (sqlite3_exec(db, Encoding.UTF8.GetBytes(sql + "\0"), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0) throw new Exception("fixture failed");
        } finally { sqlite3_close(db); }
    }
    public static void CreateBuddy(string path) {
        IntPtr db; if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 6, IntPtr.Zero) != 0) throw new Exception("open failed");
        try {
            string now = (DateTimeOffset.UtcNow.ToUnixTimeSeconds() * 1000).ToString();
            string sql = "CREATE TABLE sessions(id TEXT,cwd TEXT,custom_title TEXT,title TEXT,status TEXT,updated_at INTEGER,last_activity_at INTEGER,model TEXT,deleted_at INTEGER);" +
                "INSERT INTO sessions VALUES('00000000-0000-0000-0000-000000000001','C:\\demo','Named task','Fallback','working'," + now + ",NULL,'model-a',NULL);" +
                "INSERT INTO sessions VALUES('00000000-0000-0000-0000-000000000002','C:\\demo',NULL,'Finished','completed'," + now + ",NULL,NULL,NULL);" +
                "INSERT INTO sessions VALUES('00000000-0000-0000-0000-000000000003','C:\\demo',NULL,'Archived','archived'," + now + ",NULL,NULL,NULL);" +
                "INSERT INTO sessions VALUES('00000000-0000-0000-0000-000000000004','C:\\demo',NULL,'Deleted','running'," + now + ",NULL,NULL,1);";
            if (sqlite3_exec(db, Encoding.UTF8.GetBytes(sql + "\0"), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0) throw new Exception("fixture failed");
        } finally { sqlite3_close(db); }
    }
    public static void CreateProxy(string path) {
        IntPtr db; if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 6, IntPtr.Zero) != 0) throw new Exception("open failed");
        try {
            string now = DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString();
            string sql = "CREATE TABLE proxy_request_logs(app_type TEXT,provider_id TEXT,model TEXT,request_model TEXT,pricing_model TEXT,input_tokens INTEGER,output_tokens INTEGER,cache_read_tokens INTEGER,cache_creation_tokens INTEGER,total_cost_usd TEXT,created_at INTEGER,data_source TEXT);" +
                "INSERT INTO proxy_request_logs VALUES('codex','relay-a','gpt-x',NULL,NULL,100,10,20,5,'0.123'," + now + ",'proxy');" +
                "INSERT INTO proxy_request_logs VALUES('codex','relay-a','gpt-x',NULL,NULL,3,4,0,0,'0'," + now + ",'proxy');" +
                "INSERT INTO proxy_request_logs VALUES('codex','relay-a','gpt-x',NULL,NULL,1000,1000,0,0,'10'," + now + ",'import');" +
                "INSERT INTO proxy_request_logs VALUES('codex','relay-a','gpt-x',NULL,NULL,-1,1,0,0,'1'," + now + ",'proxy');";
            if (sqlite3_exec(db, Encoding.UTF8.GetBytes(sql + "\0"), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0) throw new Exception("fixture failed");
        } finally { sqlite3_close(db); }
    }
}
'@
    [TokcatTestDatabase]::Create((Join-Path $dbDir 'codex-dev.db'))
    $work = @(Get-WorkSessions $workRoot)
    Assert-Equal $work.Count 1 'only Work conversations included'
    Assert-Equal $work[0].State 'running' 'Work streaming status'
    Assert-Equal $work[0].Title 'Work test' 'Work title'
    Assert-Equal $work[0].Url 'https://chatgpt.com/c/00000000-0000-0000-0000-000000000001' 'Work link'

    # Native Codex route and per-turn read receipts are independent of the Work catalog.
    $globalDb = Join-Path $workRoot '.codex-global-state.sqlite'
    $receiptDb = Join-Path $workRoot 'state_5.sqlite'
    $threadA = '01900000-0000-7000-8000-00000000000a'
    $threadB = '01900000-0000-7000-8000-00000000000b'
    $notRequested = '01900000-0000-7000-8000-00000000000c'
    $requested = [string[]]@($threadA, $threadB, 'work:other')
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexRoute($workRoot)) $null 'missing route ignored'
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)).Count 0 'missing receipts ignored'
    Assert-Equal ([IO.File]::Exists($globalDb) -or [IO.File]::Exists($receiptDb)) $false 'readonly polling creates no database'
    $navigation = '{"route":"/local/' + $threadA + '","row":{"ignored":true}}'
    [TokcatTestDatabase]::Execute($globalDb, @"
CREATE TABLE settings(scope TEXT, key TEXT, value TEXT, PRIMARY KEY(scope, key));
INSERT INTO settings VALUES('a','desktop-last-route-v1','$navigation');
INSERT INTO settings VALUES('a','other','ignored');
"@)
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexRoute($workRoot)) $navigation 'one native route from all scopes'
    [TokcatTestDatabase]::Execute($receiptDb, @"
CREATE TABLE thread_read_receipts(thread_id TEXT COLLATE NOCASE, first_unread_turn TEXT, revision TEXT, last_published_turn TEXT);
INSERT INTO thread_read_receipts VALUES('$threadA',NULL,'r1','Turn-A');
INSERT INTO thread_read_receipts VALUES('$threadB','earlier','r1','Turn-A');
INSERT INTO thread_read_receipts VALUES('$notRequested',NULL,'r1','Turn-A');
INSERT INTO thread_read_receipts VALUES('work:other',NULL,'r1','Turn-A');
"@)
    $receipts = [TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)
    Assert-Equal $receipts.Count 1 'only requested UUID threads with no unread turn'
    Assert-Equal ($receipts[$threadA] -ceq 'Turn-A') $true 'published turn spelling preserved'
    Assert-Equal $receipts.ContainsKey($threadA.ToUpperInvariant()) $false 'ordinal receipt dictionary'
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexReceipts($workRoot, [string[]]@($threadA.ToUpperInvariant()))).Count 0 'ordinal SQLite lookup'
    $readWorker = New-AgentSnapshotReader $PSScriptRoot
    try {
        $sample = Receive-CodexReadState $readWorker $workRoot $requested 42 ([datetimeoffset]::UtcNow)
        Assert-Equal $sample $null 'no synchronous database access on the UI thread'
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'background reader finishes'
        $sample = Receive-CodexReadState $readWorker $workRoot $requested 42 ([datetimeoffset]::UtcNow)
        Assert-Equal $sample.Route $threadA 'background worker reads active thread'
        Assert-Equal $sample.Receipts[$threadA] 'Turn-A' 'background worker reads turn receipt'
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'background resample finishes'
        $sample = Receive-CodexReadState $readWorker $workRoot $requested 43 ([datetimeoffset]::UtcNow)
        Assert-Equal $sample.Route $null 'window change discards an in-flight route'
        Assert-Equal $sample.Receipts[$threadA] 'Turn-A' 'independent receipt survives a window change'
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'last sample finishes'
        $null = Receive-CodexReadState $readWorker $workRoot $requested 0 ([datetimeoffset]::UtcNow) 43
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'visible window sample finishes'
        $sample = Receive-CodexReadState $readWorker $workRoot $requested 0 ([datetimeoffset]::UtcNow) 43
        Assert-Equal $sample.Route $threadA 'read route when other windows are hidden'
        Assert-Equal $sample.Window 0 'hidden windows prevent unconfirmed acknowledgements'
        Assert-Equal $sample.VisibleWindow 43 'preserve visible foreground identity'
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'visible resample finishes'
        $sample = Receive-CodexReadState $readWorker $workRoot $requested 0 ([datetimeoffset]::UtcNow) 44
        Assert-Equal $sample.Route $null 'changing visible windows invalidates a pending route'
        Assert-Equal ($readWorker.Handle.AsyncWaitHandle.WaitOne(10000)) $true 'switched sample finishes'
        $sample = Receive-CodexReadState $readWorker $workRoot @() 0 ([datetimeoffset]::UtcNow.AddSeconds(5))
        Assert-Equal $sample $null 'discard delayed samples after sleep'
    } finally { Close-AgentSnapshotReader $readWorker }
    [TokcatTestDatabase]::Execute($globalDb, "INSERT INTO settings VALUES('b','desktop-last-route-v1','malformed')")
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexRoute($workRoot)) $null 'multiple scopes have no trusted route'
    [TokcatTestDatabase]::Execute($receiptDb, "UPDATE thread_read_receipts SET first_unread_turn='' WHERE thread_id='$threadA'; UPDATE thread_read_receipts SET first_unread_turn=NULL, last_published_turn='Turn-B' WHERE thread_id='$threadB'")
    $receipts = [TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)
    Assert-Equal $receipts.Count 1 'empty unread marker is not SQL NULL'
    Assert-Equal $receipts[$threadB] 'Turn-B' 'new receipt available despite ambiguous route'
    foreach ($invalid in @("revision=NULL", "revision='  '", "last_published_turn=NULL", "last_published_turn='Turn-B'||char(0)||'tail'")) {
        [TokcatTestDatabase]::Execute($receiptDb, "UPDATE thread_read_receipts SET revision='r2', last_published_turn='Turn-B', $invalid WHERE thread_id='$threadB'")
        Assert-Equal ([TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)).Count 0 "reject malformed receipt $invalid"
    }
    [TokcatTestDatabase]::Execute($receiptDb, "INSERT INTO thread_read_receipts VALUES('$threadA',NULL,'r3','Turn-A')")
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)).Count 0 'ambiguous receipt cannot acknowledge a task'
    [TokcatTestDatabase]::Execute($receiptDb, 'DROP TABLE thread_read_receipts')
    Assert-Equal ([TokcatWorkCatalog]::ReadCodexReceipts($workRoot, $requested)).Count 0 'missing schema does not replay old receipts'

    $buddyRoot = Join-Path $root 'buddy'
    New-Item -ItemType Directory -Path $buddyRoot | Out-Null
    [TokcatTestDatabase]::CreateBuddy((Join-Path $buddyRoot 'workbuddy.db'))
    $buddy = @(Get-WorkBuddySessions $buddyRoot 'WorkBuddy AI')
    Assert-Equal $buddy.Count 2 'archived and deleted WorkBuddy sessions excluded'
    $active = @($buddy | Where-Object { $_.State -eq 'running' })
    Assert-Equal $active.Count 1 'WorkBuddy working state'
    Assert-Equal $active[0].Title 'Named task' 'WorkBuddy custom title'
    Assert-Equal $active[0].Source 'WorkBuddy AI' 'WorkBuddy source separation'
    Assert-Equal @($buddy | Where-Object { $_.State -eq 'completed' }).Count 1 'WorkBuddy completion'
    $proxyRoot = Join-Path $root '.cc-switch'
    New-Item -ItemType Directory -Path $proxyRoot | Out-Null
    [TokcatTestDatabase]::CreateProxy((Join-Path $proxyRoot 'cc-switch.db'))
    $proxy = Get-CCSwitchUsage $root 7 ([datetimeoffset]::Now.AddSeconds(3))
    Assert-Equal $proxy.Rows.Count 1 'CC Switch groups proxy records'
    Assert-Equal $proxy.Rows[0].Input 103 'CC Switch excludes imported records'
    Assert-Equal $proxy.Rows[0].Cache 20 'CC Switch cache reads'
    Assert-Equal $proxy.Rows[0].CacheWrite 5 'CC Switch cache writes'
    Assert-Equal $proxy.Rows[0].EstimatedUSD 0.123 'CC Switch reported cost'
    Assert-Equal $proxy.Rows[0].UnpricedTokens 7 'zero cost stays unknown'
    Assert-Equal $proxy.Invalid 1 'invalid proxy records skipped'
    $claudeDir = Join-Path $root 'claude-state'
    $hook = Join-Path $PSScriptRoot 'ClaudeHook.ps1'
    $claudeId = '00000000-0000-0000-0000-000000000010'
    ('{"session_id":"' + $claudeId + '","hook_event_name":"UserPromptSubmit","cwd":"C:\\demo","prompt":"private sample"}') | & powershell.exe -NoProfile -File $hook -StateDirectory $claudeDir
    Assert-Equal $LASTEXITCODE 0 'Claude hook exit'
    $claude = @(Get-ClaudeSessions $claudeDir)
    Assert-Equal $claude.Count 1 'Claude session created'
    Assert-Equal $claude[0].State 'running' 'Claude prompt starts task'
    $rawClaude = [IO.File]::ReadAllText((Join-Path $claudeDir ($claudeId + '.json')))
    if ($rawClaude.Contains('private sample')) { throw 'Claude hook persisted prompt content' }
    ('{"session_id":"' + $claudeId + '","hook_event_name":"PermissionRequest","cwd":"C:\\demo"}') | & powershell.exe -NoProfile -File $hook -StateDirectory $claudeDir
    Assert-Equal @(Get-ClaudeSessions $claudeDir)[0].State 'approval' 'Claude permission request'
    ('{"session_id":"' + $claudeId + '","hook_event_name":"Stop","cwd":"C:\\demo"}') | & powershell.exe -NoProfile -File $hook -StateDirectory $claudeDir
    ('{"session_id":"' + $claudeId + '","hook_event_name":"SessionEnd","cwd":"C:\\demo"}') | & powershell.exe -NoProfile -File $hook -StateDirectory $claudeDir
    Assert-Equal @(Get-ClaudeSessions $claudeDir)[0].State 'completed' 'Claude session end preserves completion'
    ('{"session_id":"' + $claudeId + '","agent_id":"internal","hook_event_name":"UserPromptSubmit"}') | & powershell.exe -NoProfile -File $hook -StateDirectory $claudeDir
    Assert-Equal @(Get-ClaudeSessions $claudeDir)[0].State 'completed' 'Claude internal agent excluded'
    $configDir = Join-Path $root 'Claude settings with spaces'
    New-Item -ItemType Directory -Path $configDir | Out-Null
    $config = Join-Path $configDir 'settings.json'
    [IO.File]::WriteAllText($config, '{"custom":"keep","hooks":{"Stop":[{"matcher":"*","hooks":[{"type":"command","command":"other-tool"}]}]}}')
    $installer = Join-Path $PSScriptRoot 'Configure-ClaudeHooks.ps1'
    & powershell.exe -NoProfile -File $installer -SettingsPath $config | Out-Null
    Assert-Equal $LASTEXITCODE 0 'Claude hook configuration'
    & powershell.exe -NoProfile -File $installer -SettingsPath $config | Out-Null
    Assert-Equal $LASTEXITCODE 0 'Claude hook reconfiguration'
    $configured = [IO.File]::ReadAllText($config) | ConvertFrom-Json
    Assert-Equal $configured.custom 'keep' 'Claude unrelated setting preserved'
    Assert-Equal @($configured.hooks.Stop).Count 2 'Claude hook installation is idempotent'
    Assert-Equal $configured.hooks.Stop[0].hooks[0].command 'other-tool' 'unrelated hook preserved'
    Assert-Equal $configured.hooks.Stop[1].hooks[0].args[-1] $hook 'hook path passed as a separate argument'
    Assert-Equal $configured.hooks.Stop[1].hooks[0].onFailure 'continue' 'monitor failures do not block Claude'
    & powershell.exe -NoProfile -File $installer -SettingsPath $config -Remove | Out-Null
    Assert-Equal $LASTEXITCODE 0 'Claude hook removal'
    $configured = [IO.File]::ReadAllText($config) | ConvertFrom-Json
    Assert-Equal @($configured.hooks.Stop).Count 1 'Claude removal preserves other hooks'
    if (@(Get-ChildItem -LiteralPath $configDir -Filter 'settings.json.tokcat-backup-*').Count -lt 1) { throw 'Claude settings backup missing' }
    $invalidConfig = Join-Path $configDir 'invalid.json'
    $invalidContent = '{"hooks":{"Stop":"invalid"},"other":"preserve"}'
    [IO.File]::WriteAllText($invalidConfig, $invalidContent)
    $rejected = $false
    try { & $installer -SettingsPath $invalidConfig | Out-Null } catch { $rejected = $true }
    Assert-Equal $rejected $true 'invalid Claude hooks rejected'
    Assert-Equal ([IO.File]::ReadAllText($invalidConfig)) $invalidContent 'invalid settings not overwritten'
    $activityDir = Join-Path $root 'activity'
    New-Item -ItemType Directory -Path $activityDir | Out-Null
    $timestamp = [datetimeoffset]::UtcNow.ToString('o')
    $clawLog = Join-Path $activityDir 'test.trajectory.jsonl'
    [IO.File]::WriteAllText($clawLog, ('{"type":"prompt.submitted","timestamp":"' + $timestamp + '","sessionId":"claw-1","cwd":"C:\\project","prompt":"private"}' + "`n"))
    $claw = @(Get-ActivitySessions @($activityDir) 'OpenClaw')
    Assert-Equal $claw.Count 1 'OpenClaw activity found'
    Assert-Equal $claw[0].State 'unknown' 'activity does not imply a live state'
    Assert-Equal $claw[0].Phase '仅发现活动记录' 'activity-only explanation'
    $wire = Join-Path $activityDir 'wire.jsonl'
    [IO.File]::WriteAllText($wire, ('{"type":"usage.record","timestamp":"' + $timestamp + '","session_id":"kimi-1","model":"model-x"}' + "`n"))
    $kimi = @(Get-ActivitySessions @($activityDir) 'Kimi')
    Assert-Equal $kimi.Count 1 'Kimi activity found'
    Assert-Equal $kimi[0].State 'unknown' 'Kimi activity remains unknown'
    Assert-Equal $kimi[0].Model 'model-x' 'Kimi model'
    $rateSession = [pscustomobject]@{ Source='Codex'; Id='rate-test'; State='running'; OutputTokens=100; OutputScope='session'; TurnId='turn-a' }
    $rates = Get-OutputRates @($rateSession) 0
    Assert-Equal $rates.ContainsKey('Codex:rate-test') $false 'rate needs two samples'
    $rateSession.OutputTokens = 120
    $rates = Get-OutputRates @($rateSession) 10
    Assert-Equal $rates['Codex:rate-test'] 2 'observed output rate'
    $rateSession.OutputScope = 'turn'; $rateSession.OutputTokens = 150
    $rates = Get-OutputRates @($rateSession) 12
    Assert-Equal $rates.ContainsKey('Codex:rate-test') $false 'switching counter scope resets baseline'
    $rateSession.State = 'waiting'
    $rates = Get-OutputRates @($rateSession) 15
    Assert-Equal $rates['Codex:rate-test'] 0 'waiting rate'
    $rateSession.State = 'running'; $rateSession.TurnId = 'turn-b'; $rateSession.OutputTokens = 2
    $rates = Get-OutputRates @($rateSession) 20
    Assert-Equal $rates.ContainsKey('Codex:rate-test') $false 'new turn resets rate'
    $rateSession.OutputTokens = 12
    $rates = Get-OutputRates @($rateSession) 25
    Assert-Equal $rates['Codex:rate-test'] 2 'new turn rate'
    $rateSession.State = 'completed'
    $rates = Get-OutputRates @($rateSession) 30
    Assert-Equal $rates.ContainsKey('Codex:rate-test') $false 'completed rate is unavailable'
    $seen = @{}; $unread = @{}; $launch = [datetimeoffset]::UtcNow
    $finished = [pscustomobject]@{ Source='Codex'; Id='quick'; State='completed'; Updated=$launch.AddSeconds(1) }
    Assert-Equal @(Get-NewSessionAlerts @($finished) @{} $false $launch).Count 0 'historical tasks do not notify on startup'
    Assert-Equal @(Get-NewSessionAlerts @($finished) @{} $true $launch).Count 1 'fast completion notifies once'
    Update-ReminderStates @() $seen $unread $false $launch
    Update-ReminderStates @($finished) $seen $unread $true $launch
    Assert-Equal $unread.ContainsKey('Codex:quick') $true 'fast completed task gets a reminder'
    Assert-Equal @(Get-NewSessionAlerts @($finished) $seen $true $launch).Count 0 'unchanged completion does not notify again'
    $unread.Clear()
    $workCompleted = [pscustomobject]@{ Source='Codex Work'; Id='cloud'; State='completed'; Updated=$launch }
    Update-ReminderStates @($workCompleted) $seen $unread $false $launch
    $workCompleted.Updated = $launch.AddSeconds(1)
    Update-ReminderStates @($workCompleted) $seen $unread $true $launch
    Assert-Equal $unread.ContainsKey('Codex Work:cloud') $false 'catalog metadata alone does not repeat reminder'
    $workCompleted.State = 'running'
    Update-ReminderStates @($workCompleted) $seen $unread $true $launch
    $workCompleted.State = 'completed'
    Update-ReminderStates @($workCompleted) $seen $unread $true $launch
    Assert-Equal $unread.ContainsKey('Codex Work:cloud') $true 'catalog state transition produces reminder'
    $waiting = [pscustomobject]@{ Source='Codex'; Id='waiting'; State='approval'; Updated=$launch.AddSeconds(1) }
    $oldWaiting = @{ 'Codex:waiting'=@{ State='running'; Updated=$launch } }
    Assert-Equal @(Get-NewSessionAlerts @($waiting) $oldWaiting $true $launch).Count 1 'approval transition notifies'
    $preferencePath = Join-Path (Join-Path $root 'preferences') 'settings.json'
    Assert-Equal (Read-NotificationPreference $preferencePath) $false 'notifications default off'
    Write-NotificationPreference $preferencePath $true
    Assert-Equal (Read-NotificationPreference $preferencePath) $true 'notification preference saved'
    Write-NotificationPreference $preferencePath $false
    Assert-Equal (Read-NotificationPreference $preferencePath) $false 'notification preference can be disabled'
    $badPreferences = '{"version":2,"notifications":true}'
    [IO.File]::WriteAllText($preferencePath, $badPreferences)
    $badPreferenceRejected = $false
    try { Write-NotificationPreference $preferencePath $false } catch { $badPreferenceRejected = $true }
    Assert-Equal $badPreferenceRejected $true 'unsupported preferences rejected'
    Assert-Equal ([IO.File]::ReadAllText($preferencePath)) $badPreferences 'unsupported preferences preserved'
    $stripPreference = Join-Path (Join-Path $root 'preferences') 'strip.json'
    Assert-Equal (Read-StatusStripPreference $stripPreference) $true 'status strip visible by default'
    Write-StatusStripPreference $stripPreference $false
    Assert-Equal (Read-StatusStripPreference $stripPreference) $false 'status strip visibility persists'
    Write-StatusStripPreference $stripPreference $true
    Assert-Equal (Read-StatusStripPreference $stripPreference) $true 'status strip can be re-enabled'
    $badStrip = '{"version":2,"visible":false}'
    [IO.File]::WriteAllText($stripPreference, $badStrip)
    $badStripRejected = $false
    try { Write-StatusStripPreference $stripPreference $true } catch { $badStripRejected = $true }
    Assert-Equal $badStripRejected $true 'unsupported status strip settings rejected'
    Assert-Equal ([IO.File]::ReadAllText($stripPreference)) $badStrip 'unsupported status strip settings preserved'
    $reminderFile = Join-Path (Join-Path $root 'reminders') 'state.json'
    $saved = @{}
    Sync-ReminderStore @($workCompleted) $unread $saved $launch
    Write-ReminderStore $reminderFile $saved
    $loaded = Read-ReminderStore $reminderFile
    $restored = @{}; $newSeen = @{}
    Restore-Reminders @($workCompleted) $newSeen $restored $loaded
    Assert-Equal $restored.ContainsKey('Codex Work:cloud') $true 'unread survives restart'
    $changed = [pscustomobject]@{ Source='Codex Work'; Id='cloud'; State='completed'; Updated=$workCompleted.Updated.AddSeconds(1) }
    $mismatch = @{}
    Restore-Reminders @($changed) @{} $mismatch $loaded
    Assert-Equal $mismatch.ContainsKey('Codex Work:cloud') $true 'catalog metadata changes retain unread state'
    $oldCodex = [pscustomobject]@{ State='completed'; Updated=$launch }
    $changedCodex = [pscustomobject]@{ Source='Codex'; Id='changed'; State='completed'; Updated=$launch.AddSeconds(1) }
    $mismatch = @{}
    Restore-Reminders @($changedCodex) @{} $mismatch @{ 'Codex:changed'=$oldCodex }
    Assert-Equal $mismatch.Count 0 'changed Codex turn does not restore old reminder'
    Sync-ReminderStore @() @{} $saved $launch
    Assert-Equal $saved.ContainsKey('Codex Work:cloud') $true 'temporarily unavailable source preserves reminder'
    $unread.Clear()
    Sync-ReminderStore @($workCompleted) $unread $saved $launch
    Write-ReminderStore $reminderFile $saved
    Assert-Equal (Read-ReminderStore $reminderFile).Count 0 'mark read persists'
    [IO.File]::WriteAllText($reminderFile, '{"version":99,"items":[]}')
    $badStore = $false
    try { $null = Read-ReminderStore $reminderFile } catch { $badStore = $true }
    Assert-Equal $badStore $true 'unknown reminder store format rejected'
    $quotaRoot = Join-Path $root 'quota-test'
    $quotaDir = Join-Path $quotaRoot 'sessions'
    New-Item -ItemType Directory -Path $quotaDir -Force | Out-Null
    $quotaNow = [datetimeoffset]::UtcNow
    $futureReset = $quotaNow.AddHours(1).ToUnixTimeSeconds(); $expiredReset = $quotaNow.AddMinutes(-1).ToUnixTimeSeconds()
    $quotaFile = Join-Path $quotaDir 'rollout-quota.jsonl'
    $quotaRows = @(
        '{"type":"session_meta","payload":{"id":"quota","model_provider":"openai"}}',
        ('{"type":"event_msg","timestamp":"' + $quotaNow.ToString('o') + '","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":25,"window_minutes":300,"resets_at":' + $futureReset + '},"secondary":{"used_percent":30,"window_minutes":10080,"resets_at":' + $expiredReset + '}}}}'),
        ('{"type":"event_msg","timestamp":"' + $quotaNow.AddSeconds(1).ToString('o') + '","payload":{"type":"token_count","rate_limits":{"limit_id":"other","primary":{"used_percent":99,"window_minutes":300}}}}')
    )
    [IO.File]::WriteAllText($quotaFile, ($quotaRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    [IO.File]::AppendAllText($quotaFile, $largePadding + "`n" + $quotaRows[1].Replace('":25,','":90,'))
    $quota = Get-CodexQuota $quotaRoot
    Assert-Equal $quota.FiveHour.Remaining 75 'Codex quota remaining'
    Assert-Equal (Format-CodexQuota $quota $quotaNow) '5h 75% / 周 —' 'expired quota remains unavailable'
    Assert-Equal (Format-CodexQuota $quota $quotaNow.AddHours(2)) '5h — / 周 —' 'passed reset does not imply replenishment'
    Assert-Equal (Format-CodexQuota $null $quotaNow) '5h — / 周 —' 'missing quota is unavailable'
    $conversationFile = Join-Path $root 'conversation.jsonl'
    $conversationLines = @(
        '{"type":"session_meta","payload":{"id":"conversation"}}',
        '{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"question"},{"type":"input_image","image_url":"private binary"}]}}',
        '{"type":"response_item","payload":{"type":"message","role":"system","content":"hidden system"}}',
        '{"type":"response_item","payload":{"type":"reasoning","text":"hidden reasoning"}}',
        '{"type":"response_item","payload":{"type":"function_call_output","output":"hidden tool"}}',
        '{"id":"reply","type":"response_item","payload":{"type":"message","role":"assistant","content":"first"}}',
        '{"id":"reply","type":"response_item","payload":{"type":"message","role":"assistant","content":"final"}}'
    )
    [IO.File]::WriteAllText($conversationFile, ($conversationLines -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $conversationSession = [pscustomobject]@{ Source='Codex'; Id='conversation'; Path=$conversationFile }
    $conversation = Read-AgentConversation $conversationSession $conversationFile
    Assert-Equal $conversation.Messages.Count 2 'conversation roles and deduplication'
    Assert-Equal $conversation.Messages[0].Text "question`n`n[图片]" 'attachment placeholder'
    Assert-Equal $conversation.Messages[1].Text 'final' 'latest streaming message wins'
    $shortConversation = Read-AgentConversation $conversationSession $conversationFile 1
    Assert-Equal $shortConversation.Messages.Count 1 'conversation message limit'
    Assert-Equal $shortConversation.Truncated $true 'truncation is reported'
    $wrong = [pscustomobject]@{ Source='Codex'; Id='other'; Path=$conversationFile }; $rejected = $false
    try { $null = Read-AgentConversation $wrong $conversationFile } catch { $rejected = $true }
    Assert-Equal $rejected $true 'conversation session mismatch rejected'
    $dshConversation = Join-Path $root 'dsh-conversation.json'
    [IO.File]::WriteAllText($dshConversation, '{"record":{"rows":{"turnOutline":{"val":{"turns":[{"turn":1,"prompt":"hello","response":"answer"}],"draft":"draft"}}}}}')
    $dshTask = [pscustomobject]@{ Source='DeepSeek Harness'; Id='dsh-conversation'; Path=$dshConversation }
    $outline = Read-AgentConversation $dshTask $dshConversation
    Assert-Equal $outline.Messages.Count 3 'DeepSeek turn outline and draft'
    Assert-Equal $outline.Messages[2].Text 'draft' 'DeepSeek streaming draft'
    $sourceId = '00000000-0000-0000-0000-000000000020'
    $claudeProject = Join-Path $root '.claude\projects\project-a'
    New-Item -ItemType Directory -Path $claudeProject -Force | Out-Null
    $claudeLog = Join-Path $claudeProject ($sourceId + '.jsonl')
    $claudeRows = @(
        ('{"type":"user","sessionId":"' + $sourceId + '","message":{"role":"user","content":"hello"}}'),
        '{"type":"assistant","sessionId":"other","message":{"role":"assistant","content":"wrong session"}}',
        ('{"type":"assistant","sessionId":"' + $sourceId + '","message":{"role":"assistant","content":[{"type":"thinking","thinking":"secret"},{"type":"text","text":"answer"}]}}'),
        ('{"type":"assistant","isSidechain":true,"sessionId":"' + $sourceId + '","message":{"role":"assistant","content":"internal"}}')
    )
    [IO.File]::WriteAllText($claudeLog, ($claudeRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $claudeTask = [pscustomobject]@{ Source='Claude Code'; Id=$sourceId; Path=$null }
    Assert-Equal (Resolve-ConversationPath $claudeTask $root) $claudeLog 'Claude transcript resolved by session ID'
    $claudeConversation = Read-AgentConversation $claudeTask $claudeLog
    Assert-Equal $claudeConversation.Messages.Count 2 'Claude session and sidechain isolation'
    Assert-Equal $claudeConversation.Messages[1].Text 'answer' 'Claude thinking excluded'
    $secondProject = Join-Path $root '.claude\projects\project-b'
    New-Item -ItemType Directory -Path $secondProject -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $secondProject ($sourceId + '.jsonl')), '')
    Assert-Equal (Resolve-ConversationPath $claudeTask $root) $null 'ambiguous transcript paths rejected'
    $buddyLog = Join-Path $root 'buddy-conversation.jsonl'
    $buddyRows = @(
        ('{"type":"message","id":"a","sessionId":"' + $sourceId + '","role":"user","content":"inspect"}'),
        '{"type":"reasoning","content":"hidden"}',
        ('{"type":"message","id":"b","sessionId":"' + $sourceId + '","role":"assistant","content":"done"}')
    )
    [IO.File]::WriteAllText($buddyLog, ($buddyRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $buddyTask = [pscustomobject]@{ Source='WorkBuddy'; Id=$sourceId; Path=$buddyLog }
    $buddyConversation = Read-AgentConversation $buddyTask $buddyLog
    Assert-Equal $buddyConversation.Messages.Count 2 'WorkBuddy conversation excludes non-message records'
    Assert-Equal $buddyConversation.Messages[1].Text 'done' 'WorkBuddy assistant text'
    $usageRoot = Join-Path $root 'usage-test'; $usageDir = Join-Path $usageRoot 'sessions'; $archiveDir = Join-Path $usageRoot 'archived_sessions'
    New-Item -ItemType Directory -Path $usageDir,$archiveDir -Force | Out-Null
    $usageNow = [datetimeoffset]::Now
    $row1 = '{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-3).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10},"last_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10}}}}'
    $row2 = '{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-2).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":160,"cached_input_tokens":50,"output_tokens":30}}}}'
    $row3 = '{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-1).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":170,"cached_input_tokens":50,"output_tokens":31}}}}'
    $header = '{"type":"session_meta","payload":{"id":"usage-session","model_provider":"openai"}}'
    $context = '{"type":"turn_context","payload":{"model":"gpt-5.6-sol"}}'
    [IO.File]::WriteAllText((Join-Path $usageDir 'rollout-usage.jsonl'), (@($header,$context,$row1,$row2,$row3) -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $archiveDir 'rollout-copy.jsonl'), (@($header,$context,$row1,$row2,$row3) -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $usageResult = Get-CodexUsage $usageRoot 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $usageResult.Rows.Count 1 'usage groups duplicated rollouts once'
    Assert-Equal $usageResult.Rows[0].Input 120 'uncached input deltas'
    Assert-Equal $usageResult.Rows[0].Cache 50 'cache-read deltas'
    Assert-Equal $usageResult.Rows[0].Output 31 'output deltas'
    if ([math]::Abs($usageResult.Rows[0].EstimatedUSD - 0.00046625) -gt 0.000000001) { throw 'estimated cost is incorrect' }
    $prices = @(Get-PriceCatalog (Join-Path $PSScriptRoot 'UsagePricing.json'))
    Assert-Equal (Find-UsagePrice $prices 'gpt-5.6-sol' 'private-relay') $null 'official prices not assigned to relays'
    Assert-Equal (Find-UsagePrice $prices 'gpt-5.6-sol-custom' 'openai') $null 'unknown model variant is not priced'
    Assert-Equal (Find-UsagePrice $prices 'gpt-5.6-sol' 'anthropic') $null 'official price is not assigned to a different vendor'
    Assert-Equal (Find-UsagePrice $prices 'claude-3-5-sonnet-20241022' 'openai') $null 'Claude price is not assigned to OpenAI provider'
    $resumeRows = @(
        '{"type":"session_meta","payload":{"id":"resumed","model_provider":"private-relay"}}',
        $context,
        ('{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-4).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100},"last_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}}}'),
        ('{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-3).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1010,"cached_input_tokens":205,"output_tokens":102}}}}'),
        ('{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-2).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":5,"cached_input_tokens":0,"output_tokens":1},"last_token_usage":{"input_tokens":2,"cached_input_tokens":0,"output_tokens":1}}}}'),
        ('{"type":"event_msg","timestamp":"' + $usageNow.AddMinutes(-1).ToString('o') + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":1,"output_tokens":3}}}}')
    )
    [IO.File]::WriteAllText((Join-Path $usageDir 'rollout-resumed.jsonl'), ($resumeRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $usageResult = Get-CodexUsage $usageRoot 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    $unpricedRow = @($usageResult.Rows | Where-Object { $_.Provider -eq 'private-relay' })
    Assert-Equal $unpricedRow.Count 1 'relay usage retained'
    Assert-Equal $unpricedRow[0].Input 9 'partial and reset baselines are not billed'
    Assert-Equal $unpricedRow[0].Cache 6 'cache delta after reset'
    Assert-Equal $unpricedRow[0].Output 4 'output delta after reset'
    Assert-Equal $unpricedRow[0].UnpricedTokens 19 'unpriced tokens reported separately'
    $customPrices = Join-Path $usageRoot 'custom-prices.json'
    [IO.File]::WriteAllText($customPrices, '{"version":1,"models":[{"model":"gpt-5.6-sol","provider":"private-relay","input":2,"cache_read":0.5,"output":4}]}')
    $scoped = @(Get-PriceCatalog $customPrices)
    Assert-Equal (Find-UsagePrice $scoped 'gpt-5.6-sol' 'private-relay').Output 4 'provider-scoped price matches'
    Assert-Equal (Find-UsagePrice $scoped 'gpt-5.6-sol' 'another-relay') $null 'provider-scoped price is isolated'
    [IO.File]::WriteAllText($customPrices, '{"version":1,"models":[{"model":"x","input":-1,"cache_read":0,"output":0}]}')
    $badPriceRejected = $false
    try { $null = Get-PriceCatalog $customPrices } catch { $badPriceRejected = $true }
    Assert-Equal $badPriceRejected $true 'invalid pricing is rejected'
    $priceLocal = Join-Path $root 'price-local'
    Assert-Equal (Get-UsagePricePath $PSScriptRoot $priceLocal $false) (Join-Path $PSScriptRoot 'UsagePricing.json') 'default reference prices used until edited'
    $priceOverride = Get-UsagePricePath $PSScriptRoot $priceLocal $true
    [IO.File]::WriteAllText($priceOverride, '{"version":1,"models":[]}')
    Assert-Equal (Get-UsagePricePath $PSScriptRoot $priceLocal $true) $priceOverride 'custom reference prices preserved'
    Assert-Equal ([IO.File]::ReadAllText($priceOverride)) '{"version":1,"models":[]}' 'editing does not overwrite custom prices'
    $claudeUsageFile = Join-Path $claudeProject 'claude-usage.jsonl'
    $claudeUsageRows = @(
        ('{"type":"assistant","timestamp":"' + $usageNow.AddMinutes(-3).ToString('o') + '","message":{"id":"msg-one","model":"claude-3-5-sonnet-20241022","usage":{"input_tokens":100,"cache_read_input_tokens":80,"cache_creation_input_tokens":20,"output_tokens":50}}}'),
        ('{"type":"assistant","timestamp":"' + $usageNow.AddMinutes(-2).ToString('o') + '","message":{"id":"msg-one","model":"claude-3-5-sonnet-20241022","usage":{"output_tokens":55}}}'),
        ('{"type":"assistant","timestamp":"' + $usageNow.AddMinutes(-1).ToString('o') + '","message":{"id":"msg-two","model":"claude-3-5-sonnet-20241022","usage":{"input_tokens":10,"output_tokens":5}}}'),
        ('{"type":"user","timestamp":"' + $usageNow.ToString('o') + '","message":{"id":"ignore","model":"claude-3-5-sonnet-20241022","usage":{"input_tokens":999,"output_tokens":999}}}')
    )
    [IO.File]::WriteAllText($claudeUsageFile, ($claudeUsageRows -join "`n") + "`n" + '{"type":"assistant"', (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $secondProject 'claude-copy.jsonl'), ($claudeUsageRows -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $claudeUsage = Get-ClaudeUsage $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $claudeUsage.Rows.Count 1 'Claude duplicate message IDs merged across files'
    Assert-Equal $claudeUsage.Rows[0].Input 110 'Claude input tokens'
    Assert-Equal $claudeUsage.Rows[0].Cache 80 'Claude cache reads'
    Assert-Equal $claudeUsage.Rows[0].CacheWrite 20 'Claude cache writes'
    Assert-Equal $claudeUsage.Rows[0].Output 60 'Claude latest streaming output'
    if ([math]::Abs($claudeUsage.Rows[0].EstimatedUSD - 0.001329) -gt 0.000000001) { throw 'Claude reference estimate is incorrect' }
    $noWritePrice = Join-Path $usageRoot 'no-write.json'
    [IO.File]::WriteAllText($noWritePrice, '{"version":1,"models":[{"model":"claude-3-5-sonnet","input":3,"cache_read":0.3,"output":15}]}')
    $claudeUnpriced = Get-ClaudeUsage $root 7 $noWritePrice $usageNow
    Assert-Equal $claudeUnpriced.Rows[0].UnpricedTokens 255 'cache writes without a price remain unpriced'
    $clawRoot = Join-Path $root '.openclaw\agents'; $kimiRoot = Join-Path $root '.kimi-work'
    [IO.Directory]::CreateDirectory($clawRoot) | Out-Null; [IO.Directory]::CreateDirectory($kimiRoot) | Out-Null
    $clawRows = @(
        ('{"type":"model.completed","ts":"' + $usageNow.AddMinutes(-1).ToString('o') + '","modelId":"model-x","provider":"relay","data":{"usage":{"input":999,"output":999},"promptCache":{"lastCallUsage":{"input":10,"output":3,"cacheRead":2,"cacheWrite":1}}}}'),
        ('{"type":"model.completed","ts":"' + $usageNow.AddDays(-8).ToString('o') + '","modelId":"model-x","data":{"usage":{"input":999,"output":999}}}'),
        ('{"type":"model.completed","ts":"' + $usageNow.AddMinutes(-1).ToString('o') + '","modelId":"model-x","data":{"usage":{"input":-1,"output":999}}}')
    )
    [IO.File]::WriteAllText((Join-Path $clawRoot 'test.trajectory.jsonl'), ($clawRows -join "`n") + "`n")
    $kimiMs = $usageNow.AddMinutes(-1).ToUnixTimeMilliseconds()
    $kimiRow = '{"type":"usage.record","time":' + $kimiMs + ',"model":"kimi-test","usage":{"inputOther":20,"output":4,"inputCacheRead":3,"inputCacheCreation":2}}'
    [IO.File]::WriteAllText((Join-Path $kimiRoot 'wire.jsonl'), $kimiRow + "`n")
    $clawUsage = Get-ActivityUsage @($clawRoot, $clawRoot) 'OpenClaw' 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $clawUsage.Rows.Count 1 'OpenClaw usage grouped'
    Assert-Equal $clawUsage.Rows[0].Input 10 'OpenClaw prefers last call usage and avoids duplicate root'
    Assert-Equal $clawUsage.Rows[0].UnpricedTokens 16 'unknown OpenClaw provider stays unpriced'
    $kimiUsage = Get-ActivityUsage @($kimiRoot) 'Kimi' 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $kimiUsage.Rows[0].Input 20 'Kimi input usage'
    Assert-Equal $kimiUsage.Rows[0].Cache 3 'Kimi cached input'
    Assert-Equal $kimiUsage.Rows[0].CacheWrite 2 'Kimi cache writes'
    Assert-Equal $kimiUsage.Rows[0].UnpricedTokens 29 'unknown Kimi model stays unpriced'
    $workTraces = Join-Path $root '.workbuddy\traces\worker'; $workAITraces = Join-Path $root '.workbuddy-ai\traces\worker'
    [IO.Directory]::CreateDirectory($workTraces) | Out-Null; [IO.Directory]::CreateDirectory($workAITraces) | Out-Null
    $buddyTime = $usageNow.AddMinutes(-1).ToString('o')
    $buddyTrace = '{"trace":{"modelInfo":{"models":["gpt-5.6-sol"]}},"spans":[' +
        '{"type":"generation","spanId":"one","endedAt":"' + $buddyTime + '"},' +
        '{"type":"generation","spanId":"one","endedAt":"' + $buddyTime + '","usage":{"prompt_tokens":100,"completion_tokens":10,"prompt_tokens_details":{"cached_tokens":25}}},' +
        '{"type":"generation","spanId":"one","endedAt":"' + $buddyTime + '","usage":{"prompt_tokens":100,"completion_tokens":10}},' +
        '{"type":"generation","spanId":"two","endedAt":"' + $buddyTime + '","toolOutput":"{\"model\":\"gpt-5.6-sol\",\"usage\":{\"prompt_tokens\":20,\"completion_tokens\":5,\"cached_tokens\":5}}"},' +
        '{"type":"generation","spanId":"three","endedAt":"' + $buddyTime + '","toolOutput":[{"usage":{"prompt_tokens":12,"completion_tokens":3,"cached_tokens":2}},{"usage":{"prompt_tokens":0,"completion_tokens":0}}]}]}'
    [IO.File]::WriteAllText((Join-Path $workTraces 'trace_one.json'), $buddyTrace)
    [IO.File]::WriteAllText((Join-Path $workAITraces 'trace_two.json'), $buddyTrace)
    $buddyUsage = Get-WorkBuddyUsage $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $buddyUsage.Rows.Count 2 'both WorkBuddy sources included'
    Assert-Equal $buddyUsage.ReadErrors 0 'WorkBuddy traces parsed'
    Assert-Equal $buddyUsage.Rows[0].Input 100 'WorkBuddy input excludes cached tokens'
    Assert-Equal $buddyUsage.Rows[0].Cache 32 'WorkBuddy cache tokens'
    Assert-Equal $buddyUsage.Rows[0].Output 18 'WorkBuddy generation spans deduplicated'
    [IO.File]::WriteAllText($dsh, '{"record":{"identity":{"cwd":"C:\\demo"},"rows":{"modelSelection":{"val":{"lastUsed":{"model":"model-x","provider":"relay"}}},"tokenUsage":{"val":{"totals":{"uncachedInputTokens":100,"outputTokens":10,"cacheReadTokens":50,"cacheWriteTokens":5}}}}}}')
    $projected = Convert-DshSession $dsh
    Assert-Equal $projected.Provider 'relay' 'DeepSeek projection retains provider for usage'
    Assert-Equal $projected.Usage.cacheReadTokens 50 'DeepSeek projection exposes cumulative usage'
    $endToEndPath = Join-Path $root 'dsh-e2e\Tokcat\dsh-usage.jsonl'; $endToEnd = @{}
    Save-DshUsage @(Get-DshSessions @($dshHome)) $endToEnd $endToEndPath $usageNow
    $projectedData = [IO.File]::ReadAllText($dsh, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $projectedData.record.rows.tokenUsage.val.totals.outputTokens = 16
    [IO.File]::WriteAllText($dsh, ($projectedData | ConvertTo-Json -Depth 20 -Compress))
    Save-DshUsage @(Get-DshSessions @($dshHome)) $endToEnd $endToEndPath $usageNow
    $endToEndUsage = Get-DshRecordedUsage (Join-Path $root 'dsh-e2e') 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $endToEndUsage.Rows[0].Output 6 'DeepSeek projection changes reach recorded usage'
    $dshRecord = Join-Path $root 'Tokcat\dsh-usage.jsonl'; $dshBaselines = @{}
    $dshItem = [pscustomobject]@{ Id='private-session'; Model='model-x'; Provider='relay'; Usage=[pscustomobject]@{ uncachedInputTokens=100; outputTokens=10; cacheReadTokens=50; cacheWriteTokens=5 } }
    Save-DshUsage @($dshItem) $dshBaselines $dshRecord $usageNow
    Assert-Equal ([IO.File]::Exists($dshRecord)) $false 'initial DeepSeek totals establish a baseline only'
    $dshItem.Usage.uncachedInputTokens = 120; $dshItem.Usage.outputTokens = 15; $dshItem.Usage.cacheReadTokens = 54; $dshItem.Usage.cacheWriteTokens = 6
    Save-DshUsage @($dshItem) $dshBaselines $dshRecord $usageNow
    $dshUsage = Get-DshRecordedUsage $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal $dshUsage.Rows.Count 1 'DeepSeek recorded usage grouped'
    Assert-Equal $dshUsage.Rows[0].Input 20 'DeepSeek input delta'
    Assert-Equal $dshUsage.Rows[0].Cache 4 'DeepSeek cache delta'
    Assert-Equal $dshUsage.Rows[0].Output 5 'DeepSeek output delta'
    Assert-Equal $dshUsage.Rows[0].UnpricedTokens 30 'unknown DeepSeek pricing remains unpriced'
    if ([IO.File]::ReadAllText($dshRecord).Contains('private-session')) { throw 'DeepSeek usage journal contains a session ID' }
    $dshItem.Usage.uncachedInputTokens = 1; $dshItem.Usage.outputTokens = 1; $dshItem.Usage.cacheReadTokens = 1; $dshItem.Usage.cacheWriteTokens = 1
    Save-DshUsage @($dshItem) $dshBaselines $dshRecord $usageNow
    Assert-Equal @(Get-Content -LiteralPath $dshRecord).Count 1 'DeepSeek reset only establishes a new baseline'
    $dshItem.Model = 'new-model'; $dshItem.Usage.outputTokens = 3
    Save-DshUsage @($dshItem) $dshBaselines $dshRecord $usageNow
    $dshUsage = Get-DshRecordedUsage $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal @($dshUsage.Rows | Where-Object { $_.Model -eq '未知模型' -and $_.Output -eq 2 }).Count 1 'model changes stay unattributed'
    [IO.File]::AppendAllText($dshRecord, '{"partial":')
    $dshItem.Usage.outputTokens = 4
    Save-DshUsage @($dshItem) $dshBaselines $dshRecord $usageNow
    $dshUsage = Get-DshRecordedUsage $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow
    Assert-Equal @($dshUsage.Rows | Where-Object { $_.Model -eq 'new-model' -and $_.Output -eq 1 }).Count 1 'DeepSeek recovers after an incomplete journal line'
    $blockedParent = Join-Path $root 'not-a-directory'; [IO.File]::WriteAllText($blockedParent, '')
    $dshItem.Usage.outputTokens = 5; $failedWrite = $false
    try { Save-DshUsage @($dshItem) $dshBaselines (Join-Path $blockedParent 'usage.jsonl') $usageNow } catch { $failedWrite = $true }
    Assert-Equal $failedWrite $true 'DeepSeek write failure is reported'
    Assert-Equal $dshBaselines['private-session'].Output 4 'failed DeepSeek write does not advance baseline'
    $combined = Get-CombinedUsage $usageRoot $root 7 (Join-Path $PSScriptRoot 'UsagePricing.json') $usageNow $root
    Assert-Equal @($combined.Rows | Where-Object { $_.Source -eq 'Claude Code' }).Count 1 'combined usage includes Claude'
    Assert-Equal @($combined.Rows | Where-Object { $_.Source -eq 'Codex' }).Count 2 'combined usage keeps Codex provider groups'
    Assert-Equal @($combined.Rows | Where-Object { $_.Source -eq 'OpenClaw' -or $_.Source -eq 'Kimi' }).Count 2 'combined usage includes activity agents'
    Assert-Equal @($combined.Rows | Where-Object { $_.Source -eq 'WorkBuddy' -or $_.Source -eq 'WorkBuddy AI' }).Count 2 'combined usage includes both WorkBuddy sources'
    Assert-Equal @($combined.Rows | Where-Object { $_.Source -eq 'DeepSeek Harness' }).Count 3 'combined usage includes observed DeepSeek deltas'
    Add-Type -Path (Join-Path $PSScriptRoot 'SystemMetrics.cs')
    Add-Type -Path (Join-Path $PSScriptRoot 'GpuMetrics.cs') -ReferencedAssemblies System.Management.dll
    $gpuCounters = New-Object 'System.Collections.Generic.Dictionary[string,double]'
    $gpuCounters['pid_10_luid_0x1_0x2_phys_0_eng_1_engtype_3D'] = 30
    $gpuCounters['pid_20_luid_0x1_0x2_phys_0_eng_1_engtype_3D'] = 25
    $gpuCounters['pid_10_luid_0x1_0x2_phys_0_eng_2_engtype_Copy'] = 40
    $gpuCounters['unexpected'] = 99
    Assert-Equal ([TokcatGpuMetrics]::BusiestEngine($gpuCounters)) 55 'GPU sums processes per engine and picks busiest'
    $gpuCounters.Clear()
    Assert-Equal ([TokcatGpuMetrics]::BusiestEngine($gpuCounters)) $null 'missing GPU counters remain unavailable'
    $gpuPrevious = New-Object 'System.Collections.Generic.Dictionary[string,uint64[]]'
    $gpuCurrent = New-Object 'System.Collections.Generic.Dictionary[string,uint64[]]'
    $gpuPrevious['engine'] = [uint64[]]@(100, 1000)
    $gpuCurrent['engine'] = [uint64[]]@(150, 1200)
    $gpuCurrent['new'] = [uint64[]]@(50, 1200)
    $gpuRates = [TokcatGpuMetrics]::Rates($gpuPrevious, $gpuCurrent)
    Assert-Equal $gpuRates['engine'] 25 'GPU uses raw counter and time deltas'
    Assert-Equal $gpuRates.ContainsKey('new') $false 'new GPU instance needs a baseline'
    $gpuCurrent['engine'] = [uint64[]]@(1, 1300)
    Assert-Equal ([TokcatGpuMetrics]::Rates($gpuPrevious, $gpuCurrent).Count) 0 'reset GPU counters need a new baseline'
    $firstMetrics = [TokcatSystemMetrics]::Sample()
    Assert-Equal $firstMetrics.CpuPercent $null 'CPU requires a baseline'
    if ($null -eq $firstMetrics.MemoryPercent -or $firstMetrics.MemoryPercent -lt 0 -or $firstMetrics.MemoryPercent -gt 100) { throw 'physical memory percentage is invalid' }
    Start-Sleep -Milliseconds 150
    $nextMetrics = [TokcatSystemMetrics]::Sample()
    if ($null -eq $nextMetrics.CpuPercent -or $nextMetrics.CpuPercent -lt 0 -or $nextMetrics.CpuPercent -gt 100) { throw 'CPU percentage is invalid' }
    if (($null -eq $nextMetrics.NetworkDown) -ne ($null -eq $nextMetrics.NetworkUp)) { throw 'Network rates must be available together' }
    if ($null -ne $nextMetrics.NetworkDown -and ($nextMetrics.NetworkDown -lt 0 -or $nextMetrics.NetworkUp -lt 0)) { throw 'Network rate is invalid' }
    $sampler = New-Object TokcatNetworkRateSampler
    $before = New-Object 'System.Collections.Generic.Dictionary[string,long[]]'
    $before.Add('one', [long[]]@(100,200))
    Assert-Equal ($sampler.Observe($before, 0)) $null 'network needs a baseline'
    $after = New-Object 'System.Collections.Generic.Dictionary[string,long[]]'
    $after.Add('one', [long[]]@(300,300)); $after.Add('new', [long[]]@(900000,900000))
    $network = $sampler.Observe($after, 10)
    Assert-Equal $network.Down 20 'new adapter does not create a download spike'
    Assert-Equal $network.Up 10 'new adapter does not create an upload spike'
    $reset = New-Object 'System.Collections.Generic.Dictionary[string,long[]]'
    $reset.Add('one', [long[]]@(10,10)); $reset.Add('new', [long[]]@(900100,900200))
    $network = $sampler.Observe($reset, 20)
    Assert-Equal $network.Down 10 'reset adapter is rebased'
    Assert-Equal $network.Up 20 'unaffected adapter remains measured'
    $reader = New-AgentSnapshotReader $PSScriptRoot
    try {
        Assert-Equal (Request-AgentSnapshot $reader $root $root $root $root) $true 'agent snapshot starts asynchronously'
        Assert-Equal (Request-AgentSnapshot $reader $root $root $root $root) $false 'only one agent scan may be in flight'
        $deadline=[datetimeoffset]::UtcNow.AddSeconds(15)
        while (-not $reader.Handle.IsCompleted -and [datetimeoffset]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 20 }
        $snapshot=Receive-AgentSnapshot $reader
        Assert-Equal @($snapshot.Sessions | Where-Object { $_.Source -eq 'Codex' }).Count 1 'background reader returns Codex fixtures'
        $reader.Worker.Commands.Clear()
        $readGate=New-Object Threading.ManualResetEvent($false)
        [void]$reader.Worker.AddScript('param($gate) if (-not $gate.WaitOne(12000)) { throw "UI timer did not progress during the background read." }; [pscustomobject]@{Ready=$true}').AddArgument($readGate)
        $reader.Handle=$reader.Worker.BeginInvoke()
        Add-Type -AssemblyName System.Windows.Forms
        $uiContext=New-Object Windows.Forms.ApplicationContext; $uiTimer=New-Object Windows.Forms.Timer; $uiTimer.Interval=1000
        $timing=[pscustomobject]@{ Samples=0; Clock=[Diagnostics.Stopwatch]::StartNew() }
        $uiTimer.Add_Tick({
            if (-not $reader.Handle.IsCompleted) { $null=[TokcatSystemMetrics]::Sample(); $timing.Samples++; if ($timing.Samples -ge 2) { [void]$readGate.Set() } }
            if ($reader.Handle.IsCompleted -or $timing.Clock.Elapsed.TotalSeconds -gt 15) { $uiTimer.Stop(); $uiContext.ExitThread() }
        })
        try { $uiTimer.Start(); [Windows.Forms.Application]::Run($uiContext) } finally { [void]$readGate.Set(); $uiTimer.Dispose(); $uiContext.Dispose() }
        Assert-Equal ($timing.Samples -ge 2) $true 'one-second metrics continue during a slow agent read'
        Assert-Equal (Receive-AgentSnapshot $reader).Ready $true 'slow background read is still collected'
        $readGate.Dispose()
    } finally { Close-AgentSnapshotReader $reader }
    $previousProfile = $env:USERPROFILE; $previousAppData = $env:APPDATA; $previousLocalData = $env:LOCALAPPDATA
    try {
        [IO.File]::AppendAllText($log, "`n" + '{"type":"response_item","payload":{"type":"message","role":"user","content":"fixture conversation"}}' + "`n")
        $smokeTime = [datetimeoffset]::UtcNow.AddSeconds(-1).ToString('o')
        $smokeUsage = '{"type":"turn_context","payload":{"model":"gpt-5.6-sol"}}' + "`n" + '{"type":"event_msg","timestamp":"' + $smokeTime + '","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":2,"output_tokens":3},"last_token_usage":{"input_tokens":10,"cached_input_tokens":2,"output_tokens":3}}}}' + "`n"
        [IO.File]::AppendAllText($log, $smokeUsage)
        $env:USERPROFILE = $root; $env:APPDATA = $root; $env:LOCALAPPDATA = $root
        & powershell.exe -NoProfile -STA -File (Join-Path $PSScriptRoot 'Tokcat.ps1') -CodexHome $root -SmokeTest
        Assert-Equal $LASTEXITCODE 0 'window and notification-area initialization'
    } finally { $env:USERPROFILE = $previousProfile; $env:APPDATA = $previousAppData; $env:LOCALAPPDATA = $previousLocalData }
    Write-Host 'Windows monitor parser checks passed.'
} finally {
    if (Test-Path -LiteralPath $root) {
        $tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        $resolved = (Resolve-Path -LiteralPath $root).Path
        if (-not $resolved.StartsWith($tempParent, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved) -notmatch '^tokcat-test-[0-9a-f-]{36}$') { throw 'Refusing to remove an unexpected test path.' }
        try { Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction Stop } catch { Write-Warning "Temporary test directory retained because a file is in use: $resolved" }
    }
}
