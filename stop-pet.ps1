Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -like '*desktop-pet\pet.ps1*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
