' Launches BgCycle.ps1 without a visible window.
' Optional arg: /minimized  - starts in tray with no window visible.
' Used by the "Run at Windows startup" shortcut.
'
' If Windows Terminal still grabs the PowerShell process, switch the default
' terminal to "Windows Console Host" (Settings -> For developers -> Terminal).

Set sh  = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)

extra = ""
For Each a In WScript.Arguments
    If LCase(a) = "/minimized" Or LCase(a) = "-minimized" Then
        extra = " -Minimized"
    End If
Next

cmd = "powershell -ExecutionPolicy Bypass -NoProfile -WindowStyle Hidden -File """ & scriptDir & "\BgCycle.ps1""" & extra
sh.Run cmd, 0, False
