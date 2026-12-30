#!/bin/bash
# Compila o zrenderer e instala como serviço no Ubuntu. Pode ser rodado de novo para atualizar.
# Rode com o usuário do serviço (não com sudo): ./scripts/instalar-ubuntu.sh [configuração]
# Com zrenderer.oficiais.conf, o serviço se chama zrenderer-oficiais e pode rodar ao lado do zrenderer.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

config=${1:-zrenderer.client.conf}
option() { sed -n "s/^$1=//p" "${2:-$config}" | tr -d '\r'; }
service=zrenderer
[ "$config" = zrenderer.client.conf ] || { service=${config#zrenderer.}; service=zrenderer-${service%.conf}; }
port=$(option port)
port=${port:-11011}

files=()
for conf in "$config" $(option personalconfig); do
    IFS=, read -ra grfs <<< "$(option grf "$conf")"
    files+=("${grfs[@]}" "$(option systempath "$conf")/Iteminfo.lua")
done
for file in "${files[@]}"; do
    if [ ! -f "$file" ]; then
        echo "Falta o arquivo $PWD/$file" >&2
        exit 1
    fi
done

sudo apt-get update
sudo apt-get install -y --no-install-recommends ldc dub build-essential autoconf automake libtool zlib1g-dev libssl-dev git
[ ! -e .git ] || git submodule update --init  # O pacote do pacote-vps.py já traz a LuaD
if [ "$(uname -m)" = aarch64 ]; then
    # A LuaD usa -maarch64, que o gcc não aceita. A libpng grava em "aarch64 arm_hardfloat-release" e o dub procura em "aarch64-release".
    sed -i 's/ -m$(ARCH)//' LuaD/c/lua5.1.5/src/Makefile
    dub fetch libpng-apng@1.0.5+apng.1.6.37
    find ~/.dub/packages -path '*libpng-apng*' -name build_clibs.sh -exec sed -i 's/^ARCH=$DUB_ARCH$/ARCH=${DUB_ARCH%% *}/' {} +
fi
dub build --compiler=ldc2 --build=release :server
dub build --compiler=ldc2 --build=release :dataexport

sudo tee "/etc/systemd/system/$service.service" > /dev/null <<UNIT
[Unit]
Description=$service
After=network.target

[Service]
User=$(id -un)
WorkingDirectory=$PWD
ExecStart="$PWD/bin/zrenderer-server" --config=$config
Restart=on-failure
# O programa pode travar ao encerrar, e nada precisa ser gravado na saída
KillSignal=SIGKILL
SuccessExitStatus=SIGKILL

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable "$service"
sudo systemctl restart "$service"

for _ in $(seq 60); do
    if (exec 3<> /dev/tcp/127.0.0.1/$port) 2> /dev/null; then
        echo "Pronto: http://127.0.0.1:$port/item/icon/501"
        echo "Token do /render: $PWD/accesstokens.conf"
        exit 0
    fi
    sleep 1
done
echo "O servidor não respondeu. Veja: journalctl -u $service -n 50" >&2
exit 1
