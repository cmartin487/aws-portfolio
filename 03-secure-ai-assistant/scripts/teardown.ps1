# Deletes everything the stack created. Stops the trail and Config recorder first so nothing
# keeps writing into the buckets, then empties them so CloudFormation can delete them.
param(
    [string]$StackName = 'gov-ai-assistant',
    [string]$Region = 'us-east-1',
    [string]$ConformancePackName = 'nist-800-53-demo'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$ErrorActionPreference = 'Continue'   # lookups below may fail on purpose (nothing to delete)
aws configservice describe-conformance-packs --conformance-pack-names $ConformancePackName --region $Region 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Deleting conformance pack '$ConformancePackName'..." -ForegroundColor Cyan
    aws configservice delete-conformance-pack --conformance-pack-name $ConformancePackName --region $Region
    do { Start-Sleep -Seconds 15
         aws configservice describe-conformance-packs --conformance-pack-names $ConformancePackName --region $Region 2>$null | Out-Null
    } while ($LASTEXITCODE -eq 0)
}

$trail = Get-StackOutput $StackName $Region 'TrailName' -Optional
if ($trail) { aws cloudtrail stop-logging --name $trail --region $Region 2>$null }
$configBucket = Get-StackOutput $StackName $Region 'ConfigBucketName' -Optional
if ($configBucket) {
    # The stack created the recorder, so stop it before emptying its bucket.
    $names = aws configservice describe-configuration-recorders --region $Region --query "ConfigurationRecorders[].name" --output text
    foreach ($n in ($names -split '\s+' | Where-Object { $_ })) { aws configservice stop-configuration-recorder --configuration-recorder-name $n --region $Region }
}

Write-Host "Emptying buckets..." -ForegroundColor Cyan
foreach ($key in 'DocsBucketName', 'TrailBucketName', 'ConfigBucketName') {
    $b = Get-StackOutput $StackName $Region $key -Optional
    if ($b) { Clear-Bucket -Bucket $b -Region $Region }
}

Write-Host "Deleting stack '$StackName'. The Lambda network interfaces can take 10-20 minutes to release..." -ForegroundColor Cyan
aws cloudformation delete-stack --stack-name $StackName --region $Region
aws cloudformation wait stack-delete-complete --stack-name $StackName --region $Region
if ($LASTEXITCODE -ne 0) {
    throw "Delete did not finish cleanly. Check the stack's Events tab, empty any bucket it names, then run this script again."
}
Write-Host "Stack deleted. The KMS key is scheduled for deletion after the 7-day minimum waiting period." -ForegroundColor Green
