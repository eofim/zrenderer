# zrenderer

Desenha personagens, monstros, visuais e efeitos do Ragnarok Online e entrega ícones, collections e minimapas, lendo
direto dos GRFs do client. Funciona como servidor web ou pela linha de comando.

Esta versão é baseada no [zrenderer de zhad3](https://github.com/zhad3/zrenderer) e acrescenta:
* leitura direta de GRF (0x200 e 0x300), com vários GRFs juntos e tabelas Lua mescladas;
* efeitos de visuais (hat effects);
* cores livres do Stylist do KafraMods (`stylist`);
* rotas de ícones, collections e minimapas;
* exportação dos textos do client para JSON;
* redução dos GRFs para o servidor e instalador para o Ubuntu.

**Índice**
* [Guia em português](#guia-em-português)
  * [1. Preparar os arquivos do client](#1-preparar-os-arquivos-do-client)
  * [2. Instalar no Ubuntu](#2-instalar-no-ubuntu)
  * [3. Usar no Windows](#3-usar-no-windows)
  * [Configuração](#configuração)
  * [Rotas](#rotas)
  * [Exportar os textos para JSON](#exportar-os-textos-para-json)
  * [Atualizar](#atualizar)
  * [Problemas comuns](#problemas-comuns)
  * [Pastas do projeto](#pastas-do-projeto)
* [Reference (English)](#reference-english)

## Guia em português

### 1. Preparar os arquivos do client
O zrenderer usa só uma parte do client. O script abaixo separa essa parte e guarda uma vez só os arquivos repetidos
(no client do Kafraverse, 9,2 GB viram 1,7 GB). Ele precisa do Python 3 e de mais nada:

```
python scripts/grf-slim.py "F:\Ragnarok 2026" "F:\zrenderer"
```

O resultado é a pasta `F:\zrenderer\client`, com os GRFs do `DATA.INI` reduzidos e os scripts da pasta `System`.

* O client do jogo é apenas lido, nunca alterado.
* Os GRFs reduzidos servem só para o zrenderer. **Não os copie para a pasta do jogo.**

### 2. Instalar no Ubuntu
Testado no Ubuntu 24.04. É preciso um usuário com `sudo` e cerca de 5 GB livres.

1. No Ubuntu, baixe o código:
   ```bash
   sudo apt update && sudo apt install -y git
   git clone -b grf-direct https://github.com/eofim/zrenderer.git ~/zrenderer
   ```
2. No Windows, envie a pasta `client`:
   ```
   scp -r "F:\zrenderer\client" usuario@IP_DO_SERVIDOR:~/zrenderer/
   ```
3. No Ubuntu, instale. Não use `sudo` na frente, o script pede a senha quando precisa:
   ```bash
   cd ~/zrenderer
   ./scripts/instalar-ubuntu.sh
   ```

O script instala o compilador e as bibliotecas, compila o servidor e o exportador e cria o serviço `zrenderer`, que
liga junto com a máquina. No fim aparece `Pronto: http://127.0.0.1:11011/item/icon/501`.

O token para desenhar personagens e monstros é criado na primeira vez e fica em `accesstokens.conf`, entre a primeira e
a segunda vírgula da linha. Não o publique.

| Para | Comando |
|------|---------|
| Ver se está rodando | `systemctl status zrenderer` |
| Reiniciar | `sudo systemctl restart zrenderer` |
| Ver os erros | `journalctl -u zrenderer -n 50` |

### 3. Usar no Windows
Para compilar, instale o [Build Tools for Visual Studio](https://visualstudio.microsoft.com/downloads/) e o
[LDC](https://github.com/ldc-developers/ldc/releases) (já traz o `dub`). No *x64 Native Tools Command Prompt*:

```
git clone -b grf-direct https://github.com/eofim/zrenderer.git
cd zrenderer
git submodule update --init
dub build --compiler=ldc2 --build=release :server
dub build --compiler=ldc2 --build=release :dataexport
```

Deixe a pasta `client` da etapa 1 dentro do zrenderer. Ela também pode ser um atalho de pasta:
`mklink /J client F:\zrenderer\client`.

| Para | Execute |
|------|---------|
| Ligar o servidor | `scripts\iniciar-servidor.bat` |
| Gerar os JSON | `scripts\exportar-dados.bat` |

### Configuração
Fica no `zrenderer.client.conf`, com caminhos relativos à pasta do projeto. Reinicie o servidor depois de mudar.

| Opção | Uso |
|-------|-----|
| `grf` | GRFs separados por vírgula, na ordem do `DATA.INI`. O primeiro tem prioridade |
| `systempath` | Pasta `System` do client |
| `hosts` | `127.0.0.1` aceita só a própria máquina. Use `0.0.0.0` se quem acessa está em outra máquina ou em um container |
| `port` | Porta do servidor, `11011` por padrão |
| `outdir` | Onde ficam as imagens prontas e os JSON |
| `returnExistingFiles` | Reaproveita imagens que já foram desenhadas |

Com `hosts=0.0.0.0`, libere a porta no firewall só para quem precisa: as rotas de imagem não pedem token.
Se o seu client tem GRFs com outros nomes, mude também a lista no começo do `scripts/instalar-ubuntu.sh`.

Todas as opções estão em [zrenderer.example.conf](zrenderer.example.conf).

### Rotas

| Rota | Retorna |
|------|---------|
| `GET /item/icon/501` | Ícone do item |
| `GET /item/collection/501` | Imagem de collection do item |
| `GET /item/501/zip` | Zip do item: ícone, collection, sprite no chão e a entrada do iteminfo. **Precisa do token com `downloadSprites`** |
| `GET /collection/NOME` | Collection pelo nome do arquivo, sem `.bmp` |
| `GET /skill/icon/AB_JUDEX` | Ícone da habilidade (`aegisName` do `skills.json`) |
| `GET /status/icon/job1.tga` | Ícone do status (`icon` do `statuses.json`) |
| `GET /map/minimap/prontera` | Minimapa do mapa |
| `POST /render` | Desenha personagem ou monstro. **Precisa do token** |
| `GET /npc/grf`, `/monster/grf`, `/hat/grf`, `/robe/grf` | GRF com todos os sprites do tipo. **Precisa do token com `downloadSprites`** |
| `GET /npc/117/zip`, `/monster/1002/zip`, `/hat/5/zip`, `/robe/1/zip` | Zip de um só, com instruções. **Precisa do token com `downloadSprites`** |

As imagens saem em PNG. Quando o client não tem a imagem, a resposta é 404. O `/render` responde 204 quando não há nada
para desenhar.

Um monstro (Poring), sem sombra:
```bash
curl -o poring.png -H 'Content-Type: application/json' \
  -d '{"job": ["1002"], "enableShadow": false}' \
  'http://127.0.0.1:11011/render?downloadimage&accesstoken=TOKEN'
```

Um personagem com chapéu, capa e efeito de visual:
```bash
curl -o personagem.png -H 'Content-Type: application/json' \
  -d '{"job": ["4060"], "gender": 1, "head": 5, "headgear": [18], "garment": 3, "hateffect": [174], "action": 7, "frame": 0}' \
  'http://127.0.0.1:11011/render?downloadimage&accesstoken=TOKEN'
```

Sem `frame`, a imagem é um PNG animado, que com efeitos pode passar de 3 MB. Sem `downloadimage`, a resposta traz o caminho do arquivo em vez da imagem.
Os campos têm os mesmos nomes das [opções da linha de comando](#cli).

No site do Kafraverse, o endereço vai no `.env`:
```
RENDER_API_URL="http://127.0.0.1:11011/render?downloadimage&accesstoken=TOKEN"
```

### Baixar NPCs, monstros, chapéus e capas
| Tipo | ID | Tabelas dentro do GRF |
|------|----|-----------------------|
| `npc`, `monster` | O do `npcidentity.lub` | `npcidentity`, `jobidentity`, `jobname`, `shadowtable` |
| `hat` | O do `accessoryid.lub` (`ClassNum` do iteminfo) | `accessoryid`, `accname` |
| `robe` | O do `spriterobeid.lub` (`ClassNum` do iteminfo) | `spriterobeid`, `spriterobename` |

Só entra o que tem sprite no client. Modelos 3D ficam de fora. Chapéus e capas levam também o ícone, a collection e o
sprite no chão dos itens que usam aquele visual, e o zip traz as entradas prontas do iteminfo. O GRF não tem o iteminfo,
que fica na pasta `System`. O iteminfo não diz se um item é chapéu ou capa: isso vem da descrição (`Equipa em: Topo`) e,
sem ela, da faixa oficial de IDs.

* **Todos:** `http://127.0.0.1:11011/monster/grf?accesstoken=TOKEN`. Coloque o arquivo na pasta do client e no topo do
  `DATA.INI`. As tabelas vão inteiras e **substituem as do client que o receber**. Em um client diferente do seu, prefira
  o zip. O arquivo é gerado no primeiro pedido depois de iniciar o servidor e fica na pasta `outdir`.
* **Um só:** `http://127.0.0.1:11011/monster/1002/zip?accesstoken=TOKEN`. Traz a pasta `data`, as linhas de cada `.lub` e
  um `LEIA-ME.txt` com o passo a passo. As pastas têm nomes como `¸ó½ºÅÍ` porque é assim que o jogo as procura em um
  Windows que não é coreano.

O token de administrador já pode baixar. Para liberar outro, pare o servidor e acrescente `,downloadSprites` no fim da
linha do token no `accesstokens.conf`. Quem tem essa permissão baixa tudo, inclusive o que é exclusivo do seu servidor.

Os sons de NPCs e monstros só vão junto se o client do servidor os tiver. Se você usa GRFs reduzidos, gere de novo com o
`grf-slim.py`.

### Exportar os textos para JSON
Gera habilidades, itens, status, classes, missões, mapas e outros em `output/json`. No Ubuntu, a partir da pasta do
projeto:

```bash
bin/zrenderer-dataexport --config=zrenderer.client.conf
```

O conteúdo de cada arquivo está em [Exporting texts as JSON](#exporting-texts-as-json). Os valores são os que o client
mostra, e o servidor do jogo pode usar outros. `packages.json` e `enchants.json` trazem chances: confira antes de publicar.

### Atualizar
**Quando o client mudar**
1. Rode o `grf-slim.py` de novo, como na etapa 1. No Windows, feche o servidor antes.
2. Envie a pasta `client` para o Ubuntu, como na etapa 2.
3. No Ubuntu, apague as imagens antigas, reinicie e gere os JSON de novo:
   ```bash
   cd ~/zrenderer
   sudo systemctl stop zrenderer
   rm -rf output
   sudo systemctl start zrenderer
   bin/zrenderer-dataexport --config=zrenderer.client.conf
   ```

**Quando o código mudar**
```bash
cd ~/zrenderer
git pull && ./scripts/instalar-ubuntu.sh
```

### Saber o que cada servidor ganhou
O `scripts/novidades.py` lê o client de vários servidores, compara com a leitura anterior e grava em um banco SQLite o
que existe em cada um e quando apareceu. O site do Mundo Ragnarok lê esse banco.

1. Copie o `servidores.example.json` para `servidores.json` e ajuste as pastas. O nome e a descrição de cada item vêm do
   primeiro servidor da lista que o tem.
2. Troque os GRFs e a pasta `System` do servidor que atualizou e rode:
   ```
   python scripts/novidades.py servidores.json --render
   ```
3. Feche o zrenderer antes do passo 2 e abra de novo depois. No Windows, a pasta gerada já traz o programa: use o `ligar.bat`.

**kRO e jRO sem atualizar o client.** Com `"patches": "kro"` (ou `"jro"`) no servidor e `"ropatch"` apontando para a pasta
`Lib` do RoPatchDownloader, o mesmo comando baixa os patches posteriores ao `Patch.inf`, abre os `.gsf` cifrados e os põe na
frente do client, que continua intacto. Os arquivos que o patcher oficial deixou cifrados dentro do `data.grf` também são
abertos. Tudo fica em `patches`, dentro da `saida`. Só funciona no Windows, e a VPS recebe os GRFs já abertos. Se a Gravity
trocar a cifra, o script para sem gravar nada no banco: atualize as DLLs da pasta `Lib`. Teste: `python scripts/patches_test.py`.

A pasta de `saida` fica completa e leve: um arquivo igual entra uma vez só, mesmo com outro nome ou em outro servidor. Só vão os
arquivos que o zrenderer usa (sprites, ícones, minimapas, tabelas e sons dos sprites). Músicas ficam de fora, e os mapas 3D vão em um GRF separado.

**Mapas 3D.** `python scripts/mapas.py servidores.json` junta em `mapas/mapas.grf`, dentro da `saida`, os mapas de todos os
servidores com tudo que eles usam. Leva uns 10 minutos e dá de 3 a 4 GB. Com nomes no fim (`... servidores.json prontera`), gera só esses em
`teste.grf`. Se o client guarda os mapas em um GRF antigo (0x10x), ponha o nome dele em `"mapas"`, no servidor. Com
`mapsgrf=mapas/mapas.grf` no `[server]` da configuração, `/map/SERVIDOR/MAPA/zip` entrega os arquivos de um mapa. O GRF dos mapas não entra
na lista `grf`. Feche o zrenderer antes de refazer. Teste: `python scripts/mapas_test.py`.

**Letreiro e música dos mapas.** `python scripts/entrada.py servidores.json` grava no banco do site o letreiro que o jogo mostra na
entrada de cada mapa, o tamanho e a música, e põe os `.mp3` na pasta `bgm` da `saida`, para copiar para `midia/bgm` do site. Rode depois do
`mapas.py`. O `novidades.py` já faz isso quando um client muda. Teste: `python scripts/entrada_test.py`.

Em `textos` ficam os nomes em outros idiomas (`en`, `es`): o iteminfo e o mapinfo da mesma pasta, dentro da `System`. Sem
`iteminfo`, vale o do próprio servidor.

`idade_dos_mapas` diz em que servidores o `mapnametable.txt` segue a ordem de lançamento e onde ficam os mais novos
(`inicio` ou `fim`). O primeiro da lista tem prioridade. Com `desde`, vale só a parte da tabela a partir desse mapa.

Se os nomes de um servidor saírem trocados, diga a `codificacao` dele: `cp932` (japonês), `cp950` (chinês tradicional), `gb18030` (chinês simplificado) ou
`cp949` (coreano).

O que existe em qualquer servidor entra no banco. Quando o ID só está na tabela de um e o sprite só no GRF de outro,
o asset fica no servidor que tem o sprite.

Se o mesmo ID tem outro sprite em outro servidor, cada um vira um asset, como `3297` e `3297@iro_atroce`. O zrenderer os
desenha com as tabelas do `client/variantes.grf`, que precisa ser o último da lista `grf`. O script o refaz quando um client
muda: depois disso, reinicie o servidor.

Se nenhum client mudou, nada é lido. A primeira leitura de um servidor é o ponto de partida e não gera novidades. Se um
tipo perder mais de 20% dos IDs, nada é gravado, porque o client deve estar incompleto. Use `visuais_pelo_iteminfo`
quando as tabelas de IDs do GRF estiverem cifradas, como no kRO. Teste: `python scripts/novidades_test.py`.

### Um zrenderer com duas chaves
Com `"pessoal": "F:/Ragnarok 2026"` no `servidores.json`, o `--render` também prepara o seu client: os GRFs do `DATA.INI`,
a pasta `System` e os arquivos soltos da pasta `data`, que vencem os GRFs. O client é apenas lido. O que for idêntico ao
arquivo oficial não é copiado de novo.

O `zrenderer.oficiais.conf` liga tudo junto, na porta `11011`. A chave escolhe os arquivos:

| Chave em `accesstokens.conf` | O que ela vê |
|------------------------------|--------------|
| `Arquivos oficiais` | Só os servidores oficiais |
| `Arquivos pessoais e oficiais` (`personalFiles`) | Os seus arquivos primeiro, e os oficiais no que faltar |
| Sem chave (ícones e minimapas) | Só os oficiais. Para os seus, mande a chave também nessas rotas |

Os arquivos pessoais ficam em um processo separado, com tabelas e imagens prontas próprias (`output-pessoal`). Nem a chave
de administrador os recebe. Esse processo usa a porta `11010`, só na própria máquina: nela, os ícones sem chave saem com os
seus arquivos, como no zrenderer antigo.

### Levar para a VPS
1. No Windows, depois do `--render`, junte tudo em um arquivo. Os tokens não vão junto:
   ```
   python scripts/pacote-vps.py servidores.json
   scp F:\zrenderer\zrenderer-oficiais.tar usuario@IP_DO_SERVIDOR:~/
   ```
2. No Ubuntu:
   ```bash
   sudo systemctl disable --now zrenderer   # só se o antigo estiver instalado: ele usa a mesma porta 11011
   tar xf zrenderer-oficiais.tar && cd zrenderer-oficiais
   ./scripts/instalar-ubuntu.sh zrenderer.oficiais.conf
   ```
3. As chaves ficam em `accesstokens.conf`, criado na primeira vez.

O serviço se chama `zrenderer-oficiais`. Para atualizar, repita os passos: as chaves continuam as mesmas. Antes de ligar de
novo, apague as imagens antigas com `rm -rf output-oficiais output-pessoal`.

### Problemas comuns

| Problema | O que fazer |
|----------|-------------|
| `Falta o arquivo .../client/...` na instalação | A pasta `client` não foi enviada ou está em outro lugar. Ela fica dentro do zrenderer |
| O site em container não acessa o zrenderer | `127.0.0.1` dentro do container é o próprio container. Use `hosts=0.0.0.0` e o IP do servidor na URL |
| O servidor não liga | Veja `journalctl -u zrenderer -n 50`. Se a porta estiver em uso, há outro zrenderer rodando |
| Imagem antiga depois de atualizar | Apague a pasta `output` e reinicie |
| 404 em um ícone | O item não está nos arquivos da pasta `System`, ou a imagem não está nos GRFs |
| O `/render` recusa o acesso | Confira o token em `accesstokens.conf` |
| `A saída (...) fica dentro do client` no `grf-slim.py` | A pasta de saída aponta para o jogo. Escolha outra |

### Pastas do projeto

| Pasta | Conteúdo |
|-------|----------|
| `client` | GRFs reduzidos e `System`. Não vai para o Git |
| `output` | Imagens prontas e JSON. Não vai para o Git |
| `bin` | Programas compilados. Não vai para o Git |
| `scripts` | Instalador, redução de GRFs e atalhos do Windows |
| `source` | Código principal |
| `server`, `cli`, `dataexport`, `hateffecttool`, `configgenerator` | Um programa em cada pasta |
| `resolver_data` | Nomes de classes e efeitos usados para achar os sprites. O servidor precisa dela |
| `LuaD` | Biblioteca que lê os arquivos Lua |

Testes: `python scripts/grf_slim_test.py`, `python scripts/novidades_test.py`, `python scripts/pessoal_test.py`, `python scripts/patches_test.py`, `python scripts/mapas_test.py`, `python scripts/entrada_test.py`, `dub test --compiler=ldc2 :cli`, `:server` e `:dataexport`.

---

## Reference (English)

Tool to render sprites from the game Ragnarok Online. This tool is available as either a webservice or as a CLI tool.

##### Table of contents
* [Required Resources](#required-resources)
* [Usage](#usage)
  * [CLI](#cli)
    * [Example](#example)
  * [Server](#server)
    * [Item icons and collection images](#item-icons-and-collection-images)
    * [Smaller GRFs for the server](#smaller-grfs-for-the-server)
* [Exporting texts as JSON](#exporting-texts-as-json)
* [Stylist](#stylist-cores-livres-do-kaframods)
* [Hat effects](#hat-effects)
* [Docker/Podman](#dockerpodman)
* [Dependencies when building](#dependencies-when-building)
  * [Linux](#linux)
  * [Windows](#windows)
* [Building](#building)
  * [CLI](#cli-1)
  * [Server](#server-1)
  * [Extra step for Windows](#extra-step-for-windows)

## Required Resources
Please see [RESOURCES.md](https://github.com/zhad3/zrenderer/blob/main/RESOURCES.md).

## Usage
### CLI
`./zrenderer -h`
```
A tool to render sprites from Ragnarok Online
-c                --config Specific config file to use instead of the default. Default: zrenderer.conf
-o                --outdir Output directory where all rendered sprites will be saved to. Default: output
            --resourcepath Path to the resource directory. All resources are tried to be found within this directory. Default: 
                     --grf GRF files to read resources from. Can contain multiple comma separated values, the first one has the highest priority. Files in the resource directory are preferred over the GRFs. Default: 
-j                   --job Job id(s) which should be rendered. Can contain multiple comma separated values. Default: 
-g                --gender Gender of the player character. Possible values are: 'male' (1) or 'female' (0). Default: male
                    --head Head id which should be used when drawing a player. Default: 1
                  --outfit The alternative outfit for player characters. Not all characters have alternative outfits. In these cases the default character will be rendered instead. Value of 0 means no outfit. Default: 0
                --headgear Headgears which should be attached to the players head. Can contain up to 3 comma separated values. Default: 
                 --garment Garment which should be attached to the players body. Default: 0
                  --weapon Weapon which should be attached to the players body. Default: 0
                  --shield Shield which should be attached to the players body. Default: 0
               --hateffect Hat effects which should be drawn. Can contain up to 8 comma separated values. The values are the hat effect ids of the client (HatEFID in hateffectinfo), which are the same as rAthena's HAT_EF_* constants. Default: 
-a                --action Action of the job which should be drawn. Default: 0
-f                 --frame Frame of the action which should be drawn. Set to -1 to draw all frames. Default: -1
             --bodyPalette Palette for the body sprite. Set to -1 to use the standard palette. Default: -1
             --headPalette Palette for the head sprite. Set to -1 to use the standard palette. Default: -1
                 --stylist Free colors of the KafraMods Stylist: the 185 bytes of char_stylist.data in hexadecimal. Applied on top of the palettes above. Clothing colors only appear on the body sprite they were made for. Default: 
                 --headdir Direction in which the head should turn. This is only applied to player sprites and only to the stand and sit action. Possible values are: straight, left, right or all. If 'all' is set then this direction system is ignored and all frames are interpreted like any other one. Default: all
            --madogearType The alternative madogear sprite for player characters. Only applicable to madogear jobs. Possible values are 'robot' (0) and 'suit' (2). Default: robot
            --enableShadow Draw shadow underneath the sprite. Default: true
            --singleframes Generate single frames of an animation. Default: false
   --enableUniqueFilenames If enabled the output filenames will be the checksum of input parameters. This will ensure that each request creates a filename that is unique to the input parameters and no overlapping for the same job occurs. Default: false
     --returnExistingFiles Whether to return already existing sprites (true) or always re-render it (false). You should only use this option in conjuction with 'enableUniqueFilenames=true'. Default: false
                  --canvas Sets a canvas onto which the sprite should be rendered. The canvas requires two options: its size and an origin point inside the canvas where the sprite should be placed. The format is as following: <width>x<height>±<x>±<y>. An origin point of +0+0 is equal to the top left corner. Example: 200x250+100+125. This would create a canvas and place the sprite in the center. Default: 
            --outputFormat Defines the output format. Possible values are 'png' (0) or 'zip' (1). If zip is chosen the zip will contain png files. Default: png
                --loglevel Log level. Defines the minimum level at which logs will be shown. Possible values are: all, trace, info, warning, error, critical, fatal or off. Default: info
                   --hosts Hostnames of the server. Can contain multiple comma separated values. Default: localhost
                    --port Port of the server. Default: 11011
                 --logfile Log file to write to. E.g. /var/log/zrenderer.log. Leaving it empty will log to stdout. Default: 
              --systempath Path to the System folder of the client. Its Iteminfo is used to find the icon and collection image of an item id. Default: System
               --tokenfile Access tokens file. File in which access tokens will be stored in. If the file does not exist it will be generated. Default: accesstokens.conf
              --enableCORS Setting this to true will add CORS headers to all responses as well as adding an additional OPTIONS route that returns the CORS headers. Default: false
         --allowCORSOrigin Comma separated list of origins that are allowed access through CORS. Set this to a single '*' to allow access from any origin. Example: https://example.com. Default: 
               --enableSSL Whether to use TLS/SSL to secure the connection. You will also need to set the certificate and private key when enabling this setting. We recommend not enabling this feature but instead use a reverse proxy that handles HTTPS for you. Default: false
    --certificateChainFile Path to the certificate chain file used by TLS/SSL. Default: 
          --privateKeyFile Path to the private key file used by TLS/SSL. Default: 
-h                  --help This help information.
```
Options _hosts_, _port_, _logfile_, _systempath_ and _tokenfile_ are ignored for the CLI tool.
### Example
If not otherwise specified the requested sprites will be renderered as an APNG animation of the first action (0, Stand).

**Render monster with id 1001 (Scorpion) with action 0 (Stand, default)**  
`./zrenderer --job=1001`  
Result: ![Scorpion](examples/1001_0.png)

**Render frame 10 of the monster with id 1870 (Necromancer) of action 16 (Attack)**  
`./zrenderer --job=1870 --action=16 --frame=10`  
Result: ![Necromancer](examples/1870_16_10.png)

**Render character with id 4012 (Sniper), action 17 (Sit) while looking to the left (indicated by frame 2)**  
`./zrenderer --job=4012 --action=17 --frame=2`  
Result: ![Sniper](examples/4012_17_2.png)

**Render character with id 1 (Swordman), action 32 (Ready) with headgears 4 (Flower), 125 (Blush), garment 1 (Wings), weapon 1 (Sword), head 4 and gender female.**  
`./zrenderer --job=1 --headgear=4,125 --garment=1 --weapon=2 --head=4 --gender=female --action=32`  
Result: ![Swordman](examples/1_32.png)

**Render character with id 0 (Novice), action 93 (Attack) with garment 1 (Wings), weapon 1 (Sword), head 15, gender male**  
**and place the sprite in a canvas of size 200x200px at x=75 and y=175.**  
`./zrenderer --job=0 --head=15 --bodyPalette=1 --weapon=2 --garment=1 --gender=male --action=93 --canvas=200x200+75+175`  
Result:

| Image border |
| --- |
| ![Novice](examples/0_93.png) |

**Render only the head of a player: Action 7 (Stand) with head 18, headgear 311 (Baby Chick), palette 3, gender female and look straight.**  
`./zrenderer --job=none --action=7 --head=18 --headgear=311 --headPalette=3 --gender=female`  
Result: ![Head](examples/none_7.png)


If you're wondering how these IDs get mapped to the actual sprites take a look at [RESOLVER.md](RESOLVER.md).
## Server
`./zrenderer-server -h`
```
Same as CLI
```
The server will listen on the _hosts_, bind to _port_, write its logs to _logfile_ and read the access tokens from the _tokenfile_.

When running the server for the first time and no access token file has been specified the server will automatically generate one
and print the token to the console. You will need that token to make requests to the server.

You can find the openApi specifications here: [OpenAPI specifications](https://github.com/zhad3/zrenderer/tree/main/server/api-spec).

And documentation here: https://github.com/zhad3/zrenderer/tree/main/server/api-doc.  
The html can be viewed directly here: https://z0q.neocities.org/ragnarok-online-tools/zrenderer/api/

### Item icons and collection images
Copy the `System` folder of the client next to the server, or set _systempath_ to it. The Iteminfo is run like the client
does (including files it loads and compiled files) and read once at startup. The images come from _resourcepath_ or _grf_.

| Route | Returns |
|-------|---------|
| `GET /item/icon/501` | Inventory icon of the item as PNG |
| `GET /item/collection/501` | Collection image of the item as PNG |
| `GET /item/501/zip` | Zip with the icon, collection image, drop sprite and Iteminfo entry of the item. Requires a token with the `downloadSprites` capability |
| `GET /collection/name` | Collection image by file name (without `.bmp`) as PNG |
| `GET /skill/icon/AB_JUDEX` | Skill icon by the name of the skill as PNG |
| `GET /map/minimap/prontera` | Minimap by the name of the map as PNG |
| `GET /status/icon/job1.tga` | Status icon by file name (`icon` in `statuses.json`) as PNG |

These routes do not require an access token.

### Sprite downloads
| Route | Returns |
|-------|---------|
| `GET /npc/grf`, `/monster/grf`, `/hat/grf`, `/robe/grf` | GRF with all sprites of that kind and their client tables. NPCs and monsters include their sounds, hats and robes the icon, collection image and drop sprite of their items |
| `GET /npc/117/zip`, `/monster/1002/zip`, `/hat/5/zip`, `/robe/1/zip` | Zip with the files of one id, the lines for the tables and instructions (Portuguese) |

These require an admin token or a token with the `downloadSprites` capability. Folders in the zip are named like a
non-Korean Windows shows them (`¸ó½ºÅÍ`), which is where the game looks for them.

### Smaller GRFs for the server
`python scripts/grf-slim.py "F:\Ragnarok 2026" D:\out` (Python 3, no packages) reads the GRFs listed in the `DATA.INI` of the client
and writes `D:\out\client` with only the files used by zrenderer, storing identical files once, and the scripts of the
`System` folder. Copy `client` next to the server and restart it. Run it again after updating the client.
The client itself is only read, and the smaller GRFs do not work for the game.

## Exporting texts as JSON
`./zrenderer-dataexport --config=zrenderer.conf` (`dub build --compiler=ldc2 --build=release :dataexport`) writes the texts
and tables of the client to `output/json`. Run it again after updating the client. Every file is an object with the id as key.

| File | Content |
|------|---------|
| `skills.json` | Name, description, costs, range, requirements and cast times (milliseconds per level) |
| `jobs.json` | Name, parent job (id) and skill tree (position and skill id) |
| `statuses.json` | Description and icon of buffs and debuffs |
| `items.json` | Name, description, slots, view id and texture name |
| `random-options.json`, `titles.json` | Names |
| `enchants.json`, `reforms.json`, `lapine-mix.json`, `lapine-upgrade.json`, `packages.json` | Tables as they are in the client |
| `item-names.json` | Item id by the item name used in the tables above |
| `achievements.json`, `quests.json`, `maps.json` | Tables of the `System` folder as they are in the client |

Texts contain the color codes of the client (`^777777`). The values are those shown by the client, the server can use others.

## Stylist (cores livres do KafraMods)
`--stylist` (CLI/config) ou `"stylist": "..."` (servidor) recebe as cores que o servidor Kafraverse guarda em
`char_stylist`, em hexadecimal:

```sql
SELECT HEX(data) FROM char_stylist WHERE char_id = <id>;
```

* Cabelo e pele valem para qualquer corpo. As cores da roupa só aparecem no sprite em que foram feitas (a pé,
  montaria ou outra roupa): envie em `job`/`outfit` o visual que o personagem usa (`char.body`), não só a classe.
* As cores entram por cima de `bodyPalette` e `headPalette`. No jogo, cor 0 é a paleta do próprio sprite: envie `-1`.
* Um valor inválido responde 400. As áreas da roupa são calculadas com os mesmos `.pal` do client (o `grf-slim.py` já
  os mantém).
* O cálculo é uma cópia do plugin ([source/stylist.d](source/stylist.d)). Se o `StylistColors.h` ou o `Infer` do
  `Stylist.cpp` mudar no rodecomp-plugins, mude aqui também.

## Hat effects
Hat effects (e.g. _Costume Spotlight_) are drawn when their ids are passed with `--hateffect` (CLI/config) or
`"hateffect": [...]` (server). The client does not know which headgear has which effect, the server sends it
(rAthena: `hateffect HAT_EF_*,true;` in the item script). Look up the effect of an item in your item database and pass
its `HAT_EF_*` value, which is the same as the client's `HatEFID`.

**Render character with id 4001 (High Novice) with the hat effect 174 (HAT_EF_C_Spot_Light, Costume Spotlight)**  
`./zrenderer --job=4001 --hateffect=174`

How hat effects are resolved:
* `data/luafiles514/lua files/hateffectinfo/hateffectinfo.lub` defines every hat effect. Most of them reference a
  `.str` animation in `data/texture/effect/` (`resourceFileName`) which is rendered directly, including its position
  (`hatEffectPos`, `hatEffectPosX`) and whether it is drawn behind the character (`isRenderBeforeCharacter`).
* The remaining ones only reference an effect id (`hatEffectID`) of the client's internal effect table, which is
  compiled into the client executable. These are mapped in [resolver_data/hat_effect_table.lua](resolver_data/hat_effect_table.lua).
  The table ships with the entries that are known and can be extended with your own entries (`STR` or `SPR` files
  including the sprite `action`, a `SCALE` of the character or a `COLOR` that tints the character like the client's
  body colors). The sprite and color entries were taken from the client's effect code. Effects that the client draws
  procedurally (particles, auras made of 3D primitives) are not supported.
* `zrenderer-hateffecttool` lists every hat effect of your resources and whether it can be drawn. For effects without
  a table entry it suggests candidate files based on the effect name:  
  `dub run :hateffecttool -- --resourcepath=<path>` or `./zrenderer-hateffecttool --resourcepath=<path>`

When a hat effect is animated and all frames are requested (`--frame=-1`) the animation is extended so that it covers
at least one full loop of the effect (up to 240 frames). This also applies when the body only has a single frame
(e.g. `--headdir=straight`). Without a canvas the image grows to fit the effect.
When a single frame is requested, the frame of the effect with the most visible layers is used.

Limitations:
* Effects are drawn in 2D like the client's billboards. 3D and procedural client effects (weather, auras,
  color changes) are not supported.
* Str texture coordinates are ignored (the whole texture is used), like roBrowser does.
* The position unit of `hatEffectPos` is 7 pixels (negative values move down, like the client). If effects of your
  client appear shifted, adjust `HatEffectUnitPx` in [source/hateffect.d](source/hateffect.d).

Like the client, effects move up with the rider on mounts (Peco Peco: 3 units, Dragon, Gryphon, Warg, Mado Gear and
costume mounts: 5 units) unless they have `isIgnoreRiding` or `isAttachedHead`. Effects with `isAttachedHead` are
lowered by 3 units for dorams.

## Docker/Podman
You can use the pre-built and published images to run the server. They are built from the original project and do not
include the features added in this fork.

In a terminal run the following command to get up and running:

<details>
<summary>Docker (click to view)</summary>

```
mkdir secrets # The auto-generated accesstokens will be stored here

docker run -d --name zrenderer \
  -v ./zrenderer.docker.conf:/zren/zrenderer.conf \
  -v ./output:/zren/output \
  -v ./my-resources:/zren/resources \
  -v ./secrets:/zren/secrets \
  -p 11011:11011 \
  --user root \
  zhade/zrenderer:latest
```
</details>
<details>
<summary>Podman (click to view)</summary>

```
mkdir secrets # The auto-generated accesstokens will be stored here

podman run -d --name zrenderer \
  -v ./zrenderer.docker.conf:/zren/zrenderer.conf:z \
  -v ./output:/zren/output:z \
  -v ./my-resources:/zren/resources:z \
  -v ./secrets:/zren/secrets:z \
  -p 11011:11011 \
  --userns keepid:uid=5000,gid=5000 \
  zhade/zrenderer:latest
```
</details>

You will need to provide three directory/files:
- A configuration file (see the example `zrenderer.docker.conf`)
- The output directory where the server will store the images
- The resource directory where all the assets from Ragnarok Online reside in

## Dependencies when building
When building for the first time libpng and lua5.1 will be compiled which require a c-compiler.

## Linux
`gcc`, `binutils`, `autoconf`, `libtool`, `zlib`, `openssl`.

When available choose the dev versions of the packages.

#### OpenSSL 3.x.x
If you are using `openssl version 1.x.x` and receive errors try to downgrade `vibe-d`.

Modify `/server/dub.json`
and downgrade the version to 0.9.3:
```diff
"dependencies": {
    "zconfig": "~>1.0",
    "libpng-apng": "~>1.0",
    "luad": {"path": "../LuaD/"},
    "zencoding:windows949": "~>1.0",
-   "vibe-d:http": "==0.9.6"
+   "vibe-d:http": "==0.9.3"
},
```
Make sure to delete the existing `dub.selections.json` and try to rebuild.
```
$ rm /server/dub.selections.json
$ dub build :server
```

## Windows
[Build Tools for Visual Studio](https://visualstudio.microsoft.com/downloads/#build-tools-for-visual-studio-2019)

## Building
First clone the repository:  
Run:  
```
git clone https://github.com/zhad3/zrenderer.git
cd zrenderer
git submodule update --init
```

Then you can build the CLI and the Server using `dub`.

The automatic releases are build using LDC2. DMD seems to have issues linking (at least on Windows).  
You can download LDC2 binaries on their Github: https://github.com/ldc-developers/ldc/releases

### CLI
Run `dub build --compiler=ldc2 :cli`.  
Release build:  
Run `dub build --compiler=ldc2 --build=release :cli`.  
### Server
Run `dub build --compiler=ldc2 :server`.  
Release build:  
Run `dub build --compiler=ldc2 --build=release :server`.

To add outlines to the sprites boxes for debugging purposes add `--debug=outline` to the build command:  
`dub build --compiler=ldc2 --debug=outline :cli`

Example output:  
![Clown](examples/4075_0.png)

### Extra step for Windows:
The above commands must be executed in the [Visual Studio Developer Command Prompt](https://docs.microsoft.com/en-us/visualstudio/ide/reference/command-prompt-powershell)
which will be available when installing the Build Tools for Visual Studio (see above).

Depending on your system the command prompt will be available for x86 and x64. Whichever you choose will build zrenderer for the same architecture.

---
All Ragnarok Online related media and content are copyrighted © by Gravity Co., Ltd & Lee Myoungjin(studio DTDS) and have all rights reserved.

