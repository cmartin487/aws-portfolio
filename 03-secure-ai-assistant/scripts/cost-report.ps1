# Reads Bedrock token metrics for the last evaluation run and projects tokens per 1,000 questions.
# Run about 5 minutes after evaluate.ps1 (CloudWatch metrics arrive with a short delay).
param(
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$window = Get-Content (Join-Path $root 'results\eval-window.json') -Raw | ConvertFrom-Json
$modelId = ($window.modelArn -split '/')[-1]
$start = ([datetime]$window.start).ToUniversalTime().AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ssZ')
$end = ([datetime]$window.end).ToUniversalTime().AddMinutes(2).ToString('yyyy-MM-ddTHH:mm:ssZ')

function Get-Tokens($metric) {
    $v = aws cloudwatch get-metric-statistics --region $Region --namespace AWS/Bedrock --metric-name $metric `
        --dimensions "Name=ModelId,Value=$modelId" --start-time $start --end-time $end --period 3600 `
        --statistics Sum --query "sum(Datapoints[].Sum)" --output text
    if (-not $v -or $v -eq 'None') { return 0 } else { return [double]$v }
}
$inTok = Get-Tokens 'InputTokenCount'
$outTok = Get-Tokens 'OutputTokenCount'
if ($inTok -eq 0) { Write-Host "No token metrics yet for $modelId. Wait a few minutes and run again." -ForegroundColor Yellow; return }

$n = [int]$window.questions
$per1kIn = [math]::Round($inTok / $n * 1000)
$per1kOut = [math]::Round($outTok / $n * 1000)
Write-Host "Model: $modelId   Questions: $n"
Write-Host ("Tokens used:            {0:N0} input / {1:N0} output" -f $inTok, $outTok)
Write-Host ("Per 1,000 questions:    {0:N0} input / {1:N0} output" -f $per1kIn, $per1kOut) -ForegroundColor Cyan
Write-Host "`nCost per 1,000 questions = (input tokens / 1M x input price) + (output tokens / 1M x output price)"
Write-Host "Prices: https://aws.amazon.com/bedrock/pricing/  (add Guardrails text-unit charges from the same page)"
