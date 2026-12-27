> **Language:** [English](FULL-VERSION.md) | 日本語 | [Português (BR)](README.pt-br.md) | [Español](README.es.md) | [Русский](README.ru.md) | [简体中文](README.zh.md) | [हिन्दी](README.hi.md)

# Godot MCP Pro

AI駆動のGodotゲーム開発のためのプレミアムMCP（Model Context Protocol）サーバー。ClaudeなどのAIアシスタントをGodotエディタに直接接続し、**209の強力なツール**を提供します。

## アーキテクチャ

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **リアルタイム**: WebSocket接続により即座にフィードバック。ファイルポーリング不要
- **エディタ統合**: GodotのエディタAPI、UndoRedoシステム、シーンツリーにフルアクセス
- **JSON-RPC 2.0**: 適切なエラーコードと提案を備えた標準プロトコル

**確認した環境:** 1.25はWindows 11のGodot 4.4.1、4.5.1、4.6.2、4.8 stable、4.7.2 .NETで試しました。macOSとLinuxでは、この版を試していません。1.24のときにmacOS（Apple silicon）とUbuntu（x64）で試したのもセットアップだけで、Godotは起動していません。

## このリポジトリの内容

> このリポジトリには、[無料版](../README.md)（63ツール。サーバーとプラグイン）と、両方の版で使うプラグインが入っています。無料版は [Releases](https://github.com/youichi-uda/godot-mcp-pro/releases/latest) からダウンロードできます。このページで説明しているフル版（209ツール）のサーバーは、有料パッケージに入っています（**買い切り**、生涯アップデート付き）:
>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
> - **BOOTH で購入（円）· ¥2,300**: <https://abyo-software.booth.pm/items/9326282>
>
> ここの `server/` フォルダは無料版のサーバーです。

## クイックスタート

Godot 4.4以降が必要です。WindowsのパッケージにはNode.jsが入っています。macOSとLinuxでは、Node.jsがなければセットアップが公式版をフォルダの中に取得します。（Windows on Armはx64版を使います。動作は未確認です。）有料のフルパッケージで:

1. zipを、置いたままにできる場所に展開します。
2. Windows: **`setup.cmd`** をダブルクリック。macOS / Linux: `sh setup.sh`。プロジェクトと使うAIクライアントを選びます。
3. Godotでプロジェクトを開き、プロジェクトのフォルダでAIクライアントを起動します。

セットアップは、プラグインを入れて有効にし、クライアントの設定にサーバーを加え（ほかの項目はそのまま）、結果を確かめます。`setup.cmd doctor --project <dir>` は問題を見つけ、`repair --project <dir>` は直し、`undo` は最後の実行で変えたファイルを元に戻します。`npm install` もビルドも不要です。詳細、更新、手作業での導入: [INSTALL.ja.md](../INSTALL.ja.md)（[English](../INSTALL.md)）。

**Claude Desktop** をセットアップなしで入れる場合: zipの `godot-mcp-pro.mcpb` をダブルクリックします。プラグインは引き続きプロジェクトに入れます。

### 1. モードの選択

Godot MCP Proは、各クライアントのツール数や定義の大きさの上限に合わせて複数のモードを提供します:

| モード | ツール数 | 最適な用途 |
|------|-------|----------|
| **Full**（デフォルト） | 209 | Claude Code, Cline, VS Code Copilot, Cursor |
| **Code** (`--code`) | 3 | すべてのツール定義をコンテキストに入れるクライアント |
| **3D** (`--3d`) | 100 | 3Dが必要なAntigravityなど、ツール上限100のクライアント |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode、コンテキストの小さいローカルLLM |

**Code**は、3つのツールで209すべてに届きます。AIが読む定義は約220,000文字ではなく約5,000文字です。

`--3d`はコアツールに加えて物理、AnimationTree、ナビゲーションを含みますが、100ツールの上限に収めるため`uid_to_project_path`、`project_path_to_uid`、`compare_screenshots`、`clear_output`、`close_script`、`reload_open_scripts`、`set_anchor_preset`、`click_button_by_text`、`clear_editor_selection`、`reload_plugin`、`build_csharp`、`show_editor_dock`を除外しています。

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["/path/to/server/build/index.js", "--lite"]
    }
  }
}
```

最小構成にするには`--lite`を`--minimal`に置き換えてください。

- **Lite**に含まれるもの: project、scene、node、script、editor、input、runtime、input_mapツール。
- **Minimal**に含まれるもの: 35の必須ツール — プロジェクト情報、シーン管理、ノードCRUD、スクリプト編集、エディタエラー、入力シミュレーション、ランタイム検査。

Godotでプロジェクトを2つ以上開くときは、サーバーの設定に`"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }`を加えてください。ほかのプロジェクトには何も送りません。指定しないと、先につながったエディタを使うため、目的のプロジェクトとは限りません。

### 2. CLIモード（MCPの代替）

MCP非対応のクライアントや、コンテキストのオーバーヘッドをゼロにしたい場合は、ターミナル/bashツールからCLIを直接使用します。ビルドは不要です。zipのサーバーはそのまま動きます。

```bash
# Top-level help — shows all command groups
node /path/to/server/build/cli.js --help

# Group help — shows commands in a group
node /path/to/server/build/cli.js node --help

# Command help — shows options for a command
node /path/to/server/build/cli.js node add --help

# Execute
node /path/to/server/build/cli.js project info
node /path/to/server/build/cli.js scene play
node /path/to/server/build/cli.js node add --type CharacterBody3D --name Player
```

`/path/to/`はファイルを展開した実際のパスに置き換えてください。

CLIはWebSocket経由でGodotエディタプラグインに直接接続します。必要なもの:
- MCPプラグインを有効にした状態でGodotエディタが起動していること
- 6510〜6514の範囲に空きポートがあること

**利点**: LLMはすべてのツール定義を最初に読み込む代わりに、`--help`を通じて段階的に機能を把握できます。ツール数の上限に関係なく、ターミナルにアクセスできるあらゆるLLMクライアントで動作します。

### 3. クライアント互換性

| クライアント | 推奨モード | 備考 |
|--------|-----------------|-------|
| Claude Code | Full（デフォルト） | ツールの遅延読み込み — コンテキストコストは最小 |
| VS Code Copilot | Full | Virtual Toolsがツールを自動グループ化 |
| OpenAI Codex CLI | Full | MCPSearchが超過分を遅延読み込み |
| Cline | Full | 厳密な上限なし。`enabledTools`でホワイトリスト指定可 |
| Roo Code | Full | 厳密な上限なし |
| Windsurf | Lite | ツール上限100 |
| JetBrains Junie | Lite | ツール上限100 |
| Gemini CLI | Lite | クライアント上限約100。細かい制御には`excludeTools`を使用 |
| Cursor | Full | ツール上限は撤廃（Dynamic Context Discovery） |
| OpenCode | MinimalまたはCLI | ツールが約40を超えるとモデルの性能が低下 |
| ローカルLLM（LM Studioなど） | MinimalまたはCLI | コンテキストウィンドウがボトルネック |

### 4. 使い方

プラグインを有効にした状態でGodotプロジェクトを開き、Claude Codeを使ってエディタを操作します。

## AIの変更を元に戻す

ツールが初めてプロジェクトを変える前に、プラグインが自動でチェックポイント（控え）を作ります。MCP Proパネルの**History**タブに、その後に変わった所が行ごとに出て、ツール、エディタでの自分、Godotの外のどれが変えたかも分かります。ツールの変更を全部でも、選んだファイルだけでも戻せます。自分の変更が自動で選ばれることはありません。戻す前に今の状態も控えるので、戻したことを取り消せます。

FullとCodeでは、AIも自分の変更を戻せます。Lite、3D、Minimalでも控えは作られ、パネルから戻せます。

**Gitの代わりにはなりません。** 控えはプロジェクトの中の`.godot_mcp/`に入り（Gitの対象外）、合わせて1 GBまでです。ファイルの中身がそのまま入るので、プロジェクトを人に渡すときはこのフォルダを除いてください。1つ20 MBを超えるバイナリファイルと、合計500 MBを超える分は控えません。大きなプロジェクトでは最初の控えに時間がかかり（手元のPCで1万ファイルに30〜45秒）、その間、変更するツールは待つように答えます。最初のチェックポイントより前や、プロジェクトのフォルダの外は戻せません。ほかの制限: [Known limits](FULL-VERSION.md#known-limits-of-125)（英語）。

## 全209ツール

### プロジェクトツール (10)
| ツール | 説明 |
|------|-------------|
| `get_project_info` | プロジェクトのメタデータ、バージョン、ビューポート、オートロード |
| `get_filesystem_tree` | フィルタリング付き再帰的ファイルツリー |
| `search_files` | ファジー/globファイル検索（Godot 4.8+では`fuzzy`指定時にエンジンのFuzzySearchでランキング） |
| `search_in_files` | プロジェクトファイル内のコンテンツ検索 |
| `get_project_settings` | project.godotの設定を読み取り |
| `set_project_setting` | エディタAPI経由でプロジェクト設定を変更 |
| `uid_to_project_path` | UID → res:// 変換 |
| `project_path_to_uid` | res:// → UID 変換 |
| `add_autoload` | オートロードシングルトンを登録 |
| `remove_autoload` | オートロードシングルトンを削除 |

### シーンツール (11)
| ツール | 説明 |
|------|-------------|
| `get_scene_tree` | 階層付きライブシーンツリー |
| `get_scene_file_content` | .tscnファイルの生コンテンツ |
| `create_scene` | 新規シーンファイルを作成 |
| `open_scene` | エディタでシーンを開く |
| `reload_scene_from_path` | エディターの外で変わったファイルから、開いているシーンを読み直す |
| `delete_scene` | シーンファイルを削除 |
| `add_scene_instance` | シーンを子ノードとしてインスタンス化 |
| `play_scene` | シーンを実行（main/current/custom） |
| `stop_scene` | 実行中のシーンを停止 |
| `save_scene` | 現在のシーンをディスクに保存 |
| `get_scene_exports` | シーンファイル内のスクリプト付き全ノードの@export変数を一覧表示 |

### ノードツール (17)
| ツール | 説明 |
|------|-------------|
| `add_node` | 型とプロパティを指定してノードを追加 |
| `delete_node` | ノードを削除（Undo対応） |
| `duplicate_node` | ノードと子ノードを複製 |
| `move_node` | ノードの移動/親の変更 |
| `update_property` | 任意のプロパティを設定（型の自動解析） |
| `get_node_properties` | ノードの全プロパティを取得 |
| `add_resource` | Shape/Materialなどをノードに追加 |
| `set_anchor_preset` | Controlのアンカープリセットを設定 |
| `rename_node` | シーン内のノード名を変更 |
| `connect_signal` | ノード間のシグナルを接続 |
| `disconnect_signal` | シグナル接続を切断 |
| `get_node_groups` | ノードが所属するグループを取得 |
| `set_node_groups` | ノードのグループ所属を設定 |
| `find_nodes_in_group` | グループ内の全ノードを検索 |
| `get_editor_selection` | シーンドックで選択中のノードを取得 |
| `select_nodes` | シーンドックでノードを選択（任意でフォーカス/インスペクト） |
| `clear_editor_selection` | シーンドックの選択を解除 |

### スクリプトツール (12)
| ツール | 説明 |
|------|-------------|
| `list_scripts` | クラス情報付きで全スクリプトを一覧表示 |
| `read_script` | スクリプトの内容を読み取り |
| `create_script` | テンプレートから新規スクリプトを作成 |
| `edit_script` | 検索/置換または全体編集 |
| `attach_script` | スクリプトをノードにアタッチ |
| `validate_script` | GDScriptの構文を検証 |
| `lint_gdscript` | 書く前・書いた後の GDScript を検査：エラー、解析器の警告、プロジェクトのインデント設定とのずれ、修正案 |
| `get_class_reference` | エディタと同じ版の Godot クラスリファレンスをオフラインで参照（引数つきの形と説明） |
| `build_csharp` | プロジェクトの C# コード（Godot .NET）を dotnet CLI でビルドし、コンパイルエラーと警告をファイル・行・コード付きで返す |
| `close_script` | スクリプトエディタのタブを閉じる。破棄を指示しない限り未保存の編集があると拒否（Godot 4.7+） |
| `reload_open_scripts` | 開いているスクリプトをディスクから再読み込み。未保存のバッファは保持（Godot 4.7+） |
| `get_open_scripts` | エディタで開いているスクリプトを一覧表示 |

### エディタツール (16)
| ツール | 説明 |
|------|-------------|
| `get_editor_errors` | エラーとスタックトレースを取得 |
| `get_output_log` | 出力パネルの内容を取得 |
| `get_editor_screenshot` | エディタのビューポートをキャプチャ |
| `get_game_screenshot` | 実行中のゲームをキャプチャ |
| `execute_editor_script` | エディタで任意のGDScriptを実行 |
| `clear_output` | 出力パネルをクリア |
| `get_signals` | ノードの全シグナルを接続情報付きで取得 |
| `reload_plugin` | MCPプラグインを再読み込み（自動再接続） |
| `reload_project` | ファイルシステムを再スキャンしスクリプトを再読み込み |
| `compare_screenshots` | 2つのスクリーンショットを比較 |
| `set_auto_dismiss` | エディタのブロッキングダイアログ（「ディスクから再読み込みしますか？」など）を自動で閉じる |
| `get_editor_camera` | 3Dエディタカメラの位置/回転/FOVを取得（4.6+ではスナップ設定も） |
| `set_editor_camera` | 3Dエディタカメラを移動してビューを構図決め |
| `get_unsaved_state` | 未保存の変更があるシーン/スクリプトを報告（未保存リストはGodot 4.7+が必要） |
| `save_all` | 開いている全シーンと変更済みスクリプトバッファを保存し、保存内容を報告（スクリプトはGodot 4.7+が必要） |
| `show_editor_dock` | エディタのドックまたはメイン画面を前面に表示（2D、3D、Script、Game、FileSystem、Inspector、Output など）。名前を指定せずに呼び出すと一覧を返す（メイン画面以外のドックはGodot 4.6+が必要） |

### 入力ツール (5)
| ツール | 説明 |
|------|-------------|
| `simulate_key` | キーボードのキー押下/解放をシミュレート |
| `simulate_mouse_click` | 指定位置でのマウスクリックをシミュレート |
| `simulate_mouse_move` | マウス移動をシミュレート |
| `simulate_action` | GodotのInput Actionをシミュレート |
| `simulate_sequence` | フレーム遅延付きの入力イベントシーケンス |

### 入力マップツール (2)
| ツール | 説明 |
|------|-------------|
| `get_input_actions` | 全入力アクションを一覧表示 |
| `set_input_action` | 入力アクションを作成/変更 |

### ランタイムツール (20)
| ツール | 説明 |
|------|-------------|
| `get_game_scene_tree` | 実行中ゲームのシーンツリー |
| `get_game_node_properties` | 実行中ゲームのノードプロパティ |
| `set_game_node_property` | 実行中ゲームのノードプロパティを設定 |
| `execute_game_script` | ゲームコンテキストでGDScriptを実行 |
| `capture_frames` | 複数フレームのスクリーンショットキャプチャ |
| `record_frames` | 多数のフレームをディスク上のPNGファイルに記録 |
| `monitor_properties` | プロパティ値を時系列で記録 |
| `watch_signals` | 一定時間、ノードのシグナル発火をログ記録 |
| `start_recording` | 入力の記録を開始 |
| `stop_recording` | 入力の記録を停止 |
| `replay_recording` | 記録した入力を再生 |
| `find_nodes_by_script` | スクリプトでゲームノードを検索 |
| `get_autoload` | オートロードノードのプロパティを取得 |
| `find_ui_elements` | ゲーム内のUI要素を検索 |
| `click_button_by_text` | テキスト内容でボタンをクリック |
| `wait_for_node` | ノードの出現を待機 |
| `find_nearby_nodes` | 指定位置付近のノードを検索 |
| `navigate_to` | 目標位置へナビゲート |
| `move_to` | キャラクターを目標まで歩かせる |
| `batch_get_properties` | 複数ノードのプロパティを一括取得 |

### アニメーションツール (6)
| ツール | 説明 |
|------|-------------|
| `list_animations` | AnimationPlayer内の全アニメーションを一覧表示 |
| `create_animation` | 新規アニメーションを作成 |
| `add_animation_track` | トラックを追加（value/position/rotation/method/bezier）、補間モードを指定可能（makimaはGodot 4.8+） |
| `set_animation_keyframe` | トラックにキーフレームを挿入 |
| `get_animation_info` | 全トラック/キーを含むアニメーションの詳細情報 |
| `remove_animation` | アニメーションを削除 |

### TileMapツール (6)
| ツール | 説明 |
|------|-------------|
| `tilemap_set_cell` | 単一のタイルセルを設定 |
| `tilemap_fill_rect` | 矩形領域をタイルで塗りつぶし |
| `tilemap_get_cell` | セルのタイルデータを取得 |
| `tilemap_clear` | 全セルをクリア |
| `tilemap_get_info` | TileMapLayerの情報とタイルセットのソース |
| `tilemap_get_used_cells` | 使用中セルの一覧 |

### テーマ & UIツール (9)
| ツール | 説明 |
|------|-------------|
| `create_theme` | Themeリソースファイルを作成 |
| `set_theme_color` | テーマカラーのオーバーライドを設定 |
| `set_theme_constant` | テーマ定数のオーバーライドを設定 |
| `set_theme_font_size` | テーマのフォントサイズのオーバーライドを設定 |
| `set_theme_stylebox` | StyleBoxFlatのオーバーライドを設定 |
| `setup_control` | Control/Containerのレイアウトを1回の呼び出しで設定（Godot 4.8+では`fit_text`でフォントサイズを自動調整） |
| `add_virtual_joystick` | 入力アクションに紐づくオンスクリーンVirtualJoystickを追加（Godot 4.7+） |
| `set_theme_sound` | Controlのテーマサウンドオーバーライドを設定/削除（pressed_sound、hover_sound、focus_sound など）（Godot 4.8+）。`theme_path` + `theme_type` でテーマリソースにも設定可（その型の全コントロールに適用） |
| `get_theme_info` | テーマのオーバーライド情報を取得（Godot 4.8+ではサウンドオーバーライドも） |

### プロファイリングツール (2)
| ツール | 説明 |
|------|-------------|
| `get_performance_monitors` | 全パフォーマンスモニター（FPS、メモリ、物理など） |
| `get_editor_performance` | パフォーマンスの簡易サマリー |

### バッチ & リファクタリングツール (7)
| ツール | 説明 |
|------|-------------|
| `find_nodes_by_type` | 指定型の全ノードを検索 |
| `find_signal_connections` | シーン内の全シグナル接続を検索 |
| `batch_set_property` | 指定型の全ノードにプロパティを設定 |
| `batch_add_nodes` | ノードツリー全体を1回の呼び出しで追加 |
| `find_node_references` | プロジェクトファイル内をパターン検索 |
| `get_scene_dependencies` | リソースの依存関係を取得 |
| `cross_scene_set_property` | 全シーンにまたがってプロパティを設定 |

### シェーダーツール (6)
| ツール | 説明 |
|------|-------------|
| `create_shader` | テンプレートからシェーダーを作成 |
| `read_shader` | シェーダーファイルを読み取り |
| `edit_shader` | シェーダーを編集（置換/検索置換） |
| `assign_shader_material` | ShaderMaterialをノードに割り当て |
| `set_shader_param` | シェーダーパラメータを設定 |
| `get_shader_params` | 全シェーダーパラメータを取得 |

### エクスポートツール (4)
| ツール | 説明 |
|------|-------------|
| `list_export_presets` | エクスポートプリセットを一覧表示 |
| `export_project` | プリセットのエクスポートコマンドを取得 |
| `export_patch_pck` | 指定したベースパック以降に変更されたファイルのみを含むパッチPCKをエクスポート |
| `get_export_info` | エクスポート関連のプロジェクト情報 |

### リソースツール (5)
| ツール | 説明 |
|------|-------------|
| `read_resource` | .tresリソースのプロパティを読み取り |
| `edit_resource` | リソースのプロパティを編集 |
| `create_resource` | 新規.tresリソースを作成 |
| `get_resource_preview` | リソースのサムネイルを取得 |
| `wait_for_import` | 指定ファイルのインポート完了までスキャンして待機（ファイルごとの状態、タイムアウト） |

### 物理ツール (6)
| ツール | 説明 |
|------|-------------|
| `setup_collision` | ノードにコリジョンシェイプを追加 |
| `set_physics_layers` | コリジョンレイヤー/マスクを設定 |
| `get_physics_layers` | コリジョンレイヤー/マスク情報を取得 |
| `add_raycast` | RayCast2D/3Dノードを追加 |
| `setup_physics_body` | 物理ボディのプロパティを設定 |
| `get_collision_info` | コリジョンシェイプの詳細を取得 |

### 3Dシーンツール (9)
| ツール | 説明 |
|------|-------------|
| `add_mesh_instance` | プリミティブメッシュ付きMeshInstance3Dを追加 |
| `setup_lighting` | ライトノードを追加/設定（Godot 4.8+ではコンタクトシャドウに対応） |
| `set_material_3d` | StandardMaterial3Dのプロパティを設定 |
| `setup_environment` | WorldEnvironmentを設定 |
| `setup_camera_3d` | Camera3Dのプロパティを設定 |
| `add_gridmap` | GridMapノードをセットアップ |
| `get_gridmap_info` | GridMapを検査: MeshLibrary、範囲、アイテムごとの数、フィルタ済みセル（4.7+ではオクタントのサマリーも） |
| `add_trail_3d` | 移動するオブジェクトの後ろに描画されるTrail3Dリボンを追加（Godot 4.8+） |
| `focus_node` | 3Dエディタのカメラをノードに向けて画面いっぱいに表示（プリセット角度、占有率） |

### パーティクルツール (5)
| ツール | 説明 |
|------|-------------|
| `create_particles` | GPUParticles2D/3Dを作成 |
| `set_particle_material` | ParticleProcessMaterialを設定（`preserve_color`はGodot 4.8+） |
| `set_particle_color_gradient` | パーティクルのカラーグラデーションを設定 |
| `apply_particle_preset` | プリセットを適用（fire、smoke、sparksなど） |
| `get_particle_info` | パーティクルシステムの詳細を取得 |

### ナビゲーションツール (5)
| ツール | 説明 |
|------|-------------|
| `setup_navigation_region` | NavigationRegionを設定 |
| `bake_navigation_mesh` | ナビゲーションメッシュをベイク |
| `setup_navigation_agent` | NavigationAgentを設定 |
| `set_navigation_layers` | ナビゲーションレイヤーを設定 |
| `get_navigation_info` | ナビゲーション設定の情報を取得 |

### オーディオツール (6)
| ツール | 説明 |
|------|-------------|
| `get_audio_bus_layout` | オーディオバスレイアウト情報を取得 |
| `add_audio_bus` | オーディオバスを追加 |
| `set_audio_bus` | オーディオバスのプロパティを設定 |
| `add_audio_bus_effect` | オーディオバスにエフェクトを追加 |
| `add_audio_player` | AudioStreamPlayerノードを追加 |
| `get_audio_info` | オーディオ関連ノードの情報を取得 |

### AnimationTreeツール (9)
| ツール | 説明 |
|------|-------------|
| `create_animation_tree` | AnimationTreeを作成 |
| `get_animation_tree_structure` | ツリー構造を取得 |
| `add_state_machine_state` | ステートマシンにステートを追加 |
| `remove_state_machine_state` | ステートマシンからステートを削除 |
| `add_state_machine_transition` | ステート間のトランジションを追加 |
| `remove_state_machine_transition` | ステートのトランジションを削除 |
| `set_blend_tree_node` | ブレンドツリーのノードを設定 |
| `set_tree_parameter` | AnimationTreeのパラメータを設定 |
| `setup_ik_modifier` | Skeleton3DにIK SkeletonModifier3D（TwoBoneIK3D、CCDIK3D、FABRIK3Dなど）を追加・設定（Godot 4.6+） |

### 分析 & 検索ツール (6)
| ツール | 説明 |
|------|-------------|
| `find_unused_resources` | 参照されていないリソースを検索 |
| `analyze_signal_flow` | シグナル接続をマッピング |
| `analyze_scene_complexity` | シーンのパフォーマンスを分析 |
| `find_script_references` | スクリプト/リソースの使用箇所を検索 |
| `detect_circular_dependencies` | シーンの循環依存を検出 |
| `get_project_statistics` | プロジェクト全体の統計を取得 |

### テスト & QAツール (6)
| ツール | 説明 |
|------|-------------|
| `run_test_scenario` | 自動テストシナリオを実行 |
| `assert_node_state` | ノードのプロパティ値をアサート |
| `assert_screen_text` | 画面上のテキストを確認 |
| `run_stress_test` | パフォーマンスのストレステストを実行 |
| `set_game_speed` | 実行中ゲームのEngine.time_scaleを読み取り/設定（スローモーション/早送り） |
| `get_test_report` | テスト結果レポートを取得 |

### スモークテスト (1)
| ツール | 説明 |
|------|-------------|
| `run_smoke_test` | ゲーム全体を自動で一度遊ぶ: ボタンを押し、入力アクションを使い、すべてのシーンを開く。スクリプトのエラー（ファイル、行、直前の入力つき）、クラッシュ、固まり、押しても何も起きないボタンや隠れたボタン、終わらない落下、画面の画像を返す |

### バグ再現ツール (4)
| ツール | 説明 |
|------|-------------|
| `repro_record` | ゲームを起動し、固定のタイムステップと乱数シードで、すべての入力をフレーム単位で記録 |
| `repro_finish` | 記録を終了して一度再生し、最初の失敗を、値、直前の入力、スクリプトエラー、画像とともに返す |
| `repro_replay` | 同じ入力を再生（修正後など）: passes / still_fails / inconclusive を、修正前後の画像付きで返す |
| `repro_list` | 記録したバグを、最後の判定とともに一覧表示 |

### 参照ツール (2)
| ツール | 説明 |
|------|-------------|
| `find_broken_references` | 存在しないファイルへの参照を、ファイル、行、候補（同名のファイル、Gitでの名前変更）とともに表示。インポートに失敗したファイルも対象 |
| `repair_references` | 修復をdiffで表示。バックアップを取って適用し、再インポートして、ファイルが読み込めることを確認。元に戻すことも可能 |

### チェックポイントツール (4)
| ツール | 説明 |
|------|-------------|
| `checkpoint_create` | エディタの未保存の作業も含めて、名前付きのチェックポイントを作成 |
| `checkpoint_list` | チェックポイントを一覧表示 |
| `checkpoint_diff` | チェックポイントの後に変わった所を、行と変えた側（ツール、エディタでの自分、Godotの外）とともに表示 |
| `checkpoint_restore` | 戻す内容を表示。`apply: true`でツールの変更を元に戻す。自分の変更はそのまま残す |

### ヘッドレスツール (4)
| ツール | 説明 |
|------|-------------|
| `run_headless_scene` | 別のヘッドレスGodotプロセスでシーンを実行（例: プロジェクトのテストスイート） |
| `run_headless_script` | `extends SceneTree`スクリプトを`godot --headless --script`で実行 |
| `get_godot_executable` | エディタのGodotバイナリのパス、プロジェクトパス、プラットフォーム |
| `run_gut_tests` | プロジェクトのGUTユニットテストをヘッドレスで実行（全体・指定スクリプト・単一テスト）。GUTのJUnit XMLから構造化した結果を返す |

### Androidツール (3)
| ツール | 説明 |
|------|-------------|
| `list_android_devices` | adbから見えるAndroidデバイスを一覧表示 |
| `get_android_preset_info` | Androidエクスポートプリセットのパッケージ名/エクスポートパスを読み取り |
| `deploy_to_android` | APKをエクスポートし、adbでインストールして起動（リモートデプロイと同様） |

### 接続ツール (1)
| ツール | 説明 |
|------|-------------|
| `wait_for_editor` | Godotエディタがこのサーバーに接続するまで待機（サーバー側、タイムアウト） |

## 主な特徴

- **元に戻す**: 多くのシーン編集はGodotのUndoRedoを通り、Ctrl+Zで戻せます。スクリプトなどのファイルとプロジェクト設定は対象外なので、プロジェクトはGitで控えを取ってください
- **チェックポイント**: AIが変えた所を、ファイルやプロジェクト設定も含めて戻せます。Gitの代わりにはなりません
- **スマート型解析**: `"Vector2(100, 200)"`、`"#ff0000"`、`"Color(1,0,0)"`を自動変換
- **自動再接続**: 指数バックオフによる再接続（1s → 2s → 4s ... → 最大60s）
- **ハートビート**: 10秒ごとのping/pongで接続を維持
- **わかりやすいエラー**: エラーレスポンスに次のステップの提案を含む

## ほかの製品との比較

Godot向けには、よい無料のMCPサーバーがあります。同じ作業を[xo](https://github.com/xibbon/xo) 0.1.0と[godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1でも、AIを使わずスクリプトで5回ずつ試しました（2026年12月15日、Windows 11、Godot 4.8）。導入し、決まった入力で遊び、失敗を示し、コードを変え、同じ入力をもう一度流すまでです。3つとも、すべての回を最後まで終えました。

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| 価格 | $15の買い切り | 無料、オープンソース | 無料、オープンソース |
| 導入 | コマンド1つ | ソースからビルド（その日は配布物なし）、その後コマンド2つ | 展開、uvかPython、クリック2回 |
| 最初にAIが読む文字 | 約220,000文字。Codeモードは約5,000文字（1.25） | 3,800 | 127,100 |
| 人が遊んだ操作の記録 | できる | できない | できない |
| 最初に失敗した瞬間を探し、直ったかを判定 | できる | 自分かAIが行う | 自分かAIが行う |
| 乱数で動く箱が、5回の再生で同じ場所に止まったか | 同じ | 違った | 違った |

**無料の製品が向く場合:** 決まった入力の並びで不具合を示せるとき。どちらも確実に再生できました。xoはAIが読む量がいちばん少なく、ブレークポイントを置けます。godot-aiはコンパイラーが要らず、多くのクライアントに対応しています。**Godot MCP Proが向く場合:** 不具合が出るまで遊び、その記録、失敗した瞬間、直した後の判定がほしいとき。

## ライセンス

フル版はプロプライエタリです。条件は、購入したパッケージの`LICENSE`にあります。購入には生涯アップデートが含まれます。プラグインはMIT（[LICENSE](../LICENSE)）、無料版のサーバーはPolyForm Shield 1.0.0（[server/LICENSE](../server/LICENSE)）です。

サーバーのTypeScriptソースはzipに入っています（`server/src`）。何をするのか、読んで確かめられます。zipのLICENSEでは、パッケージを自分の任意の数のプロジェクト（商用も含む）で使い、自分の任意の数のマシンにインストールできます。パッケージやそのソースコードの一部を再配布・共有すること、改変版を競合製品として再配布することは認められていません。
