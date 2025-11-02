$indexPath = "C:\inetpub\wwwroot\index.html"
if (-not (Test-Path $indexPath)) { Write-Error "index.html not found at $indexPath"; exit }

# backup current (again)
Copy-Item -LiteralPath $indexPath -Destination ($indexPath + ".bak2") -Force
Write-Host "Backup saved as index.html.bak2"

$orig = Get-Content -Raw -LiteralPath $indexPath

$inject = @"
<script>
(function(){
  function fixApiUrl(url){
    try {
      if (typeof url !== 'string') return url;

      // 1) replace /api(/)+api -> /api/
      url = url.replace(/\/api\/+api(\/|$)/g, '/api/');

      // 2) ensure there's a slash after '/api' if next char is not slash
      url = url.replace(/\/api(?=[^\/])/g, '/api/');

      // 3) collapse multiple slashes (but keep protocol //)
      url = url.replace(/([^:])\/{2,}/g, '$1/');

      return url;
    } catch(e){ return url; }
  }

  // patch fetch
  if (window.fetch) {
    const _fetch = window.fetch;
    window.fetch = function(input, init){
      if (typeof input === 'string') input = fixApiUrl(input);
      else if (input && input.url) input = new Request(fixApiUrl(input.url), input);
      return _fetch.call(this, input, init);
    };
  }

  // patch XHR
  try {
    const XOP = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function(method, url){
      arguments[1] = fixApiUrl(url);
      return XOP.apply(this, arguments);
    };
  } catch(e){}

  // patch axios if present or when loaded
  function patchAxios(axios){
    if (!axios) return;
    try {
      if (axios.create) {
        const _create = axios.create;
        axios.create = function(cfg){
          if (cfg && cfg.baseURL) cfg.baseURL = fixApiUrl(cfg.baseURL);
          return _create.call(this, cfg);
        };
      }
      if (axios.defaults && axios.defaults.baseURL) axios.defaults.baseURL = fixApiUrl(axios.defaults.baseURL);
    } catch(e){}
  }

  patchAxios(window.axios);
  setTimeout(()=>patchAxios(window.axios), 2500);

  // expose for debugging
  window.__fixApiUrl = fixApiUrl;
})();
</script>
"@

# If injection already present, replace existing block (match window.__fixApiUrl). Otherwise inject after <head>
if ($orig -match "window\.__fixApiUrl") {
  # replace old script block (naive: remove old script between <script>...window.__fixApiUrl...)</script>)
  $new = $orig -replace "(?s)<script>.*?window\.__fixApiUrl.*?</script>", $inject
  Set-Content -LiteralPath $indexPath -Value $new -Force
  Write-Host "Replaced existing fixer with improved version."
} elseif ($orig -match "(?is)<head[^>]*>") {
  $new = $orig -replace "(?is)(<head[^>]*>)", "`$1`r`n$inject"
  Set-Content -LiteralPath $indexPath -Value $new -Force
  Write-Host "Injected improved fixer after <head>."
} else {
  Write-Error "No <head> tag found in index.html — manual injection required."
}
