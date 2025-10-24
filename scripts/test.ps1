$ErrorActionPreference = "Stop"

function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Err($msg) { Write-Host "[ERR]  $msg" -ForegroundColor Red }

$statePath = Join-Path $PSScriptRoot "..\dist\state.json"
if (-not (Test-Path $statePath)) { Write-Err "dist/state.json não encontrado. Rode scripts/up.ps1 primeiro."; exit 1 }
$state = Get-Content -Raw -Path $statePath | ConvertFrom-Json
$baseUrl = $state.baseUrl

# Criar arquivo de teste
$samplesDir = Join-Path $PSScriptRoot "..\samples"
New-Item -ItemType Directory -Force -Path $samplesDir | Out-Null
$sampleFile = Join-Path $samplesDir "hello.txt"
"Hello LocalStack" | Out-File -FilePath $sampleFile -Encoding ascii

Write-Info "Fazendo upload para s3://ingestor-raw/hello.txt"
docker exec localstack awslocal s3 cp "/tmp/hello.txt" s3://ingestor-raw/hello.txt | Out-Null
# Copiar o arquivo primeiro
# Precisa estar no container
# Re-enviar com cópia

# Copiar o arquivo para o container
$containerPath = "/tmp/hello.txt"
docker cp $sampleFile localstack:$containerPath
# Fazer upload
Write-Info "Enviando arquivo do container para S3 RAW"
docker exec localstack awslocal s3 cp $containerPath s3://ingestor-raw/hello.txt | Out-Null
Write-Ok "Upload concluído"

Write-Info "Aguardando processamento pela Lambda"
Start-Sleep -Seconds 3

Write-Info "Consultando API: GET /files"
$resp = Invoke-RestMethod -Uri "$baseUrl/files" -Method GET
$items = $resp.items
Write-Host "Itens:" -ForegroundColor Yellow
$items | ConvertTo-Json -Depth 4

# Descobrir pk
$pk = $items | Where-Object { $_.key -eq "hello.txt" } | ForEach-Object { $_.pk } | Select-Object -First 1
$pkEnc = [System.Uri]::EscapeDataString($pk)
Write-Info "Consultando API: GET /files/$pkEnc"
$one = Invoke-RestMethod -Uri "$baseUrl/files/$pkEnc" -Method GET
Write-Host "Item único:" -ForegroundColor Yellow
$one | ConvertTo-Json -Depth 4
Write-Ok "Teste concluído"