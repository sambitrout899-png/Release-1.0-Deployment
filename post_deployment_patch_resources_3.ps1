$index = "C:\inetpub\wwwroot\index.html"
if (-not (Test-Path $index)) { Write-Error "index.html not found at $index"; exit }

# backup current index.html
Copy-Item -LiteralPath $index -Destination ($index + ".bak3") -Force
Write-Host "Backup created: $index.bak3"

# Replace localhost:5001/api and localhost:5001 with production host
(Get-Content -Raw -LiteralPath $index) `
  -replace "http://localhost:5001/api","http://www.mahimaministries.com/api" `
  -replace "http://localhost:5001","http://www.mahimaministries.com" |
  Set-Content -LiteralPath $index -Force

Write-Host "index.html updated. Clear browser cache / open Incognito and test."
