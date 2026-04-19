#Requires -Version 5.1
<#
.SYNOPSIS
    Mac-Like Display Optimizer for Windows
.DESCRIPTION
    Audits current display settings, lets you choose improvements,
    applies them, reports before/after values, and loops back to the
    main menu until you choose to exit.
#>

# ── Elevation check ──────────────────────────────────────────────────────────
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "`n[!] Some changes require Administrator rights." -ForegroundColor Yellow
    Write-Host "    Re-launching as Administrator...`n" -ForegroundColor Yellow
    $exe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { "pwsh" } else { "powershell" }
    Start-Process $exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ══════════════════════════════════════════════════════════════════════════════
#  HELPERS
# ══════════════════════════════════════════════════════════════════════════════
function Write-Header($text) {
    $bar = "═" * 52
    Write-Host "`n╔$bar╗" -ForegroundColor Cyan
    Write-Host ("║  {0,-50}║" -f $text) -ForegroundColor Cyan
    Write-Host "╚$bar╝" -ForegroundColor Cyan
}
function Write-Divider { Write-Host ("  " + ("─" * 54)) -ForegroundColor DarkGray }
function Write-Change($label, $before, $after) {
    Write-Host "`n  ► $label" -ForegroundColor White
    Write-Host "    Before : " -NoNewline; Write-Host $before -ForegroundColor Red
    Write-Host "    After  : " -NoNewline; Write-Host $after  -ForegroundColor Green
}
function Write-Info($msg)    { Write-Host "  • $msg" -ForegroundColor Gray }
function Write-Success($msg) { Write-Host "  ✔ $msg" -ForegroundColor Green }
function Write-Warn($msg)    { Write-Host "  ⚠ $msg" -ForegroundColor Yellow }
function Write-Err($msg)     { Write-Host "  ✖ $msg" -ForegroundColor Red }

# Sentinel value used to signal "go back to main menu"
$script:BACK = "__BACK__"

# Read-Host wrapper — returns $script:BACK when user types m / back / menu
function Read-Input($prompt) {
    $v = (Read-Host "  $prompt").Trim()
    if ($v -match '^(m|back|menu)$') { return $script:BACK }
    return $v
}

# ══════════════════════════════════════════════════════════════════════════════
#  STATUS READERS
# ══════════════════════════════════════════════════════════════════════════════
function Get-ColorProfile {
    try {
        $k = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ICM\ProfileAssociations\Display"
        $p = (Get-ItemProperty $k -EA SilentlyContinue).PSObject.Properties |
             Where-Object { $_.Name -notlike 'PS*' } | Select-Object -First 1 -Exp Value
        if ($p) { $p } else { "Default (sRGB / not explicitly set)" }
    } catch { "Unable to read" }
}
function Get-DisplayScaling {
    try {
        $v = (Get-ItemProperty "HKCU:\Control Panel\Desktop" -Name LogPixels -EA SilentlyContinue).LogPixels
        if ($null -eq $v) {
            $v = (Get-ItemProperty "HKCU:\Control Panel\Desktop\WindowMetrics" -Name AppliedDPI -EA SilentlyContinue).AppliedDPI
        }
        if ($null -eq $v) { $v = 96 }
        "$([math]::Round($v/96*100))% ($v DPI)"
    } catch { "Unknown" }
}
function Get-ClearType {
    try {
        $fs = (Get-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothing -EA SilentlyContinue).FontSmoothing
        $ft = (Get-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothingType -EA SilentlyContinue).FontSmoothingType
        if (($fs -eq "2") -and ($ft -eq "2")) { "Enabled (ClearType sub-pixel)" }
        else { "Disabled or Standard smoothing" }
    } catch { "Unknown" }
}
function Get-NightLight {
    try {
        $kp = "HKCU:\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\DefaultAccount\Current\default`$windows.data.bluelightreduction.bluelightreductionstate\windows.data.bluelightreduction.bluelightreductionstate"
        if (Test-Path $kp) {
            $d = (Get-ItemProperty $kp -Name Data -EA SilentlyContinue).Data
            if ($d -and $d.Count -ge 25) {
                return if ($d[23] -eq 0x13) { "Enabled" } else { "Disabled" }
            }
        }
        "Disabled (or key not found)"
    } catch { "Disabled" }
}
function Get-HDRStatus {
    try {
        $h = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\VideoSettings" `
              -Name EnableHDROutput -EA SilentlyContinue).EnableHDROutput
        if ($h -eq 1) { "Enabled" } else { "Disabled (or panel not HDR-capable)" }
    } catch { "Disabled / Unknown" }
}
function Get-FontSmoothing {
    try {
        $v = (Get-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothing -EA SilentlyContinue).FontSmoothing
        if ($v -eq "2") { "Enabled" } else { "Disabled" }
    } catch { "Unknown" }
}
function Get-VisualEffects {
    try {
        $ve = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" `
               -Name VisualFXSetting -EA SilentlyContinue).VisualFXSetting
        @{ 0="Let Windows decide"; 1="Best appearance"; 2="Best performance (stripped)"; 3="Custom" }[[int]$ve] ?? "Unknown ($ve)"
    } catch { "Unknown" }
}
function Get-RefreshRate {
    try {
        Add-Type @"
using System; using System.Runtime.InteropServices;
public class Display2 {
    [DllImport("user32.dll")]
    public static extern bool EnumDisplaySettings(string d, int m, ref DEVMODE2 dm);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Ansi)]
    public struct DEVMODE2 {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    }
}
"@ -EA SilentlyContinue
        $dm = New-Object Display2+DEVMODE2
        $dm.dmSize = [Runtime.InteropServices.Marshal]::SizeOf($dm)
        [Display2]::EnumDisplaySettings($null, -1, [ref]$dm) | Out-Null
        "$($dm.dmDisplayFrequency) Hz  ($($dm.dmPelsWidth)×$($dm.dmPelsHeight))"
    } catch { "Unknown" }
}

function Get-AllStatuses {
    [ordered]@{
        "1" = @{ Label="Color Profile / ICC Calibration"; Value=(Get-ColorProfile)   }
        "2" = @{ Label="Display Scaling (DPI)";           Value=(Get-DisplayScaling) }
        "3" = @{ Label="ClearType Font Rendering";        Value=(Get-ClearType)      }
        "4" = @{ Label="Night Light (Blue-light filter)"; Value=(Get-NightLight)     }
        "5" = @{ Label="HDR Output";                      Value=(Get-HDRStatus)      }
        "6" = @{ Label="Font Anti-aliasing";              Value=(Get-FontSmoothing)  }
        "7" = @{ Label="Visual Effects Quality";          Value=(Get-VisualEffects)  }
        "8" = @{ Label="Refresh Rate / Resolution";       Value=(Get-RefreshRate)    }
    }
}

# ══════════════════════════════════════════════════════════════════════════════
#  MAIN MENU DISPLAY
# ══════════════════════════════════════════════════════════════════════════════
function Show-MainMenu {
    Clear-Host
    Write-Header "Mac-Like Display Optimizer  v2.0"
    Write-Host "`n  Refreshing current display settings…" -ForegroundColor DarkGray

    $s = Get-AllStatuses

    Write-Host ""
    Write-Host ("  {0,-4} {1,-35} {2}" -f "No.", "Setting", "Current Value") -ForegroundColor Cyan
    Write-Divider
    foreach ($k in $s.Keys) {
        Write-Host ("  [{0}] {1,-33} " -f $k, $s[$k].Label) -NoNewline
        Write-Host $s[$k].Value -ForegroundColor Yellow
    }
    Write-Divider
    Write-Host "  [all]  Apply every optimisation" -ForegroundColor DarkGray
    Write-Host "  [r]    Refresh status without changes" -ForegroundColor DarkGray
    Write-Host "  [q]    Quit" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  Tip: type  m  or  back  at any sub-prompt to return here." -ForegroundColor DarkGray
    Write-Host ""
    return $s
}

# ══════════════════════════════════════════════════════════════════════════════
#  APPLY A SINGLE SETTING
#  Returns $script:BACK if user asked to go back, otherwise $true
# ══════════════════════════════════════════════════════════════════════════════
function Invoke-Setting($choice, [ref]$reportRef) {

    switch ($choice) {

        # ── 1. ICC / Color Profile ───────────────────────────────────────────
        "1" {
            $before = Get-ColorProfile
            try {
                $src = "$env:SystemRoot\system32\spool\drivers\color\sRGB Color Space Profile.icm"
                if (Test-Path $src) {
                    $k = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ICM\ProfileAssociations\Display"
                    if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
                    Set-ItemProperty -Path $k -Name "sRGB Color Space Profile.icm" `
                        -Value "sRGB Color Space Profile.icm" -Type String
                    $after = "sRGB Color Space Profile.icm (set)"
                    Write-Success "sRGB ICC profile associated."
                } else {
                    $after = "Skipped – sRGB .icm not found; run colorcpl.exe manually"
                    Write-Warn $after
                }
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "Color Profile" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Color Profile"; Before=$before; After=$after}
        }

        # ── 2. Display Scaling ───────────────────────────────────────────────
        "2" {
            $before = Get-DisplayScaling
            Write-Host "`n  Choose scaling level:" -ForegroundColor Cyan
            Write-Host "    [a] 100% (96 DPI)   – native"
            Write-Host "    [b] 125% (120 DPI)  – slight improvement"
            Write-Host "    [c] 150% (144 DPI)  – Mac-like on FHD  ← recommended"
            Write-Host "    [d] 175% (168 DPI)"
            Write-Host "    [e] 200% (192 DPI)  – retina-style on 4K"
            Write-Host "    [m] ← Back to main menu"
            $sc = Read-Input "Select [a-e / m]"
            if ($sc -eq $script:BACK) { return $script:BACK }
            $dpiMap = @{ a=96; b=120; c=144; d=168; e=192 }
            $dpi = $dpiMap[$sc]
            if ($null -eq $dpi) { Write-Warn "Invalid choice; skipping."; return $true }
            try {
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name LogPixels -Value $dpi -Type DWord
                Set-ItemProperty "HKCU:\Control Panel\Desktop\WindowMetrics" -Name AppliedDPI `
                    -Value $dpi -Type DWord -EA SilentlyContinue
                $pct = [math]::Round($dpi/96*100)
                $after = "$pct% ($dpi DPI)  — sign out & in to apply"
                Write-Success "Scaling set to $pct%."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "Display Scaling" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Display Scaling"; Before=$before; After=$after}
        }

        # ── 3. ClearType ────────────────────────────────────────────────────
        "3" {
            $before = Get-ClearType
            try {
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothing            -Value "2"
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothingType        -Value 2    -Type DWord
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothingGamma       -Value 1200 -Type DWord -EA SilentlyContinue
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothingOrientation -Value 1    -Type DWord -EA SilentlyContinue
                $after = "Enabled (ClearType sub-pixel)  — next login"
                Write-Success "ClearType enabled. Optionally run cttune.exe to fine-tune."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "ClearType" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="ClearType"; Before=$before; After=$after}
        }

        # ── 4. Night Light ───────────────────────────────────────────────────
        "4" {
            $before = Get-NightLight
            Write-Warn "Night Light binary state is managed internally by Windows."
            Write-Info "Opening Night Light settings for you to toggle…"
            try {
                Start-Process "ms-settings:nightlight"
                $after = "Settings page opened – toggle manually"
                Write-Success "Night Light settings opened."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "Night Light" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Night Light"; Before=$before; After=$after}
        }

        # ── 5. HDR ───────────────────────────────────────────────────────────
        "5" {
            $before = Get-HDRStatus
            try {
                $hk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\VideoSettings"
                if (-not (Test-Path $hk)) { New-Item -Path $hk -Force | Out-Null }
                Set-ItemProperty $hk -Name EnableHDROutput -Value 1 -Type DWord
                $after = "Enabled via registry — activates if panel is HDR-capable"
                Write-Success "HDR registry flag set."
                Write-Warn    "No visible effect if your panel does not support HDR."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "HDR" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="HDR"; Before=$before; After=$after}
        }

        # ── 6. Font Anti-aliasing ────────────────────────────────────────────
        "6" {
            $before = Get-FontSmoothing
            try {
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name FontSmoothing -Value "2"
                $rk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"
                if (-not (Test-Path $rk)) { New-Item $rk -Force | Out-Null }
                $after = "Enabled  — takes effect on next sign-in"
                Write-Success "Font anti-aliasing enabled."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "Font Anti-aliasing" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Font Anti-aliasing"; Before=$before; After=$after}
        }

        # ── 7. Visual Effects ────────────────────────────────────────────────
        "7" {
            $before = Get-VisualEffects
            try {
                $vk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"
                if (-not (Test-Path $vk)) { New-Item $vk -Force | Out-Null }
                Set-ItemProperty $vk -Name VisualFXSetting -Value 1 -Type DWord
                Set-ItemProperty "HKCU:\Control Panel\Desktop" -Name UserPreferencesMask `
                    -Value ([byte[]](0x9E,0x3E,0x07,0x80,0x12,0x00,0x00,0x00)) -Type Binary -EA SilentlyContinue
                $after = "Best Appearance (all effects on)  — sign out to fully apply"
                Write-Success "Visual effects set to Best Appearance."
            } catch { $after = "Error: $_"; Write-Err $_ }
            Write-Change "Visual Effects" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Visual Effects"; Before=$before; After=$after}
        }

        # ── 8. Refresh Rate ──────────────────────────────────────────────────
        "8" {
            $before = Get-RefreshRate
            Write-Info "Refresh-rate switching requires the display adapter driver."
            Write-Info "Opening Advanced Display Settings…"
            try {
                Start-Process "ms-settings:display-advancedgraphics"
                $after = "Advanced Display Settings opened – pick highest available rate"
                Write-Success "Settings page opened."
            } catch {
                Start-Process "desk.cpl"
                $after = "Display Properties opened as fallback."
            }
            Write-Change "Refresh Rate" $before $after
            $reportRef.Value += [pscustomobject]@{Setting="Refresh Rate"; Before=$before; After=$after}
        }

        default { Write-Warn "Unknown option '$choice' – skipped." }
    }
    return $true
}

# ══════════════════════════════════════════════════════════════════════════════
#  REPORT DISPLAY
# ══════════════════════════════════════════════════════════════════════════════
function Show-Report($report) {
    Write-Header "Session Change Summary"
    if ($report.Count -eq 0) {
        Write-Warn "No changes were applied this session."
    } else {
        $cw = 24
        Write-Host ("  {0,-$cw} {1,-38} {2}" -f "Setting", "Before", "After") -ForegroundColor Cyan
        Write-Divider
        foreach ($r in $report) {
            Write-Host ("  {0,-$cw} " -f $r.Setting) -NoNewline
            Write-Host ("{0,-38} " -f $r.Before) -NoNewline -ForegroundColor Red
            Write-Host $r.After -ForegroundColor Green
        }
        Write-Host ""
        Write-Warn "Changes marked '— sign out to apply' require a sign-out / sign-in."
        Write-Warn "A full restart is recommended for all changes to take effect."
    }
}

# ══════════════════════════════════════════════════════════════════════════════
#  MAIN LOOP
# ══════════════════════════════════════════════════════════════════════════════
$sessionReport = @()

:mainLoop while ($true) {

    $status = Show-MainMenu

    Write-Host "  Enter numbers to change (e.g. 1,3,6), 'all', 'r' to refresh, or 'q' to quit:" -ForegroundColor White
    $raw = Read-Input "Your choice"

    # ── Quit ─────────────────────────────────────────────────────────────────
    if ($raw -match '^q$') {
        Show-Report $sessionReport
        Write-Host "`n  Goodbye!`n" -ForegroundColor Cyan
        break mainLoop
    }

    # ── Refresh ───────────────────────────────────────────────────────────────
    if ($raw -match '^r$' -or $raw -eq $script:BACK) { continue mainLoop }

    # ── Resolve chosen items ──────────────────────────────────────────────────
    # @(...) forces an array so .Count / foreach behave for a single choice (e.g. "3")
    $chosen = @( if ($raw -match '^all$') {
        $status.Keys
    } else {
        $raw -split '[,\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
    } )

    Write-Header "Applying selected optimisations…"

    foreach ($c in $chosen) {
        $result = Invoke-Setting $c ([ref]$sessionReport)
        if ($result -eq $script:BACK) {
            Write-Host "`n  ↩  Returning to main menu…" -ForegroundColor DarkGray
            Start-Sleep -Milliseconds 500
            continue mainLoop
        }
    }

    # ── Post-apply: summary, then wait for explicit return (empty Enter no longer skips)
    Show-Report $sessionReport
    Write-Host ""
    Write-Host "  ───────────────────────────────────────────────────────" -ForegroundColor DarkGray
    Write-Host "  Return to main menu" -ForegroundColor White
    Write-Host "    Press Enter, or type m / back" -ForegroundColor Cyan
    Write-Host "  Quit" -ForegroundColor White
    Write-Host "    Type q" -ForegroundColor Cyan
    Write-Host ""
    do {
        $next = (Read-Host "  Choice").Trim()
    } while ($next -ne '' -and $next -notmatch '^(m|back|menu|q)$')

    if ($next -match '^q$') {
        Write-Host "`n  Goodbye!`n" -ForegroundColor Cyan
        break mainLoop
    }
    continue mainLoop
}
