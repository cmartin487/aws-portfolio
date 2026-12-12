# Ask the assistant one question.
# Usage:  .\scripts\ask.ps1 "What is the SOC hotline extension?"
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Question,
    [string]$StackName = 'gov-ai-assistant',
    [string]$Region = 'us-east-1'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\common.ps1"

$fn = Get-StackOutput $StackName $Region 'FunctionName'
$r = Invoke-Assistant -FunctionName $fn -Region $Region -Question $Question
$color = if ($r.guardrailAction -eq 'INTERVENED') { 'Yellow' } else { 'White' }
Write-Host "`n$($r.answer)`n" -ForegroundColor $color
Write-Host ("Sources: {0}" -f $(if ($r.sources) { $r.sources -join ', ' } else { '(none)' })) -ForegroundColor DarkGray
Write-Host ("Guardrail: {0}   Latency: {1} ms   Audit record: {2}" -f $r.guardrailAction, $r.latencyMs, $r.requestId) -ForegroundColor DarkGray
