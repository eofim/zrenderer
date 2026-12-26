#!/bin/bash
# Compila o zrenderer e instala como serviço no Ubuntu. Pode ser rodado de novo para atualizar.
# Rode com o usuário do serviço (não com sudo): ./scripts/instalar-ubuntu.sh
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

for file in updates.grf kafraverse-content.grf data.grf maps.grf palette.grf System/Iteminfo.lua; do
    if [ ! -f "client/$file" ]; then
        echo "Falta o arquivo $PWD/client/$file" >&2
        exit 1
    fi
done

sudo apt-get update
sudo apt-get install -y --no-install-recommends ldc dub build-essential autoconf automake libtool zlib1g-dev libssl-dev git
git submodule update --init
if [ "$(uname -m)" = aarch64 ]; then
    # A LuaD usa -maarch64, que o gcc não aceita. A libpng grava em "aarch64 arm_hardfloat-release" e o dub procura em "aarch64-release".
    sed -i 's/ -m$(ARCH)//' LuaD/c/lua5.1.5/src/Makefile
    dub fetch libpng-apng@1.0.5+apng.1.6.37
    find ~/.dub/packages -path '*libpng-apng*' -name build_clibs.sh -exec sed -i 's/^ARCH=$DUB_ARCH$/ARCH=${DUB_ARCH%% *}/' {} +
fi
dub build --compiler=ldc2 --build=release :server
dub build --compiler=ldc2 --build=release :dataexport

sudo tee /etc/systemd/system/zrenderer.service > /dev/null <<UNIT
[Unit]
Description=zrenderer
After=network.target

[Service]
User=$(id -un)
WorkingDirectory=$PWD
ExecStart="$PWD/bin/zrenderer-server" --config=zrenderer.client.conf
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable zrenderer
sudo systemctl restart zrenderer

for _ in $(seq 60); do
    if (exec 3<> /dev/tcp/127.0.0.1/11011) 2> /dev/null; then
        echo "Pronto: http://127.0.0.1:11011/item/icon/501"
        echo "Token do /render: $PWD/accesstokens.conf"
        exit 0
    fi
    sleep 1
done
echo "O servidor não respondeu. Veja: journalctl -u zrenderer -n 50" >&2
exit 1
