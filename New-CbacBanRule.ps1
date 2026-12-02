<#
#######################################################################
##Create a Ban Rule from Hash
##Joe Fonti for Broadcom CB Customers
##12/2/2026
#######################################################################
.SYNOPSIS
    Creates a hash Ban file rule in Carbon Black App Control for a SHA-256 hash.

.DESCRIPTION
    POSTs to https://$SERVER/api/bit9platform/v1/fileRule with fileState = 3 (Banned).
    Authentication is the X-Auth-Token header. The API token's console user needs
    'View files' and 'Manage files' permissions.

.PARAMETER Hash
    SHA-256 hash (64 hex characters).

.PARAMETER Server
    App Control server FQDN or IP (no scheme).

.PARAMETER ApiToken
    API token as a SecureString. If omitted, the CBAC_API_TOKEN environment variable is used.

.PARAMETER PolicyIds
    Comma-separated policy IDs to scope the ban. Empty (default) = all policies.

.PARAMETER ReportOnly
    Create a Ban (Report Only) instead of an active ban.

.PARAMETER Force
    Proceed even if a file rule already exists for the hash (the existing rule is replaced).

.PARAMETER SkipCertificateCheck
    Ignore TLS certificate errors (self-signed server certificates).

.EXAMPLE
    .\New-CbacBanRule.ps1 -Hash <sha256> -Server cbac.example.com -Name 'Block malware X' -PolicyIds '10,11'
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidatePattern('^[A-Fa-f0-9]{64}$')]
    [string]$Hash,

    [Parameter(Mandatory = $true)]
    [string]$Server,

    [securestring]$ApiToken,

    [string]$Name,

    [string]$Description = 'Created via API',

    [string]$PolicyIds = '',

    [switch]$ReportOnly,

    [switch]$Force,

    [switch]$SkipCertificateCheck
)

$ErrorActionPreference = 'Stop'

# --- Token ---
if ($ApiToken) {
    $token = [System.Net.NetworkCredential]::new('', $ApiToken).Password
} elseif ($env:CBAC_API_TOKEN) {
    $token = $env:CBAC_API_TOKEN
} else {
    throw 'Provide -ApiToken or set the CBAC_API_TOKEN environment variable.'
}

if ($PolicyIds -and $PolicyIds -notmatch '^\d+(,\d+)*$') {
    throw "PolicyIds must be a comma-separated list of integers (e.g. '10,11')."
}

if (-not $Name) { $Name = "Ban $($Hash.Substring(0,12))" }
$Hash = $Hash.ToLower()

# --- TLS handling ---
$common = @{
    Headers     = @{ 'X-Auth-Token' = $token }
    ContentType = 'application/json'
}
if ($SkipCertificateCheck) {
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $common['SkipCertificateCheck'] = $true
    } else {
        Add-Type -TypeDefinition @'
using System.Net; using System.Security.Cryptography.X509Certificates;
public class CbacTrustAll : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate c, WebRequest r, int p) { return true; }
}
'@
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object CbacTrustAll
    }
}
if ($PSVersionTable.PSVersion.Major -lt 6) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$baseUri = "https://$Server/api/bit9platform/v1/fileRule"

# --- Check for an existing rule on this hash (non-fatal if the query fails) ---
try {
    $existing = Invoke-RestMethod -Method Get -Uri "${baseUri}?q=hash:$Hash" @common
    if ($existing -and @($existing).Count -gt 0 -and -not $Force) {
        $e = @($existing)[0]
        throw "A file rule already exists for this hash (id=$($e.id), name='$($e.name)', fileState=$($e.fileState)). Re-run with -Force to replace it."
    }
} catch {
    if ($_.Exception.Message -like 'A file rule already exists*') { throw }
    Write-Warning "Existing-rule check failed: $($_.Exception.Message). Continuing."
}

# --- Build and send the ban ---
if ([bool]$ReportOnly){
    $body = [ordered]@{
        hash        = $Hash
        fileState   = 1               # 1 = Unapproved
        name        = $Name
        description = $Description
        policyIds   = $PolicyIds      # empty = all policies
        reportOnly  = [bool]$ReportOnly
    } | ConvertTo-Json

    }else{
    
    $body = [ordered]@{
    hash        = $Hash
    fileState   = 3               # 3 = Banned
    name        = $Name
    description = $Description
    policyIds   = $PolicyIds      # empty = all policies
    reportOnly  = [bool]$ReportOnly
    } | ConvertTo-Json

}


if ($PSCmdlet.ShouldProcess("$Server", "Ban SHA-256 $Hash")) {
    try {
        $rule = Invoke-RestMethod -Method Post -Uri $baseUri -Body $body @common
    } catch {
        $detail = $_.ErrorDetails.Message
        throw "fileRule POST failed: $($_.Exception.Message) $detail"
    }
    $rule | Select-Object id, name, hash, fileState, reportOnly, policyIds, sourceType
}