$ErrorActionPreference = "Stop"

function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Err($msg) { Write-Host "[ERR]  $msg" -ForegroundColor Red }

$statePath = Join-Path $PSScriptRoot "..\dist\state.json"

if (Test-Path $statePath) {
  $state = Get-Content -Raw -Path $statePath | ConvertFrom-Json
  $apiId = $state.apiId
} else {
  Write-Info "state.json não encontrado; prosseguindo para derrubar stack"
}

Write-Info "Removendo recursos no LocalStack"
# Não precisamos remover todos manualmente, o compose down limpa o container e dados

Write-Info "Derrubando LocalStack"
docker compose down -v

Write-Ok "Finalizado."