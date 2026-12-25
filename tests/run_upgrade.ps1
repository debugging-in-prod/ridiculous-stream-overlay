<#
.SYNOPSIS
  Upgrade / settings-preservation checks on Windows (tests/run_upgrade.sh parity).

.DESCRIPTION
  Usage:
    powershell -ExecutionPolicy Bypass -File tests\run_upgrade.ps1 GODOT CASE

  GODOT is the path to a Godot 4.6 binary (prefer the *_console.exe build so
  output is captured). CASE is one of:
    upgrade_preserve     the previous release's user data (tests\fixtures\upgrade_v1,
                         dummy values) survives boot, a debounced save and a
                         close-request save; a second boot loads what was saved
                         (Effects volume included)
    upgrade_turn_stream_off  same with tests\fixtures\upgrade_v2's settings.tres (the
                         Turn Stream Off Power-up toggle under its pre-rename key):
                         migrated to the new key, OBS fields kept, retired reward key dropped;
                         one settings.tres.pre-migration-* copy of the original, none
                         added by a second boot
    upgrade_newer_keys   same with tests\fixtures\upgrade_v3's settings.tres (end markers,
                         keys from a newer version) staged with CRLF line endings and no
                         final newline: loads normally, the newer keys are written back,
                         the retired key is dropped
    upgrade_corrupt      settings.tres is garbage: kept byte-identical, one backup
                         copy, saves refused, config window warning
    upgrade_wrong_type   same with a valid Gradient resource
    upgrade_truncated    same with the upgrade_v3 settings.tres cut off between two
                         properties (loads in Godot, no end marker); also cuts a temp
                         file in the middle of its lines (UPGRADE mid_line_cuts; the
                         parse errors Godot logs for them are expected)
    stale_cache_dry_run  scratch copy with RSGoalUnlock/RSThanks removed from the
                         class cache: RSBoot's decision (RSO_BOOT_REPAIR_DRY_RUN=1)

  stale_cache_repair and stale_cache_no_godot are Linux only (run_upgrade.sh):
  they observe the restarted process through the inherited stdout pipe, which
  Windows' CreateProcess doesn't give. To try the repair by hand on Windows,
  see docs\TESTING.md.

  Environment (all optional): SMOKE_TIMEOUT (default 90), SMOKE_LOG,
  SMOKE_KEEP_DATA=1. APPDATA points at a throwaway folder, so real settings,
  tokens and the relay cursor are never touched.

  Exit code: 0 pass; 124 watchdog timeout; 2 usage; otherwise fail.
  Not run yet: written on Linux without PowerShell. Please report the first run.
#>
param([string]$Godot = "", [string]$Case = "")

$ErrorActionPreference = "Stop"

$Cases = @("upgrade_preserve", "upgrade_turn_stream_off", "upgrade_newer_keys", "upgrade_corrupt", "upgrade_wrong_type",
    "upgrade_truncated", "stale_cache_dry_run")
if (-not $Godot -or -not (Test-Path -PathType Leaf $Godot) -or -not ($Cases -contains $Case)) {
    Write-Host "usage: tests\run_upgrade.ps1 GODOT CASE   (CASE: $($Cases -join ', '))"
    exit 2
}
$Godot = (Resolve-Path $Godot).Path
$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if (Test-Path (Join-Path $Repo "nivek_relay.env")) {
    Write-Host "run_upgrade: REFUSED: nivek_relay.env exists; use a clean clone without it"
    exit 2
}
$Fixture = Join-Path $Repo "tests\fixtures\upgrade_v1"
# upgrade_turn_stream_off: only its settings.tres differs (user files from upgrade_v1).
$FixtureV2 = Join-Path $Repo "tests\fixtures\upgrade_v2"
# upgrade_newer_keys / upgrade_truncated: only settings.tres differs.
$FixtureV3 = Join-Path $Repo "tests\fixtures\upgrade_v3"
$Scene = "res://tests/upgrade_check.tscn"
$Timeout = if ($env:SMOKE_TIMEOUT) { [int]$env:SMOKE_TIMEOUT } else { 90 }
$StripClasses = @("RSGoalUnlock", "RSThanks") # sorted, as RSBoot prints them
$DryRunExit = 42 # RSBoot.DRY_RUN_EXIT

$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("rso-upgrade-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$Data = Join-Path $Work "appdata"
$UserDir = Join-Path $Data "Godot\app_userdata\Ridiculous Stream"
$SettingsDir = Join-Path $Work "rso data dir"
$Scratch = Join-Path $Work "rso scratch checkout"
New-Item -ItemType Directory -Path $Work | Out-Null
$Log = if ($env:SMOKE_LOG) { $env:SMOKE_LOG } else { Join-Path ([System.IO.Path]::GetTempPath()) ("rso-upgrade-log-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".txt") }
Set-Content -Path $Log -Value "" -Encoding UTF8

function Quote-Arg([string]$a) {
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

# Same as tests\run_smoke.ps1: runs Godot under a watchdog, output shown and
# appended to $Log. Returns the exit code, or 124 on timeout.
function Invoke-Watchdog([string[]]$GodotArgs, [int]$Seconds) {
    $out = "$Log.stdout"
    $err = "$Log.stderr"
    $argLine = ($GodotArgs | ForEach-Object { Quote-Arg $_ }) -join " "
    $p = Start-Process -FilePath $Godot -ArgumentList $argLine -NoNewWindow -PassThru `
        -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $p.Handle
    $timedOut = -not $p.WaitForExit($Seconds * 1000)
    if ($timedOut) {
        & taskkill.exe /PID $p.Id /T /F 2>$null | Out-Null
        try { $p.WaitForExit(5000) | Out-Null } catch {}
    }
    foreach ($f in @($out, $err)) {
        if (Test-Path $f) {
            $text = Get-Content -Path $f -Raw -ErrorAction SilentlyContinue
            if ($text) { Write-Host -NoNewline $text; Add-Content -Path $Log -Value $text -Encoding UTF8 }
            Remove-Item $f -ErrorAction SilentlyContinue
        }
    }
    if ($timedOut) {
        $msg = "run_upgrade: TIMEOUT after ${Seconds}s, killed Godot"
        Write-Host $msg; Add-Content -Path $Log -Value $msg
        return 124
    }
    return $p.ExitCode
}

function Fail([string]$msg) { throw "UPGRADE_FAIL: $msg" }
function Sha([string]$path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash }
function Log-Lines { @(Get-Content -Path $Log) }

$Before = @{}
function Stage-Fixture([string]$src) {
    New-Item -ItemType Directory -Force -Path $UserDir, $SettingsDir | Out-Null
    foreach ($f in @("auth.conf", "encryption_key.cfg", "nivek_relay_cursor.txt")) {
        Copy-Item -LiteralPath (Join-Path $Fixture "user\$f") -Destination $UserDir
    }
    Copy-Item -LiteralPath $src -Destination (Join-Path $SettingsDir "settings.tres")
    $dirFwd = $SettingsDir -replace '\\', '/'
    $ini = (Get-Content -Raw -LiteralPath (Join-Path $Fixture "user\settings.ini.in")).Replace("@DATA_DIR@", $dirFwd)
    [System.IO.File]::WriteAllText((Join-Path $UserDir "settings.ini"), $ini.TrimEnd("`r", "`n") + "`n")
    foreach ($f in @((Join-Path $UserDir "settings.ini"), (Join-Path $UserDir "auth.conf"), (Join-Path $UserDir "encryption_key.cfg"),
            (Join-Path $UserDir "nivek_relay_cursor.txt"), (Join-Path $SettingsDir "settings.tres"))) {
        $Before[$f] = Sha $f
    }
    $script:CursorBefore = [long]((Get-Content -Raw -LiteralPath (Join-Path $UserDir "nivek_relay_cursor.txt")) -replace '[^0-9]', '')
    $env:RSO_UPGRADE_DATA_DIR = $dirFwd
    Write-Host "run_upgrade: staged $(Split-Path -Leaf $src); user:// = $UserDir"
}

function Check-Unchanged([string]$path, [string]$label) {
    if (-not (Test-Path -LiteralPath $path)) { Fail "$label was deleted" }
    if ((Sha $path) -ne $Before[$path]) { Fail "$label changed" }
    Write-Host "run_upgrade: $label byte-identical"
}

function Check-UserFiles {
    Check-Unchanged (Join-Path $UserDir "settings.ini") "settings.ini"
    Check-Unchanged (Join-Path $UserDir "auth.conf") "auth.conf"
    Check-Unchanged (Join-Path $UserDir "encryption_key.cfg") "encryption_key.cfg"
    $cursor = Join-Path $UserDir "nivek_relay_cursor.txt"
    if (-not (Test-Path -LiteralPath $cursor)) { Fail "nivek_relay_cursor.txt was deleted" }
    $now = (Get-Content -Raw -LiteralPath $cursor) -replace '[^0-9]', ''
    if (-not $now -or [long]$now -lt $script:CursorBefore) { Fail "relay cursor went from $($script:CursorBefore) to '$now'" }
    if (-not (Test-Path -LiteralPath (Join-Path $SettingsDir "settings.tres"))) { Fail "settings.tres was deleted" }
    if (Test-Path -LiteralPath (Join-Path $SettingsDir "settings.tmp.tres")) { Fail "settings.tmp.tres left behind" }
    if (Test-Path -LiteralPath (Join-Path $UserDir "settings.tres")) { Fail "a settings.tres was written to user://" }
}

function Pre-MigrationCopies {
    @(Get-ChildItem -LiteralPath $SettingsDir -Filter "settings.tres.pre-migration-*" -File)
}

function Check-NoPreMigrationCopy {
    $copies = Pre-MigrationCopies
    if ($copies.Count -ne 0) { Fail "a pre-migration copy was written although no key was renamed" }
}

# Exactly one copy, with the staged settings.tres's bytes.
function Check-OnePreMigrationCopy {
    $copies = Pre-MigrationCopies
    if ($copies.Count -ne 1) { Fail "expected 1 pre-migration copy, found $($copies.Count)" }
    if ((Sha $copies[0].FullName) -ne $Before[(Join-Path $SettingsDir "settings.tres")]) { Fail "pre-migration copy bytes differ from the staged settings.tres" }
}

# Saved settings.tres: settings_file_begin right after the script line,
# settings_file_end the last line (RSSettings.is_cut_off).
function Check-EndMarkers {
    $lines = [System.IO.File]::ReadAllLines((Join-Path $SettingsDir "settings.tres"))
    $i = -1
    for ($k = 0; $k -lt $lines.Count; $k++) { if ($lines[$k].StartsWith("script = ")) { $i = $k; break } }
    if ($i -lt 0 -or $i + 1 -ge $lines.Count -or $lines[$i + 1] -ne "settings_file_begin = true") { Fail "saved settings.tres: settings_file_begin is not right after the script line" }
    if ($lines[$lines.Count - 1] -ne "settings_file_end = true") { Fail "saved settings.tres does not end with settings_file_end = true" }
}

# Second boot on the data the first one left (nothing restaged):
# upgrade_check.gd's "restart" case. Returns the exit code (124 on timeout).
function Restart-Boot {
    $env:RSO_UPGRADE_CASE = "restart"
    $start = (Log-Lines).Count
    $code = Invoke-Watchdog @("--headless", "--path", $Repo, $Scene) $Timeout
    if ($code -eq 124) { return 124 }
    $lines = Log-Lines | Select-Object -Skip $start
    if (-not ($lines | Where-Object { $_.TrimEnd() -eq "UPGRADE_OK" })) { Fail "restart boot: UPGRADE_OK not found, godot exit code $code" }
    if ($code -ne 0) { Fail "restart boot: UPGRADE_OK printed but godot exited $code" }
    $errs = @($lines | Where-Object { $_ -match 'SCRIPT ERROR' })
    if ($errs.Count -gt 0) { $errs | Select-Object -First 5 | ForEach-Object { Write-Host $_ }; Fail "SCRIPT ERROR in the restart boot" }
    Check-UserFiles
    if (-not (Get-Content -Raw -LiteralPath (Join-Path $SettingsDir "settings.tres")).Contains('effects_volume_percent = 37')) { Fail "settings.tres lost the Effects volume after the restart boot" }
    return 0
}

function Boot-Case([string]$src, [string]$checkCase) {
    Write-Host "run_upgrade: importing assets (refreshes the global class cache)"
    $code = Invoke-Watchdog @("--headless", "--path", $Repo, "--import") 300
    if ($code -eq 124) { return 124 }
    Stage-Fixture $src
    $env:RSO_UPGRADE_CASE = $checkCase
    $start = (Log-Lines).Count
    $code = Invoke-Watchdog @("--headless", "--path", $Repo, $Scene) $Timeout
    if ($code -eq 124) { return 124 }
    $lines = Log-Lines | Select-Object -Skip $start
    if (-not ($lines | Where-Object { $_.TrimEnd() -eq "UPGRADE_OK" })) { Fail "UPGRADE_OK not found, godot exit code $code" }
    if ($code -ne 0) { Fail "UPGRADE_OK printed but godot exited $code" }
    $errs = @($lines | Where-Object { $_ -match 'SCRIPT ERROR' })
    if ($errs.Count -gt 0) { $errs | Select-Object -First 5 | ForEach-Object { Write-Host $_ }; Fail "SCRIPT ERROR in the boot" }
    Check-UserFiles
    return 0
}

# Removes the "class": &"X" entries of $StripClasses from the class cache
# (same format handling as STRIP_AWK in run_upgrade.sh).
function Strip-ClassCache([string]$path) {
    $drop = @{}
    foreach ($c in $StripClasses) { $drop["`"class`": &`"$c`""] = $true; $drop["`"class`": `"$c`""] = $true }
    $out = New-Object System.Collections.Generic.List[string]
    $entries = New-Object System.Collections.Generic.List[string]
    $inList = $false; $prefix = ""; $cur = New-Object System.Collections.Generic.List[string]; $keep = $true
    foreach ($line in [System.IO.File]::ReadAllLines($path)) {
        if (-not $inList -and $line -match '^list=.*\[\{$') {
            $inList = $true; $prefix = $line.Substring(0, $line.Length - 1); $entries.Clear(); $cur.Clear(); $keep = $true
            continue
        }
        if ($inList -and ($line -eq "}, {" -or $line -match '^\}\]\)?$')) {
            if ($keep) { $entries.Add(($cur -join "`n")) }
            $cur.Clear(); $keep = $true
            if ($line -ne "}, {") {
                $suffix = $line.Substring(1)
                if ($entries.Count -eq 0) { $out.Add($prefix + $suffix) }
                else { $out.Add($prefix + "{`n" + ($entries -join "`n}, {`n") + "`n}" + $suffix) }
                $inList = $false
            }
            continue
        }
        if ($inList) {
            if ($drop.ContainsKey($line.TrimEnd(','))) { $keep = $false }
            $cur.Add($line)
            continue
        }
        $out.Add($line)
    }
    if ($inList) { Fail "class cache format not recognised (list never closes)" }
    [System.IO.File]::WriteAllText($path, (($out -join "`n") + "`n"))
    $text = [System.IO.File]::ReadAllText($path)
    foreach ($c in $StripClasses) { if ($text -match "`"class`": &?`"$c`"") { Fail "class cache format not recognised: $c still listed" } }
    if ($text -notmatch '"class": &?"RSGoalBar"') { Fail "class cache edit removed unrelated entries" }
}

$saved = @{
    APPDATA = $env:APPDATA; RSO_SMOKE_DATA_DIR = $env:RSO_SMOKE_DATA_DIR
    NIVEK_DEVICE_TOKEN = $env:NIVEK_DEVICE_TOKEN; NIVEK_RELAY_URL = $env:NIVEK_RELAY_URL
    RSO_BOOT_REPAIR_DRY_RUN = $env:RSO_BOOT_REPAIR_DRY_RUN; RSO_BOOT_REPAIRED = $env:RSO_BOOT_REPAIRED
    RSO_UPGRADE_CASE = $env:RSO_UPGRADE_CASE; RSO_UPGRADE_DATA_DIR = $env:RSO_UPGRADE_DATA_DIR
}
$rc = 1
try {
    $env:APPDATA = $Data
    $env:RSO_SMOKE_DATA_DIR = $Data
    foreach ($k in @("NIVEK_DEVICE_TOKEN", "NIVEK_RELAY_URL", "RSO_BOOT_REPAIR_DRY_RUN", "RSO_BOOT_REPAIRED", "RSO_UPGRADE_CASE", "RSO_UPGRADE_DATA_DIR")) {
        Remove-Item "Env:$k" -ErrorAction SilentlyContinue
    }
    Write-Host "run_upgrade: case=$Case godot=$Godot repo=$Repo timeout=${Timeout}s"
    Write-Host "run_upgrade: log=$Log"

    switch ($Case) {
        { $_ -in @("upgrade_preserve", "upgrade_turn_stream_off") } {
            $migrate = $Case -eq "upgrade_turn_stream_off"
            $src = if ($migrate) { Join-Path $FixtureV2 "data\settings.tres" } else { Join-Path $Fixture "data\settings.tres" }
            $rc = Boot-Case $src $(if ($migrate) { "turn_stream_off_migrate" } else { "preserve" })
            if ($rc -eq 0 -and $migrate) {
                # The pre-rename key's value is saved under the new key; the old key
                # is gone; the OBS fields are kept; the retired "Shut down stream"
                # reward toggle's key is dropped.
                $text = Get-Content -Raw -LiteralPath (Join-Path $SettingsDir "settings.tres")
                foreach ($l in @('turn_stream_off_power_up_enabled = true',
                        'obs_websocket_url = "ws://127.0.0.1"', 'obs_websocket_port = 4466',
                        'obs_websocket_password = "fixture-obs-password-not-real"')) {
                    if (-not $text.Contains($l)) { Fail "saved settings.tres lacks: $(($l -split ' =')[0])" }
                }
                if ($text -match '(?m)^stream_blackout_bits_enabled') { Fail "saved settings.tres still holds the old key" }
                if ($text -match '(?m)^shut_down_stream_reward_enabled') { Fail "saved settings.tres still holds the retired reward key" }
            }
            if ($rc -eq 0) {
                $f = Join-Path $SettingsDir "settings.tres"
                if ((Sha $f) -eq $Before[$f]) { Fail "settings.tres was not rewritten" }
                # Saves that moved the tmp file over settings.tres (counted by upgrade_check.gd).
                $savesLine = Log-Lines | Where-Object { $_ -match '^UPGRADE saves_ok=(\d+)$' } | Select-Object -Last 1
                if (-not $savesLine -or [int]($savesLine -replace '^UPGRADE saves_ok=', '') -lt 2) { Fail "expected >= 2 saves through tmp + rename, log says '$savesLine'" }
                $text = Get-Content -Raw -LiteralPath $f
                foreach ($l in @('client_id = "fixture-client-id-not-real"', 'client_secret = "fixture-client-secret-not-real"',
                        'nivek_device_token = "fixture-device-token-not-real"', 'kevin_channel_extras = true', 'thanks_min_bits = 9',
                        'discord_url = "https://discord.gg/fixtureUpgrade"', 'effects_volume_percent = 37',
                        'slots_sound_enabled = false', 'slots_volume_percent = 45')) {
                    if (-not $text.Contains($l)) { Fail "saved settings.tres lacks: $(($l -split ' =')[0])" }
                }
                Check-EndMarkers
                # Pre-migration copy: one (with the staged bytes) for the renamed
                # keys, none for upgrade_preserve.
                if ($migrate) { Check-OnePreMigrationCopy } else { Check-NoPreMigrationCopy }
                # Second boot on that data (nothing restaged): upgrade_check.gd's
                # "restart" case, the saved values and the Effects volume loaded;
                # it migrates nothing and makes no new copy.
                $rc = Restart-Boot
                if ($rc -eq 0) {
                    if ($migrate) { Check-OnePreMigrationCopy } else { Check-NoPreMigrationCopy }
                }
            }
        }
        "upgrade_newer_keys" {
            # The upgrade_v3 file with CRLF line endings and no final newline.
            $src = Join-Path $Work "upgrade_v3_crlf_no_final_newline.tres"
            $v3 = [System.IO.File]::ReadAllText((Join-Path $FixtureV3 "data\settings.tres")).Replace("`r`n", "`n").TrimEnd("`n")
            if (-not $v3.EndsWith("settings_file_end = true")) { Fail "the upgrade_v3 fixture does not end with the end marker" }
            [System.IO.File]::WriteAllText($src, $v3.Replace("`n", "`r`n"))
            $rc = Boot-Case $src "newer_keys"
            if ($rc -eq 0) {
                $f = Join-Path $SettingsDir "settings.tres"
                if ((Sha $f) -eq $Before[$f]) { Fail "settings.tres was not rewritten" }
                $text = Get-Content -Raw -LiteralPath $f
                foreach ($l in @('client_id = "fixture-client-id-not-real"', 'client_secret = "fixture-client-secret-not-real"',
                        'nivek_device_token = "fixture-device-token-not-real"', 'kevin_channel_extras = true', 'thanks_min_bits = 9',
                        'newer_version_count = 12345', 'newer_version_list = Array[String](["one", "two, three"])')) {
                    if (-not $text.Contains($l)) { Fail "saved settings.tres lacks: $(($l -split ' =')[0])" }
                }
                foreach ($k in @("newer_version_note", "newer_version_map")) {
                    if ($text -notmatch "(?m)^$k = ") { Fail "saved settings.tres lacks: $k" }
                }
                if ($text -match '(?m)^max_messages_in_chat') { Fail "saved settings.tres still holds the retired key" }
                Check-EndMarkers
                Check-NoPreMigrationCopy
                $rc = Restart-Boot
                if ($rc -eq 0) {
                    if (-not (Get-Content -Raw -LiteralPath $f).Contains('newer_version_count = 12345')) { Fail "settings.tres lost a newer key after the restart boot" }
                    Check-NoPreMigrationCopy
                }
            }
        }
        { $_ -in @("upgrade_corrupt", "upgrade_wrong_type", "upgrade_truncated") } {
            $src = switch ($Case) {
                "upgrade_corrupt" { Join-Path $Fixture "corrupt\settings_garbage.tres" }
                "upgrade_wrong_type" { Join-Path $Fixture "corrupt\settings_not_rssettings.tres" }
                default { Join-Path $FixtureV3 "truncated\settings_truncated.tres" }
            }
            $checkCase = switch ($Case) { "upgrade_corrupt" { "corrupt" } "upgrade_wrong_type" { "wrong_type" } default { "truncated" } }
            if ($Case -eq "upgrade_truncated") {
                $t = [System.IO.File]::ReadAllText($src)
                if (-not $t.Contains("settings_file_begin = true") -or $t.Contains("settings_file_end")) { Fail "the truncated fixture must hold the begin marker and not the end marker" }
            }
            $rc = Boot-Case $src $checkCase
            if ($rc -eq 0) {
                $f = Join-Path $SettingsDir "settings.tres"
                Check-Unchanged $f "settings.tres"
                $backups = @(Get-ChildItem -LiteralPath $SettingsDir -Filter "settings.tres.unreadable-*" -File)
                if ($backups.Count -ne 1) { Fail "expected 1 backup copy, found $($backups.Count)" }
                if ((Sha $backups[0].FullName) -ne $Before[$f]) { Fail "backup bytes differ from settings.tres" }
                if (-not (Log-Lines | Where-Object { $_ -match '^UPGRADE saves_refused=[1-9][0-9]*$' })) { Fail "saves were not refused" }
                if ($Case -eq "upgrade_truncated" -and -not (Log-Lines | Where-Object { $_ -match '^UPGRADE mid_line_cuts OK' })) { Fail "the mid-line cut check did not run or failed" }
                Check-NoPreMigrationCopy
            }
        }
        "stale_cache_dry_run" {
            $cache = Join-Path $Repo ".godot\global_script_class_cache.cfg"
            if (-not (Test-Path -LiteralPath $cache)) { Fail "no class cache in $Repo\.godot; run the import first" }
            & robocopy.exe $Repo $Scratch /E /XD (Join-Path $Repo ".git") /XF nivek_relay.env .git /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { Fail "copying the checkout failed (robocopy $LASTEXITCODE)" }
            $scratchCache = Join-Path $Scratch ".godot\global_script_class_cache.cfg"
            Strip-ClassCache $scratchCache
            $sum = Sha $scratchCache
            $env:RSO_BOOT_REPAIR_DRY_RUN = "1"
            $code = Invoke-Watchdog @("--headless", "--path", $Scratch) $Timeout
            Remove-Item Env:RSO_BOOT_REPAIR_DRY_RUN -ErrorAction SilentlyContinue
            if ($code -eq 124) { $rc = 124 }
            else {
                if ($code -ne $DryRunExit) { Fail "godot exited $code, expected $DryRunExit (RSBoot dry run)" }
                $line = Log-Lines | Where-Object { $_ -match '^RSBOOT missing=' } | Select-Object -First 1
                if (-not $line) { Fail "no 'RSBOOT missing=' line" }
                Write-Host "run_upgrade: decision: $line"
                if (-not $line.StartsWith("RSBOOT missing=[$($StripClasses -join ', ')] action=")) { Fail "decision line does not list exactly $($StripClasses -join ', ')" }
                $want = if ($line.Contains(" editor=true ")) { "import+restart" } else { "error" }
                if (-not $line.Contains(" action=$want ")) { Fail "expected action=$want" }
                if ((Sha $scratchCache) -ne $sum) { Fail "the dry run changed the class cache" }
                $errs = @(Log-Lines | Where-Object { $_ -match 'SCRIPT ERROR' })
                if ($errs.Count -gt 0) { $errs | Select-Object -First 5 | ForEach-Object { Write-Host $_ }; Fail "SCRIPT ERROR in the dry run" }
                $rc = 0
            }
        }
    }
    if ($rc -eq 124) { Write-Host "run_upgrade: FAIL (timed out)" }
    elseif ($rc -eq 0) { Write-Host "run_upgrade: PASS ($Case)" }
} catch {
    $msg = $_.Exception.Message
    if ($msg.StartsWith("UPGRADE_FAIL: ")) { $msg = $msg.Substring(14) }
    Write-Host "run_upgrade: FAIL ($Case`: $msg)"
    Log-Lines | Where-Object { $_ -match '^UPGRADE .* FAIL' } | ForEach-Object { Write-Host $_ }
    $rc = 1
} finally {
    foreach ($k in $saved.Keys) {
        if ($null -eq $saved[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
        else { Set-Item "Env:$k" $saved[$k] }
    }
    if ($env:SMOKE_KEEP_DATA -ne "1") { Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue }
    else { Write-Host "run_upgrade: kept $Work" }
}
exit $rc
