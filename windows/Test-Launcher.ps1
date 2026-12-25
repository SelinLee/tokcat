param(
    [switch]$RequireEverything,
    [string]$EverythingTestPath = (Join-Path $PSScriptRoot 'Tokcat.ps1')
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Load-Launcher.ps1')
function Assert-Launcher($Condition,[string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-LauncherBackdrop($Window,$Editor,[string]$Description) {
    $actual=[Drawing.Bitmap]::new($Editor.ClientSize.Width,$Editor.ClientSize.Height)
    $expected=[Drawing.Bitmap]::new($Editor.ClientSize.Width,$Editor.ClientSize.Height)
    $graphics=[Drawing.Graphics]::FromImage($expected)
    try {
        $Editor.DrawToBitmap($actual,[Drawing.Rectangle]::new([Drawing.Point]::Empty,$actual.Size))
        $origin=$Window.PointToClient($Editor.PointToScreen([Drawing.Point]::Empty))
        $Window.Appearance.Paint($graphics,[Drawing.Rectangle]::new([Drawing.Point]::Empty,$expected.Size),$origin)
        foreach($fraction in @(0.65,0.8,0.95)) {
            foreach($y in @(2,($actual.Height-3))) {
                $x=[int]($fraction*($actual.Width-1))
                Assert-Launcher ($actual.GetPixel($x,$y).ToArgb() -eq $expected.GetPixel($x,$y).ToArgb()) ($Description+' must paint the continuous launcher background.')
            }
        }
    } finally { $graphics.Dispose();$expected.Dispose();$actual.Dispose() }
}
function Wait-LauncherIcon($Icons,$App,$Graphics) {
    $deadline=[datetimeoffset]::UtcNow.AddSeconds(8)
    do {
        if($Icons.Draw($Graphics,$App,[Drawing.Rectangle]::new(0,0,32,32))) { return $true }
        [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20
    } while ([datetimeoffset]::UtcNow -lt $deadline)
    return $false
}
$tempParent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
$testRoot=Join-Path $tempParent ('tokcat-launcher-test-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
$palette=[Drawing.Color[]]@([Drawing.Color]::WhiteSmoke,[Drawing.Color]::White,[Drawing.Color]::Black,[Drawing.Color]::Gray,[Drawing.Color]::AliceBlue)
try {
    $calculations=@{
        '2+3*4'='14'; '(2+3)*4'='20'; '-2^2'='-4'; '(-2)^2'='4'; '2^3^2'='512'; '2^-2'='0.25'; '2**3'='8';
        '200*10%'='20'; '.5*.2'='0.1'; '1e-3*2000'='2'; '0.1+0.2'='0.3'; '1.2'='1.2'; '-0'='0';
        'sqrt(9)+2^3'='11'; 'SQRT(abs(-81))+pow(2,3)'='17'; 'sin(pi/2)'='1'; 'cos(0)'='1'; 'ln(e)'='1';
        'log(100)'='2'; 'log10(1000)'='3'; 'log2(8)'='3'; 'max(2,min(3,4),-1)'='3'; 'round(2.6)'='3';
        'e-e'='0'; 'pi - pi'='0';
        '（２＋３）×４÷２'='10'; '−2+3'='1'
    }
    foreach($expression in $calculations.Keys) {
        $result=[TokcatLauncherCalculator]::Evaluate($expression)
        Assert-Launcher ($null -ne $result -and $result.Result -eq $calculations[$expression]) ('Incorrect calculation '+$expression)
    }
    foreach($expression in @('1/0','sqrt(-1)','log(0)','1e308*1e308','pow(2)','1+','=',('('*70+'1'+')'*70))) {
        $result=[TokcatLauncherCalculator]::Evaluate($expression)
        Assert-Launcher ($null -ne $result -and $null -eq $result.Result -and $result.Error) ('Invalid calculation needs a hint '+$expression)
    }
    foreach($text in @('Chrome','google','Notepad','setup','> Get-Date','2026论文.pdf','123report.txt')) {
        Assert-Launcher ($null -eq [TokcatLauncherCalculator]::Evaluate($text)) ('Non-math text was treated as math '+$text)
    }
    foreach($text in @('1.2','0.1+0.2','2^3','example..com','javascript:alert(1)','file:///C:/test','https://user:pass@example.com','http://example.com:99999')) {
        Assert-Launcher ($null -eq [TokcatLauncherResolver]::HttpUrl($text,$true)) ('Invalid bare website '+$text)
    }
    $mixed='长段落的中文输入测试输入还没有结束yige'
    foreach($query in @($mixed,($mixed+'.cn'))) {
        Assert-Launcher ($null -eq [TokcatLauncherResolver]::HttpUrl($query,$true)) 'An invalid IDN label must fall back to search without throwing.'
    }
    Assert-Launcher ($null -eq [TokcatLauncherResolver]::HttpUrl('１.２.３.４',$true)) 'Full-width digits from an IME must not be parsed as IPv4 octets.'
    Assert-Launcher ($null -ne [TokcatLauncherResolver]::HttpUrl('例子.测试',$true)) 'Valid internationalized domains remain available.'
    Assert-Launcher ([TokcatLauncherResolver]::HttpUrl('example.com',$true).AbsoluteUri -eq 'https://example.com/') 'Bare domains open using HTTPS.'
    $settings=New-Object TokcatLauncherSettings
    Assert-Launcher ([TokcatLauncherResolver]::Website('baidu 中文 & 计算',$settings.Websites).AbsoluteUri -eq 'https://www.baidu.com/s?wd=%E4%B8%AD%E6%96%87%20%26%20%E8%AE%A1%E7%AE%97') 'Search text must be URL encoded.'
    Assert-Launcher ($null -eq [TokcatLauncherResolver]::Website('baidu',$settings.Websites)) 'Search keywords need search text.'
    Assert-Launcher ($null -eq [TokcatLauncherResolver]::Website('github extra',$settings.Websites)) 'Direct websites reject unexpected arguments.'
    $apps=[TokcatLauncherApp[]]@(
        [TokcatLauncherApp]@{Name='Google Chrome';Target='chrome.exe'},
        [TokcatLauncherApp]@{Name='记事本';Target='notepad.exe'},
        [TokcatLauncherApp]@{Name='Visual Studio Code';Target='code.exe'}
    )
    $index=[TokcatLauncherIndex]::new($apps)
    Assert-Launcher ($index.Search('Chrome')[0].Target -eq 'chrome.exe') 'Search finds English application names.'
    Assert-Launcher ($index.Search('记事本')[0].Target -eq 'notepad.exe') 'Search finds Chinese application names.'
    Assert-Launcher ($index.Search('notepad')[0].Target -eq 'notepad.exe') 'Search also matches executable aliases.'
    Assert-Launcher ($index.Search('vsc')[0].Target -eq 'code.exe') 'Search matches application initials.'
    # A broad prefix can fill the limit before a better alias is encountered.
    $catalog = [TokcatLauncherApp[]]@(
        foreach ($i in 250..1) { [TokcatLauncherApp]@{Name=('Tool {0:D3}' -f $i);Target="app$i.exe"} }
        [TokcatLauncherApp]@{Name='Zeta';Alias='Tool';Target='first.exe'}
        [TokcatLauncherApp]@{Name='Zeta';Alias='Tool';Target='second.exe'}
    )
    $broad = [TokcatLauncherIndex]::new($catalog)
    $top = $broad.SearchMatches('tool',500)
    Assert-Launcher ($top.Count -eq 200 -and $top[-1].Application.Name -eq 'Tool 198') 'Cap results after ordering by score and name.'
    Assert-Launcher (($top[0..2].Application.Target -join ',') -eq 'first.exe,second.exe,app1.exe') 'Keep better aliases and preserve catalog order for ties.'
    Assert-Launcher (($top[0..2].Score -join ',') -eq '0,0,10' -and $broad.SearchMatches('tool',0).Length -eq 0) 'Respect match scores and zero limits.'
    $shellItem=[TokcatLauncherApp]::FromShellItem('Virtual Application','virtual|registered-app')
    Assert-Launcher ($shellItem.Packaged -and $shellItem.TargetAlias -eq 'virtual|registered-app') 'Shell identifiers retain their opaque parsing names.'
    $withVirtual=[TokcatLauncherApp[]](@($apps)+@($shellItem))
    $mixedIndex=[TokcatLauncherIndex]::new($withVirtual)
    Assert-Launcher ($mixedIndex.Search('chrome')[0].Target -eq 'chrome.exe') 'A virtual shell identifier cannot abort the entire application index.'
    if (Test-Path (Join-Path $env:WINDIR 'System32\icu.dll')) {
        Assert-Launcher ($index.Search('jishiben')[0].Target -eq 'notepad.exe') 'Search matches full pinyin.'
        Assert-Launcher ($index.Search('jsb')[0].Target -eq 'notepad.exe') 'Search matches pinyin initials.'
    }
    $emptyMatches=[TokcatLauncherMatch[]]@()
    $emptyFiles=[TokcatEverythingFile[]]@()
    $files=[TokcatEverythingFile[]]@([TokcatEverythingFile]@{Name='Chrome';FullPath='C:\fixture\Chrome';IsFolder=$true})
    $ranked=[TokcatLauncherRanking]::Build('chrome',$settings,$index.SearchMatches('chrome',200),$files,$true,$null)
    Assert-Launcher ($ranked[0].Kind -eq 'application' -and $ranked[1].Kind -eq 'file') 'Applications rank ahead of matching files in one list.'
    $ranked=[TokcatLauncherRanking]::Build('chrome',$settings,$emptyMatches,$files,$true,$null)
    Assert-Launcher ($ranked.Count -eq 1 -and $ranked[0].Kind -eq 'file') 'Files are offered when no application matches.'
    $ranked=[TokcatLauncherRanking]::Build('unmatched fixture',$settings,$emptyMatches,$emptyFiles,$false,$null)
    Assert-Launcher ($ranked.Count -eq 0) 'Web fallback waits for local sources.'
    $ranked=[TokcatLauncherRanking]::Build('unmatched fixture',$settings,$emptyMatches,$emptyFiles,$true,$null)
    Assert-Launcher ($ranked[0].Kind -eq 'website' -and $ranked[0].Value.Contains('unmatched%20fixture')) 'Web search is suggested after local sources return no match.'
    $ranked=[TokcatLauncherRanking]::Build('sqrt(9)+2^3',$settings,$emptyMatches,$files,$true,$null)
    Assert-Launcher ($ranked[0].Kind -eq 'calculation' -and $ranked[0].Value -eq '11') 'Math results share the weighted list.'
    Assert-Launcher ([TokcatLauncherRanking]::Build('1/0',$settings,$emptyMatches,$emptyFiles,$true,$null).Count -eq 0) 'Invalid math retains its error instead of becoming a web search.'
    $ranked=[TokcatLauncherRanking]::Build('https://example.com',$settings,$emptyMatches,$files,$true,$null)
    Assert-Launcher ($ranked[0].Kind -eq 'website') 'An explicit URL ranks ahead of unrelated files.'
    $settings.Commands.Add([TokcatLauncherShortcut]@{Keyword='clock';Name='查看时间';Value='Get-Date';Enabled=$true})
    Assert-Launcher (-not $settings.Commands[0].ConfirmBeforeRunning -and [TokcatLauncherController]::CommandDefaultButton($settings) -eq 'Button1') 'Confirmation is per-command, with Return confirming by default.'
    $ranked=[TokcatLauncherRanking]::Build('clock',$settings,$emptyMatches,$files,$true,$null)
    Assert-Launcher ($ranked[0].Key -eq 'command:clock' -and $ranked[0].Value -eq 'Get-Date') 'Exact command keywords rank first.'
    $settings.Commands.Clear()
    $ranked=[TokcatLauncherRanking]::Build('baidu 中文 & 计算',$settings,$emptyMatches,$emptyFiles,$true,$null)
    Assert-Launcher ($ranked[0].Key -eq 'website:baidu' -and $ranked[0].Value.Contains('%E4%B8%AD%E6%96%87')) 'Website keyword queries retain URL encoding in unified results.'
    $ranked=[TokcatLauncherRanking]::Build('baidu',$settings,$emptyMatches,$emptyFiles,$true,$null)
    Assert-Launcher ($ranked[0].Kind -eq 'fill' -and $ranked[0].Value -eq 'baidu ') 'A search keyword offers to complete its query.'

    $frequent=New-Object TokcatLauncherSettings
    $editors=[TokcatLauncherApp[]]@(
        [TokcatLauncherApp]@{Name='Alpha Editor';Target='alpha.exe'},
        [TokcatLauncherApp]@{Name='Beta Editor';Target='beta.exe'}
    )
    $editorIndex=[TokcatLauncherIndex]::new($editors)
    Assert-Launcher ([TokcatLauncherRanking]::Build('editor',$frequent,$editorIndex.SearchMatches('editor',200),$emptyFiles,$true,$null)[0].App.Target -eq 'alpha.exe') 'Equal matches initially sort by name.'
    foreach($number in 1..12) { $frequent.Remember('editor',$editors[1]) }
    $frequent.Remember('beta',$editors[1])
    $frequent.Remember('alpha',$editors[0])
    Assert-Launcher ([TokcatLauncherRanking]::Build('editor',$frequent,$editorIndex.SearchMatches('editor',200),$emptyFiles,$true,$null)[0].App.Target -eq 'beta.exe') 'Frequently selected apps gain weight across different queries.'
    Assert-Launcher ([TokcatLauncherRanking]::Build('alpha',$frequent,$editorIndex.SearchMatches('alpha',200),$emptyFiles,$true,$null)[0].App.Target -eq 'alpha.exe') 'Usage never introduces unrelated applications.'
    Assert-Launcher ([TokcatLauncherRanking]::History($frequent)[0].App.Target -eq 'beta.exe') 'Empty input offers frequent history entries.'
    $usagePath=Join-Path $testRoot 'usage.json'; $frequent.Save($usagePath)
    $restored=[TokcatLauncherSettings]::Load($usagePath)
    Assert-Launcher (@($restored.Usage | Where-Object Key -eq 'application:beta.exe')[0].Count -eq 13) 'Usage counts survive restart without duplicate-query loss.'
    $legacyPath=Join-Path $testRoot 'legacy.json'
    [IO.File]::WriteAllText($legacyPath,'{"Version":1,"History":[{"Text":"editor","Application":{"Name":"Beta Editor","Target":"beta.exe"}}]}')
    $legacy=[TokcatLauncherSettings]::Load($legacyPath)
    Assert-Launcher ($legacy.LauncherPalette -eq 'original' -and $legacy.RadialPalette -eq 'original') 'Existing settings keep both original palettes.'
    $legacy.LauncherPalette='future'; $legacy.RadialPalette='hongKong'; $legacy.Validate()
    Assert-Launcher ($legacy.LauncherPalette -eq 'original' -and $legacy.RadialPalette -ceq 'hongKong') 'An unknown palette only resets its own skin group.'
    Assert-Launcher ($legacy.History.Count -eq 1 -and $legacy.Usage[0].Count -eq 1 -and [TokcatLauncherRanking]::History($legacy)[0].Kind -eq 'application') 'Older history is migrated into usage statistics.'

    foreach($query in @('tran+hello','TRAN hello','  tran + hello  ',"tran`thello")) {
        Assert-Launcher ([TokcatLauncherTranslationInput]::Parse($query).Text -eq 'hello') ('Translation prefix '+$query)
    }
    foreach($query in @('transport','translate hello','transaction','> tran+hello','google tran hello')) {
        Assert-Launcher ($null -eq [TokcatLauncherTranslationInput]::Parse($query)) ('Translation must not capture other input '+$query)
    }
    foreach($text in @('hello','café',"don't",'mother-in-law','你好')) {
        Assert-Launcher ([TokcatLauncherTranslationInput]::Parse('tran+'+$text).IsDictionaryCandidate) ('Dictionary candidate '+$text)
    }
    foreach($text in @('','hello world','1234','C++','你好。',('a'*129))) {
        Assert-Launcher (-not [TokcatLauncherTranslationInput]::Parse('tran+'+$text).IsDictionaryCandidate) ('Not a word '+$text)
    }
    $translationSettings=[TokcatLauncherSettings]::new()
    $translationSettings.Translations.Add([TokcatLauncherTranslationProvider]@{Name='Custom';UrlTemplate='https://example.com/#auto/zh/{query}'})
    $text="中文 &text=evil # /? + C++ %`nsecond line"
    $request=$translationSettings.Translations[0].Request($text)
    Assert-Launcher ($request.Value.Contains('text='+[Uri]::EscapeDataString($text)) -and -not ([Uri]$request.Value).Fragment) 'Translation encodes the entire text without injecting parameters or fragments.'
    foreach($template in @('https://example.com','file:///tmp/{query}','javascript:{query}','https://user:password@example.com/?q={query}','https://{query}.example.com/')) {
        $invalid=[TokcatLauncherTranslationProvider]@{Name='Test';UrlTemplate=$template}; $rejected=$false
        try { $invalid.Validate() } catch { $rejected=$true }
        Assert-Launcher $rejected ('Reject invalid translation template '+$template)
    }
    $alternative=$translationSettings.Translations[2]
    foreach($n in 1..12) { $translationSettings.Remember('tran hello',$null,'translation',$alternative.UrlTemplate,('translation:'+$alternative.Id)) }
    $providers=$translationSettings.RankedTranslations()
    Assert-Launcher ($providers[0].Name -eq 'Google 翻译' -and $providers[1].Name -eq 'Custom') 'The default remains first while frequent alternatives move up.'
    $translationSettings.DefaultTranslationId=$alternative.Id
    Assert-Launcher ($translationSettings.RankedTranslations()[0].Name -eq 'Custom') 'An explicitly chosen translation becomes the Return action.'
    $alternative.Enabled=$false
    Assert-Launcher ($translationSettings.RankedTranslations()[0].Name -eq 'Google 翻译') 'A disabled default falls back to an enabled translation.'
    $translationSettings.PreferredSearchKeyword='bing'
    $ranked=[TokcatLauncherRanking]::Build('unmatched fixture',$translationSettings,$emptyMatches,$emptyFiles,$true,$null)
    Assert-Launcher ($ranked[0].Value.StartsWith('https://www.bing.com/')) 'The configured fallback search engine is used.'
    $translationSettings.Websites[2].Enabled=$false
    Assert-Launcher ($translationSettings.DefaultSearch.Keyword -eq 'baidu') 'A disabled search engine falls back to Baidu.'
    $translationSettings.Websites.Clear()
    Assert-Launcher ([TokcatLauncherRanking]::Build('unmatched fixture',$translationSettings,$emptyMatches,$emptyFiles,$true,$null).Count -eq 0) 'No search is invented when all engines are removed.'
    $ranked=[TokcatLauncherRanking]::Build('tran hello',$translationSettings,$index.SearchMatches('chrome',200),$files,$true,$null)
    Assert-Launcher ($ranked.Count -eq 2 -and @($ranked | Where-Object Kind -ne 'translation').Count -eq 0) 'Translation mode excludes unrelated apps and files.'
    $reserved=[TokcatLauncherSettings]::new()
    $reserved.Commands.Add([TokcatLauncherShortcut]@{Keyword='TRAN';Value='Get-Date';Enabled=$true})
    $rejected=$false; try { $reserved.Validate() } catch { $rejected=$true }
    Assert-Launcher $rejected 'The tran keyword is reserved.'
    $exactApps=[TokcatLauncherApp[]]@([TokcatLauncherApp]@{Name='Editor';Target='exact.exe'},[TokcatLauncherApp]@{Name='Editor Pro';Target='popular.exe'})
    $exactIndex=[TokcatLauncherIndex]::new($exactApps); $exactSettings=[TokcatLauncherSettings]::new()
    foreach($n in 1..300) { $exactSettings.Remember('editor',$exactApps[1]) }
    Assert-Launcher ([TokcatLauncherRanking]::Build('editor',$exactSettings,$exactIndex.SearchMatches('editor',200),$emptyFiles,$true,$null)[0].App.Target -eq 'exact.exe') 'An exact name always ranks ahead of a popular prefix match.'
    $dictionaryPath=Join-Path $testRoot 'dictionary.json'
    $raw='mark | BrE mɑːk, AmE mɑrk | A. noun ① 记号▸ a tiny mark 小记号▸ leave a mark 留痕 ② 分数 B. transitive verb 标记'
    $entry=[TokcatDictionaryEntry]::new($raw)
    Assert-Launcher ($entry.Original -ceq $raw -and ($entry.Paragraphs.Style -join ',') -eq 'Pronunciation,Part,Sense,Example,Example,Sense,Part,Text') 'English dictionary sections preserve the original copy text.'
    $chinese=[TokcatDictionaryEntry]::new('工作 gōngzuò ①动 劳动。工作到深夜 ②名 任务。教学工作 | 研究工作')
    Assert-Launcher ($chinese.Paragraphs[0].Text -eq 'gōngzuò' -and $chinese.Paragraphs[1].Marker -eq '①动' -and $chinese.Paragraphs[2].Text -eq '任务。教学工作 | 研究工作') 'Keep pinyin, annotated senses and example separators.'
    $longEntry=[TokcatDictionaryEntry]::new('match 1 | BrE matʃ | noun ① 比赛 ⑳ 其他㉑ 末项▸ ⚽️')
    Assert-Launcher ($longEntry.Paragraphs[1].Text -eq 'noun' -and $longEntry.Paragraphs[4].Marker -eq '㉑') 'Unlettered noun and extended sense numbers.'
    foreach ($plain in @("Apple Inc.`nA company founded in 1976.`n`nSee also A. Smith.",'A. Smith 的著作 | 第一章 | 第二章','e.g. 1.5 km 2.0 km','普通文本。')) {
        $unknown=[TokcatDictionaryEntry]::new($plain)
        Assert-Launcher ($unknown.Paragraphs.Count -eq 1 -and $unknown.Paragraphs[0].Text -ceq $plain) 'Unfamiliar text and punctuation are unchanged.'
    }
    [IO.File]::WriteAllText($dictionaryPath,'{"hello":"你好；问候。","café":"咖啡馆。"}',[Text.Encoding]::UTF8)
    $dictionary=[TokcatLauncherDictionary]::new()
    Assert-Launcher ($dictionary.Lookup($dictionaryPath,'HELLO') -eq '你好；问候。') 'Local dictionary lookup is case insensitive.'
    Assert-Launcher ($null -eq $dictionary.Lookup($dictionaryPath,'hello world') -and $null -eq $dictionary.Lookup($dictionaryPath,'helloworld')) 'Dictionary lookup never returns only a prefix definition.'
    [IO.File]::WriteAllText($dictionaryPath,'{"hello":"updated definition"}',[Text.Encoding]::UTF8)
    Assert-Launcher ($dictionary.Lookup($dictionaryPath,'hello') -eq 'updated definition') 'Dictionary changes invalidate the cache.'
    $enhancedPath=Join-Path $testRoot 'enhanced.json'
    $enhancedSettings=[TokcatLauncherSettings]::new(); $enhancedSettings.Skin='cyber'; $enhancedSettings.AutoTextColor=$true
    $enhancedSettings.DictionaryPath=$dictionaryPath; $enhancedSettings.PreferredSearchKeyword='bing'
    $enhancedSettings.DefaultTranslationId=$enhancedSettings.Translations[1].Id; $enhancedSettings.Save($enhancedPath)
    $savedEnhanced=[TokcatLauncherSettings]::Load($enhancedPath)
    Assert-Launcher ($savedEnhanced.Skin -eq 'cyber' -and $savedEnhanced.AutoTextColor -and $savedEnhanced.DefaultSearch.Keyword -eq 'bing' -and $savedEnhanced.RankedTranslations()[0].Name -eq 'Bing 翻译') 'Skin, automatic colors, search and translation defaults survive restart.'
    $enhanced=[TokcatLauncherController]::new($enhancedPath,$palette,$false)
    try {
        $enhanced.Show(); $queryControl=$enhanced.Window.Query
        $enhanced.Window.Query.Text='tran hello'
        $deadline=[datetimeoffset]::UtcNow.AddSeconds(4)
        while (-not $enhanced.Window.DictionaryDefinition -and [datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 }
        Assert-Launcher ($enhanced.Window.DictionaryDefinition -eq 'updated definition') 'Debounced dictionary lookup appears in the real window.'
        $longText=$raw+(' ① 另一条释义▸ a longer example 例句' * 32)
        $enhanced.Window.SetDefinition($longText)
        $reader=$enhanced.Window.GetType().GetField('definition',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($enhanced.Window)
        Assert-Launcher ($reader.ReadOnly -and $reader.Height -ge 319*$enhanced.Window.LayoutScale -and $enhanced.Window.DictionaryDefinition -ceq $longText) 'Long definitions expand to a selectable 320-pixel reading area and retain the source.'
        $reader.Select($reader.TextLength-24,5); $reader.ScrollToCaret()
        $beforeScroll=$reader.GetCharIndexFromPosition([Drawing.Point]::Empty)
        $beforeSelection=$reader.SelectedText
        $enhanced.Window.Appearance.Configure('cyber',$true,'paris')
        Assert-Launcher ($beforeScroll -gt 0 -and $reader.GetCharIndexFromPosition([Drawing.Point]::Empty) -eq $beforeScroll -and $reader.SelectedText -ceq $beforeSelection) 'Changing palette preserves scroll and selection.'
        $enhanced.Window.Appearance.Configure('cyber',$true)
        $enhanced.ShowWebTranslations()
        Assert-Launcher ($null -eq $enhanced.Window.DictionaryDefinition -and $enhanced.Window.Results.Items[0].Title -eq 'Bing 翻译') 'The definition can switch to the configured web translations.'
        $enhanced.Window.Query.Text='tran café'; $enhanced.Window.Query.Text='sqrt(9)+2^3'
        $deadline=[datetimeoffset]::UtcNow.AddMilliseconds(350)
        while ([datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 10 }
        Assert-Launcher ($enhanced.Window.Results.Items[0].Kind -eq 'calculation' -and -not $enhanced.Window.DictionaryDefinition) 'A stale dictionary response cannot replace a newer calculation.'
        $anchor=$enhanced.Window.Location
        $enhanced.Window.Appearance.Configure('classic',$false)
        Assert-Launcher ($enhanced.Window.Query -eq $queryControl -and $enhanced.Window.Query.Text -eq 'sqrt(9)+2^3' -and $enhanced.Window.Location -eq $anchor) 'Changing skins preserves the native input, current query and position.'
        $enhanced.Window.Appearance.Configure('cyber',$true)
        $enhanced.Window.Appearance.UpdateBrightness(0.8)
        Assert-Launcher $enhanced.Window.Appearance.IsLight 'Bright backgrounds use dark text.'
        $enhanced.Window.Appearance.UpdateBrightness(0.18)
        Assert-Launcher $enhanced.Window.Appearance.IsLight 'Brightness hysteresis avoids flicker.'
        $enhanced.Window.Appearance.UpdateBrightness(0.05)
        Assert-Launcher (-not $enhanced.Window.Appearance.IsLight) 'Dark backgrounds use light text.'
        $inputPanel=$enhanced.Window.Query.Parent
        Assert-Launcher ([Math]::Abs(($inputPanel.Height-$queryControl.Height)/2-$queryControl.Top) -le 1) 'Native text and placeholder are vertically centered.'
    } finally { $enhanced.Dispose() }
    $settingsCopy=$savedEnhanced.Copy()
    $settingsDialog=[TokcatLauncherSettingsWindow]::new($settingsCopy,$palette)
    try {
        $settingsDialog.Show(); [Windows.Forms.Application]::DoEvents()
        $grid=$settingsDialog.GetType().GetField('translations',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($settingsDialog)
        $grid.Rows[0].Cells[0].Value=$true
        $grid.Rows[0].Cells[2].Value='Edited Google'
        $read=$settingsDialog.GetType().GetMethod('ReadTranslations',[Reflection.BindingFlags]'Instance,NonPublic')
        $settingsCopy.Translations=$read.Invoke($settingsDialog,$null)
        $settingsCopy.Validate()
        Assert-Launcher ($settingsCopy.DefaultTranslationId -eq $savedEnhanced.Translations[0].Id -and $settingsCopy.Translations[0].Id -eq $savedEnhanced.Translations[0].Id -and $settingsCopy.Translations[0].Name -eq 'Edited Google') 'Editing a translation and changing its default retain the stable usage identity.'
        Assert-Launcher ($savedEnhanced.Translations[0].Name -eq 'Google 翻译' -and $savedEnhanced.DefaultTranslationId -eq $savedEnhanced.Translations[1].Id) 'Editing the settings copy leaves the original untouched until Save.'
    } finally { $settingsDialog.Dispose() }

    $pageController=[TokcatLauncherController]::new((Join-Path $testRoot 'inline-page.json'),$palette,$false)
    $pageHost=[Windows.Forms.Form]::new(); $pageHost.ClientSize=[Drawing.Size]::new(900,650)
    $page=$pageController.CreateSettingsPage(); $pageHost.Controls.Add($page)
    try {
        $pageHost.Show(); [Windows.Forms.Application]::DoEvents()
        Assert-Launcher ($page.Editor.Visible -and $page.Preview.Launcher.Visible -and -not $pageController.Window.Visible) 'The embedded settings page shows a native preview without opening the real launcher.'
        $skinControl=$page.Editor.GetType().GetField('skin',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($page.Editor)
        $previewInput=$page.Preview.Launcher.Query
        $films=[TokcatLauncherFilm]::All
        Assert-Launcher (($films.Id -join ',') -ceq 'tokyo,california,hongKong,paris,arrakis,seoul,nordic,rome,ocean,silver') 'Film IDs and order match macOS.'
        foreach ($film in $films) {
            $swatch=$page.Editor.Controls.Find($film.Id,$true)[0]
            $swatch.PerformClick()
            Assert-Launcher ($swatch.Checked -and $page.Preview.Launcher.Appearance.Film.Id -ceq $film.Id) ('Classic palette preview: '+$film.Name)
        }
        $page.Editor.Controls.Find('tokyo',$true)[0].PerformClick()
        Assert-LauncherBackdrop $page.Preview.Launcher $previewInput 'Classic gradient'
        $skinControl.SelectedIndex=1
        Assert-Launcher ($page.Preview.Launcher.Appearance.Film.Id -eq 'tokyo') 'Classic and cyber share the list palette.'
        [Windows.Forms.Application]::DoEvents()
        Assert-Launcher ($page.Preview.Launcher.Appearance.IsCyber -and $page.Preview.Launcher.Query -eq $previewInput) 'Changing skin updates the embedded native preview immediately.'
        $page.Sample.SelectedIndex=3
        Assert-Launcher ($page.Preview.Launcher.Results.Items[0].Value -eq '11') 'Preview samples use the real launcher result renderer.'
        $page.Preview.Launcher.Query.Select(0,0)
        Assert-LauncherBackdrop $page.Preview.Launcher $page.Preview.Launcher.Query 'Read-only preview text'
        Assert-Launcher ($page.Preview.Launcher.Query.Right -le $page.Preview.Launcher.Query.Parent.ClientSize.Width) 'The native editor remains inside the input row.'
        foreach($light in @($true,$false)) {
            $page.PreviewBackground.SelectedIndex=if($light){0}else{1}
            $page.Preview.Launcher.Query.ReadOnly=$false
            $page.Preview.Launcher.Query.Text='English 中文'
            $page.Preview.Launcher.Query.Select(0,0)
            [Windows.Forms.Application]::DoEvents()
            Assert-LauncherBackdrop $page.Preview.Launcher $page.Preview.Launcher.Query 'Editable English and Chinese text'
            $page.Preview.Launcher.Query.Clear()
            [Windows.Forms.Application]::DoEvents()
            Assert-LauncherBackdrop $page.Preview.Launcher $page.Preview.Launcher.Query 'Cleared text'
            $placeholder=$page.Preview.Launcher.GetType().GetField('placeholder',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($page.Preview.Launcher)
            Assert-Launcher ($placeholder.BackColor -eq [Drawing.Color]::Transparent) 'The cyber placeholder has no solid fill.'
        }
        $page.Preview.Launcher.Query.ReadOnly=$true
        $page.Editor.CancelSettings.PerformClick(); [Windows.Forms.Application]::DoEvents()
        Assert-Launcher (-not $page.Preview.Launcher.Appearance.IsCyber -and $null -eq $page.Preview.Launcher.Appearance.Film) 'Cancel restores the saved skin and palette.'
        $skinControl=$page.Editor.GetType().GetField('skin',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($page.Editor)
        $page.Editor.Controls.Find('paris',$true)[0].PerformClick()
        $skinControl.SelectedIndex=2
        Assert-Launcher ($null -eq $page.Preview.Launcher.Appearance.Film) 'The wheel starts with its own palette.'
        $page.Editor.Controls.Find('ocean',$true)[0].PerformClick()
        $page.Editor.Controls.Find('resetPalette',$true)[0].PerformClick()
        Assert-Launcher ($null -eq $page.Preview.Launcher.Appearance.Film -and $page.Editor.Settings.LauncherPalette -eq 'paris') 'Reset affects only the active palette.'
        $page.Editor.Controls.Find('arrakis',$true)[0].PerformClick()
        $skinControl.SelectedIndex=1
        Assert-Launcher ($page.Editor.Controls.Find('paris',$true)[0].Checked -and $null -eq $pageController.Window.Appearance.Film) 'Draft picks survive skin switches without changing the live window.'
        $page.OpenLauncher.PerformClick()
        Assert-Launcher $pageController.Window.Visible 'The page provides a separate action to try the real launcher.'
        $pageController.Window.Query.Text='setup'
        $pageController.SubmitSelection()
        [Windows.Forms.Application]::DoEvents()
        $page.Editor.Tabs.SelectedIndex=1
        $commandGrid=$page.Editor.GetType().GetField('commands',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($page.Editor)
        $returnToggle=$page.Editor.Controls.Find('ReturnConfirmsCommands',$true)[0]
        Assert-Launcher $returnToggle.Checked 'The command tab initially confirms with Return.'
        $returnToggle.Checked=$false
        [void]$commandGrid.Rows.Add($true,'clock','查看时间','Get-Date',$true)
        $page.Editor.SaveSettings.PerformClick(); [Windows.Forms.Application]::DoEvents()
        $inlineSaved=[TokcatLauncherSettings]::Load((Join-Path $testRoot 'inline-page.json'))
        Assert-Launcher ($inlineSaved.Commands[0].ConfirmBeforeRunning -and [TokcatLauncherController]::CommandDefaultButton($inlineSaved) -eq 'Button2') 'Confirmation and Return-to-cancel persist after saving.'
        Assert-Launcher ($inlineSaved.LauncherPalette -eq 'paris' -and $inlineSaved.RadialPalette -eq 'arrakis' -and $pageController.Window.Appearance.Film.Id -eq 'paris') 'Saving persists both palettes and applies the active one.'
        Assert-Launcher ($inlineSaved.Skin -eq 'cyber' -and $inlineSaved.History[0].Text -eq 'setup') 'Saving embedded settings applies the skin and retains usage recorded while the page was open.'
        Assert-Launcher ($pageHost.Visible -and $page.Editor.Visible) 'Saving keeps the embedded settings page open.'
    } finally { $pageHost.Dispose(); $pageController.Dispose() }

    # Exercise the documented Unicode IPC reply layout, including malformed offsets.
    $names=@('论文.txt','项目','C:'); $paths=@('D:\测试','D:\测试','')
    $stream=New-Object IO.MemoryStream; $writer=New-Object IO.BinaryWriter($stream)
    try {
        foreach($value in @(2,1,3,2,1,3,0)) { $writer.Write([uint32]$value) }
        $stringOffset=28+3*12
        foreach($i in 0..2) {
            $nameBytes=[Text.Encoding]::Unicode.GetBytes($names[$i]+[char]0)
            $pathBytes=[Text.Encoding]::Unicode.GetBytes($paths[$i]+[char]0)
            $flags=@(0,1,2)[$i]
            $writer.Write([uint32]$flags); $writer.Write([uint32]$stringOffset); $writer.Write([uint32]($stringOffset+$nameBytes.Length))
            $stringOffset+=$nameBytes.Length+$pathBytes.Length
        }
        foreach($i in 0..2) {
            $writer.Write([Text.Encoding]::Unicode.GetBytes($names[$i]+[char]0))
            $writer.Write([Text.Encoding]::Unicode.GetBytes($paths[$i]+[char]0))
        }
        $payload=$stream.ToArray()
    } finally { $writer.Dispose(); $stream.Dispose() }
    $parsed=[TokcatEverythingSearch]::ParseReply($payload)
    Assert-Launcher ($parsed.Count -eq 3 -and $parsed[0].FullPath -eq 'D:\测试\论文.txt' -and $parsed[1].IsFolder -and $parsed[2].FullPath -eq 'C:\') 'Unicode file, folder and drive paths decode correctly.'
    foreach($invalid in @('short','count','offset','unaligned','unterminated')) {
        $bad=[byte[]]$payload.Clone()
        switch($invalid) {
            short { $bad=[byte[]]@(0,0) }
            count { [BitConverter]::GetBytes([uint32]129).CopyTo($bad,20) }
            offset { [BitConverter]::GetBytes([uint32]0).CopyTo($bad,32) }
            unaligned { [BitConverter]::GetBytes([uint32]65).CopyTo($bad,32) }
            unterminated { $bad=$bad[0..($bad.Length-2)] }
        }
        $rejected=$false
        try { [void][TokcatEverythingSearch]::ParseReply($bad) } catch { $rejected=$true }
        Assert-Launcher $rejected ('Malformed Everything reply is rejected '+$invalid)
    }
    $provider=[TokcatEverythingSearch]::new(); $reply=@{Value=$null}
    $provider.add_Completed({param($sender,$result) $reply.Value=$result}.GetNewClosure())
    try {
        $provider.Query([string][char]0)
        Assert-Launcher ($reply.Value.Error -and $reply.Value.Files.Count -eq 0) 'Invalid IPC queries report a controlled error.'
        $reply.Value=$null
        if ([TokcatEverythingSearch]::IsRunning) {
            $provider.Query('"'+$EverythingTestPath+'"')
            $deadline=[datetimeoffset]::UtcNow.AddSeconds(6)
            while ($null -eq $reply.Value -and [datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 10 }
            Assert-Launcher ($null -ne $reply.Value -and -not $reply.Value.Error) ('Live Everything query failed '+$reply.Value.Error)
            if ($RequireEverything) {
                Assert-Launcher (@($reply.Value.Files | Where-Object FullPath -eq $EverythingTestPath).Count -gt 0) 'Live IPC finds the specified indexed test file.'
            }
            $reply.Value=$null; $provider.Query('tokcat'); $provider.Cancel()
            $deadline=[datetimeoffset]::UtcNow.AddMilliseconds(300)
            while ([datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 10 }
            Assert-Launcher ($null -eq $reply.Value) 'Cancelled IPC replies are ignored.'
            Write-Output 'Live Everything IPC checks passed.'
        } else {
            Assert-Launcher (-not $RequireEverything) 'Everything must be running for the required live IPC check.'
            $provider.Query('tokcat')
            Assert-Launcher ($reply.Value.Error) 'Missing Everything produces a readable status.'
            Write-Output 'Everything client unavailable. Live IPC checks skipped.'
        }
    } finally { $provider.Dispose() }

    $path=Join-Path $testRoot 'launcher.json'
    $settings.Save($path)
    foreach($number in 1..55) { $settings.Remember(('query-'+$number),$null) }
    $settings.Remember('query-55',$null); $settings.Save($path)
    $loaded=[TokcatLauncherSettings]::Load($path)
    Assert-Launcher ($loaded.History.Count -eq 50 -and $loaded.History[0].Text -eq 'query-55') 'History is deduplicated, bounded and persisted.'
    $loaded.Commands.Add([TokcatLauncherShortcut]@{Keyword='setup';Name='conflict';Value='Get-Date';Enabled=$true})
    $rejected=$false
    try { $loaded.Validate() } catch { $rejected=$true }
    Assert-Launcher $rejected 'Custom keywords cannot shadow setup.'
    Assert-Launcher ([TokcatLauncherSettings]::Load($path).Commands.Count -eq 0) 'Rejected edits preserve the saved configuration.'
    $invalidPath=Join-Path $testRoot 'future.json'; $future='{"Version":99}'
    [IO.File]::WriteAllText($invalidPath,$future)
    $futureController=[TokcatLauncherController]::new($invalidPath,$palette,$false)
    $futureController.Dispose()
    Assert-Launcher ([IO.File]::ReadAllText($invalidPath) -eq $future) 'Unsupported settings are not overwritten.'

    $uiPath=Join-Path $testRoot 'ui.json'
    $controller=[TokcatLauncherController]::new($uiPath,$palette,$false)
    try {
        Assert-Launcher ($controller.IsIndexing -and -not $controller.Window.Visible) 'Application indexing begins in the background before the launcher is opened.'
        $refreshField=$controller.GetType().GetField('catalogRefresh',[Reflection.BindingFlags]'Instance,NonPublic')
        $refreshTimer=$refreshField.GetValue($controller)
        Assert-Launcher ($refreshTimer.Enabled -and $refreshTimer.Interval -eq 10800000) 'The catalog refresh timer runs every three hours independently of opening the launcher.'
        $deadline=[datetimeoffset]::UtcNow.AddSeconds(30)
        while ($controller.IsIndexing -and [datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 }
        Assert-Launcher (-not $controller.IsIndexing) 'The background application index must finish.'
        $controller.Show(); [Windows.Forms.Application]::DoEvents()
        Assert-Launcher ($controller.Window.Visible -and $controller.Window.Results.Items.Count -eq 0) 'Opening the launcher starts with an empty input.'
        $createParams=$controller.Window.GetType().GetProperty('CreateParams',[Reflection.BindingFlags]'Instance,NonPublic').GetValue($controller.Window)
        Assert-Launcher (($createParams.ExStyle -band 0x02000000) -ne 0) 'The launcher composites its child controls in one paint.'
        Assert-Launcher (-not $controller.Window.Hint.Visible -and $controller.Window.Hint.Height -eq 0) 'The launcher footer stays hidden without reserving vertical space.'
        $emptyLauncherHeight=$controller.Window.ClientSize.Height
        $catalog=[TokcatLauncherCatalog]::Scan()
        $icons=[TokcatLauncherIcons]::new()
        $iconCanvas=[Drawing.Bitmap]::new(64,64)
        $iconGraphics=[Drawing.Graphics]::FromImage($iconCanvas)
        try {
            $iconExecutable=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $iconApp=[TokcatLauncherApp]@{Name='Icon fixture';Target=$iconExecutable}
            Assert-Launcher (Wait-LauncherIcon $icons $iconApp $iconGraphics) 'Desktop application icons load asynchronously through the Windows shell.'
            $shortcutPath=Join-Path $testRoot 'icon fixture.lnk'
            $shell=New-Object -ComObject WScript.Shell
            $shortcut=$null
            try {
                $shortcut=$shell.CreateShortcut($shortcutPath)
                $shortcut.TargetPath=$iconExecutable
                $shortcut.IconLocation=(Join-Path $env:WINDIR 'System32\shell32.dll')+',44'
                $shortcut.Save()
            } finally {
                if($shortcut) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
            }
            $iconApp=[TokcatLauncherApp]@{Name='Shortcut fixture';Target=$shortcutPath}
            Assert-Launcher (Wait-LauncherIcon $icons $iconApp $iconGraphics) 'Shortcuts resolve their configured icon.'
            $packaged=@($catalog | Where-Object { $_.Packaged -and $_.Target -like '*!*' })
            if($packaged.Count -gt 0) {
                Assert-Launcher (Wait-LauncherIcon $icons $packaged[0] $iconGraphics) 'Packaged applications resolve icons from AppsFolder.'
            }
            $missing=[TokcatLauncherApp]@{Name='Missing';Target=(Join-Path $testRoot 'missing.exe')}
            $iconGraphics.Clear([Drawing.Color]::Transparent)
            Assert-Launcher (-not $icons.Draw($iconGraphics,$missing,[Drawing.Rectangle]::new(0,0,32,32))) 'Missing icons draw a fallback while loading.'
            $painted=$false
            foreach($x in 0..31) {
                foreach($y in 0..31) { if($iconCanvas.GetPixel($x,$y).A -gt 0) { $painted=$true; break } }
                if($painted) { break }
            }
            Assert-Launcher $painted 'The fallback icon is visible.'
        } finally { $iconGraphics.Dispose(); $iconCanvas.Dispose(); $icons.Dispose() }
        $controller.Window.Hide()
        $previousCount=$controller.IndexedApplicationCount
        $timerTick=$refreshTimer.GetType().GetMethod('OnTick',[Reflection.BindingFlags]'Instance,NonPublic')
        [void]$timerTick.Invoke($refreshTimer,[object[]]@([EventArgs]::Empty))
        Assert-Launcher ($controller.IsIndexing -and $controller.IndexedApplicationCount -eq $previousCount) 'Scheduled refresh preserves the existing index while scanning in the background.'
        $deadline=[datetimeoffset]::UtcNow.AddSeconds(30)
        while ($controller.IsIndexing -and [datetimeoffset]::UtcNow -lt $deadline) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 }
        Assert-Launcher (-not $controller.IsIndexing -and -not $controller.Window.Visible) 'Scheduled refresh finishes while the launcher remains closed.'
        $controller.Show()
        Assert-Launcher (-not $controller.IsIndexing) 'Reopening uses the existing index without triggering a new scan.'
        if ($catalog.Count -gt 0) {
            Assert-Launcher ($controller.IndexedApplicationCount -gt 0) 'The real launcher must publish its background application index.'
            $sample=$catalog[0].Name
            $controller.Window.Query.Text=$sample
            Assert-Launcher ($controller.Window.Results.Items.Count -gt 0) 'Typing an indexed application name must show a result in the real launcher window.'
        }
        $controller.SetTasks([TokcatLauncherTask[]]@(
            @{Key='c'; Title='older'; Model='gpt-5'; Project='C:\demo'},
            @{Key='b'; Title='busy'; Active=$true; Project='C:\demo'},
            @{Key='a'; Title='waiting'; Pending=$true; Project='C:\demo'}
        ))
        foreach ($skin in @('classic','cyber','radial')) {
            $controller.Window.Appearance.Configure($skin,$false)
            $controller.Window.Query.Text='Task   DEMO'
            Assert-Launcher ((@($controller.Window.Results.Items).Value -join ',') -eq 'a,b,c') 'Task search prioritizes attention, then live tasks.'
            $controller.Window.Query.Text='任务 gpt-5'
            Assert-Launcher ($controller.Window.SubmissionResult.Value -eq 'c') 'Task search includes models.'
            $controller.Window.Query.Text='待处理'
            Assert-Launcher ($controller.Window.Results.Items.Count -eq 1 -and $controller.Window.SubmissionResult.Value -eq 'a') 'Pending filters other tasks.'
            $controller.Window.Query.Text='任务 unmatched-private-text'
            Assert-Launcher ($controller.Window.Results.Items.Count -eq 0 -and $controller.Window.RadialSearchResults.Length -eq 0) 'Private queries have no web fallback.'
            $controller.Window.Query.Text='任务 demo'
            $controller.SubmitSelection()
            $controller.Show()
            Assert-Launcher ($controller.Window.Results.Items.Count -eq 0) 'Task searches never enter history.'
        }
        Assert-Launcher ($null -eq [TokcatLauncherTask]::Search('taskmgr',[TokcatLauncherTask[]]@())) 'A program name is not a task query.'
        $fixture=Join-Path $testRoot '定位 测试 #1.txt'
        [IO.File]::WriteAllText($fixture,'fixture')
        $fileStart=[TokcatLauncherController].GetMethod('FileStartInfo',[Reflection.BindingFlags]'NonPublic,Static')
        foreach ($skin in @('classic','cyber','radial')) {
            $controller.Window.Appearance.Configure($skin,$false)
            $controller.Window.Query.Text='"'+$fixture+'"'
            $rows=$controller.Window.Results.Items
            Assert-Launcher ($rows.Count -eq 2 -and $controller.Window.SubmissionResult.Kind -eq 'showPath' -and $rows[1].Kind -eq 'file-open') ('Direct path action order in '+$skin)
            $reveal=$fileStart.Invoke($null,@($controller.Window.SubmissionResult.Value,$true))
            Assert-Launcher ([IO.Path]::GetFileName($reveal.FileName) -eq 'explorer.exe' -and $reveal.Arguments -ceq ('/select,"'+$fixture+'"')) 'Enter selects the exact file in Explorer.'
            $controller.Window.Results.SelectedIndex=1
            $open=$fileStart.Invoke($null,@($controller.Window.SubmissionResult.Value,$false))
            Assert-Launcher ($open.FileName -ceq $fixture -and $open.UseShellExecute -and -not $open.Arguments) 'The second choice uses the file association.'
            $controller.Window.Query.Text=$testRoot
            Assert-Launcher ($rows.Count -eq 1 -and $controller.Window.SubmissionResult.Kind -eq 'showPath') 'A directory has one reveal action.'
            $folder=$fileStart.Invoke($null,@($controller.Window.SubmissionResult.Value,$true))
            Assert-Launcher ($folder.FileName -ceq $testRoot) 'Enter opens a directory itself.'
            $controller.Window.Query.Text=Join-Path $testRoot 'missing.txt'
            $controller.SubmitSelection()
            Assert-Launcher ($controller.Window.Visible -and $controller.Window.Hint.Text.Contains('找不到')) 'A missing path leaves the launcher open with an error.'
        }
        $controller.Window.Appearance.Configure('classic',$false)
        Assert-Launcher ([TokcatLauncherResolver]::FilePath(([uri]$fixture).AbsoluteUri) -ceq $fixture) 'A file URI resolves to its Windows path.'
        Assert-Launcher ([TokcatLauncherResolver]::FilePath('~\Desktop') -eq (Join-Path $env:USERPROFILE 'Desktop')) 'Home paths use the Windows profile.'
        Assert-Launcher ([TokcatLauncherResolver]::FilePath('\\server\share\file.txt') -ceq '\\server\share\file.txt') 'UNC path recognition does not require network access.'
        Assert-Launcher ($null -eq [TokcatLauncherResolver]::FilePath('C:\fixture\*.txt')) 'Wildcard input stays available to Everything.'
        if ($RequireEverything) {
            $controller.Window.Query.Text='file:"'+$EverythingTestPath+'"'
            $deadline=[datetimeoffset]::UtcNow.AddSeconds(6)
            do {
                [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 10
                $matchedFiles=@($controller.Window.Results.Items | Where-Object { $_.Kind -eq 'file' -and $_.Value -eq $EverythingTestPath })
            } while ($matchedFiles.Count -eq 0 -and [datetimeoffset]::UtcNow -lt $deadline)
            Assert-Launcher ($matchedFiles.Count -eq 1) 'An Everything filter publishes an indexed file result through the real launcher window.'
        }
        $controller.Window.Query.Text='sqrt(9)+2^3'
        $row=$controller.Window.Results.Items[0]
        Assert-Launcher ($row.Kind -eq 'calculation' -and $row.Value -eq '11') 'Typing calculates through the actual window event.'
        $controller.Window.Query.Text='> Write-Output "a & b"'
        $row=$controller.Window.Results.Items[0]
        Assert-Launcher ($row.Kind -eq 'terminal' -and $row.Value -eq 'Write-Output "a & b"') 'Terminal input keeps exact literal command text.'
        $controller.Window.Query.Text='example.com'
        Assert-Launcher ($controller.Window.Results.Items[0].Kind -eq 'website') 'Website input creates a website action.'
        $controller.Window.Query.Text='baidu'
        $controller.SubmitSelection()
        Assert-Launcher ($controller.Window.Query.Text -eq 'baidu ' -and $controller.Window.Visible) 'Submitting an incomplete search keyword fills the input.'
        $controller.Window.Query.Text='selection fixture'
        $firstRow=[TokcatLauncherResult]@{Title='first';Key='first'}
        $secondRow=[TokcatLauncherResult]@{Title='second';Key='second'}
        $controller.Window.SetResults([TokcatLauncherResult[]]@($firstRow,$secondRow),'fixture')
        $controller.Window.Results.SelectedIndex=1
        $controller.Window.SetResults([TokcatLauncherResult[]]@($secondRow,$firstRow),'fixture refresh')
        Assert-Launcher ($controller.Window.Results.SelectedItem.Key -eq 'second') 'Asynchronous results preserve the selected action.'
        Assert-Launcher ($controller.Window.Hint.Visible -and $controller.Window.ClientSize.Height -eq $emptyLauncherHeight+2*$controller.Window.Results.ItemHeight+$controller.Window.Hint.Height) 'Compact results include one footer with no unused gap.'
        $controller.Window.Query.Text='setup'
        $opened=@{Value=$false}; $controller.Add_OpenSettings({$opened.Value=$true}.GetNewClosure())
        $controller.SubmitSelection()
        Assert-Launcher ($opened.Value -and -not $controller.Window.Visible) 'Submitting setup closes the launcher and opens the settings callback.'
        Assert-Launcher ([TokcatLauncherSettings]::Load($uiPath).History[0].Text -eq 'setup') 'Successful actions persist in launcher history.'
        $controller.Show()
        Assert-Launcher ($controller.Window.Query.TextLength -eq 0 -and $controller.Window.Results.Items[0].Kind -eq 'settings') 'Reopening with empty input shows actionable history.'
        $controller.SubmitSelection()
        $saved=[TokcatLauncherSettings]::Load($uiPath)
        Assert-Launcher ($saved.History.Count -eq 1 -and $saved.Usage[0].Count -eq 2) 'Choosing history increments usage without duplicating the same input.'
    } finally { $controller.Dispose() }

    $fileFolder=Join-Path $testRoot 'Path with spaces'
    [void][IO.Directory]::CreateDirectory($fileFolder)
    $fileName='测 试, #100%20.txt'
    $filePath=Join-Path $fileFolder $fileName
    [IO.File]::WriteAllText($filePath,'path action fixture')
    $fileUrl=([uri]$fileFolder).AbsoluteUri.TrimEnd('/') + '/' + [uri]::EscapeDataString($fileName)
    $localhostUrl=$fileUrl.Replace('file:///','file://localhost/')
    $missingPath=Join-Path $fileFolder 'missing.txt'
    Assert-Launcher ([TokcatLauncherResolver]::FilePath($localhostUrl) -ceq $filePath) 'A localhost file URL decodes the path exactly once.'
    Assert-Launcher ([TokcatLauncherResolver]::FilePath('~') -eq [Environment]::GetFolderPath('UserProfile')) 'The home shortcut expands to the user profile.'
    Assert-Launcher ([TokcatLauncherResolver]::FilePath('file://server/share/document.txt') -eq '\\server\share\document.txt') 'A Windows file URL can name a UNC path.'
    foreach ($search in @('C:relative.txt','C:\fixture\*.txt','file:"C:\fixture\document.txt"','https://example.org')) {
        Assert-Launcher ($null -eq [TokcatLauncherResolver]::FilePath($search)) ('Non-path queries keep their existing behavior: '+$search)
    }
    foreach ($skin in @('classic','cyber','radial')) {
        $fileSettingsPath=Join-Path $testRoot ('path-'+$skin+'.json')
        $fileSettings=[TokcatLauncherSettings]::new()
        $fileSettings.Skin=$skin
        $fileSettings.Save($fileSettingsPath)
        $fileCalls=[Collections.Generic.List[object]]::new()
        $fileAction=[Action[Diagnostics.ProcessStartInfo]]{ param($start) $fileCalls.Add($start) }
        $fileController=[TokcatLauncherController]::new($fileSettingsPath,$palette,$false,$fileAction)
        try {
            $fileWindow=$fileController.Window
            $keyDown=$fileWindow.GetType().GetMethod('QueryKeyDown',[Reflection.BindingFlags]'Instance,NonPublic')
            $fileController.Show()
            $fileWindow.Query.Text='"'+$filePath+'"'
            $actions=@($fileWindow.Results.Items)
            Assert-Launcher (($actions.Kind -join ',') -eq 'showPath,file-open' -and
                $actions[0].Value -ceq $filePath -and $fileWindow.SubmissionResult.Kind -eq 'showPath') "$skin defaults to revealing a quoted path and only offers file actions."
            [void]$keyDown.Invoke($fileWindow,[object[]]@($fileWindow.Query,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Enter)))
            Assert-Launcher ($fileCalls.Count -eq 1 -and $fileCalls[0].Arguments -ceq ('/select,"'+$filePath+'"') -and
                -not $fileWindow.Visible) "$skin Return reveals the original file."

            $fileController.Show()
            $fileWindow.Query.Text=$fileUrl
            Assert-Launcher ($fileWindow.Results.Items[1].Value -ceq $filePath) "$skin recognizes a file URL with spaces, Chinese text, # and percent escapes."
            if ($skin -eq 'radial') {
                $fileWindow.Radial.PerformAccessibleItem($fileWindow.Results.Items[1].Key)
            } else {
                [void]$keyDown.Invoke($fileWindow,[object[]]@($fileWindow.Query,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Down)))
                [void]$keyDown.Invoke($fileWindow,[object[]]@($fileWindow.Query,[Windows.Forms.KeyEventArgs]::new([Windows.Forms.Keys]::Enter)))
            }
            Assert-Launcher ($fileCalls.Count -eq 2 -and $fileCalls[1].FileName -ceq $filePath -and -not $fileCalls[1].Arguments -and
                -not $fileWindow.Visible) "$skin can explicitly open the file in its default app."

            $fileController.Show()
            $fileWindow.Query.Text="'"+$fileFolder+"'"
            Assert-Launcher ($fileWindow.Results.Items.Count -eq 1 -and $fileWindow.SubmissionResult.Kind -eq 'showPath') "$skin offers a single action for a folder."
            $fileController.SubmitSelection()
            Assert-Launcher ($fileCalls.Count -eq 3 -and $fileCalls[2].FileName -ceq $fileFolder -and -not $fileCalls[2].Arguments) "$skin opens the folder itself."
            $fileController.Show()
            $fileWindow.Query.Text=$missingPath
            $fileController.SubmitSelection()
            $savedFiles=[TokcatLauncherSettings]::Load($fileSettingsPath)
            Assert-Launcher ($fileCalls.Count -eq 3 -and $fileWindow.Visible -and $fileWindow.RadialError -and
                $savedFiles.History.Count -eq 3 -and $savedFiles.History[1].Text -ceq $fileUrl -and
                $savedFiles.History[1].Kind -eq 'showPath') "$skin reports a missing target and only remembers successful paths."
        } finally { $fileController.Dispose() }
    }

    $positionPath=Join-Path $testRoot 'position.json'
    $positionController=[TokcatLauncherController]::new($positionPath,$palette,$false)
    $resizeEnd=[Windows.Forms.Form].GetMethod('OnResizeEnd',[Reflection.BindingFlags]'Instance,NonPublic')
    try {
        $positionController.Show()
        $bounds=[Windows.Forms.Screen]::FromControl($positionController.Window).WorkingArea
        $anchor=[TokcatLauncherWindow]::Constrain([Drawing.Point]::new($bounds.Left+40,$bounds.Top+40),$positionController.Window.Size)
        $positionController.Window.Location=$anchor
        [void]$resizeEnd.Invoke($positionController.Window,[object[]]@([EventArgs]::Empty))
        $savedPosition=[TokcatLauncherSettings]::Load($positionPath)
        Assert-Launcher ($savedPosition.X -eq $anchor.X -and $savedPosition.Y -eq $anchor.Y) 'Finishing a drag saves the position immediately.'
        $positionController.Window.Hide(); $positionController.Show()
        Assert-Launcher ($positionController.Window.Location -eq $anchor) 'Reopening restores the previous drag position.'
        $bottomAnchor=[Drawing.Point]::new($anchor.X,$bounds.Bottom-$positionController.Window.Height)
        $positionController.Window.Location=$bottomAnchor
        [void]$resizeEnd.Invoke($positionController.Window,[object[]]@([EventArgs]::Empty))
        $rows=[TokcatLauncherResult[]]@(1..7 | ForEach-Object { [TokcatLauncherResult]@{Title=('result '+$_);Kind='fill';Key=('result:'+$_)} })
        $positionController.Window.SetResults($rows,'fixture')
        Assert-Launcher ($positionController.Window.Top -lt $bottomAnchor.Y) 'Expanded results stay within the working area.'
        $savedPosition=[TokcatLauncherSettings]::Load($positionPath)
        Assert-Launcher ($savedPosition.X -eq $bottomAnchor.X -and $savedPosition.Y -eq $bottomAnchor.Y) 'Automatic result layout preserves the saved drag anchor.'
        $positionController.Window.Hide(); $positionController.Show()
        Assert-Launcher ($positionController.Window.Location -eq $bottomAnchor) 'Reopening after a result resize returns to the saved anchor.'
    } finally { $positionController.Dispose() }
    $restarted=[TokcatLauncherController]::new($positionPath,$palette,$false)
    try {
        $restarted.Show()
        Assert-Launcher ($restarted.Window.Location -eq $bottomAnchor) 'A new launcher instance restores the persisted position.'
    } finally { $restarted.Dispose() }

    $startup=[TokcatLauncherController]::new($uiPath,$palette,$false)
    $shown=@{Rows=-1;InputReady=$false;IconReady=$false}
    $startup.Window.add_Shown({
        $shown.Rows=$startup.Window.Results.Items.Count
        $shown.InputReady=$startup.Window.Query.IsHandleCreated
        $inputPanel=$startup.Window.Query.Parent
        $searchIcon=@($inputPanel.Controls | Where-Object Name -eq 'SearchIcon')[0]
        $shown.IconReady=$searchIcon.IsHandleCreated -and $searchIcon.Visible
    }.GetNewClosure())
    try {
        $startup.Show()
        [Windows.Forms.Application]::DoEvents()
        Assert-Launcher ($shown.Rows -gt 0 -and $shown.InputReady -and $shown.IconReady) 'The first shown frame has its history, input and magnifier prepared together.'
    } finally { $startup.Dispose() }

    # Exercise native registration and disposal without taking the user's shortcut.
    $hotkeyPath=Join-Path $testRoot 'hotkey.json'; $hotkeySettings=New-Object TokcatLauncherSettings
    $hotkeySettings.Modifiers=7; $hotkeySettings.Key=134; $hotkeySettings.Save($hotkeyPath)
    $first=[TokcatLauncherController]::new($hotkeyPath,$palette,$true)
    try {
        Assert-Launcher ($first.Status.StartsWith('按 ')) 'An unused global shortcut registers.'
        $second=[TokcatLauncherController]::new($hotkeyPath,$palette,$true)
        try { Assert-Launcher ($second.Status.Contains('占用')) 'A shortcut conflict is reported.' } finally { $second.Dispose() }
    } finally { $first.Dispose() }
    $third=[TokcatLauncherController]::new($hotkeyPath,$palette,$true)
    try { Assert-Launcher ($third.Status.StartsWith('按 ')) 'Disposal releases the global shortcut.' } finally { $third.Dispose() }
    Write-Output 'Windows quick launcher checks passed.'
} finally {
    $resolved=[IO.Path]::GetFullPath($testRoot)
    if ($resolved.StartsWith($tempParent,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($resolved) -match '^tokcat-launcher-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
