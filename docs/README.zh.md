> **Language:** [English](FULL-VERSION.md) | [日本語](README.ja.md) | [Português (BR)](README.pt-br.md) | [Español](README.es.md) | [Русский](README.ru.md) | 简体中文 | [हिन्दी](README.hi.md)

# Godot MCP Pro

用于 AI 驱动 Godot 游戏开发的高级 MCP（Model Context Protocol）服务器。将 Claude 等 AI 助手直接连接到你的 Godot 编辑器，提供 **209 个强大工具**。

## 架构

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **实时**：WebSocket 连接带来即时反馈，无需轮询文件
- **编辑器集成**：完整访问 Godot 编辑器 API、UndoRedo 系统和场景树
- **JSON-RPC 2.0**：标准协议，提供规范的错误码和建议

**已测试：** 1.25 在 Windows 11 上用 Godot 4.4.1、4.5.1、4.6.2、4.8 stable 和 4.7.2 .NET 测试。这个版本没有在 macOS 和 Linux 上测试。1.24 时在 macOS（Apple silicon）和 Ubuntu（x64）上也只测试了安装，没有启动 Godot。

## 本仓库包含的内容

> 本仓库包含[免费版](../README.md)（63 个工具：服务器和插件），以及两个版本共用的插件。免费版可在 [Releases](https://github.com/youichi-uda/godot-mcp-pro/releases/latest) 下载。本页介绍的是完整版（209 个工具），其服务器包含在付费套件中 — **一次性购买**，终身更新：
>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
>
> 这里的 `server/` 文件夹是免费版的服务器。

## 快速开始

需要 Godot 4.4+。Windows 版软件包自带 Node.js；在 macOS 和 Linux 上，如果没有 Node.js，安装向导会把官方版本获取到它自己的文件夹中。（Windows on Arm 使用 x64 版本，尚未测试。）使用完整的付费套件：

1. 把 zip 解压到可以长期保留的位置。
2. Windows：双击 **`setup.cmd`**。macOS / Linux：`sh setup.sh`。选择项目和你的 AI 客户端。
3. 在 Godot 中打开项目，并在项目文件夹中启动你的 AI 客户端。

安装向导会安装并启用插件，把服务器添加到你的客户端配置中（其他条目保持不变），并检查结果。`setup.cmd doctor --project <dir>` 找出问题，`repair --project <dir>` 修复问题，`undo` 还原上一次运行改动过的文件。无需 `npm install`，无需构建。详情、更新和手动安装：[INSTALL.md](../INSTALL.md)。

**Claude Desktop** 不用安装向导时：双击 zip 中的 `godot-mcp-pro.mcpb`；插件仍需放进项目。

### 1. 选择模式

Godot MCP Pro 提供多种模式，以适应各客户端的工具数量和定义大小限制：

| 模式 | 工具数 | 最适合 |
|------|-------|----------|
| **Full**（默认） | 209 | Claude Code, Cline, VS Code Copilot, Cursor |
| **Code** (`--code`) | 3 | 把每个工具定义都放进上下文的客户端 |
| **3D** (`--3d`) | 100 | Antigravity 及其他需要 3D 功能的 100 工具上限客户端 |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode、上下文较小的本地 LLM |

**Code** 用 3 个工具即可覆盖全部 209 个，AI 需要阅读的定义为 约 5,000 个字符，而不是 约 220,000 个。

`--3d` 包含核心工具以及物理、AnimationTree 和导航工具，但省略了 `uid_to_project_path`、`project_path_to_uid`、`compare_screenshots`、`clear_output`、`close_script`、`reload_open_scripts`、`set_anchor_preset`、`click_button_by_text`、`clear_editor_selection`、`reload_plugin`、`build_csharp` 和 `show_editor_dock`，以保持在 100 个工具的上限内。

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

将 `--lite` 替换为 `--minimal` 可获得最小的占用。

- **Lite** 包含：project、scene、node、script、editor、input、runtime 和 input_map 工具。
- **Minimal** 包含：35 个核心工具 — 项目信息、场景管理、节点 CRUD、脚本编辑、编辑器错误、输入模拟和运行时检查。

如果在 Godot 中同时打开多个项目，请在服务器的配置中加入 `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }`。服务器就不会向其他项目发送任何内容。不设置时，它使用最先连接的编辑器，那不一定是你想要的项目。

### 2. CLI 模式（MCP 的替代方案）

对于不支持 MCP 的客户端，或希望零上下文开销时，可以直接从终端/bash 工具使用 CLI。无需构建，zip 中的服务器可以直接运行。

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

将 `/path/to/` 替换为你解压文件的实际路径。

CLI 通过 WebSocket 直接连接到 Godot 编辑器插件。需要：
- Godot 编辑器正在运行且已启用 MCP 插件
- 6510-6514 范围内有可用端口

**优势**：LLM 通过 `--help` 逐步发现功能，而不是预先加载所有工具定义。这适用于任何具有终端访问能力的 LLM 客户端，不受工具数量限制影响。

### 3. 客户端兼容性

| 客户端 | 推荐模式 | 备注 |
|--------|-----------------|-------|
| Claude Code | Full（默认） | 延迟加载工具 — 上下文开销极小 |
| VS Code Copilot | Full | Virtual Tools 自动对工具分组 |
| OpenAI Codex CLI | Full | MCPSearch 延迟加载超出部分 |
| Cline | Full | 无硬性限制；使用 `enabledTools` 设置白名单 |
| Roo Code | Full | 无硬性限制 |
| Windsurf | Lite | 100 个工具上限 |
| JetBrains Junie | Lite | 100 个工具上限 |
| Gemini CLI | Lite | 客户端上限约 100；使用 `excludeTools` 进行更精细的控制 |
| Cursor | Full | 已取消工具上限（Dynamic Context Discovery） |
| OpenCode | Minimal 或 CLI | 超过约 40 个工具后模型表现下降 |
| 本地 LLM（LM Studio 等） | Minimal 或 CLI | 上下文窗口是瓶颈 |

### 4. 开始使用

在启用插件的状态下打开你的 Godot 项目，然后使用 Claude Code 与编辑器交互。

## 撤销 AI 的更改

在工具第一次更改你的项目之前，插件会自动创建一个检查点。MCP Pro 面板的 **History** 标签页会逐行显示之后的更改，以及是谁改的：工具、你在编辑器中，还是 Godot 之外的程序。你可以还原工具的全部更改，也可以只还原选中的文件。你自己的更改不会被自动选中。还原之前会先备份当前状态，因此还原操作本身也可以撤回。

在 Full 和 Code 模式下，AI 也可以撤销它自己的更改。在 Lite、3D 和 Minimal 模式下同样会创建检查点，由你在面板中还原。

**它不能代替 Git。** 副本保存在项目内的 `.godot_mcp/` 中（Git 会忽略），合计最多 1 GB。其中是你的文件原样，因此把项目文件夹交给别人时请不要包含这个文件夹。单个超过 20 MB 或合计超过 500 MB 的二进制文件不会被复制。大型项目的首次复制需要一些时间（在我们的电脑上 10,000 个文件需要 30 到 45 秒），在此期间，会更改内容的工具会回答需要等待。无法还原到第一个检查点之前，也不包括项目文件夹之外的内容。其他限制：[Known limits](FULL-VERSION.md#known-limits-of-125)（英文）。

## 全部 209 个工具

### 项目工具 (10)
| 工具 | 描述 |
|------|-------------|
| `get_project_info` | 项目元数据、版本、视口、自动加载 |
| `get_filesystem_tree` | 带过滤的递归文件树 |
| `search_files` | 模糊/glob 文件搜索（Godot 4.8+ 上使用 `fuzzy` 时采用引擎 FuzzySearch 排序） |
| `search_in_files` | 在项目文件中搜索内容 |
| `get_project_settings` | 读取 project.godot 设置 |
| `set_project_setting` | 通过编辑器 API 设置项目设置 |
| `uid_to_project_path` | UID → res:// 转换 |
| `project_path_to_uid` | res:// → UID 转换 |
| `add_autoload` | 注册自动加载单例 |
| `remove_autoload` | 移除自动加载单例 |

### 场景工具 (11)
| 工具 | 描述 |
|------|-------------|
| `get_scene_tree` | 带层级结构的实时场景树 |
| `get_scene_file_content` | .tscn 文件原始内容 |
| `create_scene` | 创建新场景文件 |
| `open_scene` | 在编辑器中打开场景 |
| `reload_scene_from_path` | 场景文件在编辑器之外被改动后，从文件重新加载已打开的场景 |
| `delete_scene` | 删除场景文件 |
| `add_scene_instance` | 将场景实例化为子节点 |
| `play_scene` | 运行场景（main/current/custom） |
| `stop_scene` | 停止正在运行的场景 |
| `save_scene` | 将当前场景保存到磁盘 |
| `get_scene_exports` | 列出场景文件中所有带脚本节点的 @export 变量 |

### 节点工具 (17)
| 工具 | 描述 |
|------|-------------|
| `add_node` | 按类型和属性添加节点 |
| `delete_node` | 删除节点（支持撤销） |
| `duplicate_node` | 复制节点及其子节点 |
| `move_node` | 移动/重设父节点 |
| `update_property` | 设置任意属性（自动类型解析） |
| `get_node_properties` | 获取节点的所有属性 |
| `add_resource` | 为节点添加 Shape/Material 等 |
| `set_anchor_preset` | 设置 Control 锚点预设 |
| `rename_node` | 重命名场景中的节点 |
| `connect_signal` | 连接节点之间的信号 |
| `disconnect_signal` | 断开信号连接 |
| `get_node_groups` | 获取节点所属的分组 |
| `set_node_groups` | 设置节点的分组成员关系 |
| `find_nodes_in_group` | 查找分组中的所有节点 |
| `get_editor_selection` | 获取 Scene 面板中选中的节点 |
| `select_nodes` | 在 Scene 面板中选中节点（可选聚焦/检查） |
| `clear_editor_selection` | 清除 Scene 面板中的选择 |

### 脚本工具 (12)
| 工具 | 描述 |
|------|-------------|
| `list_scripts` | 列出所有脚本及类信息 |
| `read_script` | 读取脚本内容 |
| `create_script` | 使用模板创建新脚本 |
| `edit_script` | 搜索/替换或完整编辑 |
| `attach_script` | 将脚本附加到节点 |
| `validate_script` | 验证 GDScript 语法 |
| `lint_gdscript` | Check GDScript before or after writing: errors, analyzer warnings, indentation against the project setting, fixes |
| `get_class_reference` | Godot's class reference for the editor's exact version, offline (signatures and docs) |
| `build_csharp` | Build the project's C# code (Godot .NET) with the dotnet CLI; compiler errors and warnings with file, line and code |
| `close_script` | 关闭脚本编辑器标签页；有未保存修改时拒绝关闭，除非明确要求丢弃（Godot 4.7+） |
| `reload_open_scripts` | 从磁盘重新加载已打开的脚本，保留未保存的缓冲区（Godot 4.7+） |
| `get_open_scripts` | 列出编辑器中已打开的脚本 |

### 编辑器工具 (16)
| 工具 | 描述 |
|------|-------------|
| `get_editor_errors` | 获取错误和堆栈跟踪 |
| `get_output_log` | 获取输出面板内容 |
| `get_editor_screenshot` | 截取编辑器视口 |
| `get_game_screenshot` | 截取运行中的游戏 |
| `execute_editor_script` | 在编辑器中运行任意 GDScript |
| `clear_output` | 清空输出面板 |
| `get_signals` | 获取节点的所有信号及其连接 |
| `reload_plugin` | 重新加载 MCP 插件（自动重连） |
| `reload_project` | 重新扫描文件系统并重新加载脚本 |
| `compare_screenshots` | 比较两张截图 |
| `set_auto_dismiss` | 自动关闭阻塞性的编辑器对话框（"Reload from disk?" 等） |
| `get_editor_camera` | 获取 3D 编辑器相机的位置/旋转/FOV（4.6+ 还包括吸附设置） |
| `set_editor_camera` | 移动 3D 编辑器相机以框选视图 |
| `get_unsaved_state` | 报告有未保存更改的已打开场景/脚本（未保存列表需要 Godot 4.7+） |
| `save_all` | 保存所有已打开的场景和已修改的脚本缓冲区，并报告保存内容（脚本需要 Godot 4.7+） |
| `show_editor_dock` | 将编辑器停靠面板或主屏幕切换到前台（2D、3D、Script、Game、FileSystem、Inspector、Output 等），不带名称调用时列出它们（主屏幕以外的停靠面板需要 Godot 4.6+） |

### 输入工具 (5)
| 工具 | 描述 |
|------|-------------|
| `simulate_key` | 模拟键盘按键按下/释放 |
| `simulate_mouse_click` | 在指定位置模拟鼠标点击 |
| `simulate_mouse_move` | 模拟鼠标移动 |
| `simulate_action` | 模拟 Godot Input Action |
| `simulate_sequence` | 带帧延迟的输入事件序列 |

### 输入映射工具 (2)
| 工具 | 描述 |
|------|-------------|
| `get_input_actions` | 列出所有输入动作 |
| `set_input_action` | 创建/修改输入动作 |

### 运行时工具 (20)
| 工具 | 描述 |
|------|-------------|
| `get_game_scene_tree` | 运行中游戏的场景树 |
| `get_game_node_properties` | 运行中游戏的节点属性 |
| `set_game_node_property` | 在运行中游戏里设置节点属性 |
| `execute_game_script` | 在游戏上下文中运行 GDScript |
| `capture_frames` | 多帧截图捕获 |
| `record_frames` | 将大量帧录制为磁盘上的 PNG 文件 |
| `monitor_properties` | 随时间记录属性值 |
| `watch_signals` | 在一段时间内记录节点的信号发射 |
| `start_recording` | 开始录制输入 |
| `stop_recording` | 停止录制输入 |
| `replay_recording` | 回放录制的输入 |
| `find_nodes_by_script` | 按脚本查找游戏节点 |
| `get_autoload` | 获取自动加载节点的属性 |
| `find_ui_elements` | 查找游戏中的 UI 元素 |
| `click_button_by_text` | 按文本内容点击按钮 |
| `wait_for_node` | 等待节点出现 |
| `find_nearby_nodes` | 查找指定位置附近的节点 |
| `navigate_to` | 导航到目标位置 |
| `move_to` | 让角色走到目标位置 |
| `batch_get_properties` | 批量获取多个节点的属性 |

### 动画工具 (6)
| 工具 | 描述 |
|------|-------------|
| `list_animations` | 列出 AnimationPlayer 中的所有动画 |
| `create_animation` | 创建新动画 |
| `add_animation_track` | 添加轨道（value/position/rotation/method/bezier），可指定插值模式（makima 需要 Godot 4.8+） |
| `set_animation_keyframe` | 向轨道插入关键帧 |
| `get_animation_info` | 包含所有轨道/关键帧的详细动画信息 |
| `remove_animation` | 移除动画 |

### TileMap 工具 (6)
| 工具 | 描述 |
|------|-------------|
| `tilemap_set_cell` | 设置单个图块单元格 |
| `tilemap_fill_rect` | 用图块填充矩形区域 |
| `tilemap_get_cell` | 获取单元格的图块数据 |
| `tilemap_clear` | 清除所有单元格 |
| `tilemap_get_info` | TileMapLayer 信息和 tile set 源 |
| `tilemap_get_used_cells` | 已使用单元格列表 |

### 主题 & UI 工具 (9)
| 工具 | 描述 |
|------|-------------|
| `create_theme` | 创建 Theme 资源文件 |
| `set_theme_color` | 设置主题颜色覆盖 |
| `set_theme_constant` | 设置主题常量覆盖 |
| `set_theme_font_size` | 设置主题字体大小覆盖 |
| `set_theme_stylebox` | 设置 StyleBoxFlat 覆盖 |
| `setup_control` | 一次调用配置 Control/Container 布局（Godot 4.8+ 支持 `fit_text` 字体自适应缩放） |
| `add_virtual_joystick` | 添加绑定到输入动作的屏幕 VirtualJoystick（Godot 4.7+） |
| `set_theme_sound` | 设置或移除 Control 上的主题音效覆盖（pressed_sound、hover_sound、focus_sound 等）（Godot 4.8+） · `theme_path` + `theme_type` → Theme resource |
| `get_theme_info` | 获取主题覆盖信息（Godot 4.8+ 包含音效覆盖） |

### 性能分析工具 (2)
| 工具 | 描述 |
|------|-------------|
| `get_performance_monitors` | 所有性能监视器（FPS、内存、物理等） |
| `get_editor_performance` | 快速性能摘要 |

### 批量 & 重构工具 (7)
| 工具 | 描述 |
|------|-------------|
| `find_nodes_by_type` | 查找某类型的所有节点 |
| `find_signal_connections` | 查找场景中的所有信号连接 |
| `batch_set_property` | 为某类型的所有节点设置属性 |
| `batch_add_nodes` | 一次调用添加整棵节点树 |
| `find_node_references` | 在项目文件中搜索模式 |
| `get_scene_dependencies` | 获取资源依赖 |
| `cross_scene_set_property` | 跨所有场景设置属性 |

### 着色器工具 (6)
| 工具 | 描述 |
|------|-------------|
| `create_shader` | 使用模板创建着色器 |
| `read_shader` | 读取着色器文件 |
| `edit_shader` | 编辑着色器（替换/搜索替换） |
| `assign_shader_material` | 为节点分配 ShaderMaterial |
| `set_shader_param` | 设置着色器参数 |
| `get_shader_params` | 获取所有着色器参数 |

### 导出工具 (4)
| 工具 | 描述 |
|------|-------------|
| `list_export_presets` | 列出导出预设 |
| `export_project` | 获取预设的导出命令 |
| `export_patch_pck` | 导出仅包含相对于指定基础包有变更文件的补丁 PCK |
| `get_export_info` | 导出相关的项目信息 |

### 资源工具 (5)
| 工具 | 描述 |
|------|-------------|
| `read_resource` | 读取 .tres 资源属性 |
| `edit_resource` | 编辑资源属性 |
| `create_resource` | 创建新的 .tres 资源 |
| `get_resource_preview` | 获取资源缩略图 |
| `wait_for_import` | 扫描并等待指定文件导入完成（按文件返回状态，可设超时） |

### 物理工具 (6)
| 工具 | 描述 |
|------|-------------|
| `setup_collision` | 为节点添加碰撞形状 |
| `set_physics_layers` | 设置碰撞层/掩码 |
| `get_physics_layers` | 获取碰撞层/掩码信息 |
| `add_raycast` | 添加 RayCast2D/3D 节点 |
| `setup_physics_body` | 配置物理体属性 |
| `get_collision_info` | 获取碰撞形状详情 |

### 3D 场景工具 (9)
| 工具 | 描述 |
|------|-------------|
| `add_mesh_instance` | 添加带基本网格的 MeshInstance3D |
| `setup_lighting` | 添加/配置灯光节点（Godot 4.8+ 支持接触阴影） |
| `set_material_3d` | 设置 StandardMaterial3D 属性 |
| `setup_environment` | 配置 WorldEnvironment |
| `setup_camera_3d` | 配置 Camera3D 属性 |
| `add_gridmap` | 设置 GridMap 节点 |
| `get_gridmap_info` | 检查 GridMap：MeshLibrary、边界、各项计数、过滤后的单元格（4.7+ 提供 octant 摘要） |
| `add_trail_3d` | 添加在移动物体后方绘制的 Trail3D 拖尾带（Godot 4.8+） |
| `focus_node` | 将 3D 编辑器摄像机对准节点，使其充满视图（预设角度、填充比例） |

### 粒子工具 (5)
| 工具 | 描述 |
|------|-------------|
| `create_particles` | 创建 GPUParticles2D/3D |
| `set_particle_material` | 配置 ParticleProcessMaterial（Godot 4.8+ 支持 `preserve_color`） |
| `set_particle_color_gradient` | 设置粒子颜色渐变 |
| `apply_particle_preset` | 应用预设（火焰、烟雾、火花等） |
| `get_particle_info` | 获取粒子系统详情 |

### 导航工具 (5)
| 工具 | 描述 |
|------|-------------|
| `setup_navigation_region` | 配置 NavigationRegion |
| `bake_navigation_mesh` | 烘焙导航网格 |
| `setup_navigation_agent` | 配置 NavigationAgent |
| `set_navigation_layers` | 设置导航层 |
| `get_navigation_info` | 获取导航设置信息 |

### 音频工具 (6)
| 工具 | 描述 |
|------|-------------|
| `get_audio_bus_layout` | 获取音频总线布局信息 |
| `add_audio_bus` | 添加音频总线 |
| `set_audio_bus` | 配置音频总线属性 |
| `add_audio_bus_effect` | 为音频总线添加效果 |
| `add_audio_player` | 添加 AudioStreamPlayer 节点 |
| `get_audio_info` | 获取音频相关节点信息 |

### AnimationTree 工具 (9)
| 工具 | 描述 |
|------|-------------|
| `create_animation_tree` | 创建 AnimationTree |
| `get_animation_tree_structure` | 获取树结构 |
| `add_state_machine_state` | 向状态机添加状态 |
| `remove_state_machine_state` | 从状态机移除状态 |
| `add_state_machine_transition` | 添加状态之间的过渡 |
| `remove_state_machine_transition` | 移除状态过渡 |
| `set_blend_tree_node` | 配置混合树节点 |
| `set_tree_parameter` | 设置 AnimationTree 参数 |
| `setup_ik_modifier` | 在 Skeleton3D 上添加并配置 IK SkeletonModifier3D（TwoBoneIK3D、CCDIK3D、FABRIK3D 等）（Godot 4.6+） |

### 分析 & 搜索工具 (6)
| 工具 | 描述 |
|------|-------------|
| `find_unused_resources` | 查找未被引用的资源 |
| `analyze_signal_flow` | 映射信号连接 |
| `analyze_scene_complexity` | 分析场景性能 |
| `find_script_references` | 查找脚本/资源的使用位置 |
| `detect_circular_dependencies` | 查找场景循环依赖 |
| `get_project_statistics` | 获取项目整体统计信息 |

### 测试 & QA 工具 (6)
| 工具 | 描述 |
|------|-------------|
| `run_test_scenario` | 运行自动化测试场景 |
| `assert_node_state` | 断言节点属性值 |
| `assert_screen_text` | 检查屏幕上的文本 |
| `run_stress_test` | 运行性能压力测试 |
| `set_game_speed` | 读取/设置运行中游戏的 Engine.time_scale（慢动作 / 快进） |
| `get_test_report` | 获取测试结果报告 |

### 冒烟测试 (1)
| 工具 | 描述 |
|------|-------------|
| `run_smoke_test` | 自动把整个游戏玩一遍：点击按钮、使用输入动作、打开每个场景。返回脚本错误（文件、行号和之前的输入）、崩溃、卡死、无反应或被遮挡的按钮、无尽下落，以及各个画面的图片 |

### Bug 复现工具 (4)
| 工具 | 描述 |
|------|-------------|
| `repro_record` | 启动游戏，并以固定时间步长和随机种子按帧记录所有输入 |
| `repro_finish` | 结束录制并回放一次，返回第一个失败：数值、之前的输入、脚本错误和截图 |
| `repro_replay` | 回放同样的输入（例如修复之后）：passes / still_fails / inconclusive，附带修复前后的截图 |
| `repro_list` | 列出已录制的 bug 及其最近一次的结论 |

### 引用工具 (2)
| 工具 | 描述 |
|------|-------------|
| `find_broken_references` | 查找指向不存在文件的引用，附带文件、行号和候选项（同名文件、Git 中的重命名）；以及导入失败的文件 |
| `repair_references` | 以 diff 显示修复内容；备份后应用，重新导入并检查文件能否加载；可撤销 |

### 检查点工具 (4)
| 工具 | 描述 |
|------|-------------|
| `checkpoint_create` | 创建带名称的项目检查点，包括编辑器中未保存的内容 |
| `checkpoint_list` | 列出检查点 |
| `checkpoint_diff` | 显示检查点之后的更改，包括具体行以及是谁改的：工具、你在编辑器中，或 Godot 之外 |
| `checkpoint_restore` | 显示将要还原的内容；使用 `apply: true` 撤销工具的更改。你自己的更改保持不变 |

### Headless 工具 (4)
| 工具 | 描述 |
|------|-------------|
| `run_headless_scene` | 在独立的 headless Godot 进程中运行场景（例如项目的测试套件） |
| `run_headless_script` | 使用 `godot --headless --script` 运行 `extends SceneTree` 脚本 |
| `get_godot_executable` | 编辑器的 Godot 可执行文件路径、项目路径和平台 |
| `run_gut_tests` | 以 headless 方式运行项目的 GUT 单元测试（全部、指定脚本或单个测试）；从 GUT 的 JUnit XML 解析出结构化结果 |

### Android 工具 (3)
| 工具 | 描述 |
|------|-------------|
| `list_android_devices` | 列出 adb 可见的 Android 设备 |
| `get_android_preset_info` | 读取 Android 导出预设的包名/导出路径 |
| `deploy_to_android` | 导出 APK、通过 adb 安装并启动（类似 Remote Deploy） |

### 连接工具 (1)
| 工具 | 描述 |
|------|-------------|
| `wait_for_editor` | 等待 Godot 编辑器连接到此服务器（服务器端，可设超时） |

## 主要特性

- **撤销**：大多数场景编辑会经过 Godot 的 UndoRedo，可用 Ctrl+Z 撤销。脚本、其他文件和项目设置不在其中，因此请用 Git 管理项目
- **检查点**：还原 AI 更改的内容，包括文件和项目设置。它不能代替 Git
- **智能类型解析**：`"Vector2(100, 200)"`、`"#ff0000"`、`"Color(1,0,0)"` 自动转换
- **自动重连**：指数退避重连（1s → 2s → 4s ... → 60s max）
- **心跳**：10s 的 ping/pong 保持连接存活
- **友好的错误信息**：错误响应包含后续步骤建议

## 对比

Godot 有不错的免费 MCP 服务器。我们用 [xo](https://github.com/xibbon/xo) 0.1.0 和 [godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1 做了同样的工作，用脚本而不用 AI，各 5 次（2026 年 12 月 15 日，Windows 11，Godot 4.8）：安装、用固定输入运行、显示失败、修改代码、再次播放同样的输入。三者每次都完整跑完。

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| 价格 | 15 美元，一次性 | 免费，开源 | 免费，开源 |
| 安装 | 一条命令 | 从源码构建（当天没有可下载的版本），再执行 2 条命令 | 解压，uv 或 Python，点击 2 次 |
| AI 一开始读到的文本 | 约 220,000 个字符；Code 模式约 5,000 个（1.25） | 3,800 | 127,100 |
| 录制人的操作 | 可以 | 不可以 | 不可以 |
| 找到第一次失败的时刻并判断修复结果 | 可以 | 由你或你的 AI 完成 | 由你或你的 AI 完成 |
| 随机移动的箱子在 5 次回放中停在同一位置 | 是 | 否 | 否 |

**选择免费的**：如果一串固定输入就足以展示你的问题，两者都能可靠地回放。xo 需要 AI 读的内容最少，并且可以设断点；godot-ai 不需要编译器，支持的客户端很多。**选择 Godot MCP Pro**：如果你想一直玩到问题出现，并得到录制、失败的时刻和修复后的结果。

## 许可证

完整版为专有软件，条款见所购套件中的 `LICENSE`。购买包含终身更新。插件采用 MIT 许可证（[LICENSE](../LICENSE)），免费版的服务器采用 PolyForm Shield 1.0.0（[server/LICENSE](../server/LICENSE)）。

服务器的 TypeScript 源代码在 zip 中（`server/src`），你可以阅读它的实现。zip 中的 LICENSE 允许你在自己的任意数量的项目（包括商业项目）中使用该软件包，并安装到你自己的任意数量的机器上。它不允许你再分发或共享该软件包或其任何部分的源代码，也不允许把修改后的版本作为竞争产品再分发。
