# Histórico de versões do oute-studio

Da mais nova para a mais antiga. Cada versão tem uma tag e uma [release](https://github.com/renatobardi/oute-studio/releases).

## 1.0.0 (29/12/2026)

O agent-studio passa a ter repositório, imagem e comando próprios. As telas e os bancos são os mesmos de quando ele morava no oute-agent (0.8.27).

- Imagem só com o studio.
- `oute-studio`: sobe, para, copia, reenvia do bucket e remonta o estado. Antes de subir, confere segredos, pastas, banco e rede, e recusa se o studio do oute-agent ainda estiver na máquina.
- As pastas dos dados são obrigatórias. Sem elas, o Docker criaria um banco vazio no lugar do histórico.
- O oute-mini entra nas máquinas 24x7, como já está no servidor por edição à mão.

**No servidor:** ainda não instalada.
