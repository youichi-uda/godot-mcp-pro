# Godot MCP Pro の導入

English: [INSTALL.md](INSTALL.md)

このページはフル版（有料パッケージ）の説明です。無料版の導入は [README](README.md#quick-start)（英語）にあります。

必要なのは **Godot 4.4 以降**です。サーバーは Node.js で動きます。

- **Windows:** 同梱しています。ほかに入れるものも、取得するものもありません。
- **macOS と Linux:** Node.js 18 以降がなければ、セットアップが確認のうえで公式版（nodejs.org から約 60 MB）をこのフォルダの中に用意します。SHA-256 を照合し、パスワードは不要で、システムのほかの部分は変えません。

すでに Node.js 18 以降が入っていれば、そちらを使います。ただし 26.0.0〜26.15.0 は、重大な脆弱性（CVE-2026-143945）があるため使いません。26.15.1 以降に更新してください。

## 導入

1. ZIP を、置いたままにできる場所へ丸ごと展開します（AI クライアントがここからサーバーを起動します）。
2. セットアップを始めます。
   - **Windows:** `setup.cmd` をダブルクリック。「発行元を確認できませんでした」と表示されることがあります。このファイルに電子署名がないためです。購入したお店からダウンロードした ZIP なら、「実行」を選んでください
   - **macOS / Linux:** ターミナルで `sh setup.sh`
3. 使う Godot プロジェクトと AI クライアントを選びます。
4. Godot でプロジェクトを開き、プロジェクトのフォルダで AI クライアントを起動します。つながると、エディタ下部の MCP Pro パネルに緑の点が出ます。

セットアップは、プラグインを `addons/godot_mcp` に入れて有効にし、AI クライアントの設定にサーバーを加え、最後にクライアントと同じ方法でサーバーを起動して確かめます。設定ファイルにあるほかのサーバーや項目はそのまま残り、書き換えるファイルは先に控えを取ります。

質問なしで進める場合:

```bash
sh setup.sh setup --project ~/games/mygame --client claude-code,codex --yes
```

（Windows は `setup.cmd setup …`）macOS と Linux で Node.js がないときは、`--yes` がその取得への同意も兼ねます。

`--client` を省くと、`.mcp.json` と、プロジェクト内で見つかったほかのクライアントの設定（`.cursor/mcp.json` など）に書き込みます。PC 全体の設定を使うクライアント（Codex、Claude Desktop、Cline）は、指定したときか、すでにこのサーバーが登録されているときだけ変更します。

クライアント名: `claude-code`、`codex`、`claude-desktop`、`cursor`、`vscode`、`antigravity`、`gemini`、`windsurf`、`junie`、`opencode`、`cline`、または `all`。`--dry-run` を付けると、変更点だけを表示します。

セットアップを使わずに **Claude Desktop** に入れる場合は、`godot-mcp-pro.mcpb` をダブルクリックします。入るのはサーバーだけです。プラグインは `setup.cmd` で入れるか、`addons/godot_mcp` をプロジェクトに写して「プロジェクト > プロジェクト設定 > プラグイン」で有効にしてください。

## うまく動かないとき

| コマンド（macOS / Linux は `sh setup.sh`） | 内容 |
|---|---|
| `setup.cmd doctor --project <フォルダ>` | 原因を調べます（Node.js、サーバー、プラグイン、クライアントの設定、ポート、開いているエディタの応答、ほかに開いているプロジェクト）。何も変更しません |
| `setup.cmd repair --project <フォルダ>` | doctor が見つけた問題を直します |
| `setup.cmd undo` | 直前の実行で変えたファイルをすべて元に戻します。`undo --list` で履歴を表示します |

セットアップの後に自分で編集したファイルは、`undo` が上書きせずに止まります。

**Node.js を取得できない、または起動しないとき**（接続なし、プロキシ、ウイルス対策ソフト、古い OS など）は、Node.js 18 以降（26 系は 26.15.1 以降。[nodejs.org](https://nodejs.org) の LTS 版、またはパッケージマネージャー）を自分で入れて、セットアップをもう一度実行してください。取得が途中で切れても、ファイルは残りません。プロキシがある場合は、`sh setup.sh` の前に `https_proxy` を設定します。`GMP_NODE_MIRROR` で、`https://nodejs.org/dist` と同じ構成の別の取得先を指定できます。

## 更新

1. Godot と AI クライアントを閉じ（動いている Node.js は Windows では置き換えられません）、新しい ZIP を**前のフォルダに上書き**で、または別の場所に展開します。
2. セットアップ（または `repair`）をもう一度実行します。プラグインが新しくなり、モードやポートなどの設定は残ります。そのあと Godot を起動します。

Godot を開いたままプラグインのファイルを入れ替えた場合は、Godot を閉じて、もう一度起動してください。それまでは、前の版の一部が残ったまま動くことがあります。

これまでの設定はそのまま動きます。1.24 での例外は 1 つです。サーバーを `--http` で起動し、**WSL・Docker・別の PC から**つないでいる場合は、`--http-host` の指定が必要になりました（[HTTP でつなぐ場合](#http-でつなぐ場合)）。新しい版の有無は `setup.cmd check-update` で確かめられます。

## モード

ツールの数や定義の大きさの制限は、クライアントごとに違います。`--mode` で選べます。指定しなければ、クライアントに合うものが選ばれます。

| モード | ツール数 | 向いている環境 |
|---|---|---|
| `full`（既定） | 209 | Claude Code、Codex、Cursor、VS Code、Cline。定義を必要なときだけ読むか、余裕があるクライアント |
| `code` | 3 | すべての定義を最初に読み込むクライアント。AI が短い JavaScript を書いて 209 のツールを呼びます |
| `3d` | 100 | ツール 100 個までのクライアントで 3D を作るとき |
| `lite` | 94 | ツール 100 個までのクライアント（Windsurf、Junie、Gemini CLI） |
| `minimal` | 35 | OpenCode、文脈の小さいローカルモデル |

`setup.cmd setup --project <フォルダ> --client cursor --mode code` で切り替え、`--mode full` で戻します。

## 手作業で入れる場合

1. `addons/godot_mcp` をプロジェクトの `addons` に写し、「プロジェクト > プロジェクト設定 > プラグイン」で有効にします。
2. クライアントの MCP 設定にサーバーを加えます。Claude Code ならプロジェクトのフォルダの `.mcp.json` です。

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["/path/to/godot-mcp-pro/server/build/index.js"]
    }
  }
}
```

Node.js を入れていない場合、`command` にはフォルダの中の Node.js をフルパスで書きます。Windows は `C:/…/runtime/win-x64/node.exe`、ほかはセットアップが取得した `/…/runtime/<システム名>/node` です。この文書にあるほかの `node …` も同じように読み替えてください。

モードはパスの後ろに書きます: `"args": ["/path/to/…/index.js", "--code"]`

`GODOT_MCP_PORT` は、理由がなければ指定しないでください。サーバーが 6505〜6509 の空いているポートを使い、プラグインが見つけます。プロジェクトごとに好きなポートを決めたい場合（番号は自由。AI のセッションを同時に 6 つ以上使うときは必要）は、`GODOT_MCP_PORT` と、プロジェクト設定 `godot_mcp_pro/allowed_ports` に同じ番号を書いてください。詳しくは [README.md](README.md#environment-variables) の「A port for each project」にあります。環境変数の一覧は [README.md](README.md#environment-variables) にあります。

**Godot でプロジェクトを 2 つ以上開く場合**は、設定に `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }` を加えてください。サーバーは、ほかのプロジェクトには何も送りません。指定しないと、先につながったエディタを使うため、目的のプロジェクトとは限りません。`GODOT_MCP_PORT` とプロジェクト設定の `godot_mcp_pro/allowed_ports` では防げません。フォルダは正しく書いてください。1.25 からは、違うフォルダを書くと必ず断り、両方のフォルダ名をエラーに出します。

## HTTP でつなぐ場合

URL で接続するクライアントだけに必要です。サーバーを自分で起動し、動かしたままにします。

```bash
node /path/to/godot-mcp-pro/server/build/index.js --http
```

接続先は `http://127.0.0.1:8001/mcp` です（`localhost` ではなく `127.0.0.1` と書いてください）。ポートは `--http-port <番号>` で変えられます。複数のクライアントから同時に使え、閉じたクライアントもつなぎ直せます。

**1.24 から、つながるのはこの PC の中からだけです。** WSL・Docker・別の PC からつなぐ場合は、相手が使うこの PC のアドレスを `--http --http-host 192.168.1.20` のように指定し、URL にも同じアドレスを書きます。`0.0.0.0` を指定すると、すべてのネットワークに開きます。

認証はありません。そのアドレスに届く相手は、開いているエディタを操作できます（任意の GDScript をこの PC で実行することを含む）。すべての機器を信頼できるネットワークでだけ使ってください。

## 確認した環境

| 環境 | 状況 |
|---|---|
| Ubuntu 22.04 x64、Godot 4.4.1・4.8 stable | この版で確認: C# を除く回帰試験（コンテナーの中、仮想の X11 画面、ソフトウェア描画）と、1.28.0 からの上書き |
| Ubuntu 22.04 x64、Godot 4.5.1・4.6.2・4.7.2 stable | この版で確認: シーン・ノード・資源ファイル・保存の試験（同じコンテナー）。回帰試験の全部ではありません |
| macOS 27（Apple シリコン）、Godot 4.4.1・4.8 stable | この版で確認: C# を除く回帰試験 |
| Windows 11 x64、Godot 4.4.1・4.8 stable | この版で確認: 回帰試験と、1.28.0 からの上書き。4.6.2 は v1.27.0、4.5.1・4.7.2 .NET は v1.26.0 で確認し、この版では未実施 |
| C# と Godot .NET 4.4.1・4.8、Windows 11 | この版で確認。macOS と Linux では**未確認** |
| Node.js を PATH から外した状態からのセットアップ: Windows 11 | この版で確認（setup・doctor・undo・サーバーの起動）。Godot との接続は含みません |
| Node.js がない状態からのセットアップ: macOS（Apple シリコン）、Ubuntu x64 | 1.30.3 で確認（Node.js 26.15.1 の取得、setup・doctor・repair・undo、サーバーの起動） |
| Node.js がない状態からのセットアップ: macOS（Intel）、Linux arm64 | **未確認** |
| ARM 版 Windows | **未確認**。同梱の Node.js は x64 版で、Windows 11 のエミュレーションで動く想定です |

ほかのディストリビューション、Flatpak 版・Steam 版の Godot、Wayland は未確認です。Claude Desktop に Linux 版はありません。

## 問い合わせ

abyo.software@gmail.com または [Discord](https://discord.gg/zJ2u5zNUBZ)。`setup.cmd doctor` の出力を添えてください。
