# Histórico de versões do oute-studio

Da mais nova para a mais antiga. Cada versão tem uma tag e uma [release](https://github.com/renatobardi/oute-studio/releases).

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
