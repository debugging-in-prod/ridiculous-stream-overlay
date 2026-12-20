<#
.SYNOPSIS
  One-command setup self-check (M3 Task 3), Windows version of tests/self_check.sh.

.DESCRIPTION
  Usage:
    powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 [-Godot PATH] [-Online] [-Auth] [-NoGodot] [-UserDir DIR] [-EnvFile FILE]

  Prints one plain line per check:
    PASS <check> <detail>
    FAIL <check> <detail>
    SKIP <check> <detail>
  then "self_check: PASS|FAIL (...)". Exit 0 when nothing FAILed, 1 when
  something did.

  -Godot PATH    Godot 4.6 binary; prefer the *_console.exe build. Falls back to
                 $env:GODOT, then godot_console / godot4 / godot on PATH.
                 A bare name (e.g. -Godot godot) is looked up on PATH.
  -Online        Also check that the nivek relay host and Twitch answer over
                 HTTPS. Sends no credentials. Off by default: without it (and
                 without -Auth) nothing here uses the network.
  -Auth          Also log in (needs Godot): relay_auth sends the device token
                 in the relay's hello frame (since = the overlay's saved relay
                 cursor, read-only) and PASSes when nivek answers "ready" or
                 replays events; twitch_token sends the saved Twitch token to
                 https://id.twitch.tv/oauth2/validate (PASS on 200, FAIL on 401,
                 SKIP on 401 when the saved token has expired and a non-empty
                 refresh token is saved (decrypted in process, never printed
                 or sent; the overlay refreshes it when it connects),
                 SKIP with no saved sign-in; never refreshed, no chat or Helix
                 call). Off by default. Run it with the overlay closed: nivek
                 keeps one relay connection per streamer, so a running overlay
                 is disconnected and has to reconnect; live events in that gap
                 (the check stays connected up to ~15 s, plus the overlay's
                 reconnect delay) are replayed to it, and replayed channel-point
                 redeems and Turn Stream Off run nothing. Both run in
                 tests\self_check_auth.gd, a headless Godot helper copied into a
                 throwaway project (no autoloads, APPDATA pointed at a throwaway
                 folder), because Twitcher stores the tokens AES-encrypted in
                 auth.conf. It decrypts in process, reads the files read-only and
                 prints only status lines; paths go to it in env vars, the device
                 token only as NIVEK_DEVICE_TOKEN from your own environment, never
                 on a command line.
  -NoGodot       Skip the checks that run Godot (version, class cache).
  -UserDir DIR   The app's Godot user data dir (user://). Default:
                 %APPDATA%\Godot\app_userdata\Ridiculous Stream.
  -EnvFile FILE  nivek_relay.env to read. Default: <repo>\nivek_relay.env.

  Checks, safety rules and what each line means: see tests/self_check.sh and
  SETUP.md. Never prints a token, secret, client ID or broadcaster ID (values
  are only tested for presence). Reads settings.ini, settings.tres, auth.conf
  and nivek_relay.env; writes nothing there. Godot runs with APPDATA pointed at
  a throwaway folder (so user:// is empty), the relay env vars unset and
  RSBoot's dry run (RSO_BOOT_REPAIR_DRY_RUN=1), which never imports.
#>
param(
    [string]$Godot = "",
    [switch]$Online,
    [switch]$Auth,
    [switch]$NoGodot,
    [string]$UserDir = "",
    [string]$EnvFile = ""
)

$ErrorActionPreference = "Stop"

$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$AppName = "Ridiculous Stream"                                  # project.godot config/name
$RedirectDefault = "http://localhost:18297"                     # RSSettings.TWITCH_REDIRECT_URL_DEFAULT
$RelayUrlDefault = "wss://peanutbudderbot.com/api/overlay/connect" # RSSettings.nivek_relay_url
$SignInResetMarker = "twitch_sign_in_reset.pending"             # RSTwitcher.SIGN_IN_RESET_MARKER
if (-not $EnvFile) { $EnvFile = Join-Path $Repo "nivek_relay.env" }
# Absolute paths: the helpers read files through .NET, which resolves relative
# paths against the process directory, not the PowerShell location.
function Resolve-FullPath([string]$P) { return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($P) }
$EnvFile = Resolve-FullPath $EnvFile
if ($UserDir) { $UserDir = Resolve-FullPath $UserDir }
# A bare -Godot name ("godot") is resolved on PATH later (Resolve-GodotBin).
if ($Godot -and ($Godot.Contains('\') -or $Godot.Contains('/'))) { $Godot = Resolve-FullPath $Godot }

$script:NPass = 0; $script:NFail = 0; $script:NSkip = 0
function Pass([string]$Name, [string]$Detail) { Write-Output "PASS $Name $Detail"; $script:NPass++ }
function Fail([string]$Name, [string]$Detail) { Write-Output "FAIL $Name $Detail"; $script:NFail++ }
function Skip([string]$Name, [string]$Detail) { Write-Output "SKIP $Name $Detail"; $script:NSkip++ }

$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("rso-self-check-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $Work | Out-Null

# --- presence helpers (return $true / $false, never a value) -------------------

# Raw value of KEY in the [resource] section of a Godot text resource, or $null.
# Only used inside the Has-/Is- helpers below; never printed.
function Get-TresRaw([string]$File, [string]$Key) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $null }
    $inRes = $false
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line.StartsWith("[")) { $inRes = $line.StartsWith("[resource]"); continue }
        if ($inRes -and $line.StartsWith("$Key = ")) { return $line.Substring($Key.Length + 3) }
    }
    return $null
}

function Test-TresHas([string]$File, [string]$Key, [bool]$Strip = $false) {
    $v = Get-TresRaw $File $Key
    if ($null -eq $v) { return $false }
    if ($v.Length -ge 2 -and $v.StartsWith('"') -and $v.EndsWith('"')) { $v = $v.Substring(1, $v.Length - 2) }
    if ($Strip) { $v = $v.Trim() }
    return $v.Length -gt 0
}

function Test-TresZero([string]$File, [string]$Key) {
    $v = Get-TresRaw $File $Key
    if ($null -eq $v) { return $false }
    $n = 0
    if ([int]::TryParse($v.Trim(), [ref]$n)) { return $n -eq 0 }
    return $false
}

# Value of KEY as RSNivekRelay._parse_env_file reads it ("" when unset). Only
# used for presence (the token) or for NIVEK_RELAY_URL (a URL).
function Get-EnvFileValue([string]$File, [string]$Key) {
    $val = ""
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $val }
    foreach ($raw in [System.IO.File]::ReadAllLines($File)) {
        $line = $raw.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith("#")) { continue }
        $eq = $line.IndexOf("=")
        if ($eq -le 0) { continue }
        if ($line.Substring(0, $eq).Trim() -ne $Key) { continue }
        $v = $line.Substring($eq + 1).Trim()
        if ($v.Length -ge 2 -and (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'")))) {
            $v = $v.Substring(1, $v.Length - 2)
        }
        $val = $v.Trim()
    }
    return $val
}

# A section with an access_token and a non-zero expire_date (what
# RSTwitcher.cache_has_sign_in looks for); token values are not read.
function Test-AuthSignIn([string]$File) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $false }
    $found = $false; $inSec = $false; $at = $false; $nz = $false
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line.StartsWith("[")) {
            if ($inSec -and $at -and $nz) { $found = $true }
            $inSec = $true; $at = $false; $nz = $false
            continue
        }
        if ($line.StartsWith("access_token=")) { $at = $true }
        if ($line.StartsWith("expire_date=")) {
            $n = [long]0
            if ([long]::TryParse($line.Substring(12).Trim(), [ref]$n) -and $n -ne 0) { $nz = $true }
        }
    }
    if ($inSec -and $at -and $nz) { $found = $true }
    return $found
}

# settings.ini string value (a folder path; not a secret).
function Get-IniValue([string]$File, [string]$Section, [string]$Key) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return "" }
    $inS = $false
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line.StartsWith("[")) { $inS = ($line.Trim() -eq "[$Section]"); continue }
        if ($inS -and $line.StartsWith("$Key=")) {
            $v = $line.Substring($Key.Length + 1).Trim()
            if ($v.Length -ge 2 -and $v.StartsWith('"') -and $v.EndsWith('"')) { $v = $v.Substring(1, $v.Length - 2) }
            return $v
        }
    }
    return ""
}

function Get-UrlHost([string]$Url) {
    $h = $Url -replace '^[a-zA-Z]+://', ''
    $h = $h -replace '[/?].*$', ''
    $h = $h -replace '^.*@', ''
    return $h
}

# HTTP status of a GET (0 when nothing answered). Works on Windows PowerShell
# 5.1 and PowerShell 7: an error status is read from the exception.
function Get-HttpCode([string]$Url) {
    try {
        $r = Invoke-WebRequest -Uri $Url -Method Get -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        return [int]$r.StatusCode
    } catch {
        $resp = $null
        if ($_.Exception.PSObject.Properties.Name -contains "Response") { $resp = $_.Exception.Response }
        if ($null -ne $resp -and $null -ne $resp.StatusCode) { return [int]$resp.StatusCode }
        return 0
    }
}

function Quote-Arg([string]$a) {
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

# Kills a timed-out Godot and its children. taskkill.exe is a native command:
# under $ErrorActionPreference = "Stop" its stderr (redirected) can raise a
# NativeCommandError on Windows PowerShell 5.1, and a non-zero exit (process
# already gone) throws on PowerShell 7.3+ with
# $PSNativeCommandUseErrorActionPreference. So it runs with a local Continue
# preference inside try/catch, its exit code is checked, and on any failure the
# process itself is killed (no children) as a fallback. Never throws.
function Stop-ProcessTree([System.Diagnostics.Process]$Proc) {
    $ErrorActionPreference = "Continue"
    $PSNativeCommandUseErrorActionPreference = $false
    $killed = $false
    try {
        $tk = Get-Command "taskkill.exe" -CommandType Application -ErrorAction SilentlyContinue
        if ($tk) {
            & $tk.Source /PID $Proc.Id /T /F 2>&1 | Out-Null
            $killed = ($LASTEXITCODE -eq 0)
        }
    } catch { $killed = $false }
    if (-not $killed) {
        try { if (-not $Proc.HasExited) { $Proc.Kill() } } catch {}
    }
}

# A -Godot / $env:GODOT value without a path separator ("godot", "godot.exe")
# is a command name: resolve it on PATH (Get-Command, applications only), else
# as a file in the current folder. Returns the full path, or $null if neither.
# A value with a separator is returned as a full path unchanged.
function Resolve-GodotBin([string]$Name) {
    if (-not $Name) { return $null }
    if ($Name.Contains('\') -or $Name.Contains('/')) { return (Resolve-FullPath $Name) }
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $local = Resolve-FullPath $Name
    if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
    return $null
}

# Runs Godot with APPDATA pointed at a throwaway folder (user:// empty), the
# relay env vars unset and $ExtraEnv set, under a watchdog. Returns
# @{ Code = <exit code or 124>; Output = <stdout + stderr> }.
# -KeepRelayEnv keeps NIVEK_DEVICE_TOKEN / NIVEK_RELAY_URL (for the -Auth
# helper only; never for the app).
function Invoke-Godot([string[]]$GodotArgs, [int]$Seconds, [hashtable]$ExtraEnv, [switch]$KeepRelayEnv) {
    $home_ = Join-Path $Work "godot-appdata"
    New-Item -ItemType Directory -Force -Path $home_ | Out-Null
    $out = Join-Path $Work "godot.stdout"
    $err = Join-Path $Work "godot.stderr"
    $names = @("APPDATA", "LOCALAPPDATA", "NIVEK_DEVICE_TOKEN", "NIVEK_RELAY_URL", "RSO_BOOT_REPAIRED") + @($ExtraEnv.Keys)
    $saved = @{}
    foreach ($k in $names) { $saved[$k] = [System.Environment]::GetEnvironmentVariable($k, "Process") }
    try {
        $env:APPDATA = $home_
        $env:LOCALAPPDATA = $home_
        if (-not $KeepRelayEnv) {
            Remove-Item Env:NIVEK_DEVICE_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:NIVEK_RELAY_URL -ErrorAction SilentlyContinue
        }
        Remove-Item Env:RSO_BOOT_REPAIRED -ErrorAction SilentlyContinue
        foreach ($k in $ExtraEnv.Keys) { Set-Item "Env:$k" $ExtraEnv[$k] }
        $argLine = ($GodotArgs | ForEach-Object { Quote-Arg $_ }) -join " "
        $p = Start-Process -FilePath $script:GodotBin -ArgumentList $argLine -NoNewWindow -PassThru `
            -WorkingDirectory $home_ -RedirectStandardOutput $out -RedirectStandardError $err
        $null = $p.Handle # cache the handle so ExitCode is available later
        $code = 0
        if (-not $p.WaitForExit($Seconds * 1000)) {
            Stop-ProcessTree $p
            try { $p.WaitForExit(5000) | Out-Null } catch {}
            $code = 124
        } else {
            $code = $p.ExitCode
        }
        $text = ""
        foreach ($f in @($out, $err)) {
            if (Test-Path -LiteralPath $f) {
                $t = Get-Content -LiteralPath $f -Raw -ErrorAction SilentlyContinue
                if ($t) { $text += $t + "`n" }
                Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue
            }
        }
        return @{ Code = $code; Output = $text }
    } finally {
        foreach ($k in $saved.Keys) {
            if ($null -eq $saved[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
            else { Set-Item "Env:$k" $saved[$k] }
        }
    }
}

# Runs tests\self_check_auth.gd in a throwaway project (no autoloads, empty
# user://) for the -Auth checks in $Checks ("relay", "twitch") and turns its
# "RSO_SC <status> <check> <detail>" lines into PASS/FAIL/SKIP lines; a check
# that printed nothing FAILs. Nothing else from Godot's output is printed.
function Invoke-AuthHelper([string[]]$Checks, [string]$UserDirPath, [string]$SettingsPath) {
    $proj = Join-Path $Work "auth-helper"
    New-Item -ItemType Directory -Force -Path $proj | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "self_check_auth.gd") -Destination (Join-Path $proj "self_check_auth.gd")
    $projText = "config_version=5`n`n[application]`n`nconfig/name=`"rso-self-check-auth`"`n`n[debug]`n`nfile_logging/enable_file_logging=false`n"
    [System.IO.File]::WriteAllText((Join-Path $proj "project.godot"), $projText)
    $extra = @{
        RSO_SC_CHECKS = ($Checks -join " ")
        RSO_SC_USER_DIR = $UserDirPath
        RSO_SC_SETTINGS = $SettingsPath
        RSO_SC_ENV_FILE = $EnvFile
    }
    $r = Invoke-Godot @("--headless", "--path", $proj, "--script", "res://self_check_auth.gd") 90 $extra -KeepRelayEnv
    # Tests only: keep a copy of Godot's output for a leak scan (as self_check.sh).
    if ($env:RSO_SELF_CHECK_AUTH_LOG_COPY) {
        [System.IO.File]::WriteAllText($env:RSO_SELF_CHECK_AUTH_LOG_COPY, "$($r.Output)")
    }
    $seen = @{}
    foreach ($l in ($r.Output -split "`r?`n")) {
        if ($l -notmatch '^RSO_SC (PASS|FAIL|SKIP) (relay_auth|twitch_token)(?: (.*))?$') { continue }
        $st = $Matches[1]; $nm = $Matches[2]; $det = "$($Matches[3])"
        if ($seen.ContainsKey($nm)) { continue }
        $seen[$nm] = $true
        switch ($st) {
            "PASS" { Pass $nm $det }
            "FAIL" { Fail $nm $det }
            "SKIP" { Skip $nm $det }
        }
    }
    foreach ($c in $Checks) {
        $cn = if ($c -eq "relay") { "relay_auth" } else { "twitch_token" }
        if (-not $seen.ContainsKey($cn)) { Fail $cn "the Godot helper printed no result (exit $($r.Code)); use the *_console.exe build" }
    }
}

$rc = 1
try {
    # --- Godot ------------------------------------------------------------------
    $script:GodotBin = $Godot
    $godotOk = $false
    if ($NoGodot) {
        Skip "godot_binary" "(-NoGodot)"
        Skip "godot_version" "(-NoGodot)"
    } else {
        if (-not $script:GodotBin) { $script:GodotBin = $env:GODOT }
        # -Godot / $env:GODOT given as a bare name ("godot"): look it up on PATH.
        $godotGiven = $script:GodotBin
        if ($godotGiven) { $script:GodotBin = Resolve-GodotBin $godotGiven }
        if (-not $godotGiven) {
            foreach ($candidate in @("godot_console", "godot4", "godot")) {
                $cmd = Get-Command $candidate -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($cmd) { $script:GodotBin = $cmd.Source; break }
            }
        }
        if ($godotGiven -and -not $script:GodotBin) {
            Fail "godot_binary" "'$godotGiven' is not a file and not a command on PATH"
            Skip "godot_version" "(no Godot)"
        } elseif (-not $script:GodotBin) {
            Fail "godot_binary" "no Godot found: pass -Godot PATH, set `$env:GODOT, or put godot on PATH (Godot 4.6.1, see SETUP.md)"
            Skip "godot_version" "(no Godot)"
        } elseif (-not (Test-Path -LiteralPath $script:GodotBin -PathType Leaf)) {
            Fail "godot_binary" "'$($script:GodotBin)' is not a file"
            Skip "godot_version" "(no Godot)"
        } else {
            Pass "godot_binary" $script:GodotBin
            $r = Invoke-Godot @("--headless", "--version") 60 @{}
            $ver = ""
            foreach ($l in ($r.Output -split "`r?`n")) {
                if ($l -match '^\d+\.\d+(\.\d+)?\S*') { $ver = $Matches[0]; break }
            }
            if ($r.Code -ne 0 -or -not $ver) {
                Fail "godot_version" "could not read the version (exit $($r.Code)); use the *_console.exe build"
            } elseif ($ver -match '^4\.6\.1(\.|$)') {
                Pass "godot_version" $ver
                $godotOk = $true
            } elseif ($ver -match '^4\.6(\.|$)') {
                Pass "godot_version" "$ver (4.6 series; CI pins 4.6.1)"
                $godotOk = $true
            } else {
                Fail "godot_version" "${ver}: need Godot 4.6 (4.6.1 recommended)"
            }
        }
    }

    # --- class cache ------------------------------------------------------------
    $cache = Join-Path $Repo ".godot\global_script_class_cache.cfg"
    $g = if ($script:GodotBin) { $script:GodotBin } else { "godot" }
    $importHint = "run: `"$g`" --headless --path `"$Repo`" --import"
    if (-not (Test-Path -LiteralPath $cache -PathType Leaf)) {
        Fail "class_cache" "no .godot\global_script_class_cache.cfg (never imported); $importHint"
    } elseif (-not $godotOk) {
        Skip "class_cache" "cache file exists; freshness not checked (needs Godot 4.6)"
    } else {
        # RSBoot's dry run: prints "RSBOOT missing=[...] action=..." and quits with 42.
        $r = Invoke-Godot @("--headless", "--path", $Repo) 120 @{ RSO_BOOT_REPAIR_DRY_RUN = "1" }
        $line = ($r.Output -split "`r?`n") | Where-Object { $_ -match '^RSBOOT missing=\[' } | Select-Object -First 1
        if (-not $line) {
            Fail "class_cache" "RSBoot dry run printed no decision (exit $($r.Code)); $importHint"
        } else {
            $missing = ($line -replace '^RSBOOT missing=\[([^\]]*)\].*$', '$1')
            $classes = "classes=?"
            if ($line -match 'classes=\d+') { $classes = $Matches[0] }
            if (-not $missing) { Pass "class_cache" "up to date ($classes)" }
            else { Fail "class_cache" "stale, missing [$missing]; $importHint (the app also repairs this itself on an editor build)" }
        }
    }

    # --- user data --------------------------------------------------------------
    if (-not $UserDir) {
        $appData = $env:APPDATA
        if (-not $appData) { $appData = Join-Path $HOME "AppData\Roaming" }
        $UserDir = Join-Path $appData "Godot\app_userdata\$AppName"
    }
    $dataDir = $UserDir
    $iniDir = Get-IniValue (Join-Path $UserDir "settings.ini") "RSSettings" "data_dir"
    if (-not (Test-Path -LiteralPath $UserDir -PathType Container)) {
        Skip "data_dir" "no user data yet ($UserDir); start the app once"
    } elseif ($iniDir -and -not (Test-Path -LiteralPath $iniDir -PathType Container)) {
        Fail "data_dir" "settings.ini names a data folder that does not exist: $iniDir"
    } else {
        if ($iniDir) { $dataDir = $iniDir }
        if (Test-Path -LiteralPath (Join-Path $dataDir "settings.tres") -PathType Leaf) {
            Pass "data_dir" "$dataDir (settings.tres found)"
        } else {
            Skip "data_dir" "$dataDir (no settings.tres yet: all defaults)"
        }
    }
    $settings = Join-Path $dataDir "settings.tres"
    if ((Test-Path -LiteralPath $settings -PathType Leaf) -and -not (Select-String -LiteralPath $settings -SimpleMatch 'script_class="RSSettings"' -Quiet)) {
        Fail "settings_file" "settings.tres is not an RSSettings text resource (the app keeps it untouched and saves nothing; see README)"
    }

    # --- device token -----------------------------------------------------------
    $tokenSrc = ""
    $envTok = [System.Environment]::GetEnvironmentVariable("NIVEK_DEVICE_TOKEN", "Process")
    if ($envTok -and $envTok.Trim().Length -gt 0) { $tokenSrc = "env NIVEK_DEVICE_TOKEN" }
    elseif ((Get-EnvFileValue $EnvFile "NIVEK_DEVICE_TOKEN").Length -gt 0) { $tokenSrc = "nivek_relay.env" }
    elseif (Test-TresHas $settings "nivek_device_token" $true) { $tokenSrc = "settings.tres (config window)" }
    $envTok = $null

    # --- Twitch settings (RSSettings.is_twitch_app_setup / is_twitcher_setup) ----
    $hasId = Test-TresHas $settings "client_id"
    $hasSecret = Test-TresHas $settings "client_secret"
    $portZero = Test-TresZero $settings "redirect_port"
    $customRedirect = Test-TresHas $settings "redirect_url" $true
    $hasBc = Test-TresHas $settings "broadcaster_id"
    $appOk = $hasId -and $hasSecret -and -not $portZero

    if ($tokenSrc) { Pass "device_token" "set (source: $tokenSrc)" }
    elseif ($appOk) { Skip "device_token" "not set: relay off, cheers come from Twitch; Bits/extension events need it (SETUP.md)" }
    else { Fail "device_token" "not set: NIVEK_DEVICE_TOKEN, nivek_relay.env or the config window's device token field (SETUP.md)" }

    $missingApp = @()
    if (-not $hasId) { $missingApp += "client ID" }
    if (-not $hasSecret) { $missingApp += "client secret" }
    if ($portZero) { $missingApp += "redirect_port (0)" }
    if ($appOk) {
        if ($customRedirect) { Pass "twitch_app" "client ID and secret set; custom redirect_url (register it on the Twitch app)" }
        else { Pass "twitch_app" "client ID and secret set; redirect URL is the default $RedirectDefault" }
    } elseif ($tokenSrc -and -not $hasId -and -not $hasSecret) {
        Skip "twitch_app" "no Twitch application: relay-only (Twitch stays off at Start)"
    } else {
        Fail "twitch_app" ("missing: " + ($missingApp -join ", ") + " (config window: + Twitch app credentials)")
    }

    if (-not $appOk) {
        Skip "twitch_ready" "(no Twitch application)"
        Skip "twitch_sign_in" "(no Twitch application)"
    } else {
        if ($hasBc) { Pass "twitch_ready" "is_twitcher_setup: application and broadcaster set" }
        else { Fail "twitch_ready" "no broadcaster yet: press Connect with Twitcher once (filled from your account)" }
        if (Test-Path -LiteralPath (Join-Path $UserDir $SignInResetMarker) -PathType Leaf) {
            Fail "twitch_sign_in" "the client ID changed while the overlay ran: the saved sign-in is cleared at the next launch; sign in again"
        } elseif (Test-AuthSignIn (Join-Path $UserDir "auth.conf")) {
            Pass "twitch_sign_in" "a saved Twitch sign-in exists (auth.conf)"
        } else {
            Fail "twitch_sign_in" "no saved sign-in: press Connect with Twitcher and finish the browser sign-in"
        }
    }

    # --- online -----------------------------------------------------------------
    if (-not $Online) {
        Skip "relay_reachable" "(offline; pass -Online)"
        Skip "twitch_reachable" "(offline; pass -Online)"
    } else {
        # The relay URL as RSNivekRelay._url() resolves it (only its host is
        # printed). The device token is never sent.
        $relayUrl = $RelayUrlDefault
        $envUrl = [System.Environment]::GetEnvironmentVariable("NIVEK_RELAY_URL", "Process")
        $fileUrl = Get-EnvFileValue $EnvFile "NIVEK_RELAY_URL"
        $tresUrl = Get-TresRaw $settings "nivek_relay_url"
        if ($envUrl -and $envUrl.Trim().Length -gt 0) { $relayUrl = $envUrl }
        elseif ($fileUrl.Length -gt 0) { $relayUrl = $fileUrl }
        elseif ($null -ne $tresUrl) { $relayUrl = $tresUrl.Trim().Trim('"') }
        $relayUrl = $relayUrl.Trim()
        if (-not $relayUrl) {
            Skip "relay_reachable" "no relay URL set (relay disabled)"
        } else {
            $probe = ($relayUrl -replace '^wss://', 'https://') -replace '^ws://', 'http://'
            $code = Get-HttpCode $probe
            if ($code -ge 100 -and $code -le 599) {
                Pass "relay_reachable" "$(Get-UrlHost $relayUrl) answered HTTP $code (reachability only; the device token is not sent)"
            } else {
                Fail "relay_reachable" "$(Get-UrlHost $relayUrl) did not answer (network, DNS or firewall)"
            }
        }
        $bad = @()
        foreach ($u in @("https://id.twitch.tv/oauth2/validate", "https://api.twitch.tv/helix/users")) {
            $code = Get-HttpCode $u
            if (-not ($code -ge 100 -and $code -le 599)) { $bad += (Get-UrlHost $u) }
        }
        if ($bad.Count -eq 0) { Pass "twitch_reachable" "id.twitch.tv and api.twitch.tv answered (no token sent)" }
        else { Fail "twitch_reachable" ("no answer from " + ($bad -join " ") + " (network, DNS or firewall)") }
    }

    # --- authenticated (-Auth) --------------------------------------------------
    if (-not $Auth) {
        Skip "relay_auth" "(opt-in; pass -Auth)"
        Skip "twitch_token" "(opt-in; pass -Auth)"
    } else {
        $authChecks = @()
        if (-not $tokenSrc) {
            Fail "relay_auth" "no device token set: NIVEK_DEVICE_TOKEN, nivek_relay.env or the config window's device token field (SETUP.md)"
        } elseif ($godotOk) {
            $authChecks += "relay"
        } else {
            Fail "relay_auth" "needs Godot 4.6 (runs in a headless Godot helper): pass -Godot PATH, without -NoGodot"
        }
        if (Test-Path -LiteralPath (Join-Path $UserDir $SignInResetMarker) -PathType Leaf) {
            Skip "twitch_token" "the saved sign-in is cleared at the next launch (the client ID changed); sign in again"
        } elseif (-not (Test-AuthSignIn (Join-Path $UserDir "auth.conf"))) {
            Skip "twitch_token" "no saved sign-in (auth.conf)"
        } elseif ($godotOk) {
            $authChecks += "twitch"
        } else {
            Fail "twitch_token" "needs Godot 4.6 (Twitcher encrypts the saved token; only a headless Godot helper can read it): pass -Godot PATH, without -NoGodot"
        }
        if ($authChecks.Count -gt 0) { Invoke-AuthHelper $authChecks $UserDir $settings }
    }

    if ($script:NFail -gt 0) {
        Write-Output "self_check: FAIL ($($script:NFail) failed, $($script:NPass) passed, $($script:NSkip) skipped)"
        $rc = 1
    } else {
        Write-Output "self_check: PASS ($($script:NPass) passed, $($script:NSkip) skipped)"
        $rc = 0
    }
} finally {
    Remove-Item -Recurse -Force -LiteralPath $Work -ErrorAction SilentlyContinue
}
exit $rc
