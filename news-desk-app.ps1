#Requires -Version 5.1
# 新聞台｜Google 新聞分類瀏覽與朗讀（繁體中文）
$ErrorActionPreference = 'Stop'
$desk = [Environment]::GetFolderPath('Desktop')
$logPath = Join-Path $desk '新聞台錯誤.txt'
$HomeUrl = 'https://news.google.com/home?hl=zh-TW&gl=TW&ceid=TW%3Azh-Hant'
$RssQuery = 'hl=zh-TW&gl=TW&ceid=TW:zh-Hant'

function Write-LaunchLog([string]$text) {
  try {
    $enc = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($logPath, $text, $enc)
  } catch {}
}

function Show-Fail([string]$text) {
  Write-LaunchLog $text
  try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    [void][System.Windows.Forms.MessageBox]::Show($text, '新聞台錯誤')
  } catch { Write-Host $text }
}

function New-UiFont([double]$size, [System.Drawing.FontStyle]$style = [System.Drawing.FontStyle]::Regular) {
  foreach ($name in @('Microsoft JhengHei UI', 'Microsoft JhengHei', 'Segoe UI', 'Tahoma')) {
    try { return New-Object System.Drawing.Font($name, $size, $style) } catch {}
  }
  return [System.Drawing.SystemFonts]::DefaultFont
}

try {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  Add-Type -AssemblyName System.Speech
  [System.Windows.Forms.Application]::EnableVisualStyles()
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

  $script:Categories = @(
    @{ Id = 'focus'; Name = '焦點'; Url = "https://news.google.com/rss?$RssQuery" }
    @{ Id = 'nation'; Name = '台灣'; Url = "https://news.google.com/rss/headlines/section/topic/NATION?$RssQuery" }
    @{ Id = 'world'; Name = '國際'; Url = "https://news.google.com/rss/headlines/section/topic/WORLD?$RssQuery" }
    @{ Id = 'business'; Name = '商業'; Url = "https://news.google.com/rss/headlines/section/topic/BUSINESS?$RssQuery" }
    @{ Id = 'tech'; Name = '科技'; Url = "https://news.google.com/rss/headlines/section/topic/TECHNOLOGY?$RssQuery" }
    @{ Id = 'science'; Name = '科學'; Url = "https://news.google.com/rss/headlines/section/topic/SCIENCE?$RssQuery" }
    @{ Id = 'entertain'; Name = '娛樂'; Url = "https://news.google.com/rss/headlines/section/topic/ENTERTAINMENT?$RssQuery" }
    @{ Id = 'sports'; Name = '體育'; Url = "https://news.google.com/rss/headlines/section/topic/SPORTS?$RssQuery" }
    @{ Id = 'health'; Name = '健康'; Url = "https://news.google.com/rss/headlines/section/topic/HEALTH?$RssQuery" }
  )

  $script:Cache = @{}
  $script:CurrentCat = $script:Categories[0]
  $script:Items = @()
  $script:Visible = @()
  $script:SpeakQueue = New-Object System.Collections.Generic.Queue[string]
  $script:SpeakingAll = $false
  $script:Paused = $false
  $script:AwaitingSpeak = $false
  $script:CatButtons = @{}
  $script:ImageToken = 0
  $script:PendingImageJob = $null
  $script:ImageCache = [hashtable]::Synchronized(@{})
  $script:CurrentImageUrl = ''
  $script:CurrentPublisherUrl = ''
  $script:RelatedImageUrls = @()

  $script:synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
  $zhVoice = $script:synth.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -like 'zh*' } | Select-Object -First 1
  if ($zhVoice) { $script:synth.SelectVoice($zhVoice.VoiceInfo.Name) }
  $script:synth.Rate = 0
  $script:synth.Volume = 100

  function Convert-HtmlText([string]$html) {
    if ([string]::IsNullOrWhiteSpace($html)) { return '' }
    $t = [System.Net.WebUtility]::HtmlDecode($html)
    $t = [regex]::Replace($t, '<[^>]+>', ' ')
    $t = [regex]::Replace($t, '\s+', ' ').Trim()
    return $t
  }

  function Get-RelatedTitles([string]$html) {
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($item in @(Get-RelatedItems $html)) {
      if ($item.Title -and -not $list.Contains($item.Title)) { [void]$list.Add($item.Title) }
    }
    return $list.ToArray()
  }

  function Get-RelatedItems([string]$html) {
    $list = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($html)) { return @() }
    $decoded = [System.Net.WebUtility]::HtmlDecode($html)
    $seen = @{}
    foreach ($m in [regex]::Matches($decoded, '<a[^>]*href="([^"]+)"[^>]*>(.*?)</a>', 'IgnoreCase, Singleline')) {
      $title = Convert-HtmlText $m.Groups[2].Value
      $href = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
      if (-not $title -or $seen.ContainsKey($title)) { continue }
      $seen[$title] = $true
      [void]$list.Add([pscustomobject]@{ Title = $title; Link = $href })
    }
    return $list.ToArray()
  }

  function Get-HttpText([string]$url, [string]$referer = '') {
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.AllowAutoRedirect = $true
    $req.Timeout = 15000
    $req.ReadWriteTimeout = 15000
    $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
    $req.Headers.Add('Accept-Language', 'zh-TW,zh;q=0.9,en;q=0.8')
    if ($referer) { $req.Referer = $referer }
    $resp = $req.GetResponse()
    try {
      $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
      try { return $sr.ReadToEnd() } finally { $sr.Close() }
    } finally { $resp.Close() }
  }

  function Get-HttpBytes([string]$url, [string]$referer = '') {
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.AllowAutoRedirect = $true
    $req.Timeout = 15000
    $req.ReadWriteTimeout = 15000
    $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
    if ($referer) { $req.Referer = $referer }
    $resp = $req.GetResponse()
    try {
      $ms = New-Object System.IO.MemoryStream
      $resp.GetResponseStream().CopyTo($ms)
      return $ms.ToArray()
    } finally { $resp.Close() }
  }

  function Resolve-NewsUrl([string]$url) {
    if ([string]::IsNullOrWhiteSpace($url)) { return '' }
    if ($url -notmatch 'news\.google\.com') { return $url }
    try {
      $html = Get-HttpText $url
      $id = [regex]::Match($html, 'data-n-a-id="([^"]+)"').Groups[1].Value
      $ts = [regex]::Match($html, 'data-n-a-ts="([^"]+)"').Groups[1].Value
      $sg = [regex]::Match($html, 'data-n-a-sg="([^"]+)"').Groups[1].Value
      if (-not $id -or -not $ts -or -not $sg) { return $url }
      $inner = '["garturlreq",[["X","X",["X","X"],null,null,1,1,"US:en",null,1,null,null,null,null,null,0,1],"X","X",1,[1,1,1],1,1,null,0,0,null,0],"' + $id + '",' + $ts + ',"' + $sg + '"]'
      $payload = '[[["Fbv4je",' + (ConvertTo-Json $inner) + ',null,"generic"]]]'
      $wc = New-Object System.Net.WebClient
      $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36')
      $wc.Headers.Add('Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8')
      $resp = $wc.UploadString('https://news.google.com/_/DotsSplashUi/data/batchexecute', ('f.req=' + [uri]::EscapeDataString($payload)))
      $m = [regex]::Match($resp, 'garturlres\\",\\"(https?:[^\\"]+)')
      if ($m.Success) { return $m.Groups[1].Value }
    } catch {}
    return $url
  }

  function Get-PageImageUrl([string]$pageUrl) {
    if ([string]::IsNullOrWhiteSpace($pageUrl)) { return '' }
    try {
      $html = Get-HttpText $pageUrl
      foreach ($pat in @(
        'property=["'']og:image["''][^>]*content=["'']([^"'']+)["'']',
        'content=["'']([^"'']+)["''][^>]*property=["'']og:image["'']',
        'name=["'']twitter:image["''][^>]*content=["'']([^"'']+)["'']',
        'property=["'']og:image:url["''][^>]*content=["'']([^"'']+)["'']'
      )) {
        $m = [regex]::Match($html, $pat, 'IgnoreCase')
        if ($m.Success) {
          $img = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value.Trim())
          if ($img.StartsWith('//')) { $img = 'https:' + $img }
          elseif ($img.StartsWith('/')) {
            $uri = [uri]$pageUrl
            $img = $uri.GetLeftPart([System.UriPartial]::Authority) + $img
          }
          if ($img -match '^https?://' -and $img -notmatch 'googleusercontent\.com/.*=s0-w300') { return $img }
        }
      }
    } catch {}
    return ''
  }

  function Convert-BytesToBitmap([byte[]]$bytes) {
    $ms = New-Object System.IO.MemoryStream(,$bytes)
    try {
      $img = [System.Drawing.Image]::FromStream($ms)
      try { return New-Object System.Drawing.Bitmap $img } finally { $img.Dispose() }
    } finally { $ms.Dispose() }
  }

  function Clear-Picture($box) {
    if ($box -and $box.Image) {
      $old = $box.Image
      $box.Image = $null
      $old.Dispose()
    }
  }

  function Get-ArticleImagePack([string]$googleOrPageUrl) {
    if ($script:ImageCache.ContainsKey($googleOrPageUrl)) { return $script:ImageCache[$googleOrPageUrl] }
    $publisher = Resolve-NewsUrl $googleOrPageUrl
    $imgUrl = Get-PageImageUrl $publisher
    $bytes = $null
    if ($imgUrl) {
      try { $bytes = Get-HttpBytes $imgUrl $publisher } catch { $bytes = $null; $imgUrl = '' }
    }
    $pack = @{ PublisherUrl = $publisher; ImageUrl = $imgUrl; Bytes = $bytes }
    $script:ImageCache[$googleOrPageUrl] = $pack
    return $pack
  }

  function Split-Headline([string]$title, [string]$source) {
    $clean = $title
    if ($source -and $clean.EndsWith(" - $source")) {
      $clean = $clean.Substring(0, $clean.Length - $source.Length - 3).Trim()
    }
    return $clean
  }

  function Format-Age([datetime]$when) {
    $span = (Get-Date) - $when
    if ($span.TotalMinutes -lt 1) { return '剛剛' }
    if ($span.TotalMinutes -lt 60) { return ('{0} 分鐘前' -f [int]$span.TotalMinutes) }
    if ($span.TotalHours -lt 24) { return ('{0} 小時前' -f [int]$span.TotalHours) }
    if ($span.TotalDays -lt 7) { return ('{0} 天前' -f [int]$span.TotalDays) }
    return $when.ToString('MM/dd HH:mm')
  }

  function Get-NewsItems([string]$url) {
    $ProgressPreference = 'SilentlyContinue'
    $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 25 -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) NewsDesk/1.0'
    $xml = [xml]$resp.Content
    $rows = @()
    foreach ($item in @($xml.rss.channel.item)) {
      if (-not $item) { continue }
      $source = ''
      if ($item.source) {
        if ($item.source.'#text') { $source = [string]$item.source.'#text' }
        else { $source = [string]$item.source }
      }
      $rawTitle = [string]$item.title
      $headline = Split-Headline $rawTitle $source
      $when = Get-Date
      try { $when = [datetime]::Parse([string]$item.pubDate).ToLocalTime() } catch {}
      $relatedItems = @(Get-RelatedItems ([string]$item.description))
      $related = @($relatedItems | ForEach-Object { $_.Title })
      $rows += [pscustomobject]@{
        Title        = $headline
        Source       = $source
        Link         = [string]$item.link
        PubDate      = $when
        Age          = Format-Age $when
        Related      = $related
        RelatedItems = $relatedItems
      }
    }
    return $rows
  }

  function Get-SpeakText($row) {
    $parts = New-Object System.Collections.Generic.List[string]
    [void]$parts.Add($row.Title)
    if ($row.Source) { [void]$parts.Add(('來源：{0}' -f $row.Source)) }
    $extra = @($row.Related | Where-Object { $_ -and $_ -ne $row.Title } | Select-Object -First 4)
    if ($extra.Count -gt 0) {
      [void]$parts.Add('相關標題：')
      foreach ($t in $extra) { [void]$parts.Add($t) }
    }
    return ($parts -join '。')
  }

  function Stop-Speak {
    $script:SpeakingAll = $false
    $script:Paused = $false
    $script:AwaitingSpeak = $false
    $script:SpeakQueue.Clear()
    try { $script:synth.SpeakAsyncCancelAll() } catch {}
    if ($script:btnPause) { $script:btnPause.Text = '暫停' }
    if ($script:lblSpeak) { $script:lblSpeak.Text = '朗讀已停止' }
  }

  function Speak-NextInQueue {
    if (-not $script:SpeakingAll) { return }
    if ($script:SpeakQueue.Count -eq 0) {
      $script:SpeakingAll = $false
      $script:AwaitingSpeak = $false
      $script:lblSpeak.Text = '本分類已朗讀完畢'
      return
    }
    $text = $script:SpeakQueue.Dequeue()
    $left = $script:SpeakQueue.Count
    $script:lblSpeak.Text = ('連續朗讀中，尚餘 {0} 則' -f $left)
    $script:AwaitingSpeak = $true
    [void]$script:synth.SpeakAsync($text)
  }

  function Start-SpeakText([string]$text) {
    Stop-Speak
    $script:Paused = $false
    $script:lblSpeak.Text = '正在朗讀…'
    $script:AwaitingSpeak = $true
    [void]$script:synth.SpeakAsync($text)
  }

  function Get-SelectedRow {
    if ($script:list.SelectedItems.Count -eq 0) { return $null }
    $idx = [int]$script:list.SelectedItems[0].Tag
    if ($idx -lt 0 -or $idx -ge $script:Visible.Count) { return $null }
    return $script:Visible[$idx]
  }

  function Show-Detail($row) {
    if (-not $row) {
      $script:txtDetail.Text = '請從左側選分類，再點一則新聞。'
      return
    }
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add($row.Title)
    [void]$lines.Add('')
    [void]$lines.Add(('來源：{0}' -f $(if ($row.Source) { $row.Source } else { '未標示' })))
    [void]$lines.Add(('時間：{0}（{1}）' -f $row.PubDate.ToString('yyyy-MM-dd HH:mm'), $row.Age))
    [void]$lines.Add('')
    $related = @($row.Related)
    if ($related.Count -gt 0) {
      [void]$lines.Add('相關標題')
      $n = 1
      foreach ($t in $related) {
        [void]$lines.Add(('{0}. {1}' -f $n, $t))
        $n++
      }
    } else {
      [void]$lines.Add('這則沒有附加相關標題。可按「開啟原文」閱讀完整報導。')
    }
    if ($row.Link) {
      [void]$lines.Add('')
      [void]$lines.Add('相關圖片可點右側大圖或下方縮圖開啟。')
    }
    $script:txtDetail.Text = ($lines -join [Environment]::NewLine)
    Start-ImageLoad $row
  }

  function Show-ImagePlaceholder([string]$text) {
    Clear-Picture $script:picMain
    $script:picMain.BackColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
    $script:lblImage.Text = $text
    $script:CurrentImageUrl = ''
    foreach ($thumb in $script:thumbBoxes) { Clear-Picture $thumb; $thumb.Visible = $false; $thumb.Tag = '' }
    $script:RelatedImageUrls = @()
  }

  function Start-ImageLoad($row) {
    if (-not $row) {
      Show-ImagePlaceholder '請先選一則新聞。'
      return
    }
    $script:ImageToken++
    $token = $script:ImageToken
    Show-ImagePlaceholder '正在載入相關圖片…'
    $relatedLinks = @()
    foreach ($rel in @($row.RelatedItems)) {
      if ($rel.Link -and $rel.Link -ne $row.Link) { $relatedLinks += $rel.Link }
    }
    $job = @{ Token = $token; Link = $row.Link; RelatedLinks = @($relatedLinks | Select-Object -First 4) }
    if (Test-ImageWorkerBusy) {
      $script:PendingImageJob = $job
    } else {
      Start-ImageWorker $job
    }
  }

  function Test-ImageWorkerBusy {
    return ($script:imgHandle -and -not $script:imgHandle.IsCompleted)
  }

  function Start-ImageWorker($job) {
    if ($script:imgPowerShell) {
      try { $script:imgPowerShell.Dispose() } catch {}
      $script:imgPowerShell = $null
    }
    $ps = [powershell]::Create()
    $ps.Runspace = $script:imgRunspace
    [void]$ps.AddScript($script:ImageWorkerScript).AddArgument($job)
    $script:imgPowerShell = $ps
    $script:imgHandle = $ps.BeginInvoke()
  }

  function Complete-ImageWorker {
    if (-not $script:imgHandle) { return }
    if (-not $script:imgHandle.IsCompleted) { return }
    $result = $null
    try {
      $out = $script:imgPowerShell.EndInvoke($script:imgHandle)
      if ($out -is [hashtable]) { $result = $out }
      elseif ($out -and $out.Count -gt 0) { $result = $out[0] }
    } catch {
      $result = $null
    }
    $script:imgHandle = $null
    if ($result) { Apply-ImageJobResult $result }
    elseif ($script:lblImage.Text -eq '正在載入相關圖片…') { Show-ImagePlaceholder '圖片載入失敗' }
    if ($script:PendingImageJob) {
      $next = $script:PendingImageJob
      $script:PendingImageJob = $null
      if ($next.Token -eq $script:ImageToken) { Start-ImageWorker $next }
    }
  }

  function Apply-ImageJobResult($result) {
    if (-not $result -or $result.Token -ne $script:ImageToken) { return }
    $script:CurrentPublisherUrl = [string]$result.PublisherUrl
    $script:CurrentImageUrl = [string]$result.ImageUrl
    if ($result.Bytes) {
      try {
        Clear-Picture $script:picMain
        $script:picMain.Image = Convert-BytesToBitmap $result.Bytes
        $script:picMain.BackColor = [System.Drawing.Color]::Black
        $script:lblImage.Text = '點大圖開啟原圖'
      } catch {
        Show-ImagePlaceholder '這則沒有可用圖片'
      }
    } else {
      Show-ImagePlaceholder '這則沒有可用圖片'
    }
    $script:RelatedImageUrls = @($result.RelatedUrls)
    for ($i = 0; $i -lt $script:thumbBoxes.Count; $i++) {
      $thumb = $script:thumbBoxes[$i]
      Clear-Picture $thumb
      if ($i -lt $result.RelatedBytes.Count -and $result.RelatedBytes[$i]) {
        try {
          $thumb.Image = Convert-BytesToBitmap $result.RelatedBytes[$i]
          $thumb.Tag = $result.RelatedUrls[$i]
          $thumb.Visible = $true
        } catch {
          $thumb.Visible = $false
          $thumb.Tag = ''
        }
      } else {
        $thumb.Visible = $false
        $thumb.Tag = ''
      }
    }
  }

  function Fill-List {
    $q = $script:txtSearch.Text.Trim()
    $script:Visible = @()
    foreach ($row in $script:Items) {
      if ($q) {
        $blob = '{0} {1}' -f $row.Title, $row.Source
        if ($blob.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
      }
      $script:Visible += $row
    }
    $script:list.BeginUpdate()
    $script:list.Items.Clear()
    $i = 0
    foreach ($row in $script:Visible) {
      $it = New-Object System.Windows.Forms.ListViewItem($row.Title)
      [void]$it.SubItems.Add($row.Source)
      [void]$it.SubItems.Add($row.Age)
      $it.Tag = $i
      [void]$script:list.Items.Add($it)
      $i++
    }
    $script:list.EndUpdate()
    $script:lblCount.Text = ('{0}｜{1} 則' -f $script:CurrentCat.Name, $script:Visible.Count)
    if ($script:list.Items.Count -gt 0) {
      $script:list.Items[0].Selected = $true
      $script:list.Items[0].Focused = $true
    } else {
      Show-Detail $null
    }
  }

  function Set-CategoryButtons {
    foreach ($cat in $script:Categories) {
      $btn = $script:CatButtons[$cat.Id]
      if ($cat.Id -eq $script:CurrentCat.Id) {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(26, 115, 232)
        $btn.ForeColor = [System.Drawing.Color]::White
      } else {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(241, 243, 244)
        $btn.ForeColor = [System.Drawing.Color]::FromArgb(32, 33, 36)
      }
    }
  }

  function Load-Category($cat, [switch]$Force) {
    $script:CurrentCat = $cat
    Set-CategoryButtons
    $script:lblStatus.Text = ('正在載入「{0}」…' -f $cat.Name)
    $script:form.Refresh()
    try {
      if ($Force -or -not $script:Cache.ContainsKey($cat.Id)) {
        $script:Cache[$cat.Id] = @(Get-NewsItems $cat.Url)
      }
      $script:Items = @($script:Cache[$cat.Id])
      Fill-List
      $script:lblStatus.Text = ('已更新 {0}  ·  Google 新聞台灣版' -f (Get-Date -Format 'HH:mm'))
    } catch {
      $script:lblStatus.Text = '載入失敗，請檢查網路後按重新整理'
      [void][System.Windows.Forms.MessageBox]::Show(('無法載入新聞：{0}' -f $_.Exception.Message), '新聞台')
    }
  }

  $uiFont = New-UiFont 10
  $script:form = New-Object System.Windows.Forms.Form
  $script:form.Text = '新聞台｜Google 新聞分類與朗讀'
  $script:form.Size = New-Object System.Drawing.Size(1080, 680)
  $script:form.StartPosition = 'CenterScreen'
  $script:form.Font = $uiFont
  $script:form.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 250)
  $script:form.MinimumSize = New-Object System.Drawing.Size(920, 600)
  $script:form.KeyPreview = $true

  $top = New-Object System.Windows.Forms.Panel
  $top.Dock = 'Top'; $top.Height = 78
  $top.BackColor = [System.Drawing.Color]::FromArgb(26, 115, 232)
  $script:form.Controls.Add($top)

  $lblBrand = New-Object System.Windows.Forms.Label
  $lblBrand.Text = '新聞台'
  $lblBrand.ForeColor = [System.Drawing.Color]::White
  $lblBrand.Font = New-UiFont 18 ([System.Drawing.FontStyle]::Bold)
  $lblBrand.Location = New-Object System.Drawing.Point(16, 8); $lblBrand.AutoSize = $true
  $top.Controls.Add($lblBrand)

  $lblSub = New-Object System.Windows.Forms.Label
  $lblSub.Text = 'Google 新聞台灣版 · 分類瀏覽 · 本機語音朗讀'
  $lblSub.ForeColor = [System.Drawing.Color]::FromArgb(232, 240, 254)
  $lblSub.Location = New-Object System.Drawing.Point(18, 46); $lblSub.AutoSize = $true
  $top.Controls.Add($lblSub)

  $script:btnRefresh = New-Object System.Windows.Forms.Button
  $script:btnRefresh.Text = '重新整理'
  $script:btnRefresh.Size = New-Object System.Drawing.Size(96, 32)
  $script:btnRefresh.Location = New-Object System.Drawing.Point(780, 22)
  $script:btnRefresh.FlatStyle = 'Flat'
  $script:btnRefresh.BackColor = [System.Drawing.Color]::White
  $top.Controls.Add($script:btnRefresh)

  $script:btnHome = New-Object System.Windows.Forms.Button
  $script:btnHome.Text = '開啟 Google 新聞'
  $script:btnHome.Size = New-Object System.Drawing.Size(140, 32)
  $script:btnHome.Location = New-Object System.Drawing.Point(886, 22)
  $script:btnHome.FlatStyle = 'Flat'
  $script:btnHome.BackColor = [System.Drawing.Color]::White
  $top.Controls.Add($script:btnHome)

  $script:left = New-Object System.Windows.Forms.Panel
  $script:left.Location = New-Object System.Drawing.Point(12, 92)
  $script:left.Size = New-Object System.Drawing.Size(132, 560)
  $script:left.Anchor = 'Top,Bottom,Left'
  $script:form.Controls.Add($script:left)

  $y = 0
  foreach ($cat in $script:Categories) {
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = $cat.Name
    $btn.Size = New-Object System.Drawing.Size(124, 40)
    $btn.Location = New-Object System.Drawing.Point(0, $y)
    $btn.FlatStyle = 'Flat'
    $btn.Tag = $cat
    $btn.Add_Click({
      Stop-Speak
      Load-Category $this.Tag
    })
    $script:left.Controls.Add($btn)
    $script:CatButtons[$cat.Id] = $btn
    $y += 46
  }

  $lblSearch = New-Object System.Windows.Forms.Label
  $lblSearch.Text = '搜尋'
  $lblSearch.Location = New-Object System.Drawing.Point(156, 96)
  $lblSearch.AutoSize = $true
  $script:form.Controls.Add($lblSearch)

  $script:txtSearch = New-Object System.Windows.Forms.TextBox
  $script:txtSearch.Location = New-Object System.Drawing.Point(200, 92)
  $script:txtSearch.Width = 280
  $script:form.Controls.Add($script:txtSearch)

  $script:lblCount = New-Object System.Windows.Forms.Label
  $script:lblCount.Text = '焦點'
  $script:lblCount.Location = New-Object System.Drawing.Point(492, 96)
  $script:lblCount.AutoSize = $true
  $script:form.Controls.Add($script:lblCount)

  $script:list = New-Object System.Windows.Forms.ListView
  $script:list.Location = New-Object System.Drawing.Point(156, 124)
  $script:list.Size = New-Object System.Drawing.Size(560, 500)
  $script:list.Anchor = 'Top,Bottom,Left'
  $script:list.View = 'Details'
  $script:list.FullRowSelect = $true
  $script:list.HideSelection = $false
  $script:list.MultiSelect = $false
  $script:list.GridLines = $true
  [void]$script:list.Columns.Add('標題', 360)
  [void]$script:list.Columns.Add('來源', 110)
  [void]$script:list.Columns.Add('時間', 80)
  $script:form.Controls.Add($script:list)

  $script:right = New-Object System.Windows.Forms.Panel
  $script:right.Location = New-Object System.Drawing.Point(728, 92)
  $script:right.Size = New-Object System.Drawing.Size(360, 532)
  $script:right.Anchor = 'Top,Bottom,Left,Right'
  $script:form.Controls.Add($script:right)

  $script:picMain = New-Object System.Windows.Forms.PictureBox
  $script:picMain.Location = New-Object System.Drawing.Point(0, 0)
  $script:picMain.Size = New-Object System.Drawing.Size(360, 168)
  $script:picMain.Anchor = 'Top,Left,Right'
  $script:picMain.SizeMode = 'Zoom'
  $script:picMain.BorderStyle = 'FixedSingle'
  $script:picMain.Cursor = [System.Windows.Forms.Cursors]::Hand
  $script:picMain.BackColor = [System.Drawing.Color]::FromArgb(232, 234, 237)
  $script:right.Controls.Add($script:picMain)

  $script:lblImage = New-Object System.Windows.Forms.Label
  $script:lblImage.Text = '相關圖片會顯示在這裡，點圖可開啟'
  $script:lblImage.Location = New-Object System.Drawing.Point(0, 170)
  $script:lblImage.Size = New-Object System.Drawing.Size(360, 20)
  $script:lblImage.Anchor = 'Top,Left,Right'
  $script:right.Controls.Add($script:lblImage)

  $script:thumbPanel = New-Object System.Windows.Forms.Panel
  $script:thumbPanel.Location = New-Object System.Drawing.Point(0, 192)
  $script:thumbPanel.Size = New-Object System.Drawing.Size(360, 62)
  $script:thumbPanel.Anchor = 'Top,Left,Right'
  $script:right.Controls.Add($script:thumbPanel)

  $script:thumbBoxes = @()
  for ($i = 0; $i -lt 4; $i++) {
    $thumb = New-Object System.Windows.Forms.PictureBox
    $thumb.Location = New-Object System.Drawing.Point(($i * 90), 0)
    $thumb.Size = New-Object System.Drawing.Size(84, 60)
    $thumb.SizeMode = 'Zoom'
    $thumb.BorderStyle = 'FixedSingle'
    $thumb.Cursor = [System.Windows.Forms.Cursors]::Hand
    $thumb.Visible = $false
    $thumb.Tag = ''
    $thumb.Add_Click({
      if ($this.Tag) { Start-Process ([string]$this.Tag) }
    })
    $script:thumbPanel.Controls.Add($thumb)
    $script:thumbBoxes += $thumb
  }

  $script:txtDetail = New-Object System.Windows.Forms.TextBox
  $script:txtDetail.Multiline = $true
  $script:txtDetail.ReadOnly = $true
  $script:txtDetail.ScrollBars = 'Vertical'
  $script:txtDetail.Location = New-Object System.Drawing.Point(0, 258)
  $script:txtDetail.Size = New-Object System.Drawing.Size(360, 108)
  $script:txtDetail.Anchor = 'Top,Bottom,Left,Right'
  $script:txtDetail.BackColor = [System.Drawing.Color]::White
  $script:right.Controls.Add($script:txtDetail)

  $btnSpeak = New-Object System.Windows.Forms.Button
  $btnSpeak.Text = '朗讀這則'
  $btnSpeak.Location = New-Object System.Drawing.Point(0, 372)
  $btnSpeak.Size = New-Object System.Drawing.Size(110, 34)
  $btnSpeak.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($btnSpeak)

  $btnSpeakAll = New-Object System.Windows.Forms.Button
  $btnSpeakAll.Text = '連續朗讀'
  $btnSpeakAll.Location = New-Object System.Drawing.Point(118, 372)
  $btnSpeakAll.Size = New-Object System.Drawing.Size(110, 34)
  $btnSpeakAll.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($btnSpeakAll)

  $script:btnPause = New-Object System.Windows.Forms.Button
  $script:btnPause.Text = '暫停'
  $script:btnPause.Location = New-Object System.Drawing.Point(236, 372)
  $script:btnPause.Size = New-Object System.Drawing.Size(110, 34)
  $script:btnPause.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($script:btnPause)

  $btnStop = New-Object System.Windows.Forms.Button
  $btnStop.Text = '停止'
  $btnStop.Location = New-Object System.Drawing.Point(0, 414)
  $btnStop.Size = New-Object System.Drawing.Size(110, 34)
  $btnStop.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($btnStop)

  $btnOpen = New-Object System.Windows.Forms.Button
  $btnOpen.Text = '開啟原文'
  $btnOpen.Location = New-Object System.Drawing.Point(118, 414)
  $btnOpen.Size = New-Object System.Drawing.Size(110, 34)
  $btnOpen.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($btnOpen)

  $script:btnOpenImage = New-Object System.Windows.Forms.Button
  $script:btnOpenImage.Text = '開啟圖片'
  $script:btnOpenImage.Location = New-Object System.Drawing.Point(236, 414)
  $script:btnOpenImage.Size = New-Object System.Drawing.Size(110, 34)
  $script:btnOpenImage.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($script:btnOpenImage)

  $lblRate = New-Object System.Windows.Forms.Label
  $lblRate.Text = '語速'
  $lblRate.Location = New-Object System.Drawing.Point(0, 456)
  $lblRate.AutoSize = $true
  $lblRate.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($lblRate)

  $script:trkRate = New-Object System.Windows.Forms.TrackBar
  $script:trkRate.Minimum = -5
  $script:trkRate.Maximum = 5
  $script:trkRate.Value = 0
  $script:trkRate.TickFrequency = 1
  $script:trkRate.Location = New-Object System.Drawing.Point(40, 448)
  $script:trkRate.Size = New-Object System.Drawing.Size(120, 40)
  $script:trkRate.Anchor = 'Bottom,Left'
  $script:right.Controls.Add($script:trkRate)

  $script:lblSpeak = New-Object System.Windows.Forms.Label
  $script:lblSpeak.Text = '選一則新聞後即可朗讀'
  $script:lblSpeak.Location = New-Object System.Drawing.Point(168, 456)
  $script:lblSpeak.Size = New-Object System.Drawing.Size(190, 40)
  $script:lblSpeak.Anchor = 'Bottom,Left,Right'
  $script:right.Controls.Add($script:lblSpeak)

  $script:lblStatus = New-Object System.Windows.Forms.Label
  $script:lblStatus.Text = '準備載入 Google 新聞…'
  $script:lblStatus.UseMnemonic = $false
  $script:lblStatus.Location = New-Object System.Drawing.Point(16, 668)
  $script:lblStatus.Size = New-Object System.Drawing.Size(1070, 24)
  $script:lblStatus.Anchor = 'Bottom,Left,Right'
  $script:form.Controls.Add($script:lblStatus)

  $script:ImageWorkerScript = @'
param($job)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
function Get-HttpText([string]$url, [string]$referer = '') {
  $req = [System.Net.HttpWebRequest]::Create($url)
  $req.AllowAutoRedirect = $true
  $req.Timeout = 15000
  $req.ReadWriteTimeout = 15000
  $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
  $req.Headers.Add('Accept-Language', 'zh-TW,zh;q=0.9,en;q=0.8')
  if ($referer) { $req.Referer = $referer }
  $resp = $req.GetResponse()
  try {
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
    try { return $sr.ReadToEnd() } finally { $sr.Close() }
  } finally { $resp.Close() }
}
function Get-HttpBytes([string]$url, [string]$referer = '') {
  $req = [System.Net.HttpWebRequest]::Create($url)
  $req.AllowAutoRedirect = $true
  $req.Timeout = 15000
  $req.ReadWriteTimeout = 15000
  $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
  if ($referer) { $req.Referer = $referer }
  $resp = $req.GetResponse()
  try {
    $ms = New-Object System.IO.MemoryStream
    $resp.GetResponseStream().CopyTo($ms)
    return $ms.ToArray()
  } finally { $resp.Close() }
}
function Resolve-NewsUrl([string]$url) {
  if ([string]::IsNullOrWhiteSpace($url)) { return '' }
  if ($url -notmatch 'news\.google\.com') { return $url }
  try {
    $html = Get-HttpText $url
    $id = [regex]::Match($html, 'data-n-a-id="([^"]+)"').Groups[1].Value
    $ts = [regex]::Match($html, 'data-n-a-ts="([^"]+)"').Groups[1].Value
    $sg = [regex]::Match($html, 'data-n-a-sg="([^"]+)"').Groups[1].Value
    if (-not $id -or -not $ts -or -not $sg) { return $url }
    $inner = '["garturlreq",[["X","X",["X","X"],null,null,1,1,"US:en",null,1,null,null,null,null,null,0,1],"X","X",1,[1,1,1],1,1,null,0,0,null,0],"' + $id + '",' + $ts + ',"' + $sg + '"]'
    $payload = '[[["Fbv4je",' + (ConvertTo-Json $inner) + ',null,"generic"]]]'
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36')
    $wc.Headers.Add('Content-Type', 'application/x-www-form-urlencoded;charset=UTF-8')
    $resp = $wc.UploadString('https://news.google.com/_/DotsSplashUi/data/batchexecute', ('f.req=' + [uri]::EscapeDataString($payload)))
    $m = [regex]::Match($resp, 'garturlres\\",\\"(https?:[^\\"]+)')
    if ($m.Success) { return $m.Groups[1].Value }
  } catch {}
  return $url
}
function Get-PageImageUrl([string]$pageUrl) {
  if ([string]::IsNullOrWhiteSpace($pageUrl)) { return '' }
  try {
    $html = Get-HttpText $pageUrl
    foreach ($pat in @(
      'property=["'']og:image["''][^>]*content=["'']([^"'']+)["'']',
      'content=["'']([^"'']+)["''][^>]*property=["'']og:image["'']',
      'name=["'']twitter:image["''][^>]*content=["'']([^"'']+)["'']',
      'property=["'']og:image:url["''][^>]*content=["'']([^"'']+)["'']'
    )) {
      $m = [regex]::Match($html, $pat, 'IgnoreCase')
      if ($m.Success) {
        $img = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value.Trim())
        if ($img.StartsWith('//')) { $img = 'https:' + $img }
        elseif ($img.StartsWith('/')) {
          $uri = [uri]$pageUrl
          $img = $uri.GetLeftPart([System.UriPartial]::Authority) + $img
        }
        if ($img -match '^https?://') { return $img }
      }
    }
  } catch {}
  return ''
}
function Get-Pack([string]$url) {
  $publisher = Resolve-NewsUrl $url
  $imgUrl = Get-PageImageUrl $publisher
  $bytes = $null
  if ($imgUrl) {
    try { $bytes = Get-HttpBytes $imgUrl $publisher } catch { $bytes = $null; $imgUrl = '' }
  }
  return @{ PublisherUrl = $publisher; ImageUrl = $imgUrl; Bytes = $bytes }
}
$main = Get-Pack ([string]$job.Link)
$relatedUrls = New-Object System.Collections.Generic.List[string]
$relatedBytes = New-Object System.Collections.Generic.List[object]
foreach ($link in @($job.RelatedLinks)) {
  try {
    $pack = Get-Pack ([string]$link)
    if ($pack.ImageUrl -and $pack.Bytes) {
      [void]$relatedUrls.Add([string]$pack.ImageUrl)
      [void]$relatedBytes.Add($pack.Bytes)
    }
  } catch {}
}
return @{
  Token = $job.Token
  PublisherUrl = $main.PublisherUrl
  ImageUrl = $main.ImageUrl
  Bytes = $main.Bytes
  RelatedUrls = $relatedUrls.ToArray()
  RelatedBytes = $relatedBytes.ToArray()
}
'@

  $script:imgRunspace = [runspacefactory]::CreateRunspace()
  $script:imgRunspace.ApartmentState = 'MTA'
  $script:imgRunspace.Open()
  $script:imgPowerShell = $null
  $script:imgHandle = $null

  $script:imgTimer = New-Object System.Windows.Forms.Timer
  $script:imgTimer.Interval = 250
  $script:imgTimer.Add_Tick({ Complete-ImageWorker })
  $script:imgTimer.Start()

  $script:picMain.Add_Click({
    if ($script:CurrentImageUrl) { Start-Process $script:CurrentImageUrl }
  })

  $script:speakTimer = New-Object System.Windows.Forms.Timer
  $script:speakTimer.Interval = 250
  $script:speakTimer.Add_Tick({
    if (-not $script:AwaitingSpeak) { return }
    if ($script:Paused) { return }
    if ($script:synth.State -ne 'Ready') { return }
    $script:AwaitingSpeak = $false
    if ($script:SpeakingAll) {
      Speak-NextInQueue
    } else {
      $script:lblSpeak.Text = '朗讀完成'
    }
  })
  $script:speakTimer.Start()

  $script:list.Add_SelectedIndexChanged({
    $row = Get-SelectedRow
    if ($row) { Show-Detail $row }
  })

  $script:list.Add_DoubleClick({
    $row = Get-SelectedRow
    if ($row -and $row.Link) { Start-Process $row.Link }
  })

  $script:txtSearch.Add_TextChanged({ Fill-List })

  $script:btnRefresh.Add_Click({
    Stop-Speak
    Load-Category $script:CurrentCat -Force
  })

  $script:btnHome.Add_Click({ Start-Process $HomeUrl })

  $btnSpeak.Add_Click({
    $row = Get-SelectedRow
    if (-not $row) {
      [void][System.Windows.Forms.MessageBox]::Show('請先選一則新聞。', '新聞台')
      return
    }
    Start-SpeakText (Get-SpeakText $row)
  })

  $btnSpeakAll.Add_Click({
    if ($script:Visible.Count -eq 0) {
      [void][System.Windows.Forms.MessageBox]::Show('目前沒有可朗讀的新聞。', '新聞台')
      return
    }
    Stop-Speak
    $script:SpeakingAll = $true
    foreach ($row in $script:Visible) {
      $script:SpeakQueue.Enqueue((Get-SpeakText $row))
    }
    Speak-NextInQueue
  })

  $script:btnPause.Add_Click({
    if ($script:synth.State -eq 'Speaking') {
      $script:synth.Pause()
      $script:Paused = $true
      $script:btnPause.Text = '繼續'
      $script:lblSpeak.Text = '已暫停'
    } elseif ($script:synth.State -eq 'Paused') {
      $script:synth.Resume()
      $script:Paused = $false
      $script:btnPause.Text = '暫停'
      $script:lblSpeak.Text = '繼續朗讀…'
    }
  })

  $btnStop.Add_Click({ Stop-Speak })

  $btnOpen.Add_Click({
    $row = Get-SelectedRow
    if ($script:CurrentPublisherUrl) { Start-Process $script:CurrentPublisherUrl }
    elseif ($row -and $row.Link) { Start-Process $row.Link }
  })

  $script:btnOpenImage.Add_Click({
    if ($script:CurrentImageUrl) { Start-Process $script:CurrentImageUrl }
    else { [void][System.Windows.Forms.MessageBox]::Show('目前沒有可開啟的圖片。', '新聞台') }
  })

  $script:trkRate.Add_ValueChanged({
    $script:synth.Rate = $script:trkRate.Value
  })

  $script:form.Add_KeyDown({
    if ($_.KeyCode -eq 'F5') {
      Stop-Speak
      Load-Category $script:CurrentCat -Force
    } elseif ($_.KeyCode -eq 'Escape') {
      Stop-Speak
    }
  })

  $script:form.Add_Resize({
    $script:btnRefresh.Left = [Math]::Max(620, $script:form.ClientSize.Width - 260)
    $script:btnHome.Left = $script:btnRefresh.Left + 106
    $script:right.Width = [Math]::Max(300, $script:form.ClientSize.Width - 748)
    $script:list.Width = [Math]::Max(420, $script:right.Left - 168)
    $script:left.Height = [Math]::Max(400, $script:form.ClientSize.Height - 140)
    $script:list.Height = [Math]::Max(360, $script:form.ClientSize.Height - 180)
    $script:right.Height = [Math]::Max(400, $script:form.ClientSize.Height - 148)
    $script:picMain.Width = $script:right.Width
    $script:lblImage.Width = $script:right.Width
    $script:thumbPanel.Width = $script:right.Width
    $script:txtDetail.Width = $script:right.Width
    $script:lblStatus.Top = $script:form.ClientSize.Height - 32
  })

  $script:form.Add_Shown({
    Load-Category $script:Categories[0] -Force
  })

  $script:form.Add_FormClosed({
    try { $script:speakTimer.Stop() } catch {}
    try { $script:imgTimer.Stop() } catch {}
    try { $script:synth.SpeakAsyncCancelAll() } catch {}
    try { $script:synth.Dispose() } catch {}
    try { if ($script:imgPowerShell) { $script:imgPowerShell.Dispose() } } catch {}
    try { $script:imgRunspace.Close(); $script:imgRunspace.Dispose() } catch {}
    try { Clear-Picture $script:picMain } catch {}
    foreach ($thumb in @($script:thumbBoxes)) { try { Clear-Picture $thumb } catch {} }
  })

  [void]$script:form.ShowDialog()
} catch {
  Show-Fail ($_ | Out-String)
  exit 1
}
