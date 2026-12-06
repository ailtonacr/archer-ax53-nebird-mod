# AX53 — Handoff de implementação e homologação do failover

Atualizado: 2026-12-06. Este documento é o ponto de entrada da retomada; o tracker de aceite continua sendo [CHECKLIST.md](../CHECKLIST.md) e os detalhes técnicos/evidências estão em [GATEWAY-FAILOVER.md](GATEWAY-FAILOVER.md).

## 1. Checkout e contexto

- Repositório: ailtonacr/archer-ax53-nebird-mod.
- Branch: feat/managed-switch-router-on-a-stick.
- Diretório Ubuntu: ~/projects/router_turbo/archer-ax53-nebird-mod.
- Commit desta retomada: `bd0b802ea2cf0f4d6719afb137a4eabbf2b0d8dc` (integração scoped reader preservada/revisada, regressão Python corrigida e limites A10/A12/A14/A24 registrados); confirmar push/status antes de continuar.
- Conferir branch, HEAD, status, upstream e alterações existentes; não descartar trabalho de terceiros.
- Ler AGENTS.md, CHECKLIST.md, docs/GATEWAY-FAILOVER.md, docs/MANAGED-SWITCH.md e o checkpoint canônico no Obsidian: Infraestrutura/Homelab/Redes/01-visao-geral.md → Checkpoint consolidado de retomada — 2026-12-06. Consultar também Redes/02-topologia.md, Redes/03-inventario.md, Redes/validacoes.md e Runbooks/recuperacao.md.
- Não atualizar Notion. Não gravar segredos. Continuidade documental exclusivamente no Obsidian, além dos artefatos de engenharia do Git.

## 2. Arquitetura e estado real

AX53 Build2 (base stock 1.7.1) continua em produção como switch/AP L2, gestão 172.24.0.2. OpenWrt VM103 é gateway principal 172.24.0.1, NAT/DHCP/firewall. LAN1 do AX53 é trunk para Proxmox, VID4094 WAN e VID2 LAN; LAN2–4 e Wi-Fi são acesso LAN. LAN ativa 172.24.0.0/24. AX53 não é peer NetBird ativo. O acesso SSH do AX53 foi confirmado, mas o caminho via VM100 depende do Proxmox e não prova recuperação independente. Build5 é histórico, não instalado.

Objetivo: contingência L3 no AX53 quando o gateway principal falhar, retorno seguro sem split-brain, canal de controle autenticado e isolamento WAN/LAN. Preservar o comportamento stock quando desarmado.

## 3. O que já está implementado

- Máquina de estados, histerese, fencing, takeover/failback, compensações e recuperação de transações.
- L3 de contingência parametrizável, DNS/DHCP/NAT/firewall, GF2 autenticado, UI stock e integração LED candidata.
- Coletor diagnóstico de 4094 VIDs, sete portas e dois registradores; classificador estrito de dez estados; não constitui autoridade produtiva.
- Motor reversível VID1, journal de intenção, propriedade persistente do ASIC e integração CLI/dispatcher, proteção contra resets stock guardados.
- Recuperação NORMAL explícita: baseline stock-managed exato ou primary preservado, com rebind sem setters.
- Receitas, empacotamento, validação de artefato e contrato de timeout; o binário ARM qualificado ainda não existe.
- make test integral passou no commit d41108d, inclusive integração VID1 com backend sintético. Evidência: ~/projects/router_turbo/ax53-vid1-platform-full.oXsTND/test.log e exit-code=0. O teste direto no proxy falhou por /tmp noexec; o ambiente offline previsto passou.

## 4. Backlog de implementação — prioridades e aceite

| Item | Trabalho restante | Critério de aceite |
| --- | --- | --- |
| A07/A10 | Decisão posterior do operador: somente sete VIDs no caminho operacional; full inventory fica para auditoria. A integração scoped local usa coletor/classificador e budget 1–10s, duas capturas idênticas e parser comum. A regressão Python de trap foi corrigida. Porém o reader de produção exige `rtl-ownership`, que não existe; não inventar backend baseado apenas em lock/recibo. A10 segue fail-closed até prova independente de propriedade e invariância dos VIDs omitidos, isolamento e deadline. Medições full históricas ficam apenas para auditoria. | Estado fresco, concorrência efetivamente excluída, VIDs omitidos cobertos por baseline+ownership comprovados, política física e deadline. Sem inferir autoridade de mocks ou locks. |
| A11/A16 | Revisar integração real de migração VID1, ownership e lifecycle do controle; corrigir inconsistências identificadas por testes legítimos. | Instalação, remoção, rollback e retomada sem alterar objetos não planejados; isolamento físico e FIB comprovados na bancada autorizada. |
| A12/A21 | Revisar cobertura de escritores stock conhecidos, ciclo de vida de callbacks, dependências e política de offload. | Exclusão demonstrada para escritores e descendentes relevantes, boot e rollback stock preservados. Não inferir exclusividade apenas pela ausência de leases. |
| A13/A14/A15 | Fechar compatibilidade ARM, dependência timeout e integração GF2 conforme contratos existentes. | Artefato confiável ARM com proveniência, licença, recibo, teste de deadline/TERM/KILL e descendentes; compatibilidade real dos applets e HMAC/peer. |
| A24 | A recuperação atual cobre fallback/primary fisicamente preservados e NORMAL stock-managed conhecido; ASIC perdido/resetado não é reconstruído. Não adicionar setter a partir de layout desconhecido sem baseline e recovery independente. | Nova recuperação só pode ser implementada após A10/A12 produzirem propriedade/leitura verificáveis e houver bancada independente; manter DHCP parado, journal e fencing até readback conhecido. |
| A18/A19/A20/A22–A26 | Revisar pendências de perfil, reservas, serviços, health, UI, LED e recuperação segundo CHECKLIST.md. | Critérios de aceite originais de cada item, evidências reais quando exigidas. |
| A28/B01–B06 | Consolidar reprodutibilidade, cobertura, revisão, recovery e bancada. | Todos os gates A/B realmente Concluído; preparar contexto congelado apenas então. |

Pontos de código: mods/020-managed-switch-files/usr/lib/gateway-failover/{rtl-readback,rtl-readback.awk,vid1-transition.sh,qualified-platform,board-qualification,vendor-guard.sh,transition.sh,transaction-profile.sh,commission-profile.sh}; usr/sbin/ax53-failover e ax53-switch na mesma camada; scripts/test-vid1-platform.sh, scripts/collect-rtl-vlan-batch.sh, scripts/rtl-snapshot.awk e scripts/test-timeout-contract.sh.

## 5. Bloqueios e limites de autorização

- O executor anterior recusou tentativas de análise adicional do driver e cross-build ARM. A razão técnica específica não foi fornecida. Não presumir erro de SSH, Linux ou hardware, nem usar outro agente, ferramenta ou forma de chamada para contornar uma restrição de segurança. Registrar o bloqueio e procurar uma alternativa suportada e autorizada, como documentação oficial, interfaces mantidas pelo fabricante ou artefatos confiáveis já disponíveis. Não repetir ações bloqueadas por meio indireto. Nesta retomada, inspeção local read-only não encontrou timeout ARM estático qualificado/prebuilt; cross-build não repetido.
- Não administrar OpenWrt/Proxmox, direta ou indiretamente, no escopo vigente. AX53 ativo somente leitura dentro da autorização existente.
- Não executar mutações físicas, flash, unload, alteração de VLAN/trunk/DHCP/WAN, MTD/UBI ou partições NAND sem recovery independente comprovado, backup, bancada isolada e autorização específica. Preservar MIBIB stock.
- Não marcar gate como concluído com mocks. Não substituir reader por sucesso fixo, flag, marcador, cache, saída esperada ou diagnóstico temporal. Não relaxar deadlines nem guards.
- Não criar/modificar GitHub Actions ou tags; não alterar main. Sem builds intermediários do firmware.

## 6. Execução e entrega

Trabalhar no código e testes independentes do hardware em ordem de dependência. Aproveitar a toolchain offline existente (ax53-recovery-toolchain:562548a) para make test em cópia descartável; preservar logs e códigos de saída. Fazer revisão integrada, corrigir falhas, evitar rodadas redundantes de fixtures e não reimplementar subsistemas concluídos sem necessidade. Usar commits pequenos e rastreáveis na branch atual; verificar push e checkout limpo.

Para cada item: registrar alteração efetiva, evidência, critério atendido ou pendente, risco e rollback. Atualizar CHECKLIST.md, docs/GATEWAY-FAILOVER.md e checkpoint existente no Obsidian. Separar implementação de homologação.

A/B são pré-condições do build final C; D é homologação da imagem. Não executar make firmware antes de todos A/B Concluído, não gerar candidato intermediário, não instalar automaticamente. Se D encontrar defeito, reabrir A/B correspondente. Estado de base: 43 itens, 9 concluídos, 22 parciais, 12 pendentes, 25 gates A/B abertos. Não afirmar conclusão integral enquanto qualquer critério permanecer aberto. Ao encontrar pré-condição externa ou restrição de segurança, registrar o stop point real, continuar tarefas independentes permitidas e entregar os bloqueios restantes sem inventar validação.


## Decisão posterior — 2026-12-06: revisão de A10

O operador substituiu a exigência de inventário completo a cada verificação por readback operacional de sete VIDs (1–5, controle, 4094), sete portas/PVID/prioridades/ptype e registradores ingress/accept. Inventário full apenas para homologação, auditoria de boot e sob demanda. Coletor e classificador dos dois escopos implementados; diagnose-vid1-state usa o caminho limitado (1–10 s). A decisão anterior de inviabilidade da leitura full no hot path permanece como evidência histórica, mas não impede o novo contrato. Não reintroduzir a exigência de 4094 VIDs por transição. A10 depende agora da prova de exclusividade A12/invariância dos VIDs omitidos desde auditoria, isolamento físico e benchmark real. Não confundir leitura de escopo reduzido com prova de autoridade; manter fail-closed até critérios satisfeitos.
