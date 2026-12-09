## Novidades

- ⚡ **Bem mais leve:** a aba **Gastos** não relê mais todo o histórico de transcripts a cada atualização. Ela mantém um índice incremental (salvo em cache) e lê só o que mudou. Com 30 dias de histórico, o app caía de ~40s de CPU a cada 10 min e ~560 MB de memória para ~2s na abertura e ~120 MB.
- 🚀 **Abertura mais rápida:** a reconstrução das sessões abertas lê só o fim de cada transcript.
- 👥 **Correção:** dá pra conectar duas contas da **mesma organização**; adicionar a segunda não substitui mais a primeira. O email aparece sob o nome da org.
- 🛠️ **Correção:** a janela "Claude Gauge Settings" não abre mais em branco.

A primeira abertura depois de atualizar monta o índice de gastos (alguns segundos de CPU); as seguintes já usam o cache.

## Instalar (macOS)

1. Baixe o `ClaudeGauge.zip` abaixo, descompacte e mova **ClaudeGauge.app** para `/Aplicativos`.
2. Primeira abertura: **botão direito no app → Abrir** (ou *Ajustes → Privacidade e Segurança → Abrir Assim Mesmo*). O app não é notarizado (projeto gratuito).
3. Se aparecer "nenhuma conta conectada", abra o popover → **Configurações → Conta → Entrar com Claude** → autorize no navegador e cole o código. Pra uma segunda org, use **Adicionar outra conta**.

Para receber as notificações, autorize o ClaudeGauge em *Ajustes do Sistema → Notificações* (o app também pede na primeira execução).

Requer macOS 14+ e uma conta Claude (Pro / Max / Team).

## Instalar (Linux)

```bash
sudo apt-get install libayatana-appindicator3-dev libnotify-dev
tar -xzf claudegauge-linux-x86_64.tar.gz
cd claudegauge-linux-x86_64
./install.sh
claudegauge
```

Login próprio (opcional, sem Claude Code): `claudegauge login`. **GNOME puro** precisa da extensão [AppIndicator Support](https://extensions.gnome.org/extension/615/appindicator-support/); KDE/XFCE/Cinnamon funcionam de fábrica.
