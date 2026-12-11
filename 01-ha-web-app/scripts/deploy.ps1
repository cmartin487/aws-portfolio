# Deploys the stack, then waits until both app instances pass their health checks.
# Usage:  .\scripts\deploy.ps1 -AlertEmail you@example.com
param(
    [string]$AlertEmail = '',
    [string]$StackName = 'ha-web-app',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$template = Join-Path $PSScriptRoot '..\cloudformation\ha-web-app.yaml'
$started = Get-Date
Write-Host "Deploying stack '$StackName' to $Region. The Multi-AZ database takes 15-25 minutes..." -ForegroundColor Cyan

aws cloudformation deploy --template-file $template --stack-name $StackName --region $Region `
    --capabilities CAPABILITY_IAM --parameter-overrides "AlertEmail=$AlertEmail"
if ($LASTEXITCODE -ne 0) { throw "Deploy failed. Check the stack's Events tab in the CloudFormation console." }

$tg = Get-StackOutput $StackName $Region 'TargetGroupArn'
Write-Host "Stack created. Waiting for 2 healthy app instances..." -ForegroundColor Cyan
$deadline = (Get-Date).AddMinutes(10)
while ((Get-HealthyTargetCount $tg $Region) -lt 2) {
    if ((Get-Date) -gt $deadline) {
        throw "Instances did not become healthy in 10 minutes. See README > Troubleshooting."
    }
    Start-Sleep -Seconds 10
}

$elapsed = [int]((Get-Date) - $started).TotalMinutes
Write-Host "`nReady after $elapsed minutes." -ForegroundColor Green
Write-Host "App URL:    $(Get-StackOutput $StackName $Region 'AppUrl')"
Write-Host "Dashboard:  $(Get-StackOutput $StackName $Region 'DashboardUrl')"
if ($AlertEmail) { Write-Host "Check $AlertEmail and confirm the SNS subscription to get alerts." -ForegroundColor Yellow }
Write-Host "Remember: run .\scripts\teardown.ps1 when you're done testing." -ForegroundColor Yellow
