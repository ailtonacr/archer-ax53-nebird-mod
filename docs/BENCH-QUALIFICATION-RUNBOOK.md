# AX53 — Runbook de Qualificação em Bancada, Recovery e Entrega Final

## Decisão vigente — fases do Build6 (06/12/2026)

Operador aprovou separar geração do candidato, instalação em bancada e produção. Esta decisão substitui exclusivamente a exigência histórica de fechar todos os A/B antes de gerar a imagem. Nenhum critério físico foi dispensado ou declarado aprovado.

- `python3 scripts/check-build-gate.py CHECKLIST.md --phase build`: exige implementação, timeout qualificado, evidência de software e documentação. O preparador congela A28/B06 durante C01; a receita de firmware executa test-md5-fix e test-firmware e valida insumos. A07/A10–A13/A15/A17/B04 permanecem em aberto para qualificação.
- `--phase install`: exige A28/B06, C01/C02 e B03 (recuperação independente), mais autorização específica e bancada isolada. Candidato desarmado por padrão. Nunca instalar automaticamente.
- `--phase production`: exige todos os A–D concluídos com evidência, inclusive B04 e D07.
- Não executar o roteiro staged OpenWrt como está: `uci import` sem merge pode substituir configuração; exigir aplicação aditiva validada, backup e rollback; usar contexto de bancada separado de hash de imagem final quando necessário. A17 permanece aberto. Não tocar a rede ativa.
- A14 já comprovado em ARMv7 real (recibo verificado). Nenhum firmware instalado ou produzido por esta alteração documental.


Atualizado: 2026-12-06. Branch: `feat/managed-switch-router-on-a-stick` (`HEAD` de referência de código: `d44d304`).

Este runbook consolida o fechamento operacional dos **15 gates A/B abertos** (`A07, A10–A15, A17, A28, B01–B06`), o procedimento autorizado para a dependência `timeout` ARM (`A14`), o perfil candidato final de rede (`A18`), o plano de recovery independente (`B03`), o agrupamento de testes em bancada (`B04`), o congelamento/build (`C01–C02`) e a homologação pós-build (`D01–D07`).

---

## 1. Classificação dos 15 gates A/B abertos

| Categoria | Itens | O que falta exatamente |
| --- | --- | --- |
| Executável offline agora | **0** | Nenhuma pendência de código ou teste offline restante (`make test` RC0 em `ax53-recovery-toolchain:562548a`, log `ax53-final-sw-validation.l3Q6IV/test.log`). |
| Dependência externa bloqueada | `A14` | Binário ELF ARMv7 estático oficial do GNU `timeout` (coreutils 9.1, SHA256 da fonte `61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423`), relatório `armv7l` e recibo JSON. `arm-linux-gnueabi-gcc` e `qemu-arm` estão ausentes no host e na toolchain Docker; cross-build prévio foi bloqueado e não deve ser contornado. |
| Confirmação do operador | `A18` | Reservas WAN/pool e DNS confirmados pelo operador; WAN primária observada .21 via DHCP; colisões verificadas por saídas do operador, sem conflito observado (A18 concluído). Perfil já validado offline sem conflito via `gf_l3_load` e `gf_control_load`. |
| Validação ARM / emulação | `A13`, `A15`, `A28` | Contratos `vconfig`/`arping`/`timeout` e HMAC/peer no ARM (`A13`/`A15`); anexar recibo ARM validado e `coreutils-9.1.tar.xz` ao `prepare-final-build.py` (`A28`). |
| Validação física em bancada | `A07`, `A10`–`A12`, `A17`, `B03`, `B04` | Estação de recovery independente (`B03`), bancada pré-build (`B04`), mapa Linux e `accept-frame`, invariância de VIDs omitidos, isolamento VLAN1, inventário de escritores binários/descendentes, provas independentes pré-build; runtime integrado da imagem em D01–D06. |
| Fechamento e documentação | `B01`, `B02`, `B05` | Consolidação das provas pré-build restantes; não confundir com os critérios on-target transferidos. |
| Dependência de outra etapa | `B06`, (`C01`–`C02`, `D01`–`D07`) | `B06` (`check-build-gate.py`) libera `C01`/`C02` somente após todos os A/B serem `Concluído`; `D01`–`D07` exigem a imagem final gerada em `C01`–`C02`. |

---

## 2. Dependência circular — histórico e reorganização aprovada

Quatro critérios originalmente na seção **A** exigiam explicitamente executar a imagem modificada instalada no roteador AX53:
- **A21**: cold boot real com política `software-only` (incluindo guarda em `etc/rc.d/S90nf-shortcut`) e rollback ao boot stock;
- **A24**: cold boot real com recuperação pós-reset do ASIC (`restore-fallback-boot --confirmed-local-lab`);
- **A25**: daemon `switch_led` real rodando sob o shim `led-shim/ledcli` com LED WAN físico;
- **A26**: integração real da UI SPA/Lua/CSRF com o `uhttpd` stock.

Além desses quatro, as verificações **integradas de runtime** dos novos scripts do failover (`A16`, `A19`, `A20`, `A22`, `A23`) só podem rodar de forma definitiva após os artefatos da imagem estarem presentes no roteador (`D01`–`D06`), enquanto em `B04` (pré-build) só é seguro validar componentes isolados e binários/interfaces stock sem alterar o trunk ativo. Em contraste, `A28` → `B06` → `C01` é sequencial e não circular.

Como a regra atual do [CHECKLIST.md](../CHECKLIST.md) (imposta por [check-build-gate.py](../scripts/check-build-gate.py)) proíbe gerar qualquer firmware (`C01`) enquanto existir qualquer item **A** ou **B** em `Pendente` ou `Parcial`, criava-se um bloqueio circular real para `A21`, `A24`, `A25` e `A26`.

### Correção aprovada e aplicada no CHECKLIST.md (06/12/2026)

| Item | Escopo que permanece em A (pré-build) | Critério *on-target* movido para D (pós-build) |
| --- | --- | --- |
| `A21` | Política `software-only`, rollback stock, guards em `boot`/`qca-nss-ecm`/`shortcut-fe`/`S90nf-shortcut`/`lib/wifi/*`, detecção de `nf_sc`, staging e commission digest (`make test` RC0). | `D05`: boot real com `software-only`, verificação de `/proc/modules` sem ECM/SFE/`nf_sc`/MSCS e retorno ao stock. |
| `A24` | `restore-fallback-boot`, auditoria full, retenção de intent VID1, re-fencing antes de L3 e suíte sintética completa (`make test` RC0). | `D05`: cold boot real, queda de energia e `restore-fallback-boot` em bancada isolada. |
| `A25` | `wan-led-bridge.sh`, `led-shim/ledcli`, TTL 15s, fallback probe, testes de política/cache/ordem/timeout (`make test` RC0). | `D06`: LED físico verde/laranja/delegação stock e cadência real sob `switch_led`. |
| `A26` | SPA/Lua/CAS, recuperação de erro, `init.d` wait-on-stop e testes Lua 5.1/JS (`make test` RC0). | `D01`: integração real com `uhttpd`/CSRF stock e concorrência na UI instalada. |

Essa realocação mantém **inalterado** o bloqueio de produção até `D07` e permite que `B06` (`check-build-gate.py`) libere `C01`/`C02` assim que `A07, A10–A15, A17, A28` e `B01–B05` forem legitimamente concluídos.

---

## 3. Dependência `timeout` ARMv7 (`A14`) e contratos ARM (`A13`/`A15`)

### Estado atual verificado
- Host Ubuntu: `/usr/bin/timeout` é `uutils coreutils 0.10.0` (falha no contrato de kill de grupo em `test-timeout-contract.sh`); `arm-linux-gnueabi-gcc` e `qemu-arm` ausentes.
- Toolchain Docker `ax53-recovery-toolchain:562548a` (`sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7`): GNU `timeout` 9.1 `x86_64` passa `test-timeout-contract.sh` (`RC=0`), mas não possui cross-compiler ARM nem `qemu-arm`.
- Artefatos locais validados para `A28`:
  - `stock.bin`: SHA256 `e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a`
  - `recovery-inputs/ax53_recovery.pub`: SHA256 `ddbf456f710a755ad6f6a52d462557c424b94a8035a9773bd93cb9c8925c2931`
  - `git archive --format=tar 6c6a742e1d6e91a2eb811fe2ff1b3e646da4ae97`: SHA256 `a38a98b2ec72292369baae8da6d07f1372bf4b80beac92fd69a9da5e87bcfc98`

### Procedimento autorizado (em ambiente externo com cross-toolchain ou no AX53 isolado)
1. Obter `coreutils-9.1.tar.xz` com SHA256 exato `61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423` e preparar o binário estático ARMv7:
   ```sh
   bash scripts/prepare-arm-timeout.sh /caminho/coreutils-9.1.tar.xz \
     61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423 9.1 /caminho/arm-timeout-out
   ```
   O script já valida ELF32 ARM EABI5 estático (`validate_elf` em [package-timeout.py](../scripts/package-timeout.py)), extrai `COPYING` e gera `toolchain.log`.
2. Executar no hardware AX53 isolado (ou ambiente ARMv7 autorizado equivalente) e salvar o relatório:
   ```sh
   sh scripts/test-timeout-contract.sh /caminho/timeout.armv7 | tee /caminho/arm-timeout-out/timeout.report
   ```
   Confirmar `machine=armv7l`, `timeout_contract=2`, `timeout_sha256` idêntico ao ELF, preservação de exit code/stdout/stderr, `TERM` (124), `KILL` (137), encerramento de descendentes e ausência de órfãos.
3. Gerar e verificar o recibo JSON:
   ```sh
   python3 scripts/package-timeout.py record \
     --binary /caminho/arm-timeout-out/timeout.armv7 \
     --source /caminho/coreutils-9.1.tar.xz \
     --license /caminho/arm-timeout-out/COPYING \
     --report /caminho/arm-timeout-out/timeout.report \
     --version 9.1 \
     --receipt /caminho/arm-timeout-out/receipt.json
   python3 scripts/package-timeout.py verify \
     --receipt /caminho/arm-timeout-out/receipt.json \
     --binary /caminho/arm-timeout-out/timeout.armv7 \
     --source /caminho/coreutils-9.1.tar.xz \
     --license /caminho/arm-timeout-out/COPYING \
     --report /caminho/arm-timeout-out/timeout.report
   ```
4. Na mesma sessão ARM/bancada, qualificar os contratos restantes de `A13` (`vconfig` add/rem, `arping`, sintaxe de mutação `ip`/`iptables`) e `A15` (handshake GF2 real entre AX53 e OpenWrt).

---

## 4. Perfil candidato final de rede (`A18`) — validado offline

Validado em diretório privado com [control-profile.sh](../mods/020-managed-switch-files/usr/lib/gateway-failover/control-profile.sh) (`gf_control_load`) e [platform-l3.sh](../mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh) (`gf_l3_load`, `gf_l3_profile_print`, `gf_network_context`):
- `CONTROL_IF=eth1.99`, `CONTROL_IP=192.168.250.1`, `PEER_IP=192.168.250.2`, `WAN_NET=192.168.0.0/24`
- `NETWORK_CONTEXT=6decc8138c87c554ac37f801126ff58cf5eb8efb314f3965d7a158093827a6a6`
- Sem conflito com `172.24.0.0/13` (expansão futura), `172.24.0.1` (OpenWrt), `172.24.0.2` (AX53), `172.24.0.200` (Proxmox), `172.24.0.53` (Technitium no Proxmox), `192.168.0.1` (modem) nem `192.168.0.21` (WAN primária observada).
- DNS público independente do Proxmox (`1.1.1.1`, `8.8.8.8`).

**`platform.conf` candidato (não ativar em produção):**
```ini
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
```

**`board.conf` candidato:**
```ini
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
firmware_sha256=<SHA256_SOFT_VERSION_DA_IMAGEM_C01>
```

### Confirmações A18 — estado atualizado
(Nota: `VID 99` + `192.168.250.0/30` já aprovados pelo operador; artefatos prontos em `~/projects/router_turbo/ax53-vlan99-staging-kit/`.)
DECISÃO do operador (2026-12-06): aprovou reorganização A16 e A19–A26 para D01–D06 exclusivamente no escopo on-target dependente da imagem; confirmou reserva/exclusão WAN 192.168.0.250 sem conflito, ausência de estáticos no pool 172.24.0.60–89 e DNS 1.1.1.1/8.8.8.8 sem alias legado. VLAN99 e controle 192.168.250.0/30 já aprovados. WAN primária observada em captura LuCI de 06/12/2026 20:43: eth0 DHCP 192.168.0.21/24 via 192.168.0.1 (lease dinâmico, não IP fixo); colisões no Proxmox/OpenWrt verificadas por captura do operador, sem conflito observado; revalidar antes de ativar. Não implica autorização de implantação.

WAN primária confirmada na captura LuCI (eth0 DHCP 192.168.0.21/24 via 192.168.0.1); ausência de colisões observada no Proxmox/OpenWrt; A18 concluído. Manter configuração candidata sem ativação. [Reorganização aprovada](CHECKLIST-REORG-PROPOSAL.md).

---

## 5. Sequência mínima de intervenções físicas do operador

### Bloco 1 — Recovery independente (`B03`, pré-requisito absoluto)
- **Equipamento:** notebook/estação física **independente do Proxmox** (não usar VM100).
- **Cabo e porta:** cabo Ethernet direto da estação para **LAN2, LAN3 ou LAN4** do AX53 (nunca usar LAN1/trunk nesta etapa).
- **IP da estação:** estático `172.24.0.10/24` (fora do DHCP `.100–.249` e do pool `.60–.89`), sem gateway necessário para acesso local, ou `192.168.0.10/24` se estiver no recovery stock `192.168.0.1`.
- **Artefatos prontos na estação (`~/projects/router_turbo/ax53-recovery-kit/`):**
  - `stock.bin` (`e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a`)
  - `ax53_recovery.pub` (`ddbf456f710a755ad6f6a52d462557c424b94a8035a9773bd93cb9c8925c2931`)
  - `ax53-build2-config-backup.tar.gz` (`74262387e573d2fb9c9ca5850d4f4079d087e55e0c67a8b4a5abe33cfe91ecb7`, `/etc/config` + `/tp_data/managed-switch` + `soft-version`)
  - `RECOVERY-README.txt` + `SHA256SUMS` verificados
  - Copiar do arquivo pessoal do operador o `.bin` do Build 2 em produção para a estação externa (não está neste host).
- **Procedimento:**
  1. Confirmar `ping 172.24.0.2` e acesso `ssh -p 2222 root@172.24.0.2` diretamente da estação externa (desligando ou desconectando o link do Proxmox para provar independência).
  2. Salvar backup somente leitura das configurações atuais (`/etc/config/*`, `/tp_data/*`) na estação externa. **Não alterar MTD, NAND, UBI ou MIBIB.**
  3. Validar procedimento TFTP/Web recovery stock do AX53 (conforme `Runbooks/recuperacao.md` no Obsidian) pronto para restaurar `stock.bin` ou Build 2.
- **Resultado esperado:** SSH, UI e recuperação TFTP comprovadamente acessíveis sem Proxmox/VM100/VM103.
- **Condição de abortar / rollback:** qualquer falha de link em LAN2–4 ou acesso SSH; não tocar trunk LAN1 nem prosseguir ao Bloco 2 até restabelecer acesso direto.

### Bloco 2 — Bancada pré-build (`B04` -> fecha `A07, A10–A15, A17`)
Com o Bloco 1 comprovado, agrupar em uma única janela no AX53 Build 2 (sem novo build):
1. **A07 / A10 / A11 / A12 (somente leitura + testes isolados):**
   - Conferir mapeamento real Linux↔ASIC (portas 0–4, 16, 17), registrador `0x07aa` (`accept-frame`), benchmark real do coletor de 7 VIDs (`1–10 s`), invariância dos VIDs omitidos frente à varredura `4094`, inventário de processos/binários que tocam `/proc/driver/rtl8367s/*` e verificação de locks/setters/isolamento VID1.
2. **A13 / A14 / A15:** rodar `test-timeout-contract.sh` com o binário `timeout.armv7`, `vconfig`/`arping` em interface de teste isolada e troca GF2 real com peer OpenWrt de teste.
3. **A16–A20 / A22 (em ambiente isolado):** verificar lifecycle `eth1.99`, tabela 204, firewall, NAT/DHCP/DNS de contingência, exclusividade de gateway/ARP/IPv6 e deadlines reais do watchdog.
- **Critério de abortar:** perda de controle via estação LAN2–4, loop L2 ou DHCP duplicado na LAN ativa; **rollback:** derrubar interface de teste (`vconfig rem`), restaurar `eth1.1` stock / perfil L2 Build 2 ou reiniciar via recovery do Bloco 1.

### Bloco 3 — Congelamento e build final (`B06, C01, C02`)
Somente após **todos** os itens **A** e **B** no [CHECKLIST.md](../CHECKLIST.md) estarem `Concluído` e `python3 scripts/check-build-gate.py CHECKLIST.md` retornar `RC=0`:
1. Confirmar checkout limpo em `feat/managed-switch-router-on-a-stick` e preparar workspace congelado fora do repo:
   ```sh
   python3 scripts/prepare-final-build.py \
     --repo /home/ailton/projects/router_turbo/archer-ax53-nebird-mod \
     --output /home/ailton/projects/router_turbo/ax53-final-build \
     --stock /home/ailton/projects/router_turbo/archer-ax53-nebird-mod/stock.bin \
     --stock-sha256 e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a \
     --public-key /home/ailton/projects/router_turbo/recovery-inputs/ax53_recovery.pub \
     --timeout-receipt /caminho/arm-timeout-out/receipt.json \
     --timeout-binary /caminho/arm-timeout-out/timeout.armv7 \
     --timeout-source /caminho/coreutils-9.1.tar.xz \
     --timeout-license /caminho/arm-timeout-out/COPYING \
     --timeout-report /caminho/arm-timeout-out/timeout.report \
     --commit "$(git -C /home/ailton/projects/router_turbo/archer-ax53-nebird-mod rev-parse HEAD)" \
     --image sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7 \
     --build-number 6
   ```
2. Executar `sh /home/ailton/projects/router_turbo/ax53-final-build/build-command.sh` (gera `Archer-AX53-Failover-final.bin` com `build-metrics.py` preservando telemetria CPU/RAM/I/O/OOM e `RC=0`).
3. **C02 (verificação independente):** reextrair a imagem gerada (`01-unpack-ubi.sh`), validar manifesto, kernel/driver stock (`qca-ssdk.ko` SHA256 `f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428`), geometria NAND, headers/MD5, failover desarmado por padrão, presença de `/usr/bin/timeout` e `receipt.json`, gravando `verify.log` e SHA256 final.

### Bloco 4 — Homologação pós-build da imagem final (`D01–D07`)
Executar **somente em bancada isolada** com a estação do Bloco 1 conectada em LAN2–4:
1. **D01 (Instalação controlada e SSH pós-flash):** gravar imagem verificada de `C01`/`C02`; confirmar boot, SSH `:2222` por chave, UI `/cgi-bin/luci` (`admin/managed_switch`), `ax53-failover status` desarmado e integridade do baseline. *Abortar/rollback:* se não subir em 3 min, recuperar `stock.bin` ou Build 2 via TFTP (Bloco 1).
2. **D02 (Isolamento real WAN/LAN/controle):** com failover em `lab`, validar tráfego positivo/negativo tagged/untagged, isolamento de VID1, portas LAN2–4, Wi-Fi, canal de controle `eth1.99` sem encaminhamento e repetição após hotplug/reboot.
3. **D03 (Takeover manual):** executar `manual-takeover --confirmed-local-lab`; confirmar fencing antes de assumir `172.24.0.1`, exatamente 1 DHCP/gateway ativo, NAT/DNS (`1.1.1.1`/`8.8.8.8`), ARP/IPv6 e navegação de cliente de teste.
4. **D04 (Failback manual):** validar falha simulada de WAN trial (`rc 42` mantendo contingência) e retorno bem-sucedido (`manual-return`) retirando todos os recursos L3/DHCP do AX53 antes de restaurar primário.
5. **D05 (Falhas, cold boot, offload e reset ASIC):** testar `set-offload-boot-policy software-only`, reboot frio (A21), queda de energia em `NORMAL`/`FAILOVER`/transição interrompida, restart do supervisor, `restore-fallback-boot --confirmed-local-lab` (A24), locks e journal.
6. **D06 (Observação, LED e automático):** modo `observe`, validação de histerese, LED WAN verde/laranja/stock (A25), autorização `authorize-auto --validated-local-lab`, ciclo `auto` + failback seguro.
7. **D07 (Encerramento):** registrar evidências reais, SHA256 final, riscos e rollback no `CHECKLIST.md` e Obsidian; só então autorizar produção.

**Estado histórico imediatamente pós-reorganização:** 16 gates A/B abertos; os nove critérios de runtime integrado foram transferidos para D01–D06 conforme CHECKLIST.md. Nenhuma imagem ou mutação física autorizada por esta decisão. B01/B02/B05/B06 também permanecem abertos.


## Fechamento A18 — 2026-12-06

EVIDÊNCIA (06/12/2026, saídas somente leitura fornecidas pelo operador): AX53 VLANs Linux 2–5/4094, br-lan 172.24.0.2/24; VID99 ausente, ASIC 0/0 conforme captura anterior. Proxmox vmbr0 VLAN-aware 2–4094, nic0 e tap103i2 permitem VID99, net0 tag4094, net1 tag2, net2 sem tag explícita (trunk amplo), endereços/rotas sem sobreposição 192.168.250.0/30. OpenWrt 25.12.6: eth0 192.168.0.21/24 e default via 192.168.0.1, eth2 192.168.10.254/24 (gestão legada), br-lan 172.24.0.1/24 sobre eth1; UCI sem VID99 ou rede de controle configurada, rotas e regras mostradas sem colisão específica. BusyBox ip não suporta -d e emite aviso na base de nomes de tabelas (não comprova corrupção das rotas do kernel); nenhuma alegação de isolamento físico ou inventário completo de interfaces não configuradas. A18 concluído quanto à reserva e ausência de colisão observada; verificar novamente antes de implantar. A17/B04/D02 retêm staging e testes físicos. Preferência técnica ainda não implantada: NIC dedicada net3 com tag99 no Proxmox, eth3 access no OpenWrt após confirmar nome efetivo, sem modificar net0/net1/net2 ou gestão legada; alternativa trunk precisa revisão específica. Nenhuma mudança de rede autorizada por este fechamento.

Gate pré-build agora com 15 abertos: A07, A10–A15, A17, A28, B01–B06. O firmware continua bloqueado; nenhum build ou flash.


## A14 — qualificação ARM concluída (06/12/2026)

06/12/2026: operador compilou GNU timeout 9.1 (fonte SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423) com GCC ARM 15.2.0 após fixes 64e1760/e1c74fd; ELF estático ARMv7-A EABI5, 646 KiB, SHA256 838e749d11245b8623b25ba468dcd95262e63cb86b34a6dce83b98128c551337. Operador executou contrato v2 via SSH em /tmp privado no AX53 real: machine=armv7l, status/output, TERM, KILL, grace e encerramento de descendentes PASS; receipt.json gerado, verificado independentemente com package-timeout.py verify RC0. Artefatos em ~/projects/router_turbo/ax53-arm-timeout-v3/ (timeout.armv7, COPYING, toolchain.log, timeout.report, receipt.json SHA256 a94f2e6bfdae51ab9ed1c53153658f1017d9fdcc7198f474ae725dcaa295c8c0). Sem instalação persistente ou build de firmware. A14 concluído; A13 ainda depende dos contratos de mutação de rede e A28 do contexto final.

Gate atual: 14 abertos (A07, A10–A13, A15, A17, A28, B01–B06). Estado anterior permanece histórico. Reorganização adicional de gates proposta, não aplicada nesta revisão.
