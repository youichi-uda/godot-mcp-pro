@echo off
rem Double-click: guided setup. With arguments: passes them on (setup.cmd doctor).
rem Uses the Node.js of this computer if there is one (18 or later, but not 26.0.0
rem to 26.15.0, which have a critical fault: CVE-2026-143945), else the
rem official copy in runtime\win-x64. It installs nothing and needs no administrator.
setlocal
title Godot MCP Pro Free Edition setup
set "GMP_SETUP=%~dp0server\build\setup.js"
if not exist "%GMP_SETUP%" goto nofolder
rem Only a node.exe from the PATH counts, not one that lies in the current folder.
set "NoDefaultCurrentDirectoryInExePath=1"
set "GMP_NODE=node.exe"
"%GMP_NODE%" -e "var v=process.versions.node.split('.');process.exit(+v[0]<18?1:+v[0]===26&&v[1]*1000+parseInt(v[2])<15001?26:0)" >nul 2>nul
if %errorlevel%==0 goto run
if %errorlevel%==26 echo The Node.js of this computer has a critical fault (CVE-2026-143945), corrected in 26.15.1. This setup uses its own copy. Please update yours for your other programs, too. 1>&2
set "GMP_NODE=%~dp0runtime\win-x64\node.exe"
if not exist "%GMP_NODE%" goto nonode
"%GMP_NODE%" -e "process.exit(0)" >nul 2>nul
if not %errorlevel%==0 goto blocked
:run
if not "%~1"=="" goto withargs
"%GMP_NODE%" "%GMP_SETUP%" setup
set "GMP_CODE=%errorlevel%"
echo.
pause
exit /b %GMP_CODE%
:withargs
"%GMP_NODE%" "%GMP_SETUP%" %*
exit /b %errorlevel%
:nofolder
echo server\build\setup.js is missing.
echo If you downloaded the zip: extract all of it first, then run setup.cmd again.
echo If you cloned the repository: run npm ci and npm run build in the server folder first.
goto stop
:nonode
echo runtime\win-x64\node.exe is missing. Extract the whole zip again; a virus scanner may have removed the file.
goto byhand
:blocked
echo Windows did not start runtime\win-x64\node.exe, the official Node.js that comes with this package.
echo A virus scanner or a rule of your organisation may block it. It needs Windows 10 or later.
:byhand
echo Or install Node.js yourself: the LTS version from https://nodejs.org (of 26 only 26.15.1 or later), then run setup.cmd again.
:stop
echo.
if "%~1"=="" pause
exit /b 1
