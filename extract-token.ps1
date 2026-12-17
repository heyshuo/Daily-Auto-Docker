<#
.SYNOPSIS
    Export the phone:AT:RT token string from a locally installed WorkBuddy desktop client.

.DESCRIPTION
    Supports WorkBuddy 5.6+ encrypted credentials ($wbEncrypted / suite 1 / sym-v1).
    Reads the auth file, then decrypts encrypted fields using the real Electron
    app located via activation.record. Read-only: it never modifies the client
    login state and never sends network requests. Works in Windows Sandbox.

    Tolerates layout changes between WorkBuddy versions: probe several auth-file
    locations and several token field containers, and report every path tried.

.PARAMETER Phone
    Phone number of the currently signed-in WorkBuddy account.
    Prompts interactively when omitted (not needed with -Doctor).

.PARAMETER WorkbuddyExe
    Full path to WorkBuddy.exe (launcher) or WorkBuddy-app.exe. Optional.

.PARAMETER OutFile
    Optional. Write the result to this file (useful with Sandbox shared folders).

.PARAMETER AuthFile
    Optional. Explicit path to workbuddy-desktop.info. Takes priority over auto detection.

.PARAMETER Doctor
    Print diagnostics only: auth-file candidates, field names, token kinds,
    Electron app candidates. Never prints token values or decrypts anything.

.EXAMPLE
    .\extract-token.ps1

.EXAMPLE
    .\extract-token.ps1 -Phone 13800138000 -OutFile C:\share\token.txt

.EXAMPLE
    .\extract-token.ps1 -WorkbuddyExe "D:\WorkBuddy\WorkBuddy.exe"

.EXAMPLE
    .\extract-token.ps1 -Doctor
#>
[CmdletBinding()]
param(
    [string]$Phone,
    [string]$WorkbuddyExe,
    [string]$OutFile,
    [string]$AuthFile,
    [switch]$Doctor
)

$ErrorActionPreference = "Stop"

function Fail([string]$message) {
    throw $message
}

# 1. Phone number (diagnostics mode does not need one)
if (-not $Doctor) {
    if ($Phone) {
        $Phone = $Phone.Trim()
    } else {
        $Phone = (Read-Host "Enter the WorkBuddy account phone number").Trim()
    }
    if ($Phone -notmatch '^\+?[0-9]{5,20}$') {
        Fail "Invalid phone number format."
    }
}

# 2. Auth file: probe every known location, honour -AuthFile
$authCandidates = @()
if ($AuthFile) { $authCandidates += $AuthFile }
$authCandidates += @(
    (Join-Path $env:USERPROFILE ".workbuddy\auth\workbuddy-desktop.info"),
    (Join-Path $env:LOCALAPPDATA "CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info"),
    (Join-Path $env:APPDATA "WorkBuddy\auth\workbuddy-desktop.info")
)
$existing = @($authCandidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)
if ($existing.Count -eq 0) {
    $tried = ($authCandidates -join "`n    ")
    if ($Doctor) {
        Write-Host "Auth file not found. Tried:`n    $tried"
        return
    }
    Fail "Auth file not found. Tried:`n    $tried`nSign in to WorkBuddy desktop first, or pass -AuthFile."
}
$authPath = $existing[0]
Write-Host "Auth file: $authPath" -ForegroundColor DarkGray
try {
    $data = Get-Content -LiteralPath $authPath -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    Fail "Auth file is not valid JSON: $($_.Exception.Message)"
}

# 3. Locate token fields across all known containers
function Find-Field([object]$root, [string]$name) {
    if ($null -eq $root) { return $null }
    $containers = @($root)
    $authProp = $root.PSObject.Properties['auth']
    if ($authProp -and $authProp.Value) { $containers += $authProp.Value }
    foreach ($key in @('accounts', 'allAccounts')) {
        $p = $root.PSObject.Properties[$key]
        if ($p -and $p.Value -is [array] -and $p.Value.Count -gt 0) { $containers += $p.Value[0] }
    }
    foreach ($c in $containers) {
        if ($null -eq $c) { continue }
        $p = $c.PSObject.Properties[$name]
        if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne "") { return $p.Value }
    }
    return $null
}

$atRaw = Find-Field $data 'accessToken'
$rtRaw = Find-Field $data 'refreshToken'

$topFields = ($data.PSObject.Properties.Name -join ', ')
$authFields = if ($data.auth) { ($data.auth.PSObject.Properties.Name -join ', ') } else { '(none)' }
if ($null -eq $atRaw -or $null -eq $rtRaw) {
    if ($Doctor) {
        Write-Host "Token fields missing. Top-level: $topFields ; auth: $authFields"
        return
    }
    Fail "Auth file found but accessToken/refreshToken missing. Top-level: $topFields ; auth: $authFields"
}

# 4. Classify token representation
function Get-TokenKind($v) {
    if ($null -eq $v) { return 'missing' }
    if ($v -is [string]) { return 'plain' }
    if ($v.PSObject.Properties['$wbEncrypted'] -and "$($v.'$wbEncrypted')" -eq '1' -and $v.PSObject.Properties['envelope']) {
        return 'encrypted'
    }
    return 'unknown'
}
$atKind = Get-TokenKind $atRaw
$rtKind = Get-TokenKind $rtRaw
$atEncrypted = ($atKind -eq 'encrypted')
$rtEncrypted = ($rtKind -eq 'encrypted')
$needDecrypt = $atEncrypted -or $rtEncrypted

if (($atKind -eq 'unknown' -or $rtKind -eq 'unknown') -and -not $Doctor) {
    Fail "Unrecognized credential format (AT=$atKind, RT=$rtKind). Run with -Doctor to inspect the auth file, or -AuthFile to point at the right one."
}

# 5. Helper JS (structure only; prints one JSON line prefixed with WB_RESULT:)
$helperJs = @'
'use strict';
const crypto = require('crypto');
function fail(reason) { throw { reason: reason }; }
function decodeField(field) {
  if (!field || field.$wbEncrypted !== 1 || typeof field.envelope !== 'string') fail('FORMAT');
  let env;
  try { env = JSON.parse(Buffer.from(field.envelope, 'base64').toString('utf8')); }
  catch (e) { fail('FORMAT'); }
  if (!env || env.suite !== 1) fail('SUITE');
  if (typeof env.keyId !== 'string' || !/^[0-9a-f]{16}$/.test(env.keyId)) fail('FORMAT');
  return env;
}
function nativeStorage() {
  try {
    const s = process._linkedBinding('electron_browser_workbuddy_storage');
    if (!s || typeof s.loggerGet !== 'function') fail('RUNTIME');
    return s;
  } catch (e) { fail('RUNTIME'); }
}
let payload;
try { payload = JSON.parse(nativeStorage().loggerGet()); }
catch (e) { fail('RUNTIME'); }
if (!payload || payload.version !== 1 || typeof payload.atRestSecretKey !== 'string') fail('RUNTIME');
const rawSecret = Buffer.from(payload.atRestSecretKey, 'base64');
if (rawSecret.length !== 32 || rawSecret.toString('base64') !== payload.atRestSecretKey) fail('RUNTIME');
const key = crypto.createHash('sha256').update(payload.atRestSecretKey, 'utf8').digest();
function lp(s) {
  const b = Buffer.from(s, 'utf8');
  const n = Buffer.alloc(4); n.writeUInt32BE(b.length);
  return Buffer.concat([n, b]);
}
function open(env) {
  const derived = crypto.createHash('sha256').update(key).digest('hex').slice(0, 16);
  if (derived !== env.keyId) fail('KEYID');
  const aad = Buffer.concat([
    Buffer.from('WB-AAD\0', 'ascii'), Buffer.from([1]),
    lp('WBEV1'), lp('sym-v1'), Buffer.from([0, 0, 0, 1]),
    lp(env.keyId), Buffer.from([2, 0, 0])
  ]);
  try {
    const d = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(env.nonce, 'base64'), { authTagLength: 16 });
    d.setAAD(aad);
    d.setAuthTag(Buffer.from(env.authTag, 'base64'));
    const plain = Buffer.concat([d.update(Buffer.from(env.ciphertext, 'base64')), d.final()]);
    const token = plain.toString('utf8');
    if (!/^[A-Za-z0-9._~+/-]+=*$/.test(token)) fail('PLAIN');
    return token;
  } catch (e) { fail('DECRYPT'); }
}
process.stdin.setEncoding('utf8');
let input = '';
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  try {
    const req = JSON.parse(input);
    const out = { ok: true };
    if (req.at) out.at = open(decodeField(req.at));
    if (req.rt) out.rt = open(decodeField(req.rt));
    process.stdout.write('\nWB_RESULT:' + JSON.stringify(out) + '\n');
  } catch (e) {
    process.stdout.write('\nWB_RESULT:' + JSON.stringify({ ok: false, reason: (e && e.reason) || 'ERROR' }) + '\n');
  }
  process.exit(0);
});
'@

# 6. Locate the real Electron app across every known install location
function Find-AppExe([string]$override) {
    if ($override) {
        $p = [IO.Path]::GetFullPath($override)
        if (Test-Path -LiteralPath $p -PathType Leaf) { return ,@($p) }
    }
    $launcher = Join-Path $env:LOCALAPPDATA "Programs\WorkBuddy\WorkBuddy.exe"
    $roots = @()
    if (Test-Path -LiteralPath $launcher -PathType Leaf) { $roots += (Split-Path -Path $launcher -Parent) }
    foreach ($pf in @($env:PROGRAMFILES, ${env:PROGRAMFILES(X86)}, $env:LOCALAPPDATA)) {
        if (-not $pf) { continue }
        $cand = Join-Path $pf "WorkBuddy"
        if (Test-Path -LiteralPath $cand -PathType Container) { $roots += $cand }
    }
    $uninstallKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($hive in $uninstallKeys) {
        Get-ItemProperty $hive -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like '*WorkBuddy*' -and $_.InstallLocation } |
            ForEach-Object { $roots += $_.InstallLocation }
    }
    $roots = @($roots | Where-Object { $_ } | Select-Object -Unique)

    $candidates = @()
    foreach ($root in $roots) {
        $versionsDir = Join-Path $root "versions"
        $version = $null
        $record = Join-Path $root "activation.record"
        if (Test-Path -LiteralPath $record) {
            $lines = @(Get-Content -LiteralPath $record -ErrorAction SilentlyContinue)
            if ($lines.Count -ge 4 -and $lines[0] -eq "WB-ACTIVATION-1" -and $lines[3] -match '^\d+(\.\d+){1,3}$') {
                $version = $lines[3]
            }
        }
        if ($version -and (Test-Path -LiteralPath (Join-Path $versionsDir $version) -PathType Container)) {
            $candidates += (Join-Path (Join-Path $versionsDir $version) "WorkBuddy-app.exe")
        }
        if (Test-Path -LiteralPath $versionsDir -PathType Container) {
            $dirs = @(Get-ChildItem -LiteralPath $versionsDir -Directory -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' } |
                      Sort-Object { [version]$_.Name } -Descending)
            foreach ($d in $dirs) {
                $candidates += (Join-Path $d.FullName "WorkBuddy-app.exe")
            }
        }
        $candidates += (Join-Path $root "WorkBuddy-app.exe")
    }
    $candidates += $launcher
    return @($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -Unique)
}

# 7. Doctor mode: diagnostics only, no token values and no decryption
if ($Doctor) {
    Write-Host "==== WorkBuddy token doctor ===="
    Write-Host "Auth file: $authPath"
    Write-Host "Top-level fields: $topFields"
    Write-Host "auth fields: $authFields"
    Write-Host "AT kind: $atKind"
    Write-Host "RT kind: $rtKind"
    $exeList = @(Find-AppExe $WorkbuddyExe)
    Write-Host "Electron app candidates: $($exeList.Count)"
    $exeList | ForEach-Object { Write-Host "    $_" }
    Write-Host "==== end doctor (no token values printed) ===="
    return
}

$atValue = if ($atEncrypted) { $null } else { [string]$atRaw }
$rtValue = if ($rtEncrypted) { $null } else { [string]$rtRaw }

if ($needDecrypt) {
    Write-Host "Encrypted fields detected. Locating WorkBuddy Electron app..." -ForegroundColor DarkGray
    $appExes = @(Find-AppExe $WorkbuddyExe)
    if ($appExes.Count -eq 0) {
        Fail "WorkBuddy Electron app not found. Use -WorkbuddyExe to specify its path."
    }

    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($helperJs))
    $req = @{
        at = if ($atEncrypted) { $atRaw } else { $null }
        rt = if ($rtEncrypted) { $rtRaw } else { $null }
    } | ConvertTo-Json -Depth 10 -Compress

    $done = $false
    $lastReason = ""
    foreach ($exe in $appExes) {
        Write-Host "  Trying: $exe" -ForegroundColor DarkGray
        $process = New-Object System.Diagnostics.Process
        try {
            $info = New-Object System.Diagnostics.ProcessStartInfo
            $info.FileName = $exe
            $info.Arguments = '-e "eval(Buffer.from(''' + $encoded + ''',''base64'').toString(''utf8''))"'
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $info.RedirectStandardInput = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            # Drop inherited Electron/Node/WorkBuddy variables. Leftovers here can
            # make the child attach to the running instance or crash at startup.
            foreach ($k in @($info.EnvironmentVariables.Keys)) {
                if ($k -imatch '^(NODE_|ELECTRON_|WORKBUDDY_)') {
                    $info.EnvironmentVariables.Remove($k)
                }
            }
            $info.EnvironmentVariables["ELECTRON_RUN_AS_NODE"] = "1"
            $process.StartInfo = $info
            [void]$process.Start()
            $outTask = $process.StandardOutput.ReadToEndAsync()
            $errTask = $process.StandardError.ReadToEndAsync()
            $process.StandardInput.Write($req)
            $process.StandardInput.Close()
            if (-not $process.WaitForExit(30000)) {
                $process.Kill()
                $lastReason = "TIMEOUT"
                continue
            }
            $out = $outTask.GetAwaiter().GetResult()
            [void]$errTask.GetAwaiter().GetResult()
            $result = $null
            foreach ($line in ($out -split "`r?`n")) {
                if ($line -match 'WB_RESULT:(.*)$') {
                    try { $result = $Matches[1] | ConvertFrom-Json } catch {}
                }
            }
            if ($result -and $result.ok) {
                if ($atEncrypted) { $atValue = [string]$result.at }
                if ($rtEncrypted) { $rtValue = [string]$result.rt }
                $done = $true
                break
            }
            if ($result -and $result.reason) { $lastReason = [string]$result.reason }
            else { $lastReason = "NO_RESULT" }
        } catch {
            $lastReason = "RUNTIME_ERROR"
        } finally {
            $process.Dispose()
        }
    }
    if (-not $done) {
        $reasonText = switch ($lastReason) {
            'RUNTIME'       { "the WorkBuddy build does not expose the native decryption interface (electron_browser_workbuddy_storage.loggerGet)" }
            'RUNTIME_ERROR' { "the WorkBuddy app could not be started as a Node runtime" }
            'TIMEOUT'       { "the WorkBuddy app did not respond within 30s" }
            'KEYID'         { "the stored key no longer matches the credential (sign out and back in inside WorkBuddy)" }
            'SUITE'         { "the credential encryption suite is not supported by this script" }
            'FORMAT'        { "the credential envelope format is not recognized" }
            default         { $lastReason }
        }
        Fail ("Decryption failed: $reasonText. Tried: " + ($appExes -join ', ') + ". Use -WorkbuddyExe to point at a compatible client (for example 5.6.x).")
    }
}

# 8. Normalize and validate
foreach ($pair in @(@("AT", $atValue), @("RT", $rtValue))) {
    $name = $pair[0]
    $v = [string]$pair[1]
    $v = $v.Trim()
    for ($i = 0; $i -lt 2; $i++) {
        try {
            $decoded = ConvertFrom-Json -InputObject $v -ErrorAction Stop
            if ($decoded -isnot [string]) { break }
            $v = $decoded.Trim()
        } catch { break }
    }
    if (-not $v -or $v -cnotmatch '^[A-Za-z0-9._~+/-]+=*$') {
        Fail "$name is empty or malformed. Run with -Doctor to inspect the auth file."
    }
    if ($name -eq "AT") { $atValue = $v } else { $rtValue = $v }
}

# 9. Output
$text = "{0}:{1}:{2}" -f $Phone, $atValue, $rtValue
Write-Output $text

if ($OutFile) {
    try {
        [IO.File]::WriteAllText($OutFile, $text, (New-Object Text.UTF8Encoding($false)))
        Write-Host "Written to file: $OutFile" -ForegroundColor Green
    } catch {
        Write-Host "Failed to write file: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

try {
    Set-Clipboard -Value $text -ErrorAction Stop
    Write-Host "Copied to clipboard." -ForegroundColor Green
} catch {
    Write-Host "Clipboard unavailable. Copy the output above manually." -ForegroundColor Yellow
}
