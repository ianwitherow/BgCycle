# BgCycle - wallpaper downloader / cycler with WPF GUI.
# Run with: powershell -ExecutionPolicy Bypass -File .\BgCycle.ps1
# Or via 'Start BgCycle.vbs' (hidden). Pass /minimized to start in tray with no window.

param([switch]$Minimized)

# Version string. The update check parses this exact line from main on GitHub - keep the
# format ($Script:Version = 'x.y.z') and bump it on every release.
$Script:Version = '1.0.0'

# ---------- Single-instance check ----------
# If another BgCycle is already running, signal it to show its window and exit.
$Script:InstanceMutex = New-Object System.Threading.Mutex($false, 'BgCycle.SingleInstance')
$gotMutex = $false
try   { $gotMutex = $Script:InstanceMutex.WaitOne(0, $false) }
catch [System.Threading.AbandonedMutexException] { $gotMutex = $true }
if (-not $gotMutex) {
    try {
        $evt = [System.Threading.EventWaitHandle]::OpenExisting('BgCycle.ShowWindow')
        [void]$evt.Set()
        $evt.Dispose()
    } catch {}
    exit 0
}
$Script:ShowWindowEvent = New-Object System.Threading.EventWaitHandle(
    $false, [System.Threading.EventResetMode]::AutoReset, 'BgCycle.ShowWindow')

[Net.ServicePointManager]::SecurityProtocol =
    [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing, System.Web

# ---------- Win32: SystemParametersInfo for live wallpaper change ----------
if (-not ('BgCycle.Native' -as [type])) {
    Add-Type -Namespace BgCycle -Name Native -MemberDefinition @"
        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Auto, SetLastError=true)]
        public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
"@
}
$SPI_SETDESKWALLPAPER = 20
# UPDATEINIFILE only - skip SPIF_SENDCHANGE (0x02). The SENDCHANGE flag broadcasts
# WM_SETTINGCHANGE to every top-level window via SendMessageTimeout and waits for them,
# which is the source of the few-second freeze after applying a wallpaper. The desktop
# still updates and persists; only obscure listeners (theme apps, etc.) get skipped.
$SPIF_UPDATE = 0x01

# ---------- Theme item class (for checkbox binding) ----------
if (-not ('BgCycle.LibItem' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, WindowsBase -TypeDefinition @"
using System.ComponentModel;
using System.Windows;
using System.Windows.Media;
namespace BgCycle {
    public class LibItem : INotifyPropertyChanged {
        private ImageSource _thumb;
        public string Path { get; set; }
        public string Label { get; set; }
        public bool IsFavorite { get; set; }
        public ImageSource Thumb {
            get { return _thumb; }
            set { _thumb = value; OnChanged("Thumb"); }
        }
        public Visibility FavBadge { get; set; }
        public string GroupsLabel { get; set; }
        public event PropertyChangedEventHandler PropertyChanged;
        void OnChanged(string p) {
            if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(p));
        }
    }
}
"@
}

Add-Type @"
using System.ComponentModel;
public class ThemeItem : INotifyPropertyChanged {
    private bool _isChecked;
    private string _name;
    public string Name {
        get { return _name; }
        set { _name = value; OnChanged("Name"); }
    }
    public bool IsChecked {
        get { return _isChecked; }
        set { _isChecked = value; OnChanged("IsChecked"); }
    }
    public bool IsCustom { get; set; }
    public event PropertyChangedEventHandler PropertyChanged;
    void OnChanged(string p) {
        if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(p));
    }
}

public class GroupItem : INotifyPropertyChanged {
    private bool _isChecked;
    private string _name;
    private int _count;
    public string Name {
        get { return _name; }
        set { _name = value; OnChanged("Name"); OnChanged("Display"); }
    }
    public bool IsChecked {
        get { return _isChecked; }
        set { _isChecked = value; OnChanged("IsChecked"); }
    }
    public int Count {
        get { return _count; }
        set { _count = value; OnChanged("Count"); OnChanged("Display"); }
    }
    public string Display { get { return _name + " (" + _count + ")"; } }
    public event PropertyChangedEventHandler PropertyChanged;
    void OnChanged(string p) {
        if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(p));
    }
}
"@

# ---------- Paths / settings ----------
$ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$SettingsFile = Join-Path $ScriptDir 'settings.json'
$IconFile     = Join-Path $ScriptDir 'BgCycle icon.png'
$IcoFile      = Join-Path $ScriptDir 'BgCycle.ico'   # Regenerate via Build-Icon.ps1

# ---------- Update source (GitHub, main branch) ----------
# Use the GitHub contents API rather than raw.githubusercontent.com: the raw host is
# Fastly-cached and can lag several minutes behind a push (cache-buster queries and
# no-cache headers are ignored), so a freshly released version would be missed. The
# contents API returns current main content immediately when asked for the raw media type.
$Script:RepoUrl    = 'https://github.com/ianwitherow/BgCycle'
$Script:UpdateUrl  = 'https://api.github.com/repos/ianwitherow/BgCycle/contents/BgCycle.ps1?ref=main'

function New-GlyphImage {
    # Render a single Segoe MDL2 Assets glyph into a small bitmap for ToolStripMenuItem.Image.
    param([int]$Code, [int]$Size = 16)
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear([System.Drawing.Color]::Transparent)
        if (-not $Script:GlyphFont) {
            $Script:GlyphFont = New-Object System.Drawing.Font('Segoe MDL2 Assets', 11, [System.Drawing.GraphicsUnit]::Pixel)
        }
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment     = [System.Drawing.StringAlignment]::Center
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $rect = New-Object System.Drawing.RectangleF 0, 0, $Size, $Size
        $g.DrawString([string][char]$Code, $Script:GlyphFont,
            [System.Drawing.Brushes]::Black, $rect, $sf)
    } finally { $g.Dispose() }
    return $bmp
}

function Get-AppIcon {
    # System.Drawing.Icon for NotifyIcon. Prefer the multi-size .ico; fall back to PNG.
    if (Test-Path $IcoFile) {
        try { return New-Object System.Drawing.Icon $IcoFile } catch {}
    }
    if (Test-Path $IconFile) {
        try {
            $bmp = [System.Drawing.Bitmap]::new($IconFile)
            try { return [System.Drawing.Icon]::FromHandle($bmp.GetHicon()) }
            finally { $bmp.Dispose() }
        } catch {}
    }
    return [System.Drawing.SystemIcons]::Application
}

function Get-AppIconImage {
    # BitmapImage for WPF $Window.Icon.
    if (-not (Test-Path $IconFile)) { return $null }
    try {
        $img = New-Object System.Windows.Media.Imaging.BitmapImage
        $img.BeginInit()
        $img.UriSource = [Uri]$IconFile
        $img.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $img.EndInit()
        $img.Freeze()
        return $img
    } catch { return $null }
}

function Get-PrimaryResolution {
    $screens = [System.Windows.Forms.Screen]::AllScreens
    $best = $screens | Sort-Object { $_.Bounds.Width * $_.Bounds.Height } -Descending | Select-Object -First 1
    [pscustomobject]@{ Width = $best.Bounds.Width; Height = $best.Bounds.Height }
}

function Get-DefaultSettings {
    $res = Get-PrimaryResolution
    [pscustomobject]@{
        Sources = [pscustomobject]@{
            Reddit = [pscustomobject]@{
                ClientId      = ''   # installed-app id for userless OAuth (see README); blank = RSS fallback
                Enabled       = $false
                Themes        = @('wallpapers')
                CustomThemes  = @()
                MinScore      = 100   # enforced on the OAuth path; ignored on the RSS fallback
                Sort          = 'month'   # top window: hour | day | week | month | year | all
                AllowRepeats  = $true
                ThemeSettings = @()   # @( { Name; MinScore?; MinWidth?; Sort?; AllowRepeats? } )
            }
            Bing      = [pscustomobject]@{ Enabled = $false; AllowRepeats = $true }
            Wallhaven = [pscustomobject]@{
                Enabled      = $true
                Themes       = @('nature')
                CustomThemes = @()
                MinFavorites = 100
                SFW          = $true
                AllowRepeats = $true
            }
            Favorites = [pscustomobject]@{ Enabled = $false }
            Groups    = [pscustomobject]@{
                Enabled    = $false
                Selected   = @()
                Mode       = 'random'   # 'random' or 'cycle'
                CycleIndex = 0
            }
        }
        MinWidth            = $res.Width
        MinHeight           = $res.Height
        SaveFolder          = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'BgCycle'
        FavoritesFolder     = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'BgCycle\Favorites'
        IntervalMin         = 30
        Style               = if ([System.Windows.Forms.Screen]::AllScreens.Count -gt 1) { 'Span' } else { 'Fill' }
        KeepLast            = 100
        StartRotateOnLaunch = $false
        AutoCheckUpdates    = $true
        CurrentWallpaper    = ''
        History             = @()
        HistoryIndex        = -1
        SeenUrls            = @()
        Groups              = @()
    }
}

function Merge-Settings($base, $loaded) {
    if (-not $loaded) { return }
    foreach ($p in $loaded.PSObject.Properties) {
        if (-not $base.PSObject.Properties[$p.Name]) { continue }
        $cur = $base.$($p.Name)
        $new = $p.Value
        if ($cur -is [pscustomobject] -and $new -is [pscustomobject]) {
            Merge-Settings $cur $new
        } else {
            $base.$($p.Name) = $new
        }
    }
}

function Load-Settings {
    $defaults = Get-DefaultSettings
    if (-not (Test-Path $SettingsFile)) {
        $defaultFile = Join-Path $ScriptDir 'settings.default.json'
        if (Test-Path $defaultFile) {
            Copy-Item -LiteralPath $defaultFile -Destination $SettingsFile
        }
    }
    if (Test-Path $SettingsFile) {
        try {
            $loaded = Get-Content $SettingsFile -Raw | ConvertFrom-Json
            # legacy migration: old flat keys -> new nested Sources
            if ($loaded.PSObject.Properties.Name -contains 'Source' -and -not ($loaded.PSObject.Properties.Name -contains 'Sources')) {
                $src = "$($loaded.Source)"
                if ($defaults.Sources.PSObject.Properties.Name -contains $src) {
                    $defaults.Sources.$src.Enabled = $true
                    if ($src -in 'Wallhaven','Reddit') {
                        if ($loaded.PSObject.Properties.Name -contains 'Themes') {
                            $defaults.Sources.$src.Themes = @($loaded.Themes)
                        } elseif ($loaded.PSObject.Properties.Name -contains 'Theme') {
                            $defaults.Sources.$src.Themes = @($loaded.Theme)
                        }
                        if ($loaded.PSObject.Properties.Name -contains 'CustomThemes') {
                            $defaults.Sources.$src.CustomThemes = @($loaded.CustomThemes)
                        }
                    }
                    if ($src -eq 'Wallhaven') {
                        if ($loaded.PSObject.Properties.Name -contains 'MinFavoritesWallhaven') { $defaults.Sources.Wallhaven.MinFavorites = [int]$loaded.MinFavoritesWallhaven }
                        if ($loaded.PSObject.Properties.Name -contains 'WallhavenSafe')         { $defaults.Sources.Wallhaven.SFW          = [bool]$loaded.WallhavenSafe }
                    }
                    if ($src -eq 'Reddit' -and ($loaded.PSObject.Properties.Name -contains 'MinScoreReddit')) {
                        $defaults.Sources.Reddit.MinScore = [int]$loaded.MinScoreReddit
                    }
                }
            }
            Merge-Settings $defaults $loaded
            # Migrate old single PreviousWallpaper field into the new History list.
            if ($loaded.PSObject.Properties['PreviousWallpaper'] -and $defaults.History.Count -eq 0) {
                $prev = "$($loaded.PreviousWallpaper)"
                $cur  = "$($defaults.CurrentWallpaper)"
                $hist = New-Object System.Collections.ArrayList
                if ($prev -and (Test-Path -LiteralPath $prev)) { [void]$hist.Add($prev) }
                if ($cur  -and $cur -ne $prev -and (Test-Path -LiteralPath $cur)) { [void]$hist.Add($cur) }
                if ($hist.Count -gt 0) {
                    $defaults.History = @($hist)
                    $defaults.HistoryIndex = $hist.Count - 1
                }
            }
        } catch {
            Write-Host "Settings load error: $_"
        }
    }
    $defaults
}

function Save-Settings($s) {
    $s | ConvertTo-Json -Depth 8 | Set-Content -Path $SettingsFile -Encoding UTF8
}

# ---------- Filename helpers ----------
function To-Slug($text, [int]$maxLen = 60) {
    if (-not $text) { return '' }
    $s = "$text".ToLowerInvariant()
    # Drop bracketed/parenthesized noise (resolutions, OC tags, etc.)
    $s = $s -replace '\[[^\]]*\]', ' '
    $s = $s -replace '\([^\)]*\)', ' '
    # Separators -> _
    $s = $s -replace '[\s\-]+', '_'
    # Strip anything that's not a-z, 0-9, or _
    $s = $s -replace '[^a-z0-9_]', ''
    $s = $s -replace '_+', '_'
    $s = $s.Trim('_')
    if ($s.Length -gt $maxLen) { $s = $s.Substring(0, $maxLen).TrimEnd('_') }
    $s
}

function Url-Hash($url) {
    # SHA-1 prefix is stable across processes (unlike String.GetHashCode in PS7).
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $h = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("$url"))
        (($h | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 10)
    } finally { $sha.Dispose() }
}

# ---------- Groups ----------
function Get-Group($name) {
    foreach ($g in @($Settings.Groups)) {
        if ($g.Name -eq $name) { return $g }
    }
    $null
}

function Get-GroupNames {
    @(@($Settings.Groups) | ForEach-Object { $_.Name } | Sort-Object)
}

function New-Group($name) {
    $name = "$name".Trim()
    if (-not $name) { return $null }
    $existing = Get-Group $name
    if ($existing) { return $existing }
    $g = [pscustomobject]@{
        Name  = $name
        Paths = @()
    }
    $Settings.Groups = @(@($Settings.Groups) + $g)
    Save-Settings $Settings
    $g
}

function Remove-GroupByName($name) {
    $Settings.Groups = @(@($Settings.Groups) | Where-Object { $_.Name -ne $name })
    $Settings.Sources.Groups.Selected = @(@($Settings.Sources.Groups.Selected) | Where-Object { $_ -ne $name })
    Save-Settings $Settings
}

function Add-PathsToGroup($name, $paths) {
    $g = Get-Group $name
    if (-not $g) { $g = New-Group $name }
    $cur = @($g.Paths)
    $added = 0
    foreach ($p in @($paths)) {
        if ($p -and ($p -notin $cur)) { $cur += $p; $added++ }
    }
    $g.Paths = $cur
    Save-Settings $Settings
    $added
}

function Remove-PathsFromGroup($name, $paths) {
    $g = Get-Group $name
    if (-not $g) { return }
    $g.Paths = @($g.Paths | Where-Object { $_ -notin @($paths) })
    Save-Settings $Settings
}

function Get-SubOverride($name) {
    if (-not $Settings.Sources.Reddit.PSObject.Properties['ThemeSettings']) { return $null }
    foreach ($ts in @($Settings.Sources.Reddit.ThemeSettings)) {
        if ("$($ts.Name)" -eq "$name") { return $ts }
    }
    $null
}

function Set-SubOverride($name, $minScore, $minWidth, $sort, $allowRepeats) {
    # Pass nulls / 0 / 'global' to clear that field. If all are cleared, the entry is removed.
    $list = New-Object System.Collections.ArrayList
    foreach ($ts in @($Settings.Sources.Reddit.ThemeSettings)) {
        if ("$($ts.Name)" -ne "$name") { [void]$list.Add($ts) }
    }
    $hasAny = $false
    $entry = [pscustomobject]@{ Name = "$name" }
    if ($minScore -and [int]$minScore -gt 0)   { $entry | Add-Member -NotePropertyName MinScore     -NotePropertyValue ([int]$minScore);    $hasAny = $true }
    if ($minWidth -and [int]$minWidth -gt 0)   { $entry | Add-Member -NotePropertyName MinWidth     -NotePropertyValue ([int]$minWidth);    $hasAny = $true }
    if ($sort -and "$sort".ToLower() -ne 'global') {
        $entry | Add-Member -NotePropertyName Sort -NotePropertyValue ("$sort".ToLower())
        $hasAny = $true
    }
    if ($allowRepeats -and "$allowRepeats" -ne 'global') {
        $entry | Add-Member -NotePropertyName AllowRepeats -NotePropertyValue "$allowRepeats"
        $hasAny = $true
    }
    if ($hasAny) { [void]$list.Add($entry) }
    $Settings.Sources.Reddit.ThemeSettings = @($list)
    Save-Settings $Settings
}

function Get-PathsForSelectedGroups {
    $names = @($Settings.Sources.Groups.Selected)
    $all = New-Object System.Collections.ArrayList
    foreach ($n in $names) {
        $g = Get-Group $n
        if ($g) {
            foreach ($p in @($g.Paths)) {
                if ($p -and (Test-Path -LiteralPath $p)) { [void]$all.Add($p) }
            }
        }
    }
    @($all)
}

$Settings = Load-Settings

$ThemePresets = @{
    'Wallhaven' = @('nature','space','mountains','forest','ocean','minimalist','city','abstract','architecture','dark','sunset','autumn')
    'Reddit'    = @('wallpapers','EarthPorn','SpacePorn','CityPorn','MinimalWallpaper','ExposurePorn','VillagePorn','SkyPorn','WaterPorn','WidescreenWallpaper')
}

$StyleMap = @{
    'Fill'    = @{ WallpaperStyle = '10'; TileWallpaper = '0' }
    'Fit'     = @{ WallpaperStyle = '6';  TileWallpaper = '0' }
    'Stretch' = @{ WallpaperStyle = '2';  TileWallpaper = '0' }
    'Tile'    = @{ WallpaperStyle = '0';  TileWallpaper = '1' }
    'Center'  = @{ WallpaperStyle = '0';  TileWallpaper = '0' }
    'Span'    = @{ WallpaperStyle = '22'; TileWallpaper = '0' }
}

# ---------- Logging ----------
$Script:LogBox = $null
$Script:Footer = $null
function Log($msg) {
    $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $msg
    if ($Script:LogBox) {
        $Script:LogBox.AppendText($line + "`r`n")
        $Script:LogBox.ScrollToEnd()
    } else {
        Write-Host $line
    }
    if ($Script:Footer) { $Script:Footer.Text = $msg }
}

# ---------- Image source providers ----------
function Get-BingImages {
    $url = 'https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=en-US'
    try   { $r = Invoke-RestMethod -Uri $url -UserAgent 'Mozilla/5.0 BgCycle' -TimeoutSec 20 }
    catch { throw ("{0}  [{1}]" -f $_.Exception.Message, $url) }
    $r.images | ForEach-Object {
        $u = "https://www.bing.com$($_.url)"
        $u = $u -replace '_\d+x\d+\.jpg', '_UHD.jpg'
        [pscustomobject]@{ Url = $u; Hint = "$($_.title)" }
    }
}

function Get-WallhavenImages($query, $minW, $minH, $sfw, $minFavorites) {
    $purity = if ($sfw) { '100' } else { '110' }
    $params = @(
        "q=$([uri]::EscapeDataString($query))"
        "categories=111"
        "purity=$purity"
        "atleast=${minW}x${minH}"
        "sorting=favorites"
        "order=desc"
        "ratios=landscape"
    ) -join '&'
    $api = "https://wallhaven.cc/api/v1/search?$params"
    try   { $r = Invoke-RestMethod -Uri $api -UserAgent 'Mozilla/5.0 BgCycle' -TimeoutSec 20 }
    catch { throw ("{0}  [{1}]" -f $_.Exception.Message, $api) }
    $kept = $r.data | Where-Object { [int]$_.favorites -ge [int]$minFavorites }
    Log ("  Wallhaven '{0}': {1} of {2} pass favorites >= {3}" -f $query, $kept.Count, $r.data.Count, $minFavorites)
    $kept | ForEach-Object { [pscustomobject]@{ Url = $_.path; Hint = "$($_.id)" } }
}

function Get-WallhavenPreview($query, [int]$count = 4) {
    # Honour the user's SFW + min-favorites preferences so the sample matches what a
    # cycle would actually fetch. Skips the resolution filter (atleast=) so we get
    # a wider sample - resolution doesn't matter for a thumbnail.
    $minFav = 0
    $sfw    = $true
    if ($Script:Settings) {
        $minFav = [int]$Script:Settings.Sources.Wallhaven.MinFavorites
        $sfw    = [bool]$Script:Settings.Sources.Wallhaven.SFW
    }
    $purity = if ($sfw) { '100' } else { '110' }
    $params = @(
        "q=$([uri]::EscapeDataString($query))"
        "categories=111"
        "purity=$purity"
        "sorting=favorites"
        "order=desc"
        "ratios=landscape"
    ) -join '&'
    $api = "https://wallhaven.cc/api/v1/search?$params"
    $r = Invoke-RestMethod -Uri $api -UserAgent 'Mozilla/5.0 BgCycle' -TimeoutSec 20
    $candidates = New-Object System.Collections.ArrayList
    foreach ($w in @($r.data)) {
        if ([int]$w.favorites -lt $minFav) { continue }
        [void]$candidates.Add([pscustomobject]@{
            Title      = "$($w.id) ($($w.dimension_x)x$($w.dimension_y), $($w.favorites) favs)"
            PreviewUrl = $w.thumbs.small
            FullUrl    = $w.path
        })
    }
    if ($candidates.Count -le $count) { return $candidates }
    @(Get-Random -InputObject $candidates -Count $count)
}

function Get-RedditPreview($subreddit, [int]$count = 4) {
    # RSS feed (see Get-RedditImages for why). Previews use the source-level sort period.
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
    $t  = 'month'
    if ($Script:Settings -and $Script:Settings.Sources.Reddit.PSObject.Properties['Sort']) {
        $t = Resolve-RedditSort $Script:Settings.Sources.Reddit.Sort
    }
    $url  = "https://www.reddit.com/r/$subreddit/top.rss?t=$t&limit=50"
    $resp = Invoke-WebRequest -Uri $url -UserAgent $ua -TimeoutSec 20 -UseBasicParsing
    $text = "$($resp.Content)"
    $candidates = New-Object System.Collections.ArrayList
    foreach ($e in ([regex]::Split($text, '<entry>') | Select-Object -Skip 1)) {
        $title = ''
        $tm = [regex]::Match($e, '<title>(.*?)</title>')
        if ($tm.Success) { $title = [System.Web.HttpUtility]::HtmlDecode($tm.Groups[1].Value) }
        $im = [regex]::Match($e, 'preview\.redd\.it/([a-z0-9]+)\.(jpg|jpeg|png)', 'IgnoreCase')
        if (-not $im.Success) { continue }
        $fullUrl = "https://i.redd.it/$($im.Groups[1].Value).$($im.Groups[2].Value)"
        # Display the small signed preview.redd.it thumbnail from the feed (light + fast);
        # fall back to the full-res image if the feed didn't carry a thumbnail URL.
        $previewUrl = $null
        $pm = [regex]::Match($e, '<media:thumbnail\s+url="([^"]+)"')
        if ($pm.Success) { $previewUrl = [System.Web.HttpUtility]::HtmlDecode($pm.Groups[1].Value) }
        if (-not $previewUrl) { $previewUrl = $fullUrl }
        [void]$candidates.Add([pscustomobject]@{
            Title      = $title
            PreviewUrl = $previewUrl
            FullUrl    = $fullUrl
        })
    }
    # Random subset so consecutive clicks show different samples.
    if ($candidates.Count -le $count) { return $candidates }
    @(Get-Random -InputObject $candidates -Count $count)
}

function Load-RemoteThumb($url, [int]$width = 280) {
    # WebClient + a real browser UA. Reddit's preview CDN 403s short / bot-shaped UAs,
    # which is why our previous 'Mozilla/5.0 BgCycle' silently failed.
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36')
        $wc.Headers.Add('Accept', 'image/webp,image/avif,image/png,image/jpeg,image/*,*/*;q=0.8')
        $bytes = $wc.DownloadData($url)
        $wc.Dispose()
        $stream = New-Object System.IO.MemoryStream(,$bytes)
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption      = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.DecodePixelWidth = $width
        $bmp.StreamSource     = $stream
        $bmp.EndInit()
        $bmp.Freeze()
        $stream.Dispose()
        $bmp
    } catch {
        $short = if ($url.Length -gt 90) { $url.Substring(0, 90) + '...' } else { $url }
        Log "Thumb fetch failed: $short - $($_.Exception.Message)"
        $null
    }
}

function Resolve-RedditSort($sort) {
    # Map a stored/override value to a Reddit 'top' time window (the RSS t= param).
    # Anything unrecognised (incl. '', 'global', $null) falls back to month.
    switch ("$sort".ToLower()) {
        'hour'  { 'hour' }
        'day'   { 'day' }
        'week'  { 'week' }
        'month' { 'month' }
        'year'  { 'year' }
        'all'   { 'all' }
        default { 'month' }
    }
}

function Get-RedditToken($clientId) {
    # Userless (application-only) OAuth token from an installed-app client id: no login, no
    # secret, no password - just the client id + a random device id. The token lasts ~24h and
    # lets us read public listings from oauth.reddit.com, the surface Reddit has said
    # authenticated access will keep working on.
    if (-not $clientId) { return $null }
    $ua   = 'BgCycle/1.0 (wallpaper cycler)'
    $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${clientId}:"))
    $body = @{
        grant_type = 'https://oauth.reddit.com/grants/installed_client'
        device_id  = ([guid]::NewGuid()).ToString('N')
    }
    $r = Invoke-RestMethod -Uri 'https://www.reddit.com/api/v1/access_token' -Method Post `
            -Headers @{ Authorization = "Basic $pair" } -Body $body -UserAgent $ua -TimeoutSec 20
    "$($r.access_token)"
}

function Get-RedditImages($subreddit, $minW, $minH, $minScore, $sort, $clientId, [bool]$exactRes = $false) {
    # Primary: authenticated OAuth (oauth.reddit.com) when a client id is configured - full
    # JSON incl. score + dimensions, on the surface Reddit pledged not to break. Fallback: the
    # unauthenticated RSS feed (no score, best-effort resolution from titles), so a revoked or
    # expired client id degrades gracefully instead of breaking the source entirely.
    if ($clientId) {
        try {
            $token = Get-RedditToken $clientId
            if ($token) {
                return (Get-RedditImagesOAuth -subreddit $subreddit -minW $minW -minH $minH -minScore $minScore -sort $sort -token $token -exactRes:$exactRes)
            }
            Log "  Reddit: OAuth returned no token; using RSS fallback."
        } catch {
            Log ("  Reddit OAuth failed ({0}); using RSS fallback." -f $_.Exception.Message)
        }
    }
    Get-RedditImagesRss -subreddit $subreddit -minW $minW -minH $minH -sort $sort -exactRes:$exactRes
}

function Get-RedditImagesOAuth($subreddit, $minW, $minH, $minScore, $sort, $token, [bool]$exactRes = $false) {
    $ua  = 'BgCycle/1.0 (wallpaper cycler)'
    $t   = Resolve-RedditSort $sort
    $url = "https://oauth.reddit.com/r/$subreddit/top?t=$t&limit=100&raw_json=1"
    try   { $r = Invoke-RestMethod -Uri $url -Headers @{ Authorization = "Bearer $token" } -UserAgent $ua -TimeoutSec 20 }
    catch { throw ("{0}  [{1}]" -f $_.Exception.Message, $url) }

    if ($exactRes) {
        # Per-subreddit override: use the values verbatim, no fudge.
        $resW = [int]$minW
        $resH = [int]$minH
    } else {
        # Reddit content is typically 1080p-4K, rarely 5K+. Softer floor than the user's
        # primary monitor target - Windows upscales acceptably.
        $resW = [Math]::Max(1920, [int]($minW * 0.75))
        $resH = [Math]::Max(1080, [int]($minH * 0.75))
    }

    $list = New-Object System.Collections.ArrayList
    $seen = 0; $score = 0; $res = 0
    foreach ($p in $r.data.children.data) {
        if ($p.over_18) { continue }
        if ($p.is_gallery) { continue }
        $seen++
        if ([int]$p.score -lt [int]$minScore) { continue }
        $score++
        $imgUrl = $null
        $sw = 0; $sh = 0
        if ($p.preview -and $p.preview.images) {
            $sw = [int]$p.preview.images[0].source.width
            $sh = [int]$p.preview.images[0].source.height
        }
        # Prefer the original posted URL (i.redd.it / Imgur full-res)
        if ($p.url -match '\.(jpg|jpeg|png)(\?.*)?$') {
            $imgUrl = $p.url
        } elseif ($p.preview -and $p.preview.images) {
            $imgUrl = [System.Web.HttpUtility]::HtmlDecode($p.preview.images[0].source.url)
        }
        if (-not $imgUrl) { continue }
        if ($sw -gt 0 -and ($sw -lt $resW -or $sh -lt $resH)) { continue }
        $res++
        [void]$list.Add([pscustomobject]@{ Url = $imgUrl; Hint = "$($p.title)" })
    }
    Log ("  Reddit r/{0} (oauth, top/{1}): {2} posts, {3} pass score >= {4}, {5} also pass res >= {6}x{7}" -f $subreddit, $t, $seen, $score, $minScore, $res, $resW, $resH)
    $list
}

function Get-RedditImagesRss($subreddit, $minW, $minH, $sort, [bool]$exactRes = $false) {
    # Unauthenticated fallback. The RSS feed isn't behind the JS challenge and needs no auth,
    # but carries no score (MinScore can't be enforced) - top.rss is already sorted best-first
    # so the feed is still high-quality. The full-res original lives at i.redd.it/<id>.<ext>,
    # where <id> is the same media id used in the preview.redd.it thumbnails in each entry.
    $ua  = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
    $t   = Resolve-RedditSort $sort
    $url = "https://www.reddit.com/r/$subreddit/top.rss?t=$t&limit=100"
    try   { $resp = Invoke-WebRequest -Uri $url -UserAgent $ua -TimeoutSec 20 -UseBasicParsing }
    catch { throw ("{0}  [{1}]" -f $_.Exception.Message, $url) }
    $text = "$($resp.Content)"

    if ($exactRes) {
        $resW = [int]$minW
        $resH = [int]$minH
    } else {
        $resW = [Math]::Max(1920, [int]($minW * 0.75))
        $resH = [Math]::Max(1080, [int]($minH * 0.75))
    }

    $list = New-Object System.Collections.ArrayList
    $seen = 0; $noDim = 0
    foreach ($e in ([regex]::Split($text, '<entry>') | Select-Object -Skip 1)) {
        $seen++
        $title = ''
        $tm = [regex]::Match($e, '<title>(.*?)</title>')
        if ($tm.Success) { $title = [System.Web.HttpUtility]::HtmlDecode($tm.Groups[1].Value) }
        $im = [regex]::Match($e, 'preview\.redd\.it/([a-z0-9]+)\.(jpg|jpeg|png)', 'IgnoreCase')
        if (-not $im.Success) { continue }   # gallery / externally-hosted - no reddit media id
        $imgUrl = "https://i.redd.it/$($im.Groups[1].Value).$($im.Groups[2].Value)"
        # Resolution: parse a WxH tag from the title when present (e.g. [1920x1080], (1600 x 1280)).
        $dm = [regex]::Match($title, '(\d{3,5})\s*[xX]\s*(\d{3,5})')
        if ($dm.Success) {
            if ([int]$dm.Groups[1].Value -lt $resW -or [int]$dm.Groups[2].Value -lt $resH) { continue }
        } else {
            $noDim++   # no size tag in title - keep it (can't tell), let dedup/download decide
        }
        [void]$list.Add([pscustomobject]@{ Url = $imgUrl; Hint = $title })
    }
    Log ("  Reddit r/{0} (rss, top/{1}): {2} items, {3} kept (res>= {4}x{5}, {6} untagged). Score filter N/A via RSS." -f $subreddit, $t, $seen, $list.Count, $resW, $resH, $noDim)
    $list
}

# ---------- Download / apply ----------
function Ensure-Folder($path) {
    if (-not (Test-Path $path)) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
}

function Download-Image($url, $folder, $source = '', $hint = '', $alsoCheck = @()) {
    Ensure-Folder $folder
    $ext = [System.IO.Path]::GetExtension(($url -replace '\?.*$',''))
    if ([string]::IsNullOrWhiteSpace($ext)) { $ext = '.jpg' }
    $ext = $ext.ToLower()

    # Hashes for dedup. SHA-1 prefix = stable (used by new filenames).
    # Legacy = String.GetHashCode (used by older filenames pre-readable-rename).
    $sha    = Url-Hash $url
    $legacy = ([Math]::Abs($url.GetHashCode())).ToString()

    $searchFolders = @($folder) + @($alsoCheck) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
    foreach ($f in $searchFolders) {
        $hit = Get-ChildItem -LiteralPath $f -File -ErrorAction SilentlyContinue |
            Where-Object {
                $b = $_.BaseName
                $b -match ('_' + [regex]::Escape($sha) + '$') -or
                $b -match ('_' + [regex]::Escape($legacy) + '$')
            } |
            Select-Object -First 1
        if ($hit) {
            Log "Already have this image: $($hit.Name)"
            return $hit.FullName
        }
    }

    $slug = To-Slug $hint 40
    $srcPart = if ($source) { "$($source.ToLower())_" } else { '' }
    if ($slug) {
        $name = "${srcPart}${slug}_${sha}${ext}"
    } else {
        $name = "${srcPart}${sha}${ext}"
    }
    $dest = Join-Path $folder $name
    # Browser UA: i.redd.it and some other image CDNs 403 short / bot-shaped UAs.
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
    Invoke-WebRequest -Uri $url -OutFile $dest -UserAgent $ua -TimeoutSec 60
    $dest
}

function Trim-Folder($folder, $keep) {
    if ($keep -le 0) { return }
    if (-not (Test-Path -LiteralPath $folder)) { return }
    Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.jpg','.jpeg','.png' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip $keep |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

$Script:CurrentWallpaper = $null

$Script:HistoryMax = 100

function Update-NavButtons {
    if ($Script:BtnPrev) { $Script:BtnPrev.IsEnabled = ($Settings.HistoryIndex -gt 0) }
    if ($Script:BtnNext) { $Script:BtnNext.IsEnabled = $true }   # at end => fetch new
}

function Set-Wallpaper($path, $style, $NavigateToIndex = $null) {
    $sm = $StyleMap[$style]
    $key = 'HKCU:\Control Panel\Desktop'
    Set-ItemProperty -Path $key -Name WallpaperStyle -Value $sm.WallpaperStyle
    Set-ItemProperty -Path $key -Name TileWallpaper  -Value $sm.TileWallpaper
    [BgCycle.Native]::SystemParametersInfo($SPI_SETDESKWALLPAPER, 0, $path, $SPIF_UPDATE) | Out-Null

    if ($null -ne $NavigateToIndex) {
        # Navigation through existing history; just move the pointer.
        $Settings.HistoryIndex = [int]$NavigateToIndex
    } else {
        # New wallpaper: drop any forward branch, append, cap.
        $hist = @($Settings.History)
        if ($hist.Count -gt 0 -and $Settings.HistoryIndex -lt ($hist.Count - 1) -and $Settings.HistoryIndex -ge -1) {
            $end = [Math]::Max(-1, $Settings.HistoryIndex)
            if ($end -ge 0) { $hist = @($hist[0..$end]) } else { $hist = @() }
        }
        if ($hist.Count -eq 0 -or $hist[-1] -ne $path) { $hist = @($hist) + $path }
        if ($hist.Count -gt $Script:HistoryMax) {
            $hist = @($hist[($hist.Count - $Script:HistoryMax)..($hist.Count - 1)])
        }
        $Settings.History = $hist
        $Settings.HistoryIndex = $hist.Count - 1
    }

    $Script:CurrentWallpaper = $path
    $Settings.CurrentWallpaper = $path
    try { Save-Settings $Settings } catch {}
    if ($Script:BtnFavorite) { $Script:BtnFavorite.IsEnabled = $true }
    if ($Script:BtnDiscard)  { $Script:BtnDiscard.IsEnabled  = $true }
    if ($Script:BtnReveal)   { $Script:BtnReveal.IsEnabled   = $true }
    Update-NavButtons
    Update-FavoriteButtonIcon
    # Any wallpaper change resets the rotation countdown so manual picks don't get
    # immediately replaced by an auto-cycle that was about to fire. Also re-applies
    # IntervalMin in case the user updated it after starting rotation - DispatcherTimer
    # caches Interval at Start(), Stop+Start alone wouldn't pick up edits.
    if ($Script:RotationActive -and $Script:timer) {
        $Script:timer.Stop()
        $Script:timer.Interval = [TimeSpan]::FromMinutes($Settings.IntervalMin)
        $Script:timer.Start()
        $Script:NextRun = (Get-Date).AddMinutes($Settings.IntervalMin)
    }
    Log "Wallpaper set: $(Split-Path -Leaf $path) [$style]"
}

function Resolve-PathSafe($p) {
    try { (Resolve-Path -LiteralPath $p -ErrorAction Stop).Path } catch { $null }
}

function Test-CurrentIsFavorite {
    param([switch]$Debug)
    if (-not $Script:CurrentWallpaper) {
        if ($Debug) { Log "Test-CurrentIsFavorite: no CurrentWallpaper" }
        return $false
    }
    if (-not (Test-Path -LiteralPath $Script:CurrentWallpaper)) {
        if ($Debug) { Log "Test-CurrentIsFavorite: CurrentWallpaper missing on disk: $Script:CurrentWallpaper" }
        return $false
    }
    $favFolder = Resolve-PathSafe $Settings.FavoritesFolder
    if (-not $favFolder) {
        if ($Debug) { Log "Test-CurrentIsFavorite: FavoritesFolder unresolved: $($Settings.FavoritesFolder)" }
        return $false
    }
    $curFolder = Resolve-PathSafe (Split-Path -Parent $Script:CurrentWallpaper)
    if ($Debug) { Log "Test-CurrentIsFavorite: cur='$curFolder' fav='$favFolder'" }
    if ($curFolder -eq $favFolder) { return $true }
    $candidate = Join-Path $Settings.FavoritesFolder (Split-Path -Leaf $Script:CurrentWallpaper)
    $exists = Test-Path -LiteralPath $candidate
    if ($Debug) { Log "Test-CurrentIsFavorite: candidate='$candidate' exists=$exists" }
    return $exists
}

function Update-FavoriteButtonIcon {
    if (-not $Script:BtnFavorite) { return }
    $isFav = Test-CurrentIsFavorite
    # String, not [char] - TemplateBinding -> TextBlock.Text needs a string, and
    # WPF's implicit Char -> String conversion doesn't render the glyph reliably.
    $Script:BtnFavorite.Tag = if ($isFav) { "$([char]0xE735)" } else { "$([char]0xE734)" }
}

function Favorite-Current($s) {
    if (-not $Script:CurrentWallpaper -or -not (Test-Path $Script:CurrentWallpaper)) {
        Log "No current wallpaper to favorite."; return
    }
    Ensure-Folder $s.FavoritesFolder
    $name = Split-Path -Leaf $Script:CurrentWallpaper
    $dest = Join-Path $s.FavoritesFolder $name
    $curFolder = Resolve-PathSafe (Split-Path -Parent $Script:CurrentWallpaper)
    $favFolder = Resolve-PathSafe $s.FavoritesFolder
    if ($curFolder -eq $favFolder) {
        # Current wallpaper IS the favorite file - removing it would delete the active wallpaper.
        Log "Current wallpaper lives in Favorites; use Discard or move it manually."
        return
    }
    if (Test-Path $dest) {
        Remove-Item -LiteralPath $dest -Force
        Update-FavoriteButtonIcon
        Log "Un-favorited: $name"
        return
    }
    Copy-Item -LiteralPath $Script:CurrentWallpaper -Destination $dest
    Update-FavoriteButtonIcon
    Log "Favorited: $name"
}

function Discard-Current($s) {
    if (-not $Script:CurrentWallpaper -or -not (Test-Path $Script:CurrentWallpaper)) {
        Log "No current wallpaper to discard."; return
    }
    $curFolder = Resolve-PathSafe (Split-Path -Parent $Script:CurrentWallpaper)
    $saveFolder = Resolve-PathSafe $s.SaveFolder
    $favFolder  = Resolve-PathSafe $s.FavoritesFolder
    if ($curFolder -eq $favFolder) {
        Log "Refusing to discard a favorite. Move it manually if needed."; return
    }
    if ($curFolder -ne $saveFolder) {
        Log "Discard only works on BgCycle's save folder."; return
    }
    $name = Split-Path -Leaf $Script:CurrentWallpaper
    Remove-Item -LiteralPath $Script:CurrentWallpaper -Force -ErrorAction SilentlyContinue
    Log "Discarded: $name"
    $Script:CurrentWallpaper = $null
    Cycle-Once-Async $s
}

function Get-LocalImages($folders) {
    $list = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    foreach ($f in $folders) {
        if (-not $f -or -not (Test-Path -LiteralPath $f)) { continue }
        Get-ChildItem -LiteralPath $f -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in '.jpg','.jpeg','.png' } |
            ForEach-Object { $list.Add($_) }
    }
    $list
}

# ---------- Async cycle (runs network work in a background runspace) ----------
$Script:CycleInProgress = $false
$Script:CycleSync = [hashtable]::Synchronized(@{
    Logs           = (New-Object System.Collections.ArrayList)
    Status         = 'idle'   # idle | running | done | error
    ResultPath     = $null
    PickedUrl      = $null
    NewCycleIndex  = $null
})
$Script:CycleRunspace = $null
$Script:CyclePS       = $null
$Script:CycleHandle   = $null
$Script:CyclePoll     = $null
$Script:CycleSettings = $null

function Cycle-Once-Async($s, $forceSource = $null) {
    if ($Script:CycleInProgress) { Log "Cycle already running - ignoring."; return }
    $Script:CycleInProgress = $true
    [void]$Script:CycleSync.Logs.Clear()
    $Script:CycleSync.Status = 'running'
    $Script:CycleSync.ResultPath = $null
    $Script:CycleSync.PickedUrl = $null
    $Script:CycleSync.NewCycleIndex = $null
    $Script:CycleSettings = $s

    if ($BtnNow)        { $BtnNow.IsEnabled = $false }
    if ($DotStatus)     { Set-StatusDot '#D4A843' }

    # Build an InitialSessionState that injects the network helpers and an in-runspace
    # Log() that pushes to the synchronized list (so calls inside Get-WallhavenImages etc. work).
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($fnName in 'Get-BingImages','Get-WallhavenImages','Get-RedditImages','Get-RedditImagesOAuth','Get-RedditImagesRss','Get-RedditToken','Resolve-RedditSort','Download-Image','Ensure-Folder','Get-LocalImages','To-Slug','Url-Hash') {
        $def = (Get-Item "function:$fnName").Definition
        $entry = New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry($fnName, $def)
        $iss.Commands.Add($entry)
    }
    $logDef = 'param($msg) [void]$sync.Logs.Add($msg)'
    $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry('Log', $logDef)))

    $rs = [runspacefactory]::CreateRunspace($iss)
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('sync', $Script:CycleSync)
    $rs.SessionStateProxy.SetVariable('s', $s)
    $rs.SessionStateProxy.SetVariable('forceSource', $forceSource)

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        $ProgressPreference = 'SilentlyContinue'
        try {
            $enabled = @()
            if ($forceSource) {
                $enabled = @($forceSource)
            } else {
                if ($s.Sources.Bing.Enabled)      { $enabled += 'Bing' }
                if ($s.Sources.Wallhaven.Enabled) { $enabled += 'Wallhaven' }
                if ($s.Sources.Reddit.Enabled)    { $enabled += 'Reddit' }
                if ($s.Sources.Favorites.Enabled) { $enabled += 'Favorites' }
                if ($s.Sources.Groups.Enabled)    { $enabled += 'Groups' }
                if ($enabled.Count -eq 0) { Log "No sources enabled."; $sync.Status = 'done'; return }
            }

            $tried = @{}
            $failedUrls   = New-Object System.Collections.ArrayList
            $dlFailures   = 0
            $maxDlFailures = 3
            while ($true) {
                $remaining = @($enabled | Where-Object { -not $tried.ContainsKey($_) })
                if ($remaining.Count -eq 0) {
                    Log "Tried every enabled source; nothing usable came back."
                    $sync.Status = 'done'
                    return
                }
                $src = if ($forceSource) { $forceSource } else { Get-Random -InputObject $remaining }
                $tried[$src] = $true
                $tag = if ($forceSource) { '(manual)' } elseif ($enabled.Count -gt 1) { "(of $($enabled.Count) enabled)" } else { '' }
                Log ("Source: $src $tag").Trim()

                if ($src -eq 'Favorites') {
                    $files = Get-LocalImages @($s.FavoritesFolder)
                    if ($files.Count -eq 0) {
                        Log "Favorites folder is empty."
                        if ($forceSource) { $sync.Status = 'done'; return }
                        continue
                    }
                    $pick = Get-Random -InputObject $files
                    $sync.ResultPath = $pick.FullName
                    $sync.Status = 'done'
                    return
                }

                if ($src -eq 'Groups') {
                    $names = @($s.Sources.Groups.Selected)
                    if ($names.Count -eq 0) {
                        Log "No groups selected."
                        if ($forceSource) { $sync.Status = 'done'; return }
                        continue
                    }
                    $allPaths = New-Object System.Collections.ArrayList
                    foreach ($n in $names) {
                        $g = $null
                        foreach ($cand in @($s.Groups)) { if ($cand.Name -eq $n) { $g = $cand; break } }
                        if ($g) {
                            foreach ($p in @($g.Paths)) {
                                if ($p -and (Test-Path -LiteralPath $p)) { [void]$allPaths.Add($p) }
                            }
                        }
                    }
                    if ($allPaths.Count -eq 0) {
                        Log "Selected groups have no valid images."
                        if ($forceSource) { $sync.Status = 'done'; return }
                        continue
                    }
                    $mode = "$($s.Sources.Groups.Mode)"
                    if ($mode -eq 'cycle') {
                        $idx = [int]$s.Sources.Groups.CycleIndex
                        if ($idx -lt 0 -or $idx -ge $allPaths.Count) { $idx = 0 }
                        $sync.ResultPath = $allPaths[$idx]
                        $sync.NewCycleIndex = ($idx + 1) % $allPaths.Count
                        Log ("Groups (cycle {0}/{1}): {2}" -f ($idx + 1), $allPaths.Count, (Split-Path -Leaf $allPaths[$idx]))
                    } else {
                        $sync.ResultPath = Get-Random -InputObject @($allPaths)
                        Log ("Groups (random of {0})" -f $allPaths.Count)
                    }
                    $sync.Status = 'done'
                    return
                }

                # Bing / Wallhaven / Reddit. The listing fetch and the image download
                # are wrapped in one try below: a hard failure from either (e.g. a 403
                # from the listing API or the image host) re-runs the whole randomized
                # pick up to $maxDlFailures times before giving up.
                $cfg = $s.Sources.$src
                $items = @()
                $subOverride = $null
                $sync.PickedUrl = $null
                try {
                switch ($src) {
                    'Bing' { $items = @(Get-BingImages) }
                    'Wallhaven' {
                        $themes = @($cfg.Themes)
                        if ($themes.Count -eq 0) {
                            Log "No themes selected for Wallhaven."
                            if ($forceSource) { $sync.Status = 'done'; return }
                            continue
                        }
                        $theme = Get-Random -InputObject $themes
                        Log "Theme: $theme"
                        $items = @(Get-WallhavenImages -query $theme -minW $s.MinWidth -minH $s.MinHeight -sfw $cfg.SFW -minFavorites $cfg.MinFavorites)
                    }
                    'Reddit' {
                        $themes = @($cfg.Themes)
                        if ($themes.Count -eq 0) {
                            Log "No subreddits selected for Reddit."
                            if ($forceSource) { $sync.Status = 'done'; return }
                            continue
                        }
                        $theme = Get-Random -InputObject $themes
                        Log "Subreddit: r/$theme"

                        # Per-subreddit overrides (MinScore / MinWidth / Sort / AllowRepeats).
                        # MinScore is enforced on the OAuth path; ignored on the RSS fallback.
                        if ($cfg.PSObject.Properties['ThemeSettings']) {
                            foreach ($ts in @($cfg.ThemeSettings)) {
                                if ("$($ts.Name)" -eq $theme) { $subOverride = $ts; break }
                            }
                        }
                        $globalSort  = if ($cfg.PSObject.Properties['Sort']) { "$($cfg.Sort)" } else { 'month' }
                        $rdClientId  = if ($cfg.PSObject.Properties['ClientId']) { "$($cfg.ClientId)" } else { '' }
                        $effMinScore = [int]$cfg.MinScore
                        $effMinW = [int]$s.MinWidth
                        $effMinH = [int]$s.MinHeight
                        $exactRes = $false
                        $effSort = $globalSort
                        if ($subOverride) {
                            if ($subOverride.PSObject.Properties['MinScore'] -and $subOverride.MinScore) {
                                $effMinScore = [int]$subOverride.MinScore
                            }
                            if ($subOverride.PSObject.Properties['MinWidth'] -and $subOverride.MinWidth) {
                                $effMinW  = [int]$subOverride.MinWidth
                                if ([int]$s.MinWidth -gt 0) {
                                    $effMinH = [int]([int]$s.MinHeight * ($effMinW / [double]$s.MinWidth))
                                }
                                $exactRes = $true
                            }
                            if ($subOverride.PSObject.Properties['Sort']) {
                                $so = "$($subOverride.Sort)".ToLower()
                                if ($so -and $so -ne 'global') { $effSort = $so }
                            }
                            $bits = @()
                            if ($effMinScore -ne [int]$cfg.MinScore) { $bits += "score>=$effMinScore" }
                            if ($exactRes) { $bits += "res>=${effMinW}x${effMinH}" }
                            if ("$effSort" -ne "$globalSort") { $bits += "sort=$effSort" }
                            if ($bits.Count -gt 0) { Log ("  (per-sub override: {0})" -f ($bits -join ', ')) }
                        }
                        $items = @(Get-RedditImages -subreddit $theme -minW $effMinW -minH $effMinH -minScore $effMinScore -sort $effSort -clientId $rdClientId -exactRes:$exactRes)
                    }
                }

                if ($items.Count -eq 0) {
                    Log "No images returned from $src."
                    if ($forceSource) { $sync.Status = 'done'; return }
                    continue
                }

                # Dedup against existing files (new SHA-1 prefix and legacy GetHashCode names).
                $existingHashes = @{}
                foreach ($folderPath in @($s.SaveFolder, $s.FavoritesFolder)) {
                    if ($folderPath -and (Test-Path -LiteralPath $folderPath)) {
                        Get-ChildItem -LiteralPath $folderPath -File -ErrorAction SilentlyContinue | ForEach-Object {
                            if ($_.BaseName -match '_([0-9a-fA-F]+)$') { $existingHashes[$matches[1]] = $true }
                        }
                    }
                }
                $seen = @($s.SeenUrls) + @($failedUrls)
                $candidate = @($items | Where-Object {
                    if ($_.Url -in $seen) { return $false }
                    $shaH = Url-Hash $_.Url
                    $legH = ([Math]::Abs($_.Url.GetHashCode())).ToString()
                    -not ($existingHashes.ContainsKey($shaH) -or $existingHashes.ContainsKey($legH))
                })
                if ($candidate.Count -eq 0) {
                    # Resolve effective allow-repeats: per-sub override wins, else source-level setting, else default true.
                    $allowRepeat = $true
                    if ($cfg.PSObject.Properties['AllowRepeats']) { $allowRepeat = [bool]$cfg.AllowRepeats }
                    if ($subOverride -and $subOverride.PSObject.Properties['AllowRepeats']) {
                        $rs = "$($subOverride.AllowRepeats)".ToLower()
                        if ($rs -eq 'yes')     { $allowRepeat = $true }
                        elseif ($rs -eq 'no')  { $allowRepeat = $false }
                    }
                    if ($allowRepeat) {
                        $candidate = @($items | Where-Object { $_.Url -notin @($failedUrls) })
                        if ($candidate.Count -eq 0) {
                            Log "All candidate URLs already failed this cycle; trying another source."
                            if ($forceSource) { $sync.Status = 'error'; return }
                            continue
                        }
                        Log ("All {0} candidate URLs already downloaded; allowing repeat." -f $items.Count)
                    } else {
                        Log ("All {0} candidate URLs already downloaded; 'Allow repeats' off, trying another source." -f $items.Count)
                        if ($forceSource) { $sync.Status = 'done'; return }
                        continue
                    }
                } elseif ($candidate.Count -lt $items.Count) {
                    Log ("Skipping {0} URL(s) already downloaded; {1} fresh." -f ($items.Count - $candidate.Count), $candidate.Count)
                }
                $pick = Get-Random -InputObject $candidate
                $sync.PickedUrl = $pick.Url
                Log "Downloading..."
                $file = Download-Image -url $pick.Url -folder $s.SaveFolder -source $src -hint $pick.Hint -alsoCheck @($s.FavoritesFolder)
                $sync.ResultPath = $file
                $sync.Status = 'done'
                return
                } catch {
                    # Hard failure in this source's listing fetch or image download.
                    # The listing helpers append the failing URL to their thrown message
                    # in trailing [brackets]; for a download failure PickedUrl is set, so
                    # we surface that URL ourselves and skip it on the retry.
                    $dlFailures++
                    $failUrl = "$($sync.PickedUrl)"
                    if ($failUrl) { [void]$failedUrls.Add($failUrl) }
                    Log ("ERROR: fetch failed (attempt {0} of {1}): {2}" -f $dlFailures, $maxDlFailures, $_.Exception.Message)
                    if ($failUrl) { Log ("  URL: {0}" -f $failUrl) }
                    if ($dlFailures -ge $maxDlFailures) {
                        Log ("Giving up after {0} failed attempt(s) - likely not specific to one URL." -f $maxDlFailures)
                        $sync.Status = 'error'
                        return
                    }
                    if ($forceSource) { $sync.Status = 'error'; return }
                    Log "Retrying with a different image..."
                    $tried = @{}   # reset so the retry re-randomizes across all enabled sources
                    $sync.PickedUrl = $null
                    continue
                }
            }
        } catch {
            Log "ERROR: $($_.Exception.Message)"
            $sync.Status = 'error'
        }
    })

    $Script:CycleRunspace = $rs
    $Script:CyclePS       = $ps
    $Script:CycleHandle   = $ps.BeginInvoke()

    $poll = New-Object System.Windows.Threading.DispatcherTimer
    $poll.Interval = [TimeSpan]::FromMilliseconds(150)
    $poll.add_Tick({
        # Drain log buffer onto the UI thread.
        while ($Script:CycleSync.Logs.Count -gt 0) {
            $msg = $Script:CycleSync.Logs[0]
            [void]$Script:CycleSync.Logs.RemoveAt(0)
            Log $msg
        }
        if ($Script:CycleSync.Status -ne 'running') {
            $Script:CyclePoll.Stop()
            try { [void]$Script:CyclePS.EndInvoke($Script:CycleHandle) } catch {}
            try { $Script:CyclePS.Dispose() } catch {}
            try { $Script:CycleRunspace.Close() } catch {}
            $Script:CyclePS = $null
            $Script:CycleRunspace = $null
            $Script:CycleHandle = $null
            $Script:CyclePoll = $null
            $sCur = $Script:CycleSettings
            if ($Script:CycleSync.ResultPath) {
                Set-Wallpaper -path $Script:CycleSync.ResultPath -style $sCur.Style
                Trim-Folder -folder $sCur.SaveFolder -keep $sCur.KeepLast
                if ($Script:CycleSync.PickedUrl) {
                    $seen = @($sCur.SeenUrls)
                    if ($Script:CycleSync.PickedUrl -notin $seen) {
                        $seen += $Script:CycleSync.PickedUrl
                        $maxSeen = 500
                        if ($seen.Count -gt $maxSeen) {
                            $seen = @($seen[($seen.Count - $maxSeen)..($seen.Count - 1)])
                        }
                        $sCur.SeenUrls = $seen
                        try { Save-Settings $sCur } catch {}
                    }
                }
                if ($null -ne $Script:CycleSync.NewCycleIndex) {
                    $sCur.Sources.Groups.CycleIndex = [int]$Script:CycleSync.NewCycleIndex
                    try { Save-Settings $sCur } catch {}
                }
            }
            $Script:CycleInProgress = $false
            if ($BtnNow) { $BtnNow.IsEnabled = $true }
            if ($Script:RotationActive) { Set-StatusDot '#70C48A' } else { Set-StatusDot '#555555' }
        }
    })
    $Script:CyclePoll = $poll
    $poll.Start()
}

function Apply-RandomLocal($s) {
    $files = Get-LocalImages @($s.SaveFolder, $s.FavoritesFolder)
    if ($files.Count -eq 0) { Log "No local images found."; return }
    $pick = Get-Random -InputObject $files
    Set-Wallpaper -path $pick.FullName -style $s.Style
}

# ---------- WPF GUI ----------
[xml]$Xaml = @'
<Window
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="BgCycle"
    Height="1060" Width="780"
    MinHeight="700" MinWidth="700"
    Background="#0F1923"
    WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <Style x:Key="BaseBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Margin" Value="3,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center">
                <TextBlock x:Name="Icon" Text="{TemplateBinding Tag}"
                           FontFamily="Segoe MDL2 Assets" FontSize="14"
                           Foreground="{TemplateBinding Foreground}"
                           VerticalAlignment="Center" Margin="0,0,8,0"/>
                <ContentPresenter VerticalAlignment="Center"
                                  TextElement.FontWeight="{TemplateBinding FontWeight}"/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="Tag" Value="{x:Null}">
                <Setter TargetName="Icon" Property="Visibility" Value="Collapsed"/>
              </Trigger>
              <Trigger Property="Tag" Value="">
                <Setter TargetName="Icon" Property="Visibility" Value="Collapsed"/>
              </Trigger>
              <Trigger Property="Content" Value="{x:Null}">
                <Setter TargetName="Icon" Property="Margin" Value="0"/>
              </Trigger>
              <Trigger Property="Content" Value="">
                <Setter TargetName="Icon" Property="Margin" Value="0"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="SmallBtn" TargetType="Button" BasedOn="{StaticResource BaseBtn}">
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Padding" Value="10,5"/>
    </Style>
    <Style x:Key="DarkInput" TargetType="TextBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="CaretBrush" Value="White"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style x:Key="DarkCheck" TargetType="CheckBox">
      <Setter Property="Foreground" Value="#B0BEC5"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style x:Key="EnableCheck" TargetType="CheckBox" BasedOn="{StaticResource DarkCheck}">
      <Setter Property="Foreground" Value="#D4A843"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="Bold"/>
    </Style>
    <Style x:Key="DarkCombo" TargetType="ComboBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="ItemContainerStyle">
        <Setter.Value>
          <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#1A2736"/>
            <Setter Property="Foreground" Value="#D0D8E4"/>
            <Setter Property="Padding" Value="8,5"/>
            <Style.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
                <Setter Property="Foreground" Value="#D4A843"/>
              </Trigger>
            </Style.Triggers>
          </Style>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton x:Name="toggleButton"
                Background="{TemplateBinding Background}"
                BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="{TemplateBinding BorderThickness}"
                IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"
                Focusable="false" ClickMode="Press">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}">
                      <Grid>
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition/>
                          <ColumnDefinition Width="22"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="1" BorderBrush="#2A3E55" BorderThickness="1,0,0,0">
                          <Path Fill="#D0D8E4" HorizontalAlignment="Center" VerticalAlignment="Center"
                                Data="M 0 0 L 4 4 L 8 0 Z"/>
                        </Border>
                      </Grid>
                    </Border>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter
                Content="{TemplateBinding SelectionBoxItem}"
                ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                HorizontalAlignment="Left"
                VerticalAlignment="Center"
                Margin="{TemplateBinding Padding}"
                IsHitTestVisible="false"
                TextBlock.Foreground="{TemplateBinding Foreground}"/>
              <Popup x:Name="PART_Popup"
                IsOpen="{TemplateBinding IsDropDownOpen}"
                Placement="Bottom"
                AllowsTransparency="true"
                Focusable="false"
                MinWidth="{Binding ActualWidth, ElementName=toggleButton}">
                <Border Background="#1A2736" BorderBrush="#2A3E55" BorderThickness="1"
                        MaxHeight="{TemplateBinding MaxDropDownHeight}">
                  <ScrollViewer>
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="ThemeList" TargetType="ListBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="2"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="ItemContainerStyle">
        <Setter.Value>
          <Style TargetType="ListBoxItem">
            <Setter Property="Padding" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="Template">
              <Setter.Value>
                <ControlTemplate TargetType="ListBoxItem">
                  <Border x:Name="Bd" Background="Transparent">
                    <ContentPresenter HorizontalAlignment="Stretch"/>
                  </Border>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                      <Setter TargetName="Bd" Property="Background" Value="#1E3348"/>
                    </Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </Setter.Value>
            </Setter>
          </Style>
        </Setter.Value>
      </Setter>
      <Setter Property="ItemTemplate">
        <Setter.Value>
          <DataTemplate>
            <CheckBox Content="{Binding Name}" IsChecked="{Binding IsChecked, Mode=TwoWay}"
                      HorizontalAlignment="Stretch" HorizontalContentAlignment="Left"
                      Padding="6,3" Foreground="#D0D8E4" FontSize="12" Cursor="Hand"/>
          </DataTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="SectionHead" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#D4A843"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Margin" Value="0,8,0,6"/>
    </Style>
    <Style x:Key="FieldLabel" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#8DA4B5"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
    </Style>
    <Style x:Key="LinkBtn" TargetType="Button">
      <Setter Property="Foreground" Value="#A0C4E0"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="4,0"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <TextBlock x:Name="Tb" Text="{TemplateBinding Content}"
                       Foreground="{TemplateBinding Foreground}"
                       TextDecorations="Underline" Cursor="Hand" Padding="{TemplateBinding Padding}"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Tb" Property="Foreground" Value="#D4A843"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="HintText" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#607080"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Margin" Value="0,4,0,0"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="#1A2A3A"/>
      <Setter Property="Foreground" Value="#C0CDD8"/>
      <Setter Property="BorderBrush" Value="#2A4A6A"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="8,5"/>
    </Style>
    <Style x:Key="DarkTabs" TargetType="TabControl">
      <Setter Property="Background" Value="#0F1923"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
    </Style>
    <Style x:Key="DarkTab" TargetType="TabItem">
      <Setter Property="Background" Value="#162330"/>
      <Setter Property="Foreground" Value="#8DA4B5"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="18,8"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Grid>
              <Border x:Name="TabBorder" Background="{TemplateBinding Background}"
                      Padding="{TemplateBinding Padding}">
                <ContentPresenter ContentSource="Header"
                                  HorizontalAlignment="Center"
                                  VerticalAlignment="Center"
                                  TextBlock.Foreground="{TemplateBinding Foreground}"/>
              </Border>
              <Border x:Name="ActiveLine" Height="3" VerticalAlignment="Bottom"
                      Background="#D4A843" Visibility="Collapsed"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#1E3348"/>
                <Setter Property="Foreground" Value="#D4A843"/>
                <Setter TargetName="ActiveLine" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#1A2D40"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="160"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- HEADER -->
    <Border Grid.Row="0" Background="#0A1520" Padding="14,12">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
          <Ellipse x:Name="DotStatus" Width="12" Height="12" Fill="#555" VerticalAlignment="Center"/>
          <TextBlock Text="BgCycle" FontSize="20" FontWeight="Bold" Foreground="#D4A843"
                     Margin="10,0,0,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="TxtStatus" Text="Idle" FontSize="13" Foreground="#8DA4B5"
                     Margin="14,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <StackPanel Grid.Column="1" VerticalAlignment="Center" HorizontalAlignment="Right">
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <TextBlock Text="Monitors:" Foreground="#607080" FontSize="11" Margin="0,0,6,0"/>
            <TextBlock x:Name="TxtMonitors" Foreground="#A0C4E0" FontSize="11"/>
          </StackPanel>
          <Button x:Name="BtnUpdateBanner" Content="Update available" Style="{StaticResource LinkBtn}"
                  Foreground="#D4A843" HorizontalAlignment="Right" Margin="0,3,0,0" Visibility="Collapsed"
                  ToolTip="A new version of BgCycle is available. Click to update and restart."/>
        </StackPanel>
      </Grid>
    </Border>

    <!-- CONTENT -->
    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" Background="#0F1923">
      <StackPanel Margin="14,8,14,8">

        <TextBlock Text="Sources" Style="{StaticResource SectionHead}" Margin="0,0,0,2"/>
        <TextBlock Text="A random enabled source is picked each cycle. Within Wallhaven/Reddit, a random checked theme is picked."
                   Style="{StaticResource HintText}" Margin="0,0,0,8"/>

        <Border Background="#142436" BorderBrush="#2A4A6A" BorderThickness="1" CornerRadius="6"
                Padding="0" Margin="0,0,0,4">
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="3"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <Border Grid.Row="0" Background="#D4A843" CornerRadius="6,6,0,0"/>
          <TabControl Grid.Row="1" x:Name="SourceTabs" Style="{StaticResource DarkTabs}">

            <!-- WALLHAVEN TAB -->
            <TabItem x:Name="TabWh" Header="Wallhaven" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkWhEnabled" Content="Enabled" Style="{StaticResource EnableCheck}"/>
                  <Button x:Name="LnkRunWh" Grid.Column="1" Content="Run now"
                          Style="{StaticResource LinkBtn}" VerticalAlignment="Center"
                          ToolTip="Fetch and apply a wallpaper from Wallhaven right now using a random checked theme."/>
                </Grid>
                <TextBlock Text="Themes (random checked one per cycle)"
                           Style="{StaticResource FieldLabel}" Margin="0,10,0,4"/>
                <ListBox x:Name="LstWhThemes" Height="140" Style="{StaticResource ThemeList}"
                         ScrollViewer.VerticalScrollBarVisibility="Auto">
                  <ListBox.ItemTemplate>
                    <DataTemplate>
                      <Grid>
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition Width="*"/>
                          <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <CheckBox Content="{Binding Name}" IsChecked="{Binding IsChecked, Mode=TwoWay}"
                                  HorizontalAlignment="Stretch" HorizontalContentAlignment="Left"
                                  Padding="6,3" Foreground="#D0D8E4" FontSize="12" Cursor="Hand"/>
                        <Button Grid.Column="1" Content="preview" Style="{StaticResource LinkBtn}"
                                Padding="6,3" Margin="6,0,4,0" VerticalAlignment="Center"
                                Tag="{Binding Name}"
                                ToolTip="Fetch a few sample images from this theme."/>
                      </Grid>
                    </DataTemplate>
                  </ListBox.ItemTemplate>
                </ListBox>
                <Grid Margin="0,6,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBox x:Name="TxtWhCustom" Grid.Column="0" Style="{StaticResource DarkInput}"
                           ToolTip="Search query for Wallhaven (e.g. 'cyberpunk')"/>
                  <Button x:Name="BtnWhAdd" Grid.Column="1" Content="Add"
                          Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="6,0,0,0"/>
                  <Button x:Name="BtnWhRemove" Grid.Column="2" Content="Remove"
                          Background="#5A2020" Style="{StaticResource SmallBtn}" Margin="3,0,0,0"/>
                </Grid>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="80"/>
                    <ColumnDefinition Width="20"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock Grid.Column="0" Text="Min Favorites" Style="{StaticResource FieldLabel}"/>
                  <TextBox x:Name="TxtWhMinFav" Grid.Column="1" Style="{StaticResource DarkInput}"/>
                  <CheckBox x:Name="ChkWhSfw" Grid.Column="3" Content="SFW only"
                            Style="{StaticResource DarkCheck}" VerticalAlignment="Center"/>
                </Grid>
                <CheckBox x:Name="ChkWhRepeat" Content="Allow repeats when no new images"
                          Style="{StaticResource DarkCheck}" Margin="0,12,0,0"
                          ToolTip="When this source returns only images you already have, re-apply one of them. Off = skip the cycle entirely."/>
              </StackPanel>
            </TabItem>

            <!-- BING TAB -->
            <TabItem x:Name="TabBing" Header="Bing" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkBingEnabled" Content="Enabled" Style="{StaticResource EnableCheck}"/>
                  <Button x:Name="LnkRunBing" Grid.Column="1" Content="Run now"
                          Style="{StaticResource LinkBtn}" VerticalAlignment="Center"
                          ToolTip="Fetch and apply a wallpaper from Bing right now (regardless of enabled state)."/>
                </Grid>
                <TextBlock Text="Bing's Image of the Day archive - the last 8 daily wallpapers, in UHD."
                           Style="{StaticResource HintText}" Margin="0,8,0,0"/>
                <TextBlock Text="No themes or quality settings - Bing's editorial picks."
                           Style="{StaticResource HintText}"/>
                <CheckBox x:Name="ChkBingRepeat" Content="Allow repeats when no new images"
                          Style="{StaticResource DarkCheck}" Margin="0,12,0,0"
                          ToolTip="When this source returns only images you already have, re-apply one of them. Off = skip the cycle entirely."/>
              </StackPanel>
            </TabItem>

            <!-- FAVORITES TAB -->
            <TabItem x:Name="TabFav" Header="Favorites" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkFavEnabled" Content="Enabled" Style="{StaticResource EnableCheck}"/>
                  <Button x:Name="LnkRunFav" Grid.Column="1" Content="Run now"
                          Style="{StaticResource LinkBtn}" VerticalAlignment="Center"
                          ToolTip="Apply a random image from your Favorites folder right now."/>
                </Grid>
                <TextBlock Text="When picked, applies a random image from your Favorites folder. No download."
                           Style="{StaticResource HintText}" Margin="0,8,0,0"/>
                <TextBlock x:Name="TxtFavCount" Text="" Foreground="#A0C4E0" FontSize="12" Margin="0,8,0,0"/>
              </StackPanel>
            </TabItem>

            <!-- REDDIT TAB -->
            <TabItem x:Name="TabRd" Header="Reddit" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkRdEnabled" Content="Enabled" Style="{StaticResource EnableCheck}"/>
                  <Button x:Name="LnkRunRd" Grid.Column="1" Content="Run now"
                          Style="{StaticResource LinkBtn}" VerticalAlignment="Center"
                          ToolTip="Fetch and apply a wallpaper from Reddit right now using a random checked subreddit."/>
                </Grid>
                <TextBlock Text="Subreddits (random checked one per cycle)"
                           Style="{StaticResource FieldLabel}" Margin="0,10,0,4"/>
                <ListBox x:Name="LstRdThemes" Height="140" Style="{StaticResource ThemeList}"
                         ScrollViewer.VerticalScrollBarVisibility="Auto">
                  <ListBox.ItemTemplate>
                    <DataTemplate>
                      <Grid>
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition Width="*"/>
                          <ColumnDefinition Width="Auto"/>
                          <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <CheckBox Content="{Binding Name}" IsChecked="{Binding IsChecked, Mode=TwoWay}"
                                  HorizontalAlignment="Stretch" HorizontalContentAlignment="Left"
                                  Padding="6,3" Foreground="#D0D8E4" FontSize="12" Cursor="Hand"/>
                        <Button Grid.Column="1" Content="settings" Style="{StaticResource LinkBtn}"
                                Padding="6,3" Margin="6,0,0,0" VerticalAlignment="Center"
                                Tag="{Binding Name}" Uid="settings"
                                ToolTip="Per-subreddit overrides (min upvotes / min width / allow repeats)."/>
                        <Button Grid.Column="2" Content="preview" Style="{StaticResource LinkBtn}"
                                Padding="6,3" Margin="6,0,4,0" VerticalAlignment="Center"
                                Tag="{Binding Name}" Uid="preview"
                                ToolTip="Fetch a few sample images from this subreddit."/>
                      </Grid>
                    </DataTemplate>
                  </ListBox.ItemTemplate>
                </ListBox>
                <Grid Margin="0,6,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBox x:Name="TxtRdCustom" Grid.Column="0" Style="{StaticResource DarkInput}"
                           ToolTip="Subreddit name (without r/)"/>
                  <Button x:Name="BtnRdAdd" Grid.Column="1" Content="Add"
                          Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="6,0,0,0"/>
                  <Button x:Name="BtnRdRemove" Grid.Column="2" Content="Remove"
                          Background="#5A2020" Style="{StaticResource SmallBtn}" Margin="3,0,0,0"/>
                </Grid>
                <Grid Margin="0,12,0,0">
                  <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                  </Grid.RowDefinitions>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="160"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock Grid.Row="0" Grid.Column="0" Text="Min Upvotes" Style="{StaticResource FieldLabel}"/>
                  <TextBox x:Name="TxtRdMinScore" Grid.Row="0" Grid.Column="1" Style="{StaticResource DarkInput}"
                           ToolTip="Minimum post score. Enforced on the OAuth path; ignored on the RSS fallback (which has no score)."/>

                  <TextBlock Grid.Row="1" Grid.Column="0" Text="Sort by" Style="{StaticResource FieldLabel}" Margin="0,8,0,0"/>
                  <ComboBox x:Name="CmbRdSort" Grid.Row="1" Grid.Column="1" Style="{StaticResource DarkCombo}" Margin="0,8,0,0"
                            ToolTip="Reddit 'top' time window. Per-subreddit settings can override this."/>

                  <TextBlock Grid.Row="2" Grid.Column="0" Text="Client ID" Style="{StaticResource FieldLabel}" Margin="0,8,0,0"/>
                  <TextBox x:Name="TxtRdClientId" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Style="{StaticResource DarkInput}" Margin="0,8,0,0"
                           ToolTip="Installed-app OAuth client ID for the durable authenticated path. Blank = unauthenticated RSS only."/>
                </Grid>
                <CheckBox x:Name="ChkRdRepeat" Content="Allow repeats when no new images"
                          Style="{StaticResource DarkCheck}" Margin="0,12,0,0"
                          ToolTip="When this source returns only images you already have, re-apply one of them. Off = skip the cycle entirely."/>
              </StackPanel>
            </TabItem>

            <!-- GROUPS TAB -->
            <TabItem x:Name="TabGr" Header="Groups" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkGrEnabled" Content="Enabled" Style="{StaticResource EnableCheck}"/>
                  <Button x:Name="LnkRunGr" Grid.Column="1" Content="Run now"
                          Style="{StaticResource LinkBtn}" VerticalAlignment="Center"
                          ToolTip="Apply an image from the selected groups right now."/>
                </Grid>
                <TextBlock Text="Pick which groups to draw from. Add images to groups from the Library."
                           Style="{StaticResource HintText}" Margin="0,8,0,4"/>
                <ListBox x:Name="LstGroups" Height="160" Style="{StaticResource ThemeList}"
                         ScrollViewer.VerticalScrollBarVisibility="Auto">
                  <ListBox.ItemTemplate>
                    <DataTemplate>
                      <CheckBox Content="{Binding Display}" IsChecked="{Binding IsChecked, Mode=TwoWay}"
                                HorizontalAlignment="Stretch" HorizontalContentAlignment="Left"
                                Padding="6,3" Foreground="#D0D8E4" FontSize="12" Cursor="Hand"/>
                    </DataTemplate>
                  </ListBox.ItemTemplate>
                </ListBox>
                <TextBlock x:Name="TxtGrEmpty"
                           Text="No groups yet. Open the Library, select images, then click 'Add to group...'"
                           Foreground="#607080" FontSize="11" Margin="0,6,0,0"
                           Visibility="Collapsed"/>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="120"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock Grid.Column="0" Text="Mode" Style="{StaticResource FieldLabel}"/>
                  <ComboBox x:Name="CmbGrMode" Grid.Column="1" Style="{StaticResource DarkCombo}"
                            ToolTip="Random picks any image from selected groups each cycle. Cycle walks through them in order."/>
                  <Button x:Name="BtnGrDelete" Grid.Column="3" Content="Delete checked"
                          Background="#5A2020" Style="{StaticResource SmallBtn}"
                          ToolTip="Delete the checked groups (the image files themselves are not deleted)."/>
                </Grid>
              </StackPanel>
            </TabItem>

            <!-- SETTINGS TAB -->
            <TabItem x:Name="TabSettings" Header="Settings" Style="{StaticResource DarkTab}">
              <StackPanel Margin="14,12">
                <TextBlock Text="Updates" Style="{StaticResource SectionHead}" Margin="0,0,0,2"/>
                <TextBlock x:Name="TxtVersion" Text="BgCycle" Style="{StaticResource HintText}" Margin="0,0,0,10"/>
                <CheckBox x:Name="ChkAutoUpdate" Content="Automatically check for updates (every 4 hours)"
                          Style="{StaticResource DarkCheck}"
                          ToolTip="Checks GitHub on launch and every 4 hours. When a newer version is found, an 'Update available' link appears."/>
                <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                  <Button x:Name="BtnCheckUpdate" Content="Check now" Background="#2A3E55" Style="{StaticResource SmallBtn}"/>
                  <TextBlock x:Name="TxtUpdateStatus" Foreground="#8DA4B5" FontSize="11"
                             VerticalAlignment="Center" Margin="10,0,0,0"/>
                  <Button x:Name="BtnUpdateNow" Content="Update now" Style="{StaticResource LinkBtn}"
                          Foreground="#D4A843" VerticalAlignment="Center" Margin="10,0,0,0" Visibility="Collapsed"
                          ToolTip="Download the latest version, back up the current one, and restart."/>
                </StackPanel>
              </StackPanel>
            </TabItem>

          </TabControl>
          </Grid>
        </Border>

        <!-- DIVIDER between source-specific and global settings -->
        <Border Height="1" Background="#1E3348" Margin="0,16,0,8"/>

        <!-- RESOLUTION & OUTPUT -->
        <TextBlock Text="Resolution and Output" Style="{StaticResource SectionHead}"/>
        <Border Background="#0F1923" BorderBrush="#1A2D40" BorderThickness="1" CornerRadius="4" Padding="12">
          <StackPanel>
            <Grid Margin="0,0,0,8">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="20"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="Min Resolution" Style="{StaticResource FieldLabel}"/>
              <TextBox x:Name="TxtW" Grid.Column="1" Width="80" Style="{StaticResource DarkInput}"/>
              <TextBlock Grid.Column="2" Text="x" Foreground="#8DA4B5" HorizontalAlignment="Center"
                         VerticalAlignment="Center"/>
              <TextBox x:Name="TxtH" Grid.Column="3" Width="80" Style="{StaticResource DarkInput}"/>
              <Button x:Name="BtnDetect" Grid.Column="5" Content="Detect"
                      Background="#2A3E55" Style="{StaticResource SmallBtn}"/>
            </Grid>
            <Grid Margin="0,0,0,6">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="Save Folder" Style="{StaticResource FieldLabel}"/>
              <TextBox x:Name="TxtFolder" Grid.Column="1" Style="{StaticResource DarkInput}"/>
              <Button x:Name="BtnBrowse" Grid.Column="2" Content="Browse"
                      Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="6,0,0,0"/>
              <Button x:Name="BtnOpenSave" Grid.Column="3" Content="Open"
                      Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="3,0,0,0"/>
            </Grid>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="Favorites" Style="{StaticResource FieldLabel}"/>
              <TextBox x:Name="TxtFavFolder" Grid.Column="1" Style="{StaticResource DarkInput}"/>
              <Button x:Name="BtnBrowseFav" Grid.Column="2" Content="Browse"
                      Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="6,0,0,0"/>
              <Button x:Name="BtnOpenFav" Grid.Column="3" Content="Open"
                      Background="#2A3E55" Style="{StaticResource SmallBtn}" Margin="3,0,0,0"/>
            </Grid>
          </StackPanel>
        </Border>

        <!-- ROTATION -->
        <TextBlock Text="Rotation" Style="{StaticResource SectionHead}"/>
        <Border Background="#0F1923" BorderBrush="#1A2D40" BorderThickness="1" CornerRadius="4" Padding="12">
          <StackPanel>
            <Grid Margin="0,0,0,10">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="110"/>
                <ColumnDefinition Width="80"/>
                <ColumnDefinition Width="20"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="120"/>
                <ColumnDefinition Width="20"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="80"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" Text="Every (min)" Style="{StaticResource FieldLabel}"/>
              <TextBox x:Name="TxtInterval" Grid.Column="1" Style="{StaticResource DarkInput}"/>
              <TextBlock Grid.Column="3" Text="Apply method" Style="{StaticResource FieldLabel}"/>
              <ComboBox x:Name="CmbStyle" Grid.Column="4" Style="{StaticResource DarkCombo}"
                        ToolTip="How Windows positions the wallpaper. Span stretches one image across all monitors; Fill crops to each monitor."/>
              <TextBlock Grid.Column="6" Text="Keep last" Style="{StaticResource FieldLabel}"/>
              <TextBox x:Name="TxtKeep" Grid.Column="7" Style="{StaticResource DarkInput}"/>
            </Grid>
            <CheckBox x:Name="ChkStart" Content="Start rotation on launch" Style="{StaticResource DarkCheck}"/>
          </StackPanel>
        </Border>

      </StackPanel>
    </ScrollViewer>

    <!-- ACTION BUTTONS -->
    <Border Grid.Row="2" Background="#0A1520" Padding="14,10">
      <StackPanel>
        <Grid Margin="0,0,0,6">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Button x:Name="BtnNow"      Grid.Column="0" Content="Cycle Now"
                  Tag="&#xE896;"
                  Background="#2D6A3E" Style="{StaticResource BaseBtn}"
                  ToolTip="Fetch a fresh image from a random enabled source and apply it."/>
          <Button x:Name="BtnLocal"    Grid.Column="1" Content="Random Local"
                  Tag="&#xE8B1;"
                  Background="#2A3E55" Style="{StaticResource BaseBtn}"
                  ToolTip="Apply a random image from your save and favorites folders."/>
          <Grid Grid.Column="2">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="BtnPrev" Grid.Column="0"
                    Tag="&#xE76B;"
                    Background="#2A3E55" Style="{StaticResource BaseBtn}" IsEnabled="False"
                    ToolTip="Step back through your wallpaper history."/>
            <Button x:Name="BtnNext" Grid.Column="1"
                    Tag="&#xE76C;"
                    Background="#2A3E55" Style="{StaticResource BaseBtn}"
                    ToolTip="Step forward in history; at the end, fetches a new wallpaper."/>
          </Grid>
          <Button x:Name="BtnLibrary"  Grid.Column="3" Content="Library"
                  Tag="&#xEB9F;"
                  Background="#2A3E55" Style="{StaticResource BaseBtn}"
                  ToolTip="Browse downloaded and favorited images, click to apply."/>
        </Grid>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Button x:Name="BtnFavorite" Grid.Column="0" Content="Favorite"
                  Tag="&#xE734;"
                  Background="#8A6A1F" Style="{StaticResource BaseBtn}" IsEnabled="False"
                  ToolTip="Copy the current wallpaper to Favorites (won't be auto-trimmed)."/>
          <Button x:Name="BtnReveal"   Grid.Column="1" Content="Explore"
                  Tag="&#xE838;"
                  Background="#2A3E55" Style="{StaticResource BaseBtn}" IsEnabled="False"
                  ToolTip="Open Explorer with the current wallpaper file selected."/>
          <Button x:Name="BtnDiscard"  Grid.Column="2" Content="Discard"
                  Tag="&#xE74D;"
                  Background="#5A2020" Style="{StaticResource BaseBtn}" IsEnabled="False"
                  ToolTip="Delete the current wallpaper file and apply a new one."/>
          <Button x:Name="BtnRotate"   Grid.Column="3" Content="Start Rotation"
                  Tag="&#xE768;"
                  Background="#1A4A7A" Style="{StaticResource BaseBtn}"
                  ToolTip="Toggle rotation on/off."/>
        </Grid>
      </StackPanel>
    </Border>

    <!-- LOG -->
    <Border Grid.Row="3" Background="#0F1923" Padding="14,0,14,8">
      <Border Background="#0A1520" BorderBrush="#1E3348" BorderThickness="1" CornerRadius="4">
        <TextBox x:Name="LogBox"
                 Background="Transparent" Foreground="#A0C4E0"
                 BorderThickness="0" Padding="8,6"
                 FontFamily="Consolas" FontSize="11"
                 IsReadOnly="True"
                 TextWrapping="NoWrap"
                 VerticalScrollBarVisibility="Auto"
                 HorizontalScrollBarVisibility="Auto"/>
      </Border>
    </Border>

    <!-- FOOTER -->
    <Border Grid.Row="4" Background="#0A1520" Padding="14,5" BorderBrush="#1E3348" BorderThickness="0,1,0,0">
      <TextBlock x:Name="TxtFooter" Text="Ready." Foreground="#8DA4B5" FontSize="11"/>
    </Border>

  </Grid>
</Window>
'@

$Reader = [System.Xml.XmlNodeReader]::new($Xaml)
$Window = [Windows.Markup.XamlReader]::Load($Reader)
$iconImg = Get-AppIconImage
if ($iconImg) { $Window.Icon = $iconImg }
function Ctrl($n) { $Window.FindName($n) }

# ---------- Bind controls ----------
$DotStatus      = Ctrl 'DotStatus'
$TxtStatus      = Ctrl 'TxtStatus'
$TxtMonitors    = Ctrl 'TxtMonitors'
$BtnUpdateBanner= Ctrl 'BtnUpdateBanner'

# Settings tab / update controls
$TabSettings    = Ctrl 'TabSettings'
$TxtVersion     = Ctrl 'TxtVersion'
$ChkAutoUpdate  = Ctrl 'ChkAutoUpdate'
$BtnCheckUpdate = Ctrl 'BtnCheckUpdate'
$TxtUpdateStatus= Ctrl 'TxtUpdateStatus'
$BtnUpdateNow   = Ctrl 'BtnUpdateNow'

$TabBing = Ctrl 'TabBing'
$TabWh   = Ctrl 'TabWh'
$TabFav  = Ctrl 'TabFav'
$TabRd   = Ctrl 'TabRd'
$TabGr   = Ctrl 'TabGr'

$ChkBingEnabled = Ctrl 'ChkBingEnabled'
$ChkFavEnabled  = Ctrl 'ChkFavEnabled'
$TxtFavCount    = Ctrl 'TxtFavCount'
$LnkRunBing     = Ctrl 'LnkRunBing'
$LnkRunFav      = Ctrl 'LnkRunFav'
$LnkRunWh       = Ctrl 'LnkRunWh'
$LnkRunRd       = Ctrl 'LnkRunRd'

$ChkWhEnabled   = Ctrl 'ChkWhEnabled'
$LstWhThemes    = Ctrl 'LstWhThemes'
$TxtWhCustom    = Ctrl 'TxtWhCustom'
$BtnWhAdd       = Ctrl 'BtnWhAdd'
$BtnWhRemove    = Ctrl 'BtnWhRemove'
$TxtWhMinFav    = Ctrl 'TxtWhMinFav'
$ChkWhSfw       = Ctrl 'ChkWhSfw'
$ChkWhRepeat    = Ctrl 'ChkWhRepeat'
$ChkBingRepeat  = Ctrl 'ChkBingRepeat'

$ChkGrEnabled   = Ctrl 'ChkGrEnabled'
$LnkRunGr       = Ctrl 'LnkRunGr'
$LstGroups      = Ctrl 'LstGroups'
$TxtGrEmpty     = Ctrl 'TxtGrEmpty'
$CmbGrMode      = Ctrl 'CmbGrMode'
$BtnGrDelete    = Ctrl 'BtnGrDelete'

$ChkRdEnabled   = Ctrl 'ChkRdEnabled'
$LstRdThemes    = Ctrl 'LstRdThemes'
$TxtRdCustom    = Ctrl 'TxtRdCustom'
$BtnRdAdd       = Ctrl 'BtnRdAdd'
$BtnRdRemove    = Ctrl 'BtnRdRemove'
$TxtRdMinScore  = Ctrl 'TxtRdMinScore'
$CmbRdSort      = Ctrl 'CmbRdSort'
$TxtRdClientId  = Ctrl 'TxtRdClientId'
$ChkRdRepeat    = Ctrl 'ChkRdRepeat'

$TxtW             = Ctrl 'TxtW'
$TxtH             = Ctrl 'TxtH'
$BtnDetect        = Ctrl 'BtnDetect'
$TxtFolder        = Ctrl 'TxtFolder'
$BtnBrowse        = Ctrl 'BtnBrowse'
$BtnOpenSave      = Ctrl 'BtnOpenSave'
$TxtFavFolder     = Ctrl 'TxtFavFolder'
$BtnBrowseFav     = Ctrl 'BtnBrowseFav'
$BtnOpenFav       = Ctrl 'BtnOpenFav'
$TxtInterval      = Ctrl 'TxtInterval'
$CmbStyle         = Ctrl 'CmbStyle'
$TxtKeep          = Ctrl 'TxtKeep'
$ChkStart         = Ctrl 'ChkStart'
$BtnNow           = Ctrl 'BtnNow'
$BtnLocal         = Ctrl 'BtnLocal'
$Script:BtnPrev   = Ctrl 'BtnPrev'
$Script:BtnNext   = Ctrl 'BtnNext'
$BtnLibrary       = Ctrl 'BtnLibrary'
$Script:BtnFavorite = Ctrl 'BtnFavorite'
$Script:BtnDiscard  = Ctrl 'BtnDiscard'
$Script:BtnReveal   = Ctrl 'BtnReveal'
$BtnRotate        = Ctrl 'BtnRotate'
$Script:LogBox    = Ctrl 'LogBox'
$Script:Footer    = Ctrl 'TxtFooter'

# ---------- Theme list management ----------
function Build-ThemeItems($preset, $custom, $checked) {
    $coll = New-Object System.Collections.ObjectModel.ObservableCollection[ThemeItem]
    $checkedSet = @{}
    foreach ($c in @($checked)) { $checkedSet[$c] = $true }
    $seen = @{}
    foreach ($t in $preset) {
        if ($seen.ContainsKey($t)) { continue }
        $seen[$t] = $true
        $it = New-Object ThemeItem
        $it.Name = $t
        $it.IsCustom = $false
        $it.IsChecked = [bool]$checkedSet[$t]
        $coll.Add($it)
    }
    foreach ($t in @($custom)) {
        if (-not $t) { continue }
        if ($seen.ContainsKey($t)) { continue }
        $seen[$t] = $true
        $it = New-Object ThemeItem
        $it.Name = $t
        $it.IsCustom = $true
        $it.IsChecked = [bool]$checkedSet[$t]
        $coll.Add($it)
    }
    # Comma so PS doesn't enumerate the collection on output. Without it the caller
    # ends up with an Object[] which renders fine but blows up on .Add() / .Remove().
    ,$coll
}

function Init-ThemeList($listBox, $sourceKey) {
    $cfg = $Settings.Sources.$sourceKey
    $items = Build-ThemeItems $ThemePresets[$sourceKey] $cfg.CustomThemes $cfg.Themes
    $listBox.ItemsSource = $items
}

function Get-CheckedThemes($listBox) {
    @($listBox.ItemsSource | Where-Object { $_.IsChecked } | ForEach-Object { $_.Name })
}

function Add-CustomTheme($listBox, $sourceKey, $name) {
    $name = $name.Trim()
    if (-not $name) { return }
    $items = $listBox.ItemsSource
    foreach ($it in $items) {
        if ($it.Name -eq $name) { $it.IsChecked = $true; return }
    }
    $new = New-Object ThemeItem
    $new.Name = $name
    $new.IsCustom = $true
    $new.IsChecked = $true
    $items.Add($new)
}

function Remove-CheckedCustomThemes($listBox) {
    $items = $listBox.ItemsSource
    $toRemove = @($items | Where-Object { $_.IsChecked -and $_.IsCustom })
    if ($toRemove.Count -eq 0) { Log "Check a custom theme to remove (presets stay)."; return }
    foreach ($it in $toRemove) { [void]$items.Remove($it) }
}

# ---------- Populate UI from settings ----------
foreach ($k in ($StyleMap.Keys | Sort-Object)) { [void]$CmbStyle.Items.Add($k) }
$CmbStyle.SelectedItem = $Settings.Style

$ChkBingEnabled.IsChecked = [bool]$Settings.Sources.Bing.Enabled
$ChkWhEnabled.IsChecked   = [bool]$Settings.Sources.Wallhaven.Enabled
$ChkRdEnabled.IsChecked   = [bool]$Settings.Sources.Reddit.Enabled
$ChkFavEnabled.IsChecked  = [bool]$Settings.Sources.Favorites.Enabled

Init-ThemeList $LstWhThemes 'Wallhaven'
Init-ThemeList $LstRdThemes 'Reddit'

$TxtWhMinFav.Text   = "$($Settings.Sources.Wallhaven.MinFavorites)"
$ChkWhSfw.IsChecked = [bool]$Settings.Sources.Wallhaven.SFW
$TxtRdMinScore.Text = "$($Settings.Sources.Reddit.MinScore)"
$TxtRdClientId.Text = if ($Settings.Sources.Reddit.PSObject.Properties['ClientId']) { "$($Settings.Sources.Reddit.ClientId)" } else { '' }
# Global Reddit 'top' sort window. Item order maps 1:1 to $RdSortVals (used again on save).
$RdSortVals = @('hour','day','week','month','all')
foreach ($v in 'Past hour','Past 24 hours','Past week','Past month','All time') { [void]$CmbRdSort.Items.Add($v) }
$rdSortCur = if ($Settings.Sources.Reddit.PSObject.Properties['Sort']) { "$($Settings.Sources.Reddit.Sort)".ToLower() } else { 'month' }
$rdSortIdx = [array]::IndexOf($RdSortVals, $rdSortCur)
$CmbRdSort.SelectedIndex = if ($rdSortIdx -ge 0) { $rdSortIdx } else { 3 }   # default: month

# Per-source 'Allow repeats' (default true if missing - covers older settings.json)
$ChkBingRepeat.IsChecked = if ($Settings.Sources.Bing.PSObject.Properties['AllowRepeats'])      { [bool]$Settings.Sources.Bing.AllowRepeats }      else { $true }
$ChkWhRepeat.IsChecked   = if ($Settings.Sources.Wallhaven.PSObject.Properties['AllowRepeats']) { [bool]$Settings.Sources.Wallhaven.AllowRepeats } else { $true }
$ChkRdRepeat.IsChecked   = if ($Settings.Sources.Reddit.PSObject.Properties['AllowRepeats'])    { [bool]$Settings.Sources.Reddit.AllowRepeats }    else { $true }

$TxtW.Text          = "$($Settings.MinWidth)"
$TxtH.Text          = "$($Settings.MinHeight)"
$TxtFolder.Text     = $Settings.SaveFolder
$TxtFavFolder.Text  = $Settings.FavoritesFolder
$TxtInterval.Text   = "$($Settings.IntervalMin)"
$TxtKeep.Text       = "$($Settings.KeepLast)"
$ChkStart.IsChecked = [bool]$Settings.StartRotateOnLaunch

$TxtVersion.Text = "Version $($Script:Version)"
$ChkAutoUpdate.IsChecked = if ($Settings.PSObject.Properties['AutoCheckUpdates']) { [bool]$Settings.AutoCheckUpdates } else { $true }

function Refresh-FavCount {
    $n = (Get-LocalImages @($Settings.FavoritesFolder)).Count
    $TxtFavCount.Text = if ($n -eq 0) { "Favorites folder is empty." } else { "$n image$(if($n -ne 1){'s'}) in your Favorites folder." }
}
Refresh-FavCount

function Build-GroupItems {
    $coll = New-Object System.Collections.ObjectModel.ObservableCollection[GroupItem]
    $checked = @($Settings.Sources.Groups.Selected)
    foreach ($g in @($Settings.Groups)) {
        $it = New-Object GroupItem
        $it.Name = "$($g.Name)"
        $it.Count = @($g.Paths).Count
        $it.IsChecked = $it.Name -in $checked
        $coll.Add($it)
    }
    # Comma prevents PowerShell from unwrapping the collection on output —
    # otherwise a 1-item collection comes back as a bare GroupItem and
    # WPF can't bind it as an ItemsSource.
    ,$coll
}

function Refresh-GroupsList {
    $items = Build-GroupItems
    $LstGroups.ItemsSource = $items
    if ($items.Count -eq 0) {
        $LstGroups.Visibility  = [System.Windows.Visibility]::Collapsed
        $TxtGrEmpty.Visibility = [System.Windows.Visibility]::Visible
    } else {
        $LstGroups.Visibility  = [System.Windows.Visibility]::Visible
        $TxtGrEmpty.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

function Get-CheckedGroupNames {
    @($LstGroups.ItemsSource | Where-Object { $_.IsChecked } | ForEach-Object { $_.Name })
}

# Init Groups tab
$ChkGrEnabled.IsChecked = [bool]$Settings.Sources.Groups.Enabled
foreach ($m in 'random','cycle') { [void]$CmbGrMode.Items.Add($m) }
$CmbGrMode.SelectedItem = "$($Settings.Sources.Groups.Mode)"
if (-not $CmbGrMode.SelectedItem) { $CmbGrMode.SelectedIndex = 0 }
Refresh-GroupsList

# ---------- Source tab header indicators ----------
$Script:EnabledTabBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#70C48A'))
$Script:EnabledTabBrush.Freeze()
$Script:MdlFont = [System.Windows.Media.FontFamily]::new('Segoe MDL2 Assets')

function Make-TabHeader($label, $enabled) {
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    if ($enabled) {
        $check = New-Object System.Windows.Controls.TextBlock
        $check.Text = "$([char]0xE73E)"   # CheckMark
        $check.FontFamily = $Script:MdlFont
        $check.FontSize = 11
        $check.Foreground = $Script:EnabledTabBrush
        $check.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $check.Margin = New-Object System.Windows.Thickness 0, 0, 6, 0
        [void]$stack.Children.Add($check)
    }
    $text = New-Object System.Windows.Controls.TextBlock
    $text.Text = $label
    $text.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$stack.Children.Add($text)
    $stack
}

function Update-TabHeaders {
    if (-not $TabBing) { return }
    $TabBing.Header = Make-TabHeader 'Bing'      $ChkBingEnabled.IsChecked
    $TabWh.Header   = Make-TabHeader 'Wallhaven' $ChkWhEnabled.IsChecked
    $TabFav.Header  = Make-TabHeader 'Favorites' $ChkFavEnabled.IsChecked
    $TabRd.Header   = Make-TabHeader 'Reddit'    $ChkRdEnabled.IsChecked
    $TabGr.Header   = Make-TabHeader 'Groups'    $ChkGrEnabled.IsChecked
}

foreach ($cb in @($ChkBingEnabled, $ChkWhEnabled, $ChkFavEnabled, $ChkRdEnabled, $ChkGrEnabled)) {
    $cb.add_Checked({ Update-TabHeaders })
    $cb.add_Unchecked({ Update-TabHeaders })
}
Update-TabHeaders

# ---------- Library window ----------
function Load-Thumbnail($path, $width) {
    # Load via MemoryStream so the bitmap decodes fully during EndInit.
    # UriSource + Freeze can race and freeze an empty image (tile renders blank).
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $stream = New-Object System.IO.MemoryStream(,$bytes)
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.DecodePixelWidth = $width
        $bmp.StreamSource = $stream
        $bmp.EndInit()
        $bmp.Freeze()
        $stream.Dispose()
        $bmp
    } catch { $null }
}

function Show-AddToGroupDialog($owner, $count) {
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add to group" Width="380" SizeToContent="Height" MinHeight="180"
        Background="#0F1923" WindowStartupLocation="CenterOwner" ResizeMode="NoResize">
  <Window.Resources>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="CaretBrush" Value="White"/>
    </Style>
    <Style TargetType="ListBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="6,0,0,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <StackPanel Margin="16">
    <TextBlock x:Name="HeaderTb" Margin="0,0,0,8"/>
    <StackPanel x:Name="ExistingSection">
      <TextBlock Text="Pick existing:" Margin="0,0,0,4"/>
      <ListBox x:Name="LstExisting" MinHeight="120" MaxHeight="180"/>
      <TextBlock Text="Or create new:" Margin="0,12,0,4"/>
    </StackPanel>
    <TextBlock x:Name="NewOnlyLbl" Text="New group name:" Margin="0,0,0,4" Visibility="Collapsed"/>
    <TextBox x:Name="TxtNew"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="BtnOk" Content="Add" Background="#2D6A3E" IsDefault="True"/>
      <Button x:Name="BtnCancel" Content="Cancel" Background="#2A3E55" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $reader = [System.Xml.XmlNodeReader]::new($xaml)
    $win = [Windows.Markup.XamlReader]::Load($reader)
    $win.Owner = $owner
    $headerTb        = $win.FindName('HeaderTb')
    $existingSection = $win.FindName('ExistingSection')
    $lstExisting     = $win.FindName('LstExisting')
    $newOnlyLbl      = $win.FindName('NewOnlyLbl')
    $txtNew          = $win.FindName('TxtNew')
    $btnOk           = $win.FindName('BtnOk')
    $btnCancel       = $win.FindName('BtnCancel')

    $headerTb.Text = "Add $count image$(if ($count -ne 1){'s'}) to which group?"
    $existing = Get-GroupNames
    if ($existing.Count -eq 0) {
        $existingSection.Visibility = [System.Windows.Visibility]::Collapsed
        $newOnlyLbl.Visibility      = [System.Windows.Visibility]::Visible
    } else {
        foreach ($n in $existing) { [void]$lstExisting.Items.Add($n) }
    }
    $win.add_Loaded({ [void]$txtNew.Focus() })

    $script:_addGroupResult = $null
    $btnOk.add_Click({
        $name = $txtNew.Text.Trim()
        if (-not $name -and $lstExisting.SelectedItem) { $name = "$($lstExisting.SelectedItem)" }
        if (-not $name) { return }
        $script:_addGroupResult = $name
        $win.DialogResult = $true
        $win.Close()
    })
    $btnCancel.add_Click({ $win.Close() })

    [void]$win.ShowDialog()
    $script:_addGroupResult
}

function Show-SubOverrideDialog($owner, $name) {
    $globalScore = [int]$Settings.Sources.Reddit.MinScore
    $globalWidth = [Math]::Max(1920, [int]([int]$Settings.MinWidth * 0.75))
    $globalSort  = if ($Settings.Sources.Reddit.PSObject.Properties['Sort']) { "$($Settings.Sources.Reddit.Sort)" } else { 'month' }
    $current = Get-SubOverride $name
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Subreddit settings" Width="440" SizeToContent="Height"
        Background="#0F1923" WindowStartupLocation="CenterOwner" ResizeMode="NoResize">
  <Window.Resources>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="CaretBrush" Value="White"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="ItemContainerStyle">
        <Setter.Value>
          <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#1A2736"/>
            <Setter Property="Foreground" Value="#D0D8E4"/>
            <Setter Property="Padding" Value="8,5"/>
            <Style.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
                <Setter Property="Foreground" Value="#D4A843"/>
              </Trigger>
            </Style.Triggers>
          </Style>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton x:Name="toggleButton"
                Background="{TemplateBinding Background}"
                BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="{TemplateBinding BorderThickness}"
                IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"
                Focusable="false" ClickMode="Press">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}">
                      <Grid>
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition/>
                          <ColumnDefinition Width="22"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="1" BorderBrush="#2A3E55" BorderThickness="1,0,0,0">
                          <Path Fill="#D0D8E4" HorizontalAlignment="Center" VerticalAlignment="Center"
                                Data="M 0 0 L 4 4 L 8 0 Z"/>
                        </Border>
                      </Grid>
                    </Border>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter
                Content="{TemplateBinding SelectionBoxItem}"
                ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                HorizontalAlignment="Left"
                VerticalAlignment="Center"
                Margin="{TemplateBinding Padding}"
                IsHitTestVisible="false"
                TextBlock.Foreground="{TemplateBinding Foreground}"/>
              <Popup x:Name="PART_Popup"
                IsOpen="{TemplateBinding IsDropDownOpen}"
                Placement="Bottom"
                AllowsTransparency="true"
                Focusable="false"
                MinWidth="{Binding ActualWidth, ElementName=toggleButton}">
                <Border Background="#1A2736" BorderBrush="#2A3E55" BorderThickness="1"
                        MaxHeight="{TemplateBinding MaxDropDownHeight}">
                  <ScrollViewer>
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="6,0,0,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <StackPanel Margin="16">
    <TextBlock x:Name="HeaderTb" FontSize="14" FontWeight="Bold" Foreground="#D4A843" Margin="0,0,0,8"/>
    <TextBlock Text="Leave blank / 'Use global' to inherit the source's global value." Foreground="#607080" FontSize="11" Margin="0,0,0,12"/>
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="110"/>
        <ColumnDefinition Width="140"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <TextBlock Grid.Row="0" Grid.Column="0" Text="Min upvotes:"/>
      <TextBox   Grid.Row="0" Grid.Column="1" x:Name="TxtMinScore" Margin="0,0,0,8"/>
      <TextBlock Grid.Row="0" Grid.Column="2" x:Name="LblMinScoreGlobal" Foreground="#607080" Margin="8,0,0,8"/>

      <TextBlock Grid.Row="1" Grid.Column="0" Text="Min width (px):"/>
      <TextBox   Grid.Row="1" Grid.Column="1" x:Name="TxtMinWidth" Margin="0,0,0,8"/>
      <TextBlock Grid.Row="1" Grid.Column="2" x:Name="LblMinWidthGlobal" Foreground="#607080" Margin="8,0,0,8"/>

      <TextBlock Grid.Row="2" Grid.Column="0" Text="Sort by:"/>
      <ComboBox  Grid.Row="2" Grid.Column="1" x:Name="CmbSort" Margin="0,0,0,8"/>
      <TextBlock Grid.Row="2" Grid.Column="2" x:Name="LblSortGlobal" Foreground="#607080" Margin="8,0,0,8"/>

      <TextBlock Grid.Row="3" Grid.Column="0" Text="Allow repeats:"/>
      <ComboBox  Grid.Row="3" Grid.Column="1" x:Name="CmbAllow"/>
    </Grid>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="BtnOk"     Content="Save"   Background="#2D6A3E" IsDefault="True"/>
      <Button x:Name="BtnCancel" Content="Cancel" Background="#2A3E55" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $reader = [System.Xml.XmlNodeReader]::new($xaml)
    $win = [Windows.Markup.XamlReader]::Load($reader)
    $win.Owner = $owner
    $headerTb         = $win.FindName('HeaderTb')
    $txtMinScore      = $win.FindName('TxtMinScore')
    $lblMinScoreGlobal= $win.FindName('LblMinScoreGlobal')
    $txtMinWidth      = $win.FindName('TxtMinWidth')
    $lblMinWidthGlobal= $win.FindName('LblMinWidthGlobal')
    $cmbSort          = $win.FindName('CmbSort')
    $lblSortGlobal    = $win.FindName('LblSortGlobal')
    $cmbAllow         = $win.FindName('CmbAllow')
    $btnOk            = $win.FindName('BtnOk')
    $btnCancel        = $win.FindName('BtnCancel')

    $headerTb.Text = "r/$name"
    $lblMinScoreGlobal.Text = "global: $globalScore"
    $lblMinWidthGlobal.Text = "global: $globalWidth"
    $lblSortGlobal.Text = "global: $globalSort"

    # Sort dropdown - item order maps 1:1 to $sortVals (used on both load and save).
    $sortVals = @('global','hour','day','week','month','all')
    foreach ($v in 'Use global','Past hour','Past 24 hours','Past week','Past month','All time') { [void]$cmbSort.Items.Add($v) }
    $cmbSort.SelectedIndex = 0

    foreach ($v in 'Use global','Yes','No') { [void]$cmbAllow.Items.Add($v) }
    $cmbAllow.SelectedIndex = 0

    if ($current) {
        if ($current.PSObject.Properties['MinScore'] -and $current.MinScore) { $txtMinScore.Text = "$($current.MinScore)" }
        if ($current.PSObject.Properties['MinWidth'] -and $current.MinWidth) { $txtMinWidth.Text = "$($current.MinWidth)" }
        if ($current.PSObject.Properties['Sort'] -and $current.Sort) {
            $si = [array]::IndexOf($sortVals, "$($current.Sort)".ToLower())
            if ($si -ge 0) { $cmbSort.SelectedIndex = $si }
        }
        if ($current.PSObject.Properties['AllowRepeats']) {
            $cmbAllow.SelectedIndex = switch ("$($current.AllowRepeats)".ToLower()) {
                'yes'   { 1 }
                'no'    { 2 }
                default { 0 }
            }
        }
    }

    $script:_subOverrideOK = $false
    $btnOk.add_Click({
        $script:_subOverrideOK = $true
        $win.DialogResult = $true
        $win.Close()
    })
    $btnCancel.add_Click({ $win.Close() })

    [void]$win.ShowDialog()
    if (-not $script:_subOverrideOK) { return }

    $allowVal = switch ($cmbAllow.SelectedIndex) {
        1 { 'yes' }
        2 { 'no' }
        default { 'global' }
    }
    $sortVal = $sortVals[[Math]::Max(0, $cmbSort.SelectedIndex)]
    Set-SubOverride $name $txtMinScore.Text $txtMinWidth.Text $sortVal $allowVal
    Log "Saved overrides for r/$name."
}

function Show-SourcePreview($source, $query) {
    $headerText = switch ($source) {
        'reddit'    { "r/$query" }
        'wallhaven' { "Wallhaven '$query'" }
        default     { "$query" }
    }
    Log "Loading preview from $headerText ..."
    try {
        $previews = switch ($source) {
            'reddit'    { @(Get-RedditPreview $query 4) }
            'wallhaven' { @(Get-WallhavenPreview $query 4) }
            default     { @() }
        }
    } catch {
        Log "Preview failed: $($_.Exception.Message)"
        return
    }
    if (-not $previews -or $previews.Count -eq 0) {
        Log "No preview images returned for $headerText."
        return
    }

    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Subreddit preview" Width="700" Height="600"
        Background="#0F1923" WindowStartupLocation="CenterOwner">
  <Window.Resources>
    <Style x:Key="PvBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="6,0,0,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock x:Name="HeaderTb" Grid.Row="0" Foreground="#D4A843" FontSize="14"
               FontWeight="Bold" Margin="14,12"/>
    <ListBox x:Name="PreviewList" Grid.Row="1" Background="#0F1923"
             BorderThickness="0" Padding="6"
             SelectionMode="Multiple"
             ScrollViewer.VerticalScrollBarVisibility="Auto"
             ScrollViewer.HorizontalScrollBarVisibility="Disabled">
      <ListBox.ItemsPanel>
        <ItemsPanelTemplate>
          <WrapPanel Orientation="Horizontal" IsItemsHost="True"/>
        </ItemsPanelTemplate>
      </ListBox.ItemsPanel>
      <ListBox.ItemContainerStyle>
        <Style TargetType="ListBoxItem">
          <Setter Property="Margin" Value="4"/>
          <Setter Property="Padding" Value="0"/>
          <Setter Property="Cursor" Value="Hand"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="Bd" BorderBrush="#1E3348" BorderThickness="2" CornerRadius="4"
                        Background="#111E2A">
                  <ContentPresenter/>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#3A5A8A"/>
                  </Trigger>
                  <Trigger Property="IsSelected" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#D4A843"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Style>
      </ListBox.ItemContainerStyle>
      <ListBox.ItemTemplate>
        <DataTemplate>
          <Grid Width="300">
            <StackPanel>
              <Image Source="{Binding Thumb}" Width="300" Height="170" Stretch="UniformToFill"/>
              <TextBlock Text="{Binding Label}" Foreground="#A0C4E0" FontSize="10"
                         Margin="2,4,2,4" TextTrimming="CharacterEllipsis" MaxWidth="300"/>
            </StackPanel>
          </Grid>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>
    <Border Grid.Row="2" Background="#0A1520" Padding="14,10">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="StatusTb" Grid.Column="0" Foreground="#8DA4B5" FontSize="11"
                   VerticalAlignment="Center"
                   Text="Click thumbnails to select. Ctrl/Shift-click for multiple."/>
        <Button x:Name="SaveBtn"  Grid.Column="1" Content="Save selected"
                Background="#2D6A3E" Style="{StaticResource PvBtn}" IsEnabled="False"/>
        <Button x:Name="CloseBtn" Grid.Column="2" Content="Close"
                Background="#2A3E55" Style="{StaticResource PvBtn}" IsCancel="True"/>
      </Grid>
    </Border>
  </Grid>
</Window>
'@
    $reader = [System.Xml.XmlNodeReader]::new($xaml)
    $win = [Windows.Markup.XamlReader]::Load($reader)
    $win.Owner = $Window
    $headerTb = $win.FindName('HeaderTb')
    $list     = $win.FindName('PreviewList')
    $statusTb = $win.FindName('StatusTb')
    $saveBtn  = $win.FindName('SaveBtn')
    $closeBtn = $win.FindName('CloseBtn')
    $headerTb.Text = "Preview: $headerText"

    # Reuse the typed LibItem (Path field repurposed to hold the full URL).
    $items = New-Object System.Collections.ObjectModel.ObservableCollection[BgCycle.LibItem]
    foreach ($p in $previews) {
        $thumb = Load-RemoteThumb $p.PreviewUrl 300
        if (-not $thumb) { continue }
        $it = New-Object BgCycle.LibItem
        $it.Path = $p.FullUrl
        $it.Label = $p.Title
        $it.IsFavorite = $false
        $it.Thumb = $thumb
        $it.FavBadge = [System.Windows.Visibility]::Collapsed
        $it.GroupsLabel = ''
        $items.Add($it)
    }
    $list.ItemsSource = $items
    if ($items.Count -eq 0) {
        $statusTb.Text = "Couldn't load any thumbnails ($($previews.Count) tried). Reddit may be blocking the request - check the log."
        Log "Preview: 0 of $($previews.Count) thumbnails loaded successfully."
    } else {
        $statusTb.Text = "$($items.Count) image$(if ($items.Count -ne 1){'s'}) loaded. Click thumbnails to select. Ctrl/Shift-click for multiple."
    }

    $list.add_SelectionChanged({
        $saveBtn.IsEnabled = ($list.SelectedItems.Count -gt 0)
    })

    $saveBtn.add_Click({
        $sels = @($list.SelectedItems)
        if ($sels.Count -eq 0) { return }
        $saveBtn.IsEnabled = $false
        $statusTb.Text = "Saving $($sels.Count) ..."
        $saved = 0
        foreach ($it in $sels) {
            try {
                $f = Download-Image -url $it.Path -folder $Settings.SaveFolder `
                                    -source $source -hint $it.Label `
                                    -alsoCheck @($Settings.FavoritesFolder)
                Log "Saved: $(Split-Path -Leaf $f)"
                $saved++
            } catch {
                Log "Save failed: $($_.Exception.Message)"
            }
        }
        $statusTb.Text = "Saved $saved of $($sels.Count). You can close this window or save more."
        $saveBtn.IsEnabled = $true
    })

    $closeBtn.add_Click({ $win.Close() })

    [void]$win.ShowDialog()
}

function Show-LibraryWindow($s) {
    [xml]$LibXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="BgCycle Library"
        Width="1180" Height="820"
        Background="#0F1923"
        WindowStartupLocation="CenterOwner">
  <Window.Resources>
    <Style x:Key="LibBtn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="Margin" Value="3,0"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="LibCombo" TargetType="ComboBox">
      <Setter Property="Background" Value="#1A2736"/>
      <Setter Property="Foreground" Value="#D0D8E4"/>
      <Setter Property="BorderBrush" Value="#2A3E55"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="ItemContainerStyle">
        <Setter.Value>
          <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#1A2736"/>
            <Setter Property="Foreground" Value="#D0D8E4"/>
            <Setter Property="Padding" Value="8,5"/>
            <Style.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter Property="Background" Value="#1E3348"/>
                <Setter Property="Foreground" Value="#D4A843"/>
              </Trigger>
            </Style.Triggers>
          </Style>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton x:Name="toggleButton"
                Background="{TemplateBinding Background}"
                BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="{TemplateBinding BorderThickness}"
                IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"
                Focusable="false" ClickMode="Press">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}">
                      <Grid>
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition/>
                          <ColumnDefinition Width="22"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="1" BorderBrush="#2A3E55" BorderThickness="1,0,0,0">
                          <Path Fill="#D0D8E4" HorizontalAlignment="Center" VerticalAlignment="Center"
                                Data="M 0 0 L 4 4 L 8 0 Z"/>
                        </Border>
                      </Grid>
                    </Border>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter
                Content="{TemplateBinding SelectionBoxItem}"
                ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                HorizontalAlignment="Left"
                VerticalAlignment="Center"
                Margin="{TemplateBinding Padding}"
                IsHitTestVisible="false"
                TextBlock.Foreground="{TemplateBinding Foreground}"/>
              <Popup x:Name="PART_Popup"
                IsOpen="{TemplateBinding IsDropDownOpen}"
                Placement="Bottom"
                AllowsTransparency="true"
                Focusable="false"
                MinWidth="{Binding ActualWidth, ElementName=toggleButton}">
                <Border Background="#1A2736" BorderBrush="#2A3E55" BorderThickness="1"
                        MaxHeight="{TemplateBinding MaxDropDownHeight}">
                  <ScrollViewer>
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <Border Grid.Row="0" Background="#0A1520" Padding="14,10">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="180"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="Show: " Foreground="#8DA4B5" FontSize="12"
                   VerticalAlignment="Center" Margin="0,0,6,0"/>
        <ComboBox x:Name="LibFilter" Grid.Column="1" Style="{StaticResource LibCombo}"/>
        <TextBlock x:Name="LibCount" Grid.Column="2" Foreground="#A0C4E0" FontSize="12"
                   VerticalAlignment="Center" Margin="14,0,0,0"/>
        <Button x:Name="LibRandom" Grid.Column="3" Content="Apply Random"
                Background="#1A4A7A" Style="{StaticResource LibBtn}"/>
      </Grid>
    </Border>

    <ListBox x:Name="LibList" Grid.Row="1" Background="#0F1923"
             BorderThickness="0" Padding="6"
             SelectionMode="Extended"
             ScrollViewer.VerticalScrollBarVisibility="Auto"
             ScrollViewer.HorizontalScrollBarVisibility="Disabled">
      <ListBox.ItemsPanel>
        <ItemsPanelTemplate>
          <WrapPanel Orientation="Horizontal" IsItemsHost="True"/>
        </ItemsPanelTemplate>
      </ListBox.ItemsPanel>
      <ListBox.ItemContainerStyle>
        <Style TargetType="ListBoxItem">
          <Setter Property="Margin" Value="4"/>
          <Setter Property="Padding" Value="0"/>
          <Setter Property="Cursor" Value="Hand"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="Bd" BorderBrush="#1E3348" BorderThickness="2" CornerRadius="4"
                        Background="#111E2A">
                  <ContentPresenter/>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#3A5A8A"/>
                  </Trigger>
                  <Trigger Property="IsSelected" Value="True">
                    <Setter TargetName="Bd" Property="BorderBrush" Value="#D4A843"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Style>
      </ListBox.ItemContainerStyle>
      <ListBox.ItemTemplate>
        <DataTemplate>
          <Grid Width="260">
            <StackPanel>
              <Image Source="{Binding Thumb}" Width="260" Height="146" Stretch="UniformToFill"/>
              <TextBlock Text="{Binding Label}" Foreground="#A0C4E0" FontSize="10"
                         HorizontalAlignment="Center" Margin="2,3,2,1"
                         TextTrimming="CharacterEllipsis" MaxWidth="260"/>
              <TextBlock Text="{Binding GroupsLabel}" Foreground="#D4A843" FontSize="9"
                         HorizontalAlignment="Center" Margin="2,0,2,4"
                         TextTrimming="CharacterEllipsis" MaxWidth="260">
                <TextBlock.Style>
                  <Style TargetType="TextBlock">
                    <Style.Triggers>
                      <DataTrigger Binding="{Binding GroupsLabel}" Value="">
                        <Setter Property="Visibility" Value="Collapsed"/>
                      </DataTrigger>
                    </Style.Triggers>
                  </Style>
                </TextBlock.Style>
              </TextBlock>
            </StackPanel>
            <Border Background="#D4A843" CornerRadius="3"
                    HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="6" Padding="6,1"
                    Visibility="{Binding FavBadge}">
              <TextBlock Text="FAV" Foreground="#0F1923" FontSize="9" FontWeight="Bold"/>
            </Border>
          </Grid>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>

    <Border Grid.Row="2" Background="#0A1520" Padding="14,10">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="LibSel" Grid.Column="0" Foreground="#8DA4B5"
                   FontSize="11" VerticalAlignment="Center"
                   TextTrimming="CharacterEllipsis"
                   Text="Select an image to apply, or double-click a thumbnail. Ctrl/Shift-click for multi-select."/>
        <Button x:Name="LibApply"  Grid.Column="1" Content="Apply"
                Background="#2D6A3E" Style="{StaticResource LibBtn}" IsEnabled="False"/>
        <Button x:Name="LibFav"    Grid.Column="2" Content="Favorite"
                Background="#8A6A1F" Style="{StaticResource LibBtn}" IsEnabled="False"/>
        <Button x:Name="LibGroup"  Grid.Column="3" Content="Add to group..."
                Background="#2A3E55" Style="{StaticResource LibBtn}" IsEnabled="False"/>
        <Button x:Name="LibDelete" Grid.Column="4" Content="Delete"
                Background="#5A2020" Style="{StaticResource LibBtn}" IsEnabled="False"/>
        <Button x:Name="LibClose"  Grid.Column="5" Content="Close"
                Background="#2A3E55" Style="{StaticResource LibBtn}"/>
      </Grid>
    </Border>
  </Grid>
</Window>
'@
    $libReader = [System.Xml.XmlNodeReader]::new($LibXaml)
    $libWin = [Windows.Markup.XamlReader]::Load($libReader)
    $libWin.Owner = $Window

    $libList   = $libWin.FindName('LibList')
    $libFilter = $libWin.FindName('LibFilter')
    $libCount  = $libWin.FindName('LibCount')
    $libSel    = $libWin.FindName('LibSel')
    $libRandom = $libWin.FindName('LibRandom')
    $libApply  = $libWin.FindName('LibApply')
    $libFav    = $libWin.FindName('LibFav')
    $libGroup  = $libWin.FindName('LibGroup')
    $libDelete = $libWin.FindName('LibDelete')
    $libClose  = $libWin.FindName('LibClose')

    $rebuildFilter = {
        $prev = "$($libFilter.SelectedItem)"
        $libFilter.Items.Clear()
        foreach ($f in 'All','Saves','Favorites') { [void]$libFilter.Items.Add($f) }
        foreach ($g in (Get-GroupNames)) { [void]$libFilter.Items.Add("Group: $g") }
        $idx = 0
        for ($i = 0; $i -lt $libFilter.Items.Count; $i++) {
            if ("$($libFilter.Items[$i])" -eq $prev) { $idx = $i; break }
        }
        $libFilter.SelectedIndex = $idx
    }
    & $rebuildFilter

    # ---- Async thumbnail loading pool ----
    # Worker: read bytes, decode at thumb width, freeze, return. Defined as a string so
    # PowerShell.AddScript() doesn't pull in any of our parent-runspace state.
    $thumbWorker = @'
param($path, $width)
try {
    $bytes  = [System.IO.File]::ReadAllBytes($path)
    $stream = New-Object System.IO.MemoryStream(,$bytes)
    $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
    $bmp.BeginInit()
    $bmp.CacheOption      = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bmp.DecodePixelWidth = $width
    $bmp.StreamSource     = $stream
    $bmp.EndInit()
    $bmp.Freeze()
    $stream.Dispose()
    $bmp
} catch { $null }
'@
    $thumbPool = [runspacefactory]::CreateRunspacePool(1, 4)
    $thumbPool.Open()
    $thumbTasks = New-Object System.Collections.ArrayList

    $thumbPoll = New-Object System.Windows.Threading.DispatcherTimer
    $thumbPoll.Interval = [TimeSpan]::FromMilliseconds(80)
    $thumbPoll.add_Tick({
        $remaining = New-Object System.Collections.ArrayList
        foreach ($t in $thumbTasks) {
            if ($t.Handle.IsCompleted) {
                try {
                    $r = $t.PS.EndInvoke($t.Handle)
                    $bmp = if ($r -is [System.Collections.IList]) { $r[0] } else { $r }
                    if ($bmp) { $t.Item.Thumb = $bmp }
                } catch {}
                try { $t.PS.Dispose() } catch {}
            } else {
                [void]$remaining.Add($t)
            }
        }
        $thumbTasks.Clear()
        foreach ($r in $remaining) { [void]$thumbTasks.Add($r) }
        if ($thumbTasks.Count -eq 0) { $thumbPoll.Stop() }
    })

    $cancelThumbs = {
        # Best-effort cancellation: Stop pending PowerShell instances. Already-running
        # workers will finish anyway; their results just get discarded once the task is
        # off the list.
        foreach ($t in $thumbTasks) {
            try { $t.PS.Stop() } catch {}
            try { $t.PS.Dispose() } catch {}
        }
        $thumbTasks.Clear()
    }

    $queueThumb = {
        param($libItem, $width)
        $ps = [powershell]::Create()
        $ps.RunspacePool = $thumbPool
        [void]$ps.AddScript($thumbWorker).AddArgument($libItem.Path).AddArgument($width)
        $h = $ps.BeginInvoke()
        [void]$thumbTasks.Add(@{ PS = $ps; Handle = $h; Item = $libItem })
    }

    $favPath = Resolve-PathSafe $s.FavoritesFolder

    $reload = {
        $files = Get-LocalImages @($s.SaveFolder, $s.FavoritesFolder)
        $filter = "$($libFilter.SelectedItem)"
        $groupName = $null
        $groupPathSet = $null
        if ($filter.StartsWith('Group: ')) {
            $groupName = $filter.Substring(7)
            $g = Get-Group $groupName
            if ($g) { $groupPathSet = @{}; foreach ($p in @($g.Paths)) { $groupPathSet[$p] = $true } }
        }
        $Script:LibGroupFilter = $groupName
        if ($groupName) {
            $libDelete.Content    = "Remove from group"
            $libDelete.Background = (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#8A6A1F')))
            $libDelete.ToolTip    = "Remove the selected images from the '$groupName' group (files are not deleted)."
        } else {
            $libDelete.Content    = "Delete"
            $libDelete.Background = (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#5A2020')))
            $libDelete.ToolTip    = "Delete the selected files from disk."
        }
        # Cancel any thumbnail work in flight from a previous filter.
        & $cancelThumbs

        # Build a path -> [group names] index once per reload.
        $pathToGroups = @{}
        foreach ($g in @($Settings.Groups)) {
            foreach ($p in @($g.Paths)) {
                if (-not $pathToGroups.ContainsKey($p)) {
                    $pathToGroups[$p] = New-Object System.Collections.ArrayList
                }
                [void]$pathToGroups[$p].Add($g.Name)
            }
        }

        # Favoriting copies a file into the Favorites folder, so a favorited image exists in
        # both the save and favorites folders under the same name. Collapse those pairs: keep
        # the Favorites copy (so it shows once, with its badge) and drop the save-folder twin.
        $favNames = @{}
        foreach ($f in $files) {
            if ((Resolve-PathSafe $f.DirectoryName) -eq $favPath) { $favNames[$f.Name] = $true }
        }

        $items = New-Object System.Collections.ObjectModel.ObservableCollection[BgCycle.LibItem]
        foreach ($f in $files) {
            $isFav = (Resolve-PathSafe $f.DirectoryName) -eq $favPath
            if (-not $isFav -and $favNames.ContainsKey($f.Name)) { continue }   # twin of a favorite copy
            if ($groupName) {
                if (-not $groupPathSet -or -not $groupPathSet.ContainsKey($f.FullName)) { continue }
            } else {
                if ($filter -eq 'Saves'     -and $isFav) { continue }
                if ($filter -eq 'Favorites' -and -not $isFav) { continue }
            }
            $item = New-Object BgCycle.LibItem
            $item.Path = $f.FullName
            $item.Label = $f.Name
            $item.IsFavorite = $isFav
            $item.Thumb = $null   # filled in asynchronously
            $item.FavBadge = if ($isFav) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
            $gnames = if ($pathToGroups.ContainsKey($f.FullName)) { @($pathToGroups[$f.FullName]) } else { @() }
            $item.GroupsLabel = if ($gnames.Count -gt 0) { ($gnames -join '  -  ') } else { '' }
            $items.Add($item)
        }
        $libList.ItemsSource = $items
        $libCount.Text = "$($items.Count) image$(if ($items.Count -ne 1){'s'})"
        foreach ($b in @($libApply, $libFav, $libGroup, $libDelete)) { $b.IsEnabled = $false }
        $libSel.Text = "Select an image to apply, or double-click a thumbnail. Ctrl/Shift-click for multi-select."

        # Queue background thumb decodes; binding fires when each completes.
        foreach ($it in $items) { & $queueThumb $it 260 }
        if ($thumbTasks.Count -gt 0 -and -not $thumbPoll.IsEnabled) { $thumbPoll.Start() }
    }

    $libFilter.add_SelectionChanged({ & $reload })

    $libList.add_SelectionChanged({
        $sels = @($libList.SelectedItems)
        if ($sels.Count -eq 0) {
            $libSel.Text = "Select an image to apply, or double-click a thumbnail. Ctrl/Shift-click for multi-select."
            foreach ($b in @($libApply, $libFav, $libGroup, $libDelete)) { $b.IsEnabled = $false }
            return
        }
        if ($sels.Count -eq 1) {
            $libSel.Text = $sels[0].Path
            $libApply.IsEnabled = $true
        } else {
            $libSel.Text = "$($sels.Count) selected"
            $libApply.IsEnabled = $false   # apply only makes sense for one
        }
        $libFav.IsEnabled    = (@($sels | Where-Object { -not $_.IsFavorite }).Count -gt 0)
        $libGroup.IsEnabled  = $true
        $libDelete.IsEnabled = $true
    })

    $libList.add_MouseDoubleClick({
        $sel = $libList.SelectedItem
        if ($sel) {
            Set-Wallpaper -path $sel.Path -style $s.Style
        }
    })

    $libApply.add_Click({
        $sel = $libList.SelectedItem
        if ($sel) { Set-Wallpaper -path $sel.Path -style $s.Style }
    })

    $libRandom.add_Click({
        $items = $libList.ItemsSource
        if (-not $items -or $items.Count -eq 0) { return }
        $pick = Get-Random -InputObject @($items)
        Set-Wallpaper -path $pick.Path -style $s.Style
    })

    $libFav.add_Click({
        $sels = @($libList.SelectedItems | Where-Object { -not $_.IsFavorite })
        if ($sels.Count -eq 0) { return }
        Ensure-Folder $s.FavoritesFolder
        foreach ($it in $sels) {
            $dest = Join-Path $s.FavoritesFolder ([System.IO.Path]::GetFileName($it.Path))
            if (-not (Test-Path $dest)) { Copy-Item -LiteralPath $it.Path -Destination $dest }
            Log "Favorited: $($it.Label)"
        }
        Refresh-FavCount
        & $reload
    })

    $libDelete.add_Click({
        $sels = @($libList.SelectedItems)
        if ($sels.Count -eq 0) { return }
        $paths = @($sels | ForEach-Object { $_.Path })
        if ($Script:LibGroupFilter) {
            # Group-filter mode: strip from group, leave files alone.
            Remove-PathsFromGroup $Script:LibGroupFilter $paths
            Log "Removed $($paths.Count) image$(if ($paths.Count -ne 1){'s'}) from group '$($Script:LibGroupFilter)'."
            Refresh-GroupsList
            & $reload
            return
        }
        if ($sels.Count -eq 1) {
            $msg = "Delete this file?`n`n$($sels[0].Path)"
        } else {
            $msg = "Delete $($sels.Count) files?`n`nThis can't be undone."
        }
        $ans = [System.Windows.MessageBox]::Show($libWin, $msg, 'Confirm Delete',
            [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
            # A favorited image lives in both the save and favorites folders under the same
            # name; it's one image, so delete both copies.
            $allPaths = New-Object System.Collections.ArrayList
            foreach ($it in $sels) {
                $name = Split-Path -Leaf $it.Path
                foreach ($folder in @($s.SaveFolder, $s.FavoritesFolder)) {
                    [void]$allPaths.Add((Join-Path $folder $name))
                }
                Log "Deleted: $($it.Label)"
            }
            foreach ($p in $allPaths) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
            # Drop the deleted files (both copies) from any groups so they don't dangle
            foreach ($g in @($Settings.Groups)) {
                $g.Paths = @($g.Paths | Where-Object { $_ -notin $allPaths })
            }
            Save-Settings $Settings
            Refresh-FavCount
            Refresh-GroupsList
            & $reload
        }
    })

    $libGroup.add_Click({
        $sels = @($libList.SelectedItems)
        if ($sels.Count -eq 0) { return }
        $name = Show-AddToGroupDialog $libWin $sels.Count
        if (-not $name) { return }
        $paths = @($sels | ForEach-Object { $_.Path })
        $added = Add-PathsToGroup $name $paths
        Log "Added $added to group '$name'."
        Refresh-GroupsList
        & $rebuildFilter
    })

    $libClose.add_Click({ $libWin.Close() })

    $libWin.add_Closed({
        try { $thumbPoll.Stop() } catch {}
        & $cancelThumbs
        try { $thumbPool.Close() } catch {}
        try { $thumbPool.Dispose() } catch {}
    })

    & $reload
    [void]$libWin.ShowDialog()
}

$TxtMonitors.Text = ([System.Windows.Forms.Screen]::AllScreens |
    ForEach-Object { "$($_.Bounds.Width)x$($_.Bounds.Height)" }) -join '  '

# ---------- Helpers ----------
function Parse-IntOr($text, $default) {
    $n = 0
    if ([int]::TryParse($text, [ref]$n)) { $n } else { $default }
}

function Get-CustomThemeNames($listBox) {
    @($listBox.ItemsSource | Where-Object { $_.IsCustom } | ForEach-Object { $_.Name })
}

function Sync-Settings {
    $Settings.Sources.Bing.Enabled        = [bool]$ChkBingEnabled.IsChecked
    $Settings.Sources.Bing.AllowRepeats   = [bool]$ChkBingRepeat.IsChecked

    $Settings.Sources.Wallhaven.Enabled      = [bool]$ChkWhEnabled.IsChecked
    $Settings.Sources.Wallhaven.Themes       = Get-CheckedThemes $LstWhThemes
    $Settings.Sources.Wallhaven.CustomThemes = Get-CustomThemeNames $LstWhThemes
    $Settings.Sources.Wallhaven.MinFavorites = [Math]::Max(0, (Parse-IntOr $TxtWhMinFav.Text $Settings.Sources.Wallhaven.MinFavorites))
    $Settings.Sources.Wallhaven.SFW          = [bool]$ChkWhSfw.IsChecked
    $Settings.Sources.Wallhaven.AllowRepeats = [bool]$ChkWhRepeat.IsChecked

    $Settings.Sources.Reddit.Enabled      = [bool]$ChkRdEnabled.IsChecked
    $Settings.Sources.Reddit.Themes       = Get-CheckedThemes $LstRdThemes
    $Settings.Sources.Reddit.CustomThemes = Get-CustomThemeNames $LstRdThemes
    $Settings.Sources.Reddit.MinScore     = [Math]::Max(0, (Parse-IntOr $TxtRdMinScore.Text $Settings.Sources.Reddit.MinScore))
    $Settings.Sources.Reddit.Sort         = $RdSortVals[[Math]::Max(0, $CmbRdSort.SelectedIndex)]
    $Settings.Sources.Reddit.ClientId     = "$($TxtRdClientId.Text)".Trim()
    $Settings.Sources.Reddit.AllowRepeats = [bool]$ChkRdRepeat.IsChecked

    $Settings.Sources.Favorites.Enabled = [bool]$ChkFavEnabled.IsChecked

    $Settings.Sources.Groups.Enabled  = [bool]$ChkGrEnabled.IsChecked
    $Settings.Sources.Groups.Selected = Get-CheckedGroupNames
    if ($CmbGrMode.SelectedItem) { $Settings.Sources.Groups.Mode = "$($CmbGrMode.SelectedItem)" }

    $Settings.MinWidth            = Parse-IntOr $TxtW.Text $Settings.MinWidth
    $Settings.MinHeight           = Parse-IntOr $TxtH.Text $Settings.MinHeight
    $Settings.SaveFolder          = $TxtFolder.Text
    $Settings.FavoritesFolder     = $TxtFavFolder.Text
    $Settings.IntervalMin         = [Math]::Max(1, (Parse-IntOr $TxtInterval.Text $Settings.IntervalMin))
    $Settings.Style               = "$($CmbStyle.SelectedItem)"
    $Settings.KeepLast            = [Math]::Max(0, (Parse-IntOr $TxtKeep.Text $Settings.KeepLast))
    $Settings.StartRotateOnLaunch = [bool]$ChkStart.IsChecked
    $Settings.AutoCheckUpdates    = [bool]$ChkAutoUpdate.IsChecked

    Save-Settings $Settings
}

function Set-StatusDot($color) {
    $DotStatus.Fill = (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($color)))
}

# ---------- Theme add/remove handlers ----------
$BtnWhAdd.add_Click({
    Add-CustomTheme $LstWhThemes 'Wallhaven' $TxtWhCustom.Text
    $TxtWhCustom.Clear()
})
$BtnWhRemove.add_Click({ Remove-CheckedCustomThemes $LstWhThemes })
$BtnRdAdd.add_Click({
    Add-CustomTheme $LstRdThemes 'Reddit' $TxtRdCustom.Text
    $TxtRdCustom.Clear()
})
$BtnRdRemove.add_Click({ Remove-CheckedCustomThemes $LstRdThemes })

# Allow Enter in custom textbox to add
$TxtWhCustom.add_KeyDown({ if ($_.Key -eq 'Return') { $BtnWhAdd.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) } })
$TxtRdCustom.add_KeyDown({ if ($_.Key -eq 'Return') { $BtnRdAdd.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) } })

# ---------- Timer for rotation ----------
$timer = New-Object System.Windows.Threading.DispatcherTimer
$Script:NextRun = $null
$tickTimer = New-Object System.Windows.Threading.DispatcherTimer
$tickTimer.Interval = [TimeSpan]::FromSeconds(1)
$tickTimer.add_Tick({
    if ($Script:NextRun) {
        $remaining = $Script:NextRun - (Get-Date)
        if ($remaining.TotalSeconds -lt 0) { $remaining = [TimeSpan]::Zero }
        # TimeSpan format 'mm' is minutes-within-hour (0-59), not total minutes -
        # for intervals >= 1h we need an hours component or it looks like a 60-min countdown.
        if ($remaining.TotalHours -ge 1) {
            $TxtStatus.Text = ("Rotating - next in {0:h\:mm\:ss}" -f $remaining)
        } else {
            $TxtStatus.Text = ("Rotating - next in {0:mm\:ss}" -f $remaining)
        }
    }
})
$timer.add_Tick({
    Sync-Settings
    Cycle-Once-Async $Settings
    $Script:NextRun = (Get-Date).AddMinutes($Settings.IntervalMin)
})

# ---------- Button handlers ----------
$BtnDetect.add_Click({
    $r = Get-PrimaryResolution
    $TxtW.Text = "$($r.Width)"
    $TxtH.Text = "$($r.Height)"
    Log "Detected resolution: $($r.Width)x$($r.Height)"
})

function Browse-FolderInto($textBox) {
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.SelectedPath = $textBox.Text
    if ($fb.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $textBox.Text = $fb.SelectedPath
    }
}
function Open-FolderPath($path) {
    Ensure-Folder $path
    Start-Process explorer.exe $path
}

$BtnBrowse.add_Click({ Browse-FolderInto $TxtFolder })
$BtnBrowseFav.add_Click({ Browse-FolderInto $TxtFavFolder })
$BtnOpenSave.add_Click({ Open-FolderPath $TxtFolder.Text })
$BtnOpenFav.add_Click({ Open-FolderPath $TxtFavFolder.Text })

$BtnNow.add_Click({
    Sync-Settings
    Cycle-Once-Async $Settings
})

$BtnLocal.add_Click({
    Sync-Settings
    Apply-RandomLocal $Settings
})

$Script:BtnFavorite.add_Click({
    Sync-Settings
    Favorite-Current $Settings
    Refresh-FavCount
})

$Script:BtnDiscard.add_Click({
    Sync-Settings
    Discard-Current $Settings
})

function Step-History($delta) {
    Sync-Settings
    while ($true) {
        $idx = $Settings.HistoryIndex + $delta
        if ($idx -lt 0) { Log "At start of history."; Update-NavButtons; return }
        if ($idx -gt ($Settings.History.Count - 1)) {
            # End of forward history -> fetch new
            Cycle-Once-Async $Settings
            return
        }
        $path = $Settings.History[$idx]
        if (Test-Path -LiteralPath $path) {
            Set-Wallpaper -path $path -style $Settings.Style -NavigateToIndex $idx
            return
        }
        # Missing file; drop it and keep stepping in the same direction.
        Log "History entry missing, skipping: $(Split-Path -Leaf $path)"
        $hist = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $Settings.History.Count; $i++) {
            if ($i -ne $idx) { [void]$hist.Add($Settings.History[$i]) }
        }
        $Settings.History = @($hist)
        # If we removed something at or before the current index, shift index back by one.
        if ($idx -le $Settings.HistoryIndex) { $Settings.HistoryIndex = [Math]::Max(-1, $Settings.HistoryIndex - 1) }
        # Loop continues with the new (possibly shifted) state.
    }
}

$Script:BtnPrev.add_Click({ Step-History -1 })
$Script:BtnNext.add_Click({ Step-History  1 })

$Script:BtnReveal.add_Click({
    if (-not $Script:CurrentWallpaper -or -not (Test-Path -LiteralPath $Script:CurrentWallpaper)) {
        Log "No current wallpaper file to reveal."
        return
    }
    Start-Process explorer.exe ('/select,"{0}"' -f $Script:CurrentWallpaper)
})

# Preview link inside each subreddit row. CheckBox derives from ButtonBase so we filter
# by Tag (only the Preview Button has its Tag bound to the subreddit name).
$LstRdThemes.AddHandler(
    [System.Windows.Controls.Button]::ClickEvent,
    [System.Windows.RoutedEventHandler]{
        param($sender, $e)
        $src = $e.OriginalSource
        if ($src -is [System.Windows.Controls.Button] -and -not ($src -is [System.Windows.Controls.Primitives.ToggleButton]) -and $src.Tag) {
            $kind = "$($src.Uid)"
            switch ($kind) {
                'settings' { Show-SubOverrideDialog $Window "$($src.Tag)" }
                default    { Show-SourcePreview 'reddit' "$($src.Tag)" }
            }
            $e.Handled = $true
        }
    }
)
$LstWhThemes.AddHandler(
    [System.Windows.Controls.Button]::ClickEvent,
    [System.Windows.RoutedEventHandler]{
        param($sender, $e)
        $src = $e.OriginalSource
        if ($src -is [System.Windows.Controls.Button] -and -not ($src -is [System.Windows.Controls.Primitives.ToggleButton]) -and $src.Tag) {
            Show-SourcePreview 'wallhaven' "$($src.Tag)"
            $e.Handled = $true
        }
    }
)

$LnkRunBing.add_Click({ Sync-Settings; Cycle-Once-Async $Settings 'Bing' })
$LnkRunWh.add_Click({   Sync-Settings; Cycle-Once-Async $Settings 'Wallhaven' })
$LnkRunFav.add_Click({  Sync-Settings; Cycle-Once-Async $Settings 'Favorites' })
$LnkRunRd.add_Click({   Sync-Settings; Cycle-Once-Async $Settings 'Reddit' })
$LnkRunGr.add_Click({   Sync-Settings; Cycle-Once-Async $Settings 'Groups' })

$BtnGrDelete.add_Click({
    $checked = @($LstGroups.ItemsSource | Where-Object { $_.IsChecked })
    if ($checked.Count -eq 0) { Log "Check a group to delete (image files won't be removed)."; return }
    $msg = "Delete $($checked.Count) group$(if ($checked.Count -ne 1){'s'})? Image files will not be removed."
    $ans = [System.Windows.MessageBox]::Show($Window, $msg, 'Delete groups',
        [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
        foreach ($it in $checked) { Remove-GroupByName $it.Name }
        Refresh-GroupsList
        Log "Deleted $($checked.Count) group(s)."
    }
})

$BtnLibrary.add_Click({
    Sync-Settings
    Show-LibraryWindow $Settings
})

$Script:RotationActive = $false
function Set-RotationButton($active) {
    $Script:RotationActive = $active
    if ($active) {
        $BtnRotate.Content = 'Stop'
        $BtnRotate.Tag = [char]0xE71A   # Stop icon
        $BtnRotate.Background = (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#5A2020')))
        $BtnRotate.FontWeight = [System.Windows.FontWeights]::Normal
    } else {
        $BtnRotate.Content = 'Start Rotation'
        $BtnRotate.Tag = [char]0xE768   # Play icon
        $BtnRotate.Background = (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#1A4A7A')))
        $BtnRotate.FontWeight = [System.Windows.FontWeights]::Bold
    }
}

function Start-Rotation {
    Sync-Settings
    $timer.Interval = [TimeSpan]::FromMinutes($Settings.IntervalMin)
    $timer.Start()
    $tickTimer.Start()
    $Script:NextRun = (Get-Date).AddMinutes($Settings.IntervalMin)
    Set-RotationButton $true
    Set-StatusDot '#70C48A'
    Log "Rotation started - every $($Settings.IntervalMin) min."
    Cycle-Once-Async $Settings
}

function Stop-Rotation {
    $timer.Stop(); $tickTimer.Stop()
    $Script:NextRun = $null
    $TxtStatus.Text = 'Idle'
    Set-RotationButton $false
    Set-StatusDot '#555555'
    Log 'Rotation stopped.'
}

$BtnRotate.add_Click({
    if ($Script:RotationActive) { Stop-Rotation } else { Start-Rotation }
})

$Window.add_Closing({
    param($s, $e)
    # X button hides to tray; real shutdown happens via tray Exit (sets $ExitRequested).
    if (-not $Script:ExitRequested) {
        $e.Cancel = $true
        $Window.Hide()
        return
    }
    Sync-Settings
    $timer.Stop(); $tickTimer.Stop()
    if ($Script:CyclePoll)     { try { $Script:CyclePoll.Stop() } catch {} }
    if ($Script:CyclePS)       { try { $Script:CyclePS.Dispose() } catch {} }
    if ($Script:CycleRunspace) { try { $Script:CycleRunspace.Close() } catch {} }
})

function Initialize-App {
    # Called once at startup. Safe to invoke before window is shown (so app can
    # start hidden in tray with /minimized and still wire up rotation, etc.).
    if ($Script:AppInitialized) { return }
    $Script:AppInitialized = $true
    $r = Get-PrimaryResolution
    Log "BgCycle ready. Highest screen: $($r.Width)x$($r.Height)."
    # Adopt the existing wallpaper (from registry) if it's a real file, so Favorite/Discard work immediately
    try {
        $existing = (Get-ItemProperty 'HKCU:\Control Panel\Desktop' -Name Wallpaper -ErrorAction SilentlyContinue).Wallpaper
        if ($existing -and (Test-Path $existing)) {
            $Script:CurrentWallpaper = $existing
            $Script:BtnFavorite.IsEnabled = $true
            $Script:BtnDiscard.IsEnabled = $true
            $Script:BtnReveal.IsEnabled = $true
            Update-FavoriteButtonIcon
        }
    } catch {}
    # Restore wallpaper history nav state.
    Update-NavButtons
    if ($Settings.StartRotateOnLaunch) { Start-Rotation }
}

$Window.add_Loaded({ Initialize-App })

# ---------- "Run at Windows startup" shortcut ----------
function Get-StartupShortcutPath {
    Join-Path ([Environment]::GetFolderPath('Startup')) 'BgCycle.lnk'
}
function Format-StartupPath($p) {
    # Trim "...\Microsoft\Windows\" prefix so log shows just "Start Menu\..."
    ($p -split '\\Microsoft\\Windows\\', 2) | Select-Object -Last 1
}
function Test-StartupShortcut { Test-Path (Get-StartupShortcutPath) }
function Set-StartupShortcut {
    param([bool]$Enabled)
    $lnk = Get-StartupShortcutPath
    try {
        if ($Enabled) {
            $vbsPath = Join-Path $ScriptDir 'Start BgCycle.vbs'
            $wsh = New-Object -ComObject WScript.Shell
            try {
                $sc = $wsh.CreateShortcut($lnk)
                $sc.TargetPath       = $vbsPath
                $sc.Arguments        = '/minimized'
                $sc.WorkingDirectory = $ScriptDir
                $sc.Description      = 'BgCycle wallpaper cycler'
                if (Test-Path $IcoFile) { $sc.IconLocation = "$IcoFile,0" }
                $sc.Save()
            } finally {
                [Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) | Out-Null
            }
            Log "Startup shortcut created: $(Format-StartupPath $lnk)"
        } elseif (Test-Path $lnk) {
            Remove-Item -LiteralPath $lnk -Force
            Log "Startup shortcut removed: $(Format-StartupPath $lnk)"
        }
    } catch {
        Log "Startup shortcut error: $($_.Exception.Message)"
    }
}

# ---------- Tray icon + context menu ----------
function Show-MainWindow {
    if (-not $Window.IsVisible) { $Window.Show() }
    if ($Window.WindowState -eq [System.Windows.WindowState]::Minimized) {
        $Window.WindowState = [System.Windows.WindowState]::Normal
    }
    [void]$Window.Activate()
    # Topmost flip is the standard trick to force foreground on Windows.
    $Window.Topmost = $true
    $Window.Topmost = $false
    [void]$Window.Focus()
}

function Update-TrayTooltip {
    if (-not $Script:NotifyIcon) { return }
    $tip = 'BgCycle - Idle'
    if ($Script:RotationActive) {
        if ($Script:NextRun) {
            $rem = $Script:NextRun - (Get-Date)
            if ($rem.TotalSeconds -lt 0) { $rem = [TimeSpan]::Zero }
            if ($rem.TotalHours -ge 1) {
                $tip = "BgCycle - Next in {0:h\:mm\:ss}" -f $rem
            } else {
                $tip = "BgCycle - Next in {0:mm\:ss}" -f $rem
            }
        } else {
            $tip = 'BgCycle - Rotating'
        }
    }
    if ($Script:NotifyIcon.Text -ne $tip) { $Script:NotifyIcon.Text = $tip }
}

function Invoke-ButtonClick($btn) {
    if (-not $btn) { return }
    $btn.RaiseEvent(
        (New-Object System.Windows.RoutedEventArgs(
            [System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
}

function Build-TrayIcon {
    $ni = New-Object System.Windows.Forms.NotifyIcon
    $ni.Icon = Get-AppIcon
    $ni.Text = 'BgCycle'
    $ni.Visible = $true

    $menu = New-Object System.Windows.Forms.ContextMenuStrip

    # Cache glyphs that swap based on state.
    $Script:GlyphPause        = New-GlyphImage 0xE769   # Pause
    $Script:GlyphResume       = New-GlyphImage 0xE768   # Play
    $Script:GlyphFavorite     = New-GlyphImage 0xE734   # FavoriteStar (outline)
    $Script:GlyphFavoriteFill = New-GlyphImage 0xE735   # FavoriteStarFill

    $miShow     = $menu.Items.Add('Show window');   $miShow.Image     = New-GlyphImage 0xE8A7  # BackToWindow
    [void]$menu.Items.Add('-')
    $miCycleNow = $menu.Items.Add('Cycle Now');     $miCycleNow.Image = New-GlyphImage 0xE72C  # Refresh
    $miPrev     = $menu.Items.Add('Previous');      $miPrev.Image     = New-GlyphImage 0xE76B  # ChevronLeft
    $miNext     = $menu.Items.Add('Next');          $miNext.Image     = New-GlyphImage 0xE76C  # ChevronRight
    $miRandom   = $menu.Items.Add('Random Local');  $miRandom.Image   = New-GlyphImage 0xE8B1  # Shuffle
    $miPause    = $menu.Items.Add('Pause');         $miPause.Image    = $Script:GlyphPause
    [void]$menu.Items.Add('-')
    $miLibrary  = $menu.Items.Add('Library...');    $miLibrary.Image  = New-GlyphImage 0xE8B7  # Folder
    $miFavorite = $menu.Items.Add('Favorite');      $miFavorite.Image = $Script:GlyphFavorite
    $miExplore  = $menu.Items.Add('Explore');       $miExplore.Image  = New-GlyphImage 0xE838  # FolderOpen
    $miDiscard  = $menu.Items.Add('Discard');       $miDiscard.Image  = New-GlyphImage 0xE74D  # Delete
    [void]$menu.Items.Add('-')
    $miStartup  = $menu.Items.Add('Run at Windows startup')
    # CheckOnClick is deliberately off - it auto-toggles the visual before our
    # handler runs, which can briefly disagree with the file state. The click
    # handler sets Checked explicitly after creating/removing the shortcut.
    [void]$menu.Items.Add('-')
    $miExit     = $menu.Items.Add('Exit');          $miExit.Image     = New-GlyphImage 0xE7E8  # PowerButton

    # Menu clicks fire on the WinForms thread; marshal to WPF dispatcher.
    # BeginInvoke (async) so the tray stays responsive while modal dialogs (Library) are open.
    # Use .GetNewClosure() so the script blocks capture local menu-item refs.
    $miShow.add_Click({     $Window.Dispatcher.BeginInvoke([Action]{ Show-MainWindow }) | Out-Null })
    $miCycleNow.add_Click({ $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $BtnNow }) | Out-Null })
    $miPrev.add_Click({     $Window.Dispatcher.BeginInvoke([Action]{ Step-History -1 }) | Out-Null })
    $miNext.add_Click({     $Window.Dispatcher.BeginInvoke([Action]{ Step-History 1 }) | Out-Null })
    $miRandom.add_Click({   $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $BtnLocal }) | Out-Null })
    $miPause.add_Click({    $Window.Dispatcher.BeginInvoke([Action]{ if ($Script:RotationActive) { Stop-Rotation } else { Start-Rotation } }) | Out-Null })
    $miLibrary.add_Click({  $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $BtnLibrary }) | Out-Null })
    $miFavorite.add_Click({ $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $Script:BtnFavorite }) | Out-Null })
    $miExplore.add_Click({  $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $Script:BtnReveal }) | Out-Null })
    $miDiscard.add_Click({  $Window.Dispatcher.BeginInvoke([Action]{ Invoke-ButtonClick $Script:BtnDiscard }) | Out-Null })
    $miStartup.add_Click({
        $new = -not (Test-StartupShortcut)
        Set-StartupShortcut -Enabled:$new
        $Script:miStartup.Checked = $new
    })
    $miExit.add_Click({     $Window.Dispatcher.BeginInvoke([Action]{ Shutdown-App }) | Out-Null })

    # Hoist menu-item refs to script scope so the Opening handler can reach them
    # without needing GetNewClosure() (which would snapshot script-scope variables
    # like $Script:CurrentWallpaper and read stale values).
    $Script:miPause    = $miPause
    $Script:miPrev     = $miPrev
    $Script:miFavorite = $miFavorite
    $Script:miDiscard  = $miDiscard
    $Script:miExplore  = $miExplore
    $Script:miStartup  = $miStartup

    # Refresh dynamic state right before the menu opens. Same thread as dispatcher,
    # so no Dispatcher.Invoke wrapper needed.
    $menu.add_Opening({
        if ($Script:RotationActive) {
            $Script:miPause.Text  = 'Pause'
            $Script:miPause.Image = $Script:GlyphPause
        } else {
            $Script:miPause.Text  = 'Resume'
            $Script:miPause.Image = $Script:GlyphResume
        }
        $hasCur = $false
        if ($Script:CurrentWallpaper) {
            try { $hasCur = Test-Path -LiteralPath $Script:CurrentWallpaper } catch { $hasCur = $false }
        }
        $Script:miFavorite.Enabled = $hasCur
        $Script:miDiscard.Enabled  = $hasCur
        $Script:miExplore.Enabled  = $hasCur
        $Script:miPrev.Enabled     = ($Settings.HistoryIndex -gt 0)
        $Script:miFavorite.Image   = if ($hasCur -and (Test-CurrentIsFavorite)) { $Script:GlyphFavoriteFill } else { $Script:GlyphFavorite }
        $Script:miStartup.Checked  = Test-StartupShortcut
    })

    # Double-click tray icon -> show window.
    $ni.add_MouseDoubleClick({
        if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            $Window.Dispatcher.BeginInvoke([Action]{ Show-MainWindow }) | Out-Null
        }
    })

    $ni.ContextMenuStrip = $menu
    $Script:NotifyIcon = $ni
    $Script:TrayMenu   = $menu

    # Tooltip countdown timer.
    $Script:TrayTooltipTimer = New-Object System.Windows.Threading.DispatcherTimer
    $Script:TrayTooltipTimer.Interval = [TimeSpan]::FromSeconds(1)
    $Script:TrayTooltipTimer.add_Tick({ Update-TrayTooltip })
    $Script:TrayTooltipTimer.Start()
}

function Shutdown-App {
    $Script:ExitRequested = $true
    if ($Script:TrayTooltipTimer) { try { $Script:TrayTooltipTimer.Stop() } catch {} }
    if ($Script:ShowWindowWait)   { try { [void]$Script:ShowWindowWait.Unregister($null) } catch {} }
    if ($Script:NotifyIcon) {
        $Script:NotifyIcon.Visible = $false
        $Script:NotifyIcon.Dispose()
        $Script:NotifyIcon = $null
    }
    if ($Window.IsVisible) {
        # Triggers Closing handler which now sees $ExitRequested and runs real cleanup.
        $Window.Close()
    } else {
        # Window never shown - Close() would do nothing useful; run cleanup inline.
        Sync-Settings
        $timer.Stop(); $tickTimer.Stop()
        if ($Script:CyclePoll)     { try { $Script:CyclePoll.Stop() } catch {} }
        if ($Script:CyclePS)       { try { $Script:CyclePS.Dispose() } catch {} }
        if ($Script:CycleRunspace) { try { $Script:CycleRunspace.Close() } catch {} }
    }
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
    if ($Script:InstanceMutex) {
        try { $Script:InstanceMutex.ReleaseMutex() } catch {}
        $Script:InstanceMutex.Dispose()
        $Script:InstanceMutex = $null
    }
}

# ---------- Listen for second-instance "show window" signal ----------
function Register-ShowWindowWait {
    $cb = [System.Threading.WaitOrTimerCallback]{
        param($state, $timedOut)
        $Window.Dispatcher.BeginInvoke([Action]{ Show-MainWindow }) | Out-Null
    }
    $Script:ShowWindowWait = [System.Threading.ThreadPool]::RegisterWaitForSingleObject(
        $Script:ShowWindowEvent, $cb, $null, -1, $false)
}

# ---------- Updates ----------
$Script:UpdateSync = [hashtable]::Synchronized(@{ Status = 'idle'; Remote = $null })
$Script:UpdatePS = $null; $Script:UpdateRS = $null; $Script:UpdateHandle = $null; $Script:UpdatePoll = $null
$Script:UpdateManual = $false
$Script:UpdateRemoteVersion = $null

function Show-UpdateAvailable($remoteVer) {
    $Script:UpdateRemoteVersion = $remoteVer
    if ($BtnUpdateBanner) { $BtnUpdateBanner.Visibility = [System.Windows.Visibility]::Visible }
    if ($BtnUpdateNow)    { $BtnUpdateNow.Visibility    = [System.Windows.Visibility]::Visible }
    if ($TxtUpdateStatus) { $TxtUpdateStatus.Text = "Update available: v$remoteVer (you have v$($Script:Version))." }
}

function Check-ForUpdates {
    # Async so the UI never blocks on the network: a background runspace fetches the raw
    # BgCycle.ps1 from main and parses its version; a poll timer marshals the result back.
    param([switch]$Manual)
    if ($Script:UpdateSync.Status -eq 'running') { return }
    $Script:UpdateManual = [bool]$Manual
    $Script:UpdateSync.Status = 'running'
    $Script:UpdateSync.Remote = $null
    if ($Manual -and $TxtUpdateStatus) { $TxtUpdateStatus.Text = 'Checking...' }

    $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'MTA'; $rs.Open()
    $rs.SessionStateProxy.SetVariable('sync', $Script:UpdateSync)
    $rs.SessionStateProxy.SetVariable('url',  $Script:UpdateUrl)
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript({
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
            # WebClient.DownloadString returns a string. (Invoke-WebRequest hands back a byte[]
            # for the application/vnd.github.raw content-type, which the regex can't match.)
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add('User-Agent', 'BgCycle-UpdateCheck')
            $wc.Headers.Add('Accept', 'application/vnd.github.raw')
            $txt = $wc.DownloadString($url)
            $wc.Dispose()
            $m = [regex]::Match($txt, '\$Script:Version\s*=\s*''([\d.]+)''')
            if ($m.Success) { $sync.Remote = $m.Groups[1].Value }
            $sync.Status = 'done'
        } catch { $sync.Status = 'error' }
    })
    $Script:UpdateRS = $rs; $Script:UpdatePS = $ps
    $Script:UpdateHandle = $ps.BeginInvoke()

    $poll = New-Object System.Windows.Threading.DispatcherTimer
    $poll.Interval = [TimeSpan]::FromMilliseconds(300)
    $poll.add_Tick({
        if ($Script:UpdateSync.Status -eq 'running') { return }
        $Script:UpdatePoll.Stop()
        try { [void]$Script:UpdatePS.EndInvoke($Script:UpdateHandle) } catch {}
        try { $Script:UpdatePS.Dispose() } catch {}
        try { $Script:UpdateRS.Close() } catch {}
        $Script:UpdatePS = $null; $Script:UpdateRS = $null; $Script:UpdateHandle = $null; $Script:UpdatePoll = $null
        $remote = "$($Script:UpdateSync.Remote)"
        if ($Script:UpdateSync.Status -eq 'error' -or -not $remote) {
            if ($Script:UpdateManual) { $TxtUpdateStatus.Text = 'Update check failed - try again later.'; Log 'Update check failed.' }
            return
        }
        try {
            if ([version]$remote -gt [version]$Script:Version) {
                Show-UpdateAvailable $remote
                Log "Update available: v$remote (current v$($Script:Version)). See Settings tab to update."
            } elseif ($Script:UpdateManual) {
                $TxtUpdateStatus.Text = "You're up to date (v$($Script:Version))."
            }
        } catch {
            if ($Script:UpdateManual) { $TxtUpdateStatus.Text = 'Update check failed - try again later.' }
        }
    })
    $Script:UpdatePoll = $poll
    $poll.Start()
}

function Invoke-SelfUpdate {
    $remote = $Script:UpdateRemoteVersion
    $verMsg = if ($remote) { "v$remote" } else { 'the latest version' }

    $self = if ($PSCommandPath) { $PSCommandPath } else { Join-Path $ScriptDir 'BgCycle.ps1' }
    $tmp  = Join-Path $env:TEMP ("BgCycle_update_{0}.ps1" -f ([guid]::NewGuid().ToString('N')))
    if ($TxtUpdateStatus) { $TxtUpdateStatus.Text = "Updating to $verMsg..." }
    Log "Updating to $verMsg..."
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'BgCycle-UpdateCheck')
        $wc.Headers.Add('Accept', 'application/vnd.github.raw')
        $wc.DownloadFile($Script:UpdateUrl, $tmp)
        $wc.Dispose()
    } catch {
        [System.Windows.MessageBox]::Show($Window, "Download failed:`n$($_.Exception.Message)", 'Update', 'OK', 'Error') | Out-Null
        return
    }
    # Sanity-check the download before clobbering ourselves.
    $newTxt = ''
    try { $newTxt = Get-Content -LiteralPath $tmp -Raw } catch {}
    if (($newTxt.Length -lt 1000) -or ($newTxt -notmatch '\$Script:Version\s*=\s*''[\d.]+''')) {
        [System.Windows.MessageBox]::Show($Window, 'The download did not look like a valid BgCycle script. Update aborted.', 'Update', 'OK', 'Warning') | Out-Null
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        return
    }
    try {
        # Roll a single backup of the script and the settings (overwritten each update) in case
        # the new version mangles either, then apply.
        Copy-Item -LiteralPath $self -Destination "$self.bak" -Force
        if (Test-Path -LiteralPath $SettingsFile) { Copy-Item -LiteralPath $SettingsFile -Destination "$SettingsFile.bak" -Force }
        Copy-Item -LiteralPath $tmp  -Destination $self -Force
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    } catch {
        [System.Windows.MessageBox]::Show($Window, "Couldn't replace the script:`n$($_.Exception.Message)", 'Update', 'OK', 'Error') | Out-Null
        return
    }
    Log "Updated to $verMsg. Restarting..."
    # Relaunch through a delayed helper so this instance can exit and free the single-instance
    # mutex before the new one starts (otherwise the new copy just re-shows the old window).
    $vbs = Join-Path $ScriptDir 'Start BgCycle.vbs'
    $relaunch = if (Test-Path -LiteralPath $vbs) {
        "Start-Sleep -Seconds 2; Start-Process -FilePath '$vbs'"
    } else {
        "Start-Sleep -Seconds 2; Start-Process -FilePath 'powershell.exe' -ArgumentList '-ExecutionPolicy','Bypass','-File','$self'"
    }
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden `
        -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-Command', $relaunch | Out-Null
    Shutdown-App
}

function Start-UpdateServices {
    $BtnCheckUpdate.add_Click({ Check-ForUpdates -Manual })
    $BtnUpdateNow.add_Click({   Invoke-SelfUpdate })
    $BtnUpdateBanner.add_Click({ Invoke-SelfUpdate })
    # Re-check every 4 hours; the tick honours the current checkbox state.
    $Script:UpdateTimer = New-Object System.Windows.Threading.DispatcherTimer
    $Script:UpdateTimer.Interval = [TimeSpan]::FromHours(4)
    $Script:UpdateTimer.add_Tick({ if ($ChkAutoUpdate.IsChecked) { Check-ForUpdates } })
    $Script:UpdateTimer.Start()
    # One check on launch if auto-check is enabled.
    if ($ChkAutoUpdate.IsChecked) { Check-ForUpdates }
}

# ---------- Main ----------
Build-TrayIcon
Register-ShowWindowWait
Initialize-App
Start-UpdateServices

if (-not $Minimized) { $Window.Show() }

[System.Windows.Threading.Dispatcher]::Run()
