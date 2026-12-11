# Shared helpers, dot-sourced by the other scripts.

function Get-StackOutput {
    param([string]$StackName, [string]$Region, [string]$Key)
    $value = aws cloudformation describe-stacks --stack-name $StackName --region $Region `
        --query "Stacks[0].Outputs[?OutputKey=='$Key'].OutputValue" --output text
    if ($LASTEXITCODE -ne 0 -or -not $value -or $value -eq 'None') {
        throw "Could not read output '$Key' from stack '$StackName'. Is the stack deployed in $Region?"
    }
    return $value.Trim()
}

function Get-TunnelStatus {
    param([string]$VpnId, [string]$Region)
    aws ec2 describe-vpn-connections --vpn-connection-ids $VpnId --region $Region `
        --query "VpnConnections[0].VgwTelemetry[].[OutsideIpAddress,Status,AcceptedRouteCount,StatusMessage]" --output text
}
