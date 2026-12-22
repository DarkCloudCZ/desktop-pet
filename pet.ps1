$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

$Base = Join-Path $env:USERPROFILE '.claude\desktop-pet'
$EventsDir = Join-Path $Base 'events'
$RegistryDir = Join-Path $env:USERPROFILE '.claude\sessions'
$HeartbeatFile = Join-Path $Base 'pet.heartbeat'
$LogFile = Join-Path $Base 'pet.log'
$ConfigFile = Join-Path $Base 'config.json'
New-Item -ItemType Directory -Force -Path $EventsDir | Out-Null

$Mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeDesktopPet')
try { if (-not $Mutex.WaitOne(0)) { exit } } catch [System.Threading.AbandonedMutexException] { }

if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) { Remove-Item -LiteralPath $LogFile -Force }
function Write-Log([string]$Message) {
    try { Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message) -Encoding UTF8 } catch { }
}

$Config = [ordered]@{
    alertPosition = 'mouse'
    runTo = 'attention'
    minTurnSeconds = 60
    alertSeconds = 8
    holdSeconds = 20
    autoHideMinutes = 3
    sound = $true
    scale = 4
    walkSpeed = 45
    alertOnPermission = $true
    quitAfterMinutesWithoutSessions = 10
    birthday = ''
    showHints = $true
    showDoneSummary = $true
    nudgeMinutes = 5
    hideOnFullscreen = $true
    hotkey = 'Ctrl+Alt+C'
    repoColors = $true
    reactToTyping = $true
    perchOnWindows = $true
    effects = $true
    language = 'en'
    checkUpdates = $true
    devMode = $false
    hiddenAnimations = @()
}
function Save-Config {
    try { $Config | ConvertTo-Json | Set-Content -LiteralPath $ConfigFile -Encoding UTF8 } catch { Write-Log "config save: $_" }
}
if (Test-Path -LiteralPath $ConfigFile) {
    try {
        $json = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $json.PSObject.Properties) { if ($Config.Contains($p.Name)) { $Config[$p.Name] = $p.Value } }
        if (@($json.PSObject.Properties).Count -lt $Config.Count) { Save-Config }
    } catch { Write-Log "config read: $_" }
} else { Save-Config }
$PetVersion = try { (Get-Content -LiteralPath (Join-Path $Base 'VERSION') -Raw).Trim() } catch { '' }
if ($PetVersion -notmatch '^\d+\.\d+\.\d+$') { $PetVersion = '0.0.0' }

Add-Type -Namespace ClaudePet -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
[DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
[DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
public static bool ClickedOutside(uint myPid) {
    if ((GetAsyncKeyState(1) & 0x8000) == 0 && (GetAsyncKeyState(2) & 0x8000) == 0) return false;
    POINT p; GetCursorPos(out p);
    uint pid; GetWindowThreadProcessId(WindowFromPoint(p), out pid);
    return pid != myPid;
}
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
[StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
[DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
[DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr mon, ref MONITORINFO mi);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
public static bool ForegroundFullscreen(uint myPid) {
    IntPtr h = GetForegroundWindow();
    if (h == IntPtr.Zero) return false;
    uint pid; GetWindowThreadProcessId(h, out pid);
    if (pid == myPid) return false;
    var cls = new System.Text.StringBuilder(64); GetClassName(h, cls, 64);
    string c = cls.ToString();
    if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return false;
    RECT r; if (!GetWindowRect(h, out r)) return false;
    var mi = new MONITORINFO(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
    if (!GetMonitorInfo(MonitorFromWindow(h, 2), ref mi)) return false;
    return r.Left <= mi.rcMonitor.Left && r.Top <= mi.rcMonitor.Top && r.Right >= mi.rcMonitor.Right && r.Bottom >= mi.rcMonitor.Bottom;
}
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
public static IntPtr WindowAt(int x, int y, uint myPid) {
    POINT p; p.X = x; p.Y = y;
    IntPtr h = GetAncestor(WindowFromPoint(p), 2);
    if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h)) return IntPtr.Zero;
    uint pid; GetWindowThreadProcessId(h, out pid);
    if (pid == myPid) return IntPtr.Zero;
    var cls = new System.Text.StringBuilder(64); GetClassName(h, cls, 64);
    string c = cls.ToString();
    if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return IntPtr.Zero;
    return h;
}
[DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
public static bool FrameRect(IntPtr h, out RECT r) {
    if (DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(RECT))) == 0) return true;
    return GetWindowRect(h, out r);
}
public static IntPtr ForegroundCandidate(uint myPid) {
    IntPtr h = GetForegroundWindow();
    if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h)) return IntPtr.Zero;
    uint pid; GetWindowThreadProcessId(h, out pid);
    if (pid == myPid) return IntPtr.Zero;
    var cls = new System.Text.StringBuilder(64); GetClassName(h, cls, 64);
    string c = cls.ToString();
    if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return IntPtr.Zero;
    return h;
}
static bool[] keyDown = new bool[256];
public static int NewKeyPresses() {
    int n = 0;
    for (int vk = 0x08; vk <= 0x5A; vk++) {
        if (vk > 0x0D && vk < 0x20) continue;
        if (vk > 0x20 && vk < 0x30) continue;
        bool down = (GetAsyncKeyState(vk) & 0x8000) != 0;
        if (down && !keyDown[vk]) n++;
        keyDown[vk] = down;
    }
    return n;
}
[DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
[DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
public static bool Alive(int pid) {
    IntPtr h = OpenProcess(0x1000, false, pid);
    if (h == IntPtr.Zero) return Marshal.GetLastWin32Error() == 5;
    uint code;
    bool ok = GetExitCodeProcess(h, out code);
    CloseHandle(h);
    return ok && code == 259;
}
'@

function New-Color([string]$Hex) { [System.Windows.Media.ColorConverter]::ConvertFromString($Hex) }
function New-Brush([string]$Hex) { $b = New-Object System.Windows.Media.SolidColorBrush (New-Color $Hex); $b.Freeze(); $b }

$Palette = @{ 'O' = New-Color '#D97757'; 'D' = New-Color '#A3502F'; 'K' = New-Color '#231A15'; 'P' = New-Color '#F2A58E'; 'L' = New-Color '#EC9B80'
    'B' = New-Color '#3F5FB5'; 'Q' = New-Color '#E8B020'; 'R' = New-Color '#E04848'; 'G' = New-Color '#7A7A7A'
    'W' = New-Color '#FFFFFF'; 'H' = New-Color '#E5484D'; 'N' = New-Color '#2E2420'; 'M' = New-Color '#7A5238'
    'C' = New-Color '#8B2E2E'; 'U' = New-Color '#3B4FA0'; 'T' = New-Color '#6FE0D2'; 'S' = New-Color '#BDBDBD'; 'Y' = New-Color '#F5D142'; 'V' = New-Color '#5BAA4A'; 'Z' = New-Color '#1E90FF'
    'A' = New-Color '#F48FB1'; 'E' = New-Color '#A8D8F0'; 'F' = New-Color '#4E6B3A'; 'I' = New-Color '#F7C6D9'; 'J' = New-Color '#8E5BC2'; 'X' = New-Color '#C9A46A' }

function New-Sprite([string[]]$Rows) {
    $sh = $Rows.Count
    $sw = $Rows[0].Length
    $pixels = New-Object byte[] ($sw * $sh * 4)
    for ($y = 0; $y -lt $sh; $y++) {
        if ($Rows[$y].Length -ne $sw) { throw "sprite row $y has width $($Rows[$y].Length)" }
        for ($x = 0; $x -lt $sw; $x++) {
            $c = $Palette[[string]$Rows[$y][$x]]
            if ($null -eq $c) { continue }
            $i = ($y * $sw + $x) * 4
            $pixels[$i] = $c.B; $pixels[$i + 1] = $c.G; $pixels[$i + 2] = $c.R; $pixels[$i + 3] = 255
        }
    }
    $bmp = New-Object System.Windows.Media.Imaging.WriteableBitmap($sw, $sh, 96, 96, [System.Windows.Media.PixelFormats]::Bgra32, $null)
    $bmp.WritePixels((New-Object System.Windows.Int32Rect(0, 0, $sw, $sh)), $pixels, $sw * 4, 0)
    $bmp.Freeze()
    $bmp
}

$SpriteW = 24
$SpriteH = 16
$BoxEyes = @{
    open = @('OOKOOOOKOO', 'OOKOOOOKOO', 'OOOOOOOOOO')
    closed = @('OOOOOOOOOO', 'OOKOOOOKOO', 'OOOOOOOOOO')
    happy = @('OOKOOOOKOO', 'OKOKOOKOKO', 'OOOOOOOOOO')
    squint = @('OKOOOOOOKO', 'OOKOOOOKOO', 'OKOOOOOOKO')
    wide = @('OKKOOOKKOO', 'OKKOOOKKOO', 'OOOOOOOOOO')
    side = @('OOOKOOOOKO', 'OOOKOOOOKO', 'OOOOOOOOOO')
    spidey = @('OKKKOOKKKO', 'OKWKOOKWKO', 'OOKKOOKKOO')
    wink = @('OOOOOOOKOO', 'OKKKOOOKOO', 'OOOOOOOOOO')
    angry = @('OKOOOOOOKO', 'OOKOOOOKOO', 'OOKKOOKKOO')
    dizzy = @('OKKKOOKKKO', 'OKOKOOKOKO', 'OKKOOOKKOO')
    back = @('OOOOOOOOOO', 'OOOOOOOOOO', 'OOOOOOOOOO')
    yawn = @('OOOOOOOOOO', 'OOKOOOOKOO', 'OOOOKKOOOO')
    sneeze = @('OKOOOOOOKO', 'OOKOOOOKOO', 'OOOOKKOOOO')
    sad = @('OOOKOOKOOO', 'OOKOOOOKOO', 'OOOOOOOOOO')
    stoned = @('OOOOOOOOOO', 'OKKKOOKKKO', 'ORRROORRRO')
    chill = @('OOOOOOOOOO', 'OKKKOOKKKO', 'OOKOOOOKOO')
    wired = @('OWWWOOWWWO', 'OWKWOOWKWO', 'OWWWOOWWWO')
    evil = @('OKOOOOOOKO', 'OOKKOOKKOO', 'OOOOOOOOOO')
    drunk = @('OOKOOOOOOO', 'OOKOOOKKKO', 'OOOOOOOOOO')
}
$BoxLayers = @{
    headphones = @(@(-2, 9, 'BBBBBB'), @(-1, 7, 'BB......BB'), @(0, 6, 'BB'), @(0, 16, 'BB'), @(1, 6, 'BB'), @(1, 16, 'BB'))
    qmark = @(@(-6, 10, 'QQQ'), @(-5, 12, 'Q'), @(-4, 11, 'Q'), @(-2, 11, 'Q'))
    bang = @(@(-6, 11, 'RR'), @(-5, 11, 'RR'), @(-4, 11, 'RR'), @(-2, 11, 'RR'))
    heart = @(@(-6, 10, 'HH.HH'), @(-5, 10, 'HHHHH'), @(-4, 11, 'HHH'), @(-3, 12, 'H'))
    flag = @(@(-6, 17, 'GKWK'), @(-5, 17, 'GWKW'), @(-4, 17, 'GKWK'), @(-3, 17, 'G'), @(-2, 17, 'G'))
    shades = @(@(1, 6, 'KKKKKKKKKKKK'), @(2, 8, 'KWK..KWK'), @(3, 9, 'KK..KK'))
    hat = @(@(-3, 9, 'NNNNNN'), @(-2, 9, 'MMMMMM'), @(-1, 7, 'NNNNNNNNNN'))
    chef = @(@(-6, 10, 'WWWW'), @(-5, 8, 'WWWWWWWW'), @(-4, 8, 'WWWWWWWW'), @(-3, 9, 'WWWWWW'), @(-2, 9, 'SSSSSS'), @(-1, 9, 'WWWWWW'))
    specs = @(@(0, 8, 'CCC..CCC'), @(1, 8, 'C.CCCC.C'), @(2, 8, 'C.C..C.C'), @(3, 8, 'CCC..CCC'))
    book = @(@(2, 19, 'UUU'), @(3, 19, 'UWU'), @(4, 19, 'UWU'), @(5, 19, 'UUU'))
    laptopA = @(@(3, 19, 'GGGGG'), @(4, 19, 'GTTTG'), @(5, 19, 'GTWTG'), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
    laptopB = @(@(3, 19, 'GGGGG'), @(4, 19, 'GTWTG'), @(5, 19, 'GTTTG'), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
    mug1 = @(@(-1, 19, 'W'), @(0, 20, 'W'), @(1, 19, 'KMMK'), @(2, 19, 'KSSKK'), @(3, 19, 'KSSKK'), @(4, 19, 'KKKK'))
    mug2 = @(@(-1, 20, 'W'), @(0, 19, 'W'), @(1, 19, 'KMMK'), @(2, 19, 'KSSKK'), @(3, 19, 'KSSKK'), @(4, 19, 'KKKK'))
    pan1 = @(@(0, 21, 'VV'), @(1, 20, 'K..K'), @(2, 18, 'GGKKKK'))
    pan2 = @(@(-2, 21, 'VV'), @(-1, 22, 'V'), @(1, 20, 'K..K'), @(2, 18, 'GGKKKK'))
    magnifier = @(@(0, 19, 'GGG'), @(1, 19, 'GTG'), @(2, 19, 'GGG'), @(3, 18, 'G'))
    clockA = @(@(-7, 18, '.KKK.'), @(-6, 18, 'KWKWK'), @(-5, 18, 'KWKKK'), @(-4, 18, 'KWWWK'), @(-3, 18, '.KKK.'), @(-2, 17, 'K'), @(-1, 16, 'K'))
    clockB = @(@(-7, 18, '.KKK.'), @(-6, 18, 'KWWWK'), @(-5, 18, 'KWKWK'), @(-4, 18, 'KWKWK'), @(-3, 18, '.KKK.'), @(-2, 17, 'K'), @(-1, 16, 'K'))
    lens = @(@(0, 12, '.UUU.'), @(1, 12, 'U...U'), @(2, 12, 'U...U'), @(3, 12, '.UUU.'), @(4, 16, 'U'), @(5, 17, 'U'))
    button = @(@(5, 21, 'Y'), @(6, 20, 'GGG'), @(7, 19, 'GGGGG'))
    hammerUp = @(@(-4, 18, 'GGG'), @(-3, 18, 'GGG'), @(-2, 19, 'M'), @(-1, 19, 'M'), @(0, 19, 'M'), @(1, 19, 'M'))
    hammerDown = @(@(4, 19, 'M'), @(4, 20, 'GGG'), @(5, 20, 'GGG'), @(3, 23, 'Y'), @(5, 18, 'Y'))
    spiralA = @(@(-7, 9, 'UUUUUU'), @(-6, 9, 'U....U'), @(-5, 9, 'U.UB.U'), @(-4, 9, 'U.U..U'), @(-3, 9, 'U.UUUU'), @(-2, 9, 'U'))
    spiralB = @(@(-7, 10, 'UUUUUU'), @(-6, 10, 'U....U'), @(-5, 10, 'U.BU.U'), @(-4, 10, 'U..U.U'), @(-3, 10, 'UUUU.U'), @(-2, 15, 'U'))
    kiteA = @(@(-7, 18, '..Y..'), @(-6, 18, '.YMY.'), @(-5, 18, 'YMMMY'), @(-4, 18, '.YMY.'), @(-3, 18, '..Y..'), @(-2, 19, 'S'), @(-1, 19, 'S'), @(0, 19, 'S'), @(-2, 21, 'R'), @(-1, 22, 'R'))
    kiteB = @(@(-6, 19, '..Y..'), @(-5, 19, '.YMY.'), @(-4, 19, 'YMMMY'), @(-3, 19, '.YMY.'), @(-2, 19, '..Y..'), @(-1, 19, 'S'), @(0, 19, 'S'), @(-1, 22, 'R'), @(0, 23, 'R'))
    melt = @(@(4, 7, 'CCCCCCCCCC'), @(5, 7, 'C.CC.CC.CC'), @(6, 8, 'C..C..C'), @(7, 8, 'C.....C'), @(3, 10, 'CCCC'))
    anger = @(@(-5, 16, 'R.R'), @(-4, 17, 'R'), @(-3, 16, 'R.R'))
    starsA = @(@(-2, 6, 'Y'), @(-4, 11, 'Y'), @(-2, 17, 'Y'))
    starsB = @(@(-4, 7, 'Y'), @(-2, 12, 'Y'), @(-4, 16, 'Y'))
    tophat = @(@(-7, 10, 'KKKK'), @(-6, 10, 'KKKK'), @(-5, 10, 'KKKK'), @(-4, 10, 'KKKK'), @(-3, 10, 'RRRR'), @(-2, 10, 'KKKK'), @(-1, 8, 'KKKKKKKK'))
    mustache = @(@(4, 10, 'KKKK'), @(5, 9, 'K....K'))
    barUp = @(@(-3, 3, 'UU'), @(-3, 19, 'UU'), @(-2, 3, 'UUSSSSSSSSSSSSSSUU'), @(-1, 3, 'UU'), @(-1, 19, 'UU'))
    barDown = @(@(2, 3, 'UU'), @(2, 19, 'UU'), @(3, 3, 'UUSSSSSSSSSSSSSSUU'), @(4, 3, 'UU'), @(4, 19, 'UU'))
    sparkA = @(@(-7, 11, 'Z'), @(-6, 11, 'Z'), @(-5, 9, 'ZZZZZ'), @(-4, 11, 'Z'), @(-3, 11, 'Z'), @(-5, 4, 'Z'), @(-4, 3, 'ZZZ'), @(-3, 4, 'Z'), @(-2, 14, 'Z'))
    sparkB = @(@(-7, 5, 'Z'), @(-6, 5, 'Z'), @(-5, 3, 'ZZZZZ'), @(-4, 5, 'Z'), @(-3, 5, 'Z'), @(-7, 13, 'Z'), @(-6, 12, 'ZZZ'), @(-5, 13, 'Z'), @(-2, 9, 'Z'))
    bulbA = @(@(-6, 11, 'YY'), @(-5, 10, 'YYYY'), @(-4, 10, 'YYYY'), @(-3, 11, 'SS'))
    bulbB = @(@(-6, 11, 'YY'), @(-5, 10, 'YYYY'), @(-4, 10, 'YYYY'), @(-3, 11, 'SS'), @(-6, 8, 'Y'), @(-6, 15, 'Y'), @(-4, 7, 'Y'), @(-4, 16, 'Y'))
    skateboard = @(@(8, 6, 'CCCCCCCCCCCC'), @(9, 7, 'YY'), @(9, 15, 'YY'))
    wingsUp = @(@(-2, 2, 'WW'), @(-2, 20, 'WW'), @(-1, 3, 'WWW'), @(-1, 18, 'WWW'), @(0, 5, 'WW'), @(0, 17, 'WW'))
    wingsDown = @(@(0, 5, 'WW'), @(0, 17, 'WW'), @(1, 3, 'WWW'), @(1, 18, 'WWW'), @(2, 2, 'WW'), @(2, 20, 'WW'))
    thread = @(1..7 | ForEach-Object { , @(-$_, 12, 'S') })
    crown = @(@(-3, 9, 'Y.YY.Y'), @(-2, 9, 'YYYYYY'), @(-1, 9, 'YHYYHY'))
    cape = @(@(1, 5, 'RR'), @(2, 2, 'RRR'), @(3, 2, 'RRR'), @(4, 2, 'RRRR'), @(5, 2, 'RRRR'), @(6, 1, 'RRRRR'))
    jetpack = @(@(1, 3, 'GG'), @(2, 3, 'GG'), @(3, 3, 'GG'), @(4, 3, 'GG'))
    flameA = @(@(5, 3, 'QR'), @(6, 3, 'RQ'), @(7, 4, 'Q'), @(8, 2, 'S'))
    flameB = @(@(5, 3, 'RQ'), @(6, 4, 'R'), @(7, 3, 'S'), @(8, 4, 'S'))
    dustA = @(@(7, 4, 'S'), @(6, 2, 'SS'), @(7, 1, 'S'))
    dustB = @(@(7, 3, 'SS'), @(6, 5, 'S'), @(5, 1, 'S'))
    gameA = @(@(2, 19, 'GGGGG'), @(3, 19, 'GRGUG'), @(4, 19, 'GG.GG'))
    gameB = @(@(2, 19, 'GGGGG'), @(3, 19, 'GUGRG'), @(4, 19, 'GG.GG'))
    ballA = @(@(-3, 11, 'RR'), @(-2, 11, 'RR'))
    ballB = @(@(-7, 11, 'RR'), @(-6, 11, 'RR'))
    plantA = @(@(1, 19, 'GGG'), @(2, 19, 'GGGG'), @(3, 22, 'T'), @(4, 21, 'V.V'), @(5, 21, 'VVV'), @(6, 20, 'MMMM'), @(7, 20, 'MMMM'))
    plantB = @(@(1, 19, 'GGG'), @(2, 19, 'GGGG'), @(4, 22, 'T'), @(4, 21, 'V.V'), @(5, 21, 'VVV'), @(6, 20, 'MMMM'), @(7, 20, 'MMMM'))
    beret = @(@(-3, 12, 'R'), @(-2, 9, 'RRRRRR'), @(-1, 8, 'RRRRRRRR'))
    easelA = @(@(0, 20, 'MMMM'), @(1, 20, 'WQWW'), @(2, 20, 'WWWW'), @(3, 20, 'WUWW'), @(4, 20, 'MMMM'),
        @(5, 20, 'M..M'), @(6, 20, 'M..M'), @(7, 20, 'M..M'), @(2, 19, 'M'))
    easelB = @(@(0, 20, 'MMMM'), @(1, 20, 'WQWW'), @(2, 20, 'WWHW'), @(3, 20, 'WUWW'), @(4, 20, 'MMMM'),
        @(5, 20, 'M..M'), @(6, 20, 'M..M'), @(7, 20, 'M..M'), @(1, 19, 'M'))
    partyHat = @(@(-6, 12, 'W'), @(-5, 12, 'R'), @(-4, 11, 'RQ'), @(-3, 11, 'QRQ'), @(-2, 10, 'RQRQ'), @(-1, 10, 'QRQRQ'))
    confettiA = @(@(-6, 4, 'H'), @(-4, 19, 'Y'), @(-2, 3, 'T'), @(-5, 20, 'U'), @(-1, 21, 'Q'))
    confettiB = @(@(-5, 5, 'Y'), @(-6, 18, 'T'), @(-3, 4, 'U'), @(-2, 20, 'H'), @(-7, 6, 'Q'))
    notesA = @(@(-6, 4, 'KK'), @(-5, 4, 'K'), @(-4, 3, 'KK'), @(-5, 19, 'K'), @(-4, 18, 'KK'))
    notesB = @(@(-5, 5, 'KK'), @(-4, 5, 'K'), @(-3, 4, 'KK'), @(-6, 18, 'K'), @(-5, 17, 'KK'))
    cloudA = @(@(-7, 9, 'SSSS'), @(-6, 7, 'SSSSSSSS'), @(-5, 8, 'SSSSSS'), @(-4, 9, 'T..T..T'), @(-2, 10, 'T..T'))
    cloudB = @(@(-7, 9, 'SSSS'), @(-6, 7, 'SSSSSSSS'), @(-5, 8, 'SSSSSS'), @(-3, 9, 'T..T..T'), @(-1, 10, 'T..T'))
    pizza = @(@(1, 19, 'MYYY'), @(2, 19, 'YRY'), @(3, 19, 'YY'), @(4, 19, 'Y'))
    wizard = @(@(-6, 12, 'U'), @(-5, 11, 'UU'), @(-4, 11, 'UYU'), @(-3, 10, 'UUUU'), @(-2, 9, 'UUUUUU'), @(-1, 7, 'UUUUUUUUUU'))
    wandA = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'Y'), @(-2, 22, 'Y'), @(-1, 23, 'Y'))
    wandB = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'Y'), @(-3, 21, 'Y'), @(-2, 23, 'Y'))
    helmet = @(@(-3, 8, 'TTTTTTTT'), @(-2, 6, 'TT'), @(-2, 16, 'TT'), @(-1, 5, 'T'), @(-1, 18, 'T'),
        @(0, 4, 'T'), @(0, 19, 'T'), @(1, 4, 'T'), @(1, 19, 'T'), @(2, 4, 'T'), @(2, 19, 'T'), @(3, 4, 'T'), @(3, 19, 'T'),
        @(4, 4, 'GGGGGGGGGGGGGGGG'), @(-2, 8, 'W'), @(-1, 7, 'W'))
    spaceA = @(@(-6, 2, 'Y'), @(-4, 21, 'W'), @(-7, 17, 'W'))
    spaceB = @(@(-5, 3, 'W'), @(-6, 20, 'Y'), @(-3, 1, 'W'))
    guitar = @(@(-3, 20, 'KK'), @(-2, 19, 'M'), @(-1, 18, 'M'), @(0, 17, 'M'), @(1, 16, 'M'), @(2, 11, 'RR..M'),
        @(3, 10, 'RRRWM'), @(4, 9, 'RRRWRR'), @(5, 9, 'RRRRR'), @(6, 10, 'RRR'))
    brushA = @(@(-2, 3, 'U'), @(-1, 3, 'K'), @(0, 3, 'M'), @(1, 3, 'M'), @(2, 4, 'M'))
    brushB = @(@(-3, 4, 'R'), @(-2, 4, 'K'), @(-1, 4, 'M'), @(0, 4, 'M'), @(1, 4, 'M'))
    palette = @(@(1, 19, 'MMM'), @(2, 18, 'MRMUM'), @(3, 18, 'MYM.M'), @(4, 18, 'MVMM'), @(5, 19, 'MM'))
    labspecs = @(@(1, 7, 'KKKKKKKKKK'), @(2, 8, 'KWK..KWK'), @(3, 8, 'KKK..KKK'))
    flaskA = @(@(0, 20, 'S.S'), @(1, 20, 'S.S'), @(2, 19, 'S...S'), @(3, 19, 'SVVVS'), @(4, 19, 'SVVVS'), @(5, 20, 'SSS'),
        @(-2, 21, 'V'), @(-4, 22, 'V'))
    flaskB = @(@(0, 20, 'S.S'), @(1, 20, 'S.S'), @(2, 19, 'S...S'), @(3, 19, 'SVVVS'), @(4, 19, 'SVVVS'), @(5, 20, 'SSS'),
        @(-1, 22, 'V'), @(-3, 21, 'V'), @(-5, 22, 'V'))
    canA = @(@(1, 19, 'TT'), @(2, 19, 'ZZ'), @(3, 19, 'ZZ'), @(4, 19, 'TT'), @(-2, 21, 'Y'), @(-4, 19, 'Y'))
    canB = @(@(1, 19, 'TT'), @(2, 19, 'ZZ'), @(3, 19, 'ZZ'), @(4, 19, 'TT'), @(-3, 22, 'Y'), @(-1, 21, 'Y'))
    bugA = @(@(6, 20, 'RKR'), @(7, 20, 'K.K'))
    bugB = @(@(6, 22, 'RKR'), @(7, 22, '.K.'))
    chartA = @(@(-2, 19, 'GGGGG'), @(-1, 19, 'GWWWG'), @(0, 19, 'GWWVG'), @(1, 19, 'GWVVG'), @(2, 19, 'GVVVG'), @(3, 19, 'GGGGG'), @(4, 21, 'G'), @(5, 21, 'G'), @(6, 20, 'GGG'))
    chartB = @(@(-2, 19, 'GGGGG'), @(-1, 19, 'GWWVG'), @(0, 19, 'GWVVG'), @(1, 19, 'GVVVG'), @(2, 19, 'GVVVG'), @(3, 19, 'GGGGG'), @(4, 21, 'G'), @(5, 21, 'G'), @(6, 20, 'GGG'))
    blocksA = @(@(-6, 8, 'BB'), @(-5, 8, 'BB'), @(-7, 12, 'VV'), @(-6, 12, 'VV'), @(-4, 16, 'QQ'), @(-3, 16, 'QQ'))
    blocksB = @(@(-4, 8, 'VV'), @(-3, 8, 'VV'), @(-6, 12, 'QQ'), @(-5, 12, 'QQ'), @(-7, 16, 'BB'), @(-6, 16, 'BB'))
    phoneA = @(@(0, 17, 'KK'), @(1, 17, 'KT'), @(2, 17, 'KK'), @(-2, 20, 'S'), @(-3, 21, 'S'))
    phoneB = @(@(0, 17, 'KK'), @(1, 17, 'KT'), @(2, 17, 'KK'), @(-1, 20, 'S'), @(-2, 21, 'S'), @(-3, 22, 'S'))
    noteA = @(@(2, 19, 'WWW'), @(3, 19, 'WSW'), @(4, 19, 'WWW'), @(5, 19, 'WSW'), @(1, 22, 'Q'), @(0, 23, 'M'))
    noteB = @(@(2, 19, 'WWW'), @(3, 19, 'WSW'), @(4, 19, 'WWW'), @(5, 19, 'WSW'), @(3, 22, 'Q'), @(2, 23, 'M'))
    rubikA = @(@(2, 19, 'RVB'), @(3, 19, 'YWR'), @(4, 19, 'BQV'))
    rubikB = @(@(2, 19, 'VBY'), @(3, 19, 'RWQ'), @(4, 19, 'YRB'))
    papersA = @(@(3, 19, 'WWWW'), @(4, 19, 'SSSS'), @(5, 19, 'WWWW'), @(6, 19, 'SSSS'), @(7, 19, 'WWWW'), @(-3, 20, 'WW'))
    papersB = @(@(3, 19, 'WWWW'), @(4, 19, 'SSSS'), @(5, 19, 'WWWW'), @(6, 19, 'SSSS'), @(7, 19, 'WWWW'), @(-5, 22, 'WW'))
    rodA = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'M'), @(-2, 22, 'M'), @(-3, 23, 'M'), @(-2, 23, 'S'), @(-1, 23, 'S'), @(0, 23, 'S'),
        @(1, 23, 'S'), @(2, 23, 'S'), @(3, 23, 'S'), @(4, 23, 'S'), @(5, 23, 'S'), @(6, 23, 'R'))
    rodB = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'M'), @(-2, 22, 'M'), @(-3, 23, 'M'), @(-2, 23, 'S'), @(-1, 23, 'S'), @(0, 23, 'S'),
        @(1, 23, 'S'), @(2, 23, 'S'), @(3, 23, 'S'), @(4, 23, 'S'), @(5, 23, 'S'), @(6, 23, 'S'), @(7, 23, 'R'), @(5, 21, 'E'))
    caught = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'M'), @(-2, 22, 'M'), @(-3, 23, 'M'), @(-2, 23, 'S'), @(-1, 22, 'ZZ'), @(0, 22, 'ZZ'), @(1, 23, 'Z'))
    bubbleA = @(@(0, 19, '.S.'), @(1, 19, 'S.S'), @(2, 19, '.S.'), @(3, 20, 'M'), @(-2, 21, 'E'), @(-4, 19, 'EE'), @(-5, 19, 'EE'))
    bubbleB = @(@(0, 19, '.S.'), @(1, 19, 'S.S'), @(2, 19, '.S.'), @(3, 20, 'M'), @(-3, 22, 'EE'), @(-2, 22, 'EE'), @(-6, 20, 'E'), @(-6, 17, 'E'))
    icecreamA = @(@(-1, 19, '.II.'), @(0, 19, 'IIII'), @(1, 19, 'QQQQ'), @(2, 20, 'QQ'), @(3, 20, 'Q'))
    icecreamB = @(@(-1, 19, '.II.'), @(0, 19, 'IIII'), @(1, 19, 'QIQQ'), @(2, 20, 'QQ'), @(3, 20, 'Q'), @(3, 19, 'I'))
    drum = @(@(3, 19, 'RRRRR'), @(4, 19, 'WWWWW'), @(5, 19, 'RRRRR'), @(6, 19, 'RYRYR'), @(7, 19, 'RRRRR'))
    sticksUp = @(@(0, 19, 'M'), @(-1, 20, 'M'), @(-2, 21, 'M'))
    sticksDown = @(, @(2, 19, 'MMM'))
    trumpet = @(@(3, 17, 'QQQQ'), @(2, 21, 'QQ'), @(3, 21, 'QQQ'), @(4, 21, 'QQ'), @(2, 18, 'Q'))
    juggleA = @(@(-4, 6, 'R'), @(-7, 11, 'Q'), @(-3, 17, 'Z'))
    juggleB = @(@(-7, 7, 'Z'), @(-3, 11, 'R'), @(-6, 16, 'Q'))
    cameraA = @(@(0, 20, 'KK'), @(1, 19, 'KKKK'), @(2, 19, 'KEKK'), @(3, 19, 'KKKK'))
    cameraB = @(@(0, 20, 'KK'), @(1, 19, 'KKKK'), @(2, 19, 'KEKK'), @(3, 19, 'KKKK'), @(-2, 21, 'Y.Y'), @(-1, 22, 'Y'), @(-3, 22, 'Y'), @(-1, 20, 'Y'))
    newsUp = @(@(1, 6, 'WWWWWWWWWWWW'), @(2, 6, 'WSSSSWWSSSSW'), @(3, 6, 'WWWWWWWWWWWW'), @(4, 6, 'WSSSWWWSSSSW'), @(5, 6, 'WWWWWWWWWWWW'))
    newsDown = @(@(3, 6, 'WWWWWWWWWWWW'), @(4, 6, 'WSSSSWWSSSSW'), @(5, 6, 'WWWWWWWWWWWW'), @(6, 6, 'WSSSWWWSSSSW'), @(7, 6, 'WWWWWWWWWWWW'))
    umbrella = @(@(-6, 10, 'RRRR'), @(-5, 8, 'RRRRRRRR'), @(-4, 7, 'RWRWRWRWRW'), @(-3, 12, 'M'), @(-2, 12, 'M'), @(-1, 12, 'M'))
    dropsA = @(@(-6, 3, 'E'), @(-3, 21, 'E'), @(0, 2, 'E'), @(2, 21, 'E'))
    dropsB = @(@(-4, 3, 'E'), @(-6, 20, 'E'), @(2, 2, 'E'), @(-1, 22, 'E'))
    beanie = @(@(-3, 11, 'WW'), @(-2, 9, 'UUUUUU'), @(-1, 8, 'UUUUUUUU'))
    scarf = @(@(4, 7, 'RRRRRRRRRR'), @(5, 9, 'RR'), @(6, 9, 'RR'))
    snowA = @(@(-5, 4, 'W'), @(-2, 20, 'W'), @(-6, 17, 'W'), @(2, 2, 'W'), @(-4, 13, 'W'))
    snowB = @(@(-3, 4, 'W'), @(0, 20, 'W'), @(-4, 17, 'W'), @(4, 2, 'W'), @(-6, 10, 'W'))
    drink = @(@(1, 19, 'TTT'), @(2, 19, 'TYT'), @(3, 20, 'T'), @(4, 19, 'TTT'), @(-1, 21, 'V'), @(0, 21, 'V'))
    sunA = @(@(-7, 20, 'YYY'), @(-6, 20, 'YYY'), @(-5, 20, 'YYY'))
    sunB = @(@(-7, 20, 'YYY'), @(-6, 20, 'YYY'), @(-5, 20, 'YYY'), @(-7, 18, 'Y'), @(-4, 19, 'Y'), @(-4, 23, 'Y'), @(-5, 18, 'Y'))
    flower = @(@(2, 21, '.H.'), @(3, 21, 'HYH'), @(4, 21, '.H.'))
    auraA = @(@(-2, 5, 'Y'), @(-4, 11, 'Y'), @(-2, 18, 'Y'), @(3, 3, 'Y'), @(3, 20, 'Y'))
    auraB = @(@(-3, 6, 'Y'), @(-5, 12, 'Y'), @(-3, 17, 'Y'), @(2, 2, 'Y'), @(2, 21, 'Y'))
    ropeUp = @(@(-2, 8, 'SSSSSSSS'), @(-1, 6, 'SS'), @(-1, 16, 'SS'), @(0, 5, 'S'), @(0, 18, 'S'), @(1, 5, 'S'), @(1, 18, 'S'))
    ropeDown = @(@(4, 4, 'S'), @(4, 19, 'S'), @(5, 4, 'S'), @(5, 19, 'S'), @(6, 5, 'S'), @(6, 18, 'S'), @(7, 6, 'SS'), @(7, 16, 'SS'), @(8, 8, 'SSSSSSSS'))
    balloonA = @(@(1, 19, 'S'), @(0, 19, 'S'), @(-1, 20, 'S'), @(-2, 20, 'S'), @(-6, 19, '.RR.'), @(-5, 19, 'RRRR'), @(-4, 19, 'RRWR'), @(-3, 20, 'RR'))
    balloonB = @(@(1, 19, 'S'), @(0, 19, 'S'), @(-1, 20, 'S'), @(-2, 21, 'S'), @(-6, 20, '.RR.'), @(-5, 20, 'RRRR'), @(-4, 20, 'RRWR'), @(-3, 21, 'RR'))
    teaA = @(@(2, 19, 'WWWW'), @(3, 19, 'WMMWW'), @(4, 19, 'WWWW'), @(0, 21, 'S'), @(1, 21, 'S'), @(-1, 21, 'Y'), @(-2, 20, 'W'))
    teaB = @(@(2, 19, 'WWWW'), @(3, 19, 'WMMWW'), @(4, 19, 'WWWW'), @(0, 21, 'S'), @(1, 21, 'S'), @(-1, 21, 'Y'), @(-3, 19, 'W'))
    chessA = @(@(5, 19, 'KWKW'), @(6, 19, 'WKWK'), @(7, 19, 'KWKW'), @(3, 20, 'W'), @(4, 20, 'W'), @(4, 22, 'K'))
    chessB = @(@(5, 19, 'KWKW'), @(6, 19, 'WKWK'), @(7, 19, 'KWKW'), @(3, 21, 'W'), @(4, 21, 'W'), @(4, 22, 'K'))
    gumA = @(, @(3, 11, 'AA'))
    gumB = @(@(2, 10, 'AAAA'), @(3, 10, 'AAAA'), @(4, 11, 'AA'))
    gumC = @(@(2, 9, 'A....A'), @(4, 9, 'A....A'), @(3, 11, 'AA'))
    bowlA = @(@(3, 19, 'QYQY'), @(4, 19, 'WWWW'), @(5, 20, 'WW'), @(0, 22, 'M'), @(1, 21, 'M'), @(2, 20, 'M'))
    bowlB = @(@(3, 19, 'QY.Y'), @(4, 19, 'WWWW'), @(5, 20, 'WW'), @(-1, 22, 'M'), @(0, 21, 'M'), @(1, 20, 'Q'))
    nightcap = @(@(-1, 8, 'UUUUUUUU'), @(-2, 10, 'UUUUU'), @(-3, 13, 'UUU'), @(-2, 16, 'W'), @(-3, 16, 'U'))
    sweat = @(@(-1, 17, 'E'), @(0, 17, 'E'))
    bed = @(@(-1, 2, 'MM'), @(0, 2, 'MM'), @(1, 2, 'MM'), @(2, 2, 'MM'), @(3, 2, 'MM'), @(4, 2, 'MM'), @(5, 2, 'MM'), @(6, 2, 'MM'), @(7, 2, 'MM'), @(8, 2, 'M'),
        @(2, 4, 'WWW'), @(3, 4, 'WWW'),
        @(3, 7, 'JJJJJJJJJJJJJ'), @(4, 5, 'JJJJWJJJJJWJJJJ'), @(5, 5, 'JJJJJJJJJJJJJJJ'), @(6, 5, 'JJJWJJJJJWJJJJJ'), @(7, 4, 'WWWWWWWWWWWWWWWW'),
        @(4, 20, 'MM'), @(5, 20, 'MM'), @(6, 20, 'MM'), @(7, 20, 'MM'), @(8, 21, 'M'))
    blush = @(@(3, 8, 'AA'), @(3, 15, 'AA'))
    achoo = @(@(3, 18, 'E.E'), @(2, 20, 'E'), @(4, 20, 'E.E'), @(3, 22, 'E'))
    hic = @(@(-4, 17, 'EE'), @(-5, 18, 'E'))
    hi = @(@(-6, 17, 'K.K.K'), @(-5, 17, 'KKK.K'), @(-4, 17, 'K.K.K'))
    medal = @(@(4, 11, 'RR'), @(5, 10, 'YYYY'), @(6, 10, 'YQQY'), @(7, 11, 'YY'), @(-6, 19, 'Y.Y'), @(-5, 19, 'YYY'), @(-4, 20, 'Y'))
    scooter = @(@(8, 6, 'GGGGGGGGGGG'), @(9, 6, 'K'), @(9, 16, 'K'), @(1, 15, 'KGG'), @(2, 17, 'G'), @(3, 17, 'G'), @(4, 17, 'G'), @(5, 17, 'G'), @(6, 17, 'G'), @(7, 17, 'G'))
    bikeA = @(@(7, 3, '.KK.'), @(8, 3, 'K..K'), @(9, 3, '.KK.'), @(7, 17, '.KK.'), @(8, 17, 'K..K'), @(9, 17, '.KK.'), @(8, 7, 'RRRRRRRRRR'), @(5, 18, 'GG'), @(6, 18, 'G'), @(7, 18, 'G'), @(9, 11, 'M'))
    bikeB = @(@(7, 3, '.KK.'), @(8, 3, 'K.KK'), @(9, 3, '.KK.'), @(7, 17, '.KK.'), @(8, 17, 'KK.K'), @(9, 17, '.KK.'), @(8, 7, 'RRRRRRRRRR'), @(5, 18, 'GG'), @(6, 18, 'G'), @(7, 18, 'G'), @(9, 12, 'M'))
    rollers = @(@(7, 7, 'ZZZZ'), @(7, 12, 'ZZZZ'), @(8, 7, 'K.K.'), @(8, 12, 'K.K.'))
    pogo = @(@(8, 11, 'GG'), @(9, 11, 'GG'), @(10, 11, 'GG'), @(8, 8, 'KKK'), @(8, 13, 'KKK'), @(-1, 11, 'GG'), @(0, 10, 'K..K'))
    rcA = @(@(8, 6, '.RRRRRRRRR.'), @(9, 5, 'RRRRRRRRRRRRY'), @(10, 6, 'KK......KK'), @(6, 4, 'S'), @(7, 5, 'S'))
    rcB = @(@(8, 6, '.RRRRRRRRR.'), @(9, 5, 'RRRRRRRRRRRRY'), @(10, 6, 'K.K....K.K'), @(6, 4, 'S'), @(7, 5, 'S'))
    armyhat = @(@(-2, 8, 'FFFFFFFF'), @(-1, 7, 'FFFFFFFFFF'), @(-1, 9, 'F.FF'))
    pirate = @(@(-1, 7, 'RRRRRRRRRR'), @(0, 7, 'RRWRRRRWRR'), @(0, 5, 'RR'), @(1, 4, 'R'), @(1, 13, 'KKK'), @(2, 13, 'KKK'), @(0, 12, 'K'))
    parrot = @(@(-4, 4, 'VV'), @(-3, 4, 'VVQ'), @(-2, 4, 'VR'), @(-1, 5, 'V'), @(-4, 5, 'K'))
    knight = @(@(-3, 11, 'RR'), @(-2, 9, 'SSSSSS'), @(-1, 7, 'SSSSSSSSSS'), @(0, 7, 'SSSSSSSSSS'), @(3, 7, 'SSSSSSSSSS'), @(1, 7, 'S'), @(1, 16, 'S'),
        @(2, 7, 'S'), @(2, 16, 'S'))
    sword = @(@(-4, 20, 'W'), @(-3, 20, 'S'), @(-2, 20, 'S'), @(-1, 20, 'S'), @(0, 20, 'S'), @(1, 19, 'QQQ'), @(2, 20, 'M'))
    shield = @(@(1, 2, 'UUUU'), @(2, 2, 'UYYU'), @(3, 2, 'UYYU'), @(4, 3, 'UU'))
    antenna = @(@(-3, 11, 'R'), @(-2, 11, 'G'), @(-1, 11, 'G'), @(4, 9, 'Y.Y.Y.'))
    vampire = @(@(0, 5, 'KK'), @(1, 3, 'KKK'), @(2, 3, 'KKK'), @(3, 2, 'KKKK'), @(4, 2, 'KKKK'), @(5, 1, 'KKKKK'), @(0, 7, 'R'), @(0, 16, 'R'), @(4, 10, 'W..W'))
    pumpkin = @(@(1, 21, 'V'), @(2, 19, '.QQQ.'), @(3, 19, 'QKQKQ'), @(4, 19, 'QQQQQ'), @(5, 19, 'QKKKQ'), @(6, 20, 'QQQ'))
    santa = @(@(-4, 15, 'W'), @(-3, 13, 'RR'), @(-2, 10, 'RRRRR'), @(-1, 8, 'WWWWWWWW'), @(3, 8, 'A'), @(3, 15, 'A'), @(3, 10, 'WWWW'),
        @(4, 8, 'WWWWWWWW'), @(5, 8, 'WWWWWWWW'), @(6, 9, 'WWWWWW'), @(7, 10, 'WWWW'), @(8, 11, 'WW'))
    sack = @(@(0, 1, 'Y.Y'), @(1, 2, 'Y'), @(2, 0, 'RRYRR'), @(3, 0, 'YYYYY'), @(4, 0, 'RRYRR'), @(5, 0, 'RRYRR'))
    cake = @(@(0, 20, 'Y.Y'), @(1, 20, 'W.W'), @(2, 19, 'HHHHH'), @(3, 19, 'WWWWW'), @(4, 19, 'HHHHH'), @(5, 19, 'WWWWW'))
    catA = @(@(3, 0, 'G.G'), @(4, 0, 'YGY.G'), @(5, 0, 'GGG.G'), @(6, 0, 'GGGGG'), @(7, 0, 'GGGG.'))
    catB = @(@(3, 0, 'G.G'), @(4, 0, 'KGK'), @(5, 0, 'GGG'), @(6, 0, 'GGGGG'), @(7, 0, 'GGGGG'), @(7, 5, 'G'))
    dogA = @(@(3, 4, 'M'), @(4, 3, 'MKMK'), @(5, 0, 'MMMMMM'), @(6, 1, 'MMMM'), @(7, 1, 'M..M'), @(4, 0, 'M'))
    dogB = @(@(3, 4, 'M'), @(4, 3, 'MKMK'), @(5, 0, 'MMMMMM'), @(6, 1, 'MMMM'), @(7, 2, 'MM'), @(5, 0, 'M'), @(3, 0, 'M'))
    mushroom = @(@(4, 19, '.RR.'), @(5, 19, 'RWRR'), @(6, 20, 'WW'), @(7, 20, 'WW'))
    headband = @(@(0, 7, 'KKKKKKKKKK'), @(0, 5, 'KK'), @(1, 4, 'K'), @(-1, 4, 'K'))
    smoke = @(@(-2, 7, '.SS..SSS.'), @(-1, 4, 'SSSSWSSSSSSSWS'), @(0, 3, 'SSWSSSSSSSSSSSSS'), @(1, 3, 'SSSSSSSWSSSSSSSS'), @(2, 3, 'SSSSSSSSSSSSSWSS'),
        @(3, 3, 'SWSSSSSSSSSSSSSS'), @(4, 3, 'SSSSSSSSSWSSSSSS'), @(5, 3, 'SSSSSSSSSSSSSSSS'), @(6, 4, 'SSSWSSSSSSSSSS'), @(7, 6, 'SSS.SSSS.SS'))
    heroS = @(@(4, 11, 'YY'), @(5, 11, 'RY'))
    telescope = @(@(1, 17, 'KG'), @(2, 18, 'GGK'), @(3, 19, 'GSG'), @(4, 20, 'GGK'), @(5, 21, 'KKK'))
    rodDown = @(@(2, 19, 'M'), @(3, 20, 'M'), @(4, 21, 'M'), @(5, 22, 'M'), @(6, 23, 'M'))
    rodUp = @(@(1, 19, 'M'), @(0, 20, 'M'), @(-1, 21, 'M'), @(-2, 22, 'M'), @(-3, 23, 'M'))
    wandDown = @(@(2, 19, 'M'), @(3, 20, 'M'), @(4, 20, '.SS'), @(5, 20, 'S..S'), @(6, 21, 'SS'))
    plane = @(@(-1, 19, 'W'), @(0, 19, 'WWW'), @(1, 18, 'WWWWS'), @(2, 19, 'SW'))
    hammock = @(@(3, 3, 'J'), @(3, 20, 'J'), @(4, 3, 'JJ'), @(4, 19, 'JJ'), @(5, 4, 'JJAJJAJJAJJAJJAJ'), @(6, 5, 'JAJJAJJAJJAJJA'),
        @(7, 7, 'JJAJJAJJAJ'), @(8, 9, 'JJJJJJ'))
    lanternA = @(@(0, 2, 'K'), @(1, 1, 'KKK'), @(2, 1, 'KYK'), @(3, 1, 'KYK'), @(4, 1, 'KKK'), @(5, 1, 'KKK'), @(1, 0, 'Y'), @(3, 4, 'Y'))
    lanternB = @(@(0, 2, 'K'), @(1, 1, 'KKK'), @(2, 1, 'KQK'), @(3, 1, 'KYK'), @(4, 1, 'KKK'), @(5, 1, 'KKK'), @(2, 4, 'Y'), @(-1, 1, 'Y'))
    parachute = @(@(-7, 7, 'RRWWRRWWRR'), @(-6, 5, 'RRRWWRRWWRRWRR'), @(-5, 4, 'RRRRWWRRWWRRWWRR'), @(-4, 4, 'K..............K'),
        @(-3, 5, 'K............K'), @(-2, 6, 'K..........K'))
    pulley = @(@(-4, 11, 'KK'), @(-3, 10, 'KGGK'), @(-2, 5, 'GGGGGGGGGGGGGG'))
    redcape = @(@(1, 5, 'RR'), @(2, 3, 'RRR'), @(3, 2, 'RRR'), @(4, 1, 'RRR'), @(5, 0, 'RRR'))
}
$UfoRows = @('....SSSS....', '..SSTTTTSS..', 'GGGGGGGGGGGG', '.Y..Y..Y..Y.')
$BoxCache = @{}
foreach ($c in 'T', 'V', 'J', 'E') {
    $BoxLayers["lap${c}A"] = @(@(3, 19, 'GGGGG'), @(4, 19, "G$c$c${c}G"), @(5, 19, "G${c}W${c}G"), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
    $BoxLayers["lap${c}B"] = @(@(3, 19, 'GGGGG'), @(4, 19, "G${c}W${c}G"), @(5, 19, "G$c$c${c}G"), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
}
$BoxLayers.lapShut = @(@(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
$BoxLayers.lapErrA = @(@(3, 19, 'GGGGG'), @(4, 19, 'GRRRG'), @(5, 19, 'GRWRG'), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
$BoxLayers.lapErrB = @(@(3, 19, 'GGGGG'), @(4, 19, 'GKKKG'), @(5, 19, 'GKKKG'), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
$BoxLayers.lapOk = @(@(3, 19, 'GGGGG'), @(4, 19, 'GVVWG'), @(5, 19, 'GWWVG'), @(6, 19, 'GGGGG'), @(7, 18, 'GGGGGG'))
$BoxLayers.panEmpty = @(@(1, 20, 'K..K'), @(2, 18, 'GGKKKK'))
$BoxLayers.cakeIn = @(, @(1, 21, 'YY'))
$BoxLayers.cakeInB = @(, @(1, 21, 'QQ'))
$BoxLayers.cakeUp1 = @(, @(-1, 21, 'YY'))
$BoxLayers.cakeUp2 = @(, @(-4, 21, 'YY'))
$BoxLayers.cakeTop = @(@(-7, 21, 'Y'), @(-6, 21, 'Q'))
$BoxLayers.cakeDn2 = @(, @(-4, 21, 'QQ'))
$BoxLayers.cakeDn1 = @(, @(-1, 21, 'QQ'))
$BoxLayers.cakeBurnt = @(, @(1, 21, 'NN'))
$BoxLayers.plate = @(@(0, 20, 'QQQ'), @(1, 20, 'YYY'), @(2, 19, 'WWWWW'))
$BoxLayers.pot = @(@(0, 19, 'SSSSS'), @(1, 18, 'GKKKKK'), @(2, 19, 'KKKKK'), @(3, 19, 'KKKKK'))
$BoxLayers.spoonA = @(@(-2, 20, 'M'), @(-1, 20, 'M'))
$BoxLayers.spoonB = @(@(-2, 22, 'M'), @(-1, 22, 'M'))
$BoxLayers.spoonUp = @(@(-4, 21, 'S'), @(-3, 21, 'M'), @(-2, 21, 'M'), @(-1, 21, 'M'))
$BoxLayers.carrot1 = @(@(-6, 21, 'V'), @(-5, 21, 'Q'))
$BoxLayers.carrot2 = @(@(-4, 21, 'V'), @(-3, 21, 'Q'))
$BoxLayers.carrot3 = @(, @(-2, 21, 'Q'))
$BoxLayers.soupBowl = @(@(1, 19, 'WQQQW'), @(2, 19, 'WWWWW'), @(3, 20, 'WWW'))
foreach ($c in 'T', 'V', 'J', 'E') {
    $BoxLayers["lapL$c"] = @(@(3, 0, 'GGGGG'), @(4, 0, "G$c$c${c}G"), @(5, 0, "G$c$c${c}G"), @(6, 0, 'GGGGG'), @(7, 0, 'GGGGGG'))
}
$BoxLayers.mugEmpty = @(@(1, 19, 'K..K'), @(2, 19, 'KSSKK'), @(3, 19, 'KSSKK'), @(4, 19, 'KKKK'))
$BoxLayers.mugSip = @(@(0, 17, 'KMMK'), @(1, 17, 'KSSKK'), @(2, 17, 'KSSKK'), @(3, 17, 'KKKK'))
$BoxLayers.kettle = @(@(-6, 20, 'KK'), @(-5, 19, 'GGGG'), @(-4, 18, 'GGGGG'), @(-3, 19, 'GGGG'), @(-2, 19, 'E'), @(-1, 20, 'E'), @(0, 20, 'E'))
$BoxLayers.tongueOut = @(@(4, 11, 'AA'), @(5, 11, 'AA'))
foreach ($c in 'V', 'J', 'Y') {
    $BoxLayers["flask${c}A"] = @(@(0, 20, 'S.S'), @(1, 20, 'S.S'), @(2, 19, 'S...S'), @(3, 19, "S$c$c${c}S"), @(4, 19, "S$c$c${c}S"), @(5, 20, 'SSS'),
        @(-2, 21, $c), @(-4, 22, $c))
    $BoxLayers["flask${c}B"] = @(@(0, 20, 'S.S'), @(1, 20, 'S.S'), @(2, 19, 'S...S'), @(3, 19, "S$c$c${c}S"), @(4, 19, "S$c$c${c}S"), @(5, 20, 'SSS'),
        @(-1, 22, $c), @(-3, 21, $c), @(-5, 22, $c))
}
$BoxLayers.flaskBroke = @(@(3, 19, 'S...S'), @(4, 19, 'SS.SS'), @(5, 20, 'SSS'))
$BoxLayers.soot = @(@(0, 8, 'N.N'), @(4, 9, 'N..N.N'), @(5, 13, 'NN'))
$BoxLayers.reagent1 = @(, @(-6, 21, 'R'))
$BoxLayers.reagent2 = @(, @(-4, 21, 'R'))
$BoxLayers.reagent3 = @(, @(-2, 21, 'R'))
$BoxLayers.xtree = @(@(-1, 21, 'F'), @(0, 21, 'F'), @(1, 20, 'FFF'), @(2, 20, 'FFF'), @(3, 19, 'FFFFF'), @(4, 19, 'FFFFF'), @(5, 21, 'M'),
    @(6, 20, 'RRR'), @(7, 20, 'RRR'))
$BoxLayers.xball1 = @(, @(4, 20, 'R'))
$BoxLayers.xball2 = @(, @(2, 22, 'Z'))
$BoxLayers.xball3 = @(, @(3, 21, 'Q'))
$BoxLayers.xhold1 = @(, @(2, 19, 'R'))
$BoxLayers.xhold2 = @(, @(2, 19, 'Z'))
$BoxLayers.xhold3 = @(, @(2, 19, 'Q'))
$BoxLayers.xstarUp = @(@(-4, 18, 'Y'), @(-3, 17, 'YYY'), @(-2, 18, 'Y'))
$BoxLayers.xstar = @(@(-3, 21, 'Y'), @(-2, 20, 'YYY'), @(-1, 21, 'Y'))
$BoxLayers.cocoaA = @(@(0, 20, 'WI'), @(1, 19, 'RMMR'), @(2, 19, 'RWWRR'), @(3, 19, 'RRRRR'), @(4, 19, 'RRRR'), @(-2, 20, 'W'), @(-3, 21, 'W'))
$BoxLayers.cocoaB = @(@(0, 20, 'WI'), @(1, 19, 'RMMR'), @(2, 19, 'RWWRR'), @(3, 19, 'RRRRR'), @(4, 19, 'RRRR'), @(-2, 21, 'W'), @(-3, 20, 'W'))
$BoxLayers.cocoaSip = @(@(-1, 18, 'WI'), @(0, 17, 'RMMR'), @(1, 17, 'RWWRR'), @(2, 17, 'RRRRR'), @(3, 17, 'RRRR'))
$BoxLayers.cocoaStache = @(, @(4, 10, 'MMMM'))
foreach ($n in 0..5) { $BoxLayers["gift$n"] = @(3..7 | ForEach-Object { , @($_, 19, (('R' * $n) + ('X' * (5 - $n)))) }) }
$BoxLayers.gift0 = @(@(3, 19, 'XXMXX'), @(4, 19, 'XXMXX'), @(5, 19, 'XXXXX'), @(6, 19, 'XXXXX'), @(7, 19, 'XXXXX'))
$BoxLayers.giftTie = @(@(3, 21, 'Y'), @(4, 21, 'Y'), @(5, 21, 'Y'), @(6, 21, 'Y'), @(7, 21, 'Y'))
$BoxLayers.giftBand = @(, @(5, 19, 'YYYYY'))
$BoxLayers.giftBow = @(@(1, 20, 'Y.Y'), @(2, 20, 'YYY'))
$BoxLayers.snowS = @(@(6, 20, 'WW'), @(7, 20, 'EE'))
$BoxLayers.snowM = @(@(5, 20, 'WW'), @(6, 19, 'WWWE'), @(7, 20, 'EE'))
$BoxLayers.snowUp = @(@(-3, 17, 'WW'), @(-2, 17, 'EE'))
$BoxLayers.snowFly1 = @(@(-2, 20, 'WW'), @(-1, 20, 'EE'))
$BoxLayers.snowFly2 = @(@(-4, 22, 'WW'), @(-3, 22, 'EE'), @(-1, 20, 'E'))
$BoxLayers.snowIn1 = @(@(1, 22, 'WW'), @(2, 22, 'EE'))
$BoxLayers.snowIn2 = @(@(1, 19, 'WW'), @(2, 19, 'EE'), @(1, 22, 'E'))
$BoxLayers.giftA = @(@(3, 19, 'CCYCC'), @(4, 19, 'RRYRR'), @(5, 19, 'YYYYY'), @(6, 19, 'RRYRR'), @(7, 19, 'RRYRR'))
$BoxLayers.giftB = @(@(-1, 19, 'CCYCC'), @(1, 20, 'Y.Y'), @(2, 21, 'Y'), @(4, 19, 'RDDDR'), @(5, 19, 'YYYYY'), @(6, 19, 'RRYRR'), @(7, 19, 'RRYRR'))
$BoxLayers.socks = @(@(-1, 19, 'WW'), @(0, 19, 'RR'), @(1, 19, 'WW'), @(2, 19, 'RRRR'), @(3, 19, 'RRRR'))
$BoxLayers.splat = @(@(0, 13, 'E'), @(1, 12, 'EWE'), @(2, 11, 'EWWWE'), @(3, 12, 'EWE'), @(0, 16, 'E'), @(3, 10, 'E'))
$BoxLayers.ginger0 = @(@(-1, 20, 'DDD'), @(0, 20, 'DDD'), @(1, 19, 'DDDDD'), @(2, 19, 'DDRDD'), @(3, 20, 'DDD'), @(4, 20, 'DRD'), @(5, 19, 'DD.DD'))
$BoxLayers.ginger1 = @(@(1, 19, 'DD.DD'), @(2, 19, 'DDRDD'), @(3, 20, 'DDD'), @(4, 20, 'DRD'), @(5, 19, 'DD.DD'))
$BoxLayers.ginger2 = @(@(3, 20, 'D.D'), @(4, 20, 'DRD'), @(5, 19, 'DD.DD'))
$BoxLayers.crumbs = @(@(5, 9, 'M'), @(4, 14, 'M'), @(5, 13, 'M'))
$BoxLayers.fball = @(@(-1, 20, 'RRR'), @(0, 19, 'RWRRR'), @(1, 19, 'RRRRR'), @(2, 19, 'CRRRC'), @(3, 20, 'CCC'))
$BoxLayers.grin = @(@(4, 9, 'K....K'), @(5, 10, 'KKKK'))
$BoxLayers.teeth = @(@(4, 9, 'KWWWWK'), @(5, 10, 'KKKK'))
$BoxLayers.bong = @(@(-6, 19, 'SS'), @(-5, 19, 'EE'), @(-4, 19, 'EE'), @(-3, 19, 'EE'), @(-2, 19, 'EE'), @(-1, 19, 'EE'), @(0, 19, 'EE'), @(1, 18, 'EEEE'), @(2, 18, 'EZZE'), @(3, 18, 'EZZE'), @(4, 17, 'EEEEEE'), @(3, 22, 'G'), @(2, 23, 'G'), @(1, 22, 'SS'))
$BoxLayers.bongHitA = @(@(0, 19, 'SS'), @(-1, 19, 'SS'), @(2, 19, 'W'), @(3, 20, 'W'), @(1, 22, 'RR'), @(0, 22, 'Q'))
$BoxLayers.bongHitB = @(@(0, 19, 'SS'), @(-1, 19, 'SS'), @(-2, 19, 'SS'), @(-3, 19, 'SS'), @(-4, 19, 'SS'), @(2, 20, 'W'), @(3, 19, 'W'), @(1, 22, 'QR'), @(0, 23, 'Y'))
$BoxLayers.rollA = @(@(4, 19, 'VFVF'), @(5, 18, 'WWWWWW'))
$BoxLayers.rollB = @(@(4, 19, 'WW'), @(5, 18, 'WWVFWW'))
$BoxLayers.jointMouth = @(, @(4, 12, 'WWWWWW'))
$BoxLayers.emberR = @(, @(4, 18, 'R'))
$BoxLayers.emberQ = @(, @(4, 18, 'Q'))
$BoxLayers.lighterA = @(@(5, 19, 'RR'), @(6, 19, 'RR'), @(4, 19, 'Y'), @(3, 19, 'Q'))
$BoxLayers.lighterB = @(@(5, 19, 'RR'), @(6, 19, 'RR'), @(4, 19, 'Q'))
$BoxLayers.jointHandA = @(@(1, 19, 'WWWR'), @(0, 22, 'S'))
$BoxLayers.jointHandB = @(@(1, 19, 'WWWQ'), @(-1, 23, 'S'))
$BoxLayers.weedPot = @(@(5, 18, 'DDDDD'), @(6, 18, 'MMMMM'), @(7, 19, 'MMM'))
$BoxLayers.weedPlant = @(@(-7, 20, 'V'), @(-6, 17, 'V..V..V'), @(-5, 18, 'V.V.V'), @(-4, 19, 'VVV'), @(-3, 17, 'VVVFVVV'), @(-2, 19, 'V.V'), @(-2, 20, 'F'), @(-1, 20, 'F'), @(0, 20, 'F'), @(1, 20, 'F'), @(2, 20, 'F'), @(3, 20, 'F'), @(4, 20, 'F'), @(0, 21, 'VV'), @(-1, 22, 'V'), @(1, 22, 'VV'), @(2, 18, 'VV'), @(1, 18, 'V'))
$BoxLayers.bud1 = @(@(-1, 21, 'J'), @(0, 22, 'J'))
$BoxLayers.bud2 = @(@(1, 21, 'J'), @(2, 21, 'J'))
$BoxLayers.bud3 = @(@(-3, 20, 'J'), @(-4, 20, 'J'))
$BoxLayers.snipA = @(@(0, 19, 'S.S'), @(1, 20, 'S'))
$BoxLayers.snipB = @(@(0, 20, 'S'), @(1, 20, 'S'))
$BoxLayers.jar = @(@(2, 1, 'MMMM'), @(3, 1, 'EEEE'), @(4, 1, 'E..E'), @(5, 1, 'E..E'), @(6, 1, 'E..E'), @(7, 1, 'EEEE'))
$BoxLayers.jar1 = @(, @(6, 2, 'JJ'))
$BoxLayers.jar2 = @(@(5, 2, 'J'), @(6, 2, 'JJ'))
$BoxLayers.jar3 = @(@(4, 2, 'JJ'), @(5, 2, 'JJ'), @(6, 2, 'JJ'))
$BoxLayers.mirror = @(@(5, 17, '.GGGGG'), @(6, 17, 'GEEEEEG'), @(7, 17, '.GGGGG'))
$BoxLayers.line3 = @(, @(6, 18, 'WWWW'))
$BoxLayers.line2 = @(, @(6, 19, 'WWW'))
$BoxLayers.line1 = @(, @(6, 21, 'W'))
$BoxLayers.cardA = @(@(4, 19, 'Z'), @(5, 19, 'Z'))
$BoxLayers.cardB = @(@(4, 21, 'Z'), @(5, 21, 'Z'))
$BoxLayers.bill = @(@(3, 16, 'V'), @(4, 17, 'VV'), @(5, 18, 'V'))
$BoxLayers.nose = @(, @(3, 11, 'WW'))
$BoxLayers.horns = @(@(-3, 6, 'K'), @(-2, 7, 'K'), @(-1, 7, 'KK'), @(-3, 17, 'K'), @(-2, 16, 'K'), @(-1, 15, 'KK'))
$BoxLayers.tail = @(@(5, 4, 'KKK'), @(4, 3, 'K'), @(3, 3, 'K'), @(2, 2, 'KKK'), @(1, 3, 'K'))
$BoxLayers.fork = @(@(-6, 17, 'K.K.K'), @(-5, 17, 'K.K.K'), @(-4, 17, 'KKKKK'), @(-3, 19, 'M'), @(-2, 19, 'M'), @(-1, 19, 'M'), @(0, 19, 'M'), @(1, 19, 'M'), @(2, 19, 'M'), @(3, 19, 'M'), @(4, 19, 'M'), @(5, 19, 'M'), @(6, 19, 'M'), @(7, 19, 'M'))
$BoxLayers.flamesA = @(@(6, 1, 'R'), @(7, 0, 'RQR'), @(8, 0, 'QYQ'), @(5, 21, 'R'), @(6, 21, 'Q'), @(7, 20, 'RQR'), @(8, 20, 'QYQR'))
$BoxLayers.flamesB = @(@(5, 1, 'R'), @(6, 1, 'Q'), @(7, 0, 'QRQ'), @(8, 0, 'RYQR'), @(6, 22, 'R'), @(7, 21, 'RQ'), @(8, 20, 'RQYQ'))
$BoxLayers.toilet = @(@(-3, 0, 'SSSSS'), @(-2, 0, 'WWWWS'), @(-1, 0, 'WWWWS'), @(0, 0, 'WWWWS'), @(1, 0, 'WWWWS'), @(2, 0, 'WWWWS'), @(3, 0, 'SSSSS'), @(-1, 5, 'S'), @(4, 1, 'WWW'), @(5, 1, 'WWWW'), @(6, 2, 'SSSSSSSSSSSSSSSS'), @(7, 3, 'WWWWWWWWWWWWWW'), @(8, 6, 'WWWWWWWW'))
$BoxLayers.paperSide = @(@(-2, 18, 'WWWWWW'), @(-1, 18, 'WGGWGW'), @(0, 18, 'WWWWWW'), @(1, 18, 'WGWGGW'), @(2, 18, 'WWWWWW'), @(3, 18, 'WGGWGW'), @(4, 18, 'WWWWWW'))
$BoxLayers.stinkA = @(@(-1, 3, 'V'), @(-2, 2, 'V'), @(-3, 3, 'V'), @(-1, 20, 'V'), @(-2, 21, 'V'), @(-3, 20, 'V'), @(-5, 2, 'K'), @(-4, 18, 'K'))
$BoxLayers.stinkB = @(@(-2, 3, 'V'), @(-3, 2, 'V'), @(-4, 3, 'V'), @(-2, 20, 'V'), @(-3, 21, 'V'), @(-4, 20, 'V'), @(-6, 4, 'K'), @(-5, 20, 'K'))
$BoxLayers.beerA = @(@(0, 19, 'WWWW'), @(1, 19, 'QQQQ'), @(2, 19, 'QYQQS'), @(3, 19, 'QQYQS'), @(4, 19, 'QQQQ'), @(-1, 20, 'W'))
$BoxLayers.beerB = @(@(0, 19, 'WWWW'), @(1, 19, 'QYQQ'), @(2, 19, 'QQQYS'), @(3, 19, 'QYQQS'), @(4, 19, 'QQQQ'), @(-1, 21, 'W'))
$BoxLayers.beerSip = @(@(-1, 17, 'WW'), @(0, 17, 'QQQQ'), @(1, 17, 'QQQQS'), @(2, 17, 'QQQQS'), @(3, 17, 'QQQQ'))
$BoxLayers.beerEmpty = @(@(1, 19, 'SEES'), @(2, 19, 'SEESS'), @(3, 19, 'SEESS'), @(4, 19, 'SSSS'))
$BoxLayers.foam = @(, @(4, 10, 'WWWW'))
$BoxLayers.slot = @(@(-5, 20, 'S'), @(-4, 17, 'QQQQQQQ'), @(-3, 17, 'RRRRRRR'), @(-2, 17, 'RWSWSWR'), @(-1, 17, 'QWSWSWQ'), @(0, 17, 'RWSWSWR'), @(1, 17, 'RRRRRRR'), @(2, 17, 'RRQQQRR'), @(3, 17, 'RRRRRRR'), @(4, 17, 'RNNNNNR'), @(5, 17, 'RNNNNNR'), @(6, 17, 'RRRRRRR'), @(7, 17, 'CCCCCCC'))
$BoxLayers.slotWin = @(@(-6, 20, 'Y'), @(-5, 19, 'YQY'))
$BoxLayers.leverUp = @(@(0, 16, 'Y'), @(1, 16, 'S'), @(2, 16, 'S'))
$BoxLayers.leverDown = @(@(2, 16, 'S'), @(3, 16, 'S'), @(4, 16, 'Y'))
# Reel $i with strip symbol $o on the middle row (the payline); the symbol before it sits above, so counting $o down scrolls the reel downwards.
foreach ($i in 0..2) { foreach ($o in 0..4) { $BoxLayers["reel$i$o"] = @(@(-2, (18 + 2 * $i), [string]'VZJAY'[($o + 4) % 5]), @(-1, (18 + 2 * $i), [string]'VZJAY'[$o]), @(0, (18 + 2 * $i), [string]'VZJAY'[($o + 1) % 5])) } }
$BoxLayers.gasBig = @(@(2, 2, 'VV'), @(3, 1, 'VVVV.V'), @(4, 0, 'VVFVVVV'), @(5, 0, 'VVVVFVV'), @(6, 1, 'VFVVV'), @(7, 2, 'VVV'))
$BoxLayers.gasSmall = @(@(4, 2, 'V'), @(5, 1, 'VVV'), @(6, 0, 'VFVV'), @(7, 1, 'VV'))
$BoxLayers.fingerR = @(@(-6, 20, 'O'), @(-5, 20, 'O'), @(-4, 20, 'O'), @(-3, 18, 'OOOOO'), @(-2, 18, 'ODODO'), @(-1, 18, 'OOOOO'), @(0, 19, 'OOO'), @(1, 19, 'O'), @(-6, 20, 'D'))
$BoxLayers.fingerL = @(@(-6, 3, 'O'), @(-5, 3, 'O'), @(-4, 3, 'O'), @(-3, 1, 'OOOOO'), @(-2, 1, 'ODODO'), @(-1, 1, 'OOOOO'), @(0, 2, 'OOO'), @(1, 4, 'O'), @(1, 5, 'O'), @(-6, 3, 'D'))
$BoxLayers.shiner = @(@(0, 8, 'JJJ'), @(1, 8, 'J'), @(1, 10, 'J'), @(2, 8, 'J'), @(2, 10, 'J'), @(3, 8, 'JJJ'))
$BoxLayers.lip = @(@(4, 13, 'R'), @(5, 13, 'R'))
$BoxLayers.lapels = @(@(3, 10, 'W'), @(3, 13, 'W'), @(4, 11, 'WW'), @(5, 11, 'WW'), @(3, 9, 'R'), @(3, 14, 'R'), @(4, 10, 'R'), @(4, 13, 'R'))
$BoxLayers.punch = @(@(1, 19, 'CCC'), @(2, 19, 'CCC'), @(0, 22, 'OO'), @(1, 22, 'OO'), @(2, 22, 'OO'))
$BoxLayers.soap = @(@(-1, 19, 'AAAA'), @(0, 19, 'AIIA'), @(1, 19, 'AAAA'))
$BoxLayers.shh = @(@(1, 11, 'D'), @(2, 11, 'D'), @(3, 11, 'D'), @(4, 11, 'D'), @(5, 10, 'DD'))
$BoxLayers.bucket = @(@(4, 19, 'GGGGG'), @(5, 19, 'SGGGS'), @(6, 19, 'SGGGS'), @(7, 20, 'SSS'))
$BoxLayers.pukeA = @(@(4, 16, 'VV'), @(4, 18, 'F'), @(3, 20, 'V'), @(4, 21, 'F'), @(5, 20, 'V'))
$BoxLayers.pukeB = @(@(4, 16, 'VVV'), @(3, 19, 'VF'), @(4, 20, 'VV'), @(5, 21, 'V'))
$BoxLayers.pukeBucket = @(, @(4, 20, 'VFV'))
$BoxLayers.poopHead = @(@(-3, 12, 'M'), @(-2, 11, 'MNM'), @(-1, 10, 'MMNMM'), @(0, 9, 'M.MMM.M'), @(1, 9, 'M'), @(1, 15, 'M'), @(2, 15, 'M'))
$BoxLayers.poopSplat = @(@(0, 13, 'M'), @(1, 12, 'MNM'), @(2, 11, 'MNNNM'), @(3, 12, 'MNM'), @(0, 16, 'M'), @(3, 10, 'M'))
foreach ($c in -5..24) {
    $BoxLayers["birdA$c"] = @(@(-7, $c, 'S..S'), @(-6, $c, 'GGGGQ'))
    $BoxLayers["birdB$c"] = @(@(-6, $c, 'GGGGQ'), @(-5, ($c + 1), 'S.S'))
}
foreach ($r in -6..-1) { $BoxLayers["pdrop$r"] = @(, @($r, 11, 'M')) }

function Add-Px($Grid, [int]$Row, [int]$Col, [string]$Text) {
    if ($Row -lt 0 -or $Row -ge $SpriteH) { return }
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $x = $Col + $i
        if ($x -ge 0 -and $x -lt $SpriteW -and $Text[$i] -ne '.') { $Grid[$Row][$x] = $Text[$i] }
    }
}

function Build-Box([string]$Pose, [string]$Eyes, [string]$Layers) {
    $key = "$Pose|$Eyes|$Layers"
    if ($BoxCache.ContainsKey($key)) { return $BoxCache[$key] }
    $t = if ($Pose -in 'skate', 'ride') { 5 } else { 7 }
    $grid = New-Object 'object[]' $SpriteH
    for ($r = 0; $r -lt $SpriteH; $r++) { $grid[$r] = ('.' * $SpriteW).ToCharArray() }
    $e = $BoxEyes[$Eyes]
    $plain = 'OOOOOOOOOO'
    $parts = @(@(0, 7, $plain), @(1, 7, $e[0]), @(2, 7, $e[1]), @(3, 7, $e[2]), @(4, 7, $plain), @(5, 7, $plain))
    $left = @(2, 3)
    $right = @(2, 3)
    switch ($Pose) {
        { $_ -in 'happy', 'dangle' } { $left = @(-1, 0); $right = @(-1, 0) }
        'hold' { $right = @(1, 2) }
        'typeA' { $right = @(3, 4) }
        'typeB' { $right = @(4, 5) }
    }
    foreach ($r in $left) { $parts += , @($r, 5, 'OO') }
    foreach ($r in $right) { $parts += , @($r, 17, 'OO') }
    $parts += , @(6, 8, 'O.O..O.O')
    $legs = if ($Layers -match '(^|,)legsA(,|$)') { 'walkA' } elseif ($Layers -match '(^|,)legsB(,|$)') { 'walkB' } else { $Pose }
    switch ($legs) {
        'walkA' { $parts += , @(7, 8, 'O....O') }
        'walkB' { $parts += , @(7, 10, 'O....O') }
        'dangle' { $parts += , @(7, 8, 'O.O..O.O'); $parts += , @(8, 7, 'O..O..O..O') }
        default { $parts += , @(7, 8, 'O.O..O.O') }
    }
    foreach ($p in $parts) { Add-Px $grid ($t + $p[0]) $p[1] $p[2] }
    $names = $Layers -split ','
    $tn = @($names -clike 'tint?')
    $tint = if ($names -contains 'robot') { [char]'S' } elseif ($names -contains 'ninja') { [char]'N' } elseif ($tn.Count) { [char]$tn[0][4] } else { $null }
    if ($tint) {
        for ($r = [Math]::Max(0, $t - 2); $r -lt $SpriteH; $r++) {
            if ($tint -eq 'N' -and $r -ge $t + 1 -and $r -le $t + 3) { continue }
            for ($x = 0; $x -lt $SpriteW; $x++) { if ($grid[$r][$x] -eq 'O') { $grid[$r][$x] = $tint } }
        }
    }
    if ($names -contains 'suit') {
        for ($r = [Math]::Max(0, $t - 2); $r -lt $SpriteH; $r++) {
            $c = if ($r -lt $t + 5) { [char]'R' } else { [char]'U' }
            for ($x = 0; $x -lt $SpriteW; $x++) { if ($grid[$r][$x] -eq 'O') { $grid[$r][$x] = $c } }
        }
        foreach ($p in @(@(0, 11, 'CC'), @(4, 9, 'C.CC.C'), @(0, 7, 'C'), @(0, 16, 'C'))) { Add-Px $grid ($t + $p[0]) $p[1] $p[2] }
    }
    if ($names -contains 'jacket') {
        for ($r = [Math]::Max(0, $t - 2); $r -le $t + 5; $r++) {
            for ($x = 0; $x -lt $SpriteW; $x++) { if ($grid[$r][$x] -eq 'O' -and ($r -ge $t + 3 -or $x -lt 7 -or $x -gt 16)) { $grid[$r][$x] = [char]'C' } }
        }
    }
    foreach ($name in ($Layers -split ',')) {
        if ($name -and $BoxLayers.ContainsKey($name)) { foreach ($p in $BoxLayers[$name]) { Add-Px $grid ($t + $p[0]) $p[1] $p[2] } }
    }
    $sprite = New-Sprite @($grid | ForEach-Object { -join $_ })
    $BoxCache[$key] = $sprite
    $sprite
}

function Test-AnyWorking {
    foreach ($ses in $Sessions.Values) { if ($ses.State -eq 'working') { return $true } }
    $false
}

function Select-Move([double]$Distance) {
    $tier = Get-Random -Maximum 100
    if ($tier -lt 45) { return '' }
    if ($tier -lt 65) { return $(if ($Distance -gt 150 -and 'move:sprint' -notin @($Config.hiddenAnimations)) { 'sprint' } else { '' }) }
    $short = $Distance -le 220
    $long = $Distance -gt 380
    $options = if ($tier -lt 90) {
            if ($short) { @('hop', 'sneak') } elseif ($long) { @('skate', 'scooter', 'rollers') } else { @('skate', 'hop', 'scooter', 'rollers') }
        } else {
            if ($short) { @('roll', 'crawl', 'pogo') } elseif ($long) { @('jet', 'bike', 'rc', 'float') } else { @('pogo', 'rc', 'roll', 'float') }
        }
    $options = @($options | Where-Object { "move:$_" -notin @($Config.hiddenAnimations) })
    if (-not $options.Count) { return '' }
    $options[(Get-Random -Maximum $options.Count)]
}

$RareInfo = [ordered]@{}
foreach ($k in 'spiderman', 'superhero', 'ufo', 'ninja', 'teleport', 'mushroom', 'cat', 'dog', 'king', 'ghost', 'melt', 'dragon', 'meteors',
    'rainbow', 'zipline', 'bungee', 'trampoline', 'visit', 'pirate', 'knight', 'robot', 'halloween', 'santa', 'birthday', 'poopswing', 'pigeon') { $RareInfo[$k] = "rare.$k" }
$RareFile = Join-Path $Base 'rarities.json'
$script:LastFireworks = [DateTime]::MinValue
$script:TrampFade = 0.0
$script:RareSeen = @{}
if (Test-Path -LiteralPath $RareFile) {
    try { (Get-Content -LiteralPath $RareFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $script:RareSeen[$_.Name] = [int]$_.Value } } catch { }
} else { $script:RareSeen['spiderman'] = 1 }
$GiftInfo = [ordered]@{}
foreach ($k in 'gingerbread', 'ball', 'hat', 'socks', 'medal', 'wand', 'crown') { $GiftInfo[$k] = "gift.$k" }
$GiftFile = Join-Path $Base 'gifts.json'
$script:GiftSeen = @{}
if (Test-Path -LiteralPath $GiftFile) {
    try { (Get-Content -LiteralPath $GiftFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $script:GiftSeen[$_.Name] = [int]$_.Value } } catch { }
}

function Test-RareAvailable([string]$Name) {
    $d = [DateTime]::Now
    switch ($Name) {
        'halloween' { return ($d.Month -eq 10 -and $d.Day -ge 20) -or ($d.Month -eq 11 -and $d.Day -le 2) }
        'santa' { return $d.Month -eq 12 }
        'birthday' { return [string]$Config.birthday -and $d.ToString('MM-dd') -eq [string]$Config.birthday }
    }
    $true
}

function Get-WorkingNames { @($Sessions.Values | Where-Object { $_.State -eq 'working' } | ForEach-Object { [string]$_.Name }) }

function Start-Activity {
    $now = [DateTime]::Now
    $h = $now.Hour + $now.Minute / 60
    if ($Pet.ForceActivity) {
        $Pet.Activity = $Pet.ForceActivity
        $Pet.ForceActivity = ''
    } else {
        $pool = New-Object 'System.Collections.Generic.List[string]'
        if (Test-AnyWorking) {
            $pool.AddRange([string[]]@('laptop', 'laptop', 'laptop', 'hammer', 'hammer', 'spiral', 'music', 'coffee', 'think', 'idea', 'pizza', 'magic',
                'science', 'energy', 'debug', 'chart', 'blocks', 'phone', 'notepad', 'rubik', 'papers'))
            $names = (Get-WorkingNames) -join ' '
            if ($names -match '(?i)test') { $pool.AddRange([string[]]@('science', 'science')) }
            if ($names -match '(?i)bug|oprav|fix|chyb') { $pool.AddRange([string[]]@('debug', 'debug', 'debug')) }
            $long = @($Sessions.Values | Where-Object { $_.State -eq 'working' -and ($now - $_.TurnStart).TotalMinutes -gt 10 }).Count
            if ($long) { $pool.AddRange([string[]]@('nervous', 'nervous')) }
            $busy = @($Sessions.Values | Where-Object { $_.State -eq 'working' -and $_.TurnStart })
            if ($busy.Count -ge 4) { $pool.AddRange([string[]]@('swamped', 'swamped', 'swamped', 'swamped', 'nervous')) }
            $oldest = 0.0
            foreach ($b in $busy) { $oldest = [Math]::Max($oldest, ($now - $b.TurnStart).TotalMinutes) }
            if ($oldest -gt 30) { $pool.AddRange([string[]]@('sleep', 'sleep', 'bored', 'bored')) }
            elseif ($oldest -gt 15) { $pool.AddRange([string[]]@('bored', 'bored', 'bored')) }
        } else {
            $pool.AddRange([string[]]@('coffee', 'cook', 'cook', 'read', 'detective', 'idea', 'shades', 'hat', 'music', 'laptop', 'game', 'ball', 'plant',
                'paint', 'party', 'exercise', 'dance', 'rain', 'pizza', 'magic', 'kite', 'think', 'gentleman', 'space', 'guitar', 'artist', 'science',
                'fish', 'bubbles', 'icecream', 'drums', 'trumpet', 'juggle', 'camera', 'news', 'umbrella', 'cold', 'sunbathe', 'meditate',
                'jumprope', 'balloon', 'tea', 'chess', 'gum'))
            if ($now.Month -eq 12) { $pool.AddRange([string[]]@('xmastree', 'cocoa', 'present', 'snowball', 'gingerbread', 'xmastree', 'cocoa', 'present', 'snowball', 'gingerbread')) }
            if ($now.Month -in 12, 1, 2) { $pool.AddRange([string[]]@('cocoa', 'snowball', 'cold')) }
            if ($h -ge 20 -or $h -lt 6) { $pool.AddRange([string[]]@('read', 'tea', 'music', 'meditate')) }
            if ($now.DayOfWeek -eq 'Friday' -and $h -ge 14) { $pool.AddRange([string[]]@('party', 'party', 'dance')) }
            switch (Get-HappyLevel) {
                'joy' { $pool.AddRange([string[]]@('party', 'dance', 'music', 'ball', 'guitar')) }
                'sad' { $pool.AddRange([string[]]@('rain', 'rain', 'rain', 'tea', 'think')) }
            }
        }
        if ($h -ge 6 -and $h -lt 10) { $pool.AddRange([string[]]@('coffee', 'coffee', 'tea')) }
        if ($h -ge 11.5 -and $h -lt 13.5) { $pool.AddRange([string[]]@('lunch', 'lunch', 'lunch')) }
        if ($Pet.Mode -eq 'dock') { $pool = @($pool | Where-Object { $_ -notin 'dance', 'jumprope' }) }
        $hidden = @($Config.hiddenAnimations)
        $pool = @($pool | Where-Object { "act:$_" -notin $hidden })
        if (-not $pool.Count) { $Pet.NextActivity = $now.AddSeconds(60); return }
        if (-not $Pet.RecentActivities) { $Pet.RecentActivities = New-Object 'System.Collections.Generic.List[string]' }
        $fresh = @($pool | Where-Object { -not $Pet.RecentActivities.Contains($_) })
        if ($fresh.Count) { $pool = $fresh }
        if ((Get-Random -Maximum 6) -eq 0) {
            $naughty = @($AnimCatalog.naughty | Where-Object { $_ -notin $hidden } | ForEach-Object { $_.Substring(4) } | Where-Object { -not $Pet.RecentActivities.Contains($_) })
            if ($naughty.Count) { $pool = $naughty }
        }
        $Pet.Activity = $pool[(Get-Random -Maximum $pool.Count)]
        $Pet.RecentActivities.Add($Pet.Activity)
        if ($Pet.RecentActivities.Count -gt 8) { $Pet.RecentActivities.RemoveAt(0) }
    }
    $Pet.ActivityStart = $now
    $Pet.ActivityUntil = $now.AddSeconds((Get-Random -Minimum 25 -Maximum 50))
    $Pet.Scene = New-Scene $Pet.Activity
    if ($Pet.Scene) { $Pet.ActivityUntil = $Pet.Scene.End }
    $Pet.NextActivity = $Pet.ActivityUntil.AddSeconds((Get-Random -Minimum 45 -Maximum 110))
}

function Get-Span([double]$Lo, [double]$Hi) { $Lo + (Get-Random -Maximum ([int](($Hi - $Lo) * 10) + 1)) / 10 }

function New-Scene([string]$Act) {
    if (-not $Config.effects -or $Act -notin 'laptop', 'cook', 'coffee', 'guitar', 'science') { return $null }
    $ph = New-Object 'System.Collections.Generic.List[object]'
    $force = $script:SceneForce
    $script:SceneForce = ''
    $s = @{ Act = $Act; Variant = ''; Color = 'T'; Color2 = 'J'; Dir0 = $Pet.Dir; LastI = -1; Cur = $null; NextBit = 0.0; Start = [DateTime]::Now }
    if ($Act -eq 'laptop') {
        $s.Color = @('T', 'V', 'J', 'E')[(Get-Random -Maximum 4)]
        $s.Color2 = @(@('T', 'V', 'J', 'E') | Where-Object { $_ -ne $s.Color })[(Get-Random -Maximum 3)]
        $s.Variant = if ($force) { $force } else { @('idea', 'idea', 'error', 'error', 'stretch', 'plain')[(Get-Random -Maximum 6)] }
        if (-not $force -and (Get-WorkingNames).Count -ge 3 -and (Get-Random -Maximum 100) -lt 60) { $s.Variant = 'dual' }
        $ph.Add(@{ N = 'open'; D = 0.9 })
        $ph.Add(@{ N = 'type'; D = (Get-Span 4 7) })
        switch ($s.Variant) {
            'dual' {
                foreach ($k in 1..(1 + (Get-Random -Maximum 2))) { $ph.Add(@{ N = 'typeL'; D = (Get-Span 3 4.5) }); $ph.Add(@{ N = 'type'; D = (Get-Span 3 4.5) }) }
                $ph.Add(@{ N = 'fastL'; D = (Get-Span 2.5 4) })
                $ph.Add(@{ N = 'fast'; D = (Get-Span 2.5 4) })
            }
            'idea' { $ph.Add(@{ N = 'think'; D = (Get-Span 2 3.2) }); $ph.Add(@{ N = 'idea'; D = 1.3 }); $ph.Add(@{ N = 'fast'; D = (Get-Span 3 5) }) }
            'error' { $ph.Add(@{ N = 'error'; D = 2.2 }); $ph.Add(@{ N = 'facepalm'; D = 2.2 }); $ph.Add(@{ N = 'fast'; D = (Get-Span 3 5) }) }
            'stretch' { $ph.Add(@{ N = 'stretch'; D = 1.8 }); $ph.Add(@{ N = 'type'; D = (Get-Span 3 5) }) }
            default { $ph.Add(@{ N = 'type'; D = (Get-Span 3 6) }) }
        }
        if ($s.Variant -ne 'plain') { $ph.Add(@{ N = 'ok'; D = 2.2 }) }
        $ph.Add(@{ N = 'close'; D = 0.9 })
    } elseif ($Act -eq 'coffee') {
        $s.Variant = if ($force) { $force } else { @('relax', 'relax', 'buzz', 'hot')[(Get-Random -Maximum 4)] }
        $ph.Add(@{ N = 'prep'; D = 1.0 })
        $ph.Add(@{ N = 'pour'; D = 1.8 })
        $ph.Add(@{ N = 'sniff'; D = 1.6 })
        if ($s.Variant -eq 'hot') {
            $ph.Add(@{ N = 'sip'; D = 0.8 }); $ph.Add(@{ N = 'hot'; D = 2.8 }); $ph.Add(@{ N = 'hold'; D = (Get-Span 3 4) })
            $ph.Add(@{ N = 'sip'; D = 1.0 }); $ph.Add(@{ N = 'ahh'; D = 2.2 })
        } else {
            foreach ($k in 1..(2 + (Get-Random -Maximum 2))) { $ph.Add(@{ N = 'hold'; D = (Get-Span 2 3.5) }); $ph.Add(@{ N = 'sip'; D = 1.0 }) }
            $ph.Add(@{ N = $(if ($s.Variant -eq 'buzz') { 'buzz' } else { 'ahh' }); D = $(if ($s.Variant -eq 'buzz') { 3.2 } else { 2.2 }) })
        }
    } elseif ($Act -eq 'guitar') {
        $s.Variant = if ($force) { $force } else { @('ballad', 'ballad', 'rock', 'rock', 'snap')[(Get-Random -Maximum 5)] }
        $ph.Add(@{ N = 'tune'; D = 2.0 })
        $ph.Add(@{ N = 'play'; D = (Get-Span 5 8) })
        switch ($s.Variant) {
            'ballad' { $ph.Add(@{ N = 'slow'; D = (Get-Span 4 6) }); $ph.Add(@{ N = 'bow'; D = 2.2 }) }
            'rock' { $ph.Add(@{ N = 'solo'; D = (Get-Span 3.5 5) }); $ph.Add(@{ N = 'play'; D = 2.0 }); $ph.Add(@{ N = 'bow'; D = 2.2 }) }
            default { $ph.Add(@{ N = 'solo'; D = 1.6 }); $ph.Add(@{ N = 'snap'; D = 1.3 }); $ph.Add(@{ N = 'sadend'; D = 2.4 }) }
        }
    } elseif ($Act -eq 'science') {
        $s.Variant = if ($force) { $force } else { @('eureka', 'eureka', 'eureka', 'boom')[(Get-Random -Maximum 4)] }
        $s.Color = 'V'
        $s.Color2 = 'J'
        $ph.Add(@{ N = 'mix'; D = (Get-Span 3 5) })
        $ph.Add(@{ N = 'add'; D = 1.2 })
        $ph.Add(@{ N = 'react'; D = (Get-Span 2.5 3.5) })
        $ph.Add(@{ N = 'mix'; D = (Get-Span 2 3) })
        $ph.Add(@{ N = 'add'; D = 1.2 })
        $ph.Add(@{ N = 'react'; D = 1.6 })
        if ($s.Variant -eq 'boom') { $ph.Add(@{ N = 'boom'; D = 3.4 }) } else { $ph.Add(@{ N = 'eureka'; D = 2.6 }) }
    } else {
        $s.Variant = if ($force) { ($force -split '-')[0] } else { @('wok', 'pancake', 'pancake', 'soup', 'soup')[(Get-Random -Maximum 5)] }
        $bad = if ($force -like '*-bad') { $true } elseif ($force) { $false } else { (Get-Random -Maximum 100) -lt 25 }
        $ph.Add(@{ N = 'prep'; D = 1.2 })
        switch ($s.Variant) {
            'pancake' {
                foreach ($k in 1..(2 + (Get-Random -Maximum 2))) { $ph.Add(@{ N = 'fry'; D = (Get-Span 2 3) }); $ph.Add(@{ N = 'flip'; D = 1.0 }) }
                $ph.Add(@{ N = 'fry'; D = 1.2 })
                if ($bad) { $ph.Add(@{ N = 'burnt'; D = 3.0 }) } else { $ph.Add(@{ N = 'taste'; D = 1.6 }); $ph.Add(@{ N = 'serve'; D = 2.6 }) }
            }
            'soup' {
                foreach ($k in 1..2) { $ph.Add(@{ N = 'stir'; D = (Get-Span 3 4.5) }); $ph.Add(@{ N = 'add'; D = 1.2 }) }
                $ph.Add(@{ N = 'stir'; D = 2.5 })
                $ph.Add(@{ N = 'taste'; D = 1.8 })
                if ($bad) { $ph.Add(@{ N = 'spicy'; D = 3.2 }) } else { $ph.Add(@{ N = 'serve'; D = 2.6 }) }
            }
            default {
                $ph.Add(@{ N = 'toss'; D = (Get-Span 6 9) })
                if ($bad) { $ph.Add(@{ N = 'burnt'; D = 3.0 }) } else { $ph.Add(@{ N = 'taste'; D = 1.6 }); $ph.Add(@{ N = 'serve'; D = 2.6 }) }
            }
        }
    }
    $total = 0.0
    foreach ($p in $ph) { $total += $p.D }
    $s.Phases = $ph
    $s.End = $s.Start.AddSeconds($total)
    $s
}

function Set-SceneTail([string[]]$Names, [double[]]$Durations) {
    $s = $Pet.Scene
    if (-not $s) { return }
    $el = ([DateTime]::Now - $s.Start).TotalSeconds
    $ph = New-Object 'System.Collections.Generic.List[object]'
    $ph.Add(@{ N = '_past'; D = $el })
    $total = $el
    for ($i = 0; $i -lt $Names.Count; $i++) { $ph.Add(@{ N = $Names[$i]; D = $Durations[$i] }); $total += $Durations[$i] }
    $s.Phases = $ph
    $s.LastI = 0
    $s.End = $s.Start.AddSeconds($total)
    $Pet.ActivityUntil = $s.End
}

function Add-Puff([string]$Sprite, [double]$Col, [double]$Row, [double]$Spread, [double]$Rise, [double]$Life) {
    $pt = Get-SpritePoint $Col $Row
    Add-Bit $Sprite $pt.X $pt.Y ((Get-Random -Minimum (-$Spread) -Maximum ($Spread + 1))) (-$Rise) -12 $Life
}

function Step-Scene {
    $s = $Pet.Scene
    $now = [DateTime]::Now
    if ($Pet.Activity -ne $s.Act -or $Pet.Mode -notin 'idle', 'dock' -or $now -ge $s.End) {
        if ($s.Variant -eq 'dual' -and $Pet.Mode -in 'idle', 'dock') { $Pet.Dir = $s.Dir0 }
        $Pet.Scene = $null
        return
    }
    $el = ($now - $s.Start).TotalSeconds
    $acc = 0.0
    $last = $s.Phases.Count - 1
    for ($i = 0; $i -le $last; $i++) {
        $p = $s.Phases[$i]
        if ($el -lt $acc + $p.D -or $i -eq $last) { $s.Cur = @{ N = $p.N; T = $el - $acc; P = [Math]::Min(1.0, ($el - $acc) / $p.D); I = $i }; break }
        $acc += $p.D
    }
    $n = $s.Cur.N
    if ($s.Variant -eq 'dual') { $Pet.Dir = if ($n -clike '*L') { -$s.Dir0 } else { $s.Dir0 } }
    $n = $n -creplace 'L$', ''
    if ($s.Cur.I -ne $s.LastI) {
        $s.LastI = $s.Cur.I
        $head = Get-SpritePoint 11.5 3
        switch ($n) {
            'ahh' { Add-Burst 'hearts' $head.X $head.Y }
            'bow' { Add-Burst 'hearts' $head.X $head.Y }
            'buzz' { Add-Burst 'stars' $head.X $head.Y }
            'eureka' { Add-Burst 'stars' $head.X $head.Y }
            'hot' { Add-Burst 'sweat' $head.X ($head.Y + 4 * $Scale) }
            'snap' { Add-Burst 'sweat' $head.X ($head.Y + 4 * $Scale) }
            'boom' { $pt = Get-SpritePoint 21 9; Add-Burst 'dust' $pt.X $pt.Y; Add-Burst 'stars' $pt.X $pt.Y; Start-Squash 0.22 0.3 }
            'idea' { Add-Burst 'stars' $head.X $head.Y }
            'ok' { $pt = Get-SpritePoint 21 9; Add-Burst 'stars' $pt.X $pt.Y }
            'error' { Add-Burst 'sweat' $head.X ($head.Y + 4 * $Scale) }
            'burnt' { Add-Burst 'sweat' $head.X ($head.Y + 4 * $Scale) }
            'spicy' { Add-Burst 'sweat' $head.X ($head.Y + 4 * $Scale) }
            'serve' { Add-Burst 'hearts' $head.X $head.Y }
        }
    }
    $t = $Clock.Elapsed.TotalSeconds
    if ($t -lt $s.NextBit) { return }
    if ($s.Act -eq 'coffee') {
        if ($n -eq 'prep') { $s.NextBit = $t + 0.3 } else { $s.NextBit = $t + $(if ($n -eq 'pour') { 0.3 } else { 0.8 }); Add-Puff 'dust2' $(if ($n -eq 'sip') { 18.5 } else { 20.5 }) 5 4 20 1.1 }
        return
    }
    if ($s.Act -eq 'guitar') {
        $gap = switch ($n) { 'solo' { 0.22 } 'play' { 0.8 } 'slow' { 1.2 } 'tune' { 1.4 } default { 0 } }
        if ($gap) { $s.NextBit = $t + $gap; Add-Puff 'note' (4 + (Get-Random -Maximum 16)) 3 8 26 1.3 } else { $s.NextBit = $t + 0.3 }
        return
    }
    if ($s.Act -eq 'science') {
        switch ($n) {
            'react' { $s.NextBit = $t + 0.12; Add-Puff 'pxJ' 21 5 10 34 0.8 }
            'boom' { $s.NextBit = $t + 0.12; Add-Puff $(if ((Get-Random -Maximum 2)) { 'pxK' } else { 'dust' }) 20 6 16 36 1.2 }
            'eureka' { $s.NextBit = $t + 0.3; Add-Puff 'star' 21 3 12 24 0.8 }
            default { $s.NextBit = $t + 0.5; Add-Puff 'c4' 21 5 6 24 0.9 }
        }
        return
    }
    switch ($n) {
        'type' { $s.NextBit = $t + 0.5; Add-Puff "px$($s.Color)" 20 12 14 34 0.7 }
        'fast' { $s.NextBit = $t + 0.2; Add-Puff "px$($s.Color)" 20 12 22 46 0.7 }
        'error' { $s.NextBit = $t + 0.25; Add-Puff 'c1' 21 10 20 40 0.6 }
        { $_ -in 'stir', 'add', 'taste' } { $s.NextBit = $t + 0.45; if ($s.Variant -eq 'soup') { Add-Puff 'dust2' 21 6 6 24 1.1 } }
        { $_ -in 'fry', 'toss' } { $s.NextBit = $t + 0.7; Add-Puff 'dust2' 21.5 7 5 22 0.9 }
        'burnt' { $s.NextBit = $t + 0.12; Add-Puff $(if ((Get-Random -Maximum 2)) { 'pxK' } else { 'dust' }) 21.5 7 12 38 1.2 }
        'spicy' { $s.NextBit = $t + 0.15; Add-Puff $(if ((Get-Random -Maximum 2)) { 'c1' } else { 'c2' }) 11.5 9 18 30 0.6 }
        default { $s.NextBit = $t + 0.3 }
    }
}

function Step-ActivityBits {
    $t = $Clock.Elapsed.TotalSeconds
    $a = $Pet.Activity
    if ($a -eq 'hammer') {
        $up = [int]([Math]::Floor($Pet.AnimT / 0.35)) % 2
        if (-not $up -and $script:HammerUp) { foreach ($k in 1..3) { Add-Puff 'c2' 21 12 45 50 0.35 } }
        $script:HammerUp = $up
        return
    }
    if ($t -lt $script:ActBitNext) { return }
    switch ($a) {
        { $_ -in 'coffee', 'tea' } { $script:ActBitNext = $t + 0.8; Add-Puff 'dust2' 20.5 5 4 20 1.1 }
        'cocoa' { $script:ActBitNext = $t + 0.8; if ((Get-ActivitySeconds) % 5 -lt 4) { Add-Puff 'dust2' 20.5 4 4 20 1.1 } }
        'xmastree' { $script:ActBitNext = $t + 0.5; if ((Get-ActivityProgress) -gt 0.8) { Add-Puff 'c2' 21 8 30 16 0.7 } }
        'present' { $script:ActBitNext = $t + 0.7; if ((Get-ActivityProgress) -gt 0.7) { Add-Puff 'heart' 21 5 12 26 1.0 } }
        'snowball' {
            $script:ActBitNext = $t + 0.1
            $c = (Get-ActivitySeconds) % 10
            if ($c -ge 7.9 -and $c -lt 8.3) { Add-Puff $(if ((Get-Random -Maximum 2)) { 'dust2' } else { 'dust' }) 13 9 40 -25 0.5 }
            elseif (($c -ge 1.5 -and $c -lt 1.8) -or ($c -ge 3.2 -and $c -lt 3.5)) { Add-Puff 'dust2' 21 13 20 20 0.4 }
        }
        'gingerbread' { $script:ActBitNext = $t + 0.15; if ((Get-ActivitySeconds) % 4 -ge 3.3 -and (Get-ActivityProgress) -lt 0.85) { Add-Puff 'crumb' 20 10 16 -30 0.6 } }
        'poopdown' { $script:ActBitNext = $t + 0.4; if ((Get-ActivitySeconds) -ge 5) { Add-Puff $(if ((Get-Random -Maximum 3)) { 'stink' } else { 'fly' }) (6 + (Get-Random -Maximum 12)) 12 14 20 1.3 } }
        'pigeon' {
            $script:ActBitNext = $t + 0.1
            $sec = Get-ActivitySeconds
            $k = "pigeon$($Pet.ActivityStart.Ticks)"
            if ($sec -ge 1.6 -and $script:NaughtyMark -ne $k) { $script:NaughtyMark = $k; Start-Squash 0.2 0.25; $h = Get-SpritePoint 11.5 6; Add-Burst 'poop' $h.X $h.Y }
            elseif ($sec -ge 2.6 -and (Get-Random -Maximum 5) -eq 0) { Add-Puff 'fly' (8 + (Get-Random -Maximum 8)) 4 25 8 0.9 }
        }
        'bong' {
            $script:ActBitNext = $t + 0.25
            $p = Get-ActivityProgress
            $c = (Get-ActivitySeconds) % 7
            if ($p -ge 0.8) { if ((Get-Random -Maximum 6) -eq 0) { Add-Exhale 'smoke' 16.5 11 15 } }
            elseif ($p -ge 0.08 -and $c -ge 3.8 -and $c -lt 5.6) { Add-Exhale 'smoke' 16.5 11 35 }
            elseif ($p -ge 0.08 -and $c -lt 2.8) { Add-Puff 'dust' 22.5 7 6 18 0.8 }
        }
        'joint' {
            $script:ActBitNext = $t + 0.35
            $p = Get-ActivityProgress
            $c = (Get-ActivitySeconds) % 6
            if ($p -ge 0.3) {
                if ($c -lt 2.2) { Add-Puff 'dust' 18.5 10 4 16 1.0 }
                elseif ($c -lt 4.5) { if ((Get-Random -Maximum 2)) { Add-Exhale 'ring' 16.5 11 25 } }
                else { Add-Puff 'dust' 22.5 7 4 16 1.0 }
            }
            elseif ($p -ge 0.25) { Add-Puff 'dust' 18.5 10 4 16 1.0 }
        }
        'weed' {
            $script:ActBitNext = $t + 0.4
            $p = Get-ActivityProgress
            if ($p -lt 0.35) { Add-Puff 'star' 20 3 14 16 0.7 }
            elseif ($p -lt 0.71) { Add-Drip 'c4' 20 7 }
            elseif ((Get-Random -Maximum 2)) { Add-Puff 'heart' 11.5 4 12 26 1.0 }
        }
        'coke' {
            $script:ActBitNext = $t + 0.2
            $p = Get-ActivityProgress
            if ($p -ge 0.15 -and $p -lt 0.35) { Add-Puff 'dust2' 18.5 12 4 30 0.4 }
            elseif ($p -ge 0.42 -and (Get-Random -Maximum 4) -eq 0) { $h = Get-SpritePoint 11.5 7; Add-Burst 'sweat' $h.X $h.Y }
        }
        'devil' { $script:ActBitNext = $t + 0.18; Add-Puff 'flame' $(if ((Get-Random -Maximum 2)) { 1.5 } else { 21.5 }) 14 8 40 0.6 }
        'toilet' {
            $script:ActBitNext = $t + 0.3
            $p = Get-ActivityProgress
            if ($p -ge 0.6 -and $p -lt 0.66) { foreach ($k in 1..2) { $pt = Get-SpritePoint 11 13; Add-Bit 'drop' $pt.X $pt.Y (Get-Random -Minimum -60 -Maximum 61) -120 400 0.5 } }
            elseif ($p -ge 0.66) { Add-Puff $(if ((Get-Random -Maximum 3)) { 'stink' } else { 'fly' }) (4 + (Get-Random -Maximum 16)) 9 14 22 1.4 }
        }
        'beer' {
            $script:ActBitNext = $t + 0.3
            $p = Get-ActivityProgress
            if ($p -ge 0.1 -and $p -lt 0.4) { Add-Drip 'c2' 17.5 10 }
            elseif ($p -ge 0.5 -and (Get-Random -Maximum 3) -eq 0) { Add-Puff 'pxE' 12 4 10 20 1.0 }
        }
        'slots' {
            $script:ActBitNext = $t + 0.12
            $sec = Get-ActivitySeconds
            $n = [int][Math]::Floor($sec / 6.5)
            $c = $sec % 6.5
            if ($c -ge 0.5 -and $c -lt 0.9 -and $script:NaughtyMark -ne "pull$n") { $script:NaughtyMark = "pull$n"; Start-Squash 0.12 0.2 }
            if ($n % 3 -eq 2 -and $c -ge 3.4) {
                if ($script:NaughtyMark -ne "slots$n") { $script:NaughtyMark = "slots$n"; Start-Squash 0.2 0.3; $h = Get-SpritePoint 20 2; Add-Burst 'stars' $h.X $h.Y }
                Add-Drip 'c2' 20 12
            }
        }
        'fart' {
            $script:ActBitNext = $t + 0.15
            $sec = Get-ActivitySeconds
            $c = $sec % 9
            $k = "fart$([int][Math]::Floor($sec / 9))"
            if ($c -ge 3.8 -and $script:NaughtyMark -ne $k) { $script:NaughtyMark = $k; Start-Squash 0.22 0.35; foreach ($i in 1..5) { Add-Puff 'gas' 3 11 30 15 1.6 } }
            elseif ($c -ge 3.8 -and (Get-Random -Maximum 3) -eq 0) { Add-Puff $(if ((Get-Random -Maximum 2)) { 'gas' } else { 'stink' }) 3 11 16 18 1.4 }
        }
        'fightclub' { $script:ActBitNext = $t + 0.22; if ((Get-ActivityProgress) -lt 0.6 -and [int]([Math]::Floor($Pet.AnimT / 0.22)) % 2) { Add-Puff 'dust2' 23 8 30 10 0.25 } }
        'shrooms' { $script:ActBitNext = $t + 0.2; if ((Get-ActivityProgress) -ge 0.22) { Add-Puff "c$(1 + (Get-Random -Maximum 5))" (2 + (Get-Random -Maximum 20)) 6 20 25 1.2 } }
        'puke' {
            $script:ActBitNext = $t + 0.12
            $p = Get-ActivityProgress
            if ($p -ge 0.3 -and $p -lt 0.6) { Add-Drip $(if ((Get-Random -Maximum 2)) { 'c4' } else { 'crumb' }) 18 11 }
            elseif ($p -ge 0.75 -and (Get-Random -Maximum 4) -eq 0) { Add-Puff 'stink' 21 10 8 18 1.2 }
        }
        { $_ -in 'guitar', 'drums', 'trumpet', 'music', 'dance', 'party' } { $script:ActBitNext = $t + 0.9; Add-Puff 'note' (4 + (Get-Random -Maximum 16)) 3 8 26 1.3 }
        'magic' { $script:ActBitNext = $t + 0.6; Add-Puff 'star' 21 2 16 22 0.8 }
        'science' { $script:ActBitNext = $t + 0.5; Add-Puff 'c4' 21 5 6 24 0.9 }
        default { $script:ActBitNext = $t + 1 }
    }
}

function Get-ActivitySeconds { ([DateTime]::Now - $Pet.ActivityStart).TotalSeconds }

function Add-Exhale([string]$Sprite, [double]$Col, [double]$Row, [double]$Speed) {
    $pt = Get-SpritePoint $Col $Row
    Add-Bit $Sprite $pt.X $pt.Y ($Pet.Dir * ($Speed + (Get-Random -Maximum 20))) (-(10 + (Get-Random -Maximum 15))) -18 1.6
}

function Add-Drip([string]$Sprite, [double]$Col, [double]$Row) {
    $pt = Get-SpritePoint $Col $Row
    Add-Bit $Sprite $pt.X $pt.Y ($Pet.Dir * (Get-Random -Minimum 10 -Maximum 40)) -20 420 0.5
}

function Get-ActTilt {
    $p = Get-ActivityProgress
    switch ($Pet.Activity) {
        'beer' { if ($p -ge 0.5) { return [Math]::Sin($Pet.AnimT * 1.8) * 9 } }
        'coke' { if ($p -ge 0.42) { return [double](Get-Random -Minimum -3 -Maximum 4) } }
        'shrooms' { if ($p -ge 0.22) { return [Math]::Sin($Pet.AnimT * 1.3) * 10 } }
        'toilet' { if ($p -ge 0.35 -and $p -lt 0.6) { return [double](Get-Random -Minimum -2 -Maximum 3) } }
        'puke' { if ($p -lt 0.3) { return [Math]::Sin($Pet.AnimT * 2.2) * 5 } }
    }
    0.0
}

function Get-ActivityProgress {
    $total = ($Pet.ActivityUntil - $Pet.ActivityStart).TotalSeconds
    if ($total -le 0) { return 0.0 }
    [Math]::Min(1.0, ([DateTime]::Now - $Pet.ActivityStart).TotalSeconds / $total)
}

function Set-RareCooldown { $Pet.NextRare = [DateTime]::Now.AddMinutes(@(10, 20, 30)[(Get-Random -Maximum 3)]) }

function Save-RareSeen([string]$Name) {
    if ($script:Demo) { return }
    $script:RareSeen[$Name] = 1 + [int]$script:RareSeen[$Name]
    try { $script:RareSeen | ConvertTo-Json | Set-Content -LiteralPath $RareFile -Encoding UTF8 } catch { Write-Log "rare save: $_" }
}

function Save-GiftSeen([string]$Name) {
    if ($script:Demo) { return }
    $script:GiftSeen[$Name] = 1 + [int]$script:GiftSeen[$Name]
    try { $script:GiftSeen | ConvertTo-Json | Set-Content -LiteralPath $GiftFile -Encoding UTF8 } catch { Write-Log "gift save: $_" }
}

function Start-Rare([string]$Name) {
    if ($Pet.Hop -or $Pet.Mode -notin 'idle', 'walk', 'hold') { return $false }
    if ($Pet.Mode -eq 'hold') { Hide-Sign; $Pet.Hint = $false }
    if ($Name -eq 'spiderman') {
        if (-not (Start-Swing)) { return $false }
    } else {
        $Pet.Mode = 'idle'
        $Pet.Move = ''
        $Pet.Timer = 2.0
        switch ($Name) {
            'superhero' { if (-not (Start-Superhero)) { return $false } }
            'ufo' { Start-Ufo }
            { $_ -in 'dragon', 'meteors', 'rainbow', 'fireworks' } { Start-Sky $Name }
            'trampoline' { Start-Tramp @(50, 90, 140, 190, 230, 180, 120, 60) 1.0 4 }
            'visit' { if (-not (Start-Visit)) { return $false } }
            'peek' { if (-not (Start-Peek)) { return $false } }
            'ledge' { [void](Start-Ledge 'shelf') }
            { $_ -like 'spot*' } { [void](Start-Ledge $_.Substring(4)) }
            'peekbush' { $script:PeekBush = $true; [void](Start-Peek) }
            'zipline' { if (-not (Start-Zip)) { return $false } }
            'bungee' { if (-not (Start-Bungee)) { return $false } }
            { $_ -in 'cat', 'dog' } { Start-Buddy $Name }
            'poopswing' { $script:PerchForce = 'poopdown'; if (-not (Start-Rest 'swing' 'monitor')) { $script:PerchForce = ''; return $false } }
            default {
                $Pet.Activity = $Name
                $Pet.ActivityStart = [DateTime]::Now
                $secs = switch ($Name) { 'teleport' { 4.5 } 'ninja' { 14 } 'mushroom' { 22 } 'pigeon' { 10 } default { 35 } }
                $Pet.ActivityUntil = [DateTime]::Now.AddSeconds($secs)
                $Pet.NextActivity = $Pet.ActivityUntil.AddSeconds(40)
                $Pet.NextNinja = [DateTime]::Now.AddSeconds(2.5)
                $Pet.Teleported = $false
            }
        }
    }
    Save-RareSeen $Name
    Write-Log "rare $Name"
    $true
}

function Test-StartRandomRare {
    if (-not $Pet.NextRare) { Set-RareCooldown }
    if ([DateTime]::Now -lt $Pet.NextRare -or (Get-Random -Maximum 100) -ge 4) { return $false }
    $pool = @($RareInfo.Keys | Where-Object { (Test-RareAvailable $_) -and $_ -notin @($Config.hiddenAnimations) })
    if (-not $pool.Count) { return $false }
    $unseen = @($pool | Where-Object { -not $script:RareSeen[$_] })
    if ($unseen.Count -and (Get-Random -Maximum 2)) { $pool = $unseen }
    $name = $pool[(Get-Random -Maximum $pool.Count)]
    if (Start-Rare $name) { Set-RareCooldown; return $true }
    $false
}

function Start-React([string]$Name, [double]$Seconds) {
    $Pet.React = $Name
    $Pet.ReactStart = [DateTime]::Now
    $Pet.ReactUntil = [DateTime]::Now.AddSeconds($Seconds)
}

function Test-React([string]$Name) { $Pet.React -eq $Name -and [DateTime]::Now -lt $Pet.ReactUntil }

function Get-ReactT { ([DateTime]::Now - $Pet.ReactStart).TotalSeconds }

function Test-Mood([string]$Mood) { $Pet.Mood -eq $Mood -and [DateTime]::Now -lt $Pet.MoodUntil }

function Set-Mood([string]$Mood, [double]$Seconds) {
    $Pet.Mood = $Mood
    $Pet.MoodStart = [DateTime]::Now
    if ($Mood -eq 'angry') { Add-Happy -8 } elseif ($Mood -eq 'dizzy') { Add-Happy -4 }
    $Pet.MoodUntil = [DateTime]::Now.AddSeconds($Seconds)
}

function Get-BoxLook([string]$Name) {
    if ($Pet.Mode -eq 'drag') { return @('dangle', 'wide', '') }
    if ($Pet.Mode -eq 'tramp' -and $Pet.Tramp) { if ($Pet.Offset -gt 20) { return @('happy', 'happy', '') } else { return @('stand', 'happy', '') } }
    if ($Pet.Mode -eq 'peek' -and $Pet.Peek) {
        $pp = if ($Name -in 'walkA', 'walkB') { $Name } else { 'stand' }
        $pe = if ($Pet.Peek.Shy) { 'wide' } elseif ($Name -eq 'blink') { 'closed' } elseif (($Pet.AnimT % 4) -lt 2) { 'side' } else { 'open' }
        return @($pp, $pe, '')
    }
    if ($Pet.Mode -eq 'throw' -and $Pet.Throw) {
        if ($Pet.Throw.Phase -eq 'wings') { return @('happy', 'happy', $(if ([int]([Math]::Floor($Pet.AnimT / 0.12)) % 2) { 'wingsUp' } else { 'wingsDown' })) }
        return @('dangle', 'wide', '')
    }
    if ($Pet.Mode -eq 'swing' -or ($Pet.Hop -and $Pet.Hop.Spidey)) { return @('happy', 'spidey', 'suit') }
    if ($Pet.Hop -and $Pet.Hop.Super) { return @('happy', 'happy', 'redcape,heroS') }
    if ($Pet.Mode -eq 'zip') { return @('dangle', 'happy', 'pulley') }
    if ($Pet.Mode -eq 'chute') { return @('dangle', $(if ($Pet.BlinkT -lt 0.15) { 'closed' } else { 'happy' }), 'parachute') }
    if ($Pet.Mode -eq 'bungee' -and $Pet.Bungee) {
        $bt = $Pet.Bungee.T
        if ($bt -lt 0) { return @('stand', 'wide', '') }
        return @('dangle', $(if ($bt -lt 1.2) { 'wide' } else { 'happy' }), '')
    }
    if ($Pet.Mode -eq 'hang' -and $Pet.Hang) {
        $c = $Pet.AnimT % 6
        $e = if ($Pet.Hang.Phase -eq 'up') { 'wide' } elseif ($c -lt 1) { 'side' } elseif ($c -lt 1.25) { 'closed' } elseif ($c -gt 4.5) { 'happy' } else { 'open' }
        return @('dangle', $e, '')
    }
    $layers = New-Object 'System.Collections.Generic.List[string]'
    $pose = if ($Name -in 'walkA', 'walkB', 'happy') { $Name } else { 'stand' }
    $eyes = switch ($Name) { 'blink' { 'closed' } 'happy' { 'happy' } default { 'open' } }
    $alt = [int]([Math]::Floor($Pet.AnimT / 0.45)) % 2
    if ($Pet.Hop -and $Pet.Hop.Jet) {
        $fast = [int]([Math]::Floor($Pet.AnimT / 0.1)) % 2
        $layers.Add('jetpack')
        $layers.Add($(if ($fast) { 'flameA' } else { 'flameB' }))
        return @('stand', 'happy', ($layers -join ','))
    }
    if ($Pet.Hop -and $Pet.Hop.Warp) {
        if ($Pet.Hop.Warp -eq 'ninja') {
            $layers.Add('ninja'); $layers.Add('headband')
            if ([Math]::Abs($Pet.Hop.P - 0.5) -lt 0.2) { $layers.Add('smoke') }
            return @('stand', 'open', ($layers -join ','))
        }
        $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.1)) % 2) { 'sparkA' } else { 'sparkB' }))
        return @('stand', 'wide', ($layers -join ','))
    }
    if ($Pet.Hop -and $Pet.Hop.Fly) {
        $pose = 'happy'
        $eyes = 'happy'
        $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.12)) % 2) { 'wingsUp' } else { 'wingsDown' }))
    } elseif ($Pet.Mode -eq 'walk' -and $Pet.Move) {
        $fast = [int]([Math]::Floor($Pet.AnimT / 0.1)) % 2
        switch ($Pet.Move) {
            'skate' { $pose = 'skate'; $layers.Add('skateboard') }
            'jet' { $pose = 'stand'; $layers.Add('jetpack'); $layers.Add($(if ($fast) { 'flameA' } else { 'flameB' })) }
            'sprint' { if (-not (Test-Hover)) { $layers.Add($(if ($fast) { 'dustA' } else { 'dustB' })) } }
            'hop' { $pose = 'stand'; if ($eyes -ne 'closed') { $eyes = 'happy' } }
            'sneak' { if ($eyes -ne 'closed') { $eyes = 'side' } }
            'scooter' { $pose = 'skate'; $layers.Add('scooter') }
            'bike' { $pose = 'skate'; $layers.Add($(if ($fast) { 'bikeA' } else { 'bikeB' })) }
            'rollers' { $pose = 'stand'; $layers.Add('rollers') }
            'pogo' { $pose = 'skate'; $eyes = 'happy'; $layers.Add('pogo') }
            'rc' { $pose = 'skate'; $layers.Add($(if ($fast) { 'rcA' } else { 'rcB' })) }
            'roll' { $pose = 'happy'; $eyes = 'closed' }
            'crawl' { $eyes = 'side'; $layers.Add('armyhat') }
            'float' { $pose = 'happy'; $eyes = 'happy'; $layers.Add('umbrella') }
        }
    }
    if ($script:Fetch -and $script:Fetch.Phase -eq 'carry') {
        if ($pose -in 'walkA', 'walkB') { $layers.Add($(if ($pose -eq 'walkA') { 'legsA' } else { 'legsB' })) }
        $pose = 'hold'
        $layers.Add('fball')
        if ($eyes -eq 'open') { $eyes = 'happy' }
    }
    if ($Pet.Mode -eq 'ufo' -and $Pet.Ufo) {
        $p = if ($Pet.Ufo.T -gt 2.0 -and $Pet.Ufo.T -lt 5.6) { 'dangle' } else { $pose }
        return @($p, $(if ($Pet.Ufo.T -gt 5.6) { 'dizzy' } else { 'wide' }), ($layers -join ','))
    }
    if ($Pet.Alert -and $Pet.Mode -in 'alert', 'travel') {
        switch ($Pet.Alert.Kind) {
            'done' { $layers.Add('flag'); $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.25)) % 2) { 'sparkA' } else { 'sparkB' })) }
            'question' { $layers.Add('qmark') }
            'permission' { $layers.Add('bang'); if ($eyes -ne 'closed') { $eyes = 'squint' } }
            default { $layers.Add('heart') }
        }
        return @($pose, $eyes, ($layers -join ','))
    }
    if (Test-Mood 'angry') {
        $layers.Add('anger')
        $since = ([DateTime]::Now - $Pet.MoodStart).TotalSeconds
        $face = if ($since -lt 1.3) { 'angry' } elseif (($since % 2.6) -gt 2.1) { 'side' } else { 'back' }
        return @($pose, $face, ($layers -join ','))
    }
    if (Test-Mood 'dizzy') {
        $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'starsA' } else { 'starsB' }))
        return @($pose, 'dizzy', ($layers -join ','))
    }
    if ($Pet.React -and [DateTime]::Now -lt $Pet.ReactUntil -and $Pet.Mode -in 'idle', 'walk', 'hold', 'dock') {
        $rt = Get-ReactT
        switch ($Pet.React) {
            'sneeze' { if ($rt -lt 0.9) { $eyes = 'squint' } else { $eyes = 'sneeze'; $layers.Add('achoo') } }
            'hiccup' { if (($rt % 1.2) -lt 0.25) { $eyes = 'wide'; $layers.Add('hic') } }
            'yawn' { $pose = 'happy'; $eyes = 'yawn' }
            'startle' { $pose = 'happy'; $eyes = 'wide'; $layers.Add('bang') }
            'wave' { $pose = if ([int]([Math]::Floor($rt / 0.25)) % 2) { 'hold' } else { 'stand' }; $eyes = 'happy'; $layers.Add('hi') }
            'highfive' { $pose = 'happy'; $eyes = 'happy'; $layers.Add($(if ($alt) { 'sparkA' } else { 'sparkB' })) }
            'proud' { $eyes = 'happy'; $layers.Add('medal') }
            'stretch' { $pose = 'happy'; $eyes = 'closed' }
            'lookup' { if ((Get-ReactT) -lt 1.5) { $eyes = 'wide' } else { $pose = 'happy'; $eyes = 'happy' } }
            'sigh' { $eyes = 'sad'; $layers.Add('sweat') }
            'splat' { $eyes = if ($rt -lt 1.3) { 'closed' } else { 'squint' }; if ($rt -lt 1.9) { $layers.Add('poopSplat') } }
            'toss' { $pose = if ($rt -lt 0.35) { 'happy' } else { 'hold' }; $eyes = 'happy' }
            'unwrap' { if ($rt -lt 0.9) { $eyes = 'wide'; $layers.Add('giftA') } else { $pose = 'happy'; $eyes = 'happy'; $layers.Add('giftB') } }
            'socks' { $pose = 'hold'; $eyes = 'sad'; $layers.Add('socks'); $layers.Add('sweat') }
            'fetchjoy' { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('blush') }
            'pat' { $pose = if ([int]([Math]::Floor($rt / 0.3)) % 2) { 'hold' } else { 'stand' }; $eyes = 'happy'; $layers.Add('heart'); $layers.Add('blush') }
            'build' { $pose = if ([int]([Math]::Floor($rt / 0.25)) % 2) { 'typeA' } else { 'hold' }; $eyes = 'happy'; $layers.Add($(if ([int]([Math]::Floor($rt / 0.5)) % 2) { 'snowS' } else { 'snowM' })) }
        }
        return @($pose, $eyes, ($layers -join ','))
    }
    if ($Pet.Asleep) {
        $h = [DateTime]::Now.Hour
        if ($h -ge 21 -or $h -lt 6) { $layers.Add('nightcap') }
        if (($h -ge 22 -or $h -lt 6) -and $Pet.Mode -eq 'idle') { $layers.Add('bed') }
        return @($pose, 'closed', ($layers -join ','))
    }
    if ([DateTime]::Now -lt $Pet.EmoteUntil) { $layers.Add($Pet.Emote); if ($Pet.Emote -eq 'heart') { $layers.Add('blush') } }
    $act = if ($Pet.Mode -in 'idle', 'dock', 'perch', 'seat', 'ledge' -and $Pet.Activity) { $Pet.Activity } elseif ($Pet.Mode -in 'idle', 'dock' -and $Pet.Typing) { 'laptop' } else { '' }
    switch ($act) {
        'laptop' {
            $sc = if ($Pet.Scene -and $Pet.Scene.Act -eq 'laptop' -and $Pet.Scene.Cur) { $Pet.Scene } else { $null }
            $ph = if ($sc) { $sc.Cur.N } else { 'type' }
            $sp = if ($sc) { $sc.Cur.P } else { 0.0 }
            $c = if ($sc) { $sc.Color } else { 'T' }
            if ($sc -and $sc.Variant -eq 'dual') {
                if ($ph -clike '*L') { $c = $sc.Color2; $layers.Add("lapL$($sc.Color)") } else { $layers.Add("lapL$($sc.Color2)") }
                $ph = $ph -creplace 'L$', ''
            }
            $lap = if ($alt) { "lap${c}A" } else { "lap${c}B" }
            $rate = if ($script:HeatMin -ge 10) { 0.07 } elseif ($script:HeatMin -ge 3) { 0.1 } else { 0.15 }
            switch ($ph) {
                'open' { if ($sp -lt 0.55) { $pose = 'hold'; $layers.Add('lapShut') } else { $layers.Add($lap) } }
                'close' { $eyes = 'happy'; if ($sp -lt 0.45) { $layers.Add($lap) } else { $pose = 'hold'; $layers.Add('lapShut') } }
                'think' { $eyes = if (($Pet.AnimT % 1.6) -lt 0.8) { 'side' } else { 'open' }; $layers.Add("lap${c}A"); $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 1.0)) % 2) { 'clockA' } else { 'clockB' })) }
                'idea' { $pose = 'happy'; $eyes = 'wide'; $layers.Add("lap${c}A"); $layers.Add($(if ($alt) { 'bulbA' } else { 'bulbB' })) }
                'error' { $eyes = 'wide'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'lapErrA' } else { 'lapErrB' })); $layers.Add('bang') }
                'facepalm' { $layers.Add('lapErrA'); if ($sp -lt 0.5) { $eyes = 'angry'; $layers.Add('anger') } else { $pose = 'hold'; $eyes = 'closed' } }
                'stretch' { $pose = 'happy'; $eyes = 'closed'; $layers.Add("lap${c}A") }
                'ok' { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('lapOk'); $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.25)) % 2) { 'sparkA' } else { 'sparkB' })) }
                default {
                    if ($ph -eq 'fast') { $rate = [Math]::Min($rate, 0.08); if ($eyes -ne 'closed') { $eyes = 'squint' } }
                    $pose = if ([int]([Math]::Floor($Pet.AnimT / $rate)) % 2) { 'typeA' } else { 'typeB' }
                    $layers.Add($lap)
                    if ($script:HeatMin -ge 10 -or $ph -eq 'fast') { $layers.Add('sweat') }
                }
            }
        }
        'coffee' {
            $pose = 'hold'
            $sc = if ($Pet.Scene -and $Pet.Scene.Act -eq 'coffee' -and $Pet.Scene.Cur) { $Pet.Scene } else { $null }
            $ph = if ($sc) { $sc.Cur.N } else { 'hold' }
            $sp = if ($sc) { $sc.Cur.P } else { 0.0 }
            $mug = if ($alt) { 'mug1' } else { 'mug2' }
            $quick = [int]([Math]::Floor($Pet.AnimT / 0.1)) % 2
            switch ($ph) {
                'prep' { $eyes = 'happy'; $layers.Add('mugEmpty') }
                'pour' { $eyes = 'side'; $layers.Add('mugEmpty'); $layers.Add('kettle') }
                'sniff' { $eyes = 'closed'; $layers.Add($mug) }
                'sip' { $eyes = 'closed'; $layers.Add('mugSip') }
                'ahh' { $eyes = 'happy'; $layers.Add('blush'); $layers.Add($mug) }
                'buzz' { $eyes = 'wide'; $pose = if ($quick) { 'typeA' } else { 'typeB' }; $layers.Add($mug); $layers.Add($(if ($quick) { 'sparkA' } else { 'sparkB' })) }
                'hot' {
                    $eyes = if ($sp -lt 0.3) { 'wide' } else { 'squint' }
                    $pose = if ($quick) { 'hold' } else { 'happy' }
                    $layers.Add('tongueOut'); $layers.Add('sweat'); $layers.Add($mug)
                }
                default { if ($alt) { $eyes = 'closed' }; $layers.Add($mug) }
            }
        }
        'cook' {
            $pose = 'hold'
            $layers.Add('chef')
            $sc = if ($Pet.Scene -and $Pet.Scene.Act -eq 'cook' -and $Pet.Scene.Cur) { $Pet.Scene } else { $null }
            $ph = if ($sc) { $sc.Cur.N } else { 'toss' }
            $sp = if ($sc) { $sc.Cur.P } else { 0.0 }
            $kind = if ($sc) { $sc.Variant } else { 'wok' }
            $stirring = if ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 2) { 'spoonA' } else { 'spoonB' }
            switch ($ph) {
                'prep' { $eyes = 'happy'; $layers.Add($(if ($kind -eq 'soup') { 'pot' } else { 'panEmpty' })) }
                'toss' { $layers.Add($(if ($alt) { 'pan1' } else { 'pan2' })) }
                'fry' { $layers.Add('panEmpty'); $layers.Add($(if ($sc.Cur.I -gt 2) { 'cakeInB' } else { 'cakeIn' })) }
                'flip' {
                    $layers.Add('panEmpty')
                    $layers.Add($(if ($sp -lt 0.18) { 'cakeUp1' } elseif ($sp -lt 0.38) { 'cakeUp2' } elseif ($sp -lt 0.62) { 'cakeTop' } elseif ($sp -lt 0.82) { 'cakeDn2' } else { 'cakeDn1' }))
                    if ($sp -gt 0.15 -and $sp -lt 0.85) { $eyes = 'wide' }
                }
                'stir' { $layers.Add('pot'); $layers.Add($stirring) }
                'add' {
                    $layers.Add('pot'); $layers.Add('spoonA')
                    $layers.Add($(if ($sp -lt 0.3) { 'carrot1' } elseif ($sp -lt 0.6) { 'carrot2' } else { 'carrot3' }))
                    $eyes = 'side'
                }
                'taste' {
                    $eyes = if ($sp -lt 0.55) { 'closed' } else { 'happy' }
                    if ($kind -eq 'soup') { $layers.Add('pot'); $layers.Add('spoonUp') } elseif ($kind -eq 'pancake') { $layers.Add('panEmpty'); $layers.Add('cakeInB') } else { $layers.Add('pan1') }
                }
                'burnt' {
                    $eyes = 'wide'
                    $pose = if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'hold' } else { 'happy' }
                    if ($kind -eq 'soup') { $layers.Add('pot') } else { $layers.Add('panEmpty'); $layers.Add('cakeBurnt') }
                    $layers.Add('sweat')
                }
                'spicy' { $eyes = if ($sp -lt 0.25) { 'wide' } else { 'dizzy' }; $pose = 'happy'; $layers.Add('pot'); $layers.Add('blush'); $layers.Add('sweat') }
                'serve' {
                    $eyes = 'happy'
                    $layers.Add($(if ($kind -eq 'soup') { 'soupBowl' } elseif ($kind -eq 'pancake') { 'plate' } else { 'pan1' }))
                    $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.25)) % 2) { 'sparkA' } else { 'sparkB' }))
                }
            }
        }
        'read' { $pose = 'hold'; $layers.Add('specs'); $layers.Add('book') }
        'detective' { if ($eyes -ne 'closed') { $eyes = 'wink' }; $layers.Add('hat'); $layers.Add('lens') }
        'think' { $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 1.0)) % 2) { 'clockA' } else { 'clockB' })) }
        'hammer' {
            $up = [int]([Math]::Floor($Pet.AnimT / 0.35)) % 2
            $pose = if ($up) { 'hold' } else { 'typeB' }
            $layers.Add('button')
            $layers.Add($(if ($up) { 'hammerUp' } else { 'hammerDown' }))
        }
        'spiral' { $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 2) { 'spiralA' } else { 'spiralB' })) }
        'kite' { $pose = 'hold'; $layers.Add($(if ($alt) { 'kiteA' } else { 'kiteB' })) }
        'melt' { $layers.Add('melt') }
        'idea' { if ($eyes -ne 'closed') { $eyes = 'happy' }; $layers.Add($(if ($alt) { 'bulbA' } else { 'bulbB' })) }
        'shades' { $layers.Add('shades') }
        'hat' { $layers.Add('hat') }
        'music' { $eyes = 'closed'; $layers.Add('headphones') }
        'game' {
            $pose = 'hold'
            $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'gameA' } else { 'gameB' }))
        }
        'ball' {
            $pose = if ($alt) { 'happy' } else { 'stand' }
            if ($eyes -ne 'closed') { $eyes = 'happy' }
            $layers.Add($(if ($alt) { 'ballA' } else { 'ballB' }))
        }
        'plant' {
            $pose = 'hold'
            $layers.Add($(if ($alt) { 'plantA' } else { 'plantB' }))
            if ((Get-ActivityProgress) -gt 0.5) { $layers.Add('flower'); $eyes = 'happy' }
        }
        'energy' { $pose = 'hold'; if ($alt) { $eyes = 'wide' }; $layers.Add($(if ($alt) { 'canA' } else { 'canB' })) }
        'debug' {
            $pose = 'hold'
            $eyes = if ($alt) { 'squint' } else { 'open' }
            $layers.Add('magnifier')
            $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 2) { 'bugA' } else { 'bugB' }))
        }
        'chart' { if ($alt) { $eyes = 'happy' }; $layers.Add($(if ($alt) { 'chartA' } else { 'chartB' })) }
        'blocks' {
            $pose = if ($alt) { 'happy' } else { 'stand' }
            $layers.Add($(if ($alt) { 'blocksA' } else { 'blocksB' }))
        }
        'phone' { $pose = 'hold'; $eyes = if ($alt) { 'side' } else { 'happy' }; $layers.Add($(if ($alt) { 'phoneA' } else { 'phoneB' })) }
        'notepad' { $pose = 'hold'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'noteA' } else { 'noteB' })) }
        'rubik' { $pose = 'hold'; $eyes = 'squint'; $layers.Add($(if ($alt) { 'rubikA' } else { 'rubikB' })) }
        'papers' { $pose = if ($alt) { 'typeA' } else { 'hold' }; $eyes = 'side'; $layers.Add($(if ($alt) { 'papersA' } else { 'papersB' })) }
        'nervous' { $eyes = 'side'; $layers.Add('sweat'); $layers.Add($(if ($alt) { 'clockA' } else { 'clockB' })) }
        'swamped' {
            $q = [int]([Math]::Floor($Pet.AnimT / 0.2)) % 2
            $pose = if ($q) { 'typeA' } else { 'typeB' }
            $eyes = if ($alt) { 'wide' } else { 'side' }
            $layers.Add('sweat')
            $layers.Add($(if ($q) { 'papersA' } else { 'papersB' }))
        }
        'bored' {
            $c = $Pet.AnimT % 6
            $eyes = if ($c -lt 3.5) { 'side' } elseif ($c -lt 4.6) { 'closed' } else { 'open' }
            $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 1.0)) % 2) { 'clockA' } else { 'clockB' }))
        }
        'fish' {
            $pose = 'hold'
            if ((Get-ActivityProgress) -gt 0.75) { $eyes = 'happy'; $layers.Add('caught') } else { $layers.Add($(if ($alt) { 'rodA' } else { 'rodB' })) }
        }
        'bubbles' { $pose = 'hold'; $layers.Add($(if ($alt) { 'bubbleA' } else { 'bubbleB' })) }
        'icecream' { $pose = 'hold'; $eyes = if ($alt) { 'happy' } else { 'open' }; $layers.Add($(if ($alt) { 'icecreamA' } else { 'icecreamB' })) }
        'drums' {
            $hit = [int]([Math]::Floor($Pet.AnimT / 0.18)) % 2
            $pose = if ($hit) { 'typeA' } else { 'hold' }
            $eyes = 'happy'
            $layers.Add('drum')
            $layers.Add($(if ($hit) { 'sticksDown' } else { 'sticksUp' }))
            $layers.Add($(if ($alt) { 'notesA' } else { 'notesB' }))
        }
        'trumpet' { $pose = 'hold'; $eyes = 'closed'; $layers.Add('trumpet'); $layers.Add($(if ($alt) { 'notesA' } else { 'notesB' })) }
        'juggle' {
            $pose = if ($alt) { 'happy' } else { 'stand' }
            $layers.Add($(if ($alt) { 'juggleA' } else { 'juggleB' }))
        }
        'camera' {
            $pose = 'hold'
            $flash = ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 8) -eq 0
            $eyes = if ($flash) { 'happy' } else { 'wink' }
            $layers.Add($(if ($flash) { 'cameraB' } else { 'cameraA' }))
        }
        'news' {
            $peek = ([int]([Math]::Floor($Pet.AnimT / 1.5)) % 4) -eq 0
            $pose = 'hold'
            if ($peek) { $eyes = 'side' }
            $layers.Add($(if ($peek) { 'newsDown' } else { 'newsUp' }))
        }
        'umbrella' { $layers.Add('umbrella'); $layers.Add($(if ($alt) { 'dropsA' } else { 'dropsB' })) }
        'cold' { $eyes = 'squint'; $layers.Add('beanie'); $layers.Add('scarf'); $layers.Add($(if ($alt) { 'snowA' } else { 'snowB' })) }
        'sunbathe' { $pose = 'hold'; $layers.Add('shades'); $layers.Add('drink'); $layers.Add($(if ($alt) { 'sunA' } else { 'sunB' })) }
        'meditate' { $pose = 'happy'; $eyes = 'closed'; $layers.Add($(if ($alt) { 'auraA' } else { 'auraB' })) }
        'jumprope' {
            $up = [int]([Math]::Floor($Pet.AnimT / 0.35)) % 2
            $eyes = 'happy'
            $layers.Add($(if ($up) { 'ropeUp' } else { 'ropeDown' }))
        }
        'balloon' { $pose = 'hold'; if ($alt) { $eyes = 'happy' }; $layers.Add($(if ($alt) { 'balloonA' } else { 'balloonB' })) }
        'tea' { $pose = 'hold'; if ($alt) { $eyes = 'closed' }; $layers.Add($(if ($alt) { 'teaA' } else { 'teaB' })) }
        'xmastree' {
            $n = [int][Math]::Floor((Get-ActivityProgress) / 0.2)
            $layers.Add('xtree')
            foreach ($k in 1..3) { if ($n -ge $k) { $layers.Add("xball$k") } }
            if ($n -ge 4) {
                $pose = if ($alt) { 'happy' } else { 'stand' }
                $eyes = 'happy'
                $layers.Add('xstar')
            } elseif ($n -eq 3) {
                $pose = 'happy'
                $eyes = if ($alt) { 'side' } else { 'open' }
                $layers.Add('xstarUp')
            } else {
                $pose = if ($alt) { 'hold' } else { 'stand' }
                $eyes = if ($alt) { 'side' } else { 'happy' }
                if ($alt) { $layers.Add("xhold$($n + 1)") }
            }
        }
        'cocoa' {
            $pose = 'hold'
            $c = (Get-ActivitySeconds) % 5
            if ($c -ge 4) { $eyes = 'closed'; $layers.Add('cocoaSip') } else {
                $layers.Add($(if ($alt) { 'cocoaA' } else { 'cocoaB' }))
                if ($c -lt 1.3 -and (Get-ActivitySeconds) -gt 5) { $eyes = 'happy'; $layers.Add('cocoaStache') }
                elseif ($alt) { $eyes = 'closed' }
                if ((Get-ActivityProgress) -gt 0.5) { $layers.Add('blush') }
            }
        }
        'present' {
            $p = Get-ActivityProgress
            $quick = [int]([Math]::Floor($Pet.AnimT / 0.2)) % 2
            if ($p -lt 0.15) { $eyes = if ($alt) { 'side' } else { 'open' }; $layers.Add('gift0') }
            elseif ($p -lt 0.5) {
                $pose = if ($quick) { 'typeA' } else { 'typeB' }
                $eyes = 'squint'
                $layers.Add("gift$(1 + [int][Math]::Floor(($p - 0.15) / 0.35 * 4))")
            } else {
                $layers.Add('gift5')
                $layers.Add('giftTie')
                if ($p -ge 0.6) { $layers.Add('giftBand') }
                if ($p -lt 0.7) { $pose = if ($quick) { 'typeA' } else { 'hold' }; $eyes = 'squint' }
                else { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('giftBow') }
            }
        }
        'snowball' {
            $c = (Get-ActivitySeconds) % 10
            $scoop = [int]([Math]::Floor($Pet.AnimT / 0.3)) % 2
            if ($c -lt 3.5) {
                $pose = if ($scoop) { 'typeA' } else { 'typeB' }
                $eyes = 'happy'
                $layers.Add($(if ($c -lt 1.5) { 'snowS' } else { 'snowM' }))
            }
            elseif ($c -lt 4.8) { $pose = 'happy'; $eyes = 'squint'; $layers.Add('snowUp') }
            elseif ($c -lt 5.1) { $pose = 'hold'; $eyes = 'squint'; $layers.Add('snowFly1') }
            elseif ($c -lt 5.4) { $pose = 'hold'; $eyes = 'squint'; $layers.Add('snowFly2') }
            elseif ($c -lt 7.0) { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy' }
            elseif ($c -lt 7.4) { $eyes = 'side' }
            elseif ($c -lt 7.9) { $eyes = 'wide'; $layers.Add($(if ($c -lt 7.7) { 'snowIn1' } else { 'snowIn2' })) }
            elseif ($c -lt 9.0) { $eyes = 'closed'; $layers.Add('splat') }
            else { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('splat') }
        }
        'gingerbread' {
            $p = Get-ActivityProgress
            if ($p -ge 0.85) { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('blush'); $layers.Add('crumbs') }
            else {
                $pose = 'hold'
                $layers.Add($(if ($p -lt 0.3) { 'ginger0' } elseif ($p -lt 0.6) { 'ginger1' } else { 'ginger2' }))
                $eyes = if ((Get-ActivitySeconds) % 4 -ge 3.3) { 'closed' } elseif ($alt) { 'happy' } else { 'open' }
            }
        }
        'bong' {
            $pose = 'hold'
            $layers.Add('bong')
            $p = Get-ActivityProgress
            $c = (Get-ActivitySeconds) % 7
            if ($p -ge 0.8) { $eyes = 'stoned'; $layers.Add('grin') }
            elseif ($p -lt 0.08) { $eyes = if ($alt) { 'side' } else { 'happy' } }
            elseif ($c -lt 2.8) { $eyes = 'closed'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.15)) % 2) { 'bongHitA' } else { 'bongHitB' })) }
            elseif ($c -lt 3.8) { $eyes = 'wide'; $layers.Add('blush') }
            else { $eyes = if ($p -gt 0.4) { 'stoned' } else { 'chill' }; if ($p -gt 0.55) { $layers.Add('grin') } }
        }
        'joint' {
            $p = Get-ActivityProgress
            $c = (Get-ActivitySeconds) % 6
            if ($p -lt 0.2) { $pose = 'typeA'; $eyes = 'side'; $layers.Add($(if ($alt) { 'rollA' } else { 'rollB' })) }
            elseif ($p -lt 0.3) {
                $pose = 'typeB'; $eyes = 'squint'
                $layers.Add('jointMouth'); $layers.Add($(if ($alt) { 'lighterA' } else { 'lighterB' }))
                if ($p -gt 0.25) { $layers.Add('emberR') }
            }
            elseif ($c -lt 2.2) { $eyes = 'closed'; $layers.Add('jointMouth'); $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 2) { 'emberR' } else { 'emberQ' })) }
            else { $pose = 'hold'; $eyes = 'chill'; $layers.Add($(if ($alt) { 'jointHandA' } else { 'jointHandB' })); if ($p -gt 0.6) { $layers.Add('grin') } }
        }
        'weed' {
            $p = Get-ActivityProgress
            $layers.Add('weedPot'); $layers.Add('weedPlant'); $layers.Add('jar')
            $cut = if ($p -lt 0.35) { 0 } else { [Math]::Min(3, 1 + [int][Math]::Floor(($p - 0.35) / 0.12)) }
            if ($p -ge 0.15) { foreach ($k in 1..3) { if ($k -gt $cut) { $layers.Add("bud$k") } } }
            if ($cut) { $layers.Add("jar$cut") }
            if ($p -lt 0.35) { $pose = if ($alt) { 'hold' } else { 'stand' }; $eyes = 'happy' }
            elseif ($p -lt 0.71) { $pose = 'hold'; $eyes = 'side'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.25)) % 2) { 'snipA' } else { 'snipB' })) }
            else { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy' }
        }
        'coke' {
            $p = Get-ActivityProgress
            $layers.Add('mirror')
            if ($p -lt 0.15) { $pose = 'typeB'; $eyes = 'side'; $layers.Add('line3'); $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'cardA' } else { 'cardB' })) }
            elseif ($p -lt 0.35) { $pose = 'typeB'; $eyes = 'closed'; $layers.Add('bill'); $layers.Add($(if ($p -lt 0.22) { 'line3' } elseif ($p -lt 0.29) { 'line2' } else { 'line1' })) }
            elseif ($p -lt 0.42) { $pose = 'happy'; $eyes = 'wired'; $layers.Add('nose'); $layers.Add('bang') }
            else {
                $q = [int]([Math]::Floor($Pet.AnimT / 0.08)) % 2
                $pose = if ($q) { 'typeA' } else { 'typeB' }
                $eyes = 'wired'
                $layers.Add('nose'); $layers.Add('teeth'); $layers.Add('sweat')
                $layers.Add($(if ($q) { 'sparkA' } else { 'sparkB' }))
            }
        }
        'devil' {
            $layers.Add('tintR'); $layers.Add('horns'); $layers.Add('tail'); $layers.Add($(if ($alt) { 'flamesA' } else { 'flamesB' }))
            $c = (Get-ActivitySeconds) % 8
            if ($c -lt 5) { $pose = 'hold'; $eyes = 'evil'; $layers.Add('fork'); if ($c -gt 2) { $layers.Add('teeth') } }
            else { $pose = if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('teeth') }
        }
        'toilet' {
            $p = Get-ActivityProgress
            $layers.Add('toilet')
            if ($p -lt 0.35) { $pose = 'hold'; $eyes = if (($Pet.AnimT % 5) -lt 3.8) { 'side' } else { 'open' }; $layers.Add('paperSide') }
            elseif ($p -lt 0.6) {
                $pose = if ([int]([Math]::Floor($Pet.AnimT / 0.12)) % 2) { 'typeA' } else { 'stand' }
                $eyes = 'squint'
                if ($p -gt 0.42) { $layers.Add('tintR') }
                $layers.Add('teeth'); $layers.Add('sweat')
            }
            elseif ($p -lt 0.66) { $eyes = 'wide' }
            else {
                $eyes = if ($alt) { 'happy' } else { 'closed' }
                $layers.Add('blush'); $layers.Add($(if ($alt) { 'stinkA' } else { 'stinkB' }))
                if ($p -gt 0.82) { $pose = 'hold'; $eyes = 'side'; $layers.Add('paperSide') }
            }
        }
        'beer' {
            $p = Get-ActivityProgress
            $pose = 'hold'
            if ($p -lt 0.1) { $eyes = 'happy'; $layers.Add($(if ($alt) { 'beerA' } else { 'beerB' })) }
            elseif ($p -lt 0.4) { $eyes = 'closed'; $layers.Add('beerSip') }
            elseif ($p -lt 0.5) { $eyes = 'happy'; $layers.Add('beerEmpty'); $layers.Add('foam') }
            else {
                $eyes = 'drunk'
                $layers.Add('beerEmpty'); $layers.Add('blush')
                if (((Get-ActivitySeconds) % 3) -lt 0.35) { $eyes = 'wide'; $layers.Add('hic') }
            }
        }
        'slots' {
            # One spin is 6.5 s: pull the lever, the reels stop one by one, every third spin is a jackpot.
            $sec = Get-ActivitySeconds
            $c = $sec % 6.5
            $n = [int][Math]::Floor($sec / 6.5)
            # Payline of each spin as indexes into the reel strip VZJAY: a miss, two yellows and a pink, three yellows.
            $results = '012', '443', '444'
            $spin = [int][Math]::Floor($Pet.AnimT / 0.1)
            $layers.Add('slot')
            foreach ($i in 0..2) {
                $o = if ($c -lt 0.9) { $results[($n + 2) % 3][$i] } elseif ($c -lt 2.2 + 0.6 * $i) { (5 - ($spin + 2 * $i) % 5) % 5 } else { $results[$n % 3][$i] }
                $layers.Add("reel$i$o")
            }
            if ($c -lt 0.5) { $layers.Add('leverUp') }
            elseif ($c -lt 0.9) { $eyes = 'squint'; $layers.Add('leverDown') }
            else {
                $layers.Add('leverUp')
                if ($c -lt 3.4) { $eyes = 'wide' }
                elseif ($n % 3 -eq 2) { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; if ($alt) { $layers.Add('slotWin') } }
                else { $eyes = 'sad' }
            }
        }
        'fart' {
            $c = (Get-ActivitySeconds) % 9
            if ($c -lt 3) { $eyes = if ($alt) { 'side' } else { 'open' } }
            elseif ($c -lt 3.8) { $eyes = 'squint'; $layers.Add('blush') }
            elseif ($c -lt 4.8) { $pose = 'happy'; $eyes = 'wide'; $layers.Add('gasBig') }
            elseif ($Pet.ActivityStart.Second % 2) { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add('gasSmall'); $layers.Add('grin') }
            else { $eyes = 'side'; $layers.Add('gasSmall'); $layers.Add('blush'); $layers.Add('sweat') }
        }
        'finger' {
            $pose = 'hold'
            $layers.Add('fingerR'); $layers.Add('grin')
            if ((Get-ActivityProgress) -ge 0.5) { $layers.Add('fingerL'); $eyes = if ($alt) { 'wink' } else { 'angry' } } else { $eyes = 'angry' }
        }
        'fightclub' {
            $p = Get-ActivityProgress
            $layers.Add('jacket'); $layers.Add('lapels'); $layers.Add('shiner')
            if ($p -lt 0.6) {
                $eyes = 'angry'
                $layers.Add('lip')
                if ([int]([Math]::Floor($Pet.AnimT / 0.22)) % 2) { $pose = 'hold'; $layers.Add('punch') } else { $pose = 'happy' }
            }
            elseif ($p -lt 0.82) { $pose = 'hold'; $eyes = if ($alt) { 'wink' } else { 'open' }; $layers.Add('soap'); $layers.Add('grin') }
            else { $eyes = 'side'; $layers.Add('shh') }
        }
        'shrooms' {
            $p = Get-ActivityProgress
            if ($p -lt 0.15) { $pose = 'hold'; $eyes = 'happy'; $layers.Add('mushroom') }
            elseif ($p -lt 0.22) { $eyes = 'closed'; $layers.Add('crumbs') }
            else {
                $layers.Add("tint$(@('J', 'Z', 'V', 'A', 'T', 'Y')[[int]([Math]::Floor($Pet.AnimT / 0.35)) % 6])")
                $pose = if ($alt) { 'happy' } else { 'stand' }
                $eyes = if (($Pet.AnimT % 4) -lt 2.5) { 'dizzy' } else { 'happy' }
                $layers.Add($(if ($alt) { 'starsA' } else { 'starsB' }))
            }
        }
        'puke' {
            $p = Get-ActivityProgress
            $layers.Add('bucket')
            if ($p -lt 0.3) { $eyes = if ($alt) { 'sad' } else { 'closed' }; $layers.Add('tintV'); $layers.Add('sweat') }
            elseif ($p -lt 0.6) {
                $eyes = 'wide'
                $layers.Add('tintV'); $layers.Add('pukeBucket')
                $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.15)) % 2) { 'pukeA' } else { 'pukeB' }))
            }
            elseif ($p -lt 0.75) { $eyes = 'squint'; $layers.Add('pukeBucket'); $layers.Add('sweat') }
            else { $eyes = if ($alt) { 'happy' } else { 'open' }; $layers.Add('pukeBucket') }
        }
        'poopdown' {
            $sec = Get-ActivitySeconds
            if ($sec -lt 4) { $eyes = 'squint'; $layers.Add('teeth'); $layers.Add('sweat'); if ($sec -gt 2) { $layers.Add('tintR') } }
            elseif ($sec -lt 5) { $eyes = 'wide' }
            else { $eyes = if ($alt) { 'happy' } else { 'closed' }; $layers.Add('blush'); $layers.Add($(if ($alt) { 'stinkA' } else { 'stinkB' })) }
        }
        'pigeon' {
            $sec = Get-ActivitySeconds
            if ($sec -lt 2.6) { $layers.Add("bird$(if ([int]([Math]::Floor($Pet.AnimT / 0.15)) % 2) { 'A' } else { 'B' })$([Math]::Min(24, -5 + [int][Math]::Floor($sec / 2.4 * 29)))") }
            if ($sec -lt 1.0) { $eyes = 'side' }
            elseif ($sec -lt 1.6) { $eyes = 'wide'; $layers.Add("pdrop$([Math]::Min(-1, -6 + [int][Math]::Floor(($sec - 1.0) / 0.12)))") }
            elseif ($sec -lt 2.6) { $eyes = 'closed'; $layers.Add('poopHead') }
            elseif ($sec -lt 4.5) { $eyes = 'angry'; $layers.Add('poopHead'); $layers.Add('anger') }
            else { $pose = 'hold'; $eyes = if ($alt) { 'angry' } else { 'wink' }; $layers.Add('poopHead'); $layers.Add('fingerR'); $layers.Add('grin') }
        }
        'chess' { $eyes = if ($alt) { 'squint' } else { 'side' }; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 2)) % 2) { 'chessA' } else { 'chessB' })) }
        'gum' {
            $phase = ($Pet.AnimT % 4.0)
            $layers.Add($(if ($phase -lt 1.5) { 'gumA' } elseif ($phase -lt 3.4) { 'gumB' } else { 'gumC' }))
            if ($phase -ge 3.4) { $eyes = 'wide' }
        }
        'lunch' { $pose = 'hold'; $eyes = if ($alt) { 'happy' } else { 'open' }; $layers.Add($(if ($alt) { 'bowlA' } else { 'bowlB' })) }
        'trophy' { $pose = 'happy'; $eyes = 'happy'; $layers.Add('medal') }
        'pirate' { $layers.Add('pirate'); $layers.Add('parrot') }
        'knight' { $pose = 'hold'; $layers.Add('knight'); $layers.Add('sword'); $layers.Add('shield') }
        'robot' { $eyes = 'wide'; $layers.Add('robot'); $layers.Add('antenna') }
        'halloween' { $pose = 'hold'; $eyes = 'happy'; $layers.Add('vampire'); $layers.Add('pumpkin') }
        'santa' { $layers.Add('santa'); $layers.Add($(if ($alt) { 'snowA' } else { 'snowB' })); $layers.Add('sack') }
        'birthday' {
            $pose = 'hold'
            $eyes = 'happy'
            $layers.Add('partyHat')
            $layers.Add('cake')
            $layers.Add($(if ($alt) { 'confettiA' } else { 'confettiB' }))
        }
        'mushroom' {
            $t = ([DateTime]::Now - $Pet.ActivityStart).TotalSeconds
            if ($t -lt 2.5) { $eyes = 'wide'; $layers.Add('mushroom') } else { $eyes = 'happy' }
        }
        'ninja' {
            $layers.Add('ninja')
            $layers.Add('headband')
            if ([DateTime]::Now -lt $Pet.PuffUntil) { $layers.Add('smoke') }
        }
        'teleport' { $eyes = 'wide'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.1)) % 2) { 'sparkA' } else { 'sparkB' })) }
        'paint' { $pose = 'hold'; $layers.Add('beret'); $layers.Add($(if ($alt) { 'easelA' } else { 'easelB' })) }
        'party' {
            $pose = if ($alt) { 'happy' } else { 'stand' }
            $eyes = 'happy'
            $layers.Add('partyHat')
            $layers.Add($(if ($alt) { 'confettiA' } else { 'confettiB' }))
        }
        'exercise' {
            $up = [int]([Math]::Floor($Pet.AnimT / 0.8)) % 2
            $pose = if ($up) { 'happy' } else { 'stand' }
            $eyes = if ($up) { 'happy' } else { 'squint' }
            $layers.Add($(if ($up) { 'barUp' } else { 'barDown' }))
        }
        'gentleman' { $layers.Add('tophat'); $layers.Add('mustache') }
        'space' { $layers.Add('helmet'); $layers.Add($(if ($alt) { 'spaceA' } else { 'spaceB' })) }
        'guitar' {
            $sc = if ($Pet.Scene -and $Pet.Scene.Act -eq 'guitar' -and $Pet.Scene.Cur) { $Pet.Scene } else { $null }
            $ph = if ($sc) { $sc.Cur.N } else { 'play' }
            $rate = if ($ph -eq 'solo') { 0.1 } elseif ($ph -eq 'slow') { 0.5 } else { 0.3 }
            $strum = [int]([Math]::Floor($Pet.AnimT / $rate)) % 2
            $pose = if ($strum) { 'typeA' } else { 'typeB' }
            $eyes = if ($alt) { 'closed' } else { 'happy' }
            $layers.Add('guitar')
            $notes = if ($alt) { 'notesA' } else { 'notesB' }
            switch ($ph) {
                'tune' { $pose = 'hold'; $eyes = 'side' }
                'slow' { $eyes = 'closed'; $layers.Add($notes) }
                'solo' { $eyes = 'squint'; $layers.Add('sweat'); $layers.Add($(if ($strum) { 'notesA' } else { 'notesB' })) }
                'snap' { $pose = 'hold'; $eyes = 'wide'; $layers.Add('bang') }
                'sadend' { $pose = 'hold'; $eyes = 'sad' }
                'bow' { $pose = if ($alt) { 'happy' } else { 'stand' }; $eyes = 'happy'; $layers.Add($(if ($strum) { 'sparkA' } else { 'sparkB' })) }
                default { $layers.Add($notes) }
            }
        }
        'artist' { $pose = 'hold'; $layers.Add('palette'); $layers.Add($(if ($alt) { 'brushA' } else { 'brushB' })) }
        'science' {
            $pose = 'hold'
            $layers.Add('labspecs')
            $sc = if ($Pet.Scene -and $Pet.Scene.Act -eq 'science' -and $Pet.Scene.Cur) { $Pet.Scene } else { $null }
            $ph = if ($sc) { $sc.Cur.N } else { 'mix' }
            $sp = if ($sc) { $sc.Cur.P } else { 0.0 }
            $f = if ($alt) { 'A' } else { 'B' }
            switch ($ph) {
                'add' { $eyes = 'side'; $layers.Add('flaskVA'); $layers.Add($(if ($sp -lt 0.3) { 'reagent1' } elseif ($sp -lt 0.6) { 'reagent2' } else { 'reagent3' })) }
                'react' { $eyes = 'wide'; $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.15)) % 2) { 'flaskJA' } else { 'flaskJB' })) }
                'eureka' { $eyes = 'happy'; $layers.Add("flaskY$f"); $layers.Add($(if ($alt) { 'bulbA' } else { 'bulbB' })) }
                'boom' {
                    $layers.Add('flaskBroke')
                    if ($sp -lt 0.25) { $eyes = 'wide'; $layers.Add('smoke') } else { $eyes = 'dizzy'; $layers.Add('soot') }
                }
                default { $layers.Add("flaskV$f") }
            }
        }
        'dance' {
            $pose = if ($alt) { 'happy' } else { 'stand' }
            $eyes = 'happy'
            $layers.Add($(if ($alt) { 'notesA' } else { 'notesB' }))
        }
        'rain' { $eyes = 'closed'; $layers.Add($(if ($alt) { 'cloudA' } else { 'cloudB' })) }
        'pizza' { $pose = 'hold'; if ($alt) { $eyes = 'happy' }; $layers.Add('pizza') }
        'magic' { $pose = 'hold'; $layers.Add('wizard'); $layers.Add($(if ($alt) { 'wandA' } else { 'wandB' })) }
        'king' { $eyes = 'happy'; $layers.Add('cape'); $layers.Add('crown') }
        'ghost' { $eyes = 'wide' }
        'telescope' { $pose = 'hold'; $eyes = if ([int]([Math]::Floor($Pet.AnimT / 2.5)) % 3 -eq 2) { 'wide' } else { 'wink' }; $layers.Add('telescope') }
        'fishdown' { $pose = 'hold'; $eyes = if ($alt) { 'side' } else { 'open' }; if ($Pet.Caught) { $eyes = 'happy'; $layers.Add('caught') } else { $layers.Add($(if ($Pet.Mode -eq 'ledge') { 'rodUp' } else { 'rodDown' })) } }
        'bubblesdown' { $pose = 'hold'; $eyes = 'happy'; $layers.Add('wandDown') }
        'plane' {
            if (-not $Pet.PlaneThrown) { $pose = 'hold'; $layers.Add('plane') } else { $pose = 'happy'; $eyes = 'happy' }
        }
        'wavedown' { $pose = if ([int]([Math]::Floor($Pet.AnimT / 0.25)) % 2) { 'hold' } else { 'stand' }; $eyes = 'happy'; $layers.Add('hi') }
        'sleep' { $eyes = 'closed' }
    }
    if ($Pet.Mode -in 'perch', 'seat', 'ledge' -and $Name -in 'walkA', 'walkB') { $layers.Add($(if ($Name -eq 'walkA') { 'legsA' } else { 'legsB' })) }
    if ($Pet.Mode -in 'perch', 'seat', 'ledge' -and (Test-Evening)) { $layers.Add($(if ([int]([Math]::Floor($Pet.AnimT / 0.3)) % 2) { 'lanternA' } else { 'lanternB' })) }
    if ($Pet.Mode -eq 'seat' -and $Pet.Seat -and $Pet.Seat.Kind -in 'hammock', 'net') {
        $layers.Add('hammock')
        if (-not $act -and $eyes -eq 'open') { $eyes = 'closed' }
    }
    if (-not $act -and (Test-AnyWorking)) { $layers.Add('headphones') }
    if (-not $act -and $eyes -eq 'open' -and (Get-HappyLevel) -eq 'sad') { $eyes = 'sad' }
    @($pose, $eyes, ($layers -join ','))
}

$Scale = [int]$Config.scale
$WinW = 640
$WinH = 280
$SignRoom = 220
$Xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude pet" Width="$WinW" Height="$($WinH + $SignRoom)" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" Topmost="True" ShowInTaskbar="False" ShowActivated="False"
        ResizeMode="NoResize" Focusable="False" UseLayoutRounding="True" Left="-2000" Top="-2000">
  <Grid Margin="0,0,0,$SignRoom">
  <Rectangle x:Name="Beam" Visibility="Collapsed" Fill="#666FE0D2" HorizontalAlignment="Center" VerticalAlignment="Bottom" IsHitTestVisible="False"/>
  <Ellipse x:Name="Shadow" Visibility="Collapsed" Fill="#000000" Opacity="0.2" HorizontalAlignment="Center" VerticalAlignment="Bottom" IsHitTestVisible="False" RenderTransformOrigin="0.5,0.5">
    <Ellipse.RenderTransform><TransformGroup><ScaleTransform/><TranslateTransform/></TransformGroup></Ellipse.RenderTransform>
  </Ellipse>
  <StackPanel x:Name="Root" VerticalAlignment="Bottom" HorizontalAlignment="Stretch">
    <Border x:Name="Sign" Visibility="Collapsed" CornerRadius="12" Background="#FFFDF8" BorderThickness="2"
            BorderBrush="#D97757" Padding="12,8" Margin="0,0,0,8" MaxWidth="300" HorizontalAlignment="Center" Cursor="Hand">
      <Border.Effect><DropShadowEffect BlurRadius="10" ShadowDepth="2" Opacity="0.35"/></Border.Effect>
      <StackPanel>
        <DockPanel LastChildFill="True">
          <TextBlock x:Name="SignHearts" DockPanel.Dock="Right" Visibility="Collapsed" FontFamily="Segoe UI" FontSize="13" Foreground="#E04848" Margin="12,0,0,0" VerticalAlignment="Center" />
          <TextBlock x:Name="SignTitle" FontFamily="Segoe UI" FontSize="14" FontWeight="SemiBold" Foreground="#2B2118" TextTrimming="CharacterEllipsis"/>
        </DockPanel>
        <TextBlock x:Name="SignText" FontFamily="Segoe UI" FontSize="12" Foreground="#6B5B4E" TextWrapping="Wrap" Margin="0,2,0,0"/>
        <StackPanel x:Name="SignBody" Visibility="Collapsed" Margin="0,4,0,0"/>
      </StackPanel>
    </Border>
    <WrapPanel x:Name="Dots" HorizontalAlignment="Center" MaxWidth="220" Margin="0,0,0,4"/>
    <Grid x:Name="PetGrid" HorizontalAlignment="Center">
      <Image x:Name="Pet" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" RenderTransformOrigin="0.5,0.5" Cursor="Hand">
        <Image.RenderTransform><TransformGroup><ScaleTransform ScaleX="1"/><RotateTransform Angle="0"/></TransformGroup></Image.RenderTransform>
      </Image>
      <Image x:Name="Front" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" IsHitTestVisible="False" VerticalAlignment="Bottom" HorizontalAlignment="Center"/>
      <TextBlock x:Name="Zzz" Visibility="Collapsed" FontFamily="Segoe UI" FontWeight="Bold" FontSize="15" Foreground="#6B8CC7"
                 HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,6,8,0"/>
    </Grid>
  </StackPanel>
  <Canvas x:Name="Bits" IsHitTestVisible="False"/>
  <Image x:Name="Ufo" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor"
         HorizontalAlignment="Center" VerticalAlignment="Bottom" IsHitTestVisible="False"/>
  </Grid>
</Window>
"@
$Window = [Windows.Markup.XamlReader]::Parse($Xaml)
$uiSign = $Window.FindName('Sign')
$uiSignTitle = $Window.FindName('SignTitle')
$uiSignText = $Window.FindName('SignText')
$uiSignHearts = $Window.FindName('SignHearts')
$uiSignBody = $Window.FindName('SignBody')
$uiDots = $Window.FindName('Dots')
$uiPet = $Window.FindName('Pet')
$uiZzz = $Window.FindName('Zzz')
$uiRoot = $Window.FindName('Root')
$uiPetGrid = $Window.FindName('PetGrid')
$uiUfo = $Window.FindName('Ufo')
$uiBeam = $Window.FindName('Beam')
$uiBits = $Window.FindName('Bits')
$uiShadow = $Window.FindName('Shadow')
$uiShadow.Width = 13 * $Scale
$uiShadow.Height = 1.5 * $Scale
$uiShadow.Margin = New-Object System.Windows.Thickness 0, 0, 0, ($Scale * 0.5)
$ShadowScale = $uiShadow.RenderTransform.Children[0]
$ShadowShift = $uiShadow.RenderTransform.Children[1]
$BitPx = [Math]::Max(2, $Scale)
$BitSprites = @{
    dust = New-Sprite @('S'); dust2 = New-Sprite @('W'); heart = New-Sprite @('H.H', 'HHH', '.H.'); star = New-Sprite @('.Y.', 'YYY', '.Y.')
    c1 = New-Sprite @('R'); c2 = New-Sprite @('Y'); c3 = New-Sprite @('Z'); c4 = New-Sprite @('V'); c5 = New-Sprite @('A'); drop = New-Sprite @('E', 'Z')
    pxT = New-Sprite @('T'); pxV = New-Sprite @('V'); pxJ = New-Sprite @('J'); pxE = New-Sprite @('E'); pxK = New-Sprite @('G'); note = New-Sprite @('.J', '.J', 'JJ')
    crumb = New-Sprite @('D'); smoke = New-Sprite @('.SS.', 'SSSS', '.SS.'); ring = New-Sprite @('.SS.', 'S..S', '.SS.')
    gas = New-Sprite @('.VV.', 'VVFV', '.VV.'); fly = New-Sprite @('K'); pxM = New-Sprite @('M'); flame = New-Sprite @('.R.', 'RQR', 'RYR'); stink = New-Sprite @('V.', '.V', 'V.')
}
$uiUfo.Source = New-Sprite $UfoRows
$uiUfo.Width = 18 * $Scale
$uiUfo.Height = 6 * $Scale
$PetScaleT = $uiPet.RenderTransform.Children[0]
$PetRotT = $uiPet.RenderTransform.Children[1]
$uiPetGrid.RenderTransform = New-Object System.Windows.Media.TranslateTransform
$SignShift = New-Object System.Windows.Media.TranslateTransform
$SignScale = New-Object System.Windows.Media.ScaleTransform 1, 1
$uiSign.RenderTransformOrigin = New-Object System.Windows.Point 0.5, 1
$uiSign.RenderTransform = New-Object System.Windows.Media.TransformGroup
$uiSign.RenderTransform.Children.Add($SignScale)
$uiSign.RenderTransform.Children.Add($SignShift)
$uiDots.RenderTransform = New-Object System.Windows.Media.TranslateTransform
$uiPet.Width = $SpriteW * $Scale
$uiPet.Height = $SpriteH * $Scale

$StateBrush = @{
    working = New-Brush '#D97757'; done = New-Brush '#3FA45B'; waiting = New-Brush '#E04848'
    question = New-Brush '#E8B020'; idle = New-Brush '#A39A93'
}
$AlertStyle = @{
    done = @{ Color = '#3FA45B' }; permission = @{ Color = '#E04848' }; question = @{ Color = '#E8B020' }; demo = @{ Color = '#D97757' }
}

function Get-Languages {
    $list = [ordered]@{}
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $Base 'lang') -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $name = $f.BaseName
        try { $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; if ($j._name) { $name = [string]$j._name } } catch { }
        $list[$f.BaseName] = $name
    }
    $list
}

function Import-Lang {
    $script:L = @{}
    foreach ($code in @('en', [string]$Config.language) | Select-Object -Unique) {
        $f = Join-Path $Base "lang\$code.json"
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $j = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($pr in $j.PSObject.Properties) { $script:L[$pr.Name] = [string]$pr.Value }
        } catch { Write-Log "lang $code`: $_" }
    }
    $script:StateLabel = @{}
    foreach ($k in 'working', 'done', 'waiting', 'question', 'idle') { $script:StateLabel[$k] = Tr "state.$k" }
    $uiSignHearts.ToolTip = Tr 'sign.mood'
}

function Tr([string]$Key) {
    $v = $script:L[$Key]
    if ($null -eq $v) { $v = $Key }
    if ($args.Count) { $v -f $args } else { $v }
}
Import-Lang
$StateIcon = @{ working = [string][char]0x22EF; done = [string][char]0x2713; waiting = '!'; question = '?'; idle = '' }

$Pet = @{
    X = 0.0; Y = 0.0; Dir = 1; Mode = 'idle'; Timer = 1.0; TargetX = 0.0; Offset = 0.0
    Hop = $null; Alert = $null; Queue = New-Object System.Collections.ArrayList
    AnimT = 0.0; BlinkT = 3.0; Frame = 'stand'; Hint = $false; Hover = $false
    HoldUntil = [DateTime]::MinValue; NextHoldRefresh = 0.0
    Layout = 'center'; Docked = $false; DockHidden = 0.0; LastChange = [DateTime]::Now
    Emote = ''; EmoteUntil = [DateTime]::MinValue; NextActivity = [DateTime]::Now.AddSeconds(20); Activity = ''; ActivityUntil = [DateTime]::MinValue; Move = ''; MoveStartX = 0.0
    Mood = ''; MoodUntil = [DateTime]::MinValue; Clicks = @(); DragDist = 0.0; VX = 0.0; VY = 0.0; Throw = $null; DragLast = $null
    Bob = 0.0; PendingClick = -1.0; SuppressUp = $false; HoverGrace = [DateTime]::MinValue; DragStart = $null; DragOrigin = $null; Dragging = $false
    LastActivity = [DateTime]::Now; NoSessionsSince = [DateTime]::Now; Dpi = 1.0
    React = ''; ReactStart = [DateTime]::MinValue; ReactUntil = [DateTime]::MinValue; Asleep = $false; MoodStart = [DateTime]::MinValue
    PuffUntil = [DateTime]::MinValue; NextNinja = [DateTime]::MinValue; Teleported = $false
    ActivityStart = [DateTime]::Now; ForceActivity = ''; NextRare = $null; Ufo = $null; NextStartle = [DateTime]::MinValue
    MouseLast = $null; MouseMoved = [DateTime]::Now; DoneDay = [DateTime]::MinValue; DoneCount = 0; DoneTimes = @()
    DndUntil = [DateTime]::MinValue; FullScreen = $false; KeyTimes = New-Object 'System.Collections.Generic.Queue[double]'; Typing = $false; TypingSince = 0.0
    Happy = 70.0; LastPetted = [DateTime]::Now; LastHappyGain = [DateTime]::MinValue; HappySaved = [DateTime]::MinValue
}
$Sessions = @{}
$Registry = @{}
$script:RegistrySupported = $false
$script:SeenStatus = New-Object 'System.Collections.Generic.HashSet[string]'
$script:DotsDirty = $true
$script:OrderSeq = 0
$script:ErrorCount = 0

$script:WaKey = ''
$script:WaAt = -10.0
$script:WaValue = $null
function Get-WorkArea([double]$X, [double]$Y) {
    $k = $Pet.Dpi
    $px = [int]($X * $k)
    $py = [int]($Y * $k)
    $key = "$px,$py,$k"
    $t = $Clock.Elapsed.TotalSeconds
    if ($key -eq $script:WaKey -and $t - $script:WaAt -lt 1) { return $script:WaValue.Clone() }
    $wa = [System.Windows.Forms.Screen]::FromPoint([System.Drawing.Point]::new($px, $py)).WorkingArea
    $script:WaKey = $key
    $script:WaAt = $t
    $script:WaValue = @{ Left = $wa.Left / $k; Top = $wa.Top / $k; Right = $wa.Right / $k; Bottom = $wa.Bottom / $k }
    $script:WaValue.Clone()
}

function Get-MousePosition {
    $p = [System.Windows.Forms.Cursor]::Position
    @{ X = $p.X / $Pet.Dpi; Y = $p.Y / $Pet.Dpi }
}

function Test-Hover { $Pet.Hover -or [DateTime]::Now -lt $Pet.HoverGrace }

function Set-Frame([string]$Name) {
    $look = Get-BoxLook $Name
    $key = $look -join '|'
    if ($Pet.Frame -ne $key) { $uiPet.Source = Build-Box $look[0] $look[1] $look[2]; $Pet.Frame = $key }
}

function Set-Facing([double]$Dx) {
    if ([Math]::Abs($Dx) -lt 0.5) { return }
    $dir = if ($Dx -lt 0) { -1 } else { 1 }
    if ($Pet.Dir -ne $dir) { $Pet.Dir = $dir }
}

$script:WinLeft = [double]::NaN
$script:WinTop = [double]::NaN
function Update-WindowPosition {
    $left = [Math]::Round($Pet.X - $WinW / 2)
    $top = [Math]::Round($Pet.Y - $WinH + $Scale - $Pet.Offset)
    if ($script:WinLeft -ne $left) { $Window.Left = $left; $script:WinLeft = $left }
    if ($script:WinTop -ne $top) { $Window.Top = $top; $script:WinTop = $top }
}

$script:OnScreenKey = ''
function Update-OnScreen {
    $key = "$($Pet.X)|$($Pet.Y)|$($Pet.Offset)|$($Pet.Mode)|$($Pet.Layout)|$($uiSign.Visibility)|$($uiSign.ActualWidth)|$($uiSign.ActualHeight)|$($uiDots.ActualWidth)|$($uiDots.ActualHeight)|$($uiRoot.ActualHeight)|$($uiPetGrid.ActualHeight)"
    if ($key -eq $script:OnScreenKey) { return }
    $script:OnScreenKey = $key
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $headroom = $Pet.Y - $Pet.Offset - $wa.Top
    $need = [Math]::Max(260, $uiSign.ActualHeight + $uiDots.ActualHeight + 40)
    $script:SignBelow = $headroom -lt $(if ($script:SignBelow) { $need + 40 } else { $need })
    $dotsBelow = $uiDots.ActualHeight -gt 0 -and ($Pet.Mode -in 'seat', 'hang', 'zip', 'bungee' -or $headroom -lt 120)
    $ddy = if ($dotsBelow) { [Math]::Round($uiPetGrid.ActualHeight + $uiDots.ActualHeight + 10) } else { 0.0 }
    if ($uiDots.RenderTransform.Y -ne $ddy) { $uiDots.RenderTransform.Y = $ddy }
    $side = $Pet.Layout -in 'left', 'right' -and -not $script:SignBelow -and -not $dotsBelow -and $uiSign.Visibility -eq 'Visible'
    $base = 0.0
    if ($side) {
        $dy = $uiDots.ActualHeight + 8
        $over = $uiRoot.ActualHeight - $dy - ($WinH - 6)
        if ($over -gt 0) { $dy += $over }
        $dy = [Math]::Round($dy)
        $base = [Math]::Min($uiSign.ActualWidth / 2 + $uiDots.ActualWidth / 2 + 8, $WinW / 2 - $uiSign.ActualWidth / 2 - 18) * $(if ($Pet.Layout -eq 'right') { -1 } else { 1 })
    } else {
        $dy = if ($script:SignBelow -and $uiSign.Visibility -eq 'Visible') { [Math]::Round($uiRoot.ActualHeight + 8 + $(if ($dotsBelow) { $uiDots.ActualHeight + 6 } else { 0 })) } else { 0.0 }
        $over = $uiRoot.ActualHeight - $WinH + 6
        if (-not $script:SignBelow -and $uiSign.Visibility -eq 'Visible' -and $over -gt 0) {
            $dy = [Math]::Round($over)
            $base = ($uiSign.ActualWidth / 2 + $SpriteW * $Scale / 2 + 8) * $(if ($Pet.X -gt ($wa.Left + $wa.Right) / 2) { -1 } else { 1 })
        }
    }
    $lim = [Math]::Max(0.0, $WinW / 2 - $uiSign.ActualWidth / 2 - 18)
    $base = [Math]::Max(-$lim, [Math]::Min($lim, $base))
    if ($SignShift.Y -ne $dy) { $SignShift.Y = $dy }
    foreach ($el in $uiSign, $uiDots) {
        if ($el.Visibility -ne 'Visible' -or $el.ActualWidth -le 0) { continue }
        $half = $el.ActualWidth / 2
        $dx = if ($el -eq $uiSign) { $base } else { 0.0 }
        if ($Pet.X + $dx - $half -lt $wa.Left + 6) { $dx = $wa.Left + 6 - ($Pet.X - $half) }
        if ($Pet.X + $half + $dx -gt $wa.Right - 6) { $dx = $wa.Right - 6 - ($Pet.X + $half) }
        $dx = [Math]::Round($dx)
        $tt = if ($el -eq $uiSign) { $SignShift } else { $el.RenderTransform }
        if ($tt.X -ne $dx) { $tt.X = $dx }
    }
}

function Limit-Text([string]$Text, [int]$Max = 240) {
    if ($Text.Length -le $Max) { return $Text }
    $Text.Substring(0, $Max).TrimEnd() + [char]0x2026
}

function Invoke-FocusSession([string]$Id) {
    $ses = $Sessions[$Id]
    if (-not $ses) { return }
    if ($ses.State -eq 'done') { Set-State $ses 'idle' }
    foreach ($hp in @($ses.HostPids)) {
        $proc = Get-Process -Id ([int]$hp) -ErrorAction SilentlyContinue
        if (-not $proc -or $proc.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $h = $proc.MainWindowHandle
        if ([ClaudePet.Native]::IsIconic($h)) { [void][ClaudePet.Native]::ShowWindow($h, 9) }
        [void][ClaudePet.Native]::SetForegroundWindow($h)
        break
    }
    Hide-Sign
    $Pet.Hint = $false
}

function Show-Sign([string]$Title, [string]$Text, [string]$Color) {
    $Text = Limit-Text $Text 260
    $uiSign.IsHitTestVisible = $true
    $uiSignTitle.Text = $Title
    $uiSignText.Text = $Text
    $uiSignText.Visibility = if ($Text) { 'Visible' } else { 'Collapsed' }
    $uiSignHearts.Visibility = 'Collapsed'
    $uiSignTitle.TextWrapping = 'NoWrap'
    $uiSignBody.Visibility = 'Collapsed'
    $uiSign.BorderBrush = New-Brush $Color
    if ($script:SignHiding) {
        $script:SignHiding = $false
        $uiSign.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    } elseif ($uiSign.Visibility -ne 'Visible') {
        $ease = New-Object System.Windows.Media.Animation.CubicEase
        $ease.EasingMode = 'EaseOut'
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [TimeSpan]::FromMilliseconds(110))
        $uiSign.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        $pop = New-Object System.Windows.Media.Animation.DoubleAnimation(0.92, 1, [TimeSpan]::FromMilliseconds(140))
        $pop.EasingFunction = $ease
        $SignScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $pop)
        $SignScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $pop)
    }
    $uiSign.Visibility = 'Visible'
}

$script:SignHiding = $false
function Hide-Sign {
    if ($uiSign.Visibility -ne 'Visible' -or $script:SignHiding) { return }
    if (-not $Config.effects) { $uiSign.Visibility = 'Collapsed'; return }
    $script:SignHiding = $true
    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(1, 0, [TimeSpan]::FromMilliseconds(120))
    $fade.Add_Completed({
        if (-not $script:SignHiding) { return }
        $script:SignHiding = $false
        $uiSign.Visibility = 'Collapsed'
        $uiSign.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    })
    $uiSign.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
}

$RepoRoots = @{}
function Get-RepoRoot([string]$Cwd) {
    if (-not $Cwd) { return '' }
    if ($RepoRoots.ContainsKey($Cwd)) { return $RepoRoots[$Cwd] }
    $root = $Cwd
    $dir = $Cwd
    while ($dir) {
        if (Test-Path -LiteralPath (Join-Path $dir '.git')) { $root = $dir; break }
        $dir = Split-Path -Path $dir -Parent
    }
    $RepoRoots[$Cwd] = $root
    $root
}

function Get-Leaf([string]$Cwd) { if ($Cwd) { Split-Path -Path (Get-RepoRoot $Cwd) -Leaf } else { '' } }

function Get-Branch([string]$Cwd) {
    try {
        $head = Join-Path (Get-RepoRoot $Cwd) '.git\HEAD'
        if ($Cwd -and (Test-Path -LiteralPath $head -PathType Leaf)) {
            $line = Get-Content -LiteralPath $head -TotalCount 1
            if ($line -match '^ref: refs/heads/(.+)$') { return $Matches[1] }
        }
    } catch { }
    ''
}

function Get-TranscriptTitle([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return '' }
    try {
        $hit = Select-String -LiteralPath $Path -Pattern '"type":"custom-title"' -SimpleMatch -Encoding UTF8 | Select-Object -Last 1
        if ($hit) { return [string]($hit.Line | ConvertFrom-Json).customTitle }
    } catch { }
    ''
}

function Resolve-Name($Ses) {
    $reg = $Registry[$Ses.Id]
    if ($reg -and $reg.name) { return [string]$reg.name }
    if ($Ses.EventTitle) { return $Ses.EventTitle }
    $title = Get-TranscriptTitle $Ses.Transcript
    if ($title) { return $title }
    $leaf = Get-Leaf $Ses.Cwd
    $branch = Get-Branch $Ses.Cwd
    if ($leaf -and $branch) { return "$leaf · $branch" }
    if ($leaf) { return $leaf }
    Tr 'session.default'
}

function Get-Session([string]$Id) {
    if (-not $Id) { return $null }
    $ses = $Sessions[$Id]
    if (-not $ses) {
        $ses = [pscustomobject]@{
            Id = $Id; Name = ''; EventTitle = ''; Cwd = ''; Transcript = ''; State = 'idle'; Detail = ''; HookSeen = $false; Background = $false; TurnStart = [DateTime]::MinValue; Muted = $false; NextNudge = [DateTime]::MinValue; Summary = ''; HostPids = @(); Dev = $null; LastTool = ''; CtxWarned = $false
            Changed = [DateTime]::Now; Seen = [DateTime]::Now; InRegistry = $false; Order = $script:OrderSeq
        }
        $script:OrderSeq += 1
        $Sessions[$Id] = $ses
        $script:DotsDirty = $true
    }
    $ses
}

function Set-State($Ses, [string]$State) {
    $Ses.Seen = [DateTime]::Now
    if ($Ses.State -ne $State) {
        if ($State -eq 'working' -and $Ses.State -notin 'waiting', 'question') { $Ses.TurnStart = [DateTime]::Now }
        if ($State -in 'done', 'idle' -and $Ses.State -eq 'working' -and $Pet.Scene -and $Pet.Scene.Act -eq 'laptop' -and $Pet.Scene.Cur -and $Pet.Scene.Cur.N -notin 'ok', 'close') {
            Set-SceneTail @('ok', 'close') @(2.4, 0.9)
        }
        $Ses.State = $State
        $Ses.Changed = [DateTime]::Now
        $Ses.NextNudge = [DateTime]::MinValue
        $Pet.LastChange = [DateTime]::Now
        $script:DotsDirty = $true
    }
}

function Test-RealSession($Ses) {
    if (-not $script:RegistrySupported) { return $true }
    if (-not $Ses.InRegistry) { Update-Registry }
    $Ses.InRegistry
}

function Remove-QueuedAlert([string]$Id) {
    for ($i = $Pet.Queue.Count - 1; $i -ge 0; $i--) { if ($Pet.Queue[$i].Id -eq $Id) { $Pet.Queue.RemoveAt($i) } }
}

function Add-Alert($Ses, [string]$Kind, [bool]$Nudge = $false) {
    if (-not (Test-RealSession $Ses) -or $Ses.Muted) { return }
    $Ses.Name = Resolve-Name $Ses
    Remove-QueuedAlert $Ses.Id
    $turn = if ($Ses.TurnStart -gt [DateTime]::MinValue) { ([DateTime]::Now - $Ses.TurnStart).TotalSeconds } else { 0 }
    if ($Pet.Alert -and $Pet.Alert.Id -eq $Ses.Id) {
        $Pet.Alert.Kind = $Kind
        $Pet.Alert.Detail = $Ses.Detail
        $Pet.Alert.Summary = $Ses.Summary
        $Pet.Alert.Turn = $turn
        $Pet.Alert.Nudge = $Nudge
        $Pet.Alert.Left = [double]$Config.alertSeconds
        if ($Pet.Mode -eq 'alert') { Show-AlertSign }
        return
    }
    [void]$Pet.Queue.Add(@{
        Id = $Ses.Id; Kind = $Kind; Name = $Ses.Name; Leaf = (Get-Leaf $Ses.Cwd); Detail = $Ses.Detail; Added = [DateTime]::Now
        Summary = $Ses.Summary; Turn = $turn; Nudge = $Nudge
    })
}

function Format-Duration([double]$Seconds) {
    if ($Seconds -lt 60) { return "$([int]$Seconds) s" }
    $m = [int][Math]::Floor($Seconds / 60)
    if ($m -lt 60) { return "$m min" }
    "$([int][Math]::Floor($m / 60)) h $($m % 60) min"
}

function Test-Dnd {
    [DateTime]::Now -lt $Pet.DndUntil -or $Pet.FullScreen
}

function Update-Nudges {
    $minutes = [double]$Config.nudgeMinutes
    if ($minutes -le 0 -or -not $Config.alertOnPermission) { return }
    $now = [DateTime]::Now
    foreach ($ses in @($Sessions.Values)) {
        if ($ses.State -notin 'waiting', 'question' -or $ses.Muted) { continue }
        if (($now - $ses.Changed).TotalMinutes -lt $minutes) { continue }
        if ($ses.NextNudge -gt [DateTime]::MinValue -and $now -lt $ses.NextNudge) { continue }
        $ses.NextNudge = $now.AddMinutes(15)
        Add-Alert $ses $(if ($ses.State -eq 'waiting') { 'permission' } else { 'question' }) $true
    }
}

function Add-DoneAlert($Ses) {
    $turn = ([DateTime]::Now - $Ses.TurnStart).TotalSeconds
    if ($turn -ge [double]$Config.minTurnSeconds) { Add-Alert $Ses 'done'; Register-Done }
}

function Get-NotificationKind($Ev) {
    switch ([string]$Ev.notification_type) {
        'permission_prompt' { return 'permission' }
        'elicitation_dialog' { return 'question' }
        'idle_prompt' { return $null }
        'auth_success' { return $null }
    }
    if ([string]$Ev.message -match 'permission') { return 'permission' }
    $null
}

function Get-PermissionDetail([string]$Message) {
    if ($Message -match 'permission to use (.+)$') { return (Tr 'sign.tool' $Matches[1]) }
    $Message
}

function Set-Waiting($Ses, [string]$Kind, [string]$Detail, [bool]$Fresh) {
    $Ses.Detail = $Detail
    Set-State $Ses $(if ($Kind -eq 'permission') { 'waiting' } else { 'question' })
    if ($Fresh -and $Config.alertOnPermission) { Add-Alert $Ses $Kind }
}

function Invoke-PetEvent($Ev, [bool]$Fresh) {
    $ses = Get-Session ([string]$Ev.session_id)
    if (-not $ses) { return }
    if ($Ev.cwd) { $ses.Cwd = [string]$Ev.cwd }
    if ($Ev.host_pids) { $ses.HostPids = @($Ev.host_pids) }
    if ($Ev.transcript_path) { $ses.Transcript = [string]$Ev.transcript_path }
    if ($Ev.session_title) { $ses.EventTitle = [string]$Ev.session_title }
    $ses.HookSeen = $true
    if ($Ev.dev) {
        $ses.Dev = $Ev.dev
        if ($Config.devMode) { $script:DotsDirty = $true; if ($Fresh) { Test-ContextWarning $ses } }
    }
    if ($Ev.tool_name -and $Ev.hook_event_name -eq 'PostToolUse') { $ses.LastTool = [string]$Ev.tool_name }
    if ($Fresh) { $Pet.LastActivity = [DateTime]::Now }
    switch ([string]$Ev.hook_event_name) {
        'SessionStart' { Set-State $ses 'idle' }
        'UserPromptSubmit' {
            $ses.Detail = ''
            $ses.Background = $false
            Set-State $ses 'working'
            Remove-QueuedAlert $ses.Id
            if ($Pet.Mode -eq 'alert' -and $Pet.Alert.Id -eq $ses.Id) { Stop-Alert $false }
        }
        'PreToolUse' {
            if ($Ev.tool_name -eq 'AskUserQuestion') { Set-Waiting $ses 'question' ([string]$Ev.question) $Fresh }
        }
        'PostToolUse' {
            if ($ses.State -in 'waiting', 'question') { $ses.Detail = ''; Set-State $ses 'working' }
        }
        'Stop' {
            $ses.Background = [int]$Ev.background -gt 0
            if ($Ev.question) {
                Set-Waiting $ses 'question' ([string]$Ev.question) $Fresh
            } elseif ($ses.Background) {
                $ses.Detail = Tr 'sign.background' ([int]$Ev.background)
                Set-State $ses 'working'
            } else {
                $ses.Detail = ''
                $ses.Summary = [string]$Ev.summary
                Set-State $ses 'done'
                if ($Fresh) { Add-DoneAlert $ses }
            }
        }
        'Notification' {
            $kind = Get-NotificationKind $Ev
            if ($kind -and $ses.State -ne 'question') {
                $detail = if ($kind -eq 'permission') { Get-PermissionDetail ([string]$Ev.message) } else { [string]$Ev.message }
                Set-Waiting $ses $kind $detail $Fresh
            }
        }
        'SessionEnd' {
            Remove-QueuedAlert $ses.Id
            $Sessions.Remove($ses.Id)
            $script:DotsDirty = $true
        }
    }
}

function Read-Events {
    $files = [System.IO.Directory]::GetFiles($EventsDir, '*.json')
    if (-not $files.Length) { return }
    [Array]::Sort($files, [StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $files) {
        $ev = $null
        $written = [System.IO.File]::GetLastWriteTime($path)
        try { $ev = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
        try { [System.IO.File]::Delete($path) } catch { continue }
        if (-not $ev) { continue }
        $fresh = ([DateTime]::Now - $written).TotalSeconds -lt 60
        if ($ev.hook_event_name -ne 'PostToolUse') { Write-Log "event $($ev.hook_event_name) $($ev.session_id) fresh=$fresh" }
        try { Invoke-PetEvent $ev $fresh } catch { Write-Log "event: $_ $($_.InvocationInfo.PositionMessage)" }
    }
}

$script:RegCache = @{}
function Update-Registry {
    $script:Registry = @{}
    if (-not [System.IO.Directory]::Exists($RegistryDir)) { return }
    $seen = @{}
    foreach ($f in ([System.IO.DirectoryInfo]$RegistryDir).GetFiles('*.json')) {
        $stamp = "$($f.LastWriteTimeUtc.Ticks)|$($f.Length)"
        $c = $script:RegCache[$f.FullName]
        if (-not $c -or $c.Stamp -ne $stamp) {
            try { $r = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { continue }
            $c = @{ Stamp = $stamp; R = $r }
            $script:RegCache[$f.FullName] = $c
        }
        $seen[$f.FullName] = $true
        $r = $c.R
        if (-not $r.sessionId -or -not $r.pid) { continue }
        $script:RegistrySupported = $true
        if (-not [ClaudePet.Native]::Alive([int]$r.pid)) { continue }
        if ($r.kind -and $r.kind -ne 'interactive') { continue }
        $script:Registry[[string]$r.sessionId] = $r
    }
    foreach ($k in @($script:RegCache.Keys)) { if (-not $seen.ContainsKey($k)) { $script:RegCache.Remove($k) } }
    $now = [DateTime]::Now
    foreach ($id in @($Registry.Keys)) {
        $r = $Registry[$id]
        $ses = Get-Session $id
        $ses.InRegistry = $true
        if ($r.name -and $ses.Name -ne [string]$r.name) { $ses.Name = [string]$r.name }
        if ($r.cwd -and -not $ses.Cwd) { $ses.Cwd = [string]$r.cwd }
        $age = ($now - $ses.Changed).TotalSeconds
        if ($r.status -and $r.status -notin 'busy', 'idle', 'shell' -and -not $script:SeenStatus.Contains([string]$r.status)) {
            [void]$script:SeenStatus.Add([string]$r.status)
            Write-Log "registry status '$($r.status)' for $id"
        }
        if ($r.status -eq 'busy' -and $ses.State -in 'idle', 'done' -and $age -gt 5) { Set-State $ses 'working' }
        if ($ses.Background -and $age -gt 7200) { $ses.Background = $false }
        if ($r.status -eq 'idle' -and $ses.State -eq 'working' -and $age -gt 8 -and -not $ses.Background) {
            if ($ses.HookSeen) { Set-State $ses 'idle' } else { Set-State $ses 'done'; Add-DoneAlert $ses }
        }
    }
    foreach ($ses in @($Sessions.Values)) {
        $gone = $ses.InRegistry -and -not $Registry.ContainsKey($ses.Id)
        $stray = $script:RegistrySupported -and -not $ses.InRegistry -and ($now - $ses.Seen).TotalMinutes -gt 10
        $stale = ($now - $ses.Seen).TotalHours -gt 24 -and -not $Registry.ContainsKey($ses.Id)
        if ($gone -or $stray -or $stale) {
            Remove-QueuedAlert $ses.Id
            $Sessions.Remove($ses.Id)
            $script:DotsDirty = $true
        }
    }
}

function Get-VisibleSessions {
    @($Sessions.Values | Where-Object { $_.InRegistry -or -not $script:RegistrySupported } | Sort-Object Order)
}

function Format-Tokens([double]$N) {
    if ($N -ge 1000000) { return ('{0:0.#}M' -f ($N / 1000000)) }
    if ($N -ge 1000) { return ('{0:0}k' -f ($N / 1000)) }
    [string][int]$N
}

function Get-ContextShare($Dev) {
    $ctx = [double]$Dev.ctx
    if ($Dev.pct) { return @{ Pct = [Math]::Min(100, [int]$Dev.pct); Window = $(if ($Dev.window) { [double]$Dev.window } else { $ctx }) } }
    $window = if ($ctx -gt 200000) { 1000000 } else { 200000 }
    @{ Pct = [Math]::Min(100, [int][Math]::Round($ctx * 100 / $window)); Window = $window }
}

function Get-ContextColor([int]$Pct) {
    if ($Pct -ge 80) { return '#E04848' }
    if ($Pct -ge 50) { return '#E8B020' }
    '#5BAA4A'
}

function Add-DevLine([string]$Text, [string]$Color) {
    $tb = New-SignText $Text 11 $Color
    $tb.TextWrapping = 'Wrap'
    $tb.MaxWidth = 260
    $tb.HorizontalAlignment = 'Left'
    [void]$uiSignBody.Children.Add($tb)
}

function Add-DevDetails($Ses) {
    $d = $Ses.Dev
    [void]$uiSignBody.Children.Add((New-SignRule))
    $share = Get-ContextShare $d
    Add-DevLine ('{0}  {1} %  ·  {2} / {3}' -f (Tr 'dev.context'), $share.Pct, (Format-Tokens $d.ctx), (Format-Tokens $share.Window)) '#6B5B4E'
    $track = New-Object System.Windows.Controls.Border
    $track.Width = 240
    $track.Height = 6
    $track.HorizontalAlignment = 'Left'
    $track.CornerRadius = New-Object System.Windows.CornerRadius 3
    $track.Background = New-Brush '#EADFD3'
    $track.Margin = New-Object System.Windows.Thickness 0, 3, 0, 4
    $fill = New-Object System.Windows.Controls.Border
    $fill.HorizontalAlignment = 'Left'
    $fill.Width = [Math]::Max(3, 240 * $share.Pct / 100)
    $fill.CornerRadius = New-Object System.Windows.CornerRadius 3
    $fill.Background = New-Brush (Get-ContextColor $share.Pct)
    $track.Child = $fill
    [void]$uiSignBody.Children.Add($track)
    Add-DevLine (Tr 'dev.tokens' (Format-Tokens $d.in) (Format-Tokens $d.out) (Format-Tokens $d.cache)) '#6B5B4E'
    $top = (@($d.tools) | ForEach-Object { '{0} {1}' -f $_[0], $_[1] }) -join ', '
    $tools = Tr 'dev.tools' ([int]$d.calls)
    if ($top) { $tools += " ($top)" }
    Add-DevLine $tools '#6B5B4E'
    if ($d.model) { Add-DevLine (Tr 'dev.model' ([string]$d.model)) '#A39A93' }
    if ($Ses.State -eq 'working' -and $Ses.TurnStart -gt [DateTime]::MinValue) {
        $mins = [int]([DateTime]::Now - $Ses.TurnStart).TotalMinutes
        $run = if ($mins -ge 60) { '{0} h {1} min' -f [Math]::Floor($mins / 60), ($mins % 60) } else { "$mins min" }
        Add-DevLine (Tr 'dev.turn' $run) '#A39A93'
    }
    if ($Ses.LastTool) { Add-DevLine (Tr 'dev.last' $Ses.LastTool) '#A39A93' }
}

function Test-ContextWarning($Ses) {
    $pct = (Get-ContextShare $Ses.Dev).Pct
    if ($pct -lt 80 -or $Ses.CtxWarned -or $Pet.Mode -eq 'alert') { return }
    $Ses.CtxWarned = $true
    if (-not $Ses.Name) { $Ses.Name = Resolve-Name $Ses }
    Show-Sign (Tr 'dev.ctxWarn') (Tr 'dev.ctxWarnText' $Ses.Name $pct) '#E04848'
    $Pet.Hint = $false
}

function Show-SessionHint([string]$Id) {
    $ses = $Sessions[$Id]
    if (-not $ses -or $Pet.Mode -eq 'alert') { return }
    if (-not $ses.Name) { $ses.Name = Resolve-Name $ses }
    $c = $StateBrush[$ses.State].Color
    Show-Sign $ses.Name '' $c.ToString()
    $uiSign.IsHitTestVisible = $false
    $uiSignTitle.TextWrapping = 'Wrap'
    $uiSignBody.Children.Clear()
    $row = New-Object System.Windows.Controls.WrapPanel
    [void]$row.Children.Add((New-SignChip $StateLabel[$ses.State] $c $true $StateIcon[$ses.State]))
    $leaf = Get-Leaf $ses.Cwd
    if ($leaf) { [void]$row.Children.Add((New-SignChip $leaf ([System.Windows.Media.Color]::FromRgb(0x8A, 0x7D, 0x73)) $false)) }
    if ($ses.Muted) { [void]$row.Children.Add((New-SignChip (Tr 'sign.muted') ([System.Windows.Media.Color]::FromRgb(0x8A, 0x7D, 0x73)) $false)) }
    [void]$uiSignBody.Children.Add($row)
    if ($ses.Detail -and $ses.State -in 'waiting', 'question') {
        $q = New-SignText ([string][char]0x201E + (Limit-Text $ses.Detail) + [char]0x201C) 12 '#6B5B4E'
        $q.TextWrapping = 'Wrap'
        $q.FontStyle = 'Italic'
        $q.Margin = New-Object System.Windows.Thickness 0, 6, 0, 0
        [void]$uiSignBody.Children.Add($q)
    }
    if ($Config.devMode -and $ses.Dev) { Add-DevDetails $ses }
    if ($ses.State -eq 'done' -and $Config.showHints) {
        [void]$uiSignBody.Children.Add((New-SignRule))
        [void]$uiSignBody.Children.Add((New-SignText (Tr 'sign.clickSeen') 11 '#A39A93'))
    }
    $uiSignBody.Visibility = 'Visible'
    $Pet.Hint = $true
}

function New-SignText([string]$Text, [double]$Size, [string]$Color) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontFamily = 'Segoe UI'
    $tb.FontSize = $Size
    $tb.Foreground = New-Brush $Color
    $tb.VerticalAlignment = 'Center'
    $tb
}

function New-SignChip([string]$Text, $Color, [bool]$Dot, [string]$Icon = '') {
    $chip = New-Object System.Windows.Controls.Border
    $chip.CornerRadius = New-Object System.Windows.CornerRadius 9
    $chip.Padding = New-Object System.Windows.Thickness 7, 1, 8, 2
    $chip.Margin = New-Object System.Windows.Thickness 0, 2, 6, 0
    $chip.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(0x2E, $Color.R, $Color.G, $Color.B))
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'
    if ($Icon) {
        $ic = New-SignText $Icon 11 $Color.ToString()
        $ic.FontWeight = 'Bold'
        $ic.Margin = New-Object System.Windows.Thickness 0, 0, 4, 0
        [void]$sp.Children.Add($ic)
    } elseif ($Dot) {
        $d = New-Object System.Windows.Shapes.Ellipse
        $d.Width = 7; $d.Height = 7; $d.VerticalAlignment = 'Center'
        $d.Fill = New-Object System.Windows.Media.SolidColorBrush $Color
        $d.Margin = New-Object System.Windows.Thickness 0, 1, 5, 0
        [void]$sp.Children.Add($d)
    }
    $tb = New-SignText $Text 11 $Color.ToString()
    $tb.FontWeight = 'SemiBold'
    [void]$sp.Children.Add($tb)
    $chip.Child = $sp
    $chip
}

function New-SignRule {
    $r = New-Object System.Windows.Shapes.Rectangle
    $r.Height = 1
    $r.Fill = New-Brush '#EADFD6'
    $r.Margin = New-Object System.Windows.Thickness 0, 5, 0, 4
    $r
}

function Show-Summary {
    if ($Pet.Mode -eq 'alert') { return }
    $all = Get-VisibleSessions
    $footer = if ($Pet.Mode -eq 'hold' -and $Config.showHints) { "`n" + (Tr 'sign.holdFooter') } else { '' }
    if ($all.Count -eq 0) {
        $text = if ($Config.showHints) { (Tr 'sign.noSessionsText') + $footer } else { '' }
        Show-Sign (Tr 'sign.noSessions') $text '#D97757'
        $Pet.Hint = $true
        return
    }
    $order = 'question', 'waiting', 'done', 'working', 'idle'
    $active = @($all | Where-Object State -ne 'idle' | Sort-Object { [array]::IndexOf($order, $_.State) }, Order | Select-Object -First 8)
    Show-Sign (Tr 'sign.sessions') '' '#D97757'
    $uiSignHearts.Text = Get-HappyHearts; $uiSignHearts.Visibility = 'Visible'
    $uiSignBody.Children.Clear()
    $counts = New-Object System.Windows.Controls.WrapPanel
    foreach ($st in $order) {
        $n = @($all | Where-Object State -eq $st).Count
        if (-not $n) { continue }
        $dot = New-Object System.Windows.Shapes.Ellipse
        $dot.Width = 8; $dot.Height = 8; $dot.Fill = $StateBrush[$st]; $dot.VerticalAlignment = 'Center'
        $dot.Margin = New-Object System.Windows.Thickness 0, 0, 4, 0
        $tb = New-SignText "$n $($StateLabel[$st])" 12 '#6B5B4E'
        $tb.Margin = New-Object System.Windows.Thickness 0, 0, 10, 0
        [void]$counts.Children.Add($dot)
        [void]$counts.Children.Add($tb)
    }
    [void]$uiSignBody.Children.Add($counts)
    if ($active.Count) {
        [void]$uiSignBody.Children.Add((New-SignRule))
        foreach ($ses in $active) {
            if (-not $ses.Name) { $ses.Name = Resolve-Name $ses }
            $c = $StateBrush[$ses.State].Color
            $row = New-Object System.Windows.Controls.DockPanel
            $row.Margin = New-Object System.Windows.Thickness 0, 2, 0, 2
            $row.Background = [System.Windows.Media.Brushes]::Transparent
            $row.Tag = $ses.Id
            $row.Add_MouseLeftButtonUp({ param($sender, $e) $e.Handled = $true; Invoke-FocusSession ([string]$sender.Tag) })
            if ($ses.Muted) { $row.Opacity = 0.5 }
            $dot = New-Object System.Windows.Shapes.Ellipse
            $dot.Width = 9; $dot.Height = 9; $dot.Fill = $StateBrush[$ses.State]; $dot.VerticalAlignment = 'Center'
            $dot.Margin = New-Object System.Windows.Thickness 0, 0, 7, 0
            [System.Windows.Controls.DockPanel]::SetDock($dot, 'Left')
            $chip = New-SignChip $StateLabel[$ses.State] $c $false $StateIcon[$ses.State]
            $chip.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
            $chip.VerticalAlignment = 'Center'
            [System.Windows.Controls.DockPanel]::SetDock($chip, 'Right')
            $name = New-SignText $ses.Name 12 '#2B2118'
            $name.TextTrimming = 'CharacterEllipsis'
            $name.MaxWidth = 190
            $name.ToolTip = $ses.Name
            [void]$row.Children.Add($dot)
            [void]$row.Children.Add($chip)
            [void]$row.Children.Add($name)
            [void]$uiSignBody.Children.Add($row)
        }
    }
    $hints = @()
    if ($Config.showHints) {
        if (@($active | Where-Object State -eq 'done').Count) { $hints += Tr 'sign.hintSeen' }
        if ($footer) { $hints += Tr 'sign.hintHold' }
    }
    if ($hints.Count) {
        [void]$uiSignBody.Children.Add((New-SignRule))
        [void]$uiSignBody.Children.Add((New-SignText ($hints -join "`n") 11 '#A39A93'))
    }
    $uiSignBody.Visibility = 'Visible'
    $Pet.Hint = $true
}

function Hide-Hint {
    if ($Pet.Hint -and $Pet.Mode -notin 'alert', 'hold') { Hide-Sign }
    if ($Pet.Mode -eq 'hold') { Show-Summary; return }
    $Pet.Hint = $false
}

function Show-DotMenu([string]$Id) {
    $ses = $Sessions[$Id]
    if (-not $ses) { return }
    $menu = New-Object System.Windows.Controls.ContextMenu
    $item = New-MenuItem (Tr 'menu.mute') {
        $s = $Sessions[[string]$this.Tag]
        if ($s) { $s.Muted = -not $s.Muted; if ($s.Muted) { Remove-QueuedAlert $s.Id }; $script:DotsDirty = $true }
    } ([bool]$ses.Muted)
    $item.Tag = $Id
    if (-not $ses.Name) { $ses.Name = Resolve-Name $ses }
    [void]$menu.Items.Add((New-MenuTitle $ses.Name))
    [void]$menu.Items.Add((New-MenuSeparator))
    [void]$menu.Items.Add($item)
    Set-MenuLook $menu
    $menu.IsOpen = $true
    $script:OpenMenu = $menu
    $script:MenuOpenedAt = $Clock.Elapsed.TotalSeconds
}

function Update-Dots {
    $uiDots.Children.Clear()
    $visible = Get-VisibleSessions
    $repos = [string[]]@($visible | ForEach-Object { Get-Leaf $_.Cwd } | Where-Object { $_ } | Sort-Object -Unique)
    $group = $Config.repoColors -and $repos.Count -ge 2
    if ($group) { $visible = @($visible | Sort-Object { [array]::IndexOf($repos, (Get-Leaf $_.Cwd)) }, Order) }
    $keys = @($visible | ForEach-Object { Get-Leaf $_.Cwd })
    for ($k = 0; $k -lt $visible.Count; $k++) {
        $ses = $visible[$k]
        $dot = New-Object System.Windows.Shapes.Ellipse
        $size = if ($ses.State -eq 'idle') { 11 } else { 14 }
        $dot.Width = $size
        $dot.Height = $size
        $dot.Fill = $StateBrush[$ses.State]
        $dot.Stroke = [System.Windows.Media.Brushes]::White
        $dot.StrokeThickness = 1.5
        if ($Config.devMode -and $ses.Dev) { $dot.Stroke = New-Brush (Get-ContextColor (Get-ContextShare $ses.Dev).Pct); $dot.StrokeThickness = 2.5 }
        $dot.HorizontalAlignment = 'Center'
        $dot.VerticalAlignment = 'Center'
        $cell = New-Object System.Windows.Controls.Border
        $cell.Child = $dot
        $vert = $uiDots.Orientation -eq 'Vertical'
        if ($vert) { $cell.Width = 20; $cell.HorizontalAlignment = 'Center' } else { $cell.Height = 20; $cell.VerticalAlignment = 'Center' }
        $cell.Background = [System.Windows.Media.Brushes]::Transparent
        $first = $true; $last = $true
        if ($group) {
            $first = $k -eq 0 -or $keys[$k - 1] -ne $keys[$k]
            $last = $k -eq $visible.Count - 1 -or $keys[$k + 1] -ne $keys[$k]
            $cell.Background = New-Brush '#38000000'
        }
        $a = if ($first) { 10 } else { 0 }; $b = if ($last) { 10 } else { 0 }
        $pa = if ($group -and $first) { 4 } else { 2 }; $pb = if ($group -and $last) { 4 } else { 2 }
        $gap = if ($group -and $last) { 6 } else { 0 }
        if ($group) { $cell.CornerRadius = if ($vert) { New-Object System.Windows.CornerRadius $a, $a, $b, $b } else { New-Object System.Windows.CornerRadius $a, $b, $b, $a } }
        if ($vert) {
            $cell.Padding = New-Object System.Windows.Thickness 0, $pa, 0, $pb
            $cell.Margin = New-Object System.Windows.Thickness 2, 0, 2, $gap
        } else {
            $cell.Padding = New-Object System.Windows.Thickness $pa, 0, $pb, 0
            $cell.Margin = New-Object System.Windows.Thickness 0, 2, $gap, 2
        }
        $cell.Cursor = [System.Windows.Input.Cursors]::Hand
        $cell.Tag = $ses.Id
        $dot = $cell
        $dot.Add_MouseEnter({ param($sender, $e) Show-SessionHint ([string]$sender.Tag) })
        $dot.Add_MouseLeave({ Hide-Hint })
        $dot.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; Hide-Hint; Show-DotMenu ([string]$sender.Tag) })
        $dot.Add_MouseLeftButtonUp({
            param($sender, $e)
            Invoke-FocusSession ([string]$sender.Tag)
        })
        [void]$uiDots.Children.Add($dot)
    }
    $script:DotsDirty = $false
}

function Update-DotPulse {
    $work = 0.55 + 0.45 * [Math]::Sin($Pet.AnimT * 4)
    $wait = if ([Math]::Sin($Pet.AnimT * 7) -gt 0) { 1.0 } else { 0.35 }
    foreach ($dot in $uiDots.Children) {
        $ses = $Sessions[[string]$dot.Tag]
        if (-not $ses) { continue }
        $el = if ($dot.Child) { $dot.Child } else { $dot }
        $st = $ses.State
        $o = if ($ses.Muted) { 0.3 } elseif ($st -eq 'working') { $work } elseif ($st -eq 'waiting' -or $st -eq 'question') { $wait } else { 1.0 }
        if ($el.Opacity -ne $o) { $el.Opacity = $o }
    }
}

function Invoke-Sound {
    if (-not $Config.sound) { return }
    try {
        $wav = Join-Path $env:WINDIR 'Media\Windows Notify System Generic.wav'
        if (Test-Path -LiteralPath $wav) { (New-Object System.Media.SoundPlayer $wav).Play() }
        else { [System.Media.SystemSounds]::Asterisk.Play() }
    } catch { }
}

function Start-Hop([double]$ToX, [double]$ToY, [string]$Then, [double]$Height = -1) {
    $dist = [Math]::Sqrt([Math]::Pow($ToX - $Pet.X, 2) + [Math]::Pow($ToY - $Pet.Y, 2))
    if ($Height -lt 0) { $Height = [Math]::Min(140, 30 + $dist * 0.15) }
    $Pet.Hop = @{
        FromX = $Pet.X; FromY = $Pet.Y; ToX = $ToX; ToY = $ToY; P = 0.0; Height = $Height; Then = $Then; Fly = ($dist -gt 120)
        Dur = [Math]::Max(0.35, [Math]::Min(1.3, $dist / 900))
    }
    Set-Facing ($ToX - $Pet.X)
}

function Start-Arrive([double]$ToX, [double]$ToY, [string]$Then) {
    Start-Hop $ToX $ToY $Then
    $h = $Pet.Hop
    $dist = [Math]::Sqrt([Math]::Pow($ToX - $Pet.X, 2) + [Math]::Pow($ToY - $Pet.Y, 2))
    $r = switch ($script:ArriveForce) { 'warp' { 0 } 'jet' { 20 } 'fly' { 50 } default { Get-Random -Maximum 100 } }
    $script:ArriveForce = ''
    if ($r -lt 8) {
        $h.Warp = @('ninja', 'teleport')[(Get-Random -Maximum 2)]
        $h.Dur = 2.0
        $h.Height = 0.0
    } elseif ($r -lt 30) {
        $h.Jet = $true
        $h.Dur = [Math]::Max(1.4, [Math]::Min(3.0, $dist / 320))
        $h.Height = 25.0
    } else {
        $h.Fly = $true
        $h.Dur = [Math]::Max(1.2, [Math]::Min(2.6, $dist / 420))
        $h.Height = [Math]::Min(120.0, 40 + $dist * 0.1)
    }
}

function Step-Hop([double]$Dt) {
    $h = $Pet.Hop
    $h.P = [Math]::Min(1.0, $h.P + $Dt / $h.Dur)
    $e = if ($h.Warp) { if ($h.P -lt 0.5) { 0.0 } else { 1.0 } }
        elseif ($h.Jet) { (1 - [Math]::Cos([Math]::PI * $h.P)) / 2 }
        else { 1 - [Math]::Pow(1 - $h.P, 2) }
    if ($h.Jet) { Set-Facing ($h.ToX - $h.FromX) }
    $Pet.X = $h.FromX + ($h.ToX - $h.FromX) * $e
    $Pet.Y = $h.FromY + ($h.ToY - $h.FromY) * $e
    $Pet.Offset = $h.Height * [Math]::Sin([Math]::PI * $h.P)
    Set-Frame $(if ($h.P -lt 0.5) { 'happy' } else { 'walkA' })
    if ($h.P -ge 1.0) {
        $Pet.Hop = $null
        $Pet.Offset = 0.0
        $Pet.Mode = $h.Then
        if (-not $h.Warp -and $h.Height -ge 20) {
            Start-Squash $(if ($h.Height -ge 60) { 0.26 } else { 0.16 }) 0.24
            if (Test-OnFloor) { Add-Burst 'dust' $Pet.X $Pet.Y }
        }
        if ($h.Then -eq 'alert') { Show-AlertSign }
        if ($h.Then -eq 'idle') { $Pet.Timer = 1.5 }
        if ($h.Then -eq 'dock') { Step-Dock }
        if ($h.Then -eq 'summon') { Start-Hold }
        if ($h.Then -eq 'perch' -and -not $Pet.Perch) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'seat' -and -not $Pet.Seat) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'ledge' -and -not $Pet.Ledge) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'climb' -and -not $Pet.Climb) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'bridge' -and -not $Pet.Bridge) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'zip' -and -not $Pet.Zip) { $Pet.Mode = 'return' }
        if ($h.Then -eq 'bungee' -and -not $Pet.Bungee) { $Pet.Mode = 'return' }
    }
}

function Get-AlertTarget {
    $m = Get-MousePosition
    $wa = Get-WorkArea $m.X $m.Y
    $minX = $wa.Left + 160
    $maxX = $wa.Right - 160
    if ($Config.alertPosition -eq 'corner') { return @{ X = $maxX; Y = $wa.Bottom } }
    $x = [Math]::Min($maxX, [Math]::Max($minX, $m.X + 75))
    $y = [Math]::Min($wa.Bottom, [Math]::Max($wa.Top + $WinH - $Scale, $m.Y + 95))
    @{ X = $x; Y = $y }
}

function Show-AlertSign {
    $a = $Pet.Alert
    if (-not $a) { return }
    if ($a.Kind -eq 'done' -and -not $a.Burst) {
        $a.Burst = $true
        Add-Burst 'confetti' $Pet.X ($Pet.Y - 9 * $Scale)
        if ($a.Extra.Count -gt 0) {
            Add-Burst 'confetti' ($Pet.X - 9 * $Scale) ($Pet.Y - 12 * $Scale)
            Add-Burst 'confetti' ($Pet.X + 9 * $Scale) ($Pet.Y - 12 * $Scale)
            Add-Burst 'stars' $Pet.X ($Pet.Y - 14 * $Scale)
            Start-Squash 0.22 0.3
        }
    }
    $style = $AlertStyle[$a.Kind]
    if ($a.Extra.Count -gt 0) {
        $names = @($a.Name) + @($a.Extra | ForEach-Object { $_.Name })
        Show-Sign (Tr 'sign.doneMany' $names.Count) (($names | ForEach-Object { "• $_" }) -join "`n") $style.Color
        $Pet.Hint = $false
        return
    }
    $label = if ($Config.showHints) { Tr "alert.$($a.Kind)" } else { $StateLabel[$(if ($a.Kind -eq 'permission') { 'waiting' } elseif ($a.Kind -eq 'demo') { 'working' } else { $a.Kind })] }
    if ($a.Nudge) { $label = Tr 'sign.nudge' (Format-Duration (([DateTime]::Now - $Sessions[$a.Id].Changed).TotalSeconds)) }
    $text = if ($a.Leaf -and $a.Name -notlike "*$($a.Leaf)*") { "$($a.Leaf) · $label" } else { $label }
    if ($a.Kind -eq 'done' -and $Config.showDoneSummary) {
        if ($a.Turn -gt 0) { $text += ' · ' + (Tr 'sign.ran' (Format-Duration $a.Turn)) }
        if ($a.Summary) { $text += "`n" + $a.Summary }
    }
    if ($a.Detail -and $a.Kind -ne 'done') { $text += "`n" + [char]0x201E + $a.Detail + [char]0x201C }
    Show-Sign $a.Name $text $style.Color
    $Pet.Hint = $false
}

function Test-RunsToMouse([string]$Kind) {
    switch ([string]$Config.runTo) {
        'all' { return $true }
        'never' { return $false }
        default { return $Kind -ne 'done' }
    }
}

function Start-Alert {
    $fromHang = $Pet.Mode -in 'hang', 'perch', 'seat', 'ledge', 'climb', 'bridge', 'zip', 'bungee', 'chute', 'throw'
    Clear-Climb
    $index = 0
    for ($i = 0; $i -lt $Pet.Queue.Count; $i++) { if ($Pet.Queue[$i].Kind -ne 'done') { $index = $i; break } }
    $item = $Pet.Queue[$index]
    if ($item.Kind -eq 'done' -and ([DateTime]::Now - $item.Added).TotalSeconds -lt 1.5) { return $false }
    $Pet.Queue.RemoveAt($index)
    $item.Extra = @()
    if ($item.Kind -eq 'done') {
        $item.Extra = @($Pet.Queue | Where-Object { $_.Kind -eq 'done' })
        foreach ($x in $item.Extra) { $Pet.Queue.Remove($x) }
        $now = [DateTime]::Now
        if (-not $Pet.DoneLog) { $Pet.DoneLog = New-Object System.Collections.ArrayList }
        for ($i = 0; $i -le $item.Extra.Count; $i++) { [void]$Pet.DoneLog.Add($now) }
        while ($Pet.DoneLog.Count -and ($now - $Pet.DoneLog[0]).TotalMinutes -gt 5) { $Pet.DoneLog.RemoveAt(0) }
        if ($Pet.DoneLog.Count -ge 3 -and ($now - $script:LastFireworks).TotalMinutes -gt 10) {
            $script:LastFireworks = $now
            $Pet.DoneLog.Clear()
            Start-Sky 'fireworks'
        }
    }
    $travel = Test-RunsToMouse $item.Kind
    $item.ResumeDock = ($Pet.Mode -eq 'dock' -and -not $travel)
    $item.Left = [double]$Config.alertSeconds
    $Pet.Alert = $item
    $Pet.LastChange = [DateTime]::Now
    $uiZzz.Visibility = 'Collapsed'
    Hide-Sign
    Invoke-Sound
    if (-not $travel -and $fromHang) {
        $Pet.Mode = 'travel'
        Start-Hop $Pet.X (Get-WorkArea $Pet.X ($Pet.Y - 10)).Bottom 'alert' 10
        return $true
    }
    if (-not $travel) {
        $Pet.Hop = $null
        $Pet.Mode = 'alert'
        Show-AlertSign
        return $true
    }
    Set-Layout 'center'
    $t = Get-AlertTarget
    if ([Math]::Abs($t.X - $Pet.X) + [Math]::Abs($t.Y - $Pet.Y) -lt 20) {
        $Pet.Mode = 'alert'
        Show-AlertSign
    } else {
        $Pet.Mode = 'travel'
        Start-Hop $t.X $t.Y 'alert'
    }
    $true
}

function Stop-Alert([bool]$Acknowledged) {
    $a = $Pet.Alert
    if ($Acknowledged -and $a) {
        foreach ($id in @($a.Id) + @($a.Extra | ForEach-Object { $_.Id })) {
            $ses = $Sessions[$id]
            if ($ses -and $ses.State -eq 'done') { Set-State $ses 'idle' }
        }
    }
    $Pet.Alert = $null
    $Pet.Offset = 0.0
    Hide-Sign
    $Pet.Mode = if ($a -and $a.ResumeDock) { 'dock' } else { 'return' }
}

function Step-Alert([double]$Dt) {
    $a = $Pet.Alert
    $a.Left -= $Dt
    if ($a.Kind -eq 'question' -and $Pet.Layout -eq 'center') { Set-Facing 1 }
    Set-Frame $(if ($a.Kind -eq 'done') { 'happy' } else { 'stand' })
    $elapsed = [double]$Config.alertSeconds - $a.Left
    $amp = if ($a.Nudge -and $elapsed -lt 4) { 22 } elseif ($elapsed -lt 1.6) { 14 } else { 4 }
    $speed = if ($a.Nudge -and $elapsed -lt 4) { 13 } elseif ($elapsed -lt 1.6) { 9 } else { 4 }
    if ($a.Nudge -and $elapsed -lt 4) { Set-Facing $(if ([Math]::Sin($Pet.AnimT * 10) -gt 0) { 1 } else { -1 }) }
    $Pet.Offset = 0.0; $Pet.Bob = $amp * [Math]::Abs([Math]::Sin($Pet.AnimT * $speed))
    if ($a.Left -le 0) { Stop-Alert $false }
}

function Test-ShouldSleep {
    foreach ($ses in $Sessions.Values) { if ($ses.State -in 'working', 'waiting', 'question') { return $false } }
    $h = [DateTime]::Now.Hour
    ([DateTime]::Now - $Pet.LastActivity).TotalSeconds -gt $(if ($h -ge 21 -or $h -lt 6) { 30 } else { 60 })
}

function Step-Wander([double]$Dt, $Wa) {
    $Pet.Y = $Wa.Bottom
    if (Test-ShouldSleep) {
        if (-not $Pet.Asleep) { $Pet.Asleep = $true; $Pet.Mode = 'idle'; $Pet.Move = ''; Start-React 'yawn' 2.6 }
        Set-Frame 'blink'
        $uiZzz.Visibility = 'Visible'
        $uiZzz.Text = @('z', 'z z', 'z z Z')[[int]($Pet.AnimT / 0.7) % 3]
        $Pet.Offset = 0.0
        return
    }
    $uiZzz.Visibility = 'Collapsed'
    if ($Pet.Asleep) { $Pet.Asleep = $false; Start-React 'yawn' 1.5 }
    if ($Pet.Mode -eq 'walk') {
        $fetching = $script:Fetch -and ($script:Fetch.Want -or $script:Fetch.Phase -eq 'carry')
        $paused = (Test-Hover) -and -not $fetching
        if (-not $paused) {
            $dx = $Pet.TargetX - $Pet.X
            $mult = switch ($Pet.Move) {
                'skate' { 3.5 } 'jet' { 4 } 'sprint' { 3 } 'hop' { 1.8 } 'sneak' { 0.5 } 'scooter' { 2.8 } 'bike' { 3.6 } 'rollers' { 2.4 }
                'pogo' { 1.6 } 'rc' { 3.2 } 'roll' { 1.6 } 'crawl' { 0.4 } 'float' { 1.1 } default { 1 }
            }
            if ((Get-HappyLevel) -eq 'sad') { $mult *= 0.75 }
            if ($fetching -and $Pet.Move -eq 'sprint') { $mult = 6 }
            $stepX = [double]$Config.walkSpeed * $Dt * $mult
            if ([Math]::Abs($dx) -le $stepX) {
                $Pet.X = $Pet.TargetX
                $Pet.Mode = 'idle'
                $Pet.Move = ''
                $Pet.Timer = 3 + (Get-Random -Maximum 70) / 10
            } else {
                $Pet.X += [Math]::Sign($dx) * $stepX
                Set-Facing $dx
            }
        }
        $period = switch ($Pet.Move) { 'sprint' { 0.1 } 'sneak' { 0.4 } default { 0.22 } }
        $odd = [int]([Math]::Floor($Pet.AnimT / $period)) % 2
        if ($paused) { $odd = 0 }
        Set-Frame $(if ($paused) { 'stand' } elseif ($odd) { 'walkA' } else { 'walkB' })
        $Pet.Offset = 0.0
        $Pet.Bob = switch ($Pet.Move) {
            'jet' {
                $ramp = [Math]::Min(1.0, [Math]::Min([Math]::Abs($Pet.X - $Pet.MoveStartX) / 40, [Math]::Abs($Pet.TargetX - $Pet.X) / 50))
                $ramp * 7 * $Scale + [Math]::Sin($Pet.AnimT * 6) * $Scale / 2 * $ramp
            }
            'hop' { if ($paused) { 0.0 } else { [Math]::Abs([Math]::Sin($Pet.AnimT * 7)) * 4 * $Scale } }
            'pogo' { if ($paused) { 0.0 } else { [Math]::Abs([Math]::Sin($Pet.AnimT * 6)) * 7 * $Scale } }
            'roll' { if ($paused) { 0.0 } else { [Math]::Abs([Math]::Sin($Pet.AnimT * 5.8)) * 3 * $Scale } }
            'crawl' { -3.0 * $Scale }
            'float' {
                $ramp = [Math]::Min(1.0, [Math]::Min([Math]::Abs($Pet.X - $Pet.MoveStartX) / 40, [Math]::Abs($Pet.TargetX - $Pet.X) / 60))
                $ramp * 12 * $Scale + [Math]::Sin($Pet.AnimT * 2.5) * $Scale * $ramp
            }
            { $_ -in 'skate', 'sneak', 'scooter', 'bike', 'rollers', 'rc' } { 0.0 }
            default { if ($odd) { [double]$Scale / 2 } else { 0.0 } }
        }
        return
    }
    $Pet.Offset = 0.0
    if (-not (Test-Hover)) { $Pet.Timer -= $Dt }
    $Pet.BlinkT -= $Dt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    if ($Pet.Activity -and [DateTime]::Now -ge $Pet.ActivityUntil) { $Pet.Activity = '' }
    if (-not $Pet.Activity -and [DateTime]::Now -ge $Pet.NextActivity -and -not (Test-Hover)) { Start-Activity }
    Set-Frame $(if ($Pet.BlinkT -lt 0.15) { 'blink' } else { 'stand' })
    if (($Pet.Activity -eq 'music' -or (-not $Pet.Activity -and (Test-AnyWorking)))) {
        $Pet.Bob = if ([Math]::Sin($Pet.AnimT * 7) -gt 0) { [double]$Scale } else { 0.0 }
    }
    if ($Pet.Activity -eq 'dance') { Set-Facing $(if ([int]([Math]::Floor($Pet.AnimT / 0.9)) % 2) { -1 } else { 1 }) }
    if ($Pet.Activity -eq 'ghost') { $Pet.Bob = (1 + [Math]::Sin($Pet.AnimT * 2.5)) * 2 * $Scale }
    if ($Pet.Activity -eq 'finger') { Set-Facing ((Get-MousePosition).X - $Pet.X) }
    if ($Pet.Activity -eq 'coke' -and (Get-ActivityProgress) -ge 0.42) { $Pet.Bob = (Get-Random -Maximum 2) * $Scale / 2 }
    Step-ActivityMotion $Wa
    if ($Pet.React -and [DateTime]::Now -lt $Pet.ReactUntil) { return }
    if ($Pet.Activity) { return }
    if ($Pet.Timer -le 0) {
        $Pet.Timer = 1.0
        if ($Pet.Visit -and [DateTime]::Now -gt $Pet.Visit.Until) {
            $x = $Pet.Visit.X
            $Pet.Visit = $null
            $Pet.Mode = 'travel'
            Start-Arrive $x (Get-WorkArea $x ($Wa.Bottom - 50)).Bottom 'idle'
            return
        }
        if ((Test-FetchGift)) { return }
        if ((Test-StartRandomRare)) { return }
        if ((Test-StartRest)) { return }
        if ((Test-StartPerch $Wa)) { return }
        if ((Test-StartLedge)) { return }
        if ((Test-StartPeek)) { return }
        $r = Get-Random -Maximum 100
        if ($r -lt 2) { Start-React 'sneeze' 1.8; $Pet.Timer = 2.5; return }
        if ($r -lt 3) { Start-React 'hiccup' 6; $Pet.Timer = 6.5; return }
        if ($r -lt 9 -and (Get-HappyLevel) -eq 'sad') { Start-React 'sigh' 2.5; $Pet.Timer = 3; return }
        $lo = $Wa.Left + 40
        $hi = $Wa.Right - 40
        $target = $Pet.X + ((Get-Random -Minimum 120 -Maximum 520) * $(if ((Get-Random -Maximum 2) -eq 0) { -1 } else { 1 }))
        if ($target -lt $lo -or $target -gt $hi) { $target = $Pet.X - ($target - $Pet.X) }
        $Pet.TargetX = [Math]::Min($hi, [Math]::Max($lo, $target))
        $Pet.Move = Select-Move ([Math]::Abs($Pet.TargetX - $Pet.X))
        $Pet.MoveStartX = $Pet.X
        $Pet.Mode = 'walk'
    }
}

function Step-ActivityMotion($Wa) {
    $now = [DateTime]::Now
    switch ($Pet.Activity) {
        'ninja' {
            if ($now -ge $Pet.NextNinja) {
                $Pet.NextNinja = $now.AddSeconds(3.5)
                $Pet.PuffUntil = $now.AddSeconds(0.6)
                $Pet.X = $Wa.Left + 120 + (Get-Random -Maximum ([int][Math]::Max(1, $Wa.Right - $Wa.Left - 240)))
            }
        }
        'teleport' {
            if (-not $Pet.Teleported -and (Get-ActivityProgress) -ge 0.45) {
                $Pet.Teleported = $true
                $Pet.X = $Wa.Left + 120 + (Get-Random -Maximum ([int][Math]::Max(1, $Wa.Right - $Wa.Left - 240)))
            }
        }
        'robot' { Set-Facing $(if ([int]([Math]::Floor($Pet.AnimT / 1.2)) % 2) { 1 } else { -1 }); $Pet.Bob = if (($Pet.AnimT % 0.6) -lt 0.1) { [double]$Scale } else { 0.0 } }
        'meditate' { $Pet.Bob = 3 * $Scale + [Math]::Sin($Pet.AnimT * 2) * $Scale }
        'jumprope' { $Pet.Bob = if ([int]([Math]::Floor($Pet.AnimT / 0.35)) % 2) { 0.0 } else { 2.0 * $Scale } }
        'cold' { $Pet.Bob = if (($Pet.AnimT % 0.16) -lt 0.08) { $Scale / 2.0 } else { 0.0 } }
    }
    if ($Pet.React -and $now -lt $Pet.ReactUntil) {
        $rt = Get-ReactT
        switch ($Pet.React) {
            'hiccup' { if (($rt % 1.2) -lt 0.25) { $Pet.Bob = 3.0 * $Scale } }
            'startle' { $Pet.Bob = [Math]::Max(0.0, [Math]::Sin([Math]::Min(1.0, $rt / 0.5) * [Math]::PI)) * 6 * $Scale }
            'sneeze' { if ($rt -gt 0.9 -and $rt -lt 1.1) { $Pet.Bob = 2.0 * $Scale } }
            'highfive' { $Pet.Bob = [Math]::Abs([Math]::Sin($rt * 8)) * 3 * $Scale }
            'splat' { if ($rt -gt 1.3 -and $rt -lt 1.9) { Set-Facing $(if ([int]([Math]::Floor($rt / 0.08)) % 2) { 1 } else { -1 }) } }
            'fetchjoy' { $Pet.Bob = [Math]::Abs([Math]::Sin($rt * 9)) * 3 * $Scale }
        }
    }
}

function Register-Done {
    $now = [DateTime]::Now
    if ($Pet.DoneDay -ne $now.Date) { $Pet.DoneDay = $now.Date; $Pet.DoneCount = 0; $Pet.DoneTimes = @() }
    $Pet.DoneCount++
    Add-Happy 5
    $Pet.DoneTimes = @(@($Pet.DoneTimes) + $now | Where-Object { ($now - $_).TotalMinutes -lt 10 })
    if ($Pet.DoneCount -in 5, 10, 20, 40, 80) {
        $Pet.ForceActivity = 'trophy'
        $Pet.NextActivity = $now
    } elseif ($Pet.DoneTimes.Count -ge 3) {
        $Pet.ForceActivity = 'party'
        $Pet.NextActivity = $now
        $Pet.DoneTimes = @()
        if (-not $Pet.Sky) { Start-Sky 'rainbow'; Save-RareSeen 'rainbow' }
    }
}

$StateFile = Join-Path $Base 'pet-state.json'

function Save-PetState {
    $Pet.HappySaved = [DateTime]::Now
    try { @{ happy = [Math]::Round($Pet.Happy, 1); at = [DateTime]::Now.ToString('o') } | ConvertTo-Json | Set-Content -LiteralPath $StateFile -Encoding UTF8 } catch { }
}

function Read-PetState {
    if (-not (Test-Path -LiteralPath $StateFile)) { return }
    try {
        $s = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $away = ([DateTime]::Now - [DateTime]::Parse([string]$s.at)).TotalHours
        $Pet.Happy = [Math]::Max(0.0, [Math]::Min(100.0, [double]$s.happy - [Math]::Min(10.0, [Math]::Max(0.0, $away))))
        if ([double]$s.happy -ge 35) { $Pet.Happy = [Math]::Max(35.0, $Pet.Happy) }
    } catch { }
}

function Add-Happy([double]$Delta) {
    $Pet.Happy = [Math]::Max(0.0, [Math]::Min(100.0, $Pet.Happy + $Delta))
    if (([DateTime]::Now - $Pet.HappySaved).TotalSeconds -gt 30) { Save-PetState }
}

function Get-HappyLevel {
    if ($Pet.Happy -ge 70) { return 'joy' }
    if ($Pet.Happy -le 30) { return 'sad' }
    ''
}

function Get-HappyHearts {
    $full = [int][Math]::Round($Pet.Happy / 20)
    ([string][char]0x2665 * $full) + ([string][char]0x2661 * (5 - $full))
}

function Update-Typing {
    if (-not $Config.reactToTyping) { $Pet.Typing = $false; return }
    $t = $Clock.Elapsed.TotalSeconds
    $n = [ClaudePet.Native]::NewKeyPresses()
    for ($i = 0; $i -lt $n; $i++) { $Pet.KeyTimes.Enqueue($t) }
    while ($Pet.KeyTimes.Count -and $t - $Pet.KeyTimes.Peek() -gt 4) { [void]$Pet.KeyTimes.Dequeue() }
    $typing = $Pet.KeyTimes.Count -ge 8
    if ($typing -and -not $Pet.Typing) { $Pet.TypingSince = $t }
    if ($typing) { $Pet.LastActivity = [DateTime]::Now }
    if (-not $typing -and $Pet.Typing -and $t - $Pet.TypingSince -gt 10 -and $Pet.Mode -in 'idle', 'dock' -and -not $Pet.Activity) { Start-React 'stretch' 2 }
    $Pet.Typing = $typing
}

function Update-MouseReactions([double]$Dt) {
    $m = Get-MousePosition
    $now = [DateTime]::Now
    $last = $Pet.MouseLast
    $Pet.MouseLast = $m
    if (-not $last) { $Pet.MouseMoved = $now; return }
    $dist = [Math]::Abs($m.X - $last.X) + [Math]::Abs($m.Y - $last.Y)
    if ($dist -lt 1) { return }
    $idle = ($now - $Pet.MouseMoved).TotalSeconds
    $Pet.MouseMoved = $now
    $free = $Pet.Mode -in 'idle', 'walk' -and -not $Pet.Hop -and -not (Test-Mood 'angry') -and -not (Test-React 'yawn')
    if ($free -and $idle -gt 120) { Start-React 'wave' 3.5; $Pet.LastActivity = $now; return }
    $near = [Math]::Abs($m.X - $Pet.X) -lt 80 -and [Math]::Abs($m.Y - ($Pet.Y - 8 * $Scale)) -lt 60
    if ($free -and $near -and $Dt -gt 0 -and $dist / $Dt -gt 2500 -and $now -ge $Pet.NextStartle -and -not $Pet.Asleep) {
        $Pet.NextStartle = $now.AddSeconds(40)
        Start-React 'startle' 1.2
        Add-Burst 'sweat' $Pet.X ($Pet.Y - 9 * $Scale)
    }
}

function Step-Drag([double]$Dt) {
    $m = Get-MousePosition
    $k = [Math]::Min(1.0, $Dt * 30)
    $wa = Get-WorkArea $m.X $m.Y
    $Pet.X += ($m.X + $Pet.GrabDX - $Pet.X) * $k
    $Pet.Y += ([Math]::Min($wa.Bottom, $m.Y + $Pet.GrabDY) - $Pet.Y) * $k
    if ($Dt -gt 0 -and $Pet.LastM) {
        $Pet.VX = $Pet.VX * 0.4 + 0.6 * ($m.X - $Pet.LastM.X) / $Dt
        $Pet.VY = $Pet.VY * 0.4 + 0.6 * ($m.Y - $Pet.LastM.Y) / $Dt
    }
    $Pet.LastM = $m
    $Pet.Offset = 0.0
    Set-Facing ($m.X - $Pet.X)
    Set-Frame 'happy'
}

function Show-Overlay($Wa) {
    if ($WebWindow.Left -ne $Wa.Left) { $WebWindow.Left = $Wa.Left }
    if ($WebWindow.Top -ne $Wa.Top) { $WebWindow.Top = $Wa.Top }
    if ($WebWindow.Width -ne $Wa.Right - $Wa.Left) { $WebWindow.Width = $Wa.Right - $Wa.Left }
    if ($WebWindow.Height -ne $Wa.Bottom - $Wa.Top) { $WebWindow.Height = $Wa.Bottom - $Wa.Top }
    if (-not $WebWindow.IsVisible) { $WebWindow.Show(); Set-OverlayBelowPet }
}

function Set-OverlayBelowPet {
    if ($script:Hwnd -and $script:WebHwnd) { [void][ClaudePet.Native]::SetWindowPos($script:WebHwnd, $script:Hwnd, 0, 0, 0, 0, 0x13) }
}

function Show-Rope($Wa) {
    Show-Overlay $Wa
    $uiRope.Visibility = 'Visible'
}

function Get-WindowFrame([IntPtr]$H) {
    $r = New-Object ClaudePet.Native+RECT
    if (-not [ClaudePet.Native]::FrameRect($H, [ref]$r)) { return $null }
    $k = $Pet.Dpi
    @{ Left = $r.Left / $k; Top = $r.Top / $k; Right = $r.Right / $k; Bottom = $r.Bottom / $k }
}

function Clear-Climb {
    if ($Pet.Hang) { Hide-Rope }
    if ($Pet.Seat) { Hide-Swing }
    if ($Pet.Zip -or $Pet.Bungee) { $uiZipLine.Visibility = 'Collapsed'; $uiZipPost.Visibility = 'Collapsed'; $uiCord.Visibility = 'Collapsed' }
    $Pet.Zip = $null
    $Pet.Bungee = $null
    $Pet.Chute = $null
    $Pet.Peek = $null
    if ($Pet.Tramp) { Hide-Tramp }
    if ($Pet.Perch -or $Pet.Seat -or $Pet.Ledge) { Stop-PerchActivity }
    $Pet.Ledge = $null
    $Pet.Climb = $null
    $Pet.Bridge = $null
    $uiFront.Visibility = 'Collapsed'
    $Pet.Hang = $null
    $Pet.Perch = $null
    $Pet.Seat = $null
}

function Test-StartPerch($Wa, [bool]$Force = $false, [string]$Want = '') {
    if (-not $Config.perchOnWindows) { return $false }
    if (-not $Pet.NextPerch) { $Pet.NextPerch = [DateTime]::Now.AddMinutes(1) }
    if (-not $Force -and ([DateTime]::Now -lt $Pet.NextPerch -or (Get-Random -Maximum 100) -ge 25)) { return $false }
    $h = [ClaudePet.Native]::ForegroundCandidate([uint32]$PID)
    if ($h -eq [IntPtr]::Zero) { return $false }
    $f = Get-WindowFrame $h
    if (-not $f) { return $false }
    $Pet.NextPerch = [DateTime]::Now.AddMinutes(3 + (Get-Random -Maximum 4))
    $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) (($f.Top + $f.Bottom) / 2)
    $zoomed = [ClaudePet.Native]::IsZoomed($h) -or (($f.Right - $f.Left) -ge ($mwa.Right - $mwa.Left) - 20 -and $f.Top -le $mwa.Top + 20)
    if ($Force) { Write-Log ("perch try zoomed={0} frame={1},{2},{3},{4} wa={5},{6}" -f $zoomed, [int]$f.Left, [int]$f.Top, [int]$f.Right, [int]$f.Bottom, $mwa.Left, $mwa.Top) }
    if (($f.Right - $f.Left) -lt 260 -or $f.Top -gt $mwa.Bottom - 200) { return $false }
    $sameMonitor = $mwa.Left -eq $Wa.Left -and $mwa.Top -eq $Wa.Top
    $high = $zoomed -or $f.Top -lt $mwa.Top + 40
    $kind = if ($Want) { $Want } elseif ($high) { 'hang' } else { @('perch', 'perch', 'climb', 'corner')[(Get-Random -Maximum 4)] }
    if ($kind -eq 'perch' -and $high) { $kind = 'hang' }
    if ($kind -eq 'corner') { if (Start-Corner) { return $true }; $kind = 'perch' }
    if ($kind -in 'hammock', 'swing', 'net', 'seat') { return Start-Seat $h $f $mwa $(if ($kind -eq 'seat') { 'swing' } else { $kind }) $(if ((Get-Random -Maximum 2) -eq 0) { -1 } else { 1 }) }
    if ($kind -eq 'climb') { if (-not $zoomed -and (Start-Climb $h $f $mwa)) { return $true }; $kind = 'perch' }
    if ($kind -eq 'hang') {
        if ($zoomed) { return Start-Hang $h $Wa $Wa.Left $Wa.Right }
        if (-not $sameMonitor) { return $false }
        return Start-Hang $h $mwa $f.Left $f.Right
    }
    $dx = 40 + (Get-Random -Maximum ([int]($f.Right - $f.Left - 80)))
    $Pet.Perch = @{ H = $h; Dx = [double]$dx; Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 35 -Maximum 70)); WalkTo = $null }
    $Pet.Activity = ''
    $Pet.NextActivity = [DateTime]::Now.AddSeconds((Get-Random -Minimum 3 -Maximum 7))
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'travel'
    Start-Arrive ($f.Left + $dx) ($f.Top + 2 * $Scale) 'perch'
    $true
}

function Test-LostFocus($State) {
    if ($State.NoFocus) { return $false }
    if ([ClaudePet.Native]::GetForegroundWindow() -eq $State.H) { $State.Lost = $null; return $false }
    if (-not $State.Lost) { $State.Lost = [DateTime]::Now }
    ([DateTime]::Now - $State.Lost).TotalSeconds -gt 6
}

function Stop-Perch {
    $Pet.Perch = $null
    Stop-PerchActivity
    Exit-High
    $Pet.LastChange = [DateTime]::Now
}

function Step-Perch([double]$Dt) {
    $p = $Pet.Perch
    if (-not $p) { $Pet.Mode = 'return'; return }
    $f = Get-WindowFrame $p.H
    $fg = [ClaudePet.Native]::GetForegroundWindow()
    if ($f -and [DateTime]::Now -gt $p.Until -and -not $p.Hopped -and ($script:HopForce -or (Get-Random -Maximum 100) -lt 25) -and (Start-WindowHop $p $f)) { return }
    if (-not $f -or (Test-LostFocus $p) -or [ClaudePet.Native]::IsZoomed($p.H) -or [ClaudePet.Native]::IsIconic($p.H) -or [DateTime]::Now -gt $p.Until) { Stop-Perch; return }
    $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) ($f.Top + 5)
    if ($f.Top -lt $mwa.Top + 30) { Stop-Perch; return }
    $w = $f.Right - $f.Left
    Step-PerchActivity
    if ($null -eq $p.WalkTo -and -not $Pet.Activity -and -not (Test-Hover) -and (Get-Random -Maximum 1000) -lt 2) { $p.WalkTo = 30 + (Get-Random -Maximum ([int][Math]::Max(1, $w - 60))) }
    if ($Pet.Activity -or (Test-Evening)) { $p.WalkTo = $null }
    if ($null -ne $p.WalkTo -and -not (Test-Hover)) {
        $d = $p.WalkTo - $p.Dx
        $step = [double]$Config.walkSpeed * $Dt * 0.8
        if ([Math]::Abs($d) -le $step) { $p.Dx = $p.WalkTo; $p.WalkTo = $null } else { $p.Dx += [Math]::Sign($d) * $step; Set-Facing $d }
        Set-Frame $(if ([int]([Math]::Floor($Pet.AnimT / 0.22)) % 2) { 'walkA' } else { 'walkB' })
    } else {
        $p.WalkTo = $null
        $c = $Pet.AnimT % 5.0
        Set-Frame $(if ($c -lt 3.8) { if ($c -gt 3.6) { 'blink' } else { 'stand' } } elseif ([int]([Math]::Floor($c / 0.3)) % 2) { 'walkA' } else { 'walkB' })
    }
    $p.Dx = [Math]::Max(30.0, [Math]::Min($w - 30, $p.Dx))
    $Pet.X = $f.Left + $p.Dx
    $Pet.Y = $f.Top + 2 * $Scale
    $Pet.Offset = 0.0
}

function Start-Seat([IntPtr]$H, $F, $Mwa, [string]$Kind = 'swing', [int]$Side = 1) {
    $w = $F.Right - $F.Left
    $m = if ($Kind -eq 'hammock') { 140 } else { 80 }
    $dx = if ($Pet.X -ge $F.Left + $m -and $Pet.X -le $F.Right - $m) { $Pet.X - $F.Left } else { $m + (Get-Random -Maximum ([int][Math]::Max(1, $w - 2 * $m))) }
    $Pet.Seat = @{ H = $H; Dx = [double]$dx; L = [double](70 + (Get-Random -Maximum 40)); T = 0.0; Amp = 0.0; Wa = $Mwa; Kind = $Kind; Side = $Side; F = $F
        Until = [DateTime]::Now.AddSeconds($(if ($Kind -in 'hammock', 'net') { Get-Random -Minimum 100 -Maximum 200 } else { Get-Random -Minimum 60 -Maximum 120 })) }
    $Pet.Activity = ''
    $Pet.Move = ''
    $Pet.NextActivity = [DateTime]::Now.AddSeconds((Get-Random -Minimum 4 -Maximum 8))
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'travel'
    $pos = Update-Swing $F 0.0
    Start-Arrive $pos.X $pos.Y 'seat'
    $true
}

function Update-Net($F, [double]$Sway) {
    $s = $Pet.Seat
    $wa = $s.Wa
    Show-Overlay $wa
    $cx = if ($s.Side -lt 0) { [Math]::Max($F.Left, $wa.Left) } else { [Math]::Min($F.Right, $wa.Right) }
    $top = [Math]::Max($F.Top, $wa.Top)
    $wall = @(($cx - $s.Side * 3), ($top + 40))
    $roof = @(($cx - $s.Side * 210), ($top + 3))
    $Pet.X = $cx - $s.Side * 105 + $Sway * 0.6
    $Pet.Y = $top + 62 + 4.5 * $Scale
    $a = Get-SpritePoint 3.5 10
    $b = Get-SpritePoint 20.5 10
    $l = if ($a.X -lt $b.X) { $a } else { $b }
    $r = if ($a.X -lt $b.X) { $b } else { $a }
    $la = if ($wall[0] -lt $roof[0]) { $wall } else { $roof }
    $ra = if ($wall[0] -lt $roof[0]) { $roof } else { $wall }
    $uiSwingL.X1 = $la[0] - $wa.Left; $uiSwingL.Y1 = $la[1] - $wa.Top; $uiSwingL.X2 = $l.X - $wa.Left; $uiSwingL.Y2 = $l.Y - $wa.Top
    $uiSwingR.X1 = $ra[0] - $wa.Left; $uiSwingR.Y1 = $ra[1] - $wa.Top; $uiSwingR.X2 = $r.X - $wa.Left; $uiSwingR.Y2 = $r.Y - $wa.Top
    foreach ($el in $uiSwingL, $uiSwingR) { if ($el.Visibility -ne 'Visible') { $el.Visibility = 'Visible' } }
    foreach ($el in $uiSwingSeat, $uiNet, $uiNetEdge) { $el.Visibility = 'Collapsed' }
    @{ X = $Pet.X; Y = $Pet.Y }
}

function Update-Hammock($F, [double]$Sway) {
    $s = $Pet.Seat
    $wa = $s.Wa
    if ($s.Kind -eq 'net') { return Update-Net $F $Sway }
    Show-Overlay $wa
    $ax = $F.Left + $s.Dx
    $ay = $F.Top + 4
    $la = @(($ax - 125), $ay)
    $ra = @(($ax + 125), $ay)
    $Pet.X = $ax + $Sway
    $Pet.Y = $ay + 46 + 4.5 * $Scale
    $a = Get-SpritePoint 3.5 10
    $b = Get-SpritePoint 20.5 10
    $lx = [Math]::Min($a.X, $b.X)
    $rx = [Math]::Max($a.X, $b.X)
    $uiSwingL.X1 = $la[0] - $wa.Left; $uiSwingL.Y1 = $la[1] - $wa.Top; $uiSwingL.X2 = $lx - $wa.Left; $uiSwingL.Y2 = $a.Y - $wa.Top
    $uiSwingR.X1 = $ra[0] - $wa.Left; $uiSwingR.Y1 = $ra[1] - $wa.Top; $uiSwingR.X2 = $rx - $wa.Left; $uiSwingR.Y2 = $b.Y - $wa.Top
    foreach ($el in $uiSwingL, $uiSwingR) { if ($el.Visibility -ne 'Visible') { $el.Visibility = 'Visible' } }
    $uiSwingSeat.Visibility = 'Collapsed'
    @{ X = $Pet.X; Y = $Pet.Y }
}

function Update-Swing($F, [double]$Theta) {
    $s = $Pet.Seat
    $wa = $s.Wa
    if ($s.Kind -in 'hammock', 'net') { return Update-Hammock $F ($Theta * 45) }
    Show-Overlay $wa
    $hw = 8 * $Scale
    $ax = $F.Left + $s.Dx - $wa.Left
    $ay = $F.Top + 4 - $wa.Top
    $sx = $ax + $s.L * [Math]::Sin($Theta)
    $sy = $ay + $s.L * [Math]::Cos($Theta)
    $uiSwingL.X1 = $ax - $hw; $uiSwingL.Y1 = $ay; $uiSwingL.X2 = $sx - $hw; $uiSwingL.Y2 = $sy
    $uiSwingR.X1 = $ax + $hw; $uiSwingR.Y1 = $ay; $uiSwingR.X2 = $sx + $hw; $uiSwingR.Y2 = $sy
    [System.Windows.Controls.Canvas]::SetLeft($uiSwingSeat, $sx - $hw - 5)
    [System.Windows.Controls.Canvas]::SetTop($uiSwingSeat, $sy - 1)
    foreach ($el in $uiSwingL, $uiSwingR, $uiSwingSeat) { if ($el.Visibility -ne 'Visible') { $el.Visibility = 'Visible' } }
    @{ X = $sx + $wa.Left; Y = $sy + $wa.Top + 2 * $Scale }
}

function Hide-Swing { foreach ($el in $uiSwingL, $uiSwingR, $uiSwingSeat, $uiNet, $uiNetEdge) { $el.Visibility = 'Collapsed' } }

function Stop-Seat {
    Hide-Swing
    $Pet.Seat = $null
    Stop-PerchActivity
    Exit-High
}

function Test-Evening { $h = [DateTime]::Now.Hour; $script:ForceEvening -or $h -ge 18 -or $h -lt 6 }

function Start-Throw([double]$Vx, [double]$Vy) {
    $sp = [Math]::Sqrt($Vx * $Vx + $Vy * $Vy)
    if ($sp -gt 2600) { $Vx *= 2600 / $sp; $Vy *= 2600 / $sp }
    $w0 = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if ($Pet.Y -gt $w0.Bottom - 40 -and $Vy -gt -350) { $Vy = -350 - [Math]::Abs($Vx) * 0.15 }
    $Pet.Throw = @{ Vx = $Vx; Vy = $Vy; T = 0.0; Phase = 'fly'; Spin = $(if ($Vx -lt 0) { -1 } else { 1 }); Wa = (Get-WorkArea $Pet.X ($Pet.Y - 10)) }
    $Pet.Mode = 'throw'
    $Pet.Offset = 0.0
}

function Step-Throw([double]$Dt) {
    $t = $Pet.Throw
    if (-not $t) { $Pet.Mode = 'return'; return }
    $wa = $t.Wa
    $t.T += $Dt
    if ($t.Phase -eq 'wings') {
        $t.Vy += (110 - $t.Vy) * [Math]::Min(1.0, $Dt * 3)
        $t.Vx *= [Math]::Max(0.0, 1 - 1.5 * $Dt)
    } else {
        $t.Vy += 2200 * $Dt
        $t.Vx *= [Math]::Max(0.0, 1 - 0.4 * $Dt)
    }
    $Pet.X += $t.Vx * $Dt
    $Pet.Y += $t.Vy * $Dt
    if ($Pet.X -lt $wa.Left -or $Pet.X -gt $wa.Right) { $wa = Get-WorkArea $Pet.X $Pet.Y; $t.Wa = $wa }
    $left = $t.Vx -lt 0
    $n = Get-WorkArea $(if ($left) { $wa.Left - 5 } else { $wa.Right + 5 }) $Pet.Y
    if ($n.Left -eq $wa.Left -and $n.Top -eq $wa.Top) {
        if ($left -and $Pet.X -lt $wa.Left + 40) { $Pet.X = $wa.Left + 40; $t.Vx = [Math]::Abs($t.Vx) * 0.5; $t.Spin = 1 }
        if (-not $left -and $Pet.X -gt $wa.Right - 40) { $Pet.X = $wa.Right - 40; $t.Vx = -[Math]::Abs($t.Vx) * 0.5; $t.Spin = -1 }
    }
    $top = $wa.Top + 18 * $Scale
    if ($Pet.Y -lt $top) { $Pet.Y = $top; $t.Vy = [Math]::Abs($t.Vy) * 0.3 }
    $Pet.Offset = 0.0
    if ($t.Phase -eq 'fly' -and $t.Vy -gt 0) {
        $h = $wa.Bottom - $Pet.Y
        $r = switch ($script:ThrowForce) { 'chute' { 0 } 'wings' { 50 } 'fall' { 99 } default { Get-Random -Maximum 100 } }
        $script:ThrowForce = ''
        if ($h -gt 250 -and $r -lt 33) {
            $Pet.Throw = $null
            $Pet.Chute = @{ T = 0.6; X0 = $Pet.X; Wa = $wa }
            $Pet.Mode = 'chute'
            return
        }
        $t.Phase = if ($h -gt 90 -and $r -lt 67) { 'wings' } else { 'fall' }
        if ($t.Phase -eq 'wings') { Set-Facing $t.Vx }
    }
    Set-Frame 'stand'
    if ($Pet.Y -ge $wa.Bottom) {
        $Pet.Y = $wa.Bottom
        if ($t.Phase -eq 'fall' -and $t.Vy -gt 450) {
            if (-not $t.Bounced -and $t.Vy -gt 650 -and ($script:ThrowTramp -or (Get-Random -Maximum 100) -lt 25)) {
                $script:ThrowTramp = $false
                $v = [Math]::Min($t.Vy, 2200)
                $Pet.Throw = $null
                Start-Tramp @(($v * 0.12), ($v * 0.06), ($v * 0.025)) 0.0
                return
            }
            if ($t.Vy -gt 900) { $t.Hard = $true }
            $t.Vy = -$t.Vy * 0.35
            $t.Vx *= 0.6
            $t.Bounced = $true
            Start-Squash 0.34 0.26
            Add-Burst 'dust' $Pet.X $Pet.Y
            return
        }
        $hard = $t.Hard -or ($t.Phase -eq 'fall' -and $t.Bounced)
        $Pet.Throw = $null
        $Pet.Mode = 'idle'
        $Pet.Timer = 1.5
        $Pet.LastChange = [DateTime]::Now
        Start-Squash 0.22 0.22
        Add-Burst 'dust' $Pet.X $Pet.Y
        if ($hard) { Set-Mood 'dizzy' 4 }
    }
}

function Show-Tramp([double]$Sag) {
    $t = $Pet.Tramp
    $wa = $t.Wa
    Show-Overlay $wa
    $x = $t.X - $wa.Left
    $y = $t.MatY - $wa.Top
    $b = $wa.Bottom - $wa.Top
    $hw = 13 * $Scale
    $uiTrampMat.Points = [System.Windows.Media.PointCollection]::Parse("$($x - $hw),$y $x,$($y + $Sag) $($x + $hw),$y")
    $uiTrampLegs.Data = [System.Windows.Media.Geometry]::Parse("M $($x - $hw - 4),$y L $($x - $hw + 6),$y M $($x + $hw - 6),$y L $($x + $hw + 4),$y M $($x - $hw + 2),$y L $($x - $hw - 6),$b M $($x + $hw - 2),$y L $($x + $hw + 6),$b")
    foreach ($el in $uiTrampMat, $uiTrampLegs) { $el.Opacity = $t.Op; if ($el.Visibility -ne 'Visible') { $el.Visibility = 'Visible' } }
}

function Hide-Tramp {
    $uiTrampMat.Visibility = 'Collapsed'
    $uiTrampLegs.Visibility = 'Collapsed'
    $script:TrampFade = 0.0
    $Pet.Tramp = $null
}

function Start-Tramp([double[]]$Heights, [double]$Setup, [int]$Flip = -1) {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $x = [Math]::Max($wa.Left + 60, [Math]::Min($wa.Right - 60, $Pet.X))
    $script:TrampFade = 0.0
    $Pet.Tramp = @{ X = $x; Wa = $wa; MatY = $wa.Bottom - 16; H = $Heights; I = 0; P = 0.0; T = -$Setup; Setup = $Setup; Flip = $Flip; Op = $(if ($Setup -gt 0) { 0.0 } else { 1.0 }); End = 0.0 }
    $Pet.X = $x
    $Pet.Activity = ''
    $Pet.Move = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'tramp'
    $Pet.Offset = 0.0
}

function Step-Tramp([double]$Dt) {
    $t = $Pet.Tramp
    if (-not $t) { $Pet.Mode = 'return'; return }
    $t.T += $Dt
    $Pet.X = $t.X
    $sag = 0.0
    if ($t.T -lt 0) {
        $t.Op = [Math]::Min(1.0, ($t.T + $t.Setup) / $t.Setup)
        $Pet.Y = $t.Wa.Bottom
        $Pet.Offset = 0.0
        Set-Frame 'stand'
        Show-Tramp 0.0
        return
    }
    $t.Op = 1.0
    if ($t.I -lt $t.H.Count) {
        $h = $t.H[$t.I]
        $t.P += $Dt / [Math]::Max(0.3, 2 * [Math]::Sqrt(2 * $h / 1800))
        if ($t.P -ge 1) { $t.P = 0.0; $t.I++ }
        $Pet.Offset = $h * 4 * $t.P * (1 - $t.P)
        if ($Pet.Offset -lt 12) { $sag = 9 * (1 - $Pet.Offset / 12) }
    } else {
        $t.End += $Dt
        $Pet.Offset = 0.0
        if ($t.End -gt 0.5) {
            $script:TrampFade = 1.0
            $Pet.Tramp = $null
            $wa = $t.Wa
            $Pet.Y = $t.MatY
            $Pet.Mode = 'travel'
            $Pet.LastChange = [DateTime]::Now
            Start-Hop ([Math]::Max($wa.Left + 40, [Math]::Min($wa.Right - 40, $t.X + 22 * $Scale * $Pet.Dir))) $wa.Bottom 'idle' 35
            $Pet.Hop.Fly = $false
            return
        }
    }
    $Pet.Y = $t.MatY + $sag
    Set-Frame 'stand'
    Show-Tramp $sag
}

function Start-Visit {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $cands = @()
    foreach ($x in ($wa.Left - 5), ($wa.Right + 5)) {
        $n = Get-WorkArea $x ($wa.Bottom - 50)
        if ($n.Left -ne $wa.Left -or $n.Top -ne $wa.Top) { $cands += $n }
    }
    if (-not $cands.Count) { return $false }
    $n = $cands[(Get-Random -Maximum $cands.Count)]
    $x = $n.Left + 200 + (Get-Random -Maximum ([int][Math]::Max(1, $n.Right - $n.Left - 400)))
    $Pet.Visit = @{ X = $Pet.X; Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 60 -Maximum 110)) }
    $Pet.Activity = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'travel'
    Start-Arrive $x $n.Bottom 'idle'
    $true
}

function Start-WindowHop($P, $F) {
    $script:HopForce = $false
    $k = $Pet.Dpi
    foreach ($side in (Get-Random -InputObject @(-1, 1) -Count 2)) {
        foreach ($probe in @(@(70, -150), @(70, -60), @(70, 30), @(70, 120), @(70, 210), @(230, -40), @(230, 40), @(430, -40), @(430, 40))) {
            $dy = $probe[1]
            $x = if ($side -lt 0) { $F.Left - $probe[0] } else { $F.Right + $probe[0] }
            $h = [ClaudePet.Native]::WindowAt([int]($x * $k), [int](($F.Top + $dy) * $k), [uint32]$PID)
            if ($h -eq [IntPtr]::Zero -or $h -eq $P.H) { continue }
            $g = Get-WindowFrame $h
            if (-not $g -or ($g.Right - $g.Left) -lt 260 -or [ClaudePet.Native]::IsZoomed($h)) { continue }
            $mwa = Get-WorkArea (($g.Left + $g.Right) / 2) ($g.Top + 5)
            if ($g.Top -lt $mwa.Top + 30 -or $g.Top -gt $mwa.Bottom - 200) { continue }
            $gap = if ($side -lt 0) { $F.Left - $g.Right } else { $g.Left - $F.Right }
            $fwa = Get-WorkArea (($F.Left + $F.Right) / 2) ($F.Top + 5)
            if ($gap -ge 25 -and $gap -le 520 -and [Math]::Abs($g.Top - $F.Top) -le 90 -and $fwa.Left -eq $mwa.Left -and $fwa.Top -eq $mwa.Top) { return Start-Bridge $F $h $g $side }
            if ($probe[0] -gt 70) { continue }
            $dx = if ($side -lt 0) { $g.Right - $g.Left - 50 } else { 50 }
            $tx = $g.Left + $dx
            if ([ClaudePet.Native]::WindowAt([int]($tx * $k), [int](($g.Top + 4) * $k), [uint32]$PID) -ne $h) { continue }
            Stop-PerchActivity
            $Pet.Perch = @{ H = $h; Dx = [double]$dx; Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 15 -Maximum 30)); WalkTo = $null; NoFocus = $true; Hopped = $true }
            $Pet.Mode = 'travel'
            Start-Hop $tx ($g.Top + 2 * $Scale) 'perch' 70
            Write-Log 'window hop'
            return $true
        }
    }
    $false
}

function Get-LedgeSpot($L) {
    switch ($L.Kind) {
        'shelf' { @{ X = $L.Edge + $L.Side * $L.Len * 0.68; Y = $L.Y + 2 * $Scale } }
        'chair' { @{ X = $L.X + $L.Side * $Scale; Y = $L.Wa.Bottom - 5 * $Scale } }
        'tent' { @{ X = $L.X; Y = $L.Wa.Bottom } }
        default { @{ X = $(if ($L.Side -lt 0) { $L.F.Left + 7 * $Scale } else { $L.F.Right - 7 * $Scale }); Y = $L.F.Top + 2 * $Scale } }
    }
}

function Show-Ledge {
    $l = $Pet.Ledge
    $wa = $l.Wa
    if ($l.Kind -ne 'tent') { Show-Overlay $wa }
    $uiFront.Visibility = if ($l.Kind -eq 'tent' -and $Pet.Mode -eq 'ledge') { 'Visible' } else { 'Collapsed' }
    if ($l.Kind -notin 'shelf', 'chair') { return }
    $script:LedgeFade = 1.0
    $uiSpot.Opacity = 1.0
    if ($uiSpot.Visibility -ne 'Visible') { $uiSpot.Visibility = 'Visible' }
    $uiLedge.Visibility = if ($l.Kind -eq 'shelf') { 'Visible' } else { 'Collapsed' }
    $uiChair.Visibility = if ($l.Kind -eq 'chair') { 'Visible' } else { 'Collapsed' }
    $uiLamp.Visibility = $uiChair.Visibility
    $uiGlow.Visibility = if ($l.Kind -eq 'chair' -and (Test-Evening)) { 'Visible' } else { 'Collapsed' }
    if ($l.Kind -eq 'shelf') {
        $e = $l.Edge - $wa.Left
        $uiLedge.RenderTransform.ScaleX = $l.Side
        [System.Windows.Controls.Canvas]::SetLeft($uiLedge, $(if ($l.Side -gt 0) { $e } else { $e - $uiLedge.Width }))
        [System.Windows.Controls.Canvas]::SetTop($uiLedge, $l.Y - $wa.Top)
        return
    }
    $cx = $l.X - $wa.Left
    $by = $wa.Bottom - $wa.Top
    $uiChair.RenderTransform.Children[0].ScaleX = $l.Side
    $uiChair.RenderTransform.Children[1].Angle = [Math]::Sin($l.T * 1.4) * 4
    [System.Windows.Controls.Canvas]::SetLeft($uiChair, $cx - $uiChair.Width / 2)
    [System.Windows.Controls.Canvas]::SetTop($uiChair, $by - $uiChair.Height)
    $lx = $cx + $l.Side * 17 * $Scale
    [System.Windows.Controls.Canvas]::SetLeft($uiLamp, $lx - $uiLamp.Width / 2)
    [System.Windows.Controls.Canvas]::SetTop($uiLamp, $by - $uiLamp.Height)
    [System.Windows.Controls.Canvas]::SetLeft($uiGlow, $lx - $uiGlow.Width / 2)
    [System.Windows.Controls.Canvas]::SetTop($uiGlow, $by - $uiLamp.Height + 1.5 * $Scale - $uiGlow.Height / 2)
}

function Start-Spot($L) {
    $Pet.Ledge = $L
    $L.T = 0.0
    $Pet.Activity = ''
    $Pet.Move = ''
    $Pet.NextActivity = [DateTime]::Now.AddSeconds((Get-Random -Minimum 3 -Maximum 6))
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    Show-Ledge
    $pos = Get-LedgeSpot $L
    $Pet.Mode = 'travel'
    Start-Arrive $pos.X $pos.Y 'ledge'
    $true
}

function Start-Corner {
    $h = [ClaudePet.Native]::ForegroundCandidate([uint32]$PID)
    if ($h -eq [IntPtr]::Zero -or [ClaudePet.Native]::IsZoomed($h)) { return $false }
    $f = Get-WindowFrame $h
    if (-not $f) { return $false }
    $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) ($f.Top + 5)
    if (($f.Right - $f.Left) -lt 260 -or $f.Top -lt $mwa.Top + 40 -or $f.Top -gt $mwa.Bottom - 200) { return $false }
    $sides = @()
    if ($f.Left - $mwa.Left -gt 70) { $sides += -1 }
    if ($mwa.Right - $f.Right -gt 70) { $sides += 1 }
    if (-not $sides.Count) { return $false }
    Start-Spot @{ Kind = 'corner'; H = $h; F = $f; Wa = $mwa; Side = $sides[(Get-Random -Maximum $sides.Count)]; Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 80 -Maximum 160)) }
}

function Start-Ledge([string]$Kind = '') {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if (-not $Kind) {
        $Kind = if ((Get-Random -Maximum 100) -lt $(if (Test-Evening) { 70 } else { 40 })) { 'tent' } else { 'chair' }
    }
    if ($Kind -eq 'corner') { if (Start-Corner) { return $true }; $Kind = 'shelf' }
    $sd = if ($Pet.X - $wa.Left -lt $wa.Right - $Pet.X) { 1 } else { -1 }
    $edge = if ($sd -gt 0) { $wa.Left } else { $wa.Right }
    $L = @{ Kind = $Kind; Wa = $wa; Side = $sd; Edge = [double]$edge; Len = [double](16 * $Scale)
        Y = [double]($wa.Top + [Math]::Round(($wa.Bottom - $wa.Top) * (0.3 + (Get-Random -Maximum 35) / 100))) }
    $L.X = $edge + $sd * $(if ($Kind -eq 'tent') { 22 } else { 14 }) * $Scale
    $L.Until = [DateTime]::Now.AddSeconds($(switch ($Kind) { 'tent' { Get-Random -Minimum 50 -Maximum 90 } 'chair' { Get-Random -Minimum 40 -Maximum 70 } default { Get-Random -Minimum 90 -Maximum 180 } }))
    Start-Spot $L
}

function Step-Ledge([double]$Dt) {
    $l = $Pet.Ledge
    if (-not $l) { $Pet.Mode = 'return'; return }
    $l.T += $Dt
    if ($l.H) {
        $f = Get-WindowFrame $l.H
        if (-not $f -or [ClaudePet.Native]::IsIconic($l.H) -or [ClaudePet.Native]::IsZoomed($l.H) -or (Test-LostFocus $l)) { Stop-Ledge; return }
        $l.F = $f
        if ($l.Kind -eq 'shelf') { $l.Edge = if ($l.Side -gt 0) { $f.Right } else { $f.Left }; $l.Y = $f.Top + $l.Dy }
    }
    if ([DateTime]::Now -gt $l.Until) { Stop-Ledge; return }
    Show-Ledge
    $pos = Get-LedgeSpot $l
    if ($l.Kind -eq 'tent') {
        $Pet.Activity = 'sleep'
        $Pet.ActivityUntil = $l.Until
        $uiZzz.Visibility = 'Visible'
        $uiZzz.Text = @('z', 'z z', 'z z Z')[[int]($Pet.AnimT / 0.7) % 3]
        Set-Frame 'blink'
    } else {
        Step-PerchActivity
        Set-Frame $(if ([Math]::Cos($Pet.AnimT * 1.6) -gt 0) { 'walkA' } else { 'walkB' })
    }
    Set-Facing $l.Side
    $Pet.X = $pos.X
    $Pet.Y = $pos.Y
    $Pet.Offset = 0.0
}

function Stop-Ledge {
    $Pet.Ledge = $null
    $uiFront.Visibility = 'Collapsed'
    $uiZzz.Visibility = 'Collapsed'
    Stop-PerchActivity
    Exit-High
}

function Get-RestWindow {
    $h = [ClaudePet.Native]::ForegroundCandidate([uint32]$PID)
    if ($h -eq [IntPtr]::Zero -or [ClaudePet.Native]::IsZoomed($h)) { return $null }
    $f = Get-WindowFrame $h
    if (-not $f) { return $null }
    $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) ($f.Top + 5)
    if (($f.Right - $f.Left) -lt 300 -or $f.Top -lt $mwa.Top + 40 -or $f.Top -gt $mwa.Bottom - 200) { return $null }
    @{ H = $h; F = $f; Wa = $mwa }
}

function Start-Rest([string]$Kind = '', [string]$Where = '') {
    if (-not $Kind) {
        $kinds = @('hammock', 'swing', 'net', 'shelf' | Where-Object { "rest:$_" -notin @($Config.hiddenAnimations) })
        if (-not $kinds.Count) { return $false }
        $Kind = $kinds[(Get-Random -Maximum $kinds.Count)]
    }
    $w = Get-RestWindow
    if (-not $Where) { $Where = if ($w -and (Get-Random -Maximum 2) -eq 0) { 'window' } else { 'monitor' } }
    if ($Where -eq 'window' -and -not $w) { $Where = 'monitor' }
    if ($Where -eq 'monitor') {
        $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
        $w = @{ H = [IntPtr]::Zero; F = @{ Left = [double]$wa.Left; Right = [double]$wa.Right; Top = [double]$wa.Top; Bottom = [double]$wa.Bottom }; Wa = $wa }
    }
    Write-Log "rest $Kind $Where"
    if ($Kind -eq 'shelf') { return Start-Shelf $w }
    Start-Seat $w.H $w.F $w.Wa $Kind $(if ((Get-Random -Maximum 2) -eq 0) { -1 } else { 1 })
}

function Start-Shelf($W) {
    if ($W.H -eq [IntPtr]::Zero) { return Start-Ledge 'shelf' }
    $f = $W.F
    $need = 20 * $Scale
    $sides = @()
    if ($f.Left - $W.Wa.Left -ge $need) { $sides += -1 }
    if ($W.Wa.Right - $f.Right -ge $need) { $sides += 1 }
    if (-not $sides.Count) { return Start-Ledge 'shelf' }
    $sd = $sides[(Get-Random -Maximum $sides.Count)]
    $dy = 60 + (Get-Random -Maximum ([int][Math]::Max(1, ($f.Bottom - $f.Top) - 180)))
    Start-Spot @{ Kind = 'shelf'; H = $W.H; Wa = $W.Wa; Side = $sd; Edge = [double]$(if ($sd -gt 0) { $f.Right } else { $f.Left }); Len = [double](16 * $Scale)
        Dy = [double]$dy; Y = [double]($f.Top + $dy); Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 90 -Maximum 180)) }
}

function Test-StartRest {
    if (-not $Config.perchOnWindows) { return $false }
    if (-not $Pet.NextRest) { $Pet.NextRest = [DateTime]::Now.AddMinutes(1.5) }
    if ([DateTime]::Now -lt $Pet.NextRest -or (Get-Random -Maximum 100) -ge 30) { return $false }
    $Pet.NextRest = [DateTime]::Now.AddMinutes(2 + (Get-Random -Maximum 3))
    Start-Rest
}

function Test-StartLedge {
    if (-not $Pet.NextLedge) { $Pet.NextLedge = [DateTime]::Now.AddMinutes(3) }
    if ([DateTime]::Now -lt $Pet.NextLedge -or (Get-Random -Maximum 100) -ge 15) { return $false }
    $Pet.NextLedge = [DateTime]::Now.AddMinutes(15 + (Get-Random -Maximum 16))
    Start-Ledge
}

function Start-Climb([IntPtr]$H, $F, $Mwa) {
    $sides = @()
    if ($F.Left - $Mwa.Left -gt 12 * $Scale) { $sides += -1 }
    if ($Mwa.Right - $F.Right -gt 12 * $Scale) { $sides += 1 }
    if (-not $sides.Count -or ($F.Bottom - $F.Top) -lt 200) { return $false }
    $hh = $F.Bottom - $F.Top
    $Pet.Climb = @{ H = $H; Side = $sides[(Get-Random -Maximum $sides.Count)]; Y = [double]($hh - 40); Target = [double](40 + (Get-Random -Maximum ([int]($hh / 2)))); Hold = 0.5; T = 0.0
        Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 40 -Maximum 80)) }
    $Pet.Activity = ''
    $Pet.Move = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $pos = Get-ClimbSpot $F
    $Pet.Mode = 'travel'
    Start-Arrive $pos.X $pos.Y 'climb'
    $true
}

function Get-ClimbSpot($F) {
    $c = $Pet.Climb
    @{ X = $(if ($c.Side -lt 0) { $F.Left - 8 * $Scale } else { $F.Right + 8 * $Scale }); Y = $F.Top + $c.Y + 7 * $Scale }
}

function Step-Climb([double]$Dt) {
    $c = $Pet.Climb
    if (-not $c) { $Pet.Mode = 'return'; return }
    $f = Get-WindowFrame $c.H
    if (-not $f -or [ClaudePet.Native]::IsIconic($c.H) -or [ClaudePet.Native]::IsZoomed($c.H) -or (Test-LostFocus $c) -or [DateTime]::Now -gt $c.Until) { Stop-Climb; return }
    $c.T += $Dt
    $hh = $f.Bottom - $f.Top
    $d = $c.Target - $c.Y
    $moving = $false
    if ([Math]::Abs($d) -gt 0.5) {
        $st = 35 * $Dt
        if ([Math]::Abs($d) -le $st) { $c.Y = $c.Target } else { $c.Y += [Math]::Sign($d) * $st; $moving = $true }
        Set-Facing $(if (($d -lt 0) -xor ($c.Side -gt 0)) { 1 } else { -1 })
    } else {
        $c.Hold -= $Dt
        if ($c.Hold -le 0) { $c.Target = [double](40 + (Get-Random -Maximum ([int][Math]::Max(1, $hh - 80)))); $c.Hold = 1 + (Get-Random -Maximum 25) / 10 }
    }
    $c.Y = [Math]::Max(30.0, [Math]::Min($hh - 20, $c.Y))
    $pos = Get-ClimbSpot $f
    $Pet.X = $pos.X
    $Pet.Y = $pos.Y
    $Pet.Offset = 0.0
    $Pet.BlinkT -= $Dt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    if ($moving) { Set-Frame $(if ([int]([Math]::Floor($Pet.AnimT / 0.2)) % 2) { 'walkA' } else { 'walkB' }) }
    else { Set-Frame $(if ($Pet.BlinkT -lt 0.15) { 'blink' } else { 'stand' }) }
}

function Stop-Climb {
    $Pet.Climb = $null
    Exit-High
}

function Start-Bridge($F, [IntPtr]$H2, $G, [int]$Side) {
    $ax = if ($Side -gt 0) { $F.Right - 4 } else { $F.Left + 4 }
    $bx = if ($Side -gt 0) { $G.Left + 4 } else { $G.Right - 4 }
    $gap = [Math]::Abs($bx - $ax)
    $Pet.Bridge = @{ AX = [double]$ax; AY = [double]($F.Top + 3); BX = [double]$bx; BY = [double]($G.Top + 3); P = 0.0; H = $H2; Dx = [double]($bx + $Side * 30 - $G.Left)
        Sag = 14 + $gap * 0.06; Wa = (Get-WorkArea (($ax + $bx) / 2) ($F.Top + 5)) }
    Stop-PerchActivity
    $Pet.Perch = $null
    Show-Bridge
    $Pet.Mode = 'travel'
    Start-Hop $ax ($F.Top + 2 * $Scale) 'bridge' 30
    Write-Log 'bridge'
    $true
}

function Show-Bridge {
    $b = $Pet.Bridge
    $wa = $b.Wa
    Show-Overlay $wa
    $sb = New-Object System.Text.StringBuilder
    $deck = @()
    for ($i = 0; $i -le 16; $i++) {
        $u = $i / 16
        $x = $b.AX + ($b.BX - $b.AX) * $u - $wa.Left
        $y = $b.AY + ($b.BY - $b.AY) * $u + $b.Sag * [Math]::Sin([Math]::PI * $u) - $wa.Top
        $deck += , @($x, $y)
    }
    [void]$sb.Append("M $($deck[0][0]),$($deck[0][1])")
    foreach ($q in $deck) { [void]$sb.Append(" L $($q[0]),$($q[1])") }
    [void]$sb.Append(" M $($deck[0][0]),$($deck[0][1] - 16)")
    foreach ($q in $deck) { [void]$sb.Append(" L $($q[0]),$($q[1] - 16 + $b.Sag * 0.2)") }
    for ($i = 0; $i -le 16; $i += 4) { [void]$sb.Append(" M $($deck[$i][0]),$($deck[$i][1]) L $($deck[$i][0]),$($deck[$i][1] - 16 + $b.Sag * 0.2)") }
    for ($i = 1; $i -lt 16; $i++) { [void]$sb.Append(" M $($deck[$i][0]),$($deck[$i][1] - 2) L $($deck[$i][0]),$($deck[$i][1] + 3)") }
    $uiBridge.Data = [System.Windows.Media.Geometry]::Parse($sb.ToString())
    $uiBridge.Opacity = 1.0
    $script:BridgeFade = 1.0
    if ($uiBridge.Visibility -ne 'Visible') { $uiBridge.Visibility = 'Visible' }
}

function Step-Bridge([double]$Dt) {
    $b = $Pet.Bridge
    if (-not $b) { $Pet.Mode = 'return'; return }
    $b.P += $Dt * 38 / [Math]::Max(40.0, [Math]::Abs($b.BX - $b.AX))
    $u = [Math]::Min(1.0, $b.P)
    Show-Bridge
    $Pet.X = $b.AX + ($b.BX - $b.AX) * $u
    $Pet.Y = $b.AY + ($b.BY - $b.AY) * $u + $b.Sag * [Math]::Sin([Math]::PI * $u) + 2 * $Scale - 3
    $Pet.Offset = 0.0
    Set-Facing ($b.BX - $b.AX)
    Set-Frame $(if ([int]([Math]::Floor($Pet.AnimT / 0.22)) % 2) { 'walkA' } else { 'walkB' })
    if ($b.P -ge 1) {
        $Pet.Perch = @{ H = $b.H; Dx = $b.Dx; Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 20 -Maximum 40)); WalkTo = $null; NoFocus = $true; Hopped = $true }
        $Pet.Bridge = $null
        $Pet.Mode = 'perch'
    }
}

function Test-StartPeek {
    if (-not $Pet.NextPeek) { $Pet.NextPeek = [DateTime]::Now.AddMinutes(4) }
    if ([DateTime]::Now -lt $Pet.NextPeek -or (Get-Random -Maximum 100) -ge 10) { return $false }
    $Pet.NextPeek = [DateTime]::Now.AddMinutes(6 + (Get-Random -Maximum 10))
    Start-Peek
}

function Start-PeekTop([IntPtr]$H, $F) {
    $w = $F.Right - $F.Left
    $dx = if ($Pet.X -ge $F.Left + 40 -and $Pet.X -le $F.Right - 40) { $Pet.X - $F.Left } else { 40 + (Get-Random -Maximum ([int][Math]::Max(1, $w - 80))) }
    $Pet.Peek = @{ Vertical = $true; H = $H; Dx = [double]$dx; S = 1.0; Target = 0.0; Hold = 0.6; T = 0.0; Dur = [double](Get-Random -Minimum 25 -Maximum 40)
        Out = $false; Shy = $false; MoveTo = $null; Moved = $false; Top = $F.Top }
    $Pet.Activity = ''
    $Pet.Move = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'travel'
    Start-Arrive ($F.Left + $dx) ($F.Top + 2 * $Scale) 'peek'
    $true
}

function Step-PeekTop([double]$Dt) {
    $p = $Pet.Peek
    $f = Get-WindowFrame $p.H
    if (-not $f) { $Pet.Peek = $null; Exit-High; return }
    if (-not $p.Out -and ([ClaudePet.Native]::IsIconic($p.H) -or [ClaudePet.Native]::IsZoomed($p.H) -or (Test-LostFocus $p))) { $p.Out = $true; $p.Target = 1.0; $p.Hold = 0.3; $p.MoveTo = $null }
    $p.T += $Dt
    if ((Test-Hover) -and $p.Target -gt 0 -and -not $p.Out) { $p.Target = 0.0; $p.Hold = 2.5; $p.Shy = $true }
    $d = $p.Target - $p.S
    $step = $(if ($p.Shy) { 4.5 } else { 1.8 }) * $Dt
    $moving = [Math]::Abs($d) -gt 0.0001
    if ([Math]::Abs($d) -le $step) { $p.S = $p.Target } else { $p.S += [Math]::Sign($d) * $step }
    $w = $f.Right - $f.Left
    if ($null -ne $p.MoveTo) {
        $md = $p.MoveTo - $p.Dx
        $ms = [double]$Config.walkSpeed * 1.5 * $Dt
        if ([Math]::Abs($md) -le $ms) { $p.Dx = $p.MoveTo; $p.MoveTo = $null } else { $p.Dx += [Math]::Sign($md) * $ms; Set-Facing $md; $moving = $true }
    }
    if (-not $moving) {
        $p.Hold -= $Dt
        if ($p.Hold -le 0) {
            if ($p.Out) { $Pet.Peek = $null; Exit-High; return }
            $p.Shy = $false
            if ($p.Target -gt 0) { $p.Target = 0.0; $p.Hold = 0.8 + (Get-Random -Maximum 15) / 10 }
            elseif ($p.T -gt $p.Dur) { $p.Out = $true; $p.Target = 1.0; $p.Hold = 0.6 }
            elseif (-not $p.Moved -and (Get-Random -Maximum 100) -lt 55) { $p.MoveTo = [double](40 + (Get-Random -Maximum ([int][Math]::Max(1, $w - 80)))); $p.Moved = $true; $p.Hold = 0.3 }
            else {
                $p.Moved = $false
                $p.Target = 0.38 + (Get-Random -Maximum 15) / 100
                $p.Hold = 2 + (Get-Random -Maximum 25) / 10
                Set-Facing $(if ((Get-Random -Maximum 2) -eq 0) { -1 } else { 1 })
            }
        }
    }
    $p.Dx = [Math]::Max(30.0, [Math]::Min($w - 30, $p.Dx))
    $Pet.X = $f.Left + $p.Dx
    $Pet.Y = $f.Top + 2 * $Scale + (1 - $p.S) * 12 * $Scale
    $p.Top = $f.Top
    $Pet.Offset = 0.0
    $Pet.BlinkT -= $Dt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    if ($null -ne $p.MoveTo) { Set-Frame $(if ([int]([Math]::Floor($Pet.AnimT / 0.18)) % 2) { 'walkA' } else { 'walkB' }) }
    else { Set-Frame $(if ($Pet.BlinkT -lt 0.15) { 'blink' } else { 'stand' }) }
}

function Start-Peek {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $hw = $SpriteW * $Scale / 2
    $edges = New-Object System.Collections.ArrayList
    $h = [ClaudePet.Native]::ForegroundCandidate([uint32]$PID)
    if (-not $script:PeekBush -and $h -ne [IntPtr]::Zero -and -not [ClaudePet.Native]::IsZoomed($h)) {
        $f = Get-WindowFrame $h
        if ($f) {
            $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) ($f.Top + 5)
            if (($f.Right - $f.Left) -ge 260 -and $f.Top -gt $mwa.Top + 40 -and $f.Top -lt $mwa.Bottom - 200) { return Start-PeekTop $h $f }
        }
    }
    if (-not $script:PeekBush) { return $false }
    if (-not $script:PeekBush -and $h -ne [IntPtr]::Zero) {
        $f = Get-WindowFrame $h
        $cands = @()
        if ($f) {
            foreach ($c in @(@{ X = $f.Left; Side = -1; Which = 'L' }, @{ X = $f.Right; Side = 1; Which = 'R' })) {
                $px = $c.X + $c.Side * 3 * $hw
                $cw = Get-WorkArea $px ($f.Bottom - 40)
                if ($px -lt $cw.Left -or $px -gt $cw.Right -or $f.Bottom -lt $cw.Bottom - 30 -or $f.Top -gt $cw.Bottom - 200) { continue }
                $iw = Get-WorkArea ($c.X - $c.Side * 30) ($f.Bottom - 40)
                if ($iw.Left -ne $cw.Left -or $iw.Top -ne $cw.Top) { continue }
                $c.Wa = $cw
                $cands += $c
            }
        }
        if ($cands.Count) {
            $e = $cands | Sort-Object { [Math]::Abs($_.X - $Pet.X) } | Select-Object -First 1
            $mwa = $e.Wa
            $s0 = ($e.Side * ($Pet.X - $e.X) + $hw) / (2 * $hw)
            $far = $mwa.Left -ne $wa.Left -or $mwa.Top -ne $wa.Top -or $s0 -lt 1 -or ($s0 - 1) * 2 * $hw -gt 300
            $Pet.Peek = @{ Edge = [double]$e.X; Side = $e.Side; H = $h; Which = $e.Which; S = $(if ($far) { 1.2 } else { $s0 }); Target = 0.0; Hold = 1.0 + (Get-Random -Maximum 10) / 10
                T = 0.0; Dur = [double](Get-Random -Minimum 25 -Maximum 40); Out = $false; Shy = $false; Floor = $mwa.Bottom; Bush = $false; Wa = $mwa }
            $Pet.Activity = ''
            $Pet.Move = ''
            Hide-Sign
            Set-Layout 'center'
            $uiZzz.Visibility = 'Collapsed'
            if ($far) { $Pet.Mode = 'travel'; Start-Arrive ($e.X - $e.Side * $hw + $e.Side * 2.4 * $hw) $mwa.Bottom 'peek' } else { $Pet.Mode = 'peek' }
            return $true
        }
    }
    $n = Get-WorkArea ($wa.Left - 5) ($wa.Bottom - 50)
    if ($n.Left -eq $wa.Left -and $n.Top -eq $wa.Top) { [void]$edges.Add(@{ X = $wa.Left; Side = 1; H = $null }) }
    $n = Get-WorkArea ($wa.Right + 5) ($wa.Bottom - 50)
    if ($n.Left -eq $wa.Left -and $n.Top -eq $wa.Top) { [void]$edges.Add(@{ X = $wa.Right; Side = -1; H = $null }) }
    $best = $null
    foreach ($e in $edges) {
        $e.S = ($e.Side * ($Pet.X - $e.X) + $hw) / (2 * $hw)
        if ($e.S -lt 1 -or ($e.S - 1) * 2 * $hw -gt 450) { continue }
        if (-not $best -or $e.S -lt $best.S) { $best = $e }
    }
    $bush = $false
    if (-not $best -or $script:PeekBush) {
        $script:PeekBush = $false
        $bw = 20 * $Scale
        $side = if ((Get-Random -Maximum 2) -eq 0) { -1 } else { 1 }
        if ($Pet.X + $side * ($hw + $bw + 10) -gt $wa.Right - 10 -or $Pet.X + $side * ($hw + $bw + 10) -lt $wa.Left + 10) { $side = -$side }
        $best = @{ X = $Pet.X + $side * ($hw + 6); Side = -$side; H = $null }
        $best.S = ($best.Side * ($Pet.X - $best.X) + $hw) / (2 * $hw)
        $bush = $true
    }
    $Pet.Peek = @{ Edge = [double]$best.X; Side = $best.Side; H = $best.H; Which = $best.Which; S = $best.S; Target = 0.0; Hold = 1.5 + (Get-Random -Maximum 15) / 10
        T = 0.0; Dur = [double](Get-Random -Minimum 25 -Maximum 40); Out = $false; Shy = $false; Floor = $wa.Bottom; Bush = $bush; Wa = $wa }
    $Pet.Activity = ''
    $Pet.Move = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'peek'
    $true
}

function Step-Peek([double]$Dt) {
    $p = $Pet.Peek
    if (-not $p) { $Pet.Mode = 'return'; return }
    if ($p.Vertical) { Step-PeekTop $Dt; return }
    $hw = $SpriteW * $Scale / 2
    $p.T += $Dt
    if ($p.H) {
        $f = Get-WindowFrame $p.H
        if (-not $f -or [ClaudePet.Native]::IsIconic($p.H)) { $Pet.Peek = $null; $Pet.Mode = 'return'; return }
        $p.Edge = if ($p.Which -eq 'L') { $f.Left } else { $f.Right }
    }
    if ((Test-Hover) -and $p.Target -gt 0 -and -not $p.Out) { $p.Target = 0.0; $p.Hold = 2.5; $p.Shy = $true }
    $mult = if ($p.Shy) { 4 } elseif ($p.S -gt 1.05) { 2 } else { 1.8 }
    if ($p.Bush) {
        Show-Overlay $p.Wa
        $bw = 20 * $Scale
        [System.Windows.Controls.Canvas]::SetLeft($uiBush, $p.Edge - $p.Wa.Left - $(if ($p.Side -lt 0) { 0 } else { $bw }))
        [System.Windows.Controls.Canvas]::SetTop($uiBush, $p.Wa.Bottom - $p.Wa.Top - 12 * $Scale)
        $uiBush.Opacity = [Math]::Min(1.0, $p.T / 0.5)
        if ($uiBush.Visibility -ne 'Visible') { $uiBush.Visibility = 'Visible' }
        $script:BushFade = 1.0
    }
    $d = $p.Target - $p.S
    $step = [double]$Config.walkSpeed / (2 * $hw) * $mult * $Dt
    $moving = [Math]::Abs($d) -gt 0.0001
    if ([Math]::Abs($d) -le $step) { $p.S = $p.Target } else { $p.S += [Math]::Sign($d) * $step }
    if (-not $moving) {
        $p.Hold -= $Dt
        if ($p.Hold -le 0) {
            if ($p.Out) { $Pet.Peek = $null; $Pet.Mode = 'idle'; $Pet.Timer = 2.0; $Pet.LastChange = [DateTime]::Now; return }
            $p.Shy = $false
            if ($p.Target -gt 0) { $p.Target = 0.0; $p.Hold = 1.5 + (Get-Random -Maximum 20) / 10 }
            elseif ($p.T -gt $p.Dur) { $p.Out = $true; $p.Target = 1.3; $p.Hold = 0.0 }
            else { $p.Target = 0.3 + (Get-Random -Maximum 25) / 100; $p.Hold = 2 + (Get-Random -Maximum 25) / 10 }
        }
    }
    $Pet.X = $p.Edge - $p.Side * $hw + $p.Side * $p.S * 2 * $hw
    $Pet.Y = $p.Floor
    $Pet.Offset = 0.0
    Set-Facing $(if ($moving -and $d -lt 0) { -$p.Side } else { $p.Side })
    $Pet.BlinkT -= $Dt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    if ($moving) { Set-Frame $(if ([int]([Math]::Floor($Pet.AnimT / 0.22)) % 2) { 'walkA' } else { 'walkB' }) }
    else { Set-Frame $(if ($Pet.BlinkT -lt 0.15) { 'blink' } else { 'stand' }) }
}

function Exit-High {
    $Pet.LastChange = [DateTime]::Now
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if ($wa.Bottom - $Pet.Y -gt 250 -and (Get-Random -Maximum 100) -lt 45) {
        $Pet.Chute = @{ T = 0.0; X0 = $Pet.X; Wa = $wa }
        $Pet.Mode = 'chute'
        return
    }
    $Pet.Mode = 'return'
}

function Step-Chute([double]$Dt) {
    $c = $Pet.Chute
    if (-not $c) { $Pet.Mode = 'return'; return }
    $c.T += $Dt
    $Pet.X = [Math]::Max($c.Wa.Left + 40, [Math]::Min($c.Wa.Right - 40, $c.X0 + [Math]::Sin($c.T * 1.2) * 22))
    $Pet.Y = [Math]::Min($c.Wa.Bottom, $Pet.Y + [Math]::Min(1.0, $c.T) * 90 * $Dt)
    $Pet.Offset = 0.0
    $Pet.BlinkT -= $Dt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    Set-Frame 'stand'
    if ($Pet.Y -ge $c.Wa.Bottom) { $Pet.Chute = $null; $Pet.Mode = 'idle'; $Pet.Timer = 1.5 }
}

function Get-ClimbWindow($Wa) {
    $h = [ClaudePet.Native]::ForegroundCandidate([uint32]$PID)
    if ($h -eq [IntPtr]::Zero) { return $null }
    $f = Get-WindowFrame $h
    if (-not $f -or ($f.Right - $f.Left) -lt 300) { return $null }
    $mwa = Get-WorkArea (($f.Left + $f.Right) / 2) (($f.Top + $f.Bottom) / 2)
    if ($mwa.Left -ne $Wa.Left -or $mwa.Top -ne $Wa.Top -or $f.Top -gt $Wa.Bottom - 350) { return $null }
    $f.Top = [Math]::Max($f.Top, $Wa.Top)
    $f
}

function Start-Zip {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $f = Get-ClimbWindow $wa
    $center = ($wa.Left + $wa.Right) / 2
    if ($f) {
        $sx = if ($Pet.X -lt ($f.Left + $f.Right) / 2) { $f.Left + 40 } else { $f.Right - 40 }
        $sy = $f.Top + 4
    } else {
        $sx = [Math]::Max($wa.Left + 80, [Math]::Min($wa.Right - 80, $Pet.X))
        $sy = $wa.Top + 160
    }
    $dir = if ($sx -lt $center) { 1 } else { -1 }
    $ex = [Math]::Max($wa.Left + 60, [Math]::Min($wa.Right - 60, $sx + $dir * 800))
    if ([Math]::Abs($ex - $sx) -lt 300) { return $false }
    $ey = $wa.Bottom - 10.5 * $Scale
    $Pet.Zip = @{ Sx = $sx; Sy = $sy; Ex = $ex; Ey = $ey; T = 0.0; D = 3.6; Wa = $wa; Dir = $dir }
    Show-Overlay $wa
    $uiZipLine.X1 = $sx - $wa.Left; $uiZipLine.Y1 = $sy - $wa.Top; $uiZipLine.X2 = $ex - $wa.Left; $uiZipLine.Y2 = $ey - $wa.Top
    $uiZipPost.X1 = $ex - $wa.Left; $uiZipPost.Y1 = $ey - 8 - $wa.Top; $uiZipPost.X2 = $ex - $wa.Left; $uiZipPost.Y2 = $wa.Bottom - $wa.Top
    $uiZipLine.Visibility = 'Visible'
    $uiZipPost.Visibility = 'Visible'
    $Pet.Activity = ''
    $Pet.Mode = 'travel'
    Start-Hop $sx ($sy + 10.5 * $Scale) 'zip'
    $true
}

function Step-Zip([double]$Dt) {
    $z = $Pet.Zip
    if (-not $z) { $Pet.Mode = 'return'; return }
    $z.T += $Dt
    $u = [Math]::Min(1.0, $z.T / $z.D)
    $p = $u * $u * (1.6 - 0.6 * $u)
    $Pet.X = $z.Sx + ($z.Ex - $z.Sx) * $p
    $Pet.Y = $z.Sy + ($z.Ey - $z.Sy) * $p + 10.5 * $Scale
    $Pet.Offset = 0.0
    Set-Facing $z.Dir
    Set-Frame 'stand'
    if ($p -ge 1.0) {
        $Pet.Y = $z.Wa.Bottom
        $uiZipLine.Visibility = 'Collapsed'
        $uiZipPost.Visibility = 'Collapsed'
        $Pet.Zip = $null
        $Pet.Mode = 'idle'
        $Pet.Timer = 2.0
        Start-React 'highfive' 1.6
    }
}

function Start-Bungee {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $f = Get-ClimbWindow $wa
    if ($f) { $ax = [Math]::Max($f.Left + 60, [Math]::Min($f.Right - 60, $Pet.X)); $ay = $f.Top + 4 }
    else { $ax = $Pet.X; $ay = $wa.Top + 4 }
    $len = [Math]::Min(220.0, ($wa.Bottom - $ay - 14 * $Scale) / 1.6)
    if ($len -lt 80) { return $false }
    $Pet.Bungee = @{ Ax = $ax; Ay = $ay; L = $len; T = -1.2; Wa = $wa }
    $Pet.Activity = ''
    $Pet.Mode = 'travel'
    Start-Hop $ax ($ay + 2 * $Scale) 'bungee'
    $true
}

function Step-Bungee([double]$Dt) {
    $b = $Pet.Bungee
    if (-not $b) { $Pet.Mode = 'return'; return }
    $b.T += $Dt
    $wa = $b.Wa
    $Pet.Offset = 0.0
    if ($b.T -lt 0) {
        $Pet.X = $b.Ax
        $Pet.Y = $b.Ay + 2 * $Scale
        Set-Frame 'stand'
        return
    }
    $d = $b.L * (1 - [Math]::Exp(-0.8 * $b.T) * [Math]::Cos(4.2 * $b.T))
    $feet = $b.Ay + $d
    $Pet.X = $b.Ax + [Math]::Sin($b.T * 2.2) * 4
    $Pet.Y = $feet + 13.5 * $Scale
    Show-Overlay $wa
    $uiCord.X1 = $b.Ax - $wa.Left; $uiCord.Y1 = $b.Ay - $wa.Top; $uiCord.X2 = $Pet.X - $wa.Left; $uiCord.Y2 = $feet - $wa.Top
    if ($uiCord.Visibility -ne 'Visible') { $uiCord.Visibility = 'Visible' }
    Set-Frame 'stand'
    if ($b.T -gt 6.0) {
        $uiCord.Visibility = 'Collapsed'
        $Pet.Bungee = $null
        $Pet.Mode = 'return'
        $Pet.LastChange = [DateTime]::Now
    }
}

function Step-Seat([double]$Dt) {
    $s = $Pet.Seat
    if (-not $s) { Hide-Swing; $Pet.Mode = 'return'; return }
    $onWin = $s.H -ne [IntPtr]::Zero
    $f = if ($onWin) { Get-WindowFrame $s.H } else { $s.F }
    if (-not $f -or ($onWin -and ([ClaudePet.Native]::IsIconic($s.H) -or (Test-LostFocus $s))) -or [DateTime]::Now -gt $s.Until) { Stop-Seat; return }
    $s.T += $Dt
    Step-PerchActivity
    $target = if ($s.Kind -in 'hammock', 'net') { if ($Pet.Activity -and $Pet.Activity -ne 'sleep') { 0.2 } else { 0.32 } }
        elseif ($Pet.Activity -in 'telescope', 'fishdown', 'bubblesdown', 'plane', 'read', 'laptop', 'notepad', 'camera') { 0.15 } else { 0.32 }
    $s.Amp += ($target - $s.Amp) * [Math]::Min(1.0, $Dt * 0.5)
    $pos = Update-Swing $f ($s.Amp * [Math]::Sin($s.T * $(if ($s.Kind -in 'hammock', 'net') { 1.1 } else { 2.4 })))
    $Pet.X = $pos.X
    $Pet.Y = $pos.Y
    $Pet.Offset = 0.0
    Set-Frame $(if ([Math]::Cos($s.T * 2.4) -gt 0) { 'walkA' } else { 'walkB' })
}

$PerchActivities = @('telescope', 'telescope', 'fishdown', 'fishdown', 'bubblesdown', 'bubblesdown', 'plane', 'plane', 'wavedown',
    'read', 'icecream', 'coffee', 'music', 'balloon', 'tea', 'camera', 'poopdown')

function Step-PerchActivity {
    $now = [DateTime]::Now
    if ($Pet.Activity -and $now -ge $Pet.ActivityUntil) { Stop-PerchActivity; $Pet.NextActivity = $now.AddSeconds((Get-Random -Minimum 4 -Maximum 9)) }
    if (-not $Pet.Activity -and $now -ge $Pet.NextActivity -and -not (Test-Hover)) {
        $pool = New-Object 'System.Collections.Generic.List[string]'
        if ($Pet.Mode -eq 'seat' -and $Pet.Seat -and $Pet.Seat.Kind -in 'hammock', 'net') {
            $pool.AddRange([string[]]@('sleep', 'sleep', 'sleep', 'read', 'read', 'music', 'tea', 'telescope', 'icecream', 'phone', 'poopdown'))
        } elseif ($Pet.Mode -eq 'ledge' -and $Pet.Ledge -and $Pet.Ledge.Kind -eq 'chair') {
            $pool.AddRange([string[]]@('read', 'read', 'tea', 'coffee', 'music', 'phone', 'sleep', 'icecream'))
        } else { $pool.AddRange([string[]]$PerchActivities) }
        if (Test-AnyWorking) { $pool.AddRange([string[]]@('laptop', 'notepad', 'phone')) }
        if (Test-Evening) { $pool.AddRange([string[]]@('read', 'read', 'tea')) }
        $hidden = @($Config.hiddenAnimations)
        $pool = @($pool | Where-Object { "act:$_" -notin $hidden -and ($_ -ne 'poopdown' -or 'poopswing' -notin $hidden) })
        $fresh = @($pool | Where-Object { -not $Pet.RecentActivities -or -not $Pet.RecentActivities.Contains($_) })
        if ($fresh.Count) { $pool = $fresh }
        $Pet.Activity = if ($script:PerchForce) { $script:PerchForce } else { $pool[(Get-Random -Maximum $pool.Count)] }
        $script:PerchForce = ''
        if ($Pet.RecentActivities) { $Pet.RecentActivities.Add($Pet.Activity); if ($Pet.RecentActivities.Count -gt 8) { $Pet.RecentActivities.RemoveAt(0) } }
        $Pet.ActivityStart = $now
        $Pet.ActivityUntil = $now.AddSeconds((Get-Random -Minimum 10 -Maximum 18))
        $Pet.PlaneThrown = $false
        $Pet.FxNext = 0.0
    }
    $t = ($now - $Pet.ActivityStart).TotalSeconds
    switch ($Pet.Activity) {
        'poopdown' {
            if ($t -ge 4 -and $Pet.FxNext -lt 1) { $Pet.FxNext = 1.0; $pt = Get-SpritePoint 12 14; Add-Fx 'poop' $pt.X $pt.Y }
            elseif ($t -ge 6.5 -and $Pet.FxNext -lt 2) { $Pet.FxNext = 2.0; $pt = Get-SpritePoint 12 14; Add-Fx 'poop' $pt.X $pt.Y }
        }
        'bubblesdown' {
            if ($t -ge $Pet.FxNext) {
                $Pet.FxNext = $t + 0.3 + (Get-Random -Maximum 40) / 100
                $pt = Get-SpritePoint 21.5 12
                Add-Fx 'bubble' $pt.X $pt.Y
            }
        }
        'plane' {
            if (-not $Pet.PlaneThrown -and $t -ge 2.5) {
                $Pet.PlaneThrown = $true
                $pt = Get-SpritePoint 20 8
                Add-Fx 'plane' $pt.X $pt.Y
            }
        }
        'fishdown' {
            $tip = Get-SpritePoint 23.5 13
            $len = 110 + 40 * [Math]::Min(1.0, $t / 2) + [Math]::Sin($t * 1.7) * 6
            $high = $Pet.Mode -eq 'ledge' -and $Pet.Ledge
            if ($high) {
                if ($null -eq $Pet.FishPlan) { $Pet.FishPlan = if ((Get-Random -Maximum 100) -lt 15) { [Math]::Max(5.0, ($Pet.ActivityUntil - $Pet.ActivityStart).TotalSeconds - 4) } else { -1.0 } }
                $tip = Get-SpritePoint 23.5 4
                $len = [Math]::Min(120 + 30 * [Math]::Min(1.0, $t / 2) + [Math]::Sin($t * 1.7) * 4, $Pet.Ledge.Wa.Bottom - $tip.Y - 12)
                if ($Pet.FishPlan -gt 0 -and $t -ge $Pet.FishPlan) {
                    $len *= [Math]::Max(0.0, 1 - ($t - $Pet.FishPlan) / 1.2)
                    if ($len -lt 4) { $Pet.Caught = $true }
                }
                if ($Pet.Caught) { $uiFishLine.Visibility = 'Collapsed'; $uiHook.Visibility = 'Collapsed'; $uiHookFish.Visibility = 'Collapsed'; return }
            }
            $ox = $WebWindow.Left
            $oy = $WebWindow.Top
            $uiFishLine.X1 = $tip.X - $ox; $uiFishLine.Y1 = $tip.Y - $oy
            $uiFishLine.X2 = $tip.X - $ox + [Math]::Sin($t * 0.9) * 4; $uiFishLine.Y2 = $tip.Y - $oy + $len
            $uiFishLine.Visibility = 'Visible'
            if ($high) {
                [System.Windows.Controls.Canvas]::SetLeft($uiHook, $uiFishLine.X2 - 6)
                [System.Windows.Controls.Canvas]::SetTop($uiHook, $uiFishLine.Y2)
                $uiHook.Visibility = 'Visible'
                $uiBobber.Visibility = 'Collapsed'
                if ($Pet.FishPlan -gt 0 -and $t -ge $Pet.FishPlan) {
                    [System.Windows.Controls.Canvas]::SetLeft($uiHookFish, $uiFishLine.X2 - $uiHookFish.Width / 2)
                    [System.Windows.Controls.Canvas]::SetTop($uiHookFish, $uiFishLine.Y2 + 6)
                    $uiHookFish.Visibility = 'Visible'
                }
            } else {
                [System.Windows.Controls.Canvas]::SetLeft($uiBobber, $uiFishLine.X2 - 4)
                [System.Windows.Controls.Canvas]::SetTop($uiBobber, $uiFishLine.Y2 - 4)
                $uiBobber.Visibility = 'Visible'
            }
        }
    }
}

function Stop-PerchActivity {
    $Pet.Activity = ''
    $uiFishLine.Visibility = 'Collapsed'
    $uiBobber.Visibility = 'Collapsed'
    $uiHook.Visibility = 'Collapsed'
    $uiHookFish.Visibility = 'Collapsed'
    $Pet.FishPlan = $null
    $Pet.Caught = $false
}

function Get-SpritePoint([double]$Col, [double]$Row) {
    @{ X = $Pet.X + $Pet.Dir * ($Col + 0.5 - $SpriteW / 2) * $Scale; Y = $Pet.Y + $Scale - ($SpriteH - $Row - 0.5) * $Scale - $Pet.Bob }
}

$script:Fx = New-Object 'System.Collections.Generic.List[object]'
$script:Bits = New-Object 'System.Collections.Generic.List[object]'
$script:BitPool = New-Object 'System.Collections.Generic.Stack[object]'
$script:Squash = $null
$script:FaceX = 1.0
$script:TickDt = 0.04
$script:TickMs = 40
$script:FloorX = [double]::NaN
$script:FloorY = [double]::NaN
$script:OnFloor = $false
$script:NextGc = 300.0
$script:FastUntil = 0.0
$script:HeatMin = 0.0
$script:SceneForce = ''
$script:ActBitNext = 0.0
$script:HammerUp = 0
$script:NaughtyMark = ''

function Start-Squash([double]$Amount, [double]$Seconds) {
    if ($Config.effects) { $script:Squash = @{ T = 0.0; Dur = $Seconds; Amt = $Amount } }
}

function Add-Bit([string]$Sprite, [double]$X, [double]$Y, [double]$Vx, [double]$Vy, [double]$Gravity, [double]$Life) {
    if (-not $Config.effects -or $script:Bits.Count -ge 60) { return }
    if ($script:BitPool.Count) { $el = $script:BitPool.Pop() } else {
        $el = New-Object System.Windows.Controls.Image
        $el.Stretch = 'Fill'
        [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($el, 'NearestNeighbor')
        [void]$uiBits.Children.Add($el)
    }
    $src = $BitSprites[$Sprite]
    $el.Source = $src
    $el.Width = $src.PixelWidth * $BitPx
    $el.Height = $src.PixelHeight * $BitPx
    $el.Visibility = 'Visible'
    $script:Bits.Add(@{ El = $el; X = $X; Y = $Y; Vx = $Vx; Vy = $Vy; G = $Gravity; T = 0.0; Life = $Life })
}

function Add-Burst([string]$Kind, [double]$X, [double]$Y) {
    $script:FastUntil = $Clock.Elapsed.TotalSeconds + 1.6
    switch ($Kind) {
        'dust' {
            foreach ($s in -1, 1) {
                for ($i = 0; $i -lt 3; $i++) {
                    Add-Bit $(if ($i % 2) { 'dust' } else { 'dust2' }) ($X + $s * (5 + $i * 2) * $Scale) ($Y - $BitPx) ($s * (35 + (Get-Random -Maximum 55))) (-(15 + (Get-Random -Maximum 40))) 70 (0.3 + (Get-Random -Maximum 25) / 100)
                }
            }
        }
        'hearts' { for ($i = 0; $i -lt 3; $i++) { Add-Bit 'heart' ($X + (Get-Random -Minimum -24 -Maximum 24)) ($Y - (Get-Random -Maximum 10)) (Get-Random -Minimum -12 -Maximum 12) (-(35 + (Get-Random -Maximum 25))) -10 (0.9 + $i * 0.25) } }
        'stars' { for ($i = 0; $i -lt 6; $i++) { $a = $i * [Math]::PI / 3 + 0.3; Add-Bit 'star' $X $Y ([Math]::Cos($a) * 95) ([Math]::Sin($a) * 95 - 30) 170 0.6 } }
        'confetti' { for ($i = 0; $i -lt 18; $i++) { Add-Bit "c$(1 + $i % 5)" ($X + (Get-Random -Minimum -10 -Maximum 10)) $Y (Get-Random -Minimum -140 -Maximum 140) (-(130 + (Get-Random -Maximum 170))) 430 (1.0 + (Get-Random -Maximum 60) / 100) } }
        'snow' { for ($i = 0; $i -lt 10; $i++) { $a = $i * [Math]::PI / 5 + 0.2; Add-Bit $(if ($i % 2) { 'pxE' } else { 'dust2' }) $X $Y ([Math]::Cos($a) * (60 + (Get-Random -Maximum 50))) ([Math]::Sin($a) * 70 - 60) 380 0.7 } }
        'poop' { for ($i = 0; $i -lt 10; $i++) { $a = $i * [Math]::PI / 5 + 0.2; Add-Bit $(if ($i % 3) { 'pxM' } else { 'fly' }) $X $Y ([Math]::Cos($a) * (60 + (Get-Random -Maximum 50))) ([Math]::Sin($a) * 70 - 60) $(if ($i % 3) { 380 } else { 0 }) 0.8 } }
        'sweat' { foreach ($s in -1, 1) { Add-Bit 'drop' ($X + $s * 6 * $Scale) $Y ($s * 55) -70 320 0.5 } }
    }
}

function Step-Bits([double]$Dt) {
    for ($i = $script:Bits.Count - 1; $i -ge 0; $i--) {
        $b = $script:Bits[$i]
        $b.T += $Dt
        if ($b.T -ge $b.Life) { $b.El.Visibility = 'Collapsed'; $script:BitPool.Push($b.El); $script:Bits.RemoveAt($i); continue }
        $b.Vy += $b.G * $Dt
        $b.X += $b.Vx * $Dt
        $b.Y += $b.Vy * $Dt
        [System.Windows.Controls.Canvas]::SetLeft($b.El, [Math]::Round($b.X - $script:WinLeft - $b.El.Width / 2))
        [System.Windows.Controls.Canvas]::SetTop($b.El, [Math]::Round($b.Y - $script:WinTop - $b.El.Height / 2))
        $b.El.Opacity = [Math]::Min(1.0, ($b.Life - $b.T) / 0.3)
    }
}

function Invoke-PetGc([bool]$Log) {
    $before = [System.Diagnostics.Process]::GetCurrentProcess().PrivateMemorySize64 / 1MB
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()
    if ($Log) { Write-Log ('gc {0:N0} MB -> {1:N0} MB' -f $before, ([System.Diagnostics.Process]::GetCurrentProcess().PrivateMemorySize64 / 1MB)) }
}

function Test-OnFloor { [Math]::Abs($Pet.Y - (Get-WorkArea $Pet.X ($Pet.Y - 10)).Bottom) -lt 3 }

function Add-Fx([string]$Kind, [double]$X, [double]$Y) {
    if ($Kind -eq 'bubble') {
        $d = 9 + (Get-Random -Maximum 8)
        $el = New-Object System.Windows.Shapes.Ellipse
        $el.Width = $d
        $el.Height = $d
        $el.Stroke = New-Brush '#7FB8D8'
        $el.StrokeThickness = 1.5
        $el.Fill = New-Brush '#40CFEAF7'
        $fx = @{ El = $el; X = $X - $d / 2; Y = $Y; Vx = $Pet.Dir * (6 + (Get-Random -Maximum 14)); Vy = 22 + (Get-Random -Maximum 18); T = 0.0; Life = 4.0 + (Get-Random -Maximum 25) / 10; Seed = (Get-Random -Maximum 100) / 10 }
    } elseif ($Kind -eq 'poop') {
        $el = New-Object System.Windows.Controls.Image
        $el.Source = $ToySprites.ball
        $el.Width = 5 * $Scale
        $el.Height = 5 * $Scale
        [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($el, 'NearestNeighbor')
        $fx = @{ El = $el; X = $X - $el.Width / 2; Y = $Y; Vx = $Pet.Dir * 12; Vy = 0.0; T = 0.0; Life = 7.0; Seed = (Get-WorkArea $X $Y).Bottom - $el.Height; Landed = $false }
    } else {
        $el = New-Object System.Windows.Shapes.Polygon
        $el.Points = [System.Windows.Media.PointCollection]::Parse($(if ($Pet.Dir -gt 0) { '0,0 26,7 0,13 7,7' } else { '26,0 0,7 26,13 19,7' }))
        $el.Fill = [System.Windows.Media.Brushes]::White
        $el.Stroke = New-Brush '#9A9A9A'
        $el.StrokeThickness = 1
        $fx = @{ El = $el; X = $X - 13; Y = $Y; Vx = $Pet.Dir * 85; Vy = 20; T = 0.0; Life = 6.0; Seed = 0.0 }
    }
    $fx.Kind = $Kind
    [void]$uiFx.Children.Add($el)
    $script:Fx.Add($fx)
    Step-Fx 0.0
}

function Step-Fx([double]$Dt) {
    $ox = $WebWindow.Left
    $oy = $WebWindow.Top
    for ($i = $script:Fx.Count - 1; $i -ge 0; $i--) {
        $f = $script:Fx[$i]
        $f.T += $Dt
        if ($f.T -ge $f.Life) { [void]$uiFx.Children.Remove($f.El); $script:Fx.RemoveAt($i); continue }
        if ($f.Kind -eq 'poop') {
            if (-not $f.Landed) {
                $f.Vy += 900 * $Dt
                $f.X += $f.Vx * $Dt
                $f.Y += $f.Vy * $Dt
                if ($f.Y -ge $f.Seed) { $f.Landed = $true; $f.Y = $f.Seed + 2 * $Scale; $f.X -= 2 * $Scale; $f.El.Source = $ToySprites.flat; $f.El.Width = 9 * $Scale; $f.El.Height = 3 * $Scale }
            }
        } elseif ($f.Kind -eq 'bubble') {
            $f.Vx *= [Math]::Max(0.0, 1 - $Dt * 0.6)
            $f.X += ($f.Vx + [Math]::Sin($f.T * 2.5 + $f.Seed) * 10) * $Dt
            $f.Y += $f.Vy * $Dt
        } else {
            $f.X += $f.Vx * $Dt
            $f.Y += ($f.Vy + [Math]::Sin($f.T * 3) * 45) * $Dt
        }
        [System.Windows.Controls.Canvas]::SetLeft($f.El, $f.X - $ox)
        [System.Windows.Controls.Canvas]::SetTop($f.El, $f.Y - $oy)
        $f.El.Opacity = [Math]::Min(1.0, ($f.Life - $f.T) / 0.8)
    }
}

function Start-Hang([IntPtr]$H, $Wa, [double]$Lo, [double]$Hi) {
    $x = if ($Pet.X -ge $Lo + 80 -and $Pet.X -le $Hi - 80) { $Pet.X } else { $Lo + 80 + (Get-Random -Maximum ([int][Math]::Max(1, $Hi - $Lo - 160))) }
    $Pet.Hang = @{ H = $H; X = $x; Wa = $Wa; T = 0.0; Phase = 'up'; FromY = $Pet.Y; FromX = $Pet.X; Top = $Wa.Top + 70 + 9 * $Scale
        Until = [DateTime]::Now.AddSeconds((Get-Random -Minimum 20 -Maximum 40)) }
    $Pet.Activity = ''
    $Pet.Move = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'hang'
    $true
}

function Stop-Hang {
    $g = $Pet.Hang
    if (-not $g -or $g.Phase -eq 'down') { return }
    $g.Phase = 'down'
    $g.T = 0.0
    $g.FromY = $Pet.Y
}

function Get-Ease([double]$V) {
    $V = [Math]::Max(0.0, [Math]::Min(1.0, $V))
    (1 - [Math]::Cos([Math]::PI * $V)) / 2
}

function Step-Hang([double]$Dt) {
    $g = $Pet.Hang
    if (-not $g) { Hide-Rope; $Pet.Mode = 'return'; return }
    $g.T += $Dt
    switch ($g.Phase) {
        'up' {
            $Pet.X = $g.FromX + ($g.X - $g.FromX) * (Get-Ease ($g.T / 1.6))
            $Pet.Y = $g.FromY + ($g.Top - $g.FromY) * (Get-Ease ($g.T / 1.6))
            if ($g.T -ge 1.6) { $g.Phase = 'hang'; $g.T = 0.0 }
        }
        'hang' {
            $Pet.X = $g.X + [Math]::Sin($Pet.AnimT * 1.3) * 5
            $Pet.Y = $g.Top + [Math]::Sin($Pet.AnimT * 0.9) * 4
            $fg = [ClaudePet.Native]::GetForegroundWindow()
            if ([DateTime]::Now -gt $g.Until -or (Test-LostFocus $g)) { Stop-Hang }
        }
        'down' {
            $Pet.X = $g.X
            $Pet.Y = $g.FromY + ($g.Wa.Bottom - $g.FromY) * (Get-Ease ($g.T / 1.3))
            if ($g.T -ge 1.3) {
                Hide-Rope
                $Pet.Hang = $null
                $Pet.Mode = 'idle'
                $Pet.Timer = 2.0
                $Pet.LastChange = [DateTime]::Now
            }
        }
    }
    $Pet.Offset = 0.0
    if ($Pet.Hang) {
        $uiRope.X1 = $g.X - $g.Wa.Left
        $uiRope.Y1 = 0
        $uiRope.X2 = $Pet.X - $g.Wa.Left
        $uiRope.Y2 = $Pet.Y + $Scale - 9 * $Scale - $g.Wa.Top
        if ($uiRope.Visibility -ne 'Visible' -or -not $WebWindow.IsVisible) { Show-Rope $g.Wa }
    }
    Set-Frame 'stand'
}

function Start-Sky([string]$Kind) {
    if ($Pet.Sky) { return }
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    Show-Overlay $wa
    $w = $wa.Right - $wa.Left
    $sky = @{ Kind = $Kind; T = 0.0; Wa = $wa; Items = New-Object System.Collections.ArrayList; Dur = 8.0 }
    switch ($Kind) {
        'dragon' {
            $sky.Dir = if ((Get-Random -Maximum 2) -eq 0) { 1 } else { -1 }
            $ride = $script:DragonRide -or ((Get-Random -Maximum 100) -lt 30)
            $script:DragonRide = $false
            $px = $Pet.X - $wa.Left
            if ($ride -and $Pet.Mode -in 'idle', 'walk' -and (Test-OnFloor) -and $px -gt 120 -and $px -lt $w - 120) {
                $sky.Dir = if ($px -lt $w / 2) { 1 } else { -1 }
                $sky.Ride = 'wait'
                $Pet.Mode = 'idle'
                $Pet.Move = ''
                $Pet.Activity = ''
                $Pet.Timer = 30.0
                $Pet.NextActivity = [DateTime]::Now.AddSeconds(30)
            }
            $sky.Speed = if ($sky.Ride) { 260.0 } else { 380.0 }
            $sky.StartX = if ($sky.Dir -gt 0) { -100.0 } else { $w + 100.0 }
            $sky.Y0 = ($wa.Bottom - $wa.Top) * 0.25
            $sky.Dur = ($w + 200) / $sky.Speed
            if ($sky.Ride) {
                $sky.Tp = ($px - $sky.StartX) / ($sky.Dir * $sky.Speed)
                $dx = $sky.Dir * [Math]::Min(1200, $(if ($sky.Dir -gt 0) { $w - 140 - $px } else { $px - 140 }))
                $sky.Td = ($px + $dx - $sky.StartX) / ($sky.Dir * $sky.Speed)
                $sky.Low = ($wa.Bottom - $wa.Top) - 22 * $Scale / 3
            }
            $uiFlyer.RenderTransform.ScaleX = $sky.Dir
            $uiFlyer.Source = $DragonA
            $uiFlyer.Visibility = 'Visible'
        }
        'meteors' {
            $sky.Dur = 7.0
            for ($i = 0; $i -lt 10; $i++) {
                $line = New-Object System.Windows.Shapes.Line
                $brush = New-Object System.Windows.Media.LinearGradientBrush((New-Color '#FFFFFFFF'), (New-Color '#00FFFFFF'), (New-Object System.Windows.Point(0, 1)), (New-Object System.Windows.Point(1, 0)))
                $line.Stroke = $brush
                $line.StrokeThickness = 3
                $line.StrokeStartLineCap = 'Round'
                $line.Visibility = 'Collapsed'
                [void]$uiSky.Children.Add($line)
                [void]$sky.Items.Add(@{ El = $line; Start = $i * 0.55 + (Get-Random -Maximum 30) / 100; Dur = 0.9
                    X = 200 + (Get-Random -Maximum ([int][Math]::Max(1, $w - 100))); Y = (Get-Random -Maximum 220) })
            }
        }
        'fireworks' {
            $sky.Dur = 8.0
            $hgt = $wa.Bottom - $wa.Top
            $colors = @('#FF5A5A', '#FFD23F', '#5BE37D', '#4FA3FF', '#C77DFF', '#FF8FD1')
            for ($bi = 0; $bi -lt 7; $bi++) {
                $bx = 150 + (Get-Random -Maximum ([int][Math]::Max(1, $w - 300)))
                $by = 80 + (Get-Random -Maximum ([int][Math]::Max(1, $hgt * 0.4)))
                $col = New-Brush $colors[(Get-Random -Maximum $colors.Count)]
                $st = $bi * 0.85 + (Get-Random -Maximum 40) / 100
                $rk = New-Object System.Windows.Shapes.Ellipse
                $rk.Width = 5; $rk.Height = 5; $rk.Fill = New-Brush '#FFF3C0'; $rk.Visibility = 'Collapsed'
                [void]$uiSky.Children.Add($rk)
                [void]$sky.Items.Add(@{ El = $rk; Rocket = $true; Start = $st; X = $bx; Y = $by; Y0 = $hgt })
                for ($i = 0; $i -lt 18; $i++) {
                    $sp = New-Object System.Windows.Shapes.Ellipse
                    $sp.Width = 6; $sp.Height = 6; $sp.Fill = $col; $sp.Visibility = 'Collapsed'
                    [void]$uiSky.Children.Add($sp)
                    [void]$sky.Items.Add(@{ El = $sp; Rocket = $false; Start = $st + 0.7; X = $bx; Y = $by; A = 2 * [Math]::PI * $i / 18; V = 100 + (Get-Random -Maximum 40) })
                }
            }
        }
        'rainbow' {
            $sky.Dur = 11.0
            $cx = [int][Math]::Max(240, [Math]::Min($w - 240, $Pet.X - $wa.Left))
            $cy = [int]($Pet.Y - $wa.Top)
            $colors = @('#E04848', '#F08A3C', '#F5D142', '#5BAA4A', '#3F7FD8', '#8E5BC2')
            for ($i = 0; $i -lt 6; $i++) {
                $r = 230 - $i * 10
                $path = New-Object System.Windows.Shapes.Path
                $path.Data = [System.Windows.Media.Geometry]::Parse("M $($cx - $r),$cy A $r,$r 0 0 1 $($cx + $r),$cy")
                $path.Stroke = New-Brush $colors[$i]
                $path.StrokeThickness = 10
                $path.Opacity = 0
                [void]$uiSky.Children.Add($path)
                [void]$sky.Items.Add(@{ El = $path })
            }
        }
    }
    $Pet.Sky = $sky
    Start-React 'lookup' ([Math]::Min(6.0, $sky.Dur))
}

function Step-DragonRide($S, [double]$X, [double]$Y) {
    switch ($S.Ride) {
        'wait' {
            if ($S.T -lt $S.Tp) { return }
            if ($Pet.Mode -in 'idle', 'walk' -and (Test-OnFloor) -and [Math]::Abs($Pet.X - $X) -lt 60) {
                Clear-Climb
                $Pet.Hop = $null
                $Pet.Activity = ''
                $Pet.Mode = 'ride'
                $S.Ride = 'ride'
                Add-Burst 'dust' $Pet.X $Pet.Y
            } else { $S.Ride = 'skip' }
        }
        'ride' {
            if ($Pet.Mode -ne 'ride') { $S.Ride = 'skip'; return }
            $Pet.X = $X - $S.Dir * 8
            $Pet.Y = $Y + 7 * $Scale
            $Pet.Offset = 0.0
            Set-Facing $S.Dir
            Set-Frame 'happy'
            if ($S.T -ge $S.Td) {
                $S.Ride = 'done'
                $Pet.Y = (Get-WorkArea $Pet.X ($Pet.Y - 10)).Bottom
                $Pet.Mode = 'idle'
                $Pet.Timer = 2.0
                $Pet.NextActivity = [DateTime]::Now.AddSeconds(20)
                Add-Burst 'dust' $Pet.X $Pet.Y
                Start-React 'highfive' 1.5
            }
        }
    }
}

function Step-Sky([double]$Dt) {
    $s = $Pet.Sky
    if (-not $s) { return }
    $s.T += $Dt
    $wa = $s.Wa
    switch ($s.Kind) {
        'dragon' {
            $x = $s.StartX + $s.Dir * $s.Speed * $s.T
            $y = $s.Y0 + [Math]::Sin($s.T * 2.5) * 25
            if ($s.Ride) {
                $near = [Math]::Max(0.0, 1 - [Math]::Min([Math]::Abs($s.T - $s.Tp), [Math]::Abs($s.T - $s.Td)) / 1.2)
                $near = $near * $near * (3 - 2 * $near)
                $y = $y * (1 - $near) + $s.Low * $near
                Step-DragonRide $s ($x + $wa.Left) ($y + $wa.Top)
            }
            [System.Windows.Controls.Canvas]::SetLeft($uiFlyer, $x - $uiFlyer.Width / 2)
            [System.Windows.Controls.Canvas]::SetTop($uiFlyer, $y)
            $uiFlyer.Source = if ([int]([Math]::Floor($s.T / 0.2)) % 2) { $DragonB } else { $DragonA }
            if ($Pet.Mode -eq 'idle') { Set-Facing ($x + $wa.Left - $Pet.X) }
        }
        'meteors' {
            foreach ($m in $s.Items) {
                $lt = $s.T - $m.Start
                if ($lt -lt 0 -or $lt -gt $m.Dur) { $m.El.Visibility = 'Collapsed'; continue }
                $p = $lt / $m.Dur
                $hx = $m.X - 520 * $p
                $hy = $m.Y + 300 * $p
                $m.El.X1 = $hx; $m.El.Y1 = $hy; $m.El.X2 = $hx + 90; $m.El.Y2 = $hy - 52
                $m.El.Opacity = 1 - $p * 0.6
                $m.El.Visibility = 'Visible'
            }
        }
        'fireworks' {
            foreach ($m in $s.Items) {
                $lt = $s.T - $m.Start
                $len = if ($m.Rocket) { 0.7 } else { 1.6 }
                if ($lt -lt 0 -or $lt -gt $len) { if ($m.El.Visibility -ne 'Collapsed') { $m.El.Visibility = 'Collapsed' }; continue }
                $q = $lt / $len
                if ($m.Rocket) {
                    $ex = $m.X
                    $ey = $m.Y0 + ($m.Y - $m.Y0) * (1 - (1 - $q) * (1 - $q))
                } else {
                    $r = $m.V * (1 - [Math]::Pow(1 - $q, 3))
                    $ex = $m.X + [Math]::Cos($m.A) * $r
                    $ey = $m.Y + [Math]::Sin($m.A) * $r + 40 * $q * $q
                    $m.El.Opacity = 1 - $q
                }
                [System.Windows.Controls.Canvas]::SetLeft($m.El, $ex - 3)
                [System.Windows.Controls.Canvas]::SetTop($m.El, $ey - 3)
                $m.El.Visibility = 'Visible'
            }
        }
        'rainbow' {
            $op = [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Min($s.T / 1.5, ($s.Dur - $s.T) / 1.5))) * 0.45
            foreach ($m in $s.Items) { $m.El.Opacity = $op }
        }
    }
    if ($s.T -ge $s.Dur) {
        foreach ($m in $s.Items) { $uiSky.Children.Remove($m.El) }
        $uiFlyer.Visibility = 'Collapsed'
        $Pet.Sky = $null
    }
}

function Hide-Rope { $uiRope.Visibility = 'Collapsed' }

function Start-Swing {
    if ($Pet.Hop -or $Pet.Mode -notin 'idle', 'walk', 'hold') { return $false }
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if (($wa.Right - $wa.Left) -lt 900 -or ($wa.Bottom - $wa.Top) -lt 500) { return $false }
    $x1 = if ($Pet.X -lt ($wa.Left + $wa.Right) / 2) { $wa.Right - 160 } else { $wa.Left + 160 }
    $d = $x1 - $Pet.X
    $ax = ($Pet.X + $x1) / 2
    $ay = $wa.Top + 12
    $len = ($wa.Bottom - 24 - 8 * $Scale) - $ay
    $ts = [Math]::Asin([Math]::Max(-0.9, [Math]::Min(0.9, ($Pet.X + 0.15 * $d - $ax) / $len)))
    $te = [Math]::Asin([Math]::Max(-0.9, [Math]::Min(0.9, ($x1 - 0.15 * $d - $ax) / $len)))
    $Pet.Swing = @{ Ax = $ax; Ay = $ay; Len = $len; Ts = $ts; Te = $te; P = 0.0; Dur = 1.1 + [Math]::Abs($d) / 1600; X1 = $x1; Floor = $wa.Bottom; Wa = $wa }
    $Pet.Activity = ''
    $Pet.Move = ''
    $Pet.Hint = $false
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    Start-Hop ($ax + $len * [Math]::Sin($ts)) ($ay + $len * [Math]::Cos($ts) + 8 * $Scale) 'swing' 45
    $Pet.Hop.Fly = $false
    $Pet.Hop.Spidey = $true
    $Pet.Hop.Dur = 0.45
    $true
}

function Start-Superhero {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if (($wa.Right - $wa.Left) -lt 700) { return $false }
    $x1 = if ($Pet.X -lt ($wa.Left + $wa.Right) / 2) { $wa.Right - 160 } else { $wa.Left + 160 }
    $Pet.Activity = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    Start-Hop $x1 $wa.Bottom 'idle' 200
    $Pet.Hop.Super = $true
    $Pet.Hop.Dur = 1.2 + [Math]::Abs($x1 - $Pet.X) / 700
    $true
}

function Start-Ufo {
    $Pet.Activity = ''
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $Pet.Mode = 'ufo'
    $Pet.Ufo = @{ T = 0.0 }
}

function Hide-Ufo {
    $uiUfo.Visibility = 'Collapsed'
    $uiBeam.Visibility = 'Collapsed'
}

function Step-Ufo([double]$Dt) {
    $u = $Pet.Ufo
    if (-not $u) { $Pet.Mode = 'idle'; Hide-Ufo; return }
    $u.T += $Dt
    $t = $u.T
    $hover = $SpriteH * $Scale + 110
    $lift = 100.0
    $left = 0.0
    $bottom = $hover
    $opacity = 1.0
    if ($t -lt 1.2) { $bottom = $hover + (1 - $t / 1.2) * 90; $opacity = $t / 1.2 }
    elseif ($t -gt 5.9) { $k = [Math]::Min(1.0, ($t - 5.9) / 1.3); $left = $k * 500; $bottom = $hover + $k * 60; $opacity = 1 - $k }
    $uiUfo.Visibility = 'Visible'
    $uiUfo.Opacity = $opacity
    $uiUfo.Margin = [System.Windows.Thickness]::new($left, 0, 0, $bottom + [Math]::Sin($t * 3) * 3)
    $beam = $t -ge 1.2 -and $t -lt 5.6
    $uiBeam.Visibility = if ($beam) { 'Visible' } else { 'Collapsed' }
    if ($beam) { $uiBeam.Width = 10 * $Scale; $uiBeam.Height = $bottom; $uiBeam.Opacity = 0.6 + 0.4 * [Math]::Sin($t * 12) }
    $Pet.Bob = if ($t -lt 2.0) { 0.0 }
        elseif ($t -lt 4.6) { $lift * (1 - [Math]::Cos([Math]::PI * ($t - 2.0) / 2.6)) / 2 }
        elseif ($t -lt 5.6) { $lift + [Math]::Sin($t * 9) * 3 }
        elseif ($t -lt 5.85) { $lift * (1 - ($t - 5.6) / 0.25) }
        else { 0.0 }
    if ($t -gt 4.6 -and $t -lt 5.6) { Set-Facing $(if ([Math]::Sin($t * 6) -gt 0) { 1 } else { -1 }) }
    Set-Frame 'stand'
    if ($t -ge 7.2) {
        Hide-Ufo
        $Pet.Ufo = $null
        $Pet.Mode = 'idle'
        $Pet.Timer = 4.0
        Set-Mood 'dizzy' 3
    }
}

function Step-Swing([double]$Dt) {
    $s = $Pet.Swing
    if (-not $s) { $Pet.Mode = 'return'; return }
    $first = $s.P -eq 0
    $s.P = [Math]::Min(1.0, $s.P + $Dt / $s.Dur)
    $th = $s.Ts + ($s.Te - $s.Ts) * (1 - [Math]::Cos([Math]::PI * $s.P)) / 2
    $hx = $s.Ax + $s.Len * [Math]::Sin($th)
    $hy = $s.Ay + $s.Len * [Math]::Cos($th)
    Set-Facing ($s.X1 - $hx)
    $Pet.X = $hx
    $Pet.Y = $hy + 8 * $Scale
    $Pet.Offset = 0.0
    $uiRope.X1 = $s.Ax - $s.Wa.Left
    $uiRope.Y1 = $s.Ay - $s.Wa.Top
    $uiRope.X2 = $hx - $s.Wa.Left
    $uiRope.Y2 = $hy - $s.Wa.Top
    if ($first) { Show-Rope $s.Wa }
    Set-Frame 'happy'
    if ($s.P -ge 1.0) {
        Hide-Rope
        $Pet.Swing = $null
        $Pet.Mode = 'travel'
        $Pet.LastChange = [DateTime]::Now
        $Pet.LastActivity = [DateTime]::Now
        Start-Hop $s.X1 $s.Floor 'idle' 40
        $Pet.Hop.Fly = $false
        $Pet.Hop.Spidey = $true
    }
}

function Step-Pet([double]$Dt) {
    $Pet.AnimT += $Dt
    if ($Pet.Mode -ne 'idle') { $Pet.Asleep = $false }
    if ($Pet.Mode -eq 'drag') { Step-Drag $Dt; return }
    if ($Pet.Mode -eq 'throw') { Step-Throw $Dt; return }
    if ($Pet.Mode -eq 'tramp') { Step-Tramp $Dt; return }
    if ($Pet.Mode -eq 'ufo') { Step-Ufo $Dt; return }
    if ($Pet.Hop) { Step-Hop $Dt; return }
    if ($Pet.Mode -eq 'swing') { Step-Swing $Dt; return }
    if ($Pet.Mode -in 'idle', 'walk', 'hold' -and $Pet.Queue.Count -eq 0) {
        if (Test-Mood 'angry') {
            if ($Pet.Mode -eq 'hold') { Hide-Sign; $Pet.Hint = $false }
            $Pet.Mode = 'idle'
            $Pet.Move = ''
            Set-Facing ($Pet.X - (Get-MousePosition).X)
            Set-Frame 'stand'
            return
        }
        if (Test-Mood 'dizzy') {
            $Pet.Mode = 'idle'
            $Pet.Move = ''
            $Pet.Bob = [Math]::Abs([Math]::Sin($Pet.AnimT * 5)) * $Scale
            Set-Facing $(if ([Math]::Sin($Pet.AnimT * 3) -gt 0) { 1 } else { -1 })
            Set-Frame 'stand'
            return
        }
    }
    if ($Pet.Mode -eq 'alert') { Step-Alert $Dt; return }
    if ($Pet.Queue.Count -gt 0 -and -not (Test-Dnd) -and (Start-Alert)) { return }
    if ($Pet.Mode -eq 'hold') { Step-Hold; return }
    if ($Pet.Mode -eq 'dock') { Step-Dock; return }
    if ($Pet.Mode -eq 'perch') { Step-Perch $Dt; return }
    if ($Pet.Mode -eq 'peek') { Step-Peek $Dt; return }
    if ($Pet.Mode -eq 'hang') { Step-Hang $Dt; return }
    if ($Pet.Mode -eq 'seat') { Step-Seat $Dt; return }
    if ($Pet.Mode -eq 'ledge') { Step-Ledge $Dt; return }
    if ($Pet.Mode -eq 'climb') { Step-Climb $Dt; return }
    if ($Pet.Mode -eq 'bridge') { Step-Bridge $Dt; return }
    if ($Pet.Mode -eq 'zip') { Step-Zip $Dt; return }
    if ($Pet.Mode -eq 'bungee') { Step-Bungee $Dt; return }
    if ($Pet.Mode -eq 'chute') { Step-Chute $Dt; return }
    if ($Pet.Mode -eq 'ride') { return }
    if ($Pet.Mode -eq 'return' -and $Pet.Docked) { Start-Dock $true; return }
    $autoHide = [double]$Config.autoHideMinutes
    if ($autoHide -gt 0 -and $Pet.Mode -in 'idle', 'walk' -and -not (Test-Hover) -and
        ([DateTime]::Now - $Pet.LastChange).TotalMinutes -ge $autoHide) { Start-Dock $false; return }
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    if ($Pet.Mode -eq 'return' -or $Pet.Mode -eq 'travel') {
        $x = [Math]::Min($wa.Right - 40, [Math]::Max($wa.Left + 40, $Pet.X))
        if ([Math]::Abs($Pet.Y - $wa.Bottom) -gt 2 -or $x -ne $Pet.X) { Start-Hop $x $wa.Bottom 'idle' 60; return }
        $Pet.Mode = 'idle'
        $Pet.Timer = 1.5
    }
    Step-Wander $Dt $wa
}

function Start-Hold {
    $Pet.Mode = 'hold'
    $Pet.Offset = 0.0
    $Pet.HoldUntil = [DateTime]::Now.AddSeconds([double]$Config.holdSeconds)
    $Pet.LastActivity = [DateTime]::Now
    $Pet.Emote = 'heart'
    $Pet.EmoteUntil = [DateTime]::Now.AddSeconds(2.5)
    Start-Squash 0.14 0.2
    Add-Burst 'hearts' $Pet.X ($Pet.Y - 11 * $Scale)
    if (([DateTime]::Now - $Pet.LastHappyGain).TotalSeconds -gt 8) { Add-Happy 10; $Pet.LastHappyGain = [DateTime]::Now }
    $Pet.LastPetted = [DateTime]::Now
    $uiZzz.Visibility = 'Collapsed'
    Show-Summary
}

function Stop-Hold {
    $Pet.Mode = 'return'
    $Pet.Hint = $false
    Hide-Sign
    Start-Hop $Pet.X $Pet.Y 'return' 30
    $Pet.Hop.Dur = 0.4
}

function Step-Hold {
    $Pet.BlinkT -= $script:TickDt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2.5 + (Get-Random -Maximum 40) / 10 }
    Set-Frame $(if ($Pet.BlinkT -lt 0.15) { 'blink' } else { 'stand' })
    $Pet.Offset = 0.0
    if (Test-Hover) { $Pet.HoldUntil = [DateTime]::Now.AddSeconds([Math]::Max(5, [double]$Config.holdSeconds / 2)) }
    if ([DateTime]::Now -ge $Pet.HoldUntil) { Stop-Hold; return }
    if ($Pet.AnimT -ge $Pet.NextHoldRefresh -and $Pet.Hint) {
        $Pet.NextHoldRefresh = $Pet.AnimT + 1
        if ($uiSignTitle.Text -in (Tr 'sign.sessions'), (Tr 'sign.noSessions')) { Show-Summary }
    }
}

function Start-DotsPop {
    $ease = New-Object System.Windows.Media.Animation.BackEase
    $ease.EasingMode = 'EaseOut'
    $ease.Amplitude = 0.6
    $i = 0
    foreach ($dot in $uiDots.Children) {
        $scale = New-Object System.Windows.Media.ScaleTransform(0, 0)
        $dot.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0.5)
        $dot.RenderTransform = $scale
        $anim = New-Object System.Windows.Media.Animation.DoubleAnimation(0, 1, [TimeSpan]::FromMilliseconds(220))
        $anim.BeginTime = [TimeSpan]::FromMilliseconds(60 + 45 * $i)
        $anim.EasingFunction = $ease
        $scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $anim)
        $scale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $anim)
        $i++
    }
}

function Set-Layout([string]$Side) {
    if ($Pet.Layout -eq $Side) { return }
    $Pet.Layout = $Side
    $orientation = if ($Side -eq 'center') { 'Horizontal' } else { 'Vertical' }
    if ($uiDots.Orientation -ne $orientation) {
        $uiDots.Orientation = $orientation
        Update-Dots
        Start-DotsPop
    }
}

function Get-DockSpot {
    $k = $Pet.Dpi
    $scr = [System.Windows.Forms.Screen]::FromPoint((New-Object System.Drawing.Point([int]($Pet.X * $k), [int](($Pet.Y - 10) * $k))))
    $b = $scr.Bounds
    $rightOuter = -not @([System.Windows.Forms.Screen]::AllScreens | Where-Object { $_.Bounds.Left -eq $b.Right -and $_.Bounds.Top -lt $b.Bottom -and $_.Bounds.Bottom -gt $b.Top }).Count
    $leftOuter = -not @([System.Windows.Forms.Screen]::AllScreens | Where-Object { $_.Bounds.Right -eq $b.Left -and $_.Bounds.Top -lt $b.Bottom -and $_.Bounds.Bottom -gt $b.Top }).Count
    $wa = $scr.WorkingArea
    $half = $SpriteW / 2 * $Scale
    $hidden = 11 * $Scale
    if ($rightOuter) { return @{ Side = 'right'; Hidden = $hidden; X = $wa.Right / $k - $half + $hidden; Y = $wa.Bottom / $k } }
    if ($leftOuter) { return @{ Side = 'left'; Hidden = $hidden; X = $wa.Left / $k + $half - $hidden; Y = $wa.Bottom / $k } }
    @{ Side = 'right'; Hidden = 0.0; X = $wa.Right / $k - $half - 4; Y = $wa.Bottom / $k }
}

function Start-Dock([bool]$ByUser) {
    Clear-Climb
    $Pet.Docked = $ByUser
    $Pet.Hint = $false
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $spot = Get-DockSpot
    $Pet.Mode = 'travel'
    Start-Hop $spot.X $spot.Y 'dock' 50
}

function Step-Dock {
    $spot = Get-DockSpot
    $Pet.DockHidden = $spot.Hidden
    if ($Pet.Layout -ne $spot.Side) { $Pet.Layout = ''; Set-Layout $spot.Side }
    $Pet.X = $spot.X
    $Pet.Y = $spot.Y
    $Pet.Offset = 0.0
    Set-Facing $(if ($spot.Side -eq 'right') { -1 } else { 1 })
    $Pet.BlinkT -= $script:TickDt
    if ($Pet.BlinkT -lt 0) { $Pet.BlinkT = 2 + (Get-Random -Maximum 30) / 10 }
    if ($Pet.Activity -and [DateTime]::Now -ge $Pet.ActivityUntil) { $Pet.Activity = '' }
    if (-not $Pet.Activity -and [DateTime]::Now -ge $Pet.NextActivity -and -not (Test-Hover)) { Start-Activity }
    if ($Pet.Activity -eq 'music' -or (-not $Pet.Activity -and (Test-AnyWorking))) {
        $Pet.Bob = if ([Math]::Sin($Pet.AnimT * 7) -gt 0) { [double]$Scale } else { 0.0 }
    }
    Set-Frame $(if ($Pet.BlinkT -lt 0.15 -or (-not $Pet.Activity -and $Pet.BlinkT -lt 0.6)) { 'blink' } else { 'stand' })
}

function Stop-Dock {
    $Pet.Docked = $false
    $Pet.LastChange = [DateTime]::Now
    $Pet.LastActivity = [DateTime]::Now
    $Pet.Hint = $false
    Hide-Sign
    $side = $Pet.Layout
    Set-Layout 'center'
    $wa = Get-WorkArea ($Pet.X - 40) ($Pet.Y - 10)
    $x = if ($side -eq 'left') { $wa.Left + 180 } else { $wa.Right - 180 }
    Start-Hop $x $wa.Bottom 'idle' 60
}

function Invoke-PetClick {
    if ($Pet.Hop -or (Test-Mood 'angry') -or $Pet.Mode -eq 'ufo') { return }
    if ($Pet.Mode -eq 'hang') { Stop-Hang; return }
    Add-Happy 15
    $Pet.LastHappyGain = [DateTime]::Now
    $Pet.LastPetted = $Pet.LastHappyGain
    if ($Pet.Mode -eq 'perch') { $Pet.Perch = $null }
    if ($Pet.Mode -eq 'ledge' -and $Pet.Ledge) {
        $later = [DateTime]::Now.AddSeconds(45)
        if ($Pet.Ledge.Until -lt $later) { $Pet.Ledge.Until = $later }
        $Pet.Emote = 'heart'
        $Pet.EmoteUntil = [DateTime]::Now.AddSeconds(2)
        Start-Squash 0.14 0.2
        Add-Burst 'hearts' $Pet.X ($Pet.Y - 11 * $Scale)
        return
    }
    if ($Pet.Mode -eq 'seat' -and $Pet.Seat) {
        $Pet.Seat.Amp = [Math]::Min(0.6, $Pet.Seat.Amp + 0.22)
        $later = [DateTime]::Now.AddSeconds(45)
        if ($Pet.Seat.Until -lt $later) { $Pet.Seat.Until = $later }
        $Pet.Emote = 'heart'
        $Pet.EmoteUntil = [DateTime]::Now.AddSeconds(2)
        Start-Squash 0.14 0.2
        Add-Burst 'hearts' $Pet.X ($Pet.Y - 11 * $Scale)
        return
    }
    if ($Pet.Mode -in 'zip', 'bungee', 'chute', 'throw', 'tramp', 'peek', 'climb', 'bridge') { return }
    if ($Pet.Mode -eq 'dock') { Stop-Dock; return }
    if (Test-React 'wave') { Start-React 'highfive' 1.6; Add-Happy 12; $Pet.LastPetted = [DateTime]::Now; Add-Burst 'stars' ($Pet.X + $Pet.Dir * 7 * $Scale) ($Pet.Y - 9 * $Scale); return }
    if ($Pet.Mode -eq 'alert') {
        $resume = $Pet.Alert.ResumeDock
        Stop-Alert $true
        if (-not $resume) { Start-Hold }
        return
    }
    if ($Pet.Mode -eq 'hold') { Stop-Hold; return }
    Start-Hold
}

function Register-PetHotkey([IntPtr]$Hwnd) {
    $spec = [string]$Config.hotkey
    if (-not $spec) { return }
    $mods = 0x4000
    $vk = 0
    foreach ($part in ($spec -split '\+')) {
        switch -regex ($part.Trim()) {
            '^(ctrl|control)$' { $mods = $mods -bor 2 }
            '^alt$' { $mods = $mods -bor 1 }
            '^shift$' { $mods = $mods -bor 4 }
            '^win$' { $mods = $mods -bor 8 }
            '^[A-Za-z0-9]$' { $vk = [int][char]$part.Trim().ToUpper() }
            '^F([1-9]|1[0-2])$' { $vk = 0x6F + [int]$part.Trim().Substring(1) }
        }
    }
    if (-not $vk -or -not [ClaudePet.Native]::RegisterHotKey($Hwnd, 1, [uint32]$mods, [uint32]$vk)) { Write-Log "hotkey '$spec' not registered"; return }
    $src = [System.Windows.Interop.HwndSource]::FromHwnd($Hwnd)
    $src.AddHook([System.Windows.Interop.HwndSourceHook] {
        param([IntPtr]$h, [int]$msg, [IntPtr]$wp, [IntPtr]$lp, [ref]$handled)
        if ($msg -eq 0x0312) { try { Invoke-Summon } catch { Write-Log "summon: $_" } }
        [IntPtr]::Zero
    })
}

function Invoke-Summon {
    if ($Pet.Mode -in 'alert', 'drag', 'swing', 'ufo') { return }
    Clear-Climb
    $Pet.DndUntil = [DateTime]::MinValue
    if ($Pet.FullScreen) { return }
    $Pet.Docked = $false
    $Pet.Activity = ''
    $Pet.Hint = $false
    Hide-Sign
    Set-Layout 'center'
    $uiZzz.Visibility = 'Collapsed'
    $t = Get-AlertTarget
    $Pet.Mode = 'travel'
    Start-Hop $t.X $t.Y 'summon'
}

function Invoke-PetDoubleClick {
    if ($Pet.Hop) { return }
    if ($Pet.Mode -eq 'dock') { Stop-Dock; return }
    if ($Pet.Mode -eq 'alert') { Stop-Alert $true }
    Start-Dock $true
}

function New-MenuItem([string]$Header, [scriptblock]$OnClick, [bool]$Checked = $false) {
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $Header
    $item.IsChecked = $Checked
    $item.Add_Click($OnClick)
    $item
}

function New-SubMenu([string]$Header, [object[]]$Items) {
    $sub = New-Object System.Windows.Controls.MenuItem
    $sub.Header = $Header
    foreach ($i in $Items) { [void]$sub.Items.Add($i) }
    $sub
}

function New-MenuSeparator { New-Object System.Windows.Controls.Separator }

$MenuLook = [Windows.Markup.XamlReader]::Parse(@'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style x:Key="Menu" TargetType="ContextMenu">
    <Setter Property="FontFamily" Value="Segoe UI"/>
    <Setter Property="FontSize" Value="12.5"/>
    <Setter Property="Foreground" Value="#2B2118"/>
    <Setter Property="HasDropShadow" Value="False"/>
    <Setter Property="Template"><Setter.Value>
      <ControlTemplate TargetType="ContextMenu">
        <Border Background="#FFFDF8" BorderBrush="#D97757" BorderThickness="1.5" CornerRadius="10" Padding="0,5" Margin="0,0,10,10" MinWidth="200">
          <Border.Effect><DropShadowEffect BlurRadius="10" ShadowDepth="2" Opacity="0.3"/></Border.Effect>
          <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
        </Border>
      </ControlTemplate>
    </Setter.Value></Setter>
  </Style>
  <Style x:Key="Item" TargetType="MenuItem">
    <Setter Property="Foreground" Value="#2B2118"/>
    <Setter Property="Template"><Setter.Value>
      <ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" CornerRadius="6" Padding="6,5,8,5" Margin="5,0" Background="Transparent">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="20"/><ColumnDefinition Width="*"/><ColumnDefinition Width="18"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="Check" Text="&#x2713;" Visibility="Hidden" Foreground="#D97757" FontWeight="Bold" VerticalAlignment="Center"/>
            <ContentPresenter Grid.Column="1" ContentSource="Header" RecognizesAccessKey="False" VerticalAlignment="Center"/>
            <TextBlock x:Name="Arrow" Grid.Column="2" Text="&#x203A;" Visibility="Hidden" Foreground="#A39A93" FontSize="15" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,-3,0,0"/>
            <Popup x:Name="PART_Popup" Placement="Right" HorizontalOffset="4" VerticalOffset="-6" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade"
                   IsOpen="{Binding IsSubmenuOpen, RelativeSource={RelativeSource TemplatedParent}}">
              <Border Background="#FFFDF8" BorderBrush="#D97757" BorderThickness="1.5" CornerRadius="10" Padding="0,5" Margin="0,0,10,10" MinWidth="180">
                <Border.Effect><DropShadowEffect BlurRadius="10" ShadowDepth="2" Opacity="0.3"/></Border.Effect>
                <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
              </Border>
            </Popup>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="Check" Property="Visibility" Value="Visible"/></Trigger>
          <Trigger Property="Role" Value="SubmenuHeader"><Setter TargetName="Arrow" Property="Visibility" Value="Visible"/></Trigger>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="#FBE7DE"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Foreground" Value="#B0A59D"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value></Setter>
  </Style>
  <Style x:Key="Sep" TargetType="Separator">
    <Setter Property="Template"><Setter.Value>
      <ControlTemplate TargetType="Separator"><Border Height="1" Background="#EADFD6" Margin="12,4"/></ControlTemplate>
    </Setter.Value></Setter>
  </Style>
</ResourceDictionary>
'@)

function Set-MenuLook($Menu) {
    $Menu.Style = $MenuLook['Menu']
    $stack = New-Object System.Collections.Stack
    foreach ($i in $Menu.Items) { $stack.Push($i) }
    while ($stack.Count) {
        $i = $stack.Pop()
        if ($i -is [System.Windows.Controls.Separator]) { $i.Style = $MenuLook['Sep'] }
        elseif ($i -is [System.Windows.Controls.MenuItem]) { $i.Style = $MenuLook['Item']; foreach ($c in $i.Items) { $stack.Push($c) } }
    }
}

function New-MenuTitle([string]$Text) {
    $item = New-Object System.Windows.Controls.MenuItem
    $tb = New-SignText $Text 13 '#2B2118'
    $tb.FontWeight = 'SemiBold'
    $item.Header = $tb
    $item.IsHitTestVisible = $false
    $item.Focusable = $false
    $item
}


$StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Claude pet.lnk'

function Set-Autostart([bool]$On) {
    try {
        if ($On) {
            $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($StartupLink)
            $sc.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
            $sc.Arguments = '"' + (Join-Path $Base 'launch.vbs') + '"'
            $sc.WorkingDirectory = $Base
            $sc.Save()
        } elseif (Test-Path -LiteralPath $StartupLink) { Remove-Item -LiteralPath $StartupLink -Force }
    } catch { Write-Log "autostart: $_" }
}

function Show-PetMenu {
    $menu = New-Object System.Windows.Controls.ContextMenu
    [void]$menu.Items.Add((New-MenuTitle "Claude pet   $(Get-HappyHearts)"))
    [void]$menu.Items.Add((New-MenuSeparator))
    $found = @($RareInfo.Keys | Where-Object { $script:RareSeen[$_] }).Count
    $rares = foreach ($key in $RareInfo.Keys) {
        if ($script:RareSeen[$key]) {
            $item = New-MenuItem "$(Tr $RareInfo[$key]) ($($script:RareSeen[$key])×)" { [void](Start-Rare $this.Tag) }
            $item.Tag = $key
        } else {
            $item = New-MenuItem $(if ($key -in 'halloween', 'santa', 'birthday') { Tr 'menu.rareSeasonal' } else { '???' }) { }
            $item.IsEnabled = $false
        }
        $item
    }
    $giftFound = @($GiftInfo.Keys | Where-Object { $script:GiftSeen[$_] }).Count
    $gifts = foreach ($key in $GiftInfo.Keys) {
        if ($script:GiftSeen[$key]) {
            $item = New-MenuItem "$(Tr $GiftInfo[$key]) ($($script:GiftSeen[$key])×)" { Request-Animation "gift:$($this.Tag)" }
            $item.Tag = $key
        } else {
            $item = New-MenuItem '???' { }
            $item.IsEnabled = $false
        }
        $item
    }
    [void]$menu.Items.Add((New-AnimMenu @((New-SubMenu (Tr 'menu.rarities' $found $RareInfo.Count) @($rares)), (New-SubMenu (Tr 'menu.gifts' $giftFound $GiftInfo.Count) @($gifts)))))
    [void]$menu.Items.Add((New-SubMenu (Tr 'menu.alerts') @(
        (New-MenuItem (Tr 'menu.runAttention') { $Config.runTo = 'attention'; Save-Config } ($Config.runTo -eq 'attention')),
        (New-MenuItem (Tr 'menu.runAll') { $Config.runTo = 'all'; Save-Config } ($Config.runTo -eq 'all')),
        (New-MenuItem (Tr 'menu.runNever') { $Config.runTo = 'never'; Save-Config } ($Config.runTo -eq 'never')),
        (New-MenuSeparator),
        (New-MenuItem (Tr 'menu.toMouse') { $Config.alertPosition = 'mouse'; Save-Config } ($Config.alertPosition -eq 'mouse')),
        (New-MenuItem (Tr 'menu.toCorner') { $Config.alertPosition = 'corner'; Save-Config } ($Config.alertPosition -eq 'corner')),
        (New-MenuSeparator),
        (New-MenuItem (Tr 'menu.alertPermission') { $Config.alertOnPermission = -not $Config.alertOnPermission; Save-Config } ([bool]$Config.alertOnPermission)),
        (New-MenuItem (Tr 'menu.sound') { $Config.sound = -not $Config.sound; Save-Config } ([bool]$Config.sound)),
        (New-MenuItem (Tr 'menu.nudge') { $Config.nudgeMinutes = if ([double]$Config.nudgeMinutes -gt 0) { 0 } else { 5 }; Save-Config } ([double]$Config.nudgeMinutes -gt 0)),
        (New-MenuItem (Tr 'menu.doneSummary') { $Config.showDoneSummary = -not $Config.showDoneSummary; Save-Config } ([bool]$Config.showDoneSummary)),
        (New-MenuSeparator),
        (New-MenuItem (Tr 'menu.testAlert') { [void]$Pet.Queue.Add(@{ Id = 'demo'; Kind = 'demo'; Name = (Tr 'session.demo'); Leaf = 'my-project' }) })
    )))
    [void]$menu.Items.Add((New-SubMenu (Tr 'menu.look') @(
        (New-MenuItem (Tr 'menu.hints') { $Config.showHints = -not $Config.showHints; Save-Config } ([bool]$Config.showHints)),
        (New-MenuItem (Tr 'menu.effects') { $Config.effects = -not $Config.effects; Save-Config } ([bool]$Config.effects)),
        (New-MenuItem (Tr 'menu.groupDots') { $Config.repoColors = -not $Config.repoColors; Save-Config; $script:DotsDirty = $true } ([bool]$Config.repoColors)),
        (New-MenuItem (Tr 'menu.typing') { $Config.reactToTyping = -not $Config.reactToTyping; Save-Config } ([bool]$Config.reactToTyping)),
        (New-MenuItem (Tr 'menu.perch') { $Config.perchOnWindows = -not $Config.perchOnWindows; Save-Config } ([bool]$Config.perchOnWindows)),
        (New-MenuItem (Tr 'menu.fullscreen') { $Config.hideOnFullscreen = -not $Config.hideOnFullscreen; Save-Config } ([bool]$Config.hideOnFullscreen))
    )))
    $hotkey = if ($Config.hotkey) { Tr 'menu.hotkey' $Config.hotkey } else { Tr 'menu.hotkeyOff' }
    $hotkeyItem = New-MenuItem $hotkey { }
    $hotkeyItem.IsEnabled = $false
    $langs = foreach ($code in (Get-Languages).GetEnumerator()) {
        $li = New-MenuItem $code.Value {
            $Config.language = [string]$this.Tag
            Save-Config
            Import-Lang
            if ($uiSign.Visibility -eq 'Visible' -and $Pet.Mode -ne 'alert') { Show-Summary }
        } ($Config.language -eq $code.Key)
        $li.Tag = $code.Key
        $li
    }
    [void]$menu.Items.Add((New-SubMenu (Tr 'menu.language') @($langs)))
    $versionItem = New-MenuItem (Tr 'menu.version' $PetVersion) { }
    $versionItem.IsEnabled = $false
    $sys = @(
        (New-MenuItem (Tr 'menu.autostart') { Set-Autostart (-not (Test-Path -LiteralPath $StartupLink)) } (Test-Path -LiteralPath $StartupLink)),
        $hotkeyItem,
        (New-MenuItem (Tr 'menu.openConfig') { Start-Process notepad.exe -ArgumentList "`"$ConfigFile`"" })
    )
    $sys += New-MenuItem (Tr 'menu.devMode') { $Config.devMode = -not $Config.devMode; Save-Config; $script:DotsDirty = $true } ([bool]$Config.devMode)
    if ($script:Upd) { $sys += New-MenuItem (Tr 'menu.checkUpdates') { $Config.checkUpdates = -not $Config.checkUpdates; Save-Config } ([bool]$Config.checkUpdates) }
    $sys += $versionItem
    [void]$menu.Items.Add((New-SubMenu (Tr 'menu.system') $sys))
    [void]$menu.Items.Add((New-MenuSeparator))
    if ([DateTime]::Now -lt $Pet.DndUntil) {
        [void]$menu.Items.Add((New-MenuItem (Tr 'menu.dndOff' $Pet.DndUntil.ToString('HH:mm')) { $Pet.DndUntil = [DateTime]::MinValue }))
    } else {
        [void]$menu.Items.Add((New-MenuItem (Tr 'menu.dnd') { $Pet.DndUntil = [DateTime]::Now.AddHours(1); if ($Pet.Mode -in 'idle', 'walk', 'hold') { Start-Dock $false } }))
    }
    [void]$menu.Items.Add((New-MenuItem (Tr 'menu.markSeen') {
        foreach ($ses in @($Sessions.Values)) { if ($ses.State -eq 'done') { Set-State $ses 'idle' } }
    }))
    [void]$menu.Items.Add((New-MenuItem (Tr 'menu.quit') { $Window.Close() }))
    $menu.PlacementTarget = $uiPet
    Set-MenuLook $menu
    $menu.IsOpen = $true
    $script:OpenMenu = $menu
    $script:MenuOpenedAt = $Clock.Elapsed.TotalSeconds
}

$uiPet.Add_MouseLeftButtonDown({
    param($sender, $e)
    $now = [DateTime]::Now
    $Pet.Clicks = @($Pet.Clicks | Where-Object { ($now - $_).TotalSeconds -lt 3 }) + $now
    if ($Pet.Clicks.Count -ge 6 -and -not (Test-Mood 'angry')) {
        Set-Mood 'angry' 7
        $Pet.Clicks = @()
        $Pet.PendingClick = -1.0
        $Pet.SuppressUp = $true
        if ($Pet.Mode -eq 'hold') { $Pet.Mode = 'idle' }
        $Pet.Hint = $false
        Hide-Sign
        return
    }
    if (Test-Mood 'angry') { $Pet.SuppressUp = $true; return }
    if ($e.ClickCount -ge 2) { $Pet.PendingClick = -1.0; $Pet.SuppressUp = $true; Invoke-PetDoubleClick; return }
    $Pet.DragStart = Get-MousePosition
    $Pet.DragLast = $Pet.DragStart
    $Pet.DragDist = 0.0
    $Pet.DragOrigin = @{ X = $Pet.X; Y = $Pet.Y - $Pet.Offset }
    [void]$uiPet.CaptureMouse()
})
$uiPet.Add_MouseMove({
    param($sender, $e)
    if (-not $Pet.DragStart -or $e.LeftButton -ne 'Pressed') { return }
    $m = Get-MousePosition
    $dx = $m.X - $Pet.DragStart.X
    $dy = $m.Y - $Pet.DragStart.Y
    if (-not $Pet.Dragging) {
        if ([Math]::Abs($dx) + [Math]::Abs($dy) -lt 6) { return }
        $Pet.Dragging = $true
        $Pet.PendingClick = -1.0
        if ($Pet.Mode -eq 'alert') { Stop-Alert $true }
        $Pet.Hop = $null
        $Pet.Swing = $null
        $Pet.Throw = $null
        $Pet.Chute = $null
        $Pet.Visit = $null
        $Pet.VX = 0.0
        $Pet.VY = 0.0
        $Pet.Ufo = $null
        Hide-Ufo
        Clear-Climb
        Hide-Rope
        $Pet.Docked = $false
        $Pet.Hint = $false
        Hide-Sign
        $uiZzz.Visibility = 'Collapsed'
        Set-Layout 'center'
        $Pet.Mode = 'drag'
        $Pet.GrabDX = $Pet.DragOrigin.X - $Pet.DragStart.X
        $Pet.GrabDY = $Pet.DragOrigin.Y - $Pet.DragStart.Y
        $Pet.LastM = $null
        Set-Frame 'happy'
    }
    $Pet.DragDist += [Math]::Abs($m.X - $Pet.DragLast.X) + [Math]::Abs($m.Y - $Pet.DragLast.Y)
    $Pet.DragLast = $m
    $Pet.Offset = 0.0
})
$uiPet.Add_MouseLeftButtonUp({
    $Pet.DragStart = $null
    $uiPet.ReleaseMouseCapture()
    if ($Pet.Dragging) {
        $Pet.Dragging = $false
        $Pet.LastChange = [DateTime]::Now
        $Pet.LastActivity = [DateTime]::Now
        if ([Math]::Sqrt($Pet.VX * $Pet.VX + $Pet.VY * $Pet.VY) -gt 700) { Start-Throw $Pet.VX $Pet.VY; return }
        Exit-High
        if ($Pet.DragDist -gt 2500) { Set-Mood 'dizzy' 4.5 }
        return
    }
    if ($Pet.SuppressUp) { $Pet.SuppressUp = $false; return }
    $Pet.PendingClick = $Pet.AnimT + 0.3
})
$uiPet.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; Hide-Hint; Show-PetMenu })
$uiPet.Add_MouseEnter({ Show-Summary })
$uiPet.Add_MouseLeave({ Hide-Hint })
$Window.Add_MouseEnter({ $Pet.Hover = $true })
$Window.Add_MouseLeave({ $Pet.Hover = $false; $Pet.HoverGrace = [DateTime]::Now.AddSeconds(1.5) })
$uiSign.Add_MouseLeftButtonUp({ Invoke-PetClick })

$WebWindow = [Windows.Markup.XamlReader]::Parse(@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude pet web" WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True"
        ShowInTaskbar="False" ShowActivated="False" Focusable="False" IsHitTestVisible="False" ResizeMode="NoResize"
        Left="-3000" Top="-3000" Width="10" Height="10">
  <Canvas x:Name="Sky"><Line x:Name="Rope" Stroke="#B8B8B8" StrokeThickness="2"/>
    <Line x:Name="SwingL" Stroke="#7A5238" StrokeThickness="2.5" Visibility="Collapsed"/>
    <Line x:Name="SwingR" Stroke="#7A5238" StrokeThickness="2.5" Visibility="Collapsed"/>
    <Rectangle x:Name="SwingSeat" Width="74" Height="7" Fill="#A0663A" Stroke="#5C3A1E" StrokeThickness="1.5" RadiusX="2" RadiusY="2" Visibility="Collapsed"/>
    <Line x:Name="FishLine" Stroke="#9A9A9A" StrokeThickness="1" Visibility="Collapsed"/>
    <Path x:Name="Hook" Data="M 6,0 L 6,7 A 3,3 0 0 1 0,7 L 0,5" Stroke="#BDBDBD" StrokeThickness="1.5" Visibility="Collapsed"/>
    <Image x:Name="HookFish" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor"/>
    <Ellipse x:Name="Bobber" Width="8" Height="8" Fill="#E04848" Stroke="#FFFFFF" StrokeThickness="1" Visibility="Collapsed"/>
    <Line x:Name="ZipLine" Stroke="#555555" StrokeThickness="2" Visibility="Collapsed"/>
    <Line x:Name="ZipPost" Stroke="#7A5238" StrokeThickness="5" Visibility="Collapsed"/>
    <Line x:Name="Cord" Stroke="#E04848" StrokeThickness="3" Visibility="Collapsed"/>
    <Path x:Name="Net" Stroke="#D8C8A8" StrokeThickness="1" Opacity="0.9" Visibility="Collapsed"/>
    <Path x:Name="NetEdge" Stroke="#B89A6A" StrokeThickness="2.5" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Visibility="Collapsed"/>
    <Path x:Name="Bridge" Stroke="#8A5A3B" StrokeThickness="2.5" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Visibility="Collapsed"/>
    <Canvas x:Name="Spot" Visibility="Collapsed">
      <Ellipse x:Name="Glow" Width="160" Height="160" Visibility="Collapsed"><Ellipse.Fill><RadialGradientBrush><GradientStop Color="#70FFD27A" Offset="0"/><GradientStop Color="#00FFD27A" Offset="1"/></RadialGradientBrush></Ellipse.Fill></Ellipse>
      <Image x:Name="Ledge" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" RenderTransformOrigin="0.5,0.5"/>
      <Image x:Name="Chair" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" RenderTransformOrigin="0.5,1"/>
      <Image x:Name="Lamp" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor"/>
    </Canvas>
    <Path x:Name="TrampLegs" Stroke="#3F7FD8" StrokeThickness="4" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Visibility="Collapsed"/>
    <Polyline x:Name="TrampMat" Stroke="#2B2B2B" StrokeThickness="4" Visibility="Collapsed"/>
    <Image x:Name="Bush" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor"/>
    <Canvas x:Name="Fx"/>
    <Image x:Name="Flyer" Visibility="Collapsed" Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" RenderTransformOrigin="0.5,0.5"/></Canvas>
</Window>
"@)
$uiRope = $WebWindow.FindName('Rope')
$uiSwingL = $WebWindow.FindName('SwingL')
$uiSwingR = $WebWindow.FindName('SwingR')
$uiSwingSeat = $WebWindow.FindName('SwingSeat')
$uiFishLine = $WebWindow.FindName('FishLine')
$uiBobber = $WebWindow.FindName('Bobber')
$uiHook = $WebWindow.FindName('Hook')
$uiHookFish = $WebWindow.FindName('HookFish')
$uiHookFish.Source = New-Sprite @('..EEE..E', '.EKEEEEE', 'EEEEEEE.', '..EEE..E')
$uiHookFish.Width = 8 * 3
$uiHookFish.Height = 4 * 3
$uiFx = $WebWindow.FindName('Fx')
$uiTrampLegs = $WebWindow.FindName('TrampLegs')
$uiTrampMat = $WebWindow.FindName('TrampMat')
$uiLedge = $WebWindow.FindName('Ledge')
$uiSpot = $WebWindow.FindName('Spot')
$uiFront = $Window.FindName('Front')
$uiBridge = $WebWindow.FindName('Bridge')
$uiNet = $WebWindow.FindName('Net')
$uiNetEdge = $WebWindow.FindName('NetEdge')
$script:BridgeFade = 0.0
$uiGlow = $WebWindow.FindName('Glow')
$uiChair = $WebWindow.FindName('Chair')
$uiChair.Source = New-Sprite @('MM..................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDM.................', 'MDMMMMMMMMMMMMMMMM..', 'MMMDDDDDDDDDDDDDDM..', '..M............M....', '..M............M....', '..M............M....', 'M.................M.', '.MMMMMMMMMMMMMMMMM..')
$uiChair.Width = 20 * $Scale
$uiChair.Height = 16 * $Scale
$uiChair.RenderTransform = New-Object System.Windows.Media.TransformGroup
$uiChair.RenderTransform.Children.Add((New-Object System.Windows.Media.ScaleTransform 1, 1))
$uiChair.RenderTransform.Children.Add((New-Object System.Windows.Media.RotateTransform 0))
$uiLamp = $WebWindow.FindName('Lamp')
$uiLamp.Source = New-Sprite @('..QQQQ..', '.QQQQQQ.', 'QQQQQQQQ', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '...MM...', '..MMMM..', '.MMMMMM.')
$uiLamp.Width = 8 * $Scale
$uiLamp.Height = 24 * $Scale
$uiFront.Source = New-Sprite @('................NN................', '...............NEEN...............', '..............NBEEBN..............', '.............NBBEEBBN.............', '............NBBBEEBBBN............', '...........NBBEE..EEBBN...........', '..........NBBBE....EBBBN..........', '.........NBBBE......EBBBN.........', '........NBBBBE......EBBBBN........', '.......NBBBBE........EBBBBN.......', '......NBBBBEE........EEBBBBN......', '.....NBBBBBE..........EBBBBBN.....', '....NBBBBBE............EBBBBBN....', '...NBBBBBBE............EBBBBBBN...', '..NBBBBBBE..............EBBBBBBN..', '.NBBBBBBEE..............EEBBBBBBN.', 'NNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNNN')
$uiFront.Width = 34 * $Scale
$uiFront.Height = 17 * $Scale
$uiFront.Margin = New-Object System.Windows.Thickness (-5 * $Scale), (-1 * $Scale), (-5 * $Scale), 0
$uiLedge.Source = New-Sprite @('MDDDDDDDDDDDDDDD', 'MMMMMMMMMMMMMMMN', 'MM....MM........', 'M....MM.........', 'M...MM..........', 'M..MM...........', 'M.MM............', 'MMM.............', 'MM..............')
$uiLedge.Width = 16 * $Scale
$uiLedge.Height = 9 * $Scale
$uiLedge.RenderTransform = New-Object System.Windows.Media.ScaleTransform 1, 1
$script:LedgeFade = 0.0
$uiBush = $WebWindow.FindName('Bush')
$script:BushFade = 0.0
$uiZipLine = $WebWindow.FindName('ZipLine')
$uiZipPost = $WebWindow.FindName('ZipPost')
$uiCord = $WebWindow.FindName('Cord')
$uiSky = $WebWindow.FindName('Sky')
$uiFlyer = $WebWindow.FindName('Flyer')
$BushSprite = New-Sprite @('......FFFF..........', '....FFVVVVFF..FFF...', '...FVVVVVVVVFFVVVF..', '..FVVVVRVVVVVVVVVVF.', '.FVVVVVVVVVVVVRVVVF.', '.FVVVVVVVVVVVVVVVVVF', 'FVVVRVVVVVVVVVVVVVVF', 'FVVVVVVVVVVVRVVVVVVF', 'FVVVVVVVVVVVVVVVVVVF', 'FVVVVVVVRVVVVVVVVVVF', '.FVVVVVVVVVVVVVVVVF.', '..FFFFFFFFFFFFFFFF..')
$uiBush.Source = $BushSprite
$uiBush.Width = 20 * $Scale
$uiBush.Height = 12 * $Scale
$DragonA = New-Sprite @('.....FF...........', '....FVVF..........', '...FVVVVF....VVV..', '..FVVVVVVF.VVVVKV.', '.VVVVVVVVVVYYVVVVR', 'VV..VVYYYYYYVV....', 'V....VV....VV.....')
$DragonB = New-Sprite @('..................', '.............VVV..', '...........VVVVKV.', '.VVVVVVVVVVYYVVVVR', 'VV.FVVYYYYYYVV....', 'V..FVVVVF..VV.....', '....FVVF..........')
$uiFlyer.Width = 18 * 8
$uiFlyer.Height = 7 * 8
$uiFlyer.RenderTransform = New-Object System.Windows.Media.ScaleTransform(1, 1)
$WebWindow.Add_SourceInitialized({
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($WebWindow)).Handle
    $script:WebHwnd = $h
    $style = [ClaudePet.Native]::GetWindowLong($h, -20)
    [void][ClaudePet.Native]::SetWindowLong($h, -20, ($style -bor 0x08000000 -bor 0x00000080 -bor 0x00000020))
})

$Window.Add_SourceInitialized({
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
    $script:Hwnd = $hwnd
    Register-PetHotkey $hwnd
    $style = [ClaudePet.Native]::GetWindowLong($hwnd, -20)
    [void][ClaudePet.Native]::SetWindowLong($hwnd, -20, ($style -bor 0x08000000 -bor 0x00000080))
})

$Window.Add_Loaded({
    $src = [System.Windows.PresentationSource]::FromVisual($Window)
    if ($src) { $Pet.Dpi = $src.CompositionTarget.TransformToDevice.M11 }
    $primary = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $Pet.X = $primary.Right / $Pet.Dpi + 30
    $Pet.Y = $primary.Bottom / $Pet.Dpi
    $Pet.TargetX = $primary.Right / $Pet.Dpi - 160
    $Pet.Mode = 'walk'
    Update-WindowPosition
})

function Invoke-PetCommand([string]$what) {
    if ($what -like 'say:*') { $s = $what.Substring(4) -split '\|', 2; Show-Sign $s[0] $(if ($s.Count -gt 1) { $s[1] } else { '' }) '#5B9BD5'; $Pet.Hint = $false }
    elseif ($what -like 'anim:*') { Request-Animation $what.Substring(5) }
    elseif ($what -eq 'update') { if ($script:Upd) { $script:Upd.Next = [DateTime]::Now } }
    elseif ($what -eq 'hide') { Hide-Sign }
    elseif ($what -eq 'hold') { Start-Hold }
    elseif ($what -eq 'dock') { Start-Dock $true }
    elseif ($what -eq 'undock') { Stop-Dock }
    elseif ($what -like 'lang:*') { $Config.language = $what.Substring(5); Save-Config; Import-Lang; if ($uiSign.Visibility -eq 'Visible' -and $Pet.Mode -ne 'alert') { Show-Summary } }
    elseif ($what -eq 'menu') { Hide-Hint; Show-PetMenu }
    elseif ($what -like 'hint:*') { $v = @(Get-VisibleSessions); Show-SessionHint $v[[int]$what.Substring(5)].Id }
    elseif ($what -like 'evening:*') { $script:ForceEvening = $what -eq 'evening:1' }
    elseif ($what -like 'arrive:*') { $script:ArriveForce = $what.Substring(7) }
    elseif ($what -like 'throw:*') {
        $v = $what.Substring(6).Split(',')
        $script:ThrowForce = if ($v.Count -gt 2) { $v[2] } else { '' }
        if ($script:ThrowForce -eq 'tramp') { $script:ThrowForce = 'fall'; $script:ThrowTramp = $true }
        Clear-Climb; $Pet.Hop = $null
        Start-Throw ([double]$v[0]) ([double]$v[1])
    }
    elseif ($what -eq 'winhop') { $script:HopForce = $true; if ($Pet.Perch) { $Pet.Perch.Until = [DateTime]::Now } }
    elseif ($what -eq 'land') { Clear-Climb; $Pet.Hop = $null; $Pet.Mode = 'return' }
    elseif ($what -like 'demo:*') { $script:Demo = $what -eq 'demo:1'; if ($script:Demo) { $Pet.NextRare = [DateTime]::Now.AddHours(1); $Pet.NextPerch = [DateTime]::Now.AddHours(1) } }
    elseif ($what -eq 'gc') { Invoke-PetGc $true }
    elseif ($what -like 'burst:*') { Add-Burst $what.Substring(6) $Pet.X ($Pet.Y - 9 * $Scale); Start-Squash 0.26 0.24 }
    elseif ($what -like 'react:*') { Start-React $what.Substring(6) 3 }
    elseif ($what -like 'move:*') { $Pet.Activity = ''; $Pet.Mode = 'walk'; $Pet.Move = $what.Substring(5); $Pet.MoveStartX = $Pet.X; $Pet.TargetX = $Pet.X + $(if ($Pet.X -gt 900) { -400 } else { 400 }) }
    elseif ($what -eq 'perch') { Write-Log "perch $(Test-StartPerch (Get-WorkArea $Pet.X ($Pet.Y - 10)) $true)" }
    elseif ($what -like 'rest*') { $q = $what -split ':'; [void](Start-Rest $(if ($q.Count -gt 1) { $q[1] } else { '' }) $(if ($q.Count -gt 2) { $q[2] } else { '' })) }
    elseif ($what -like 'perch:*') { Write-Log "perch $(Test-StartPerch (Get-WorkArea $Pet.X ($Pet.Y - 10)) $true $what.Substring(6))" }
    elseif ($what -like 'pact:*') { Stop-PerchActivity; $Pet.NextActivity = [DateTime]::Now; $script:PerchForce = $what.Substring(5) }
    elseif ($what -like 'scene:*') {
        $script:SceneForce = $what.Substring(6)
        $Pet.ForceActivity = switch -Regex ($script:SceneForce) {
            '^(idea|error|stretch|plain|dual)$' { 'laptop'; break }
            '^(relax|buzz|hot)$' { 'coffee'; break }
            '^(ballad|rock|snap)$' { 'guitar'; break }
            '^(eureka|boom)$' { 'science'; break }
            default { 'cook' }
        }
        $Pet.Activity = ''; $Pet.NextActivity = [DateTime]::Now
    }
    elseif ($what -eq 'groupdone') { Add-Burst 'confetti' $Pet.X ($Pet.Y - 9 * $Scale); Add-Burst 'confetti' ($Pet.X - 9 * $Scale) ($Pet.Y - 12 * $Scale); Add-Burst 'confetti' ($Pet.X + 9 * $Scale) ($Pet.Y - 12 * $Scale); Add-Burst 'stars' $Pet.X ($Pet.Y - 14 * $Scale); Start-Squash 0.22 0.3 }
    elseif ($what -eq 'scenedone') { if ($Pet.Scene -and $Pet.Scene.Act -eq 'laptop') { Set-SceneTail @('ok', 'close') @(2.4, 0.9) } }
    elseif ($what -like 'toy:*') { New-Toy $what.Substring(4) }
    elseif ($what -eq 'dragonride') { $script:DragonRide = $true; [void](Start-Rare 'dragon') }
    elseif ($what -eq 'toyback') { Start-ThrowBack }
    elseif ($what -like 'tidy:*') { Remove-Toy $what.Substring(5) }
    elseif ($what -like 'gift:*') { Invoke-GiftItem $what.Substring(5) }
    elseif ($what -like 'fetchthrow*') {
        if (-not $script:Fetch) { New-FetchBall }
        $f = $script:Fetch
        $v = if ($what -like 'fetchthrow:*') { $what.Substring(11).Split(',') } else { @('900', '-700') }
        $f.X = $Pet.X; $f.Y = $Pet.Y - 200; $f.Vx = [double]$v[0]; $f.Vy = [double]$v[1]; $f.Phase = 'fly'; $f.T = 0.0; $f.Want = $true; $f.Touched = [DateTime]::Now
        Set-ToyLook $FetchWin 'fetch1'
        Invoke-PetToFloor
    }
    elseif ($what -like 'toythrow*') { $k = if ($what -eq 'toythrow:gift') { 'gift' } else { 'ball' }; Set-ToyLook $ToyWin $k; $script:Toy = @{ Kind = $k; X = $Pet.X - 320; Y = $Pet.Y - 160; Vx = 900.0; Vy = 50.0; Phase = 'fly'; T = 0.0; LastM = $null; RestSince = [DateTime]::Now } }
    elseif ($what -like 'act:*') { $Pet.ForceActivity = $what.Substring(4); $Pet.Activity = ''; $Pet.NextActivity = [DateTime]::Now }
    else { $Pet.Activity = ''; [void](Start-Rare $what) }
}

$AnimCatalog = [ordered]@{
    move = @('move:', 'move:sprint', 'move:hop', 'move:sneak', 'move:skate', 'move:scooter', 'move:rollers', 'move:roll', 'move:crawl', 'move:pogo', 'move:jet', 'move:bike', 'move:rc', 'move:float')
    react = @('react:sneeze', 'react:hiccup', 'react:yawn', 'react:startle', 'react:wave', 'react:highfive', 'react:stretch', 'react:sigh', 'react:lookup')
    work = @('act:laptop', 'act:hammer', 'act:spiral', 'act:energy', 'act:debug', 'act:chart', 'act:blocks', 'act:phone', 'act:notepad', 'act:rubik', 'act:papers', 'act:science', 'act:nervous', 'act:think', 'act:idea', 'act:music', 'act:coffee', 'act:pizza', 'act:magic', 'act:lunch', 'act:trophy', 'act:party')
    free = @('act:cook', 'act:read', 'act:news', 'act:detective', 'act:shades', 'act:hat', 'act:game', 'act:ball', 'act:plant', 'act:paint', 'act:artist', 'act:exercise', 'act:jumprope', 'act:dance', 'act:rain', 'act:kite', 'act:gentleman', 'act:space', 'act:guitar', 'act:drums', 'act:trumpet', 'act:fish', 'act:bubbles', 'act:icecream', 'act:juggle', 'act:camera', 'act:umbrella', 'act:cold', 'act:sunbathe', 'act:meditate', 'act:balloon', 'act:tea', 'act:chess', 'act:gum')
    xmas = @('act:xmastree', 'act:cocoa', 'act:present', 'act:snowball', 'act:gingerbread', 'toy:snow', 'toy:gift', 'toy:snowman')
    naughty = @('act:bong', 'act:joint', 'act:weed', 'act:coke', 'act:devil', 'act:toilet', 'act:beer', 'act:fart', 'act:finger', 'act:fightclub', 'act:shrooms', 'act:puke', 'act:slots', 'poopswing', 'pigeon')
    toys = @('toy:ball', 'toy:cat', 'toy:dog')
    scene = @('scene:idea', 'scene:error', 'scene:stretch', 'scene:dual', 'scene:wok', 'scene:pancake', 'scene:soup', 'scene:pancake-bad', 'scene:relax', 'scene:buzz', 'scene:hot', 'scene:ballad', 'scene:rock', 'scene:snap', 'scene:eureka', 'scene:boom')
    window = @('perch:perch', 'perch:climb', 'spotcorner', 'perch:hang', 'peek')
    rest = @('rest:hammock', 'rest:swing', 'rest:net', 'rest:shelf')
    spot = @('spotchair', 'spottent')
    fx = @('dragonride', 'burst:confetti', 'burst:hearts', 'burst:stars', 'groupdone', 'fireworks')
}

function Request-Animation([string]$Cmd) {
    $script:PendingAnim = $Cmd
    if ($Pet.Alert) { return }
    if ($Pet.Mode -eq 'hold') { $Pet.Mode = 'idle'; $Pet.Hint = $false; Hide-Sign }
    elseif ($Pet.Mode -eq 'dock') { Stop-Dock }
    elseif ($Pet.Mode -notin 'idle', 'walk') { Clear-Climb; $Pet.Hop = $null; $Pet.Mode = 'return' }
}

function New-AnimMenu($Extra) {
    $sections = foreach ($sec in $AnimCatalog.Keys) {
        $items = foreach ($cmd in $AnimCatalog[$sec]) {
            $mi = New-MenuItem (Tr "anim.$cmd") { Request-Animation ([string]$this.Tag) }
            $mi.Tag = $cmd
            $mi
        }
        New-SubMenu (Tr "animsec.$sec") @($items)
    }
    New-SubMenu (Tr 'menu.animations') @(@($sections) + @(New-MenuSeparator) + @($Extra) + @(New-MenuSeparator) + @(New-AnimAutoMenu))
}

# Checked = the pet may start it on its own. Unchecked ones go to hiddenAnimations and can still be started by hand.
function New-AnimAutoMenu {
    $toggle = {
        $cmd = [string]$this.Tag
        $Config.hiddenAnimations = @(@($Config.hiddenAnimations | Where-Object { $_ -ne $cmd }) + @(if (-not $this.IsChecked) { $cmd }))
        Save-Config
    }
    $lists = [ordered]@{}
    foreach ($sec in $AnimCatalog.Keys) {
        $lists[$sec] = @($AnimCatalog[$sec] | Where-Object { $_ -match '^(act|rest):|^move:.' -or $_ -in 'toy:snow', 'toy:gift' -or $RareInfo.Contains($_) })
    }
    $listed = @($lists.Values | ForEach-Object { $_ })
    $lists['rare'] = @($RareInfo.Keys | Where-Object { $script:RareSeen[$_] -and $_ -notin $listed })
    $sections = foreach ($sec in $lists.Keys) {
        if (-not $lists[$sec].Count) { continue }
        $items = foreach ($cmd in $lists[$sec]) {
            $mi = New-MenuItem (Tr $(if ($sec -eq 'rare') { "rare.$cmd" } else { "anim.$cmd" })) $toggle ($cmd -notin @($Config.hiddenAnimations))
            $mi.IsCheckable = $true
            $mi.StaysOpenOnClick = $true
            $mi.Tag = $cmd
            $mi
        }
        New-SubMenu (Tr "animsec.$sec") @($items)
    }
    New-SubMenu (Tr 'menu.animAuto') @($sections)
}

$ToySprites = @{
    ball = New-Sprite @('..M..', '.MNM.', '.MMM.', 'MMNMM', 'MMMMM')
    gift = New-Sprite @('..YY.YY..', '...YYY...', 'CCCCYCCCC', 'RRRRYRRRR', 'RRRRYRRRR', 'YYYYYYYYY', 'RRRRYRRRR', 'RRRRYRRRR', 'CCCCYCCCC')
    pile = New-Sprite @('.K.......K..', '.....MM.....', '....MNNM....', '...MMMMMM...', '..MNMMMMNM..', '.MMMMMMMMMM.', 'MMMNMMMMNMMM')
    splat = New-Sprite @('M.N.M', '.MNM.', 'MNNNM', '.MNM.', 'M.N.M')
    flat = New-Sprite @('..M.N.M..', '.MNNNNNM.', 'MMNNNNNMM')
    fetch1 = New-Sprite @('.RRR.', 'RWRRR', 'RRRRR', 'CRRRC', '.CCC.')
    fetch2 = New-Sprite @('.RRR.', 'RRRWR', 'RRRRR', 'CRRRC', '.CCC.')
    snowman1 = New-Sprite @('...EEEEE...', '..EWWWWWE..', '.EWWWWWWWE.', '.EWWWWWWWE.', '.EWWWWWWWE.', '..EEEEEEE..')
    snowman2 = New-Sprite @('....EEE....', '...EWWWE...', '..EWWWWWE..', '..EWWWWWE..', '...EWWWE...', '....EEE....', '...EWWWE...', '..EWWWWWE..', '.EWWWWWWWE.', '.EWWWWWWWE.', '.EWWWWWWWE.', '..EEEEEEE..')
    snowman3 = New-Sprite @('....KKK....', '...KKKKK...', '....EWE....', '...EKWKE...', '...EWWWQQ..', '....EWE....', '...RRRRR...', 'M..EWWWE..M', '.M.EWKWE.M.', '..MEWWWEM..', '...EWKWE...', '....EEE....', '...EWWWE...', '..EWWWWWE..', '.EWWWWWWWE.', '.EWWWWWWWE.', '.EWWWWWWWE.', '..EEEEEEE..')
}

function New-ToyWindow([bool]$Hit) {
    $w = [Windows.Markup.XamlReader]::Parse(@"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" SizeToContent="WidthAndHeight" Left="-3000" Top="-3000">
  <Image Stretch="Fill" RenderOptions.BitmapScalingMode="NearestNeighbor" Cursor="Hand" IsHitTestVisible="$Hit"/>
</Window>
"@)
    $w.Add_SourceInitialized({
        param($sender)
        $h = (New-Object System.Windows.Interop.WindowInteropHelper($sender)).Handle
        $ex = 0x08000000 -bor 0x00000080
        if (-not $sender.Content.IsHitTestVisible) { $ex = $ex -bor 0x00000020 }
        [void][ClaudePet.Native]::SetWindowLong($h, -20, ([ClaudePet.Native]::GetWindowLong($h, -20) -bor $ex))
    })
    $w
}

$PileWin = New-ToyWindow $true
$ToyWin = New-ToyWindow $true
$BackWin = New-ToyWindow $false
$FetchWin = New-ToyWindow $true
$script:Fetch = $null
$BuddyWin = New-ToyWindow $true
$script:Buddy = $null
$SnowmanWin = New-ToyWindow $true
$script:Snowman = $null
$script:SnowmanDay = [DateTime]::MinValue
$BuddySprites = @{}
$BuddyRows = @{
    catWalkA = @('.......G.G', 'W......GGG', 'G......KWK', '.GGGGGGGWW', '.GGGGGGGG.', '.G.G..G.G.')
    catWalkB = @('.......G.G', '.W.....GGG', 'G......KWK', '.GGGGGGGWW', '.GGGGGGGG.', '..G.G..G.G')
    catSit = @('....G.G', '....GGG', '....KWK', '...GGWW', 'W.GGGW.', 'GGGGGG.', '.GG.WW.')
    catHappy = @('....G.G', '....KGK', '....GAG', '...GGWW', 'W.GGGW.', 'GGGGGG.', '.GG.WW.')
    dogWalkA = @('.......XXX..', 'X.....MXKXX.', '.X....MXXXXK', '.XXXXXXXXX..', '.XMMXXXXX...', '.X.X...X.X..')
    dogWalkB = @('.......XXX..', '.X....MXKXX.', 'X.....MXXXXK', '.XXXXXXXXX..', '.XMMXXXXX...', '..X.X.X.X...')
    dogSit = @('....XXX..', '...MXKXX.', '...MXXXXK', '...XXXX..', 'X.XMXX...', 'XXXXXX...', '.XX.XX...')
    dogHappy = @('....XXX..', '...MXXXX.', '...MXXXXK', '...XXXXA.', 'X.XMXXA..', 'XXXXXX...', '.XX.XX...')
}
foreach ($k in $BuddyRows.Keys) {
    $BuddySprites["${k}R"] = New-Sprite $BuddyRows[$k]
    $BuddySprites["${k}L"] = New-Sprite @($BuddyRows[$k] | ForEach-Object { $c = $_.ToCharArray(); [Array]::Reverse($c); -join $c })
}
$script:Toy = $null
$script:Pile = $null
$script:Back = $null
$script:BackAt = $null
$script:GiftNext = $null
$script:GiftPending = $false
$script:NextToy = [DateTime]::Now.AddMinutes((Get-Random -Minimum 15 -Maximum 45))
$script:NextGiftOk = [DateTime]::MinValue

function Set-ToyLook($W, [string]$Sprite) {
    $src = $ToySprites[$Sprite]
    $W.Content.Source = $src
    $W.Content.Width = $src.PixelWidth * $Scale
    $W.Content.Height = $src.PixelHeight * $Scale
    $W.Content.Opacity = 1.0
}

function Move-ToyWindow($W, [double]$X, [double]$Y) {
    $W.Left = [Math]::Round($X - $W.Content.Width / 2)
    $W.Top = [Math]::Round($Y - $W.Content.Height / 2)
    if (-not $W.IsVisible) { $W.Show() }
}

function New-Toy([string]$Kind) {
    if ($Kind -in 'cat', 'dog') { Start-Buddy $Kind; return }
    if ($Kind -eq 'snowman') { New-Snowman ($Pet.X + $Pet.Dir * 30 * $Scale); return }
    if ($Kind -eq 'ball') { New-FetchBall; return }
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $side = if ($Pet.X - $wa.Left -gt $wa.Right - $Pet.X) { -1 } else { 1 }
    $x = [Math]::Min($wa.Right - 60, [Math]::Max($wa.Left + 60, $Pet.X + $side * (Get-Random -Minimum 180 -Maximum 380)))
    if ($Kind -eq 'gift') {
        if ($script:Toy) { return }
        $script:NextGiftOk = [DateTime]::Now.AddHours(4)
        Set-ToyLook $ToyWin 'gift'
        $script:Toy = @{ Kind = 'gift'; X = $x; Y = $wa.Top + 30; Vx = 0.0; Vy = 0.0; Phase = 'fly'; T = 0.0; LastM = $null; RestSince = [DateTime]::Now }
        Move-ToyWindow $ToyWin $x ($wa.Top + 30)
    } else {
        Set-ToyLook $PileWin 'pile'
        $script:Pile = @{ Until = [DateTime]::Now.AddMinutes(5); Engaged = $false; NextThrow = [DateTime]::MaxValue }
        $script:BackAt = [DateTime]::Now.AddSeconds(1.5)
        $PileWin.Left = [Math]::Round($x - $PileWin.Content.Width / 2)
        $PileWin.Top = [Math]::Round($wa.Bottom - $PileWin.Content.Height)
        $PileWin.Show()
    }
}

function Test-SpawnToy {
    $now = [DateTime]::Now
    if ($now -lt $script:NextToy -or $now.Month -ne 12) { return }
    if ($script:Toy -or $script:Pile -or $Pet.Mode -ne 'idle' -or (Test-Dnd) -or -not (Test-OnFloor)) { return }
    $script:NextToy = $now.AddMinutes((Get-Random -Minimum 25 -Maximum 60))
    $kind = if ($now -ge $script:NextGiftOk -and (Get-Random -Maximum 100) -lt 40) { 'gift' } else { 'snow' }
    if ("toy:$kind" -notin @($Config.hiddenAnimations)) { New-Toy $kind }
}

function Start-SnowGrab {
    if (-not $script:Pile -or ($script:Toy -and $script:Toy.Kind -eq 'gift')) { return }
    $script:Pile.Until = [DateTime]::Now.AddMinutes(5)
    if (-not $script:Pile.Engaged) {
        $script:Pile.Engaged = $true
        $script:Pile.NextThrow = [DateTime]::Now.AddSeconds((Get-Random -Minimum 8 -Maximum 15))
        $script:Pile.SnowmanAt = if ((Get-Random -Maximum 100) -lt 50) { [DateTime]::Now.AddSeconds((Get-Random -Minimum 20 -Maximum 60)) } else { [DateTime]::MaxValue }
    }
    $m = Get-MousePosition
    Set-ToyLook $ToyWin 'ball'
    $script:Toy = @{ Kind = 'ball'; X = $m.X; Y = $m.Y; Vx = 0.0; Vy = 0.0; Phase = 'drag'; T = 0.0; LastM = $null }
    Move-ToyWindow $ToyWin $m.X $m.Y
}

function Test-ToyHitsPet([double]$X, [double]$Y, [double]$R) {
    if ($Pet.Mode -in 'drag', 'ufo', 'throw', 'chute', 'tramp', 'travel', 'return', 'alert', 'ride' -or $uiPet.Opacity -lt 0.5) { return $false }
    $cy = $Pet.Y - $Pet.Offset - 6 * $Scale
    [Math]::Abs($X - $Pet.X) -lt 7 * $Scale + $R -and [Math]::Abs($Y - $cy) -lt 5 * $Scale + $R
}

function Set-ToySplat([string]$Sprite, [double]$Y) {
    $t = $script:Toy
    Set-ToyLook $ToyWin $Sprite
    $t.Phase = 'splat'
    $t.T = 0.0
    $t.Y = $Y
    Move-ToyWindow $ToyWin $t.X $Y
}

function Invoke-SnowHit {
    $t = $script:Toy
    Set-ToySplat 'splat' $t.Y
    Add-Burst 'poop' $t.X $t.Y
    Start-Squash 0.2 0.2
    if ($Pet.Mode -eq 'walk') { $Pet.Mode = 'idle'; $Pet.Move = '' }
    if ($Pet.Mode -notin 'idle', 'hold', 'dock') { Clear-Climb; $Pet.Hop = $null; Start-Throw ($t.Vx * 0.3) -260; return }
    Set-Facing (-$t.Vx)
    Start-React 'splat' 2.4
    $Pet.Timer = [Math]::Max($Pet.Timer, 3.0)
    if (-not $script:Back -and (Get-Random -Maximum 100) -lt 45) { $script:BackAt = [DateTime]::Now.AddSeconds(2.2) }
}

function Start-ThrowBack {
    if ($script:Back -or $Pet.Mode -notin 'idle', 'dock' -or $Pet.Hop) { return }
    $m = Get-MousePosition
    if ([Math]::Abs($m.X - $Pet.X) -gt 1500) { return }
    Set-Facing ($m.X - $Pet.X)
    Start-React 'toss' 0.8
    $x = $Pet.X + $Pet.Dir * 9 * $Scale
    $y = $Pet.Y - $Pet.Offset - 12 * $Scale
    $dur = [Math]::Min(1.1, [Math]::Max(0.45, [Math]::Sqrt(($m.X - $x) * ($m.X - $x) + ($m.Y - $y) * ($m.Y - $y)) / 900))
    $script:Back = @{ X = $x; Y = $y; Vx = ($m.X - $x) / $dur; Vy = ($m.Y - $y) / $dur - 900 * $dur; T = 0.0; Dur = $dur; Done = $false }
    Set-ToyLook $BackWin 'ball'
    Move-ToyWindow $BackWin $x $y
}

function Step-Back([double]$Dt) {
    $b = $script:Back
    $b.T += $Dt
    if ($b.Done) {
        $BackWin.Content.Opacity = [Math]::Max(0.0, 1 - ($b.T - $b.Dur) / 0.6)
        if ($b.T -gt $b.Dur + 0.6) { $BackWin.Hide(); $script:Back = $null }
        return
    }
    $b.Vy += 1800 * $Dt
    $b.X += $b.Vx * $Dt
    $b.Y += $b.Vy * $Dt
    if ($b.T -ge $b.Dur) { $b.Done = $true; Set-ToyLook $BackWin 'splat' }
    Move-ToyWindow $BackWin $b.X $b.Y
}

function Invoke-Gift {
    $ToyWin.Hide()
    $script:Toy.Phase = 'gone'
    $script:Toy = $null
    Add-Burst 'hearts' $Pet.X ($Pet.Y - 12 * $Scale)
    if ($Pet.Mode -eq 'walk') { $Pet.Mode = 'idle'; $Pet.Move = '' }
    if ($Pet.Mode -in 'idle', 'hold', 'dock') { Open-Gift; return }
    Clear-Climb
    $Pet.Hop = $null
    $Pet.Mode = 'return'
    $script:GiftPending = $true
}

function Open-Gift {
    Add-Burst 'confetti' $Pet.X ($Pet.Y - 9 * $Scale)
    Add-Happy 8
    $Pet.Activity = ''
    Set-Facing 1
    Start-React 'unwrap' 1.8
    $Pet.Timer = [Math]::Max($Pet.Timer, 2.5)
    $r = Get-Random -Maximum 100
    $item = if ($r -lt 28) { 'gingerbread' } elseif ($r -lt 46) { 'ball' } elseif ($r -lt 60) { 'hat' } elseif ($r -lt 83) { 'socks' } elseif ($r -lt 93) { 'medal' } elseif ($r -lt 97) { 'wand' } else { 'crown' }
    Save-GiftSeen $item
    $script:GiftNext = @{ At = [DateTime]::Now.AddSeconds(1.8); Item = $item }
}

function Open-GiftItem {
    $item = $script:GiftNext.Item
    $script:GiftNext = $null
    Invoke-GiftItem $item
}

function Invoke-GiftItem([string]$Item) {
    if ($Pet.Mode -eq 'walk') { $Pet.Mode = 'idle'; $Pet.Move = '' }
    if ($Pet.Mode -notin 'idle', 'dock') { return }
    switch ($Item) {
        'socks' { Start-React 'socks' 3.5; $Pet.Timer = [Math]::Max($Pet.Timer, 4.0) }
        'medal' { Start-React 'proud' 4; $Pet.Timer = [Math]::Max($Pet.Timer, 4.5); Add-Burst 'stars' $Pet.X ($Pet.Y - 14 * $Scale) }
        'wand' { $Pet.ForceActivity = 'magic'; $Pet.Activity = ''; $Pet.NextActivity = [DateTime]::Now }
        'crown' { $Pet.ForceActivity = 'king'; $Pet.Activity = ''; $Pet.NextActivity = [DateTime]::Now; Add-Burst 'stars' $Pet.X ($Pet.Y - 14 * $Scale) }
        default { $Pet.ForceActivity = $Item; $Pet.Activity = ''; $Pet.NextActivity = [DateTime]::Now }
    }
}

function Test-FetchGift {
    $t = $script:Toy
    if (-not $t -or $t.Phase -ne 'rest' -or ([DateTime]::Now - $t.RestSince).TotalSeconds -lt 15) { return $false }
    if ([Math]::Abs($Pet.Y - ($t.Y + $ToyWin.Content.Height / 2)) -gt 6) { return $false }
    $Pet.Move = ''
    $Pet.MoveStartX = $Pet.X
    $Pet.TargetX = $t.X
    $Pet.Mode = 'walk'
    $true
}

function Step-ToyFly($t, [double]$Dt, [double]$R) {
    $t.Vy += 1800 * $Dt
    $t.Vx *= [Math]::Max(0.0, 1 - 0.3 * $Dt)
    $t.X += $t.Vx * $Dt
    $t.Y += $t.Vy * $Dt
    if (Test-ToyHitsPet $t.X $t.Y $R) { if ($t.Kind -eq 'ball') { Invoke-SnowHit } else { Invoke-Gift }; return }
    $wa = Get-WorkArea $t.X $t.Y
    if ($t.X -lt $wa.Left + $R -or $t.X -gt $wa.Right - $R) {
        if ($t.Kind -eq 'ball') { Set-ToySplat 'splat' $t.Y; return }
        $t.X = [Math]::Min($wa.Right - $R, [Math]::Max($wa.Left + $R, $t.X))
        $t.Vx = -$t.Vx * 0.5
    }
    if ($t.Y + $R -ge $wa.Bottom) {
        if ($t.Kind -eq 'ball') { Set-ToySplat 'flat' ($wa.Bottom - 1.5 * $Scale); return }
        $t.Y = $wa.Bottom - $R
        if ($t.Vy -gt 300) { $t.Vy = -$t.Vy * 0.35; $t.Vx *= 0.6 }
        else { $t.Phase = 'rest'; $t.Vx = 0.0; $t.Vy = 0.0; $t.RestSince = [DateTime]::Now }
    }
}

function Step-Toys([double]$Dt) {
    $now = [DateTime]::Now
    if ($script:Fetch) { Step-Fetch $Dt }
    if ($script:Buddy) { Step-Buddy $Dt }
    if ($script:Snowman) { Step-Snowman }
    elseif ($script:Pile -and $script:Pile.Engaged -and $script:Pile.SnowmanAt -and $now -ge $script:Pile.SnowmanAt -and $script:SnowmanDay -ne $now.Date -and (Test-PetFree) -and -not (Test-FetchRun)) {
        $script:SnowmanDay = $now.Date
        $px = $PileWin.Left + $PileWin.Content.Width / 2
        $side = if ($Pet.X -lt $px) { -1 } else { 1 }
        New-Snowman ($px + $side * 26 * $Scale)
    }
    if ($script:Pile -and $now -gt $script:Pile.Until -and -not $script:Toy) { $PileWin.Hide(); $script:Pile = $null }
    if ($script:Pile -and $Config.effects -and (Get-Random -Maximum 25) -eq 0) {
        Add-Bit 'fly' ($PileWin.Left + $PileWin.Content.Width / 2 + (Get-Random -Minimum -20 -Maximum 21)) ($PileWin.Top + 2 * $Scale) (Get-Random -Minimum -30 -Maximum 31) (Get-Random -Minimum -30 -Maximum 10) 0 1.2
    }
    if ($script:GiftPending -and $Pet.Mode -in 'idle', 'dock' -and -not $Pet.Hop) { $script:GiftPending = $false; Open-Gift }
    if ($script:GiftNext -and $now -ge $script:GiftNext.At) { Open-GiftItem }
    if ($script:Pile -and $now -ge $script:Pile.NextThrow -and -not $script:BackAt) { $script:Pile.NextThrow = $now.AddSeconds((Get-Random -Minimum 10 -Maximum 20)); $script:BackAt = $now }
    if ($script:BackAt -and $now -ge $script:BackAt) { $script:BackAt = $null; Start-ThrowBack }
    if ($script:Back) { Step-Back $Dt }
    $t = $script:Toy
    if (($t -and $t.Phase -ne 'rest') -or $script:Back) { $script:FastUntil = $Clock.Elapsed.TotalSeconds + 0.3 }
    if (-not $t) { return }
    $t.T += $Dt
    $r = $ToyWin.Content.Height / 2
    switch ($t.Phase) {
        'drag' {
            $m = Get-MousePosition
            if ($Dt -gt 0 -and $t.LastM) {
                $t.Vx = $t.Vx * 0.4 + 0.6 * ($m.X - $t.LastM.X) / $Dt
                $t.Vy = $t.Vy * 0.4 + 0.6 * ($m.Y - $t.LastM.Y) / $Dt
            }
            $t.LastM = $m
            $t.X = $m.X
            $t.Y = $m.Y
            if (([System.Windows.Forms.Control]::MouseButtons -band [System.Windows.Forms.MouseButtons]::Left) -eq 0) {
                $sp = [Math]::Sqrt($t.Vx * $t.Vx + $t.Vy * $t.Vy)
                if ($sp -gt 2600) { $t.Vx *= 2600 / $sp; $t.Vy *= 2600 / $sp }
                $t.Phase = 'fly'
                $t.T = 0.0
            }
            Move-ToyWindow $ToyWin $t.X $t.Y
        }
        'fly' {
            $n = [Math]::Max(1, [Math]::Ceiling($Dt / 0.012))
            for ($i = 0; $i -lt $n -and $t.Phase -eq 'fly'; $i++) { Step-ToyFly $t ($Dt / $n) $r }
            if ($script:Toy -eq $t -and $t.Phase -in 'fly', 'rest') { Move-ToyWindow $ToyWin $t.X $t.Y }
        }
        'rest' {
            $floor = $t.Y + $r
            if ($Pet.Mode -in 'idle', 'walk' -and [Math]::Abs($Pet.Y - $floor) -lt 6 -and [Math]::Abs($Pet.X - $t.X) -lt 8 * $Scale) { Invoke-Gift; return }
        }
        'splat' {
            $ToyWin.Content.Opacity = [Math]::Max(0.0, 1 - $t.T / 0.7)
            if ($t.T -gt 0.7) { $ToyWin.Hide(); $script:Toy = $null }
        }
    }
}

function Remove-Toy([string]$Kind) {
    switch ($Kind) {
        'pile' { $PileWin.Hide(); $script:Pile = $null; $script:BackAt = $null }
        'gift' { if ($script:Toy -and $script:Toy.Kind -eq 'gift') { $ToyWin.Hide(); $script:Toy = $null } }
        'fetch' { $FetchWin.Hide(); $script:Fetch = $null }
        'buddy' { $b = $script:Buddy; if ($b -and $b.Phase -ne 'leave') { Start-BuddyLeave 3.0 } else { $BuddyWin.Hide(); $script:Buddy = $null } }
        'snowman' { $SnowmanWin.Hide(); if ($script:Snowman -and $script:Snowman.Working -and (Test-React 'build')) { $Pet.ReactUntil = [DateTime]::Now }; $script:Snowman = $null }
    }
}

function Test-PetFree {
    $Pet.Mode -in 'idle', 'walk' -and -not $Pet.Hop -and -not $Pet.Alert -and $Pet.Queue.Count -eq 0 -and -not $Pet.Asleep -and
        [DateTime]::Now -ge $Pet.ReactUntil -and -not (Test-Mood 'angry') -and -not (Test-Mood 'dizzy') -and (Test-OnFloor)
}

function Invoke-PetToFloor {
    if ($Pet.Alert -or $Pet.Hop -or $Pet.Mode -in 'drag', 'throw', 'chute', 'tramp', 'ufo', 'swing', 'travel', 'return', 'zip', 'bungee', 'ride') { return }
    if ($Pet.Mode -eq 'hold') { $Pet.Mode = 'idle'; $Pet.Hint = $false; Hide-Sign }
    elseif ($Pet.Mode -eq 'dock') { Stop-Dock }
    elseif ($Pet.Mode -notin 'idle', 'walk') { Clear-Climb; $Pet.Mode = 'return' }
}

function New-FetchBall {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $x = [Math]::Min($wa.Right - 60, [Math]::Max($wa.Left + 60, $Pet.X + $Pet.Dir * (Get-Random -Minimum 90 -Maximum 200)))
    Set-ToyLook $FetchWin 'fetch1'
    $script:Fetch = @{ X = $x; Y = $wa.Bottom - 260; Vx = $Pet.Dir * 40.0; Vy = 0.0; Phase = 'fly'; T = 0.0; LastM = $null; Spin = 0.0; Look = 'fetch1'; Want = $true; Touched = [DateTime]::Now }
    Move-ToyWindow $FetchWin $x $script:Fetch.Y
}

function Step-FetchFly($f, [double]$Dt, [double]$R) {
    $f.Vy += 1800 * $Dt
    $f.Vx *= [Math]::Max(0.0, 1 - 0.25 * $Dt)
    $f.X += $f.Vx * $Dt
    $f.Y += $f.Vy * $Dt
    $f.Spin += [Math]::Abs($f.Vx * $Dt)
    $wa = Get-WorkArea $f.X $f.Y
    if ($f.X -lt $wa.Left + $R -or $f.X -gt $wa.Right - $R) {
        $f.X = [Math]::Min($wa.Right - $R, [Math]::Max($wa.Left + $R, $f.X))
        $f.Vx = -$f.Vx * 0.6
    }
    if ($f.Y - $R -lt $wa.Top) { $f.Y = $wa.Top + $R; $f.Vy = [Math]::Abs($f.Vy) * 0.5 }
    if ($f.Y + $R -ge $wa.Bottom) {
        $f.Y = $wa.Bottom - $R
        if ($f.Vy -gt 260) { $f.Vy = -$f.Vy * 0.55; $f.Vx *= 0.85; return }
        $f.Vy = 0.0
        $f.Vx *= [Math]::Max(0.0, 1 - 2.0 * $Dt)
        if ([Math]::Abs($f.Vx) -lt 12) { $f.Vx = 0.0; $f.Phase = 'rest' }
    }
}

function Start-FetchCarry {
    $f = $script:Fetch
    $f.Phase = 'carry'
    $f.Want = $false
    $FetchWin.Hide()
    $Pet.Activity = ''
    $Pet.Mode = 'idle'
    $Pet.Move = ''
    Start-Squash 0.12 0.18
}

function Step-FetchChase($f, [double]$R) {
    if (-not (Test-PetFree) -or $f.T -lt 0.15) { return }
    if (Test-ToyHitsPet $f.X $f.Y $R) { Start-FetchCarry; return }
    $pw = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $bw = Get-WorkArea $f.X $f.Y
    if ($pw.Left -ne $bw.Left -or $pw.Top -ne $bw.Top) {
        if ($f.Phase -eq 'rest') { $Pet.Activity = ''; $Pet.Mode = 'travel'; Start-Arrive $f.X $bw.Bottom 'idle' }
        return
    }
    if ($Pet.Mode -eq 'walk' -and [Math]::Abs($Pet.TargetX - $f.X) -lt 4) { return }
    if ($Pet.Mode -ne 'walk' -or $Pet.Move -ne 'sprint') { $Pet.Move = 'sprint'; $Pet.MoveStartX = $Pet.X }
    $Pet.Activity = ''
    $Pet.Mode = 'walk'
    $Pet.TargetX = $f.X
}

function Stop-FetchCarry([bool]$Interrupted) {
    $f = $script:Fetch
    if (-not $Interrupted) { Set-Facing ((Get-MousePosition).X - $Pet.X) }
    $p = Get-SpritePoint 21 8
    $f.X = $p.X
    $f.Y = $p.Y
    $f.Vx = $Pet.Dir * 80.0
    $f.Vy = -150.0
    $f.Phase = 'fly'
    $f.T = 0.0
    $f.Want = $Interrupted
    $f.Touched = [DateTime]::Now
    Set-ToyLook $FetchWin 'fetch1'
    $f.Look = 'fetch1'
    Move-ToyWindow $FetchWin $f.X $f.Y
    if ($Interrupted) { return }
    $Pet.Mode = 'idle'
    $Pet.Move = ''
    Start-React 'fetchjoy' 1.8
    $Pet.Timer = [Math]::Max($Pet.Timer, 3.0)
    Add-Burst 'hearts' $Pet.X ($Pet.Y - 12 * $Scale)
    Add-Happy 3
}

function Step-FetchCarry {
    if ($Pet.Mode -notin 'idle', 'walk' -or $Pet.Hop) { Stop-FetchCarry $true; return }
    if ([DateTime]::Now -lt $Pet.ReactUntil) { if ($Pet.Mode -eq 'walk') { $Pet.Mode = 'idle'; $Pet.Move = '' }; return }
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $tx = [Math]::Min($wa.Right - 60, [Math]::Max($wa.Left + 60, (Get-MousePosition).X))
    if ([Math]::Abs($tx - $Pet.X) -lt 10 * $Scale) { Stop-FetchCarry $false; return }
    if ($Pet.Mode -ne 'walk' -or $Pet.Move -ne 'sprint') { $Pet.Move = 'sprint'; $Pet.MoveStartX = $Pet.X; $Pet.Mode = 'walk' }
    $Pet.Activity = ''
    $Pet.TargetX = $tx
}

function Test-FetchRun { $script:Fetch -and ($script:Fetch.Want -or $script:Fetch.Phase -eq 'carry') }

function Start-Buddy([string]$Kind) {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $side = if ($Pet.X - $wa.Left -lt $wa.Right - $Pet.X) { -1 } else { 1 }
    $x = if ($side -lt 0) { $wa.Left - 30 } else { $wa.Right + 30 }
    $mins = if ($Kind -eq 'dog') { Get-Random -Minimum 4 -Maximum 7 } else { Get-Random -Minimum 3 -Maximum 6 }
    $script:Buddy = @{ Kind = $Kind; X = [double]$x; Floor = $wa.Bottom; Phase = 'walk'; T = 0.0; Dir = -$side; Speed = $(if ($Kind -eq 'dog') { 75.0 } else { 55.0 })
        TargetX = 0.0; Off = [double]($side * (Get-Random -Minimum 50 -Maximum 90))
        Until = [DateTime]::Now.AddMinutes($mins); NextPet = [DateTime]::Now.AddSeconds((Get-Random -Minimum 8 -Maximum 16)); Look = ''; Rest = 0.0; Fast = 1.0 }
    $BuddyWin.Content.Opacity = 1.0
    Set-BuddyLook 'WalkA'
}

function Set-BuddyLook([string]$Pose) {
    $b = $script:Buddy
    $name = "$($b.Kind)$Pose$(if ($b.Dir -lt 0) { 'L' } else { 'R' })"
    if ($b.Look -ne $name) {
        $b.Look = $name
        $src = $BuddySprites[$name]
        $BuddyWin.Content.Source = $src
        $BuddyWin.Content.Width = $src.PixelWidth * $Scale
        $BuddyWin.Content.Height = $src.PixelHeight * $Scale
    }
    if ($Pet.FullScreen) { if ($BuddyWin.IsVisible) { $BuddyWin.Hide() }; return }
    $wa = Get-WorkArea $b.X ($b.Floor - 10)
    $b.Floor = $wa.Bottom
    $BuddyWin.Left = [Math]::Round($b.X - $BuddyWin.Content.Width / 2)
    $BuddyWin.Top = [Math]::Round($b.Floor - $BuddyWin.Content.Height)
    if (-not $BuddyWin.IsVisible) { $BuddyWin.Show() }
}

function Start-BuddyLeave([double]$Fast) {
    $b = $script:Buddy
    $wa = Get-WorkArea $b.X ($b.Floor - 10)
    $b.TargetX = if ($b.X - $wa.Left -lt $wa.Right - $b.X) { $wa.Left - 60 } else { $wa.Right + 60 }
    $b.Phase = 'leave'
    $b.Fast = $Fast
    $b.T = 0.0
}

function Invoke-BuddyHappy {
    $b = $script:Buddy
    $b.Phase = 'pet'
    $b.T = 0.0
    Add-Burst 'hearts' $b.X ($b.Floor - 8 * $Scale)
}

function Step-Buddy([double]$Dt) {
    $b = $script:Buddy
    $b.T += $Dt
    $now = [DateTime]::Now
    $wa = Get-WorkArea $b.X ($b.Floor - 10)
    if ($now -ge $b.Until -and $b.Phase -in 'sit', 'walk') { Start-BuddyLeave 1.5 }
    switch ($b.Phase) {
        { $_ -in 'walk', 'leave' } {
            if ($b.Phase -eq 'walk') {
                $pw = Get-WorkArea $Pet.X ($Pet.Y - 10)
                $b.TargetX = [Math]::Min($pw.Right - 30, [Math]::Max($pw.Left + 30, $Pet.X + $b.Off))
                $gap = [Math]::Abs($b.TargetX - $b.X)
                $b.Fast = if ($gap -gt 400) { 4.0 } elseif ($gap -gt 220) { 2.6 } elseif ($gap -gt 110) { 1.6 } else { 1.0 }
            }
            $dx = $b.TargetX - $b.X
            $step = $b.Speed * $b.Fast * $Dt
            if ([Math]::Abs($dx) -le $step) {
                $b.X = $b.TargetX
                if ($b.Phase -eq 'leave') { Remove-Toy 'buddy'; return }
                $b.Phase = 'sit'
                $b.T = 0.0
                $b.Rest = 2 + (Get-Random -Maximum 50) / 10
            } else {
                $b.X += [Math]::Sign($dx) * $step
                $b.Dir = [Math]::Sign($dx)
            }
            if ($b.Phase -eq 'leave' -and ($b.X -lt $wa.Left -or $b.X -gt $wa.Right)) { $BuddyWin.Content.Opacity = [Math]::Max(0.0, $BuddyWin.Content.Opacity - $Dt * 3) }
            $period = 0.36 / [Math]::Sqrt($b.Fast)
            Set-BuddyLook $(if ($b.Phase -eq 'sit') { 'Sit' } elseif ([int]([Math]::Floor($b.T / $period)) % 2) { 'WalkA' } else { 'WalkB' })
        }
        'sit' {
            $d = $b.X - $Pet.X
            $side = if ($d -lt 0) { -1 } else { 1 }
            $lim = if ($b.Kind -eq 'dog') { 115 } else { 160 }
            if ([Math]::Abs($d) -gt $lim -and $b.T -gt 0.4) {
                $b.Off = [double]($side * (Get-Random -Minimum 45 -Maximum 85))
                $b.Phase = 'walk'; $b.T = 0.0
            } elseif ($b.T -ge $b.Rest) {
                if ((Get-Random -Maximum 100) -lt 35) { $side = -$side }
                $b.Off = [double]($side * (Get-Random -Minimum 45 -Maximum 105))
                if ([Math]::Abs($Pet.X + $b.Off - $b.X) -gt 20) { $b.Phase = 'walk'; $b.T = 0.0 } else { $b.T = 0.0; $b.Rest = 2.0 }
            } elseif ([Math]::Abs($d) -gt 8) { $b.Dir = -$side }
            Set-BuddyLook 'Sit'
        }
        'wait' {
            Set-BuddyLook 'Sit'
            $spot = $b.X + $b.Side * 12 * $Scale
            if ($b.T -gt 12 -or $Pet.Mode -notin 'idle', 'walk' -or $Pet.Hop) { $b.Phase = 'sit'; $b.T = 0.0; $b.Rest = 2.0; return }
            if ($Pet.Mode -eq 'idle' -and [Math]::Abs($Pet.X - $spot) -lt 8) {
                Set-Facing ($b.X - $Pet.X)
                $Pet.Activity = ''
                Start-React 'pat' 2.4
                $Pet.Timer = [Math]::Max($Pet.Timer, 3.5)
                Add-Happy 4
                Invoke-BuddyHappy
            } elseif ($Pet.Mode -eq 'idle') { $Pet.Mode = 'walk'; $Pet.Move = ''; $Pet.MoveStartX = $Pet.X; $Pet.TargetX = $spot }
        }
        'pet' {
            $b.Dir = [Math]::Sign($Pet.X - $b.X)
            if ($b.Dir -eq 0) { $b.Dir = 1 }
            Set-BuddyLook 'Happy'
            if ($b.T -ge 1.2 -and $b.T - $Dt -lt 1.2) { Add-Burst 'hearts' (($b.X + $Pet.X) / 2) ($b.Floor - 10 * $Scale) }
            if ($b.T -ge 2.4) { $b.Phase = 'sit'; $b.T = 0.0; $b.Rest = 3.0 }
        }
    }
    if ($script:Buddy -ne $b) { return }
    if ($b.Phase -in 'sit', 'walk' -and $now -ge $b.NextPet -and (Test-PetFree) -and -not $Pet.Activity -and -not (Test-FetchRun) -and [Math]::Abs($Pet.Y - $b.Floor) -lt 4) {
        $b.NextPet = $now.AddSeconds((Get-Random -Minimum 35 -Maximum 75))
        $b.Side = if ($Pet.X -ge $b.X) { 1 } else { -1 }
        $spot = [Math]::Min($wa.Right - 40, [Math]::Max($wa.Left + 40, $b.X + $b.Side * 12 * $Scale))
        if ([Math]::Abs($spot - ($b.X + $b.Side * 12 * $Scale)) -gt 1) { $b.Side = -$b.Side }
        $b.Phase = 'wait'
        $b.T = 0.0
        $Pet.Mode = 'walk'
        $Pet.Move = ''
        $Pet.MoveStartX = $Pet.X
        $Pet.TargetX = $b.X + $b.Side * 12 * $Scale
    }
    if ($b.Phase -ne 'sit') { $script:FastUntil = $Clock.Elapsed.TotalSeconds + 0.3 }
}

function New-Snowman([double]$X) {
    $wa = Get-WorkArea $X ($Pet.Y - 10)
    $X = [Math]::Min($wa.Right - 30 * $Scale, [Math]::Max($wa.Left + 30 * $Scale, $X))
    $SnowmanWin.Hide()
    $script:Snowman = @{ X = $X; Floor = $wa.Bottom; Stage = 0; Working = $false; Until = [DateTime]::Today.AddDays(1) }
}

function Set-SnowmanLook {
    $s = $script:Snowman
    Set-ToyLook $SnowmanWin "snowman$($s.Stage)"
    $SnowmanWin.Left = [Math]::Round($s.X - $SnowmanWin.Content.Width / 2)
    $SnowmanWin.Top = [Math]::Round($s.Floor - $SnowmanWin.Content.Height)
    if (-not $SnowmanWin.IsVisible) { $SnowmanWin.Show() }
}

function Step-Snowman {
    $s = $script:Snowman
    $now = [DateTime]::Now
    if ($now -ge $s.Until) { Remove-Toy 'snowman'; return }
    if ($s.Stage -ge 3) { return }
    $side = if ($Pet.X -lt $s.X) { -1 } else { 1 }
    $spot = $s.X + $side * 12 * $Scale
    if ($s.Working) {
        if ($Pet.Mode -ne 'idle' -or $Pet.Hop -or -not (Test-React 'build')) {
            $s.Working = $false
            if ($now -lt $s.WorkUntil) { return }
            if ($Pet.Mode -ne 'idle' -or $Pet.Hop) { return }
            $s.Stage++
            Set-SnowmanLook
            Add-Burst 'snow' $s.X ($s.Floor - 6 * $Scale)
            if ($s.Stage -ge 3) {
                Start-React 'fetchjoy' 1.8
                $Pet.Timer = [Math]::Max($Pet.Timer, 3.0)
                Add-Burst 'hearts' $Pet.X ($Pet.Y - 12 * $Scale)
                Add-Happy 5
                return
            }
        } else { return }
    }
    if (-not (Test-PetFree) -or (Test-FetchRun) -or [Math]::Abs($Pet.Y - $s.Floor) -gt 4) { return }
    if ([Math]::Abs($Pet.X - $spot) -gt 6) {
        if ($Pet.Mode -ne 'walk' -or [Math]::Abs($Pet.TargetX - $spot) -gt 2) { $Pet.Activity = ''; $Pet.Mode = 'walk'; $Pet.Move = ''; $Pet.MoveStartX = $Pet.X; $Pet.TargetX = $spot }
        return
    }
    if ($Pet.Mode -ne 'idle') { return }
    $Pet.Activity = ''
    Set-Facing ($s.X - $Pet.X)
    Start-React 'build' 2.4
    $Pet.Timer = [Math]::Max($Pet.Timer, 3.5)
    $Pet.NextActivity = $now.AddSeconds(20)
    $Pet.LastActivity = $now
    $s.Working = $true
    $s.WorkUntil = $now.AddSeconds(2.3)
}

function Step-Fetch([double]$Dt) {
    $f = $script:Fetch
    $f.T += $Dt
    $r = 2.5 * $Scale
    $now = [DateTime]::Now
    switch ($f.Phase) {
        'drag' {
            $m = Get-MousePosition
            if ($Dt -gt 0 -and $f.LastM) {
                $f.Vx = $f.Vx * 0.4 + 0.6 * ($m.X - $f.LastM.X) / $Dt
                $f.Vy = $f.Vy * 0.4 + 0.6 * ($m.Y - $f.LastM.Y) / $Dt
            }
            $f.LastM = $m
            $f.X = $m.X
            $f.Y = $m.Y
            if (([System.Windows.Forms.Control]::MouseButtons -band [System.Windows.Forms.MouseButtons]::Left) -eq 0) {
                $sp = [Math]::Sqrt($f.Vx * $f.Vx + $f.Vy * $f.Vy)
                if ($sp -gt 2600) { $f.Vx *= 2600 / $sp; $f.Vy *= 2600 / $sp }
                $f.Phase = 'fly'
                $f.T = 0.0
                $f.Want = $true
                $f.Touched = $now
                $Pet.LastActivity = $now
                $Pet.LastChange = $now
                Invoke-PetToFloor
            } elseif ($Pet.Mode -eq 'idle' -and (Test-PetFree)) { Set-Facing ($f.X - $Pet.X) }
            Move-ToyWindow $FetchWin $f.X $f.Y
        }
        'fly' {
            $n = [Math]::Max(1, [Math]::Ceiling($Dt / 0.012))
            for ($i = 0; $i -lt $n -and $f.Phase -eq 'fly'; $i++) { Step-FetchFly $f ($Dt / $n) $r }
            $look = if ([int]([Math]::Floor($f.Spin / (3 * $Scale))) % 2) { 'fetch2' } else { 'fetch1' }
            if ($look -ne $f.Look) { $f.Look = $look; Set-ToyLook $FetchWin $look }
            Move-ToyWindow $FetchWin $f.X $f.Y
        }
        'carry' { Step-FetchCarry }
        'gone' {
            $FetchWin.Content.Opacity = [Math]::Max(0.0, 1 - $f.T / 0.7)
            if ($f.T -gt 0.7) { Remove-Toy 'fetch' }
            return
        }
    }
    if ($script:Fetch -ne $f) { return }
    if ($f.Want -and $f.Phase -in 'fly', 'rest') { Step-FetchChase $f $r }
    if ($f.Want -and $Pet.Mode -in 'idle', 'walk') { $Pet.LastActivity = $now }
    if ($f.Phase -ne 'rest') { $script:FastUntil = $Clock.Elapsed.TotalSeconds + 0.3 }
    elseif (-not $f.Want -and ($now - $f.Touched).TotalMinutes -gt 10) { $f.Phase = 'gone'; $f.T = 0.0 }
}

function Show-ToyMenu($Target, [string]$Kind) {
    $menu = New-Object System.Windows.Controls.ContextMenu
    $item = New-MenuItem (Tr 'menu.tidyToy') { Remove-Toy ([string]$this.Tag) }
    $item.Tag = $Kind
    [void]$menu.Items.Add($item)
    $menu.PlacementTarget = $Target
    Set-MenuLook $menu
    $menu.IsOpen = $true
    $script:OpenMenu = $menu
    $script:MenuOpenedAt = $Clock.Elapsed.TotalSeconds
}

$PileWin.Content.Add_MouseLeftButtonDown({ Start-SnowGrab })
$PileWin.Content.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; Show-ToyMenu $sender 'pile' })
$ToyWin.Content.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; if ($script:Toy -and $script:Toy.Kind -eq 'gift') { Show-ToyMenu $sender 'gift' } })
$ToyWin.Content.Add_MouseLeftButtonDown({ $t = $script:Toy; if ($t -and $t.Phase -ne 'splat') { $t.Phase = 'drag'; $t.LastM = $null; $t.Vx = 0.0; $t.Vy = 0.0 } })
$FetchWin.Content.Add_MouseLeftButtonDown({
    $f = $script:Fetch
    if (-not $f -or $f.Phase -notin 'fly', 'rest') { return }
    if ($f.Want -and $Pet.Mode -eq 'walk') { $Pet.Mode = 'idle'; $Pet.Move = '' }
    $f.Phase = 'drag'; $f.LastM = $null; $f.Vx = 0.0; $f.Vy = 0.0
})
$FetchWin.Content.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; if ($script:Fetch) { Show-ToyMenu $sender 'fetch' } })
$BuddyWin.Content.Add_MouseLeftButtonDown({ $b = $script:Buddy; if ($b -and $b.Phase -in 'sit', 'walk') { Invoke-BuddyHappy } })
$BuddyWin.Content.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; if ($script:Buddy) { Show-ToyMenu $sender 'buddy' } })
$SnowmanWin.Content.Add_MouseRightButtonUp({ param($sender, $e) $e.Handled = $true; if ($script:Snowman) { Show-ToyMenu $sender 'snowman' } })

$UpdateCheckFile = Join-Path $Base 'update-check.ps1'
if (Test-Path -LiteralPath $UpdateCheckFile) { . $UpdateCheckFile }

$SnapshotRequest = Join-Path $Base 'snapshot.request'
$SwingRequest = Join-Path $Base 'swing.request'
$rareReq = Join-Path $Base 'rare.request'
function Save-SceneShot {
    $wa = Get-WorkArea $Pet.X ($Pet.Y - 10)
    $w = [int]($wa.Right - $wa.Left)
    $h = [int]($wa.Bottom - $wa.Top)
    $dv = New-Object System.Windows.Media.DrawingVisual
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($dv, 'NearestNeighbor')
    $dc = $dv.RenderOpen()
    $dc.DrawRectangle((New-Brush '#5A5A66'), $null, (New-Object System.Windows.Rect(0, 0, $w, $h)))
    foreach ($win in @($WebWindow, $Window, $PileWin, $SnowmanWin, $ToyWin, $BackWin, $FetchWin, $BuddyWin)) {
        if ($win.ActualWidth -le 0 -or ($win -ne $Window -and -not $win.IsVisible -and -not $Pet.FullScreen)) { continue }
        $cw = $win.Content.ActualWidth
        $ch = $win.Content.ActualHeight
        $rb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int][Math]::Ceiling($cw), [int][Math]::Ceiling($ch), 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $rb.Render($win.Content)
        $dc.DrawImage($rb, (New-Object System.Windows.Rect(($win.Left - $wa.Left), ($win.Top - $wa.Top), $rb.PixelWidth, $rb.PixelHeight)))
    }
    $dc.Close()
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($dv)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [System.IO.File]::Create((Join-Path $Base 'snapshot-scene.png'))
    try { $enc.Save($fs) } finally { $fs.Close() }
}

function Save-Snapshot {
    $wantLooks = ([string][System.IO.File]::ReadAllText($SnapshotRequest)).Trim() -eq 'looks'
    Remove-Item -LiteralPath $SnapshotRequest -Force
    $content = $Window.Content
    $bmp = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($WinW, $WinH + $SignRoom, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($content)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [System.IO.File]::Create((Join-Path $Base 'snapshot.png'))
    try { $enc.Save($fs) } finally { $fs.Close() }
    if ($WebWindow.IsVisible -and $WebWindow.ActualWidth -gt 0) {
        $ob = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$WebWindow.ActualWidth, [int]$WebWindow.ActualHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $ob.Render($WebWindow.Content)
        $oe = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $oe.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($ob))
        $fs = [System.IO.File]::Create((Join-Path $Base 'snapshot-overlay.png'))
        try { $oe.Save($fs) } finally { $fs.Close() }
    }
    if ($wantLooks) {
    $looks = @(@('stand', 'open', ''), @('walkA', 'open', 'headphones'), @('happy', 'happy', 'flag'), @('stand', 'open', 'qmark'),
        @('stand', 'squint', 'bang'), @('stand', 'open', 'heart'), @('typeA', 'open', 'laptopA'), @('hold', 'open', 'mug1'),
        @('hold', 'open', 'chef,pan2'), @('hold', 'open', 'specs,book'), @('hold', 'open', 'hat,magnifier'), @('stand', 'happy', 'bulbB'),
        @('stand', 'open', 'shades'), @('skate', 'open', 'skateboard'), @('happy', 'happy', 'wingsUp'), @('dangle', 'wide', ''),
        @('hold', 'open', 'gameA'), @('happy', 'happy', 'ballB'), @('hold', 'open', 'plantA'), @('hold', 'open', 'beret,easelB'),
        @('happy', 'happy', 'partyHat,confettiA'), @('happy', 'happy', 'notesA'), @('stand', 'closed', 'cloudA'), @('hold', 'happy', 'pizza'),
        @('hold', 'open', 'wizard,wandA'), @('stand', 'open', 'jetpack,flameA'), @('walkA', 'open', 'dustA'), @('stand', 'happy', ''), @('walkB', 'side', ''), @('happy', 'spidey', 'suit'), @('stand', 'happy', 'cape,crown'), @('stand', 'wide', ''),
        @('stand', 'open', 'clockA'), @('stand', 'wink', 'hat,lens'), @('hold', 'open', 'button,hammerUp'), @('typeB', 'open', 'button,hammerDown'),
        @('stand', 'open', 'spiralA'), @('hold', 'open', 'kiteA'), @('stand', 'open', 'melt'), @('stand', 'angry', 'anger'),
        @('stand', 'dizzy', 'starsA'), @('hold', 'open', 'chef,pan2'), @('hold', 'closed', 'mug1'),
        @('stand', 'open', 'tophat,mustache'), @('happy', 'happy', 'barUp'), @('stand', 'squint', 'barDown'), @('happy', 'happy', 'flag,sparkA'), @('happy', 'happy', 'flag,sparkB'),
        @('stand', 'open', 'helmet,spaceA'), @('typeA', 'happy', 'guitar,notesA'), @('typeB', 'closed', 'guitar,notesB'),
        @('hold', 'open', 'palette,brushA'), @('hold', 'open', 'palette,brushB'), @('hold', 'open', 'labspecs,flaskA'), @('hold', 'open', 'labspecs,flaskB'),
        @('hold', 'wide', 'canA'), @('hold', 'squint', 'magnifier,bugA'), @('stand', 'happy', 'chartA'), @('happy', 'open', 'blocksA'),
        @('hold', 'side', 'phoneA'), @('hold', 'open', 'noteA'), @('hold', 'squint', 'rubikA'), @('typeA', 'side', 'papersA'),
        @('stand', 'side', 'sweat,clockA'), @('hold', 'open', 'rodB'), @('hold', 'happy', 'caught'), @('hold', 'open', 'bubbleA'),
        @('hold', 'happy', 'icecreamB'), @('typeA', 'happy', 'drum,sticksDown,notesA'), @('hold', 'closed', 'trumpet,notesB'), @('happy', 'open', 'juggleA'),
        @('hold', 'happy', 'cameraB'), @('hold', 'open', 'newsUp'), @('hold', 'side', 'newsDown'), @('stand', 'open', 'umbrella,dropsA'),
        @('stand', 'squint', 'beanie,scarf,snowA'), @('hold', 'open', 'shades,drink,sunB'), @('hold', 'happy', 'plantA,flower'), @('happy', 'closed', 'auraA'),
        @('stand', 'happy', 'ropeUp'), @('stand', 'happy', 'ropeDown'), @('hold', 'happy', 'balloonA'), @('hold', 'open', 'teaA'),
        @('stand', 'side', 'chessA'), @('stand', 'open', 'gumB'), @('stand', 'wide', 'gumC'), @('hold', 'happy', 'bowlA'),
        @('stand', 'closed', 'nightcap'), @('stand', 'open', 'heart,blush'), @('stand', 'sneeze', 'achoo'), @('stand', 'wide', 'hic'),
        @('happy', 'yawn', ''), @('happy', 'wide', 'bang'), @('hold', 'happy', 'hi'), @('stand', 'happy', 'medal'),
        @('stand', 'back', 'anger'), @('skate', 'open', 'scooter'), @('skate', 'open', 'bikeA'), @('stand', 'open', 'rollers'),
        @('skate', 'happy', 'pogo'), @('skate', 'open', 'rcA'), @('stand', 'side', 'armyhat'), @('happy', 'happy', 'umbrella'),
        @('stand', 'open', 'pirate,parrot'), @('hold', 'open', 'knight,sword,shield'), @('stand', 'wide', 'robot,antenna'), @('hold', 'happy', 'vampire,pumpkin'),
        @('stand', 'open', 'santa,sack,snowA'), @('hold', 'happy', 'partyHat,cake,confettiA'), @('stand', 'open', 'catA,heart'), @('walkA', 'open', 'dogA'),
        @('stand', 'wide', 'mushroom'), @('stand', 'open', 'ninja,headband'), @('stand', 'open', 'ninja,headband,smoke'), @('happy', 'happy', 'redcape,heroS'),
        @('dangle', 'wide', ''), @('stand', 'closed', 'nightcap,bed'))
    $cols = 8
    $cell = 100
    $sheetW = $cols * $cell
    $sheetH = [Math]::Ceiling($looks.Count / $cols) * 70
    $dv = New-Object System.Windows.Media.DrawingVisual
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($dv, 'NearestNeighbor')
    $dc = $dv.RenderOpen()
    $dc.DrawRectangle((New-Brush "#5A5A66"), $null, (New-Object System.Windows.Rect(0, 0, $sheetW, $sheetH)))
    for ($i = 0; $i -lt $looks.Count; $i++) {
        $l = $looks[$i]
        $rect = New-Object System.Windows.Rect((2 + ($i % $cols) * $cell), (3 + [Math]::Floor($i / $cols) * 70), 96, 64)
        $dc.DrawImage((Build-Box $l[0] $l[1] $l[2]), $rect)
    }
    $dc.Close()
    $sheet = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($sheetW, $sheetH, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $sheet.Render($dv)
    $enc2 = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc2.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($sheet))
    $fs = [System.IO.File]::Create((Join-Path $Base 'snapshot-looks.png'))
    try { $enc2.Save($fs) } finally { $fs.Close() }
    }
    Save-SceneShot
    $state = [ordered]@{
        mode = $Pet.Mode; activity = $Pet.Activity; hover = (Test-Hover); nextAct = $Pet.NextActivity.ToString("HH:mm:ss"); x = $Pet.X; y = $Pet.Y; left = $Window.Left; top = $Window.Top; dpi = $Pet.Dpi
        alert = $Pet.Alert; queue = @($Pet.Queue); registrySupported = $script:RegistrySupported
        sessions = @($Sessions.Values | Sort-Object Order | Select-Object Name, State, InRegistry, Cwd, HostPids)
        mouse = Get-MousePosition; workArea = Get-WorkArea $Pet.X ($Pet.Y - 10)
        tick = [ordered]@{
            n = $script:TickN; avgMs = [Math]::Round($script:TickSum / [Math]::Max(1, $script:TickN), 2); maxMs = [Math]::Round($script:TickMax, 1)
            intervalMs = $Timer.Interval.TotalMilliseconds; privateMB = [Math]::Round([System.Diagnostics.Process]::GetCurrentProcess().PrivateMemorySize64 / 1MB)
            gen0 = [GC]::CollectionCount(0); gen2 = [GC]::CollectionCount(2); managedMB = [Math]::Round([GC]::GetTotalMemory($false) / 1MB)
        }
    }
    $script:TickN = 0; $script:TickSum = 0.0; $script:TickMax = 0.0
    $state | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $Base 'snapshot.json') -Encoding UTF8
}

$Clock = [System.Diagnostics.Stopwatch]::StartNew()
$script:LastTick = 0.0
$script:NextEvents = 0.0
$script:NextRegistry = 0.0
$script:NextHeartbeat = 0.0
$script:NextTopmost = 0.0

Get-ChildItem -LiteralPath $EventsDir -Filter '*.tmp' -File -ErrorAction SilentlyContinue |
    Where-Object { ([DateTime]::Now - $_.LastWriteTime).TotalMinutes -gt 5 } | Remove-Item -Force -ErrorAction SilentlyContinue
Update-Registry
Read-Events
Read-PetState
$script:NextSecond = 0.0
$script:NextMinute = 60.0
$script:TickN = 0; $script:TickSum = 0.0; $script:TickMax = 0.0

$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(40)
$Timer.Add_Tick({
    try {
        $now = $Clock.Elapsed.TotalSeconds
        $dt = [Math]::Min(0.1, $now - $script:LastTick)
        $script:LastTick = $now
        $script:TickDt = $dt
        if ($now -ge $script:NextHeartbeat) {
            $script:NextHeartbeat = $now + 3
            [System.IO.File]::WriteAllText($HeartbeatFile, [string][DateTime]::Now.Ticks)
        }
        if ($now -ge $script:NextRegistry) {
            $script:NextRegistry = $now + 3
            Update-Registry
            Update-Nudges
            if ($script:RegistrySupported -and $Registry.Count -gt 0) { $Pet.NoSessionsSince = [DateTime]::Now }
            $quitAfter = [double]$Config.quitAfterMinutesWithoutSessions
            if ($script:RegistrySupported -and $quitAfter -gt 0 -and ([DateTime]::Now - $Pet.NoSessionsSince).TotalMinutes -gt $quitAfter -and -not $Pet.Alert) {
                $Window.Close()
                return
            }
        }
        if ($now -ge $script:NextEvents) {
            $script:NextEvents = $now + 0.3
            Read-Events
            if ([System.IO.File]::Exists($SnapshotRequest)) { Save-Snapshot }
            if ([System.IO.File]::Exists($SwingRequest)) { Remove-Item -LiteralPath $SwingRequest -Force; [void](Start-Swing) }
            if ($script:PendingAnim -and $Pet.Mode -in 'idle', 'walk' -and -not $Pet.Hop -and -not $Pet.Alert) { $c = $script:PendingAnim; $script:PendingAnim = ''; Invoke-PetCommand $c }
            if ([System.IO.File]::Exists($rareReq)) {
                $what = (Get-Content -LiteralPath $rareReq -Raw -Encoding UTF8).Trim()
                Remove-Item -LiteralPath $rareReq -Force
                Invoke-PetCommand $what
            }
        }
        if ($script:Hwnd -and $now -ge $script:NextTopmost) {
            $script:NextTopmost = $now + $(if ($WebWindow.IsVisible) { 1 } else { 5 })
            [void][ClaudePet.Native]::SetWindowPos($script:Hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x13)
            if ($WebWindow.IsVisible) { Set-OverlayBelowPet }
        }
        if ($Pet.PendingClick -ge 0 -and $Pet.AnimT -ge $Pet.PendingClick) { $Pet.PendingClick = -1.0; Invoke-PetClick }
        $acting = $Pet.Mode -in 'idle', 'dock'
        $opacity = 1.0
        if ($acting -and $Pet.Activity -eq 'ghost') { $opacity = 0.45 }
        if ($acting -and $Pet.Activity -eq 'teleport') {
            $p = Get-ActivityProgress
            $opacity = if ($p -lt 0.4) { 1 - $p / 0.4 } elseif ($p -lt 0.5) { 0.0 } else { [Math]::Min(1.0, ($p - 0.5) / 0.4) }
        }
        if ($Pet.Hop -and $Pet.Hop.Warp) { $opacity = [Math]::Min(1.0, [Math]::Abs($Pet.Hop.P - 0.5) / 0.35) }
        if ($uiPet.Opacity -ne $opacity) { $uiPet.Opacity = $opacity }
        if ($script:DotsDirty) { Update-Dots }
        Update-DotPulse
        Update-MouseReactions $dt
        Update-Typing
        if ($now -ge $script:NextSecond) {
            $script:NextSecond = $now + 1
            if ($Config.checkUpdates -and $script:Upd) { Test-NewVersion }
            Test-SpawnToy
            $heat = 0.0
            foreach ($ses in $Sessions.Values) { if ($ses.State -eq 'working' -and $ses.TurnStart) { $heat = [Math]::Max($heat, ([DateTime]::Now - $ses.TurnStart).TotalMinutes) } }
            $script:HeatMin = $heat
            $full = $Config.hideOnFullscreen -and [ClaudePet.Native]::ForegroundFullscreen([uint32]$PID)
            if ($full -ne $Pet.FullScreen) {
                $Pet.FullScreen = $full
                $Window.Visibility = if ($full) { 'Hidden' } else { 'Visible' }
            }
        }
        if ($now -ge $script:NextMinute) {
            $script:NextMinute = $now + 60
            if ($now -ge $script:NextGc -and $Pet.Mode -in 'idle', 'dock') { $script:NextGc = $now + 300; Invoke-PetGc $false }
            $since = ([DateTime]::Now - $Pet.LastPetted).TotalMinutes
            if ($since -lt 30) { Add-Happy 0.3 } elseif ($since -gt 60 -and $Pet.Happy -gt 35) { Add-Happy -0.2 }
        }
        if ($script:OpenMenu) {
            if (-not $script:OpenMenu.IsOpen) { $script:OpenMenu = $null }
            elseif ($now - $script:MenuOpenedAt -gt 0.3 -and [ClaudePet.Native]::ClickedOutside([uint32]$PID)) { $script:OpenMenu.IsOpen = $false; $script:OpenMenu = $null }
        }
        $Pet.Bob = 0.0
        if ($Pet.Scene) { Step-Scene }
        elseif ($Pet.Activity -and $Config.effects -and $Pet.Mode -in 'idle', 'dock', 'perch', 'seat', 'ledge') { Step-ActivityBits }
        Step-Pet $dt
        Step-Toys $dt
        Step-Sky $dt
        if ($script:Fx.Count) { Step-Fx $dt }
        $angle = 0.0
        if ($Pet.Mode -eq 'walk' -and $Pet.Move -eq 'roll' -and -not (Test-Hover)) { $angle = (($Pet.AnimT * 560) % 360) * $Pet.Dir }
        if ($Pet.Mode -eq 'bungee' -and $Pet.Bungee -and $Pet.Bungee.T -ge 0) { $angle = 180.0 }
        if ($Pet.Mode -eq 'chute' -and $Pet.Chute) { $angle = [Math]::Cos($Pet.Chute.T * 1.2) * 8 }
        if ($Pet.Mode -eq 'tramp' -and $Pet.Tramp -and $Pet.Tramp.T -ge 0 -and $Pet.Tramp.I -eq $Pet.Tramp.Flip) { $angle = 360 * $Pet.Tramp.P * $Pet.Dir }
        if ($acting -and $Pet.Activity) { $tilt = Get-ActTilt; if ($tilt) { $angle = $tilt } }
        if ($Pet.Mode -eq 'peek' -and $Pet.Peek -and $Pet.Peek.Vertical) {
            $cy = $Pet.Peek.Top - ($Pet.Y - $SpriteH * $Scale)
            $uiPet.Clip = New-Object System.Windows.Media.RectangleGeometry ([System.Windows.Rect]::new(-500, -500, 1500, [Math]::Max(0.0, $cy + 500)))
        } elseif ($Pet.Mode -eq 'peek' -and $Pet.Peek) {
            $cw = $SpriteW * $Scale
            $ce = $Pet.Peek.Edge - ($Pet.X - $cw / 2)
            if ($Pet.Peek.Side -lt 0) { $ca = -100.0; $cb = $ce } else { $ca = $ce; $cb = $cw + 100.0 }
            if ($Pet.Dir -lt 0) { $cx = $cw - $cb; $cb = $cw - $ca; $ca = $cx }
            $uiPet.Clip = New-Object System.Windows.Media.RectangleGeometry ([System.Windows.Rect]::new($ca, -200, [Math]::Max(0.0, $cb - $ca), 1000))
        } elseif ($uiPet.Clip) { $uiPet.Clip = $null }
        if (-not ($Pet.Mode -eq 'peek' -and $Pet.Peek -and $Pet.Peek.Bush) -and $uiBush.Visibility -eq 'Visible') {
            $script:BushFade -= $dt * 2
            $uiBush.Opacity = [Math]::Max(0.0, $script:BushFade)
            if ($script:BushFade -le 0) { $uiBush.Visibility = 'Collapsed' }
        }
        if ($Pet.Mode -ne 'ledge' -and -not ($Pet.Mode -eq 'travel' -and $Pet.Ledge) -and $uiSpot.Visibility -eq 'Visible') {
            $script:LedgeFade -= $dt * 2
            $uiSpot.Opacity = [Math]::Max(0.0, $script:LedgeFade)
            if ($script:LedgeFade -le 0) { $uiSpot.Visibility = 'Collapsed' }
        }
        if ($Pet.Mode -ne 'bridge' -and -not ($Pet.Mode -eq 'travel' -and $Pet.Bridge) -and $uiBridge.Visibility -eq 'Visible') {
            $script:BridgeFade -= $dt * 1.5
            $uiBridge.Opacity = [Math]::Max(0.0, $script:BridgeFade)
            if ($script:BridgeFade -le 0) { $uiBridge.Visibility = 'Collapsed' }
        }
        if ($uiFront.Visibility -eq 'Visible' -and -not ($Pet.Mode -eq 'ledge' -and $Pet.Ledge -and $Pet.Ledge.Kind -eq 'tent')) { $uiFront.Visibility = 'Collapsed' }
        if ($Pet.Mode -eq 'ledge' -and $Pet.Ledge -and $Pet.Ledge.Kind -eq 'chair') { $angle = [Math]::Sin($Pet.Ledge.T * 1.4) * 4 }
        if ($Pet.Mode -eq 'climb' -and $Pet.Climb) { $angle = if ($Pet.Climb.Side -lt 0) { -90.0 } else { 90.0 } }
        if ($script:TrampFade -gt 0) {
            $script:TrampFade -= $dt * 2
            $op = [Math]::Max(0.0, $script:TrampFade)
            $uiTrampMat.Opacity = $op
            $uiTrampLegs.Opacity = $op
            if ($op -le 0) { $uiTrampMat.Visibility = 'Collapsed'; $uiTrampLegs.Visibility = 'Collapsed' }
        }
        if ($Pet.Mode -eq 'throw' -and $Pet.Throw -and $Pet.Throw.Phase -ne 'wings') { $angle = (($Pet.Throw.T * 620) % 360) * $Pet.Throw.Spin }
        if ($PetRotT.Angle -ne $angle) { $PetRotT.Angle = $angle }
        $size = 1.0
        if ($acting -and $Pet.Activity -eq 'mushroom') {
            $mt = ([DateTime]::Now - $Pet.ActivityStart).TotalSeconds
            $total = ($Pet.ActivityUntil - $Pet.ActivityStart).TotalSeconds
            $size = 1 + 0.6 * [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Min(($mt - 2.5) / 0.8, ($total - $mt) / 0.8)))
            if ($mt -gt 2.5 -and $mt -lt 3.3) { $size += [Math]::Sin($mt * 40) * 0.08 }
        }
        $sx = 1.0
        $sy = 1.0
        if ($script:Squash) {
            $script:Squash.T += $dt
            $q = $script:Squash.T / $script:Squash.Dur
            if ($q -ge 1) { $script:Squash = $null } else {
                $w = [Math]::Sin($q * [Math]::PI) * $script:Squash.Amt
                $sy = 1 - $w
                $sx = 1 + $w * 0.7
            }
        }
        $face = $script:FaceX
        if ($face -ne $Pet.Dir) {
            $face += ($Pet.Dir - $face) * [Math]::Min(1.0, $dt * 16)
            if (-not $Config.effects -or [Math]::Abs($Pet.Dir - $face) -lt 0.08) { $face = [double]$Pet.Dir }
            $script:FaceX = $face
        }
        $tx = $face * $size * $sx
        $ty = $size * $sy
        if ($PetScaleT.ScaleY -ne $ty) { $PetScaleT.ScaleY = $ty }
        if ($PetScaleT.ScaleX -ne $tx) { $PetScaleT.ScaleX = $tx }
        $Pet.Bob += ($size - 1) * $SpriteH * $Scale / 2 + ($sy - 1) * $size * 7 * $Scale
        if ($uiPetGrid.RenderTransform.Y -ne -$Pet.Bob) { $uiPetGrid.RenderTransform.Y = -$Pet.Bob }
        if ($Pet.X -ne $script:FloorX -or $Pet.Y -ne $script:FloorY) { $script:FloorX = $Pet.X; $script:FloorY = $Pet.Y; $script:OnFloor = Test-OnFloor }
        if ($Config.effects -and $Pet.Mode -in 'idle', 'walk', 'hold', 'alert', 'travel', 'return' -and $opacity -gt 0.5 -and $script:OnFloor) {
            $lift = [Math]::Max(0.0, $Pet.Offset + $Pet.Bob)
            $k = [Math]::Round([Math]::Max(0.35, 1 - $lift / 260), 2)
            if ($ShadowScale.ScaleX -ne $k) { $ShadowScale.ScaleX = $k; $ShadowScale.ScaleY = $k }
            if ($ShadowShift.Y -ne $Pet.Offset) { $ShadowShift.Y = $Pet.Offset }
            if ($uiShadow.Visibility -ne 'Visible') { $uiShadow.Visibility = 'Visible' }
        } elseif ($uiShadow.Visibility -eq 'Visible') { $uiShadow.Visibility = 'Collapsed' }
        $calm = $Pet.Mode -in 'idle', 'dock', 'hold' -and -not $Pet.Hop -and -not $Pet.Sky -and -not $script:Fx.Count -and $now -ge $script:FastUntil -and -not $script:Squash -and $script:FaceX -eq $Pet.Dir
        $ms = if ($Pet.FullScreen -or ($calm -and $Pet.Asleep)) { 100 } elseif ($calm) { 66 } else { 33 }
        if ($script:TickMs -ne $ms) { $script:TickMs = $ms; $Timer.Interval = [TimeSpan]::FromMilliseconds($ms) }
        Update-WindowPosition
        if ($script:Bits.Count) { Step-Bits $dt }
        Update-OnScreen
        $took = ($Clock.Elapsed.TotalSeconds - $now) * 1000
        $script:TickN++; $script:TickSum += $took
        if ($took -gt $script:TickMax) { $script:TickMax = $took }
    } catch {
        $script:ErrorCount++
        if ($script:ErrorCount -le 50) { Write-Log "tick: $_ $($_.InvocationInfo.PositionMessage)" }
    }
})

$App = New-Object System.Windows.Application
$App.ShutdownMode = 'OnMainWindowClose'
$App.Add_DispatcherUnhandledException({ param($sender, $e) Write-Log "unhandled: $($e.Exception)"; $e.Handled = $true })
$Window.Add_Closed({ $Timer.Stop(); Save-PetState; try { Remove-Item -LiteralPath $HeartbeatFile -Force } catch { } })
$Timer.Start()
Write-Log 'pet started'
[void]$App.Run($Window)
Write-Log 'pet stopped'
