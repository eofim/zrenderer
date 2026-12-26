@echo off
rem Gera os JSON em output\json. Rode de novo depois de atualizar o client.
cd /d "%~dp0.."
bin\zrenderer-dataexport.exe --config=zrenderer.client.conf
pause
