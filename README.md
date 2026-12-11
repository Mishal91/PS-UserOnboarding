# PS-UserOnboarding

CSV-driven Active Directory user onboarding and offboarding automation with `-WhatIf` dry-run safety and audit logging.

## Safety & Production Controls
- **Explicit Leaver Targeting:** Requires `SamAccountName` for `Offboard` rows so accounts are never guessed from display names.
- **Diacritic Normalization:** Converts accented characters (e.g., `Émile Dubois` -> `edubois`) cleanly using Unicode FormD normalization.
- **Dual Duplicate Prevention:** Checks both the incoming CSV batch and live Active Directory before assigning usernames.
- **Row-Level Error Isolation:** Individual row failures are logged to the CSV audit report without halting the remaining batch.

## Usage

    # Preview onboarding/offboarding changes safely:
    .\Invoke-UserLifecycle.ps1 -CsvPath .\hr_feed_sample.csv -WhatIf

    # Run provisioning/offboarding and export CSV audit log:
    .\Invoke-UserLifecycle.ps1 -CsvPath .\hr_feed_sample.csv
