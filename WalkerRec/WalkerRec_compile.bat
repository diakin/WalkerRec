@echo off
rem Build WalkerRec.lpi - file is rewritten on every compile
cd /d "D:\_F\balan\_SyntaxHLClaude\SyntaxHLBeta\projects\WalkerRec\WalkerRec"
"C:\lazarus\lazbuild.exe" --compiler="C:\FPC\3.2.2\bin\i386-win32\fpc.exe" --bm="Default" "D:\_F\balan\_SyntaxHLClaude\SyntaxHLBeta\projects\WalkerRec\WalkerRec\WalkerRec.lpi"
pause
