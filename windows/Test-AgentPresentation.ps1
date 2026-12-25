$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Monitor.ps1')
. (Join-Path $PSScriptRoot 'Conversation.ps1')
. (Join-Path $PSScriptRoot 'AgentPresentation.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'ForegroundAgent.cs')
function Check($Actual,$Expected,[string]$Label) { if ($Actual -ne $Expected) { throw "$Label : expected '$Expected', got '$Actual'" } }
$start=[datetimeoffset]::FromUnixTimeSeconds(1000)
function At([double]$Seconds) { return $start.AddSeconds($Seconds) }
function Session([string]$Id,[string]$Source='Codex',[string]$State='completed',[double]$Updated=0,[string]$Turn='one') {
    return [pscustomobject]@{ Id=$Id; Source=$Source; State=$State; Updated=(At $Updated); TurnId=$Turn }
}
function Dots($Sessions,$Unread,[double]$Time,$Flashing=@{},[bool]$ReduceMotion=$false) { return Get-TaskbarDotPresentation @($Sessions) $Unread $Flashing (At $Time) $ReduceMotion }

function Sample([string]$Route,[long]$Window=10,$Receipts=@{},[long]$VisibleWindow=$Window) {
    return [pscustomobject]@{ Route=$Route; Window=$Window; VisibleWindow=$VisibleWindow; Receipts=$Receipts }
}
$a='01900000-0000-7000-8000-00000000000a'; $b='01900000-0000-7000-8000-00000000000b'
$first=Session $a; $second=Session $b 'Codex' 'failed' 13
$firstKey='Codex:'+$a; $secondKey='Codex:'+$b
$unread=@{$firstKey=$true; $secondKey=$true}; $pending=@{}
$history=@($first,$second,(Session 'read'),(Session 'live' 'Claude Code' 'running'),(Session 'recent' 'Codex Work' 'unknown'))
$live=@(Select-LiveDotSessions $history $unread)
Check $live.Count 4 'only read terminal sessions leave the fast poll'
foreach ($time in @(1,11,14,121)) {
    Check ((Dots $live $unread $time).States -join ',') ((Dots $history $unread $time).States -join ',') 'filtered polling preserves expiration and stall transitions'
}
Check (@(Select-LiveDotSessions $history @{}).Count) 2 'cleared reminders leave the fast poll'
Check (Get-CodexRouteId ('{"route":"/local/'+$a+'","row":{"value":5}}')) $a 'native route'
Check (Get-CodexRouteId ('"/local/'+$a+'"')) $a 'JSON string route'
Check (Get-CodexRouteId ('["/local/'+$a+'"]')) $null 'reject single-element arrays'
Check (Get-ConversationLink $first) "codex://threads/$a" 'open the exact Codex thread'
Check (Get-ConversationLink (Session "host:$a" 'Codex Work')) "https://chatgpt.com/c/$a" 'Work web route'
Check (Get-ConversationLink (Session $a 'Claude Code')) "claude://resume?session=$a" 'Claude resume'
Check (Get-ConversationLink (Session "local_$a" 'Claude Code')) "claude://code/continue?session=local_$a" 'Claude desktop'
Check (Get-ConversationLink (Session $a 'WorkBuddy')) "workbuddy://chat/$a" 'WorkBuddy chat'
Check (Get-ConversationLink (Session $a 'WorkBuddy AI')) "workbuddy-ai://chat/$a" 'WorkBuddy AI chat'
Check (Get-ConversationLink (Session $a 'DeepSeek Harness')) $null 'local transcript only'
Check (Get-ConversationLink (Session "$a/other")) $null 'no route injection'
Check (Get-ConversationLink (Session "host:$a/" 'Codex Work')) $null 'no malformed Work route'
$clicks=@{$firstKey=$true; $secondKey=$true}
Check (Clear-OpenedReminder $first @((Session $a 'Codex' 'completed' 0 'two')) $clicks) $false 'stale card cannot dismiss a later turn'
Check (Clear-OpenedReminder $first @($first,$second) $clicks) $true 'a successful open dismisses the clicked turn'
Check $clicks.Count 1 'the other conversation remains unread'
$interrupted=Session $b 'Codex' 'interrupted' 13
Check (Clear-OpenedReminder $interrupted @($interrupted) $clicks) $true 'manual interrupted turn acknowledgement'
$initial=Get-CachedTaskbarDots @{$firstKey=$first; 'Codex:active'=(Session 'active' 'Codex' 'running')} @{$firstKey=$first; $secondKey=$second} (At 14)
Check ($initial.States -join ',') 'failed,completed,running' 'startup restores active and unread dots once'
Check (Get-CachedTaskbarDots @{} @{$firstKey=$first} (At 700000)).States.Count 0 'expired dots stay hidden'
foreach ($path in @('/local/other',"/local/$a/", "/local/$a#tab", "/LOCAL/$a", "/c/$a", "/local/$a/$b")) {
    Check (Get-CodexRouteId ('{"route":"'+$path+'"}')) $null 'ambiguous or unsupported route'
}
Check (Get-CodexRouteId 'invalid') $null 'unreadable JSON'
Check (Get-CodexRouteId ('[{"route":"/local/'+$a+'"}]')) $null 'unexpected navigation schema'
Check ([TokcatForegroundAgent]::IsConversationWindow(0x16CF0000,0,$false,900,600)) $true 'normal desktop window'
Check ([TokcatForegroundAgent]::IsConversationWindow(0x16CF0000,0,$true,900,600)) $false 'owned dialog'
Check ([TokcatForegroundAgent]::IsConversationWindow(0x16CF0000,0x80,$false,900,600)) $false 'tool window'
Check ([TokcatForegroundAgent]::IsConversationWindow(0x16CF0000,0,$false,900,30)) $false 'helper strip'
Check ([TokcatForegroundAgent]::IsConversationWindow([uint32]2415919104,0,$false,900,600)) $false 'popup'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 1)
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 5) (Sample $b)
Check $pending.Count 0 'application focus and an unrelated route are insufficient even for one reminder'
$update=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 12) (Sample $a)
Check $update.FlashingSince[$firstKey] (At 12) 'countdown begins at observation'
Check $unread.Count 2 'initial focus keeps reminders'
$update=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 13) (Sample $a)
Check $update.FlashingSince[$firstKey] (At 12) 'polling does not reset an existing countdown'
Check $update.FlashingSince.Count 1 'only the visible result flashes'
Check (Dots @($first) $unread 12.5 $update.FlashingSince).Dimmed[0] $true 'viewed result flashes before disappearing'
Check (Dots @($first) $unread 12.5 $update.FlashingSince $true).Dimmed[0] $false 'reduced motion keeps the dot steady'
$null=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 14.75) (Sample $b)
$null=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 15) (Sample $b)
Check $unread.Count 2 'switching within Codex restarts viewing'
$update=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 17.75) (Sample $b)
Check $update.Changed $true 'visible failure acknowledged at three seconds'
Check $unread.ContainsKey($firstKey) $true 'the other conversation remains unread'
Check $unread.ContainsKey($secondKey) $false 'only the viewed failure was cleared'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 20) (Sample $a)
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 22) (Sample $a 11)
Check $pending[$firstKey].SeenAt (At 22) 'a different window restarts viewing'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 23) (Sample $a 0)
Check $pending.Count 0 'ambiguous window cancels viewing'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 24) (Sample $a)
$null=Update-ViewedReminders @($first) $unread $pending '' (At 26) (Sample $a)
Check $pending.Count 0 'switching to another app cancels viewing'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 27) (Sample $a)
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 100) (Sample $a)
Check $pending[$firstKey].SeenAt (At 100) 'time asleep does not count'
$first.TurnId='two'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 102) (Sample $a)
Check $pending[$firstKey].SeenAt (At 102) 'same timestamp with a new turn starts a new countdown'
$unread[$secondKey]=$true
$stale=Sample '' 0 @{$a='one'; $b='one'}
$null=Update-ViewedReminders @($first,$second) $unread $pending '' (At 103) $stale
Check $pending.Count 0 'receipts never clear a newer turn or a failed task'
$receipt=Sample '' 0 @{$a='two'; $b='one'}
$update=Update-ViewedReminders @($first,$second) $unread $pending '' (At 104) $receipt
Check $update.FlashingSince.Count 0 'background receipts do not flash'
$null=Update-ViewedReminders @($first,$second) $unread $pending '' (At 106)
Check $pending.Count 0 'receipt loss cancels acknowledgement'
$null=Update-ViewedReminders @($first,$second) $unread $pending '' (At 107) $receipt
$null=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 109.99) $receipt
Check $unread.Count 2 'receipt must be stable for three seconds'
$null=Update-ViewedReminders @($first,$second) $unread $pending '' (At 110) $receipt
Check $unread.ContainsKey($firstKey) $false 'exact receipt clears only the corresponding completion'
Check $unread.ContainsKey($secondKey) $true 'failure remains'
Check (Dots @($first) $unread 110).States.Count 0 'read completion loses its dot'

# One visible window and another hidden conversation are not a unique window.
$unread=@{$firstKey=$true; $secondKey=$true}; $pending=@{}
$confirmed=Sample $a 0 @{$a='two'} 7
$null=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 0) (Sample $a 0 @{$a='one'} 7)
$null=Update-ViewedReminders @($first,$second) $unread $pending 'Codex' (At 1) (Sample $b 0 @{$b='one'} 7)
Check $pending.Count 0 'hidden windows protect unread turns and failures'
$update=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 2) $confirmed
Check $update.FlashingSince[$firstKey] (At 2) 'exact completion receipt allows a visible flash'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 4) (Sample $a 0 @{} 7)
Check $pending.Count 0 'revoked receipt cancels the visible countdown'
$null=Update-ViewedReminders @($first) $unread $pending '' (At 5) $confirmed
$update=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 7) $confirmed
Check $update.FlashingSince[$firstKey] (At 7) 'switching into the chat starts a full three seconds'
$update=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 9) (Sample $b 0 @{$a='two'} 7)
Check $update.FlashingSince.Count 0 'switching away stops the flash'
Check $pending[$firstKey].SeenAt (At 9) 'background receipt restarts the countdown'
$null=Update-ViewedReminders @($first) $unread $pending 'Codex' (At 12) (Sample $b 0 @{$a='two'} 7)
Check $unread.ContainsKey($firstKey) $false 'only the exact read is cleared'
Check $unread.ContainsKey($secondKey) $true 'failed turn survives'

$task=Session 'task' 'WorkBuddy'; $other=Session 'other' 'WorkBuddy'
$unread=@{'WorkBuddy:task'=$true; 'WorkBuddy:other'=$true}; $pending=@{}
$null=Update-ViewedReminders @($task,$other) $unread $pending 'WorkBuddy' (At 0)
Check $pending.Count 0 'multiple live tasks cannot be acknowledged together'
$unread.Remove('WorkBuddy:other')
$null=Update-ViewedReminders @($task,$other) $unread $pending 'WorkBuddy' (At 1)
$task.State='failed'
$null=Update-ViewedReminders @($task,$other) $unread $pending 'WorkBuddy' (At 3)
$null=Update-ViewedReminders @($task,$other) $unread $pending 'WorkBuddy' (At 4)
Check $unread.Count 1 'changed state restarts the countdown'
$null=Update-ViewedReminders @($task,$other) $unread $pending 'WorkBuddy' (At 6)
Check $unread.Count 0 'retained history does not block a single live result'
$task.State='running'; $unread['WorkBuddy:task']=$true
$update=Update-ViewedReminders @($task) $unread $pending 'WorkBuddy' (At 7)
Check $update.FlashingSince.Count 0 'resuming cancels the countdown'
Check $unread.Count 1 'viewing never acknowledges a running task'

$unknown=Session 'unknown' 'Codex' 'unknown'
Check (Dots @($unknown) @{} 9.99).States.Count 1 'unknown dot starts visible'
Check (Dots @($unknown) @{} 10.5).Dimmed[0] $true 'uncertain state flashes during the last three seconds'
Check (Dots @($unknown) @{} 12.99).States.Count 1 'unknown grace is thirteen seconds'
Check (Dots @($unknown) @{} 13).States.Count 0 'unknown disappears exactly at thirteen seconds'
$interrupted=Session 'interrupted' 'Codex' 'interrupted'
Check (Dots @($interrupted) @{} 1).States.Count 0 'historical read interruption stays hidden'
$unread=@{'Codex:interrupted'=$true}
Check (Dots @($interrupted) $unread 12.99).States.Count 1 'fresh unread interruption gets the uncertainty grace'
Check (Dots @($interrupted) $unread 13).States.Count 0 'interruption expires after thirteen seconds'
$running=Session 'running' 'Codex' 'running'
Check (Dots @($running) @{} 119.99).States[0] 'running' 'active-state warning boundary'
Check (Dots @($running) @{} 120).States[0] 'stalled' 'silence warns at two minutes'
Check (Dots @($running) @{} 3600).States.Count 1 'stalled tasks do not expire'
foreach ($state in @('waiting','approval')) { Check (Dots @((Session $state 'Codex' $state)) @{} 3600).States.Count 1 'human-action dots do not time out' }
Check (Dots @((Session 'activity' 'OpenClaw' 'unknown')) @{} 1).States.Count 0 'activity-only records do not claim a live task'

$cloud=Session 'offline' 'Codex Work' 'running' -1800; $native=Session 'native' 'Codex' 'running'; $cache=@{}; $observed=@{}
$snapshot=@(Merge-WorkStatusSnapshot @($cloud,$native) $cache $true (At 0)); Update-DotObservations $snapshot $observed (At 0)
$snapshot=@(Merge-WorkStatusSnapshot @($native) $cache $false (At 119)); Update-DotObservations $snapshot $observed (At 119)
Check @($snapshot | Where-Object { $_.State -eq 'running' }).Count 2 'brief catalog failures preserve the last known cloud status'
$snapshot=@(Merge-WorkStatusSnapshot @($native) $cache $false (At 120)); Update-DotObservations $snapshot $observed (At 120)
Check @($snapshot | Where-Object { $_.State -eq 'unknown' }).Count 1 'after two minutes unavailable cloud status becomes uncertain'
Check (Dots $snapshot @{} 132.99).States.Count 2 'cloud uncertainty receives a full thirteen-second grace'
Check (Dots $snapshot @{} 133).States.Count 1 'only the unavailable cloud dot expires'
$snapshot=@(Merge-WorkStatusSnapshot @($cloud,$native) $cache $true (At 140)); Update-DotObservations $snapshot $observed (At 140)
Check (Dots $snapshot @{} 140).States.Count 2 'catalog recovery restores the dot'
$cloud.State='completed'; $null=Merge-WorkStatusSnapshot @($cloud) $cache $true (At 141)
$snapshot=@(Merge-WorkStatusSnapshot @() $cache $false (At 400))
Check $snapshot[0].State 'completed' 'catalog failure does not erase an unread completion'

# A Work state-loss revision survives unchanged polls and application restarts.
$work=Session 'work' 'Codex Work' 'running' -1800; $observations=@{}
Update-DotObservations @($work) $observations (At 0)
$work.State='unknown'; Update-DotObservations @($work) $observations (At 1)
Check (Dots @($work) @{} 13.99).States.Count 1 'Work losing status gets a new grace period'
Update-DotObservations @($work) $observations (At 10)
Check $work.StateObservedAt (At 1) 'polling does not renew unknown Work status'
Check (Dots @($work) @{} 14).States.Count 0 'lost Work status expires once'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('tokcat-dot-test-' + [guid]::NewGuid().ToString('N'))
try {
    $path=Join-Path $testRoot 'observations.json'; Write-DotObservations $path $observations; $loaded=Read-DotObservations $path
    $activePath=Join-Path $testRoot 'active.json'
    Write-DotObservations $activePath @{'Codex:active'=[pscustomobject]@{ State='running'; Updated=(At 0); ObservedAt=(At 0) }}
    Check ((Get-CachedTaskbarDots (Read-DotObservations $activePath) @{} (At 1)).States -join ',') 'running' 'active dots survive a round trip without a conversation title'
    $turnFile=Join-Path $testRoot 'turns.json'
    $turns=@{}; $seen=@{}; $unread=@{}
    Update-ReminderStates @($first,$second) $seen $unread $true (At 0)
    Sync-ReminderStore @($first,$second) $unread $turns (At 1)
    Write-ReminderStore $turnFile $turns
    $restored=@{}; Restore-Reminders @($first,$second) @{} $restored (Read-ReminderStore $turnFile)
    Check $restored.Count 2 'native reminders survive restart'
    $first.TurnId='three'; $restored=@{}
    Restore-Reminders @($first,$second) @{} $restored (Read-ReminderStore $turnFile)
    Check $restored.Count 1 'an old reminder does not attach to a new turn with an identical timestamp'
    $unread.Remove($firstKey)
    Update-ReminderStates @($first,$second) $seen $unread $true (At 0)
    Check $unread.ContainsKey($firstKey) $true 'same timestamp with a new turn restores its own dot'
    Update-DotObservations @($work) $loaded (At 15)
    Check (Dots @($work) @{} 15).States.Count 0 'restart cannot revive expired Work dots'
    $work.State='running'; Update-DotObservations @($work) $loaded (At 20)
    Check (Dots @($work) @{} 20).States.Count 1 'explicit running status restores a Work dot'
    $work.State='completed'; Update-DotObservations @($work) $loaded (At 21)
    $unread=@{'Codex Work:work'=$true}; $pending=@{}
    $null=Update-ViewedReminders @($work) $unread $pending 'Codex' (At 21)
    $work.Updated=At 22; Update-DotObservations @($work) $loaded (At 22)
    $null=Update-ViewedReminders @($work) $unread $pending 'Codex' (At 24)
    Check $unread.Count 1 'native Codex focus cannot identify a separate Work conversation'
    $unread.Remove('Codex Work:work')
    $saved=@{}; Sync-ReminderStore @($work) $unread $saved (At 24); $reminderPath=Join-Path $testRoot 'reminders.json'; Write-ReminderStore $reminderPath $saved
    Check (Read-ReminderStore $reminderPath).Count 0 'manual acknowledgement persists'
    Write-DotObservations $path @{}
    Check (Read-DotObservations $path).Count 0 'empty observation stores remain readable'
} finally {
    $resolved=[IO.Path]::GetFullPath($testRoot); $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
    if ($resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($resolved) -match '^tokcat-dot-test-[0-9a-f]{32}$') { Remove-Item -LiteralPath $resolved -Recurse -Force }
}

Check ([TokcatForegroundAgent]::SourceForExecutable('C:\Program Files\WindowsApps\OpenAI.Codex_26.0_x64__package\app\ChatGPT.exe')) 'Codex' 'recognize the installed Codex GUI executable'
Check ([TokcatForegroundAgent]::SourceForExecutable('C:\Apps\ChatGPT\ChatGPT.exe')) $null 'unrelated ChatGPT is not Codex'
foreach ($name in @('WindowsTerminal.exe','powershell.exe','Code.exe','chrome.exe','msedge.exe')) { Check ([TokcatForegroundAgent]::SourceForExecutable($name)) $null 'generic editors terminals and browsers cannot identify an agent' }
Check ([TokcatForegroundAgent]::SourceForExecutable('WorkBuddy.exe')) 'WorkBuddy' 'WorkBuddy source identity'
Check ([TokcatForegroundAgent]::SourceForExecutable('WorkBuddy-AI.exe')) 'WorkBuddy AI' 'WorkBuddy AI is distinct'
Check ([TokcatForegroundAgent]::SourceForExecutable('WorkBuddyAI.exe')) 'WorkBuddy AI' 'recognize the installed WorkBuddy AI executable'
Check ([TokcatForegroundAgent]::SourceForExecutable('Claude.exe')) 'Claude Code' 'Claude source identity'
Check ([TokcatForegroundAgent]::SourceForExecutable('DSH Desktop.exe')) 'DeepSeek Harness' 'DSH desktop source identity'
Write-Output 'Agent dot lifecycle checks passed.'
