Param(
    [string]$Stage = "prod"
)

$ErrorActionPreference = "Stop"

function Write-Info($msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Err($msg) { Write-Host "[ERR]  $msg" -ForegroundColor Red }

$region = "us-east-1"
$account = "000000000000"
$rawBucket = "ingestor-raw"
$processedBucket = "ingestor-processed"
$tableName = "files"
$apiName = "file-ingestor"
$statePath = Join-Path $PSScriptRoot "..\dist\state.json"
$distDir = Join-Path $PSScriptRoot "..\dist"
$lambdas = @(
    @{ name = "ingest"; dir = "..\lambdas\ingest"; handler = "handler.handler" },
    @{ name = "api-list"; dir = "..\lambdas\api_list"; handler = "handler.handler" },
    @{ name = "api-get"; dir = "..\lambdas\api_get"; handler = "handler.handler" }
)

New-Item -ItemType Directory -Force -Path $distDir | Out-Null

Write-Info "Subindo LocalStack via docker-compose"
docker compose up -d

Write-Info "Aguardando LocalStack ficar saudável"
$healthy = $false
for ($i=0; $i -lt 60; $i++) {
    docker exec localstack awslocal s3 ls | Out-Null
    if ($?) { $healthy = $true; break }
    Start-Sleep -Seconds 2
}
if (-not $healthy) { Write-Err "LocalStack não ficou pronto"; exit 1 }
Write-Ok "LocalStack pronto"

Write-Info "Criando buckets S3"
docker exec localstack awslocal s3 mb s3://$rawBucket | Out-Null
docker exec localstack awslocal s3 mb s3://$processedBucket | Out-Null
Write-Ok "Buckets criados"

Write-Info "Criando tabela DynamoDB ($tableName)"
docker exec localstack awslocal dynamodb create-table --table-name $tableName --attribute-definitions AttributeName=pk,AttributeType=S --key-schema AttributeName=pk,KeyType=HASH --billing-mode PAY_PER_REQUEST | Out-Null
Write-Ok "Tabela criada"

Write-Info "Empacotando Lambdas (incluindo dependências boto3)"
foreach ($l in $lambdas) {
    $zip = Join-Path $distDir ("$($l.name).zip")
    if (Test-Path $zip) { Remove-Item $zip -Force }
    $srcDir = Join-Path $PSScriptRoot $l.dir

    # Ensure we rely on runtime boto3; remove vendored SDK libs if present
    foreach ($lib in @("boto3","botocore","s3transfer","urllib3","dateutil","jmespath","python_dateutil-2.9.0.post0.dist-info","boto3-1.40.57.dist-info","botocore-1.40.57.dist-info","s3transfer-0.14.0.dist-info","urllib3-2.5.0.dist-info","six.py","six-1.17.0.dist-info")) {
        $p = Join-Path $srcDir $lib
        if (Test-Path $p) { Remove-Item $p -Recurse -Force -ErrorAction SilentlyContinue }
    }

    # Package lambda with handler at zip root (no parent folder)
    Compress-Archive -Path (Join-Path $srcDir '*') -DestinationPath $zip -Force
    docker cp $zip localstack:/tmp/$($l.name).zip
}
Write-Ok "Pacotes gerados"

Write-Info "Recriando funções Lambda limpas (python3.9)"
$envVars = "Variables={DDB_TABLE=$tableName,RAW_BUCKET=$rawBucket,PROCESSED_BUCKET=$processedBucket,AWS_ENDPOINT_URL=http://localstack:4566}"
foreach ($l in $lambdas) {
    try { docker exec localstack awslocal lambda delete-function --function-name $($l.name) | Out-Null } catch {}
    docker exec localstack awslocal lambda create-function --function-name $($l.name) --runtime python3.9 --zip-file fileb:///tmp/$($l.name).zip --handler $($l.handler) --role "arn:aws:iam::${account}:role/lambda-execution-role" --environment $envVars | Out-Null
}
Write-Ok "Lambdas criadas"

Write-Info "Configurando trigger S3:ObjectCreated para Lambda ingest"
$ingestArn = "arn:aws:lambda:${region}:${account}:function:ingest"
try {
    docker exec localstack awslocal lambda add-permission --function-name ingest --statement-id s3invoke --action lambda:InvokeFunction --principal s3.amazonaws.com --source-arn arn:aws:s3:::$rawBucket --source-account $account | Out-Null
} catch {}

$notif = @{
  LambdaFunctionConfigurations = @(
    @{ LambdaFunctionArn = $ingestArn; Events = @("s3:ObjectCreated:*") }
  )
} | ConvertTo-Json -Depth 3

$notifFile = Join-Path $distDir "s3_notification.json"
$notif | Out-File -FilePath $notifFile -Encoding ascii

docker cp $notifFile localstack:/tmp/s3_notification.json
try {
    docker exec localstack awslocal s3api put-bucket-notification-configuration --bucket $rawBucket --notification-configuration file:///tmp/s3_notification.json | Out-Null
} catch {}
Write-Ok "Trigger configurada"

Write-Info "Criando API Gateway REST ($apiName)"
$apiCreate = docker exec localstack awslocal apigateway create-rest-api --name $apiName
$api = $apiCreate | ConvertFrom-Json
$apiId = $api.id
$resources = (docker exec localstack awslocal apigateway get-resources --rest-api-id $apiId) | ConvertFrom-Json
$rootId = ($resources.items | Where-Object { $_.path -eq "/" }).id

$filesRes = (docker exec localstack awslocal apigateway create-resource --rest-api-id $apiId --parent-id $rootId --path-part files) | ConvertFrom-Json
$filesId = $filesRes.id

docker exec localstack awslocal apigateway put-method --rest-api-id $apiId --resource-id $filesId --http-method GET --authorization-type NONE | Out-Null
$apiListArn = "arn:aws:apigateway:${region}:lambda:path/2015-03-31/functions/arn:aws:lambda:${region}:${account}:function:api-list/invocations"
docker exec localstack awslocal apigateway put-integration --rest-api-id $apiId --resource-id $filesId --http-method GET --type AWS_PROXY --integration-http-method POST --uri $apiListArn | Out-Null

try {
    docker exec localstack awslocal lambda add-permission --function-name api-list --statement-id apigwinvoke --action lambda:InvokeFunction --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:${region}:${account}:${apiId}/*/GET/files" | Out-Null
} catch {}

$filesIdRes = (docker exec localstack awslocal apigateway create-resource --rest-api-id $apiId --parent-id $filesId --path-part '{id}') | ConvertFrom-Json
$filesIdParam = $filesIdRes.id

docker exec localstack awslocal apigateway put-method --rest-api-id $apiId --resource-id $filesIdParam --http-method GET --authorization-type NONE | Out-Null
$apiGetArn = "arn:aws:apigateway:${region}:lambda:path/2015-03-31/functions/arn:aws:lambda:${region}:${account}:function:api-get/invocations"
docker exec localstack awslocal apigateway put-integration --rest-api-id $apiId --resource-id $filesIdParam --http-method GET --type AWS_PROXY --integration-http-method POST --uri $apiGetArn | Out-Null

try {
    docker exec localstack awslocal lambda add-permission --function-name api-get --statement-id apigwinvoke2 --action lambda:InvokeFunction --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:${region}:${account}:${apiId}/*/GET/files/*" | Out-Null
} catch {}

$deploy = docker exec localstack awslocal apigateway create-deployment --rest-api-id $apiId --stage-name $Stage | ConvertFrom-Json

$baseUrl = "http://localhost:4566/restapis/$apiId/$Stage/_user_request_"

$state = @{ apiId = $apiId; stage = $Stage; baseUrl = $baseUrl; region = $region; account = $account }
$state | ConvertTo-Json | Out-File -FilePath $statePath -Encoding ascii

Write-Ok "API criada: $baseUrl"
Write-Ok "Concluído. Use scripts/test.ps1 para validar o fluxo."