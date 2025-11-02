<#
  mahima_deploy_final_with_bundle_patch.ps1
  Deployment script for Mahima (frontend + backend)
  - publishes backend, copies to C:\inetpub\wwwroot\MahimaApi\publish (MIRROR)
  - builds/copies frontend to C:\inetpub\wwwroot (NO-MIRROR)
  - writes UTF-8 web.config
  - normalizes textual static files to UTF-8 (no BOM), excluding API publish
  - POST-DEPLOY: scans deployed bundles for hardcoded localhost:5001 and patches them to "/api" with backups
  - robust copying, ACLs, apppool restart, verification
  Run as Administrator.
#>

# -------- CONFIG --------
$frontendSrc     = 'C:\Users\Administrator\projects\mahima-frontend'
$backendSrc      = 'C:\Projects\Mahima.Api\Mahima.Api'
$siteRoot        = 'C:\inetpub\wwwroot'
$apiRoot         = Join-Path $siteRoot 'MahimaApi'
$apiPublishPath  = Join-Path $apiRoot 'publish'
$apiAppPoolName  = 'MahimaApi'

$timestamp = (Get-Date).ToString('yyyyMMdd_HHmmss')
$temp = Join-Path $env:TEMP ('mahima_deploy_' + $timestamp)
$backendPublishTemp = Join-Path $temp 'backend_publish'
$logPath = Join-Path $env:TEMP ('mahima_deploy_log_' + $timestamp + '.txt')

Start-Transcript -Path $logPath -Force

function Log($msg, $color = 'Gray') {
  Write-Host $msg -ForegroundColor $color
}
function Abort($msg) {
  Write-Host "`nERROR: $msg" -ForegroundColor Red
  Stop-Transcript | Out-Null
  exit 1
}
function EnsureDir($p) {
  if (-not (Test-Path $p)) {
    New-Item -ItemType Directory -Force -Path $p | Out-Null
    Log ("Created folder: ${p}") "Cyan"
  }
}

# general robocopy with MIR (for backend publish) - returns exit code
function Run-Robocopy-Mirror($src, $dest, $maxAttempts = 3) {
  EnsureDir $src; EnsureDir $dest
  for ($i=1; $i -le $maxAttempts; $i++) {
    Log ("Robocopy (mirror) attempt #${i}: ${src} -> ${dest}") "Yellow"
    & robocopy $src $dest /E /MIR /NP /COPY:DAT /R:3 /W:5 /NFL /NDL
    $rc = $LASTEXITCODE
    Log ("robocopy exit code: ${rc}") "Gray"
    if ($rc -ge 0 -and $rc -le 7) { Log ("Robocopy succeeded (code ${rc})") "Green"; return $rc }
    Log ("Robocopy returned ${rc} - retrying...") "Red"
    Start-Sleep -Seconds 2
  }
  return $rc
}

# safe copy for frontend (DO NOT MIRROR) — copies files and directories but does not delete extras in dest
function Copy-Frontend-NoMirror($src, $dest) {
  EnsureDir $src; EnsureDir $dest
  Log ("Copying frontend (no-mirror) ${src} -> ${dest}") "Cyan"
  # Use robocopy without /MIR so we don't purge destination
  & robocopy $src $dest /E /NP /COPY:DAT /R:3 /W:5 /NFL /NDL
  $rc = $LASTEXITCODE
  Log ("robocopy (no-mirror) exit code: ${rc}") "Gray"
  return $rc
}

# -------- START --------
Log ("==== Mahima Deployment Started at ${timestamp} ====") "Cyan"
EnsureDir $siteRoot; EnsureDir $apiRoot; EnsureDir $apiPublishPath; EnsureDir $backendPublishTemp

if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { Abort "dotnet not found in PATH." }
if (-not (Get-Command robocopy -ErrorAction SilentlyContinue)) { Abort "robocopy not found in PATH." }

# -------- BACKEND PUBLISH --------
if (-not (Test-Path $backendSrc)) { Abort ("Backend source not found at ${backendSrc}") }
Log ("Publishing backend from ${backendSrc} ...") "Cyan"
Push-Location $backendSrc
try { dotnet publish -c Release -o $backendPublishTemp } catch { Pop-Location; Abort ("dotnet publish failed: " + $_.Exception.Message) }
Pop-Location

# find published location with Mahima.Api.dll
$found = Get-ChildItem -Path $backendPublishTemp -Filter 'Mahima.Api.dll' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $found) { Abort ("Publish did not produce Mahima.Api.dll under ${backendPublishTemp}") }
$publishSource = $found.DirectoryName
Log ("Detected published files under: ${publishSource}") "Green"

# stop app pool
Import-Module WebAdministration -ErrorAction SilentlyContinue
Log ("Stopping AppPool: ${apiAppPoolName}") "Yellow"
if (Get-Command Stop-WebAppPool -ErrorAction SilentlyContinue) { Stop-WebAppPool -Name $apiAppPoolName -ErrorAction SilentlyContinue }
else { & "$env:windir\system32\inetsrv\appcmd.exe" stop apppool /apppool.name:$apiAppPoolName 2>$null }

# copy backend (MIRROR)
$rc = Run-Robocopy-Mirror $publishSource $apiPublishPath 3
Log ("robocopy final code: ${rc}") "Gray"

# flatten nested publish if needed
$critical = Join-Path $apiPublishPath 'Mahima.Api.dll'
if (-not (Test-Path $critical)) {
  $foundDest = Get-ChildItem -Path $apiPublishPath -Filter 'Mahima.Api.dll' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($foundDest) {
    Log ("Mahima.Api.dll copied to nested folder: ${foundDest.DirectoryName}. Flattening.") "Yellow"
    Get-ChildItem -Path $foundDest.DirectoryName -File -Recurse | ForEach-Object {
      $rel = $_.FullName.Substring($foundDest.DirectoryName.Length).TrimStart('\')
      $destPath = Join-Path $apiPublishPath $rel
      EnsureDir (Split-Path $destPath -Parent)
      Copy-Item -Path $_.FullName -Destination $destPath -Force
    }
  } else { Abort ("Critical file missing at ${critical}") }
}

if (-not (Test-Path $critical)) { Abort ("After attempt, critical file missing: ${critical}") }
Log ("Backend critical file at: ${critical}") "Green"

# grant ACLs
try {
  $appPoolIdentity = "IIS AppPool\$apiAppPoolName"
  Log ("Granting ACL to ${appPoolIdentity} on ${apiPublishPath}") "Yellow"
  & icacls $apiPublishPath /grant "$($appPoolIdentity):(OI)(CI)RX" /T /C | Out-Null
  Log "ACLs applied." "Green"
} catch { Log ("Warning: ACL grant failed: " + $_.Exception.Message) "Red" }

# start apppool
Log ("Starting AppPool: ${apiAppPoolName}") "Cyan"
if (Get-Command Start-WebAppPool -ErrorAction SilentlyContinue) { Start-WebAppPool -Name $apiAppPoolName -ErrorAction SilentlyContinue }
else { & "$env:windir\system32\inetsrv\appcmd.exe" start apppool /apppool.name:$apiAppPoolName 2>$null }

Start-Sleep -Seconds 1

# -------- FRONTEND BUILD & COPY (NO MIRROR) --------
if (Test-Path $frontendSrc) {
  Log "`nBuilding frontend (npm ci && npm run build)..." "Cyan"
  Push-Location $frontendSrc
  try {
    npm ci --no-audit --no-fund
    npm run build
  } catch {
    Log ("Warning: frontend build failed: " + $_.Exception.Message) "Yellow"
  }
  Pop-Location

  $distDir = Join-Path $frontendSrc 'dist'
  if (Test-Path $distDir) {
    $rc2 = Copy-Frontend-NoMirror $distDir $siteRoot
    Log ("Frontend copy returned code: ${rc2}") "Gray"
  } else { Log ("Warning: dist folder not found at ${distDir} - skipping frontend copy") "Yellow" }
} else { Log ("Frontend source missing: ${frontendSrc} - skipping frontend build") "Yellow" }

# -------- WRITE web.config (UTF-8 no BOM) --------
$frontendWebConfig = Join-Path $siteRoot 'web.config'
$webConfigText = @'
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <system.webServer>
    <defaultDocument><files><clear/><add value="index.html"/></files></defaultDocument>
    <staticContent>
      <remove fileExtension=".html" />
      <remove fileExtension=".htm" />
      <remove fileExtension=".js" />
      <remove fileExtension=".css" />
      <remove fileExtension=".json" />
      <remove fileExtension=".map" />
      <remove fileExtension=".svg" />
      <mimeMap fileExtension=".html" mimeType="text/html; charset=utf-8" />
      <mimeMap fileExtension=".htm"  mimeType="text/html; charset=utf-8" />
      <mimeMap fileExtension=".js"   mimeType="application/javascript; charset=utf-8" />
      <mimeMap fileExtension=".css"  mimeType="text/css; charset=utf-8" />
      <mimeMap fileExtension=".json" mimeType="application/json; charset=utf-8" />
      <mimeMap fileExtension=".map"  mimeType="application/json; charset=utf-8" />
      <mimeMap fileExtension=".svg"  mimeType="image/svg+xml; charset=utf-8" />
    </staticContent>
    <proxy><reverseProxy enabled="true" /></proxy>
    <rewrite>
      <rules>
        <rule name="Proxy to API" stopProcessing="true">
          <match url="^api/(.*)" />
          <action type="Rewrite" url="http://localhost:5001/api/{R:1}" />
        </rule>
        <rule name="RedirectRootToIndex" stopProcessing="true">
          <match url="^$" />
          <action type="Redirect" url="/index.html" redirectType="Found" />
        </rule>
        <rule name="IgnoreStaticAssets" stopProcessing="true">
          <match url="^(assets|static|favicon\.ico|manifest\.json|robots\.txt)(.*)" ignoreCase="true" />
          <action type="None" />
        </rule>
        <rule name="ReverseProxy_Api" stopProcessing="true">
          <match url="^api(.*)" ignoreCase="true" />
          <action type="Rewrite" url="http://localhost:5001/{R:0}" logRewrittenUrl="true" />
        </rule>
        <rule name="IgnoreExistingFiles" stopProcessing="true">
          <match url="^(.*)$" />
          <conditions><add input="{REQUEST_FILENAME}" matchType="IsFile" /></conditions>
          <action type="None" />
        </rule>
        <rule name="IgnoreExistingDirectories" stopProcessing="true">
          <match url="^(.*)$" />
          <conditions><add input="{REQUEST_FILENAME}" matchType="IsDirectory" /></conditions>
          <action type="None" />
        </rule>
        <rule name="ReactSPA_Fallback" stopProcessing="true">
          <match url=".*" />
          <conditions>
            <add input="{REQUEST_URI}" pattern="^/api" negate="true" />
            <add input="{REQUEST_URI}" pattern="\.[a-zA-Z0-9]{1,8}$" negate="true" />
          </conditions>
          <action type="Rewrite" url="/index.html" />
        </rule>
      </rules>
      <outboundRules>
        <rule name="Append-Charset-If-Missing" preCondition="NoCharsetAndTextType">
          <match serverVariable="RESPONSE_Content_Type" pattern="^(.*)$" />
          <action type="Rewrite" value="{R:1}; charset=utf-8" />
        </rule>
        <preConditions>
          <preCondition name="NoCharsetAndTextType">
            <add input="{RESPONSE_Content_TYPE}" pattern="charset=" negate="true" />
            <add input="{RESPONSE_Content_TYPE}" pattern="^(text/html|application/javascript|text/css|application/json|image/svg+xml)" />
          </preCondition>
        </preConditions>
      </outboundRules>
    </rewrite>
    <httpProtocol>
      <customHeaders><add name="X-Content-Type-Options" value="nosniff" /></customHeaders>
    </httpProtocol>
  </system.webServer>
</configuration>
'@

# write UTF-8 without BOM
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($frontendWebConfig, $webConfigText, $utf8NoBom)
Log ("Wrote web.config to ${frontendWebConfig} (UTF-8 no BOM)") "Green"

# -------- NORMALIZE TEXT FILES (EXCLUDE API PUBLISH) --------
Log "`nNormalizing text files under ${siteRoot} to UTF-8 (no BOM), excluding ${apiPublishPath}..." "Cyan"
$backupTextDir = Join-Path $siteRoot ("backup_textfiles_${timestamp}")
EnsureDir $backupTextDir
$exts = @('*.html','*.ht','*.js','*.css','*.json','*.map','*.svg')
foreach ($pattern in $exts) {
  $files = Get-ChildItem -Path $siteRoot -Include $pattern -Recurse -File -ErrorAction SilentlyContinue |
           Where-Object { $_.FullName -notlike ("$apiPublishPath*") }
  foreach ($f in $files) {
    try {
      $relative = $f.FullName.Substring($siteRoot.Length).TrimStart('\')
      $backupPath = Join-Path $backupTextDir $relative
      EnsureDir (Split-Path $backupPath -Parent)
      Copy-Item -Path $f.FullName -Destination $backupPath -Force

      $content = [System.IO.File]::ReadAllText($f.FullName)
      [System.IO.File]::WriteAllText($f.FullName, $content, $utf8NoBom)
      Log ("Normalized (UTF-8 no BOM): ${($f.FullName)}") "Green"
    } catch {
      Log ("Warning: failed normalizing ${($f.FullName)}: " + $_.Exception.Message) "Yellow"
    }
  }
}
Log ("Backups of originals stored at: ${backupTextDir}") "Gray"

# -------- POST-DEPLOY BUNDLE PATCH: replace hardcoded localhost:5001 -> /api in deployed bundles --------
Log "`nScanning deployed JS bundles for hardcoded 'localhost:5001'..." "Cyan"
# find candidate JS files under site root excluding the API publish folder
$bundleMatches = Select-String -Path (Join-Path $siteRoot '**\*.js') -Pattern 'localhost:5001' -SimpleMatch -ErrorAction SilentlyContinue |
                 Where-Object { $_.Path -notlike ("$apiPublishPath*") } | Select-Object -Unique Path

if ($bundleMatches -and $bundleMatches.Count -gt 0) {
  $patchBackupDir = Join-Path $siteRoot ("bundle_patch_backups_${timestamp}")
  EnsureDir $patchBackupDir
  foreach ($m in $bundleMatches) {
    $filePath = $m.Path
    Log ("Found match in: ${filePath}") "Yellow"
    $bak = Join-Path $patchBackupDir ([IO.Path]::GetFileName($filePath) + ".bak_${timestamp}")
    Copy-Item -Path $filePath -Destination $bak -Force
    Log ("Backup created: ${bak}") "Green"

    try {
      $text = [System.IO.File]::ReadAllText($filePath)
      # first replace the full API root if present, then fallback replace the bare host
      $text = $text -replace 'http://localhost:5001/api', '/api'
      $text = $text -replace 'http://localhost:5001', '/api'
      [System.IO.File]::WriteAllText($filePath, $text, $utf8NoBom)
      Log ("Patched: ${filePath}") "Green"
    } catch {
      Log ("Warning: failed patching ${filePath}: " + $_.Exception.Message) "Red"
    }
  }
  Log ("Patched bundles backup stored at: ${patchBackupDir}") "Gray"
} else {
  Log ("No deployed bundles needed patching.") "Gray"
}

# ensure replaced strings no longer present
$remaining = Select-String -Path (Join-Path $siteRoot '**\*.js') -Pattern 'localhost:5001' -SimpleMatch -ErrorAction SilentlyContinue | Where-Object { $_.Path -notlike ("$apiPublishPath*") }
if (-not $remaining) { Log ("No remaining 'localhost:5001' occurrences in deployed wwwroot JS files.") "Green" } else { Log ("WARNING: some occurrences still remain - inspect:") "Red"; $remaining | Format-Table Path,LineNumber -AutoSize }

# restart IIS so updated bundles are served
Log "`nRestarting IIS to pick up patched bundles..." "Yellow"
iisreset /noforce | Out-Null
Log ("IIS restarted.") "Green"

# final verification: ensure critical backend file still exists
if (-not (Test-Path $critical)) { Abort ("Post-deploy verification failed: critical file missing ${critical}") }
Log ("Deployment finished. Critical file: ${critical}") "Green"

Stop-Transcript | Out-Null
