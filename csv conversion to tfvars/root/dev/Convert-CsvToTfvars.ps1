<#####
.SYNOPSIS
    Converts a generic resource-oriented CSV file into Terraform .tfvars (HCL).

.DESCRIPTION
    Required CSV columns: resource_type, resource_key.
    Every other non-empty column becomes an attribute. Resource types and
    attribute names are NOT hardcoded, so the converter can be reused across
    Azure, AWS, GCP, or other Terraform projects.

    TYPE-SAFE CSV VALUE SYNTAX (recommended):
      string:<value>  Force a quoted HCL string. Example: string:22
      number:<value>  Force an HCL number. Example: number:100
      bool:<value>    Force an HCL boolean. Example: bool:false
      list:<JSON>     JSON array converted to an HCL list (without nesting).
                      Example: list:["10.0.0.0/16"]
      object:<JSON>   JSON object converted to an HCL object.
                      Example: object:{"env":"dev","owner":"platform"}
      null            HCL null

    Unprefixed values are ALWAYS treated as strings. This avoids accidentally
    converting values such as port "22", postal codes, IDs, or version strings.
    Blank CSV cells are omitted from the generated HCL object.

    The script is compatible with Windows PowerShell 5.1 and PowerShell 7+.

.EXAMPLE
    .\Convert-CsvToTfvars.ps1

.EXAMPLE
    .\Convert-CsvToTfvars.ps1 -Force
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string]$CsvPath,

    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputPath,

    [Parameter(Mandatory = $false)]
    [switch]$Force
)

# ======================== CONFIGURATION ========================
# By default, both files are located in the same directory as this script.
$ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScriptDirectory)) {
    $ScriptDirectory = (Get-Location).Path
}
if ([string]::IsNullOrWhiteSpace($CsvPath)) {
    $CsvPath = Join-Path -Path $ScriptDirectory -ChildPath 'terraform_variables.csv'
}
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path -Path $ScriptDirectory -ChildPath 'terraform.tfvars'
}
# ================================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-HclIdentifier {
    param([string]$Name)
    return ($Name -match '^[A-Za-z_][A-Za-z0-9_-]*$')
}

function ConvertTo-HclKey {
    param([string]$Name)
    if (Test-HclIdentifier -Name $Name) { return $Name }
    return (ConvertTo-Json -InputObject $Name -Compress)
}

function ConvertTo-HclString {
    param([AllowEmptyString()][string]$Value)
    # JSON quoting/escaping is compatible with Terraform quoted strings.
    return (ConvertTo-Json -InputObject $Value -Compress)
}

function ConvertTo-HclValue {
    param(
        [AllowNull()][object]$Value,
        [int]$Indent = 0
    )

    $pad = ' ' * $Indent
    if ($null -eq $Value) { return 'null' }

    if ($Value -is [bool]) {
        if ($Value) { return 'true' }
        return 'false'
    }

    if ($Value -is [string]) { return (ConvertTo-HclString -Value $Value) }

    if ($Value -is [System.Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return '{}' }
        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($keyName in $Value.Keys) {
            $key = ConvertTo-HclKey -Name ([string]$keyName)
            $hclValue = ConvertTo-HclValue -Value $Value[$keyName] -Indent ($Indent + 2)
            $lines.Add((' ' * ($Indent + 2)) + "$key = $hclValue")
        }
        return "{`n" + ($lines -join "`n") + "`n$pad}"
    }

    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $properties = @($Value.PSObject.Properties)
        if ($properties.Count -eq 0) { return '{}' }
        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($property in $properties) {
            $key = ConvertTo-HclKey -Name $property.Name
            $hclValue = ConvertTo-HclValue -Value $property.Value -Indent ($Indent + 2)
            $lines.Add((' ' * ($Indent + 2)) + "$key = $hclValue")
        }
        return "{`n" + ($lines -join "`n") + "`n$pad}"
    }

    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '[]' }
        $rendered = foreach ($item in $items) {
            ConvertTo-HclValue -Value $item -Indent ($Indent + 2)
        }
        return '[' + ($rendered -join ', ') + ']'
    }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or
        $Value -is [int64] -or $Value -is [single] -or $Value -is [double] -or
        $Value -is [decimal]) {
        return ([Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture))
    }

    return (ConvertTo-HclString -Value ([string]$Value))
}

function ConvertFrom-CsvTypedValue {
    param(
        [Parameter(Mandatory = $true)][string]$RawValue,
        [Parameter(Mandatory = $true)][string]$ColumnName,
        [Parameter(Mandatory = $true)][string]$ResourceType,
        [Parameter(Mandatory = $true)][string]$ResourceKey
    )

    $value = $RawValue.Trim()
    $context = "resource '$ResourceType.$ResourceKey', column '$ColumnName'"

    if ($value -ceq 'null') { return $null }

    if ($value -match '^(?i:string):(.*)$') {
        return [string]$Matches[1]
    }

    if ($value -match '^(?i:number):(.*)$') {
        $numberText = $Matches[1].Trim()
        $numberPattern = '^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$'
        $parsedNumber = [double]0
        if ($numberText -notmatch $numberPattern -or
            -not [double]::TryParse($numberText, [Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedNumber)) {
            throw "Invalid number '$numberText' in $context. Use number:123 or number:1.25."
        }
        # Return a numeric .NET value (not the original text), so HCL output is unquoted.
        if ($numberText -notmatch '[.eE]' -and $parsedNumber -ge [long]::MinValue -and $parsedNumber -le [long]::MaxValue) {
            return [long]$parsedNumber
        }
        return $parsedNumber
    }

    if ($value -match '^(?i:bool):(.*)$') {
        $boolText = $Matches[1].Trim().ToLowerInvariant()
        if ($boolText -notin @('true', 'false')) {
            throw "Invalid boolean '$boolText' in $context. Use bool:true or bool:false."
        }
        return ($boolText -eq 'true')
    }

    if ($value -match '^(?i:list):(.*)$') {
        $jsonText = $Matches[1].Trim()
        if (-not $jsonText.StartsWith('[')) {
            throw "Invalid list in $context. Use list:[...]."
        }
        try {
            # Build a single collection explicitly. This avoids PowerShell's
            # pipeline enumeration from wrapping JSON arrays in another array.
            $parsedItems = ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop
            $list = New-Object System.Collections.ArrayList
            if ($null -ne $parsedItems) {
                foreach ($item in $parsedItems) {
                    [void]$list.Add($item)
                }
            }
            return ,$list
        }
        catch {
            throw "Invalid JSON list in $context. Details: $($_.Exception.Message)"
        }
    }

    if ($value -match '^(?i:object):(.*)$') {
        $jsonText = $Matches[1].Trim()
        if (-not $jsonText.StartsWith('{')) {
            throw "Invalid object in $context. Use object:{...}."
        }
        try {
            if ($jsonText -eq '{}') { return [PSCustomObject]@{} }
            return (ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop)
        }
        catch {
            throw "Invalid JSON object in $context. Details: $($_.Exception.Message)"
        }
    }

    # Deliberately do not infer numbers/booleans/JSON from unprefixed cells.
    # This is the key type-safety rule: 22 remains the string "22".
    return [string]$RawValue
}

try {
    if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) {
        throw "CSV file not found: $CsvPath"
    }

    $resolvedCsvPath = (Resolve-Path -LiteralPath $CsvPath).Path
    $outputFullPath = [IO.Path]::GetFullPath($OutputPath)

    if ((Test-Path -LiteralPath $outputFullPath) -and -not $Force) {
        throw "Output file already exists: $outputFullPath. Use -Force to overwrite it."
    }

    $rows = @(Import-Csv -LiteralPath $resolvedCsvPath -Encoding UTF8)
    if ($rows.Count -eq 0) { throw 'CSV contains no data rows.' }

    $headers = @($rows[0].PSObject.Properties.Name)
    foreach ($requiredColumn in @('resource_type', 'resource_key')) {
        if ($headers -notcontains $requiredColumn) {
            throw "CSV is missing required column '$requiredColumn'."
        }
    }

    $resourceGroups = [ordered]@{}
    $seenKeys = @{}

    foreach ($row in $rows) {
        $resourceType = ([string]$row.resource_type).Trim()
        $resourceKey = ([string]$row.resource_key).Trim()
        if ([string]::IsNullOrWhiteSpace($resourceType)) { throw 'Found a row with an empty resource_type.' }
        if ([string]::IsNullOrWhiteSpace($resourceKey)) {
            throw "Found a row with an empty resource_key in resource_type '$resourceType'."
        }

        if (-not $resourceGroups.Contains($resourceType)) {
            $resourceGroups[$resourceType] = [ordered]@{}
            $seenKeys[$resourceType] = @{}
        }
        if ($seenKeys[$resourceType].ContainsKey($resourceKey)) {
            throw "Duplicate resource_key '$resourceKey' found under resource_type '$resourceType'."
        }
        $seenKeys[$resourceType][$resourceKey] = $true

        $attributes = [ordered]@{}
        foreach ($header in $headers) {
            if ($header -in @('resource_type', 'resource_key')) { continue }
            $rawValue = $row.PSObject.Properties[$header].Value
            if ($null -eq $rawValue -or [string]::IsNullOrWhiteSpace([string]$rawValue)) { continue }
            $attributes[$header] = ConvertFrom-CsvTypedValue -RawValue ([string]$rawValue) `
                -ColumnName $header -ResourceType $resourceType -ResourceKey $resourceKey
        }
        if ($attributes.Count -eq 0) {
            throw "Resource '$resourceType.$resourceKey' has no populated attributes."
        }
        $resourceGroups[$resourceType][$resourceKey] = $attributes
    }

    $outputLines = New-Object System.Collections.Generic.List[string]
    $outputLines.Add('# Generated from CSV by Convert-CsvToTfvars.ps1')
    $outputLines.Add('# Review the values before running terraform plan/apply.')
    $outputLines.Add('')

    foreach ($resourceType in $resourceGroups.Keys) {
        $typeKey = ConvertTo-HclKey -Name ([string]$resourceType)
        $outputLines.Add("$typeKey = {")
        foreach ($resourceKey in $resourceGroups[$resourceType].Keys) {
            $resourceKeyHcl = ConvertTo-HclKey -Name ([string]$resourceKey)
            $outputLines.Add("  $resourceKeyHcl = {")
            foreach ($attributeName in $resourceGroups[$resourceType][$resourceKey].Keys) {
                $attributeKey = ConvertTo-HclKey -Name ([string]$attributeName)
                $attributeValue = ConvertTo-HclValue -Value $resourceGroups[$resourceType][$resourceKey][$attributeName] -Indent 4
                $outputLines.Add("    $attributeKey = $attributeValue")
            }
            $outputLines.Add('  }')
        }
        $outputLines.Add('}')
        $outputLines.Add('')
    }

    $outputDirectory = Split-Path -Parent $outputFullPath
    if (-not [string]::IsNullOrWhiteSpace($outputDirectory) -and -not (Test-Path -LiteralPath $outputDirectory)) {
        New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
    }

    $content = $outputLines -join [Environment]::NewLine
    [IO.File]::WriteAllText($outputFullPath, $content + [Environment]::NewLine,
        (New-Object System.Text.UTF8Encoding($false)))

    $resourceCount = 0
    foreach ($group in $resourceGroups.Values) { $resourceCount += $group.Count }

    Write-Host ''
    Write-Host 'CSV to Terraform tfvars conversion completed.' -ForegroundColor Green
    Write-Host "Input CSV      : $resolvedCsvPath"
    Write-Host "Output tfvars  : $outputFullPath"
    Write-Host "Resource types : $($resourceGroups.Count)"
    Write-Host "Resource rows  : $resourceCount"
    Write-Host ''
}
catch {
    Write-Error "Conversion failed: $($_.Exception.Message)"
    exit 1
}
