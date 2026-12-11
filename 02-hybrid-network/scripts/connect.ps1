# Opens a shell on one of the test machines through an EC2 Instance Connect Endpoint.
# No SSH keys, no public IPs on the hosts, no open SSH ports to the internet.
# Usage:  .\scripts\connect.ps1 -To onprem | router | prod | dev
param(
    [Parameter(Mandatory = $true)][ValidateSet('onprem', 'router', 'prod', 'dev')][string]$To,
    [string]$StackName = 'hybrid-network',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$map = @{
    onprem = @{ key = 'OnPremServerInstanceId'; user = 'ec2-user' }
    router = @{ key = 'RouterInstanceId'; user = 'ubuntu' }
    prod   = @{ key = 'ProdInstanceId'; user = 'ec2-user' }
    dev    = @{ key = 'DevInstanceId'; user = 'ec2-user' }
}
$id = Get-StackOutput $StackName $Region $map[$To].key
Write-Host "Connecting to $To ($id). Type 'exit' to leave." -ForegroundColor Cyan
aws ec2-instance-connect ssh --instance-id $id --os-user $map[$To].user --connection-type eice --region $Region
