# LoL Auto — Auto Accept, Auto Ban e Auto Pick por rota

Janelinha leve para **League of Legends** que:

- ✅ **Aceita a fila sozinha** (com atraso opcional de até 8 segundos)
- 🚫 **Bane automaticamente** o campeão que você escolher
- 🎯 **Escolhe seu campeão** por ordem de prioridade
- 🧭 Tudo **por rota**: Topo, Selva, Meio, Atirador, Suporte e Geral — nada de pegar Zed quando cair de atirador
- 🔔 **Som por evento**: fila aceita, ban feito, pick feito e quando precisa de você (sons do Windows ou seu próprio .wav/.mp3)

![LoL Auto](docs/screenshot.png)

Sem instalar nada: é um script PowerShell que já vem no Windows. Não mexe no jogo, só conversa com a API local do próprio cliente do LoL (a mesma usada por apps como Blitz e Porofessor).

## Como usar

1. Baixe o projeto: botão verde **Code → Download ZIP** e extraia em uma pasta.
2. Dê dois cliques em **`LoL Auto.bat`**.
3. Marque o que quer ligar e configure cada rota:
   - Clique na rota (Topo, Selva, Meio…) para editar o **ban** e os **3 picks** dela.
   - Os nomes têm autocompletar quando o cliente está aberto.
4. Deixe a janela aberta enquanto joga. Pode abrir antes ou depois do cliente.

As opções ficam salvas em `settings.json`, ao lado do script.

## Regras

| Situação | O que acontece |
|---|---|
| Fila encontrada | Aceita (depois do atraso, se configurado). Se você recusou manualmente, não aceita por cima. |
| Sua vez de banir | Bane o campeão da sua rota. Se a rota estiver sem ban, usa o ban de **Geral**. |
| O cliente não confirma o ban | Tenta de novo a cada segundo e só avisa que baniu quando o cliente confirmar. |
| Aliado marcou o campeão que você ia banir | Não bane e avisa no histórico. |
| Antes da sua vez de escolher | Deixa marcado (hover) o primeiro campeão disponível da sua lista. |
| Sua vez de escolher | Confirma o pick (desligue **Confirmar sozinho** para só marcar). |
| Campeão banido, já escolhido, que você não tem ou que um aliado marcou | Pula para o próximo da lista. |
| Rota sem nenhum pick configurado | Não escolhe nada. |
| Fila sem rota (normal às cegas, etc.) | Usa a configuração de **Geral**. |

## Requisitos

- Windows 10 ou 11 (PowerShell 5.1, já incluso)
- Cliente do League of Legends

Se o Windows avisar sobre o script, o `.bat` já roda com `-ExecutionPolicy Bypass` só para este arquivo.

## Aviso

Projeto independente, sem relação com a Riot Games. Usa a API local do cliente (LCU), que a Riot não suporta oficialmente; use por sua conta e risco. League of Legends é marca registrada da Riot Games, Inc.

## Licença

[MIT](LICENSE)
