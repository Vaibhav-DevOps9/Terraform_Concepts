<#
.SYNOPSIS
    Converts a Terraform .tfvars file into a generic, typed CSV file.

.DESCRIPTION
    Uses python-hcl2 for real HCL2 parsing (no regular-expression parsing).
    CSV schema:
      resource_type, resource_key, <dynamic attributes...>

    Values are explicitly typed:
      string:<value>
      number:<value>
      bool:true|false
      list:<JSON array>
      object:<JSON object>
      null

.NOTES
    Requires Python 3.8+ and: python -m pip install python-hcl2
    Supports literal HCL values in map-of-objects variables, such as the
    user's current rgs, stgs, vnets, vms, etc. It intentionally rejects
    unsupported HCL expressions rather than silently corrupting them.
#>

[CmdletBinding()]
param(
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path

$InputPath  = Join-Path $ScriptDirectory 'terraform.tfvars'
$OutputPath = Join-Path $ScriptDirectory 'terraform_variables_reversed.csv'
$HelperPath = Join-Path $ScriptDirectory 'Convert-TfvarsToCsv.py'

try {
    if (-not (Test-Path -LiteralPath $InputPath -PathType Leaf)) {
        throw "Input tfvars file not found: $InputPath"
    }

    if (-not (Test-Path -LiteralPath $HelperPath -PathType Leaf)) {
        throw "Python helper not found: $HelperPath"
    }

    if ((Test-Path -LiteralPath $OutputPath -PathType Leaf) -and -not $Force) {
        throw "Output already exists: $OutputPath . Re-run with -Force to overwrite."
    }

    $PythonCommand = Get-Command python -ErrorAction SilentlyContinue
    if (-not $PythonCommand) {
        throw "Python was not found in PATH. Install Python 3.8+ and reopen PowerShell."
    }

    $PythonVersion = & python --version 2>&1
    Write-Host "Python          : $PythonVersion"

    & python $HelperPath $InputPath $OutputPath
    if ($LASTEXITCODE -ne 0) {
        throw "Python HCL conversion failed with exit code $LASTEXITCODE."
    }

    if (-not (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
        throw "Conversion process ended but CSV output was not created."
    }

    $CsvRows = @(Import-Csv -LiteralPath $OutputPath)
    $ResourceTypes = @($CsvRows | Select-Object -ExpandProperty resource_type -Unique).Count

    Write-Host ''
    Write-Host 'Terraform tfvars to CSV conversion completed.' -ForegroundColor Green
    Write-Host "Input tfvars   : $InputPath"
    Write-Host "Output CSV     : $OutputPath"
    Write-Host "Resource types : $ResourceTypes"
    Write-Host "Resource rows  : $($CsvRows.Count)"
}
catch {
    Write-Error "Conversion failed: $($_.Exception.Message)"
    exit 1
}
