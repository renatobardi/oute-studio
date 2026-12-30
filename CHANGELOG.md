# Histórico de versões do oute-studio

Da mais nova para a mais antiga. Cada versão tem uma tag e uma [release](https://github.com/renatobardi/oute-studio/releases).

## 1.8.6 (30/12/2026)

O grafo do Pulso não some mais da tela.

- Rolar a página com o cursor em cima do grafo empurrava tudo para fora, e a área ficava vazia. Agora o grafo para na borda, e a página rola.
- Arrastar e dar zoom também não perdem mais o grafo de vista.
- Em janela alta, o quadro cabe na tela, com o mapa pequeno. Os botões de zoom ficam na mesma linha dos filtros.

**No servidor:** ainda não instalada.

## 1.8.5 (30/12/2026)

Ajustes da página Issues, depois de vista com os dados reais.

- **Auditorias sem registro:** a issue que só gastou antes da primeira auditoria registrada não aparece mais como "nenhuma". Ela fica em "sem registro", e a página diz desde que dia há registro.
- **Issues que mais gastaram** ocupa a linha inteira, com mais espaço para o título. Antes sobrava metade da linha.
- **Sem issue:** cada conversa diz que trabalho foi (condução de rodada, auditoria de um PR, sessão ou conversa avulsa), o repositório, a fase, a máquina e quando começou.
- **Fora de épico** diz quantas issues não têm issue mãe no GitHub e quantas são de repositório que o oute-kit não lê. O épico sem título diz o motivo.
- A barra dos épicos usa a escala dos épicos, e o épico fica no masculino: "aberto" e "fechado". Épico sem gasto e com tudo fechado não aparece mais.
- **Busca sem gasto:** a página diz isso uma vez só, em vez de repetir em cada quadro. Se a issue existe no GitHub, mostra o título, o estado e o link.
- Em todas as páginas, o bloco que sobe porque o de cima ficou vazio carrega sozinho, sem precisar rolar.
- Em todas as páginas, "vistos" passa a dizer do que se trata: "Alertas vistos" e "Decisões vistas".

**No servidor:** ainda não instalada.

## 1.8.4 (30/12/2026)

O grafo do Pulso, ajustado com o que o dado real mostrou.

- O PR aparece assim que uma sessão trabalha nele, ligado a ela. Sem a sessão na tela, ele se liga à issue.
- Issue e PR mostram o título, e o PR diz se está aberto ou se entrou na main. Isso depende do oute-kit 1.17 ou mais novo.
- Os botões de zoom foram para a barra do alto e não tapam mais nada. O mapa pequeno some quando tudo está à vista.
- O grafo ficou mais alto e abre mostrando mais.

**No servidor:** ainda não instalada.

## 1.8.3 (30/12/2026)

A troca foi feita em 30/12/2026, e o `admin/trocar-lxc` fica com o que ela ensinou.

- `coletor` e `volta` não dependem mais da imagem do oute-agent que já saiu do ghcr: vale a que está no servidor.
- Se o coletor não sobe, o comando diz `PAREI`, e não muda mais nada.
- O studio em si não muda nesta versão.

**No servidor:** ainda não instalada.

## 1.8.2 (30/12/2026)

O studio não abre mais uma versão nova com o estilo da antiga.

- O endereço do estilo e dos scripts do Pulso muda quando o conteúdo muda. Antes ele era sempre o mesmo, e o navegador podia usar a cópia guardada: o Pulso aparecia sem o grafo.
- O navegador confere os outros arquivos a cada página, e só baixa de novo o que mudou.
- No Pulso, a pergunta de rodada com mais de um dia não prende mais a coordenadora nem vira a "Maior trava". Ela continua no grafo por até sete dias, e nos avisos até ser respondida.

**No servidor:** ainda não instalada.

## 1.8.1 (30/12/2026)

O dia da ida para o LXC vira três comandos, em `admin/trocar-lxc`: `leva`, `coletor` e `volta`.

- `leva` guarda uma cópia, para o studio antigo, leva o banco e sobe o novo. Se algo falha no meio, o antigo volta sozinho.
- `coletor` troca só o coletor do servidor: o oute-agent não reinicia, e as sessões abertas nele seguem.
- `volta` põe o studio antigo de novo no ar, com o banco dele.
- O studio em si não muda nesta versão.

**No servidor:** ainda não instalada.

## 1.8.0 (30/12/2026)

O Pulso abre em **grafo**: um mapa ao vivo de quem trabalha, em qual issue, e do que está esperando por você.

- Cada issue tem a própria faixa, da esquerda para a direita: issue, execução, PR e auditoria. A forma diz o tipo e a cor diz o estado.
- Arrastar move, Ctrl ou Cmd com a roda dá zoom, e no celular são dois dedos. De longe, cada repositório vira uma caixa com um ponto por nó.
- **Maior trava**, no alto, mostra o pedido ou o erro que segura mais trabalho. O clique acende o caminho.
- O clique num nó abre o painel, com o que está ligado a ele. Dá para acender só os vizinhos, o que veio antes, o que vem depois ou a trava.
- Busca e filtros por tipo e estado apagam o resto, sem mudar ninguém de lugar.
- A lista continua a um clique, e a sessão escolhida se mantém na troca.
- Título e bloqueios entre issues ainda não aparecem: dependem do oute-kit.

**No servidor:** ainda não instalada.

## 1.7.0 (30/12/2026)

O canal ao vivo passa a levar o **grafo** do Pulso: quem executa o quê, de onde veio e o que espera por você. É a base da vista em grafo, que vem na próxima versão: nesta, nenhuma tela muda.

- Os nós são agente, issue, execução, PR e pedido. As ligações saem só do que os eventos dizem, e cada uma avisa se foi declarada ou deduzida.
- Subagente aparece como execução própria, ligada a quem o abriu. Precisa do Claude Code 2.1.310 ou mais novo.
- Quem espera por você não some mais da lista por ficar em silêncio, nem quando o serviço reinicia.
- `GET /v1/pulso` ganha `grafo`, com `nodes` e `edges`. No canal entram `node.upsert`, `node.patch`, `node.remove`, `edge.upsert`, `edge.remove` e `metric`.
- Tokens, custo e duração saem no máximo uma vez por segundo para cada execução.
- Ainda não aparecem: título e estado da issue, commit do PR e bloqueios. Pedido só se liga à sessão quando o oute-kit disser de qual ela veio.

**No servidor:** ainda não instalada.

## 1.6.0 (30/12/2026)

A página **Pulso** entra no menu: o que cada agente está fazendo agora, sem recarregar.

- A lista mostra cada sessão, o que ela faz, o repositório, o modelo e os tokens. Quem espera por você aparece em âmbar.
- No alto, tokens por segundo e viagens por minuto (respostas do modelo e ferramentas que terminaram). KB ainda não é medido, e a tela diz isso.
- Ao clicar numa sessão, o painel ao lado mostra contexto, parte vinda do cache, custo estimado e os últimos fatos dela.
- Dá para escolher uma máquina. A que está calada há mais de 15 minutos aparece com a hora do último dado.
- A situação da conexão fica sempre à vista, com o atraso. Sem conexão, os números ficam apagados e a página tenta de novo sozinha.
- O grafo, o metrô e o coração entram por cima desta página nas próximas versões.

**No servidor:** ainda não instalada.

## 1.5.0 (30/12/2026)

A página Issues passa a mostrar os **épicos**, com o título e o estado de cada issue no GitHub.

- **Por épico** é a visão de abertura: cada épico com o total, quantas issues dele fecharam e a divisão entre escrever, corrigir e auditar. Ele abre e fecha, e mostra todas as issues abaixo, em qualquer nível e de qualquer repositório, também as que não gastaram nada.
- O total do épico soma tudo o que está abaixo mais o que foi gasto nele próprio, que tem linha separada. "Ver só este épico" leva os números e os gráficos só para ele.
- A lista ganha o título, o link para o GitHub e o estado, com filtro e ordem por estado, a visão "Abertas com gasto" e a média por issue fechada. A busca acha também pelos labels.
- PR que fecha várias issues: o gasto dele se divide por igual entre elas, com aviso em cada uma. Nenhuma chamada conta duas vezes.
- A conversa que só sabia o número do PR passa para a issue que ele fecha, marcada como número deduzido. Isso diminui o "sem issue".
- O ensaio da troca diz por que o gasto ficou sem issue e quanto a pasta dos arquivos acertaria. Só percentuais.
- Depende do oute-kit 1.17. Sem ele, a página segue como na 1.4.2.

**No servidor:** ainda não instalada.

## 1.4.2 (30/12/2026)

O studio pode rodar num LXC só dele, no mesmo padrão do Draw e do Backstage.

- `deploy/` e `ops/provision_lxc.sh`: o que sobe no LXC e o script que o cria, com o banco num volume próprio e um firewall que só deixa entrar o nginx e o monitor.
- `AGENT_STUDIO_SURREAL_AUTH=database`: o studio usa o SurrealDB compartilhado com um usuário que só existe no banco dele. O padrão não muda.
- `oute-studio carrega`: põe no LXC uma cópia do bucket ou o banco de uma pasta. O banco que já estiver lá é guardado, nunca apagado. Com `OUTE_STUDIO_LXC` no `.env`, a cópia, o replay e o `rebuild-state` agem no LXC.
- A imagem sai assinada, e a tag `latest` só anda depois da assinatura conferida.
- O Dependabot abre no máximo um PR por semana de cada tipo. DuckDB 2 e Python 3.15 ficam para depois da mudança.
- O passo a passo, com a volta, está em `docs/lxc.md`.

**No servidor:** ainda não instalada.

## 1.4.1 (30/12/2026)

O repositório ficou público, então nome de pessoa e endereço interno saem do código.

- O menu mostra o endereço que o navegador pediu, e não um fixo. O nome do Bardi e o selo com o nome do servidor saem da tela.
- Os documentos usam um endereço de exemplo.
- Um teste recusa nome, e-mail, endereço interno ou IP privado em qualquer arquivo.

**No servidor:** ainda não instalada.

## 1.4.0 (30/12/2026)

O studio passa a saber, em memória, o que cada sessão está fazendo agora, e a avisar o navegador quando isso muda. É a base da página Pulso, que vem na próxima versão: nesta, nenhuma tela muda.

- `GET /pulso/eventos` é um canal aberto (SSE), com o login das páginas: uma foto do estado ao conectar, um fato a cada mudança e uma batida a cada 15 segundos.
- `GET /v1/pulso` devolve a mesma foto em JSON, com a credencial de leitura.
- De cada sessão saem o estado (usando ferramenta, esperando você, erro, pensando ou quieta), a ferramenta, o tipo de trabalho e os tokens. Prompt, comando, caminho e resultado nunca saem.
- O atraso continua sendo o do coletor: até uns 15 segundos.
- Cabem 8 telas abertas ao mesmo tempo. Quem não consegue ler a tempo perde os fatos do meio e recebe uma foto nova.
- Se o Pulso falhar, a gravação e a resposta ao coletor não mudam. Ao subir, ele se refaz com os últimos 15 minutos do banco.
- Quem põe um proxy na frente precisa deixar `/pulso/eventos` passar sem buffer e com prazo de leitura acima de 30 segundos.

**No servidor:** ainda não instalada.

## 1.3.0 (29/12/2026)

A página **Issues**, no grupo Análise: quanto cada issue gastou, e em quê.

- Uma linha por issue, com o gasto em escrever, corrigir e auditar, o número de auditorias, o total e o último gasto. Toda coluna ordena.
- Filtros por período, repositório, etapa, modelo, número de auditorias, origem do número da issue e busca por nome, issue ou PR. Três visões prontas: Mais caras, Muitas voltas (4 auditorias ou mais) e Número deduzido. Filtro e visão ficam no endereço da página.
- Três gráficos que seguem os filtros: gasto por dia, issues que mais gastaram e gasto médio pelo número de auditorias.
- Preço de lista ou parte da mensalidade, com a explicação de cada um na tela. O dólar é estimativa para comparar issues.
- O que não tem issue aparece à parte, com as conversas que mais gastaram. Sem filtro, o total é o da página Uso.
- Ainda não mostra título nem estado da issue no GitHub, nem épicos: o oute-kit precisa mandar esses dados antes.

**No servidor:** ainda não instalada.

## 1.2.0 (29/12/2026)

O studio passa a saber de qual issue é cada conversa, também no histórico. É a base da página Issues, que vem na próxima versão.

- `GET /v1/issues`: o gasto de cada issue por etapa (escrever, corrigir, auditar), por modelo e por dia. A soma das issues com o que não tem issue é o total da página Uso.
- Cada número diz de onde veio: **medido**, quando o oute-kit informou a issue, ou **deduzido** do nome da sessão, que é o caso do histórico mais antigo.
- As decisões ficam numa tabela nova, `conversation_issue`, só de acréscimo. O histórico é lido em lotes na primeira subida, sem parar a ingestão. Nada do que já existe muda.
- O ensaio da troca mede essa leitura e mostra que parte do gasto tem issue, por semana.

**No servidor:** ainda não instalada.

## 1.1.1 (29/12/2026)

A primeira tela depois de subir deixa de esperar o disco. No ensaio com o banco do servidor, a página inicial levou 28 segundos.

- A causa: para saber o papel e a fase de cada sessão, a página lia os atributos de todos os logs já guardados. Na segunda vez eles estavam na memória, então a demora aparecia depois de subir ou de a memória ser usada por outra coisa. A versão que está no ar tem o mesmo código.
- Os eventos do próprio Oute (sessões, rodadas e pedidos) ganham uma tabela só deles, `oute_events`, que as telas leem no lugar do histórico inteiro. A `logs` não muda e segue sendo a fonte.
- A tabela é preenchida sozinha na primeira subida, que por isso demora alguns segundos a mais. Se a versão antiga voltar e gravar, o que faltar entra na subida seguinte.
- O Uso faz uma junção com os logs de custo, e não três: metade do tempo, com os mesmos números.
- O ensaio mede cada tela duas vezes e reprova se passar de 10 segundos na primeira ou de 5 na segunda.

**No servidor:** ainda não instalada.

## 1.1.0 (29/12/2026)

O studio passa a mostrar as máquinas: o que cada uma está fazendo agora e como ela esteve.

- Menu **Máquinas**: todas juntas em `/maquinas` e cada uma em `/maquina?id=`. O que é de agora se atualiza sozinho a cada 15 segundos.
- Processador, memória, swap e disco, com a média e o pico, na mesma linha do tempo do trabalho dos agentes.
- As medidas que o coletor manda (`service.name = oute-maquina`) têm tabela própria, `machine_samples`: uma linha por leitura. Nada é apagado: quatro máquinas somam perto de 350 MB por ano, e um ano inteiro abre em menos de 100 ms.
- O nome de cada máquina nas telas fica em `[machine_names]`, no `config.toml`.
- Falta ligar o envio: o coletor do oute-kit ainda manda as medidas só para o bucket. Até lá, as máquinas aparecem como "sem medidas".

**No servidor:** ainda não instalada.

## 1.0.1 (29/12/2026)

As travas do repositório. O studio em si não muda.

- A main só muda por PR, com o check `testes` verde, sem push forçado e sem apagar. `admin/proteger-main` liga isso e os avisos do Dependabot, e confere no fim.
- O CI procura segredos no histórico inteiro e vulnerabilidades com correção na imagem.
- O Dependabot propõe as atualizações toda segunda, sem merge automático.
- A imagem sai sem o pip, que só serve na montagem e trazia uma cópia antiga do setuptools.

**No servidor:** ainda não instalada.

## 1.0.0 (29/12/2026)

O agent-studio passa a ter repositório, imagem e comando próprios. As telas e os bancos são os mesmos de quando ele morava no oute-agent (0.8.27).

- Imagem só com o studio.
- `oute-studio`: sobe, para, copia, reenvia do bucket e remonta o estado. Antes de subir, confere segredos, pastas, banco e rede, e recusa se o studio do oute-agent ainda estiver na máquina.
- As pastas dos dados são obrigatórias. Sem elas, o Docker criaria um banco vazio no lugar do histórico.
- O oute-mini entra nas máquinas 24x7, como já está no servidor por edição à mão.

**No servidor:** ainda não instalada.
