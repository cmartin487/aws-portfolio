# Deploys the stack, loads the sample documents into the Knowledge Base, and runs one smoke test.
# Usage:  .\scripts\deploy.ps1
#         .\scripts\deploy.ps1 -ModelId amazon.nova-lite-v1:0     (pick the model yourself)
#         .\scripts\deploy.ps1 -Fips                              (FIPS endpoint; checked first)
param(
    [string]$StackName = 'gov-ai-assistant',
    [string]$Region = 'us-east-1',
    [string]$ModelId = '',
    [switch]$Fips
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$root = Split-Path $PSScriptRoot -Parent

# ---- 1. Pick the answer model -------------------------------------------------------------
$geo = if ($Region -like 'us-gov-*') { 'us-gov' } else { 'us' }
$prefix = ''
$ErrorActionPreference = 'Continue'   # the next two lookups may fail on purpose
if (-not $ModelId) {
    $found = aws bedrock list-inference-profiles --region $Region --output json `
        --query "inferenceProfileSummaries[?starts_with(inferenceProfileId, '$geo.anthropic.claude-sonnet') && status=='ACTIVE'].inferenceProfileId" 2>$null
    $ids = @()
    if ($LASTEXITCODE -eq 0 -and $found) {
        $parsed = ($found -join "`n") | ConvertFrom-Json    # PS 5.1 emits the array as one object...
        $ids = @($parsed | Sort-Object)                     # ...so pipe the variable to enumerate it
    }
    if ($ids.Count -gt 0) {
        $ModelId = $ids[-1].Substring($geo.Length + 1)
        $prefix = $geo
    } else {
        $ModelId = 'amazon.nova-lite-v1:0'
    }
} elseif ($ModelId -like "$geo.*") {
    $prefix = $geo
    $ModelId = $ModelId.Substring($geo.Length + 1)
}
$shown = if ($prefix) { "$prefix.$ModelId (inference profile)" } else { "$ModelId (in-Region)" }
Write-Host "Answer model: $shown" -ForegroundColor Cyan

# ---- 2. FIPS check --------------------------------------------------------------------------
if ($Fips) {
    aws ec2 describe-vpc-endpoint-services --region $Region `
        --service-names "com.amazonaws.$Region.bedrock-agent-runtime-fips" --output text --query "ServiceNames[0]" 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "$Region does not offer a FIPS VPC endpoint for bedrock-agent-runtime. Deploy without -Fips, or use a Region that offers one."
    }
    Write-Host "FIPS endpoint available in $Region." -ForegroundColor Green
}
$ErrorActionPreference = 'Stop'

# ---- 3. AWS Config recorder: create one only if the account has none -----------------------
$recorders = aws configservice describe-configuration-recorders --region $Region --query "length(ConfigurationRecorders)" --output text
$makeRecorder = if ($recorders -eq '0') { 'true' } else { 'false' }
Write-Host "AWS Config recorder already in account: $(if ($makeRecorder -eq 'true') {'no, the stack will create one'} else {'yes, reusing it'})"

# ---- 4. Deploy ------------------------------------------------------------------------------
$started = Get-Date
Write-Host "`nDeploying '$StackName' to $Region (about 5-10 minutes)..." -ForegroundColor Cyan
aws cloudformation deploy --region $Region --stack-name $StackName `
    --template-file (Join-Path $root 'cloudformation\secure-ai-assistant.yaml') `
    --capabilities CAPABILITY_IAM `
    --parameter-overrides "FoundationModelId=$ModelId" "InferenceProfilePrefix=$prefix" `
        "UseFipsEndpoints=$(if ($Fips) {'true'} else {'false'})" "CreateConfigRecorder=$makeRecorder"
if ($LASTEXITCODE -ne 0) { throw "Deploy failed. Check the stack's Events tab in the CloudFormation console." }

# ---- 5. Load documents into the Knowledge Base ----------------------------------------------
$bucket = Get-StackOutput $StackName $Region 'DocsBucketName'
$kb = Get-StackOutput $StackName $Region 'KnowledgeBaseId'
$ds = Get-StackOutput $StackName $Region 'DataSourceId'
Write-Host "`nUploading sample documents to s3://$bucket/docs/ (encrypted with the stack's KMS key)..." -ForegroundColor Cyan
aws s3 sync (Join-Path $root 'sample-docs') "s3://$bucket/docs/" --region $Region --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Upload failed." }

$job = aws bedrock-agent start-ingestion-job --knowledge-base-id $kb --data-source-id $ds --region $Region `
    --query "ingestionJob.ingestionJobId" --output text
if ($LASTEXITCODE -ne 0) { throw "Could not start ingestion." }
Write-Host "Indexing documents (job $job)..."
do {
    Start-Sleep -Seconds 10
    $status = aws bedrock-agent get-ingestion-job --knowledge-base-id $kb --data-source-id $ds `
        --ingestion-job-id $job --region $Region --query "ingestionJob.status" --output text
    Write-Host "  $status"
} while ($status -in @('STARTING', 'IN_PROGRESS'))
aws bedrock-agent get-ingestion-job --knowledge-base-id $kb --data-source-id $ds --ingestion-job-id $job `
    --region $Region --query "ingestionJob.{status:status,stats:statistics,failures:failureReasons}" --output json
if ($status -ne 'COMPLETE') { throw "Ingestion ended with status $status." }

# ---- 6. Smoke test --------------------------------------------------------------------------
$fn = Get-StackOutput $StackName $Region 'FunctionName'
Write-Host "`nSmoke test: 'How many days per week can I telework?'" -ForegroundColor Cyan
try {
    $r = Invoke-Assistant -FunctionName $fn -Region $Region -Question 'How many days per week can I telework?'
    Write-Host "  $($r.answer)"
    Write-Host "  sources: $($r.sources -join ', ')   guardrail: $($r.guardrailAction)   $($r.latencyMs) ms"
} catch {
    Write-Host "  Smoke test failed: $_" -ForegroundColor Red
    Write-Host "  If this says AccessDenied for an Anthropic model: open the Bedrock console > Model catalog," -ForegroundColor Yellow
    Write-Host "  open the Claude model and submit the one-time use-case form, or redeploy with" -ForegroundColor Yellow
    Write-Host "  -ModelId amazon.nova-lite-v1:0" -ForegroundColor Yellow
}

$elapsed = [int]((Get-Date) - $started).TotalMinutes
Write-Host "`nDone in $elapsed minutes." -ForegroundColor Green
Write-Host "Next:  .\scripts\ask.ps1 'What is the SOC hotline extension?'"
Write-Host "       .\scripts\evaluate.ps1          (20 graded questions)"
Write-Host "       .\scripts\check-controls.ps1    (NIST 800-53 evidence)"
Write-Host "Remember: .\scripts\teardown.ps1 when you're done." -ForegroundColor Yellow
