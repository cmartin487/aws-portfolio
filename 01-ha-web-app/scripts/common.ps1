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

function Get-HealthyTargetCount {
    param([string]$TargetGroupArn, [string]$Region)
    $n = aws elbv2 describe-target-health --target-group-arn $TargetGroupArn --region $Region `
        --query "length(TargetHealthDescriptions[?TargetHealth.State=='healthy'])" --output text
    return [int]$n
}
