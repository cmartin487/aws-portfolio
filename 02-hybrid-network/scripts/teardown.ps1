# Deletes everything the stack created, so nothing keeps billing.
param(
    [string]$StackName = 'hybrid-network',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
Write-Host "Deleting stack '$StackName' in $Region. This takes about 10-20 minutes..." -ForegroundColor Cyan
aws cloudformation delete-stack --stack-name $StackName --region $Region
aws cloudformation wait stack-delete-complete --stack-name $StackName --region $Region
if ($LASTEXITCODE -ne 0) { throw "Delete did not finish cleanly. Check the stack's Events tab in the CloudFormation console." }
Write-Host "Stack deleted. The VPN, Transit Gateway and Resolver endpoints are gone and no longer billing." -ForegroundColor Green
