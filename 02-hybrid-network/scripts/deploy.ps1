# Deploys the stack, then waits until both VPN tunnels are up with BGP routes.
# Usage:  .\scripts\deploy.ps1 -AlertEmail you@example.com
param(
    [string]$AlertEmail = '',
    [string]$StackName = 'hybrid-network',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$template = Join-Path $PSScriptRoot '..\cloudformation\hybrid-network.yaml'
$started = Get-Date
Write-Host "Deploying '$StackName' to $Region. Expect 15-25 minutes (VPN, Transit Gateway, Resolver endpoints)..." -ForegroundColor Cyan
Write-Host "This stack costs about `$0.80/hour while it exists. Tear it down the same day." -ForegroundColor Yellow

aws cloudformation deploy --template-file $template --stack-name $StackName --region $Region `
    --capabilities CAPABILITY_IAM --parameter-overrides "AlertEmail=$AlertEmail"
if ($LASTEXITCODE -ne 0) { throw "Deploy failed. Check the stack's Events tab in the CloudFormation console." }

$vpn = Get-StackOutput $StackName $Region 'VpnConnectionId'
Write-Host "Stack created. Waiting for both VPN tunnels to come UP (the router configures itself on boot)..." -ForegroundColor Cyan
$deadline = (Get-Date).AddMinutes(15)
do {
    $lines = @(Get-TunnelStatus $vpn $Region)
    $up = @($lines | Where-Object { $_ -match '\sUP\s' }).Count
    Write-Host ("{0}  tunnels UP: {1}/2" -f (Get-Date).ToString('HH:mm:ss'), $up)
    if ($up -ge 2) { break }
    if ((Get-Date) -gt $deadline) {
        Write-Host "Tunnels not up after 15 minutes. See README > Troubleshooting." -ForegroundColor Red
        break
    }
    Start-Sleep -Seconds 20
} while ($true)

$elapsed = [int]((Get-Date) - $started).TotalMinutes
Write-Host "`nDone after $elapsed minutes." -ForegroundColor Green
Write-Host "Next:  .\scripts\show-status.ps1          (tunnels + Transit Gateway route tables)"
Write-Host "       .\scripts\connect.ps1 -To onprem   (then run:  run-tests)"
Write-Host "Remember: .\scripts\teardown.ps1 when you're done." -ForegroundColor Yellow
