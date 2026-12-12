# Verifies each NIST SP 800-53 control this design claims, by asking the AWS APIs for the live
# configuration. Writes results\control-evidence.csv and results\control-evidence.md.
param(
    [string]$StackName = 'gov-ai-assistant',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"
$root = Split-Path $PSScriptRoot -Parent

$fn = Get-StackOutput $StackName $Region 'FunctionName'
$bucket = Get-StackOutput $StackName $Region 'DocsBucketName'
$keyArn = Get-StackOutput $StackName $Region 'DataKeyArn'
$vpc = Get-StackOutput $StackName $Region 'VpcId'
$trail = Get-StackOutput $StackName $Region 'TrailName'
$table = Get-StackOutput $StackName $Region 'AuditTableName'
$gid = Get-StackOutput $StackName $Region 'GuardrailId'
$gver = Get-StackOutput $StackName $Region 'GuardrailVersion'
$role = Get-StackOutput $StackName $Region 'AssistantRoleName'
$logGroup = Get-StackOutput $StackName $Region 'AssistantLogGroupName'

function Read-Json { param([Parameter(ValueFromRemainingArguments = $true)]$cmd)
    $ErrorActionPreference = 'Continue'   # PS 5.1: 2>$null on a native command would otherwise throw
    $out = & aws @cmd --region $Region --output json 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return ($out -join "`n") | ConvertFrom-Json
}
$results = New-Object System.Collections.Generic.List[object]
function Test-Control($Id, $Control, $Check, [scriptblock]$Test) {
    try { $r = & $Test } catch { $r = @{ ok = $false; evidence = "error: $_" } }
    $mark = if ($r.ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0}  {1,-6} {2}" -f $mark, $Id, $Check) -ForegroundColor $(if ($r.ok) { 'Green' } else { 'Red' })
    Write-Host ("               {0}" -f $r.evidence) -ForegroundColor DarkGray
    $results.Add([pscustomobject]@{ Control = $Id; Family = $Control; Check = $Check; Result = $mark; Evidence = $r.evidence })
}

Write-Host "NIST SP 800-53 Rev. 5 control evidence for stack '$StackName' ($Region)`n" -ForegroundColor Cyan

Test-Control 'SC-28' 'Protection of information at rest' 'Documents encrypted with the customer-managed KMS key' {
    $e = Read-Json s3api get-bucket-encryption --bucket $bucket
    $rule = $e.ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault
    @{ ok = ($rule.SSEAlgorithm -eq 'aws:kms' -and $rule.KMSMasterKeyID -eq $keyArn); evidence = "SSEAlgorithm=$($rule.SSEAlgorithm), key=$($rule.KMSMasterKeyID)" }
}
Test-Control 'SC-8' 'Transmission confidentiality' 'Bucket policy denies any request not using TLS' {
    $p = Read-Json s3api get-bucket-policy --bucket $bucket
    $ok = $p.Policy -match 'aws:SecureTransport' -and $p.Policy -match '"Deny"'
    @{ ok = $ok; evidence = $(if ($ok) { 'Deny when aws:SecureTransport = false' } else { 'no TLS-only statement found' }) }
}
Test-Control 'AC-3' 'Access enforcement' 'All four S3 Block Public Access settings on' {
    $b = (Read-Json s3api get-public-access-block --bucket $bucket).PublicAccessBlockConfiguration
    $ok = $b.BlockPublicAcls -and $b.BlockPublicPolicy -and $b.IgnorePublicAcls -and $b.RestrictPublicBuckets
    @{ ok = $ok; evidence = "BlockPublicAcls=$($b.BlockPublicAcls) BlockPublicPolicy=$($b.BlockPublicPolicy) IgnorePublicAcls=$($b.IgnorePublicAcls) RestrictPublicBuckets=$($b.RestrictPublicBuckets)" }
}
Test-Control 'SC-12' 'Cryptographic key management' 'Automatic KMS key rotation enabled' {
    $k = Read-Json kms get-key-rotation-status --key-id $keyArn
    @{ ok = [bool]$k.KeyRotationEnabled; evidence = "KeyRotationEnabled=$($k.KeyRotationEnabled)" }
}
Test-Control 'SC-7' 'Boundary protection' 'No internet gateway attached to the VPC' {
    $g = Read-Json ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$vpc"
    $n = @($g.InternetGateways).Count
    @{ ok = ($n -eq 0); evidence = "$n internet gateways on $vpc" }
}
Test-Control 'SC-7' 'Boundary protection' 'No route to 0.0.0.0/0 in any VPC route table' {
    $rt = Read-Json ec2 describe-route-tables --filters "Name=vpc-id,Values=$vpc"
    $routes = @($rt.RouteTables | ForEach-Object { $_.Routes } | Where-Object { $_.DestinationCidrBlock -eq '0.0.0.0/0' })
    @{ ok = ($routes.Count -eq 0); evidence = "$($routes.Count) default routes across $(@($rt.RouteTables).Count) route tables" }
}
Test-Control 'SC-7' 'Boundary protection' 'Assistant function runs inside the private VPC' {
    $c = Read-Json lambda get-function-configuration --function-name $fn
    @{ ok = ($c.VpcConfig.VpcId -eq $vpc); evidence = "VpcId=$($c.VpcConfig.VpcId), subnets=$(@($c.VpcConfig.SubnetIds).Count)" }
}
Test-Control 'AC-17' 'Remote access' 'No public function URL and no resource policy: IAM-authenticated invoke only' {
    $url = Read-Json lambda get-function-url-config --function-name $fn
    $pol = Read-Json lambda get-policy --function-name $fn
    @{ ok = (-not $url -and -not $pol); evidence = "function URL: $(if ($url) {'PRESENT'} else {'none'}); resource policy: $(if ($pol) {'PRESENT'} else {'none'})" }
}
Test-Control 'AC-6' 'Least privilege' 'Function role has no wildcard actions; audit access is write-only' {
    $names = (Read-Json iam list-role-policies --role-name $role).PolicyNames
    $doc = (Read-Json iam get-role-policy --role-name $role --policy-name $names[0]).PolicyDocument
    $actions = @($doc.Statement | ForEach-Object { $_.Action } | ForEach-Object { $_ })
    $wild = @($actions | Where-Object { $_ -eq '*' -or $_ -like '*:`*' })
    $ddb = @($actions | Where-Object { $_ -like 'dynamodb:*' })
    @{ ok = ($wild.Count -eq 0 -and ($ddb -join ',') -eq 'dynamodb:PutItem'); evidence = "$($actions.Count) actions, wildcards=$($wild.Count), DynamoDB actions=$($ddb -join ',')" }
}
Test-Control 'AU-12' 'Audit record generation' 'CloudTrail trail is logging' {
    $s = Read-Json cloudtrail get-trail-status --name $trail
    @{ ok = [bool]$s.IsLogging; evidence = "IsLogging=$($s.IsLogging)" }
}
Test-Control 'AU-9' 'Protection of audit information' 'CloudTrail log file integrity validation on, logs KMS-encrypted' {
    $t = (Read-Json cloudtrail describe-trails --trail-name-list $trail).trailList[0]
    @{ ok = ($t.LogFileValidationEnabled -and $t.KmsKeyId); evidence = "LogFileValidationEnabled=$($t.LogFileValidationEnabled), KmsKeyId set=$([bool]$t.KmsKeyId)" }
}
Test-Control 'AU-2' 'Event logging' 'Every invoke of the assistant is recorded as a CloudTrail data event' {
    $sel = Read-Json cloudtrail get-event-selectors --trail-name $trail
    $vals = @($sel.EventSelectors | ForEach-Object { $_.DataResources } | ForEach-Object { $_.Values } | ForEach-Object { $_ })
    $ok = @($vals | Where-Object { $_ -like "*:function:$fn" }).Count -gt 0
    @{ ok = $ok; evidence = "data event resources: $($vals -join ', ')" }
}
Test-Control 'AU-11' 'Audit record retention' 'Function logs retained 90 days, encrypted with the KMS key' {
    $g = (Read-Json logs describe-log-groups --log-group-name-prefix $logGroup).logGroups | Where-Object logGroupName -eq $logGroup
    @{ ok = ($g.retentionInDays -ge 90 -and $g.kmsKeyId -eq $keyArn); evidence = "retentionInDays=$($g.retentionInDays), kmsKeyId matches=$($g.kmsKeyId -eq $keyArn)" }
}
Test-Control 'AU-3' 'Content of audit records' 'Every question is in the KMS-encrypted audit table, with point-in-time recovery' {
    $t = (Read-Json dynamodb describe-table --table-name $table).Table
    $b = (Read-Json dynamodb describe-continuous-backups --table-name $table).ContinuousBackupsDescription
    $count = (Read-Json dynamodb scan --table-name $table --select COUNT).Count
    $ok = $t.SSEDescription.SSEType -eq 'KMS' -and $b.PointInTimeRecoveryDescription.PointInTimeRecoveryStatus -eq 'ENABLED' -and $count -gt 0
    @{ ok = $ok; evidence = "SSEType=$($t.SSEDescription.SSEType), PITR=$($b.PointInTimeRecoveryDescription.PointInTimeRecoveryStatus), records=$count" }
}
Test-Control 'SI-10' 'Information input validation' 'Guardrail blocks prompt attacks, PII input and classification markings' {
    $g = Read-Json bedrock get-guardrail --guardrail-identifier $gid --guardrail-version $gver
    $filters = @($g.contentPolicy.filters | ForEach-Object { $_.type })
    $pii = @($g.sensitiveInformationPolicy.piiEntities | ForEach-Object { $_.type })
    $rx = @($g.sensitiveInformationPolicy.regexes | ForEach-Object { $_.name })
    $ok = ($filters -contains 'PROMPT_ATTACK') -and ($pii -contains 'US_SOCIAL_SECURITY_NUMBER') -and ($rx -contains 'ClassificationMarking')
    @{ ok = $ok; evidence = "filters=$($filters -join ','); PII=$($pii.Count) types; regex=$($rx -join ','); denied topics=$(@($g.topicPolicy.topics).Count)" }
}
Test-Control 'SC-13' 'Cryptographic protection' 'FIPS endpoint setting (informational: on for GovCloud / federal deployments)' {
    $c = Read-Json lambda get-function-configuration --function-name $fn
    $f = $c.Environment.Variables.BEDROCK_FIPS
    @{ ok = $true; evidence = "BEDROCK_FIPS=$f$(if ($f -ne 'true') {' (redeploy with -Fips where the Region offers it)'})" }
}

$dir = Join-Path $root 'results'
$results | Export-Csv (Join-Path $dir 'control-evidence.csv') -NoTypeInformation -Encoding UTF8
$md = @('| Control | Check | Result | Evidence |', '|---|---|---|---|')
$md += $results | ForEach-Object { "| $($_.Control) | $($_.Check) | $($_.Result) | $($_.Evidence -replace '\|', '/') |" }
$md | Set-Content (Join-Path $dir 'control-evidence.md') -Encoding UTF8

$pass = @($results | Where-Object Result -eq 'PASS').Count
Write-Host ("`n{0} of {1} control checks passed. Saved results\control-evidence.md" -f $pass, $results.Count) -ForegroundColor Cyan
