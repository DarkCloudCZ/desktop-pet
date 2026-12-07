Set sh = CreateObject("WScript.Shell")
pet = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.claude\desktop-pet\pet.ps1"
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & pet & """", 0, False
