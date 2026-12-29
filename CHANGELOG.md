# Histórico de versões do oute-studio

Da mais nova para a mais antiga. Cada versão tem uma tag e uma [release](https://github.com/renatobardi/oute-studio/releases).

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
