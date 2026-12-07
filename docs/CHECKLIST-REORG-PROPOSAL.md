# Proposta exata de reorganização do CHECKLIST — Eliminação da dependência circular

## Decisão vigente — fases do Build6 (06/12/2026)

Operador aprovou separar geração do candidato, instalação em bancada e produção. Esta decisão substitui exclusivamente a exigência histórica de fechar todos os A/B antes de gerar a imagem. Nenhum critério físico foi dispensado ou declarado aprovado.

- `python3 scripts/check-build-gate.py CHECKLIST.md --phase build`: exige implementação, timeout qualificado, evidência de software e documentação. O preparador congela A28/B06 durante C01; a receita de firmware executa test-md5-fix e test-firmware e valida insumos. A07/A10–A13/A15/A17/B04 permanecem em aberto para qualificação.
- `--phase install`: exige A28/B06, C01/C02 e B03 (recuperação independente), mais autorização específica e bancada isolada. Candidato desarmado por padrão. Nunca instalar automaticamente.
- `--phase production`: exige todos os A–D concluídos com evidência, inclusive B04 e D07.
- Não executar o roteiro staged OpenWrt como está: `uci import` sem merge pode substituir configuração; exigir aplicação aditiva validada, backup e rollback; usar contexto de bancada separado de hash de imagem final quando necessário. A17 permanece aberto. Não tocar a rede ativa.
- A14 já comprovado em ARMv7 real (recibo verificado). Nenhum firmware instalado ou produzido por esta alteração documental.


Atualizado: 2026-12-06. **Estado: APROVADA PELO OPERADOR EM 2026-12-06 E APLICADA EM [CHECKLIST.md](../CHECKLIST.md).**

## 1. Problema objetivo

O gate executável [check-build-gate.py](../scripts/check-build-gate.py) proíbe gerar o firmware (`C01`) enquanto qualquer item das seções **A** ou **B** estiver em `Pendente` ou `Parcial`. Porém, nove itens da seção **A** (`A16`, `A19`–`A26`) atualmente incluem em seus critérios de aceite verificações que só podem rodar na imagem compilada e instalada no AX53 (ou no cold boot/service integration dela). Isso impede `C01` mesmo após todas as implementações e testes pré-build terem passado.

## 2. Separação proposta (sem eliminar nenhum critério de segurança)

- **A / B (pré-build):** implementação integral, integração offline, staging, commission digest, testes offline (`make test` RC0), dependência externa ARM (`A14`/`A28`), confirmação dos parâmetros (`A18`), e validações pré-build que não exigem firmware instalado (`B03`, `B04`, `A07`, `A10`–`A13`, `A15`, `A17`).
- **C (build):** compilação reproduzível única (`C01`) e reextração/verificação independente (`C02`).
- **D (homologação da imagem instalada):** todas as validações físicas *on-target* transferidas de **A**, mantendo produção bloqueada até `D07`.

### Mapeamento exato das transferências A → D

| Item A | O que permanece em A (pré-build — já comprovado) | Critério *on-target* transferido para D |
| --- | --- | --- |
| `A16` | Lifecycle `eth1.99`/firewall/tabela 204/guards/boot cleanup implementados, captura `/proc/net/vlan/config` + `ip rule` + tabelas 203/204 livres no Build 2 e `make test` RC0. | **`D02`**: instalação/remoção real de `eth1.99`, FIB real e isolamento do canal de controle na imagem instalada. |
| `A19` | Máquina de estados, máscaras, probes, compensações e 164 injeções por posição em `make test` RC0. | **`D03` / `D04`**: fencing real, exclusividade de gateway/ARP/IPv6 e compensação de falha de WAN trial na imagem instalada. |
| `A20` | L3/DHCP/DNS/NAT parametrizáveis, validação anti-sobreposição e suite offline RC0. | **`D03` / `D04`**: entrega real de DHCP/NAT/DNS em contingência e remoção limpa no failback. |
| `A21` | Opção `software-only`, guards em `boot`/`qca-nss-ecm`/`shortcut-fe`/`S90nf-shortcut`/`lib/wifi/*`, detecção de `nf_sc`, staging e commission digest (`make test` RC0). | **`D05`**: cold boot real com `software-only` sem ECM/SFE/`nf_sc`/MSCS, tráfego e retorno ao boot stock. |
| `A22` | Política pura, histerese, polling, commission digest V5 e 26 casos de ambiguidade em `make test` RC0. | **`D06`**: deadlines reais ARM, watchdog supervisionado, histerese e ciclo automático com peer real. |
| `A23` | Journal estrito, selo SHA256, staging atômico, sweep de órfãos e recuperação de locks testados em `make test` RC0. | **`D05`**: recuperação física real de journal/locks após interrupção/queda de energia na imagem instalada. |
| `A24` | `restore-fallback-boot`, auditoria full, retenção de intent VID1, re-fencing antes de L3 e testes ordenados em `make test` RC0. | **`D05`**: cold boot real, perda de energia e `restore-fallback-boot --confirmed-local-lab` pós-reset em bancada. |
| `A25` | `wan-led-bridge.sh`, `led-shim/ledcli`, TTL 15s, fallback probe e testes de política/cache/timeout em `make test` RC0. | **`D06`**: LED físico verde/laranja/delegação stock e cadência real sob `switch_led`. |
| `A26` | SPA/Lua/CAS, recuperação de UI em erro, `init.d` wait-on-stop e testes Lua 5.1/JS em `make test` RC0. | **`D01`**: integração real da UI com `uhttpd`/CSRF stock e operações concorrentes pós-flash. |

## 3. Impacto objetivo no gate de build (após aprovação do operador)

Aplicando esta separação:
1. Os **9 itens** `A16`, `A19`, `A20`, `A21`, `A22`, `A23`, `A24`, `A25`, `A26` passam legitimamente para **`Concluído`** na tabela A (com suas validações *on-target* preservadas integralmente em `D01`–`D06`).
2. Os gates pré-build abertos caem de **25 para 16**:
   - **Dependência externa:** `A14` (`timeout` ARMv7), `A28` (recibo ARM nos inputs).
   - **Confirmação do operador:** `A18` (exclusão `.250`, ausência de estáticos `.60–.89`, WAN primária e DNS).
   - **Execução ARM / peer / bancada pré-build:** `B03` (conexão física da estação de recovery em LAN2–4), `B04`, `A07`, `A10`, `A11`, `A12`, `A13`, `A15`, `A17`.
   - **Fechamento:** `B01`, `B02`, `B05`, `B06`.

## 4. Texto exato proposto para os itens D01–D06 ao aprovar

- **D01**: incluir `validação real da UI/SPA/Lua/CSRF no uhttpd stock e concorrência na UI (transferido de A26)`.
- **D02**: incluir `lifecycle real de eth1.99, FIB de controle e validação física de isolamento VLAN1/setters (transferido de A16)`.
- **D03**: incluir `fencing real contra split-brain, exclusividade DHCP/gateway e NAT/DNS/ARP/IPv6 em contingência (transferido de A19/A20)`.
- **D04**: incluir `retirada limpa de L3/DHCP e compensação real de falha no WAN trial (transferido de A19/A20)`.
- **D05**: incluir `cold boot real com offload software-only sem ECM/SFE/nf_sc/MSCS e retorno stock (A21), recuperação física de journal/locks (A23) e cold boot pós-reset ASIC via restore-fallback-boot (A24)`.
- **D06**: incluir `deadlines reais ARM do watchdog com peer físico (A22) e LED físico verde/laranja/stock sob switch_led e led-shim (A25)`.

## Decisão e execução

DECISÃO do operador (2026-12-06): aprovou reorganização A16 e A19–A26 para D01–D06 exclusivamente no escopo on-target dependente da imagem; confirmou reserva/exclusão WAN 192.168.0.250 sem conflito, ausência de estáticos no pool 172.24.0.60–89 e DNS 1.1.1.1/8.8.8.8 sem alias legado. VLAN99 e controle 192.168.250.0/30 já aprovados. WAN primária observada em captura LuCI de 06/12/2026 20:43: eth0 DHCP 192.168.0.21/24 via 192.168.0.1 (lease dinâmico, não IP fixo); colisões no Proxmox/OpenWrt verificadas por captura do operador, sem conflito observado; revalidar antes de ativar. Não implica autorização de implantação. A16/A19–A26 fechados exclusivamente no escopo pré-build; D01–D07 continuam pendentes. A07/A10–A15/A17/A18/A28/B01–B06 continuam abertos.


## Fechamento A18 — 2026-12-06

EVIDÊNCIA (06/12/2026, saídas somente leitura fornecidas pelo operador): AX53 VLANs Linux 2–5/4094, br-lan 172.24.0.2/24; VID99 ausente, ASIC 0/0 conforme captura anterior. Proxmox vmbr0 VLAN-aware 2–4094, nic0 e tap103i2 permitem VID99, net0 tag4094, net1 tag2, net2 sem tag explícita (trunk amplo), endereços/rotas sem sobreposição 192.168.250.0/30. OpenWrt 25.12.6: eth0 192.168.0.21/24 e default via 192.168.0.1, eth2 192.168.10.254/24 (gestão legada), br-lan 172.24.0.1/24 sobre eth1; UCI sem VID99 ou rede de controle configurada, rotas e regras mostradas sem colisão específica. BusyBox ip não suporta -d e emite aviso na base de nomes de tabelas (não comprova corrupção das rotas do kernel); nenhuma alegação de isolamento físico ou inventário completo de interfaces não configuradas. A18 concluído quanto à reserva e ausência de colisão observada; verificar novamente antes de implantar. A17/B04/D02 retêm staging e testes físicos. Preferência técnica ainda não implantada: NIC dedicada net3 com tag99 no Proxmox, eth3 access no OpenWrt após confirmar nome efetivo, sem modificar net0/net1/net2 ou gestão legada; alternativa trunk precisa revisão específica. Nenhuma mudança de rede autorizada por este fechamento.

Gate pré-build agora com 15 abertos: A07, A10–A15, A17, A28, B01–B06. O firmware continua bloqueado; nenhum build ou flash.
