param(
    [ValidateSet("toggle", "list", "u2312hm", "sony", "p2720dc", "extend", "clone")]
    [string]$Mode = "toggle"
)

$ErrorActionPreference = "Stop"
$stateDir = Join-Path $env:LOCALAPPDATA "MonitorToggle"
$stateFile = Join-Path $stateDir "last-display.json"
if (-not (Test-Path -LiteralPath $stateDir)) {
    New-Item -ItemType Directory -Path $stateDir | Out-Null
}

# Permanent cycle order. A temporarily disconnected monitor stays configured and
# automatically rejoins the cycle the next time Windows exposes its hardware ID.
$rotation = @(
    [pscustomobject]@{ Key = "u2312hm"; Name = "DELL U2312HM"; HardwarePattern = "DEL4073" }
    [pscustomobject]@{ Key = "sony"; Name = "SONY TV"; HardwarePattern = "SNY7C04" }
    [pscustomobject]@{ Key = "p2720dc"; Name = "DELL P2720DC"; HardwarePattern = "DELD0FC" }
)

$nativeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public sealed class MonitorTarget {
    public string DeviceName { get; set; }
    public string FriendlyName { get; set; }
    public string HardwareId { get; set; }
    public bool IsActive { get; set; }
    public bool IsPrimary { get; set; }
}

public static class MonitorNative {
    const int CURRENT = -1, REGISTRY = -2;
    const int ATTACHED = 0x1, PRIMARY = 0x4, MIRROR = 0x8, GET_INTERFACE = 0x1;
    const int UPDATE_REGISTRY = 0x1, SET_PRIMARY = 0x10, NO_RESET = 0x10000000;
    const int SUCCESS = 0;
    const int DM_POSITION = 0x20, DM_BITSPERPEL = 0x40000, DM_WIDTH = 0x80000;
    const int DM_HEIGHT = 0x100000, DM_FREQUENCY = 0x400000;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType;
        public int dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string device, int index, ref DISPLAY_DEVICE value, int flags);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE value);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE mode, IntPtr hwnd, int flags, IntPtr param);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int ChangeDisplaySettingsEx(string device, IntPtr mode, IntPtr hwnd, int flags, IntPtr param);

    static DISPLAY_DEVICE NewDevice() {
        var value = new DISPLAY_DEVICE(); value.cb = Marshal.SizeOf(value); return value;
    }
    static DEVMODE NewMode() {
        var value = new DEVMODE(); value.dmSize = (short)Marshal.SizeOf(value); return value;
    }

    public static MonitorTarget[] GetTargets() {
        var found = new List<MonitorTarget>();
        for (int ai = 0; ; ai++) {
            var adapter = NewDevice();
            if (!EnumDisplayDevices(null, ai, ref adapter, 0)) break;
            if ((adapter.StateFlags & MIRROR) != 0) continue;
            for (int mi = 0; ; mi++) {
                var monitor = NewDevice();
                if (!EnumDisplayDevices(adapter.DeviceName, mi, ref monitor, GET_INTERFACE)) break;
                if (String.IsNullOrWhiteSpace(monitor.DeviceID)) continue;
                found.Add(new MonitorTarget {
                    DeviceName = adapter.DeviceName,
                    FriendlyName = String.IsNullOrWhiteSpace(monitor.DeviceString) ? adapter.DeviceString : monitor.DeviceString,
                    HardwareId = monitor.DeviceID,
                    IsActive = (adapter.StateFlags & ATTACHED) != 0,
                    IsPrimary = (adapter.StateFlags & PRIMARY) != 0
                });
            }
        }
        return found.ToArray();
    }

    static bool GetMode(string device, out DEVMODE mode) {
        mode = NewMode();
        if (EnumDisplaySettings(device, REGISTRY, ref mode) && mode.dmPelsWidth > 0) return true;
        mode = NewMode();
        if (EnumDisplaySettings(device, CURRENT, ref mode) && mode.dmPelsWidth > 0) return true;
        long bestPixels = 0; var best = NewMode();
        for (int i = 0; ; i++) {
            var candidate = NewMode();
            if (!EnumDisplaySettings(device, i, ref candidate)) break;
            if (candidate.dmDisplayFrequency > 75) continue;
            long pixels = (long)candidate.dmPelsWidth * candidate.dmPelsHeight;
            if (pixels > bestPixels || (pixels == bestPixels && candidate.dmDisplayFrequency > best.dmDisplayFrequency)) {
                bestPixels = pixels; best = candidate;
            }
        }
        mode = best; return bestPixels > 0;
    }

    public static string SwitchTo(string target) {
        var adapters = new List<DISPLAY_DEVICE>();
        for (int i = 0; ; i++) {
            var adapter = NewDevice();
            if (!EnumDisplayDevices(null, i, ref adapter, 0)) break;
            if ((adapter.StateFlags & MIRROR) == 0) adapters.Add(adapter);
        }
        bool exists = adapters.Exists(a => String.Equals(a.DeviceName, target, StringComparison.OrdinalIgnoreCase));
        if (!exists) return "Display path is unavailable: " + target;

        DEVMODE enable;
        if (!GetMode(target, out enable)) return "No usable display mode was found for " + target;
        enable.dmPositionX = 0; enable.dmPositionY = 0;
        enable.dmFields |= DM_POSITION | DM_BITSPERPEL | DM_WIDTH | DM_HEIGHT | DM_FREQUENCY;
        int result = ChangeDisplaySettingsEx(target, ref enable, IntPtr.Zero, UPDATE_REGISTRY | NO_RESET | SET_PRIMARY, IntPtr.Zero);
        if (result != SUCCESS) return "Windows could not enable " + target + " (code " + result + ")";

        foreach (var adapter in adapters) {
            if (String.Equals(adapter.DeviceName, target, StringComparison.OrdinalIgnoreCase)) continue;
            if ((adapter.StateFlags & ATTACHED) == 0) continue;
            var disable = NewMode();
            disable.dmFields = DM_POSITION | DM_WIDTH | DM_HEIGHT;
            result = ChangeDisplaySettingsEx(adapter.DeviceName, ref disable, IntPtr.Zero, UPDATE_REGISTRY | NO_RESET, IntPtr.Zero);
            if (result != SUCCESS) return "Windows could not disable " + adapter.DeviceName + " (code " + result + ")";
        }
        result = ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
        return result == SUCCESS ? null : "Windows could not apply the display change (code " + result + ")";
    }
}
'@

Add-Type -TypeDefinition $nativeSource -Language CSharp

if ($Mode -in @("extend", "clone")) {
    & (Join-Path $env:WINDIR "System32\DisplaySwitch.exe") "/$Mode"
    Write-Host "Switched display mode to: $Mode"
    exit 0
}

$detected = @([MonitorNative]::GetTargets())
$available = foreach ($configured in $rotation) {
    $match = $detected |
        Where-Object { $_.HardwareId -match $configured.HardwarePattern } |
        Sort-Object IsActive, IsPrimary -Descending |
        Select-Object -First 1
    if ($match) {
        [pscustomobject]@{
            Key = $configured.Key
            Name = $configured.Name
            HardwarePattern = $configured.HardwarePattern
            DeviceName = $match.DeviceName
            HardwareId = $match.HardwareId
            IsActive = $match.IsActive
            IsPrimary = $match.IsPrimary
        }
    }
}

if ($Mode -eq "list") {
    @(foreach ($configured in $rotation) {
        $match = $available | Where-Object Key -eq $configured.Key | Select-Object -First 1
        [pscustomobject]@{
            Monitor = $configured.Name
            Status = if ($match) { if ($match.IsActive) { "Active" } else { "Connected" } } else { "Temporarily disconnected" }
            Device = if ($match) { $match.DeviceName } else { "-" }
        }
    }) | Format-Table -AutoSize
    exit 0
}

if ($available.Count -eq 0) {
    throw "None of the three configured monitors is currently available."
}

if ($Mode -ne "toggle") {
    $target = $available | Where-Object Key -eq $Mode | Select-Object -First 1
    if (-not $target) { throw "$Mode is temporarily disconnected." }
} else {
    $lastKey = $null
    if (Test-Path -LiteralPath $stateFile) {
        try { $lastKey = (Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json).Key } catch { $lastKey = $null }
    }
    $lastRotationIndex = -1
    for ($i = 0; $i -lt $rotation.Count; $i++) {
        if ($rotation[$i].Key -eq $lastKey) { $lastRotationIndex = $i; break }
    }
    $target = $null
    for ($offset = 1; $offset -le $rotation.Count; $offset++) {
        $nextKey = $rotation[($lastRotationIndex + $offset) % $rotation.Count].Key
        $target = $available | Where-Object Key -eq $nextKey | Select-Object -First 1
        if ($target) { break }
    }
}

$failure = [MonitorNative]::SwitchTo($target.DeviceName)
if ($failure) { throw $failure }

@{ Key = $target.Key; Name = $target.Name; DeviceName = $target.DeviceName } |
    ConvertTo-Json | Set-Content -LiteralPath $stateFile
Write-Host "Switched to: $($target.Name)"
