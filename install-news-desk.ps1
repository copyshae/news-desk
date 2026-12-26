#Requires -Version 5.1
# 安裝／修復新聞台
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $here 'news-desk-app.ps1'
if (-not (Test-Path -LiteralPath $src)) { throw "找不到 $src" }

$desk = [Environment]::GetFolderPath('Desktop')
$appDir = Join-Path $desk '新聞台程式'
New-Item -ItemType Directory -Force -Path $appDir | Out-Null

$raw = Get-Content -LiteralPath $src -Raw -Encoding UTF8
$utf8Bom = New-Object System.Text.UTF8Encoding $true
[System.IO.File]::WriteAllText((Join-Path $appDir 'news-desk-app.ps1'), $raw, $utf8Bom)

$cmd = @"
@echo off
chcp 65001 >nul
title 新聞台
cd /d "%USERPROFILE%\Desktop"
echo 正在啟動新聞台...
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%USERPROFILE%\Desktop\新聞台程式\news-desk-app.ps1"
set ERR=%ERRORLEVEL%
if exist "%USERPROFILE%\Desktop\新聞台錯誤.txt" (
  echo.
  echo ===== 錯誤內容 =====
  type "%USERPROFILE%\Desktop\新聞台錯誤.txt"
  echo ====================
)
if not "%ERR%"=="0" (
  echo.
  echo 啟動失敗，錯誤代碼 %ERR%
  echo 請把上方文字複製給 Cursor
  pause
  exit /b %ERR%
)
"@
[System.IO.File]::WriteAllText((Join-Path $desk '新聞台.cmd'), $cmd, [System.Text.Encoding]::ASCII)
[System.IO.File]::WriteAllText((Join-Path $appDir '啟動新聞台.cmd'), $cmd, [System.Text.Encoding]::ASCII)

$vbs = @"
Set sh = CreateObject("WScript.Shell")
sh.Run """" & sh.SpecialFolders("Desktop") & "\新聞台.cmd""", 1, False
"@
[System.IO.File]::WriteAllText((Join-Path $desk '新聞台.vbs'), $vbs, [System.Text.Encoding]::ASCII)

Write-Host "已安裝完成"
Write-Host "請雙擊桌面：新聞台.cmd"
Write-Host "若失敗，桌面會有「新聞台錯誤.txt」"
