Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
WshShell.CurrentDirectory = scriptDir

psCmd = ""
localAppData = WshShell.ExpandEnvironmentStrings("%LOCALAPPDATA%")
If fso.FileExists("C:\Program Files\PowerShell\7\pwsh.exe") Then
    psCmd = """C:\Program Files\PowerShell\7\pwsh.exe"""
ElseIf fso.FileExists(localAppData & "\Microsoft\WindowsApps\pwsh.exe") Then
    psCmd = """" & localAppData & "\Microsoft\WindowsApps\pwsh.exe"""
ElseIf fso.FileExists("C:\Program Files (x86)\PowerShell\7\pwsh.exe") Then
    psCmd = """C:\Program Files (x86)\PowerShell\7\pwsh.exe"""
Else
    Dim pathEnv, paths, p
    pathEnv = WshShell.ExpandEnvironmentStrings("%PATH%")
    paths = Split(pathEnv, ";")
    For Each p In paths
        If p <> "" And fso.FolderExists(p) Then
            If fso.FileExists(fso.BuildPath(p, "pwsh.exe")) Then
                psCmd = """" & fso.BuildPath(p, "pwsh.exe") & """"
                Exit For
            End If
        End If
    Next
End If

If psCmd = "" Then
    WshShell.Run """" & scriptDir & "\start.bat""", 7, False
    WScript.Quit 0
End If

targetScript = scriptDir & "\scripts\launcher_gui.ps1"
If Not fso.FileExists(targetScript) Then
    MsgBox "Cannot find launcher script:" & vbCrLf & targetScript, 16, "hayamimi launcher error"
    WScript.Quit 1
End If

cmdLine = psCmd & " -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & targetScript & """"

On Error Resume Next
WshShell.Run cmdLine, 0, False
If Err.Number <> 0 Then
    MsgBox "Failed to launch hayamimi (Error " & Err.Number & "):" & vbCrLf & _
           Err.Description & vbCrLf & vbCrLf & _
           "Command: " & cmdLine, 16, "hayamimi launcher error"
    WScript.Quit Err.Number
End If