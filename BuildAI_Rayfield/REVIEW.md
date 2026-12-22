# Revisão completa de arquitetura — BuildAI_Rayfield (desempenho · estabilidade · segurança no mobile)

Escopo: o arquivo fornecido `BuildAI_Rayfield.txt` (8.606 linhas), dividido em
(1) um shim de ~360 linhas que apresenta a farm ao Rayfield e (2) oito partes da
farm extraídas do `BasedHub.lua`. Método: leitura completa do shim e das
interfaces das partes; auditoria da API do Rayfield na fonte pinada que o
`sirius.menu/rayfield` servia na data (Build 1.766, clonar e conferir cada
chamada do shim); harness simulado com relógio virtual para medir lógica de
scheduling/UI/config/caches. **Nada foi executado no jogo real nem em aparelho**
— onde a conclusão depende disso, está escrito "não medido".

## 1. Mapa da arquitetura (preservado)

```
executor ── loadstring(HttpGet) ──► BuildAI_Rayfield.lua (arquivo único)
  │
  ├─ guarda de place/universe → registro do handle de instância (token)
  ├─ loader do Rayfield (pinado, validado)          ← dependência externa única
  ├─ B: núcleo (alive, connections, fault/try/safe, identity, services S)
  ├─ util: comma / duration
  ├─ Motion.every: loops periódicos por escopo (15 jobs de status + internos)
  ├─ Config: flags + espelhos, validado, save debounced em JSON
  ├─ Window/hub: Rayfield → abas → seções → elementos (toggle/slider/multi/nota/botão)
  ├─ stop(): cancela jobs, desanexa handles, limpa config, desconecta, Destroy()
  └─ farm (8 partes, worker único por maior score):
       buildai (remotes whitelistados, save do jogo, scan do lote, worker)
       buildai_check (conexões) · desert · extra (contratos/códigos) ·
       layout (fileiras) · rack (bays) · rig (planner/compra) · run (treino/energia)
       jobs ↓ BA.call/BA.fire (whitelist + rate-limit abaixo do servidor)
```

Pontos fortes já existentes e mantidos: worker com prioridade e anti-loop
(`BA.judge`/`setAside`), rate-limit por remoto abaixo do medido no servidor,
whitelist estrita de remotes (Robux/admin/teste nunca enviados), `BA.noSell`
com chave fraca, logs limitados, conexão de input única e desconectável.

## 2. Achados (interface Rayfield)

| ID | Sev. | Achado (evidência) | Ação |
|---|---|---|---|
| I1 | Alta | `Window.anyOpen()` era `return true` (orig. 206). Os 15 jobs de status guardam com `frame.Parent and Window.anyOpen()` e por isso **nunca** pulavam: com a janela oculta/minimizada continuavam chamando `statusLine()` (que lê save, atributos, monta strings) e `:set()` a cada tick. | Usar `Rayfield:IsVisible()` do build pinado (existe; ver §5). BM1: 515→330 finds/10 s oculto; 185 recomputes evitados. Fallback `true` sem o método. |
| I2 | Média | `handle.frame = { Parent = true }` constante (orig. 237): o guard era decorativo. Jobs rodavam antes do elemento existir (entre o `spec.build` e a criação, com yields do próprio Rayfield) e depois de destruído até o `B.alive` parar o loop. | Frame real: `false` até criar (falha de criação mantém `false` → job pula tudo), `false` no stop. |
| I3 | Média | `handle.set` marcava `shown = text` **antes** do `element:Set` dentro de um `pcall` silencioso: uma falha de Set era dada como exibida e jamais retentada. | `shown` só avança em sucesso; falha vai para `B.fault` (throttled) e a próxima tick retenta. |
| I4 | Baixa | Strings de status sem teto: um texto patológico iria para `Paragraph.Content` (layout caro) a cada tick. | Teto de 1024 caracteres no handle. |
| I5 | Média | Slider sem validação: `Range` com `min>=max`/NaN quebra a criação inicial do Rayfield (divisão pelo span); `Increment=0` divide por zero no drag (`math.floor(NewValue/Increment)` na fonte pinada). O erro era engolido pelo `B.try("element")` e o controle sumia calado. | Fallback `min..min+100`, step→1, fault logado uma vez. |
| I6 | Baixa | Multi: dois options com o mesmo label colidiam em `idOf[label]` (o segundo sequestrava o primeiro). | Duplicada é pulada com fault. |
| I7 | Baixa | `ui[id]` duplicado sobrescrevia o push anterior em silêncio. | Fault logado (last-wins mantido). |
| I8 | Baixa | Toast repassava `Duration` qualquer (0/negativo/NaN iam para o Rayfield). | Clamp [1;30], fallback 4. |
| I9 | Info | Criação de **todos** os elementos de todas as abas na carga: na fonte pinada, cada elemento conecta `GetPropertyChangedSignal('BackgroundColor3')` e dispara tweens de entrada. São ~150 elementos × (conexão + tween). | **Não alterado**: o Rayfield não expõe build preguiçoso por aba (a página troca via `UIPageLayout`); adiar exigiria hack em interno do Rayfield. Registrado como limitação upstream; é custo único de carga, não por tick. |
| I10 | Info | Tamanho mobile: nenhuma ação necessária no shim. | Verificado na fonte pinada: `useMobileSizing` (<1024×768) → janela 500×275 vs 500×475, prompt "Show" em touch. Não duplicar lógica upstream. |

Renderização redundante, balanço: o dedupe de texto do `handle.set` original já
era bom (**zero** `:Set` com texto igual — medido). O desperdício real estava
**antes** do Set: recomputar a string (e ler o save/atributos) para descobrir
que ela não mudou, inclusive com a janela oculta. I1+I2 atacam exatamente isso,
sem tocar nos 15 call sites da farm.

## 3. Achados (memória e ciclo de vida)

| ID | Sev. | Achado | Ação |
|---|---|---|---|
| M1 | Alta | Registro tardio do stop (só no fim, orig. 8588): dupla execução durante a carga duplicava instâncias inteiras (o `Destroy` interno do Rayfield até troca a GUI, mas loops/farms antigos seguiam vivos disputando o jogo). | Token + handle registrados antes da primeira carga que pode render (`HttpGet`); anterior parado na hora. Teste de dupla carga. |
| M2 | Média | `Motion.every` sem registro: `job.cancel()` era definido e **nunca** chamado (conferido por grep); reconstruir uma página empilhava loops idênticos. Threads só morriam pelo flag `B.alive` no próximo wake (até 2 s depois). | Registro por escopo com dedupe, cancelamento explícito no `stop()`, limpeza do registro ao sair. |
| M3 | Média | Save debounced escrevia após o stop e podia sobrescrever o arquivo de instância mais nova (task.delay de 1 s capturava a `values` antiga). | Checagem `B.alive` + geração (`saveGen`) na escrita; BM2 mede 1→0. |
| M4 | Baixa | `lastFault` crescia sem teto (chave = mensagem inteira, que carrega uids/valores). | Chave truncada em 256; reset ao passar de 256 chaves. |
| M5 | Baixa | `BA.tries`, `BA.reasons` (chaves de servidor), `BA.helpOrders`: crescimentos lentos de sessão, sem poda. | Tetos/poda F2/F4/F6 (ver changelog). |
| M6 | Média | `machineCache`: soltar tudo de uma vez aos 401 (clear-all) transformava a próxima varredura em re-deserialização em massa — pico de CPU/alocação no celular. Strings JSON são as chaves (centenas de bytes cada). | FIFO com eviction em lotes de 64 (F5). Limite honesto em BM4/forward. |
| M7 | Baixa | `invoke()` com timeout retornava, mas a thread do `InvokeServer` seguia até o servidor responder; repetir o job empilhava threads mudas. | Breaker de 5 s (F3). A thread em si não tem como ser cancelada com segurança em Luau sem `task.cancel` garantido — o breaker limita a pilha a ~1. |
| M8 | Info | Caches revisados e ok: `mods`/`remotes`/`rows`/`shop`/`classes` (singletons do jogo, intencionais), `sent` (limitado pela janela de taxa), `firstSeen` (poda ao fechar), `coolingDoors` (uma vez), `BA.noSell` (chave fraca ✓), `BA.log` (50), amostras de cash (janela de 60 s). `table.remove(,1)` nesses dois últimos é O(n) com n≤240 — trivial, não alterado. | — |
| M9 | Info | `BA.data()` chama `B.identity()` (um `setthreadidentity` via pcall) a **toda** leitura, e é lido várias vezes por `statusLine()`/scan. Candidato a memoização de ~50–100 ms — **não aplicado**: sem medição em aparelho, o risco de agir sobre cash/estado stale na hora da compra não foi assumido. Fica como próximo passo com medição (ver §7). | Documentado. |
| M10 | Info | **Anti-AFK (adendo):** sem proteção contra o kick por idle, a farm longa morria sozinha no servidor. Implementado como job de 0,2 Hz que só pulsa (`VirtualUser` padrão, sem API de executor, sem mover o personagem) após 50 s sem input e com cooldown de 55 s; toggle `buildai.antiAfk` (Session, padrão ligado); sem `VirtualUser`, falha uma vez e fica quieto. | CHANGELOG AFK1; testes dedicados. |
| M11 | Info | **PR #2 migrado (adendo):** reparos elegíveis no cap (CAP1) e cosmetic fill opt-in (COS1) avaliados e incorporados a esta branch, com fixes de flag de reparo do nó hot-swap, status da Loja e limpeza de reserva de rail. O ciclo cosmético não foi executado ao vivo no PR (compilação + simulação Seat), fica desligado por padrão e fora do Full auto. | CHANGELOG CAP1/COS1; suíte de 28 testes verde nos mocks (cosmetic desligado não é exercitado). |
| M12 | Info | **Liquid loop/eletricista (adendo LOOP2):** cadeia de Requires resolvida pro pré-requisito pronto, `loopPod` enxerga rack líquido esperando no chão (baia com loop vivo e drop ocupado não bloqueia o próximo pod), motivo do Chiller1 ausente visível no status, e `X.jobs` retorna o conjunto done. | CHANGELOG LOOP1/LOOP2; testes novos de loopPod/nextJob nos mocks. |

Referências a objetos destruídos: além de I2, o `stop()` zera `element` de todos
os handles e limpa os registros (`Config._clear`, jobs, conexões, `lastFault`),
de modo que closures da instância antiga perdem as referências e são coletadas —
sem depender só do flag `alive`. Threads adormecidas em `task.wait` acordam,
veem `dead`/`alive=false` e saem sem executar o corpo (testado).

## 4. Achados (estabilidade)

| ID | Sev. | Achado | Ação |
|---|---|---|---|
| E1 | Alta | JSON sem validação semântica: só o `type` batia. Slider salvo fora do range alimentava a lógica (espelhos `BA.O` lidos pela farm inteira) enquanto só o elemento era clamped na criação. Lista multi salva com lixo/duplicatas era re-salva para sempre. | Schema por controle + `sanitizeValue` em toda entrada (C13). |
| E2 | Média | `hub:page` com `spec` inválido lançava **fora** do `xpcall` (indexando `spec.id` no fault) e abortava as abas seguintes via `B.try("buildai.tabs")`. | Validação de spec no topo; página parcial preservada. |
| E3 | Baixa | Flag `building` (anti-loop de callbacks) resetada só no caminho feliz do loop. | Loop em `xpcall` + reset garantido; teste com build que lança. |
| E4 | Baixa | `util.comma` com negativos gerava vírgula final (`"-1,234,"`). | Reescrita + casos-limite (orig. via `BA.short` mascarava chamando com módulo). |
| E5 | Média | `BA.subject()` podia ser `nil` (mate saiu) e explodir em todo chamador `:GetAttribute`. | F1. |
| E6 | Baixa | `B.connect` sem guarda lançava para o chamador (o `start()` da farm roda dentro de um `B.try` maior — um sinal quebrado derrubava o resto do start). | Guarda + fault + `nil`. |
| E7 | Baixa | Erros de `ui.push`, `element:Set` e encode/write de config eram engolidos por `pcall` seco. | `B.fault` throttled nos três pontos. |
| E8 | Info | `saved` (JSON) era referenciado direto em `values[id]` (alias) em vez de cópia. | `copySafe` em define/set. |

## 5. Auditoria da API do Rayfield pinado (o que o shim usa × o que o build faz)

Fonte conferida: `SiriusSoftwareLtd/Rayfield@source.lua` Build 1.766
(InterfaceBuild `UU2NX`) — o mesmo que `sirius.menu/rayfield` servia; pinado em
`c1971c5...`. Cada chamada do shim contra a fonte:

- `CreateWindow{...}`: campos usados conferem (`ConfigurationSaving.Enabled`,
  `Discord.Enabled`, `KeySystem`, `DisableRayfieldPrompts`,
  `DisableBuildWarnings` — este último lido em `CreateWindow`). Sem `Size`
  customizável (hardcoded upstream; mobile sizing automático — ver I10).
- `Notify{Title, Content, Duration}` ✓. `Destroy()` existe ✓ (o shim destrói
  pela biblioteca, não pela janela — correto).
- `CreateTab(name, icon)` com falha → fallback sem ícone ✓ (ícone string é
  resolvido pela tabela Lucide embutida; nome desconhecido degrada para vazio,
  não lança).
- `CreateToggle`: o elemento retornado é a própria tabela de settings;
  `:Set(bool)` guarda `CurrentValue` e **dispara o Callback sincronamente** →
  o guarda `pushing` do shim é essencial e foi mantido/testado.
- `CreateSlider`: `:Set(n)` clampa, guarda e **dispara o Callback**;
  `Range`/`Increment`/`Suffix` lidos como o shim passa (`Suffix=nil` é tratado:
  texto sem sufixo; `""` gerava espaço final — daí C22). Drag divide por
  `Increment` (ver I5).
- `CreateDropdown` multi: `:Set(table)` **dispara o Callback com a tabela** e
  guarda a referência como `CurrentOption` (o Rayfield muta essa tabela nas
  escolhas do usuário). O shim nunca guarda essa referência — converte
  label→id para uma lista nova a cada callback ✓ (comportamento mantido).
- `CreateParagraph:Set({Title, Content})` exige os dois campos não-nulos —
  o shim sempre passa strings (`" "` quando vazio) ✓. `CreateLabel(string)` +
  `Label:Set(string)` ✓ compatíveis com as assinaturas do pinado.
- **Visibilidade:** `RayfieldLibrary:IsVisible()` existe no pinado (flag
  `Hidden`, alternada por K/hide button/prompt mobile) — era o que faltava para
  I1. Builds antigos sem o método: fallback documentado.
- Carregamento interno do Rayfield: asset da UI por `rbxassetid` fixo no código
  e módulos auxiliares (`reporter`, `icons`, `sia`, `scriptsearch`) buscados
  de outro commit pinado upstream (`93a1548...`) com timeout de 5 s. Ou seja,
  pinar o `source.lua` fixa também essa cadeia, exceto o asset do Roblox
  (imutável por id) e o CDN do GitHub raw em si.
- **Analytics:** o pinado coleta contadores de uso ("SIA") por padrão; o opt-out
  oficial é `getgenv().RAYFIELD_ANALYTICS=false` **antes** da carga (C5).
  Nada de `RAYFIELD_SECURE`: esse modo altera assets/ícones/chave em nome de
  discrição — fora do escopo, e seria evasão.

Conclusão da auditoria: nenhuma chamada do shim estava quebrada no pinado; os
riscos eram de *mudança futura* (branch móvel) — resolvido pelo pin C3/C4.

## 6. Segurança

**Dependências.** Uma só, agora pinada e validada (C3/C4/C5), com teto de
tamanho na resposta. Risco residual: disponibilidade do `raw.githubusercontent.com`
e integridade do CDN/GitHub (mesma classe de risco do endpoint anterior); para
ambientes fechados, `RAYFIELD_URL` pode apontar para uma cópia interna sua —
a validação de forma continua valendo, mas a confiança passa a ser sua.

**Superfície privilegiada do executor (pré-existente, nada novo).**
`setthreadidentity` (restaurar identidade após módulos do jogo — opcional,
no-op sem suporte), `firesignal`/`getconnections` (fechar pop-ups pelos
controles do próprio jogo / botão Done do crate — com fallback para os métodos
`Close` dos controllers quando disponíveis; o botão de Robux do crate nunca é
pressionado, conferido). Contagens por token idênticas às do original
(checagem estática). Sem `queue_on_teleport`, clipboard, hooks de metamétodo,
`gethui` etc. — e sem nenhum mecanismo de evasão (delays, aleatoriedade,
spoofing) adicionado; os delays existentes são os de *respeito ao rate-limit do
servidor*, mantidos abaixo do medido.

**Rede/servidor do jogo.** Whitelist de remotes e taxas byte-idênticos;
nomes proibidos (Robux, admin, teste, save slot, gifts…) presentes apenas em
comentários que documentam a proibição (verificado por checagem estática).
Nenhum dado sai do aparelho além do que a farm já fazia pelo jogo e das
requisições de carga da UI (analytics do Rayfield agora desligados).

**Arquivo de config.** Nome fixo (sem travessia), teto de leitura, validação
total na entrada, escrita atômica-por-debounce com guarda de instância. O
conteúdo é o mesmo JSON de flags de antes (sem segredos).

**Risco que esta revisão não remove:** executar automação em jogo online pode
violar termos do jogo/plataforma (risco de punição da conta é do usuário), e um
executor comprometido compromete qualquer script. Os testes usam somente APIs
simuladas, como pedido.

## 7. Validação — o que foi medido, o que não foi

Medido (simulado, determinístico; `benchmarks/results/BENCHMARKS.md`):
recomputes com janela oculta, escrita pós-stop, drift/dedupe/backoff do
`Motion.every`, misses do cache de máquinas, clamp de config. Testado (26
testes + estáticas): todo o comportamento novo do shim e F1–F6.

**Não medido (explicitar para não virar alegação):** FPS, tempo de carga e
memória/CPU **em aparelho**, com farm grande de verdade. Antes de declarar
ganho no celular, medir no dispositivo: (1) tempo do loadstring até a janela;
(2) FPS/com-Jitter com janela visível vs oculta por 5 min com a farm ligada;
(3) memória do processo do executor em 0/10/30 min de farm (procura os
crescimentos lentos M5/M6); (4) contagem de máquinas do lote para calibrar o
teto de 400 do `machineCache` (se lotes reais passarem disso com folga, subir o
teto é uma linha — com o custo de memória medido junto).

Recomendações futuras (fora desta entrega, por precisarem de medição):
memoizar `BA.data()` por ~50–100 ms (M9); aba preguiçosa se o Rayfield expuser
hook de seleção; verificação de hash do `source.lua` se o executor expuser
`crypt` (fail-closed já está estruturado para isso em `loadRayfield`).

## 8. Decisão sobre cada item do pedido

1. **Interface Rayfield** — atualizações desnecessárias: I1/I2/C9–C12/C19–C24;
   organização de abas/config preservada (mesmos ids, mesmas seções, mesma
   ordem de construção em dois passos).
2. **Memória** — vazamentos: M1–M7; limpeza de eventos/conexões: C2;
   referências a destruídos: I2/C2; ciclo assíncrono: C9–C12 + F3.
3. **Estabilidade** — exceções: C7/E7 + testes de falha; JSON: C13–C15;
   instâncias duplicadas: C1; encerramento seguro: C2.
4. **Segurança** — dependências revisadas e pinadas (C3–C5, §5/§6); sem evasão;
   testes só com APIs simuladas.
5. **Validação** — testes isolados por componente (26 + estáticas),
   antes/depois medidos em simulação (BM1–BM5), nenhum ganho em aparelho
   afirmado sem medição. Arquitetura modular preservada e tudo documentado
   (este arquivo + CHANGELOG.md).
