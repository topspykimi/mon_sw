# Monitor Switch

Cycles one active display at a time through this permanent rotation:

1. Dell U2312HM
2. Sony TV
3. Dell P2720DC

Temporarily disconnected monitors remain configured and are skipped until they
are connected again.

## Usage

Double-click `Toggle-Monitor.cmd` or press `Ctrl+Alt+M` after creating a Windows
shortcut with that hotkey.

PowerShell commands:

```powershell
.\Toggle-Monitor.ps1 toggle
.\Toggle-Monitor.ps1 list
.\Toggle-Monitor.ps1 u2312hm
.\Toggle-Monitor.ps1 sony
.\Toggle-Monitor.ps1 p2720dc
.\Toggle-Monitor.ps1 extend
.\Toggle-Monitor.ps1 clone
```

The script uses Windows display APIs and does not require third-party software.
