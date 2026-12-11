# Test 3: sends CPU-heavy requests from several background workers and watches
# Auto Scaling add instances (target: 50% average CPU, max 4 instances).
param(
    [string]$StackName = 'ha-web-app',
    [string]$Region = 'us-east-1',
    [int]$Workers = 12,
    [int]$Minutes = 12
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$url = (Get-StackOutput $StackName $Region 'AppUrl').TrimEnd('/') + '/burn.php'
$asg = Get-StackOutput $StackName $Region 'AutoScalingGroupName'
$until = (Get-Date).AddMinutes($Minutes)

Write-Host "Starting $Workers workers against $url for $Minutes minutes..." -ForegroundColor Cyan
$jobs = 1..$Workers | ForEach-Object {
    Start-Job -ArgumentList $url, $until -ScriptBlock {
        param($u, $stop)
        while ((Get-Date) -lt $stop) {
            try { Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 10 | Out-Null } catch { }
        }
    }
}

try {
    while ((Get-Date) -lt $until) {
        $info = aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $asg --region $Region `
            --query "AutoScalingGroups[0].[DesiredCapacity, length(Instances[?LifecycleState=='InService'])]" --output text
        $p = $info -split '\s+'
        Write-Host ("{0}  desired: {1}   in service: {2}" -f (Get-Date).ToString('HH:mm:ss'), $p[0], $p[1])
        Start-Sleep -Seconds 30
    }
} finally {
    $jobs | Stop-Job -ErrorAction SilentlyContinue
    $jobs | Remove-Job -Force -ErrorAction SilentlyContinue
    Write-Host "Load stopped. Auto Scaling will scale back in to 2 over the next ~15 minutes." -ForegroundColor Cyan
    Write-Host "Screenshot the 'In-service instances' widget on the CloudWatch dashboard." -ForegroundColor Cyan
}
