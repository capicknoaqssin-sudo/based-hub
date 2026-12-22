# Build an AI — edição Rayfield (revisão de arquitetura)

Arquivo único e autocontido: [`../BuildAI_Rayfield.lua`](../BuildAI_Rayfield.lua)
(raiz do repositório). É a farm do **Build an AI** extraída do BASED Hub, com uma
camada fina ("shim") que fornece o núcleo esperado pela farm (`B`, `Config`,
`Window`, `Motion`, `util`) e desenha as abas com o Rayfield em vez da janela do
hub. Esta revisão manteve a arquitetura modular e a lógica da farm; mexeu no shim
(interface, memória, ciclo de vida, configuração) e em seis correções pequenas e
marcadas na primeira parte da farm. Detalhes em [REVIEW.md](REVIEW.md) e
[CHANGELOG.md](CHANGELOG.md).

## Como rodar

1. Abra o Roblox no jogo **Build an AI** (place `125668991074299`).
2. No seu executor, execute o arquivo. Exemplo via loadstring a partir deste
   repositório (após o merge na `main`):

   ```lua
   loadstring(game:HttpGet("https://raw.githubusercontent.com/capicknoaqssin-sudo/based-hub/main/BuildAI_Rayfield.lua"))()
   ```

   Ou simplesmente execute o conteúdo de `BuildAI_Rayfield.lua` colado no executor.
3. Abra a aba **Farm** e aperte **Full auto** quando quiser.

Rodar o arquivo uma segunda vez substitui a instância anterior (a antiga é
parada por completo antes de a nova montar a janela).

## Requisitos e limites

- **Obrigatório:** executor com `require()` de módulos do jogo. Sem ele a farm
  não consegue ler as regras do próprio jogo e nada acontece além da janela.
- **Opcional (degrada, não quebra):** `setthreadidentity`, `firesignal` ou
  `getconnections`. Sem eles, "identity()" vira no-op e os pop-ups do jogo
  podem não fechar sozinhos; o script avisa uma vez na abertura.
- **Rede:** o Rayfield é baixado de um endereço **fixo por commit** do GitHub
  (`raw.githubusercontent.com/.../c1971c5.../source.lua`, Build 1.766). Sem
  rede, a carga falha de forma limpa com um aviso e nada é iniciado.
- **Sem persistência após teleport:** o script não se reinstala sozinho ao
  trocar de servidor/lugar (de propósito: nada de `queue_on_teleport`). Rode de
  novo após teleportar.
- **Tela de celular:** o Rayfield pinado já reduz a janela em telas pequenas
  (500×275 abaixo de 1024×768). Os status só recalculam com a janela visível.

## Configuração

- Salva em `BuildAIRayfield.json` no workspace do executor (mesmo nome e formato
  do original; valores antigos válidos são preservados).
- Na carga, o arquivo é limitado a **256 KiB** e cada valor é validado contra o
  controle dono dele: números finitos, dentro do `min..max` e no passo do
  slider; listas de multi-select só com ids conhecidos e sem duplicatas;
  tamanhos limitados. Arquivo corrupto ou adulterado volta para os defaults em
  vez de alimentar valores absurdos para a farm.
- Toggle de desenvolvimento já existente: `getgenv().BUILDAI_FORCE = true`
  pula a checagem de place/universe.

## Montagem manual no Desert Hall (LOOP4)

Em **Rewards › The desert**, **Order racks** mantém os técnicos. **Install
servers by hand** (`buildai.manualInstall`, desligado por padrão) reserva baias
para o script comprar peças e montar racks e nós com as ações já usadas na rua.
**Bays done by hand** (`buildai.manualShare`, 0–100%, padrão 50%) escolhe a
fração das baias por nome, de modo estável; os técnicos usam as demais. **Full
auto** não liga a montagem manual, e **Stop** a desliga.

O script respeita **Keep back** antes de comprar as peças que faltam. Baias
líquidas pedem o loop do pod ao eletricista e aguardam que ele fique vivo;
pedidos e recusas aparecem na nota da seção. É preciso estar no lote do
deserto para encaixar as peças. A interface
da loja indica entrega ao site ativo, mas a chegada e o parafuso no deserto não
foram validados em uma compra ao vivo: se uma entrega não aparecer no scan do
deserto, a montagem para e pede o registro de `Economy.Orders` e dos objetos
dos dois lotes. Não há ganho de velocidade medido.

## Anti idle kick (anti-AFK)

Toggle **Farm › Session › Anti idle kick**, ligado por padrão. A cada 5 s ele
confere há quanto tempo você não deu nenhum input (tecla, clique ou toque —
os mesmos sinais que o "Pause while you play" usa): se forem **50 s ou mais**
sem input e já tiverem passado **55 s** desde o último pulso, ele manda um
toque de controle pelo `VirtualUser` (serviço padrão do Roblox, sem API de
executor), que reseta o timer de idle do servidor. O personagem **não se
move**, então nada atrapalha o ponto onde a farm trabalha. Se o jogador voltar
a mexer, nenhum pulso acontece. Sem `VirtualUser` disponível, ele fica quieto
(um único aviso no console). Desligue o toggle se preferir não ter isso.

Limite conhecido: isso não persiste após teleport (ver "Requisitos e limites"
acima) — rode o script de novo no novo lugar, como o resto da farm.

## Reparos no cap e slots cosméticos (PR #2 migrado)

Com **Save at the cap** ligado, a expansão continua pausada no cap do modelo,
O **liquid loop** do pod é pedido pela parte do eletricista: só com
**Hire the electrician** ligado (Farm › Growing) ou Full auto, com caixa pro
preço do job. Mas planos marcados como reparo (máquina que não boota, lenta por RAM/ar, nó
faltando peças) seguem elegíveis — e a linha da aba Loja mostra esse plano em
vez de só "Saving...".

**Fill empty server RAM and drives** (aba Loja › Buying, desligado por padrão
e fora do Full auto) preenche slots vazios de RAM 128 GB ECC e DriveSled em
servidores completos, um por vez, sem TF extra: usa estoque e pedidos pendentes
para não comprar duplicado, reserva o rail original, devolve o servidor ao rack
e o religa. O botão **Stop** (preset off) desliga a opção e tenta devolver o
servidor em manutenção. Ressalva: o ciclo completo foi validado no PR por
compilação no cliente + simulação de `Seat` em 32 Corbel N4, mas ainda não foi
executado ao vivo de ponta a ponta — ligue só se topar esse teste inicial.

## Segurança — o que mudou e o que não mudou

- **Rayfield pinado por commit** (imutável) em vez da branch móvel
  `sirius.menu/rayfield`; a forma do módulo é validada antes do uso e qualquer
  falha (404, HTML, módulo errado) aborta sem executar nada parcial.
- **Analytics do Rayfield desligados** (`RAYFIELD_ANALYTICS = false` antes da
  carga, respeitando um valor já definido pelo usuário).
- **Nenhuma evasão de anticheat foi adicionada** e nenhuma API privilegiada nova
  foi introduzida (conferido por checagem estática em
  [`tests/static_checks.py`](tests/static_checks.py)). As APIs de executor que
  já existiam continuam opcionais e guardadas por `type(...) == "function"`.
- A lista de remotes que a farm pode chamar (**whitelist**) e os limites de taxa
  por remoto estão **byte-idênticos** ao original; remotes de Robux/teste/admin
  continuam proibidos e só aparecem em comentários.
- **Aviso honesto:** automação em jogo online pode violar os termos do jogo e da
  plataforma e colocar a conta em risco. Use por sua conta e risco, de
  preferência em ambiente privado/de teste que você tem autorização para usar.
  Os testes deste repositório usam apenas APIs simuladas (mocks).

## Testes e benchmarks

Tudo roda fora do Roblox, com um harness que simula serviços do jogo, Rayfield,
o filesystem do executor e um relógio virtual (ver
[`tests/harness_mocks.lua`](tests/harness_mocks.lua)).

Pré-requisito: um binário Luau. Sem CMake dá para compilar do código-fonte
(`make config=release luau` no repositório luau-lang/luau leva ~1 min) e passar
`--luau /caminho/luau` ou `LUAU_BIN=...`.

```
python3 BuildAI_Rayfield/tests/run_tests.py
# 36 testes simulados (config, Motion, janela, ciclo de vida, correções da farm)
# + checagens estáticas de arquitetura/segurança

python3 BuildAI_Rayfield/benchmarks/run_benchmarks.py --orig /caminho/para/BuildAI_Rayfield.txt
# antes/depois sob o mesmo cenário simulado; resultados em benchmarks/results/
```

Os números de benchmark são **contagens de lógica sob simulação** (ticks,
escritas, misses de cache, recomputes evitados). Nenhum ganho de FPS/memória em
aparelho é afirmado sem medição em dispositivo — ver
[`benchmarks/results/BENCHMARKS.md`](benchmarks/results/BENCHMARKS.md).

### Hook de teste (somente ambiente próprio)

```lua
getgenv().BUILDAI_TEST_HOOKS = true -- expõe as tabelas do shim para os testes
```

Desligado por padrão. Só ative na sua própria sessão de testes; ele expõe as
tabelas internas exatamente como qualquer código no mesmo executor enxergaria.

## Estrutura

```
BuildAI_Rayfield.lua            # o script (arquivo único para o celular)
BuildAI_Rayfield/
  README.md                     # este arquivo
  REVIEW.md                     # revisão completa: achados, evidências, decisões
  CHANGELOG.md                  # changelog detalhado da revisão
  tests/
    harness_mocks.lua           # ambiente simulado (relógio virtual, task, Rayfield mock...)
    test_main.lua               # 36 testes
    run_tests.py                # monta o programa e roda com o binário Luau
    static_checks.py            # invariantes estáticas (pin, whitelist, sem APIs novas)
    fixtures/                   # (gitignored) original p/ benchmark local, se quiser
  benchmarks/
    bench_main.lua              # cenários antes/depois + fixtures verbatim do original
    run_benchmarks.py
    results/                    # BENCHMARKS.md + results.json gerados
```

Sobre licenças: o hub BASED não tem arquivo de licença no repositório — direitos
do autor original se aplicam; uso pessoal, não republicar a farm como se fosse
sua. O Rayfield é Apache-2.0 (SiriusSoftwareLtd/Rayfield), ver REVIEW.md.
