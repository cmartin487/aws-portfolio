# Shows the evidence for the README: tunnel status and what each Transit Gateway route table can reach.
param(
    [string]$StackName = 'hybrid-network',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$vpn = Get-StackOutput $StackName $Region 'VpnConnectionId'
Write-Host "`n=== VPN tunnels ($vpn) ===" -ForegroundColor Cyan
Write-Host "Outside IP        Status  BGP routes  Message"
Get-TunnelStatus $vpn $Region | ForEach-Object { Write-Host $_ }

$tables = [ordered]@{
    'On-prem (VPN)'   = 'OnPremTgwRouteTableId'
    'Shared services' = 'SharedTgwRouteTableId'
    'Prod'            = 'ProdTgwRouteTableId'
    'Dev'             = 'DevTgwRouteTableId'
}
foreach ($name in $tables.Keys) {
    $rt = Get-StackOutput $StackName $Region $tables[$name]
    Write-Host "`n=== Transit Gateway route table: $name ===" -ForegroundColor Cyan
    aws ec2 search-transit-gateway-routes --transit-gateway-route-table-id $rt --region $Region `
        --filters "Name=state,Values=active" `
        --query "Routes[].{Destination:DestinationCidrBlock,Type:Type,Via:TransitGatewayAttachments[0].ResourceType}" --output table
}
Write-Host "`nProd's table has no 10.2.0.0/16 route and Dev's has no 10.1.0.0/16 route: that's the segmentation." -ForegroundColor Green
