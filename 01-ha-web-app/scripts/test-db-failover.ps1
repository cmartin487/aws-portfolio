# Test 2: forces an RDS Multi-AZ failover and times it.
# Start probe.ps1 in another window first: it measures what users saw.
param(
    [string]$StackName = 'ha-web-app',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$db = Get-StackOutput $StackName $Region 'DBInstanceId'
$before = aws rds describe-db-instances --db-instance-identifier $db --region $Region `
    --query "DBInstances[0].[AvailabilityZone,SecondaryAvailabilityZone]" --output text
$azs = $before -split '\s+'
Write-Host "Primary is in $($azs[0]), standby in $($azs[1])." -ForegroundColor Cyan

$start = Get-Date
Write-Host "$($start.ToString('HH:mm:ss'))  Forcing failover..." -ForegroundColor Yellow
aws rds reboot-db-instance --db-instance-identifier $db --force-failover --region $Region | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Failover request was rejected." }

Start-Sleep -Seconds 15
aws rds wait db-instance-available --db-instance-identifier $db --region $Region
$endTime = Get-Date
$after = (aws rds describe-db-instances --db-instance-identifier $db --region $Region `
    --query "DBInstances[0].AvailabilityZone" --output text).Trim()

Write-Host ("{0}  Database reports available again." -f $endTime.ToString('HH:mm:ss')) -ForegroundColor Green
Write-Host ("Primary moved: {0} -> {1}" -f $azs[0], $after)
Write-Host ("Time until RDS reported 'available': {0:N0} seconds" -f ($endTime - $start).TotalSeconds)
Write-Host "For the number users felt, use 'Longest outage' from the probe summary." -ForegroundColor Cyan
