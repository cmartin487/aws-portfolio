# Shared helpers, dot-sourced by the other scripts.

function Get-StackOutput {
    param([string]$StackName, [string]$Region, [string]$Key, [switch]$Optional)
    $ErrorActionPreference = 'Continue'   # PS 5.1: 2>$null on a native command would otherwise throw
    $value = aws cloudformation describe-stacks --stack-name $StackName --region $Region `
        --query "Stacks[0].Outputs[?OutputKey=='$Key'].OutputValue" --output text 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $value -or $value -eq 'None') {
        if ($Optional) { return $null }
        throw "Could not read output '$Key' from stack '$StackName'. Is the stack deployed in $Region?"
    }
    return $value.Trim()
}

# Calls the assistant the only way it can be called: an IAM-authenticated Lambda invoke.
# There is no public URL or API.
function Invoke-Assistant {
    param([string]$FunctionName, [string]$Region, [string]$Question)
    $in = New-TemporaryFile
    $out = New-TemporaryFile
    try {
        $payload = @{ question = $Question } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText($in.FullName, $payload, (New-Object System.Text.UTF8Encoding $false))
        $err = aws lambda invoke --function-name $FunctionName --region $Region `
            --payload "fileb://$($in.FullName)" $out.FullName --query FunctionError --output text
        if ($LASTEXITCODE -ne 0) { throw "aws lambda invoke failed." }
        $body = Get-Content $out.FullName -Raw | ConvertFrom-Json
        if ($err -and $err -ne 'None') {
            throw "Assistant error: $($body.errorType): $($body.errorMessage)"
        }
        return $body
    } finally {
        Remove-Item $in.FullName, $out.FullName -ErrorAction SilentlyContinue
    }
}

# Deletes every object and every version from a bucket so CloudFormation can delete it.
function Clear-Bucket {
    param([string]$Bucket, [string]$Region)
    $ErrorActionPreference = 'Continue'   # PS 5.1: 2>$null on a native command would otherwise throw
    aws s3api head-bucket --bucket $Bucket --region $Region 2>$null
    if ($LASTEXITCODE -ne 0) { return }
    Write-Host "  Emptying s3://$Bucket ..."
    while ($true) {
        $raw = aws s3api list-object-versions --bucket $Bucket --region $Region --max-items 1000 --output json
        if (-not $raw) { break }
        $resp = ($raw -join "`n") | ConvertFrom-Json
        $objects = @()
        foreach ($v in @($resp.Versions) + @($resp.DeleteMarkers)) {
            if ($v -and $v.Key) { $objects += @{ Key = $v.Key; VersionId = $v.VersionId } }
        }
        if ($objects.Count -eq 0) { break }
        $tmp = New-TemporaryFile
        $json = @{ Objects = $objects; Quiet = $true } | ConvertTo-Json -Depth 4 -Compress
        [System.IO.File]::WriteAllText($tmp.FullName, $json, (New-Object System.Text.UTF8Encoding $false))
        aws s3api delete-objects --bucket $Bucket --region $Region --delete "file://$($tmp.FullName)" | Out-Null
        Remove-Item $tmp.FullName -ErrorAction SilentlyContinue
    }
}
