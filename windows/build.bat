@echo off
rem Links the Windows shell with the Blood core's object files in build\obj (see README).
if not defined VCINSTALLDIR call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>nul
cd /d %~dp0..
rc /nologo /fo build\bloodline.res windows\bloodline.rc
cl /nologo /std:c17 /O2 /MD /W3 /wd4244 /wd4267 /wd4305 /Ibuild windows\shell.c build\obj\*.obj build\bloodline.res /Fobuild\ /Fe:build\Bloodline.exe /link /SUBSYSTEM:WINDOWS /OPT:REF /STACK:8388608 ws2_32.lib bcrypt.lib user32.lib gdi32.lib shell32.lib shcore.lib dwmapi.lib winmm.lib ole32.lib uuid.lib advapi32.lib kernel32.lib synchronization.lib legacy_stdio_definitions.lib
