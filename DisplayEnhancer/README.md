# Display Enhancer (Windows)

Interactive PowerShell tool that audits display-related settings (color profile, DPI scaling, ClearType, Night Light, HDR, font smoothing, visual effects, refresh rate) and applies “Mac-like” style optimizations where possible. Runs in a loop with a session summary until you quit.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`)
- Administrator rights (the script re-launches elevated if needed)

## Run

From this folder:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\display_enhancer.ps1
```

Or in Windows PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\display_enhancer.ps1
```

## Notes

- Some changes require sign-out or restart to take full effect.
- Night Light and refresh rate open Windows Settings when chosen; HDR and scaling depend on hardware and policy.
