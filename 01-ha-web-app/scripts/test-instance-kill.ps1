# Test 1: terminates one app instance and times how long Auto Scaling takes to replace it.
# Start probe.ps1 in another window first: it shows whether users saw any errors.
param(
    [string]$StackName = 'ha-web-app',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$asg = Get-StackOutput $StackName $Region 'AutoScalingGroupName'
$tg = Get-StackOutput $StackName $Region 'TargetGroupArn'

$ids = aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $asg --region $Region `
    --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" --output text
$victim = ($ids -split '\s+')[0]
if (-not $victim) { throw "No in-service instances found." }

$start = Get-Date
Write-Host "$($start.ToString('HH:mm:ss'))  Terminating $victim ..." -ForegroundColor Yellow
aws ec2 terminate-instances --instance-ids $victim --region $Region | Out-Null

# Wait until the load balancer has noticed (fewer than 2 healthy), then until it's back to 2.
$sawDrop = $false
$deadline = $start.AddMinutes(15)
while ((Get-Date) -lt $deadline) {
    $healthy = Get-HealthyTargetCount $tg $Region
    $state = aws ec2 describe-instances --instance-ids $victim --region $Region --query "Reservations[0].Instances[0].State.Name" --output text
    Write-Host ("{0}  healthy targets: {1}   old instance: {2}" -f (Get-Date).ToString('HH:mm:ss'), $healthy, $state)
    if ($healthy -lt 2) { $sawDrop = $true }
    if ($sawDrop -and $healthy -ge 2) { break }
    Start-Sleep -Seconds 5
}
$elapsed = ((Get-Date) - $start).TotalSeconds
Write-Host ("Back to 2 healthy instances after {0:N0} seconds." -f $elapsed) -ForegroundColor Green
Write-Host "Check the probe window: did any request fail while one instance was gone?" -ForegroundColor Cyan
