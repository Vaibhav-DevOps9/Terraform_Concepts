<#
.SYNOPSIS
  Converts a generic resource-oriented CSV file into Terraform .tfvars.
.DESCRIPTION
  Required columns: resource_type, resource_key. Every other non-empty
  column becomes an attribute. Resource types/attributes are not hardcoded.

  Typed cell prefixes:
    string:<value>  Force string
    number:<value>  Force number
    bool:true|false Force boolean
    list:<JSON>     JSON array, e.g. list:["10.0.0.0/16"]
    object:<JSON>   JSON object, e.g. object:{"env":"dev"}
    null            HCL null

  Unprefixed values are always strings. Blank cells are omitted.
  Every run regenerates the output from CSV. Existing TFVars is backed up
  to terraform.tfvars.bak before replacement.
  Compatible with Windows PowerShell 5.1 and PowerShell 7+.
#>

[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$CsvPath,
    [ValidateNotNullOrEmpty()][string]$OutputPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScriptDirectory)) { $ScriptDirectory = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($CsvPath)) { $CsvPath = Join-Path $ScriptDirectory 'terraform_variables.csv' }
if ([string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath = Join-Path $ScriptDirectory 'terraform.tfvars' }

function Test-HclIdentifier {
    param([string]$Name)
    return ($Name -match '^[A-Za-z_][A-Za-z0-9_-]*$')
}

function ConvertTo-HclKey {
    param([string]$Name)
    if (Test-HclIdentifier $Name) { return $Name }
    return (ConvertTo-Json -InputObject $Name -Compress)
}

function ConvertTo-HclString {
    param([AllowEmptyString()][string]$Value)
    return (ConvertTo-Json -InputObject $Value -Compress)
}

function ConvertTo-HclValue {
    param([AllowNull()][object]$Value, [int]$Indent = 0)
    $pad = ' ' * $Indent
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) { return (ConvertTo-HclString $Value) }

    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return '{}' }
        $lines = New-Object 'System.Collections.Generic.List[string]'
        foreach ($k in $Value.Keys) {
            $key = ConvertTo-HclKey ([string]$k)
            $v = ConvertTo-HclValue -Value $Value[$k] -Indent ($Indent + 2)
            $lines.Add((' ' * ($Indent + 2)) + "$key = $v")
        }
        return "{`n" + ($lines -join "`n") + "`n$pad}"
    }

    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $props = @($Value.PSObject.Properties)
        if ($props.Count -eq 0) { return '{}' }
        $lines = New-Object 'System.Collections.Generic.List[string]'
        foreach ($p in $props) {
            $key = ConvertTo-HclKey $p.Name
            $v = ConvertTo-HclValue -Value $p.Value -Indent ($Indent + 2)
            $lines.Add((' ' * ($Indent + 2)) + "$key = $v")
        }
        return "{`n" + ($lines -join "`n") + "`n$pad}"
    }

    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '[]' }
        $rendered = foreach ($item in $items) { ConvertTo-HclValue -Value $item -Indent ($Indent + 2) }
        return '[' + ($rendered -join ', ') + ']'
    }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or
        $Value -is [int64] -or $Value -is [single] -or $Value -is [double] -or $Value -is [decimal]) {
        return [Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    return (ConvertTo-HclString ([string]$Value))
}

function ConvertFrom-CsvTypedValue {
    param(
        [Parameter(Mandatory)][string]$RawValue,
        [Parameter(Mandatory)][string]$ColumnName,
        [Parameter(Mandatory)][string]$ResourceType,
        [Parameter(Mandatory)][string]$ResourceKey
    )
    $value = $RawValue.Trim()
    $context = "resource '$ResourceType.$ResourceKey', column '$ColumnName'"
    if ($value -ceq 'null') { return $null }
    if ($value -match '^(?i:string):(.*)$') { return [string]$Matches[1] }

    if ($value -match '^(?i:number):(.*)$') {
        $n = $Matches[1].Trim()
        $pattern = '^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$'
        $parsed = [double]0
        if ($n -notmatch $pattern -or -not [double]::TryParse($n, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            throw "Invalid number '$n' in $context. Use number:123 or number:1.25."
        }
        if ($n -notmatch '[.eE]' -and $parsed -ge [long]::MinValue -and $parsed -le [long]::MaxValue) { return [long]$parsed }
        return $parsed
    }

    if ($value -match '^(?i:bool):(.*)$') {
        $b = $Matches[1].Trim().ToLowerInvariant()
        if ($b -notin @('true','false')) { throw "Invalid boolean '$b' in $context. Use bool:true or bool:false." }
        return ($b -eq 'true')
    }

    if ($value -match '^(?i:list):(.*)$') {
        $json = $Matches[1].Trim()
        if (-not $json.StartsWith('[')) { throw "Invalid list in $context. Use list:[...]." }
        try {
            $parsed = ConvertFrom-Json -InputObject $json -ErrorAction Stop
            $list = New-Object System.Collections.ArrayList
            if ($null -ne $parsed) { foreach ($item in $parsed) { [void]$list.Add($item) } }
            return ,$list
        } catch { throw "Invalid JSON list in $context. Details: $($_.Exception.Message)" }
    }

    if ($value -match '^(?i:object):(.*)$') {
        $json = $Matches[1].Trim()
        if (-not $json.StartsWith('{')) { throw "Invalid object in $context. Use object:{...}." }
        try {
            if ($json -eq '{}') { return [PSCustomObject]@{} }
            return (ConvertFrom-Json -InputObject $json -ErrorAction Stop)
        } catch { throw "Invalid JSON object in $context. Details: $($_.Exception.Message)" }
    }

    # No type inference: an unprefixed 22 remains the string "22".
    return [string]$RawValue
}

try {
    if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) { throw "CSV file not found: $CsvPath" }
    $resolvedCsvPath = (Resolve-Path -LiteralPath $CsvPath).Path
    $outputFullPath = [IO.Path]::GetFullPath($OutputPath)

    if ([string]::Equals($resolvedCsvPath, $outputFullPath, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'CSV input path and TFVars output path cannot be the same file.'
    }

    $rows = @(Import-Csv -LiteralPath $resolvedCsvPath -Encoding UTF8)
    if ($rows.Count -eq 0) { throw 'CSV contains no data rows.' }
    $headers = @($rows[0].PSObject.Properties.Name)
    foreach ($required in @('resource_type','resource_key')) {
        if ($headers -notcontains $required) { throw "CSV is missing required column '$required'." }
    }

    $resourceGroups = [ordered]@{}
    $seenKeys = @{}
    foreach ($row in $rows) {
        $resourceType = ([string]$row.resource_type).Trim()
        $resourceKey = ([string]$row.resource_key).Trim()
        if ([string]::IsNullOrWhiteSpace($resourceType)) { throw 'Found a row with an empty resource_type.' }
        if ([string]::IsNullOrWhiteSpace($resourceKey)) { throw "Found an empty resource_key in resource_type '$resourceType'." }

        if (-not $resourceGroups.Contains($resourceType)) {
            $resourceGroups[$resourceType] = [ordered]@{}
            $seenKeys[$resourceType] = @{}
        }
        if ($seenKeys[$resourceType].ContainsKey($resourceKey)) { throw "Duplicate resource_key '$resourceKey' under '$resourceType'." }
        $seenKeys[$resourceType][$resourceKey] = $true

        $attributes = [ordered]@{}
        foreach ($header in $headers) {
            if ($header -in @('resource_type','resource_key')) { continue }
            $raw = $row.PSObject.Properties[$header].Value
            if ($null -eq $raw -or [string]::IsNullOrWhiteSpace([string]$raw)) { continue }
            $attributes[$header] = ConvertFrom-CsvTypedValue -RawValue ([string]$raw) -ColumnName $header -ResourceType $resourceType -ResourceKey $resourceKey
        }
        if ($attributes.Count -eq 0) { throw "Resource '$resourceType.$resourceKey' has no populated attributes." }
        $resourceGroups[$resourceType][$resourceKey] = $attributes
    }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('# Generated from CSV by Convert-CsvToTfvars.ps1')
    $lines.Add('# Review the values before running terraform plan/apply.')
    $lines.Add('')
    foreach ($resourceType in $resourceGroups.Keys) {
        $typeKey = ConvertTo-HclKey ([string]$resourceType)
        $lines.Add("$typeKey = {")
        foreach ($resourceKey in $resourceGroups[$resourceType].Keys) {
            $resourceKeyHcl = ConvertTo-HclKey ([string]$resourceKey)
            $lines.Add("  $resourceKeyHcl = {")
            foreach ($attributeName in $resourceGroups[$resourceType][$resourceKey].Keys) {
                $attributeKey = ConvertTo-HclKey ([string]$attributeName)
                $attributeValue = ConvertTo-HclValue -Value $resourceGroups[$resourceType][$resourceKey][$attributeName] -Indent 4
                $lines.Add("    $attributeKey = $attributeValue")
            }
            $lines.Add('  }')
        }
        $lines.Add('}')
        $lines.Add('')
    }

    $outputDirectory = Split-Path -Parent $outputFullPath
    if (-not [string]::IsNullOrWhiteSpace($outputDirectory) -and -not (Test-Path -LiteralPath $outputDirectory)) {
        New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
    }

    # Backup existing output, then atomically replace it with freshly generated content.
    $backupPath = "$outputFullPath.bak"
    if (Test-Path -LiteralPath $outputFullPath -PathType Leaf) {
        Copy-Item -LiteralPath $outputFullPath -Destination $backupPath -Force
        Write-Host "Previous tfvars backup : $backupPath" -ForegroundColor Yellow
    }

    $tempPath = "$outputFullPath.tmp"
    $content = $lines -join [Environment]::NewLine
    [IO.File]::WriteAllText($tempPath, $content + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tempPath -Destination $outputFullPath -Force

    $resourceCount = 0
    foreach ($group in $resourceGroups.Values) { $resourceCount += $group.Count }
    Write-Host ''
    Write-Host 'CSV to Terraform tfvars conversion completed.' -ForegroundColor Green
    Write-Host "Input CSV      : $resolvedCsvPath"
    Write-Host "Output tfvars  : $outputFullPath"
    if (Test-Path -LiteralPath $backupPath -PathType Leaf) { Write-Host "Backup tfvars  : $backupPath" }
    Write-Host "Resource types : $($resourceGroups.Count)"
    Write-Host "Resource rows  : $resourceCount"
    Write-Host ''
}
catch {
    Write-Error "Conversion failed: $($_.Exception.Message)"
    exit 1
}
