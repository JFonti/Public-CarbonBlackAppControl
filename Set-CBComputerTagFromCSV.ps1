#Requires -Version 5.1
<#
.SYNOPSIS
    Completely replaces the computerTag of Carbon Black App Control computers
    listed in an Events CSV export.

.DESCRIPTION
    - Reads computer names from the "Source" column of the CSV (format: DOMAIN\HOSTNAME,
      which matches the "name" property of the App Control computer object).
    - Deduplicates the names (case-insensitive) before iterating.
    - Looks up each computer by name, then POSTs {id, computerTag} to /computer.
      The POST sets computerTag to the supplied value; any existing tag is overwritten, not appended.

    API reference:
    https://developer.carbonblack.com/reference/enterprise-protection/8.0/rest-api/#computer
    https://developer.carbonblack.com/reference/enterprise-protection/8.0/rest-api/#query-condition

.EXAMPLE
    .\Set-CbComputerTag.ps1 -CsvPath .\Events2026-12-02.csv -ServerUrl https://cb01.agency.local -WhatIf

.EXAMPLE
    .\Set-CbComputerTag.ps1 -CsvPath .\Events2026-12-02.csv -ServerUrl https://cb01.agency.local -Tag "Pilot"
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$CsvPath,

    # Column in the CSV that holds the computer name (DOMAIN\HOSTNAME)
    [string]$NameColumn = 'Source',

    [Parameter(Mandatory = $true)]
    [string]$ServerUrl,

    # New tag. Prompted for if not supplied.
    [string]$Tag,

    # API token. Prompted for (masked) if not supplied.
    [securestring]$ApiKey
)

$ErrorActionPreference = 'Stop'

# ---- Input -----------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($Tag)) {
    $Tag = Read-Host "Enter the new computerTag (replaces any existing tag)"
}
if ([string]::IsNullOrWhiteSpace($Tag)) {
    throw "A non-empty tag is required."
}

if (-not $ApiKey) {
    $ApiKey = Read-Host "Enter API token" -AsSecureString
}
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ApiKey)
try   { $ApiKeyPlain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

$ServerUrl = $ServerUrl.TrimEnd('/')

# Use TLS 1.2
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Header = @{
    'Content-Type' = 'application/json'
    'X-Auth-Token' = $ApiKeyPlain
}

# ---- Build deduplicated computer list ---------------------------------------
$rows = Import-Csv -LiteralPath $CsvPath
if (-not $rows) { throw "CSV contains no data rows." }
if ($rows[0].PSObject.Properties.Name -notcontains $NameColumn) {
    throw "Column '$NameColumn' not found. Columns present: $($rows[0].PSObject.Properties.Name -join ', ')"
}

$set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($row in $rows) {
    $n = ([string]$row.$NameColumn).Trim()
    if ($n) { [void]$set.Add($n) }
}
$computerNames = @($set | Sort-Object)

"{0} CSV rows -> {1} unique computer name(s)." -f @($rows).Count, $computerNames.Count

# ---- Replace tags -----------------------------------------------------------
$updated = 0; $notFound = @(); $failed = @()

foreach ($name in $computerNames) {
    try {
        # ":" is a case-insensitive LIKE. Backslash and "*" are escaped with "\" per the query-condition syntax.
        $escaped = ($name -replace '\\', '\\') -replace '\*', '\*'
        $query   = [uri]::EscapeDataString("name:$escaped")
        $url     = "$ServerUrl/api/bit9platform/v1/computer?q=$query&limit=100"

        $matches = @(Invoke-RestMethod -Uri $url -Headers $Header -Method GET)

        # Guard against LIKE matching more than intended: require an exact (case-insensitive) name match.
        # Skip deleted computer records.
        $exact = @($matches | Where-Object { $_.name -ieq $name -and -not $_.deleted })

        if ($exact.Count -eq 0) {
            Write-Warning "Not found: $name"
            $notFound += $name
            continue
        }

        foreach ($comp in $exact) {
            if ($PSCmdlet.ShouldProcess("$($comp.name) (id $($comp.id))", "Replace computerTag '$($comp.computerTag)' with '$Tag'")) {
                $bodyJson = @{ id = $comp.id; computerTag = $Tag } | ConvertTo-Json
                $result   = Invoke-RestMethod -Uri "$ServerUrl/api/bit9platform/v1/computer/" `
                                              -Headers $Header -Method POST -Body $bodyJson
                $updated++
                "{0}: {1} computerTag '{2}' -> '{3}'" -f $updated, $result.name, $comp.computerTag, $result.computerTag
            }
        }
    }
    catch {
        Write-Warning "Failed: $name - $($_.Exception.Message)"
        $failed += $name
    }
}

# ---- Summary ----------------------------------------------------------------
""
"Unique computers in CSV : $($computerNames.Count)"
"Updated                 : $updated"
"Not found               : $($notFound.Count)"
"Failed                  : $($failed.Count)"
if ($notFound) { "Not found list: " + ($notFound -join '; ') }
if ($failed)   { "Failed list   : " + ($failed -join '; ') }
