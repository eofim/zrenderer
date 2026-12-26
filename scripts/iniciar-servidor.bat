@echo off
rem Os caminhos ficam no zrenderer.client.conf
cd /d "%~dp0.."
bin\zrenderer-server.exe --config=zrenderer.client.conf
pause
