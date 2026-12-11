# PS-UserOnboarding

CSV-driven **on-premises Active Directory** user onboarding and offboarding automation with `-WhatIf` dry-run safety, diacritic normalization, and timestamped CSV audit logging. *(In Hybrid environments running Microsoft Entra Connect, AD changes sync automatically to Microsoft 365 / Entra ID.)*

## Prerequisites & Permissions
- **PowerShell:** Windows PowerShell 5.1 or PowerShell 7+
- **Module:** RSAT `ActiveDirectory` module (`Install-WindowsFeature RSAT-AD-PowerShell` on Windows Server or `Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0` on Windows 10/11).
  - *Note:* When executed on a workstation without the `ActiveDirectory` module, the script automatically enters **Simulation Mode** (`Status = Simulated`) for safe offline validation.
- **Required AD Permissions:** Delegated permissions on target department OUs and the Disabled Users OU to **Create/Modify User Objects**, **Reset Passwords**, **Modify Group Membership**, and **Move Objects**.

## CSV Input Schema & Valid Actions
| Column | Required | Description & Rules |
| :--- | :--- | :--- |
| `Action` | **Yes** | `Onboard` (or `Active`) to provision; `Offboard` (or `Terminated`) to deprovision. |
| `FirstName` | **Yes** | User's given name. Accented characters are normalized (`Émile` -> `e`). Non-decomposing letters (`ø`, `ß`, `ł`) are stripped. |
| `LastName` | **Yes** | User's surname. Accented characters are normalized (`Dubois` -> `dubois`). |
| `SamAccountName` | **Offboard Only** | Leave blank for `Onboard` (auto-generated as `flast` with collision increment `flast1`). **Mandatory** for `Offboard` to prevent disabling the wrong account. |
| `Department` | Optional | Maps to `$departmentOUs` (`IT`, `Finance`, `Sales`, `Operations`). Defaults to `OU=General`. |
| `Title` | Optional | Populates the Active Directory `Title` attribute. |
| `ManagerSam` | Optional | Validated against live AD before assigning the `Manager` attribute. |

## Provisioning & Offboarding Workflow
1. **Onboarding (`Action = Onboard`):** Normalizes diacritics, checks both the current CSV batch and live AD for duplicate usernames, generates a 14-character cryptographic temporary password, sets `ChangePasswordAtLogon = $true`, and places the account in the matching department OU (`$departmentOUs` hashtable).
2. **Offboarding (`Action = Offboard`):** Validates the explicit `SamAccountName`, **disables** the AD account (`Disable-ADAccount`), **strips all group memberships** (`MemberOf`), and **moves** the object to `$DisabledOU` (`OU=DisabledUsers,DC=corp,DC=local`).
3. **Audit Log Security:** `Logs\UserLifecycle_Audit_*.csv` records generated initial passwords in plaintext for helpdesk handoff; restrict `Logs\` folder ACLs to authorized IT administrators and purge files after onboarding.

## Usage

    # 1. Dry-run preview (no AD changes or passwords created):
    .\Invoke-UserLifecycle.ps1 -CsvPath .\hr_feed_sample.csv -WhatIf

    # 2. Live execution with custom domain parameters:
    .\Invoke-UserLifecycle.ps1 -CsvPath .\hr_feed_sample.csv -DomainSuffix "contoso.com" -BaseDN "DC=contoso,DC=com"

## Sample Output (`Logs\UserLifecycle_Audit_*.csv`)

<img width="1917" height="927" alt="User onboarding" src="https://github.com/user-attachments/assets/cef7db42-42b7-4177-abdd-578084a46e59" />


    Timestamp           Mode       Action   FullName     SamAccountName TargetOU                              ManagerSam Status    Details
    ---------           ----       ------   --------     -------------- --------                              ---------- ------    -------
    2026-12-11 11:05:27 Simulation Onboard  Maya Lin     mlin           OU=Finance,OU=Departments,DC=corp...  jsmith     Simulated Account provisioned with ChangePasswordAtLogon
    2026-12-11 11:05:27 Simulation Onboard  Émile Dubois edubois        OU=IT,OU=Departments,DC=corp,DC=local jsmith     Simulated Account provisioned with ChangePasswordAtLogon
    2026-12-11 11:05:27 Simulation Onboard  Liam Patel   lpatel         OU=Sales,OU=Departments,DC=corp...    agomez     Simulated Account provisioned with ChangePasswordAtLogon
    2026-12-11 11:05:27 Simulation Offboard Marcus Vance mvance2        OU=DisabledUsers,DC=corp,DC=local                Simulated Account disabled, groups removed, moved to DisabledOU
