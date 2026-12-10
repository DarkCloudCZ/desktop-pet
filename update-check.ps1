# The only network code of the pet: once a day reads the latest GitHub release and shows a sign when it is newer.
# Delete this file to remove it; the pet works the same without it.
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$UpdateUrl = 'https://api.github.com/repos/DarkCloudCZ/desktop-pet/releases/latest'
$UpdateSeenFile = Join-Path $Base 'update-seen.json'
$script:Upd = @{ Next = [DateTime]::Now.AddMinutes(1); Task = $null; Client = $null; Pending = $null; HideAt = $null }

function Read-UpdateSeen {
    try { Get-Content -LiteralPath $UpdateSeenFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
}

function Test-NewVersion {
    $u = $script:Upd
    $now = [DateTime]::Now
    if ($u.HideAt -and $now -ge $u.HideAt) { $u.HideAt = $null; if (-not $Pet.Alert) { Hide-Sign } }
    if ($u.Task) {
        if (-not $u.Task.IsCompleted) { return }
        $t = $u.Task
        $u.Task = $null
        if ($t.Status -ne 'RanToCompletion') { Write-Log 'update check failed'; return }
        try { $rel = $t.Result | ConvertFrom-Json } catch { return }
        $ver = ([string]$rel.tag_name).TrimStart('v')
        if ($ver -notmatch '^\d+\.\d+\.\d+$' -or [version]$ver -le [version]$PetVersion) { return }
        $seen = Read-UpdateSeen
        if ($seen -and $seen.version -eq $ver -and ([int]$seen.count -ge 2 -or $now - [DateTime]$seen.last -lt [TimeSpan]::FromHours(20))) { return }
        $notes = @(([string]$rel.body) -split "`r?`n" | Where-Object { $_.Trim() -and $_.Trim() -notlike '#*' } | ForEach-Object { $_.Trim().TrimStart('-', '*', ' ') } |
            Select-Object -First 3 | ForEach-Object { [string][char]0x2022 + ' ' + (Limit-Text $_ 80) })
        $u.Pending = @{ Version = $ver; Notes = $notes }
    }
    if ($u.Pending -and $Pet.Mode -eq 'idle' -and -not $Pet.Hop -and -not $Pet.Alert -and $uiSign.Visibility -ne 'Visible') {
        $p = $u.Pending
        $u.Pending = $null
        $seen = Read-UpdateSeen
        $count = if ($seen -and $seen.version -eq $p.Version) { [int]$seen.count + 1 } else { 1 }
        @{ version = $p.Version; count = $count; last = $now.ToString('o') } | ConvertTo-Json | Set-Content -LiteralPath $UpdateSeenFile -Encoding UTF8
        Show-Sign (Tr 'sign.newVersion' $p.Version) ((@($p.Notes) + (Tr 'sign.updateHow')) -join "`n") '#5B9BD5'
        $Pet.Hint = $false
        $u.HideAt = $now.AddSeconds(20)
        $Pet.Timer = [Math]::Max($Pet.Timer, 21.0)
        if ($Pet.NextActivity -lt $u.HideAt) { $Pet.NextActivity = $u.HideAt }
        return
    }
    if ($u.Task -or $now -lt $u.Next) { return }
    $u.Next = $now.AddHours(24)
    if (-not $u.Client) {
        $u.Client = New-Object System.Net.Http.HttpClient
        $u.Client.Timeout = [TimeSpan]::FromSeconds(20)
        $u.Client.DefaultRequestHeaders.UserAgent.ParseAdd('claude-desktop-pet')
    }
    $u.Task = $u.Client.GetStringAsync($UpdateUrl)
}
