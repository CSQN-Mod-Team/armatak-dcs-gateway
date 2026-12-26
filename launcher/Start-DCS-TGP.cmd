@echo off
rem Start-DCS-TGP.cmd -- the same as the "DCS - TGP stream" desktop shortcut:
rem DCS with a hidden virtual screen for the TGP video stream (docs\tgp-video.md).
rem Start-DCS-TGP.ps1 does the work: virtual screen, DCS display settings for
rem this run (put back when DCS exits), then DCS. Arguments go to it, e.g.
rem   Start-DCS-TGP.cmd -DcsExe "D:\DCS World\bin-mt\DCS.exe" -Width 1920 -Height 1080
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Start-DCS-TGP.ps1" %*
