<#
.SYNOPSIS
    Automates Active Directory user onboarding and offboarding from an HR CSV feed.
.DESCRIPTION
    Normalizes accented characters for username generation, checks both CSV batch and live AD for duplicates,
    validates ManagerSam, requires explicit SamAccountName for leavers, isolates row failures, and logs all results.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$CsvPath,
    [string]$DomainSuffix = "corp.local",
    [string]$BaseDN = "DC=corp,DC=local",
    [string]$DisabledOU = "OU=DisabledUsers,DC=corp,DC=local",
    [string]$OutputDirectory
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $MyInvocation.MyCommand.Path -Parent }
    $OutputDirectory = Join-Path $scriptDir "Logs"
}

function Remove-Diacritics {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    $normalized = $Text.Normalize([System.Text.NormalizationForm]::FormD)
    $noMarks    = $normalized -replace '\p{M}', ''
    return ($noMarks -replace '[^a-zA-Z0-9]', '')
}

function New-TemporaryPassword {
    param([int]$Length = 14)
    $upper   = 'ABCDEFGHJKLMNPQRSTUVWXYZ'.ToCharArray()
    $lower   = 'abcdefghijkmnopqrstuvwxyz'.ToCharArray()
    $digits  = '23456789'.ToCharArray()
    $special = '!@#$%&*?'.ToCharArray()
    $all     = $upper + $lower + $digits + $special

    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] $Length
    $rng.GetBytes($bytes)

    $chars = @(
        $upper[$bytes[0] % $upper.Length],
        $lower[$bytes[1] % $lower.Length],
        $digits[$bytes[2] % $digits.Length],
        $special[$bytes[3] % $special.Length]
    )
    for ($i = 4; $i -lt $Length; $i++) {
        $chars += $all[$bytes[$i] % $all.Length]
    }
    $shuffled = $chars | Sort-Object { [Guid]::NewGuid() }
    return (-join $shuffled)
}

function Resolve-UniqueSamAccountName {
    param(
        [string]$FirstName,
        [string]$LastName,
        [System.Collections.Generic.HashSet[string]]$BatchSet,
        [bool]$UseLiveAD
    )
    $cleanFirst = (Remove-Diacritics -Text $FirstName).ToLower()
    $cleanLast  = (Remove-Diacritics -Text $LastName).ToLower()

    if ([string]::IsNullOrWhiteSpace($cleanFirst) -or [string]::IsNullOrWhiteSpace($cleanLast)) {
        throw "FirstName and LastName must contain valid alphanumeric characters."
    }

    $base = ($cleanFirst.Substring(0, 1) + $cleanLast)
    if ($base.Length -gt 18) { $base = $base.Substring(0, 18) }

    $suffix = 0
    while ($true) {
        $candidate = if ($suffix -eq 0) { $base } else { "$base$suffix" }
        $existsInBatch = $BatchSet.Contains($candidate)
        $existsInAD = $false

        if ($UseLiveAD) {
            $adUser = Get-ADUser -Filter "SamAccountName -eq '$candidate'" -ErrorAction SilentlyContinue
            $existsInAD = ($null -ne $adUser)
        }

        if (-not $existsInBatch -and -not $existsInAD) {
            [void]$BatchSet.Add($candidate)
            return $candidate
        }
        $suffix++
    }
}

if (-not (Test-Path -LiteralPath $CsvPath)) {
    throw "CSV file not found: $CsvPath"
}

$adModuleAvailable = [bool](Get-Module -ListAvailable -Name ActiveDirectory)
if ($adModuleAvailable) {
    Import-Module ActiveDirectory -ErrorAction Stop
    Write-Host "ActiveDirectory module detected: Running in LIVE AD mode." -ForegroundColor Green
}
else {
    Write-Warning "ActiveDirectory module not found on this machine: Running in SIMULATION mode."
}

$departmentOUs = @{
    'IT'         = "OU=IT,OU=Departments,$BaseDN"
    'Finance'    = "OU=Finance,OU=Departments,$BaseDN"
    'Sales'      = "OU=Sales,OU=Departments,$BaseDN"
    'Operations' = "OU=Operations,OU=Departments,$BaseDN"
}

$rows = Import-Csv -LiteralPath $CsvPath
$batchUsernames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$auditLog = [System.Collections.Generic.List[object]]::new()

foreach ($row in $rows) {
    $action = if ($row.Action) { $row.Action.Trim() } else { "" }
    $resolvedSam = if ($row.SamAccountName) { $row.SamAccountName.Trim() } else { "" }
    $targetOU = ""
    $tempPassword = ""

    try {
        if ($action -in @('Onboard', 'Active')) {
            if ([string]::IsNullOrWhiteSpace($row.FirstName) -or [string]::IsNullOrWhiteSpace($row.LastName)) {
                throw "Missing FirstName or LastName for onboarding row."
            }

            $resolvedSam = Resolve-UniqueSamAccountName -FirstName $row.FirstName -LastName $row.LastName -BatchSet $batchUsernames -UseLiveAD $adModuleAvailable
            $upn = "$resolvedSam@$DomainSuffix"
            $dept = if ($row.Department) { $row.Department.Trim() } else { "General" }
            $targetOU = if ($departmentOUs.ContainsKey($dept)) { $departmentOUs[$dept] } else { "OU=General,OU=Departments,$BaseDN" }
            $managerSam = if ($row.ManagerSam) { $row.ManagerSam.Trim() } else { "" }

            if ($adModuleAvailable -and -not [string]::IsNullOrWhiteSpace($managerSam)) {
                $mgrObj = Get-ADUser -Filter "SamAccountName -eq '$managerSam'" -ErrorAction SilentlyContinue
                if ($null -eq $mgrObj) {
                    throw "Specified ManagerSam '$managerSam' does not exist in Active Directory."
                }
            }

            $tempPassword = New-TemporaryPassword

            if ($PSCmdlet.ShouldProcess("$resolvedSam ($upn)", "Create Active Directory user in $targetOU")) {
                if ($adModuleAvailable) {
                    $securePwd = ConvertTo-SecureString -String $tempPassword -AsPlainText -Force
                    $newUserParams = @{
                        Name                  = "$($row.FirstName.Trim()) $($row.LastName.Trim())"
                        GivenName             = $row.FirstName.Trim()
                        Surname               = $row.LastName.Trim()
                        SamAccountName        = $resolvedSam
                        UserPrincipalName     = $upn
                        Department            = $dept
                        Title                 = $row.Title
                        Path                  = $targetOU
                        AccountPassword       = $securePwd
                        ChangePasswordAtLogon = $true
                        Enabled               = $true
                    }
                    if (-not [string]::IsNullOrWhiteSpace($managerSam)) {
                        $newUserParams['Manager'] = $managerSam
                    }
                    New-ADUser @newUserParams
                }
            }

            $auditLog.Add([PSCustomObject]@{
                Timestamp      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                Mode           = if ($adModuleAvailable) { 'LiveAD' } else { 'Simulation' }
                Action         = 'Onboard'
                FullName       = "$($row.FirstName) $($row.LastName)".Trim()
                SamAccountName = $resolvedSam
                Department     = $dept
                TargetOU       = $targetOU
                ManagerSam     = $managerSam
                TempPassword   = if ($WhatIfPreference) { '[WHATIF-NOT-CREATED]' } else { $tempPassword }
                Status         = if ($WhatIfPreference) { 'WhatIf' } elseif (-not $adModuleAvailable) { 'Simulated' } else { 'Success' }
                Details        = 'Account provisioned with ChangePasswordAtLogon'
            })
        }
        elseif ($action -in @('Offboard', 'Terminated')) {
            if ([string]::IsNullOrWhiteSpace($resolvedSam)) {
                throw "Offboarding requires an explicit SamAccountName in CSV to prevent disabling the wrong user."
            }

            $targetOU = $DisabledOU
            if ($PSCmdlet.ShouldProcess($resolvedSam, "Disable AD account, strip groups, and move to $DisabledOU")) {
                if ($adModuleAvailable) {
                    $adUser = Get-ADUser -Identity $resolvedSam -Properties MemberOf -ErrorAction Stop
                    Disable-ADAccount -Identity $adUser.DistinguishedName
                    foreach ($groupDn in $adUser.MemberOf) {
                        Remove-ADGroupMember -Identity $groupDn -Members $adUser.DistinguishedName -Confirm:$false
                    }
                    Move-ADObject -Identity $adUser.DistinguishedName -TargetPath $DisabledOU
                }
            }

            $auditLog.Add([PSCustomObject]@{
                Timestamp      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                Mode           = if ($adModuleAvailable) { 'LiveAD' } else { 'Simulation' }
                Action         = 'Offboard'
                FullName       = "$($row.FirstName) $($row.LastName)".Trim()
                SamAccountName = $resolvedSam
                Department     = $row.Department
                TargetOU       = $DisabledOU
                ManagerSam     = ''
                TempPassword   = ''
                Status         = if ($WhatIfPreference) { 'WhatIf' } elseif (-not $adModuleAvailable) { 'Simulated' } else { 'Success' }
                Details        = 'Account disabled, groups removed, moved to DisabledOU'
            })
        }
        else {
            throw "Unsupported Action '$action'. Expected 'Onboard' or 'Offboard'."
        }
    }
    catch {
        Write-Warning "Row failed for '$($row.FirstName) $($row.LastName)' ($resolvedSam): $($_.Exception.Message)"
        $auditLog.Add([PSCustomObject]@{
            Timestamp      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            Mode           = if ($adModuleAvailable) { 'LiveAD' } else { 'Simulation' }
            Action         = $action
            FullName       = "$($row.FirstName) $($row.LastName)".Trim()
            SamAccountName = $resolvedSam
            Department     = $row.Department
            TargetOU       = $targetOU
            ManagerSam     = $row.ManagerSam
            TempPassword   = ''
            Status         = 'Failed'
            Details        = $_.Exception.Message
        })
    }
}

$auditLog | Select-Object Timestamp, Mode, Action, FullName, SamAccountName, TargetOU, ManagerSam, Status, Details | Format-Table -AutoSize

$timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$logPath   = Join-Path $OutputDirectory "UserLifecycle_Audit_$timestamp.csv"

if ($PSCmdlet.ShouldProcess($logPath, "Export user lifecycle audit CSV")) {
    if (-not (Test-Path -LiteralPath $OutputDirectory)) {
        New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    }
    $auditLog | Export-Csv -LiteralPath $logPath -NoTypeInformation -Encoding UTF8
    Write-Host "Audit log saved to: $logPath" -ForegroundColor Green
}

