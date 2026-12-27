> **Language:** [English](FULL-VERSION.md) | [日本語](README.ja.md) | Português (BR) | [Español](README.es.md) | [Русский](README.ru.md) | [简体中文](README.zh.md) | [हिन्दी](README.hi.md)

# Godot MCP Pro

Servidor MCP (Model Context Protocol) premium para desenvolvimento de jogos Godot com IA. Conecta assistentes de IA como o Claude diretamente ao seu editor Godot com **209 ferramentas poderosas**.

## Arquitetura

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **Tempo real**: a conexão WebSocket garante feedback instantâneo, sem polling de arquivos
- **Integração com o editor**: acesso completo à API do editor do Godot, ao sistema UndoRedo e à árvore de cena
- **JSON-RPC 2.0**: protocolo padrão com códigos de erro e sugestões adequados

**Testado:** a versão 1.25 foi testada no Windows 11 com Godot 4.4.1, 4.5.1, 4.6.2 e 4.8 stable, e 4.7.2 .NET. Esta versão não foi testada no macOS nem no Linux. Com a 1.24, no macOS (Apple silicon) e no Ubuntu (x64) só o setup foi testado, sem o Godot.

## O que há neste repositório

> Este repositório contém a [edição gratuita](../README.md) (63 ferramentas: servidor e plugin) e o plugin, usado pelas duas edições. A edição gratuita está em [Releases](https://github.com/youichi-uda/godot-mcp-pro/releases/latest). O servidor da versão completa (209 ferramentas), descrita nesta página, está no pacote pago — **compra única**, atualizações vitalícias:
>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
>
> A pasta `server/` daqui é o servidor da edição gratuita.

## Início rápido

Precisa do Godot 4.4+. O pacote do Windows traz o Node.js; no macOS e no Linux o setup baixa o oficial para a própria pasta se você não tiver nenhum. (O Windows on Arm usa a cópia x64 e não foi testado.) Com o pacote pago completo:

1. Extraia o zip em um lugar onde ele possa ficar.
2. Windows: dê dois cliques em **`setup.cmd`**. macOS / Linux: `sh setup.sh`. Escolha o projeto e seus clientes de IA.
3. Abra o projeto no Godot e inicie seu cliente de IA na pasta do projeto.

O setup instala e ativa o plugin, adiciona o servidor à configuração dos seus clientes (as outras entradas permanecem) e verifica o resultado. `setup.cmd doctor --project <dir>` encontra problemas, `repair --project <dir>` os corrige, `undo` devolve os arquivos alterados pela última execução ao estado anterior. Sem `npm install`, sem build. Detalhes, atualização e o caminho manual: [INSTALL.md](../INSTALL.md) ([日本語](../INSTALL.ja.md)).

**Claude Desktop** sem o setup: dê dois cliques em `godot-mcp-pro.mcpb` do zip; o plugin ainda vai para o projeto.

### 1. Escolha seu modo

O Godot MCP Pro oferece cinco modos para se adequar ao limite de ferramentas de qualquer cliente:

| Modo | Ferramentas | Ideal para |
|------|-------|----------|
| **Full** (padrão) | 209 | Claude Code, Cline, VS Code Copilot, Cursor |
| **Code** (`--code`) | 3 | Clientes que colocam todas as definições de ferramentas no contexto |
| **3D** (`--3d`) | 100 | Antigravity e outros clientes com limite de 100 ferramentas que precisam de 3D |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode, LLMs locais com contexto pequeno |

No modo **Code**, 3 ferramentas alcançam as 209, e a IA precisa ler cerca de 5.000 caracteres em vez de cerca de 220.000.

`--3d` inclui as ferramentas principais mais física, AnimationTree e navegação, mas omite `uid_to_project_path`, `project_path_to_uid`, `compare_screenshots`, `clear_output`, `close_script`, `reload_open_scripts`, `set_anchor_preset`, `click_button_by_text`, `clear_editor_selection`, `reload_plugin`, `build_csharp` e `show_editor_dock` para ficar dentro do limite de 100 ferramentas.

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

Substitua `--lite` por `--minimal` para o menor footprint possível.

- **Lite** inclui: ferramentas de project, scene, node, script, editor, input, runtime e input_map.
- **Minimal** inclui: 35 ferramentas essenciais — informações do projeto, gerenciamento de cenas, CRUD de nós, edição de scripts, erros do editor, simulação de entrada e inspeção em tempo de execução.

Se você tem vários projetos abertos no Godot, adicione `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }` à configuração do servidor. Assim ele não envia nada a nenhum outro projeto. Sem isso, ele usa o editor que se conecta primeiro, que pode não ser o que você quer.

### 2. Modo CLI (alternativa ao MCP)

Para clientes sem suporte a MCP, ou quando você quer zero overhead de contexto, use a CLI diretamente de um terminal/ferramenta bash. A CLI não precisa de build: o servidor do zip já está pronto para rodar.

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

Substitua `/path/to/` pelo caminho real onde você extraiu os arquivos.

A CLI se conecta diretamente ao plugin do editor Godot via WebSocket. Ela exige:
- Editor Godot em execução com o plugin MCP ativado
- Uma porta disponível na faixa 6510-6514

**Vantagem**: os LLMs descobrem as capacidades progressivamente via `--help` em vez de carregar todas as definições de ferramentas de uma vez. Funciona com qualquer cliente LLM que tenha acesso ao terminal, independentemente de limites de ferramentas.

### 3. Compatibilidade de clientes

| Cliente | Modo recomendado | Observações |
|--------|-----------------|-------|
| Claude Code | Full (padrão) | Carregamento adiado de ferramentas — custo de contexto mínimo |
| VS Code Copilot | Full | Virtual Tools agrupa as ferramentas automaticamente |
| OpenAI Codex CLI | Full | MCPSearch adia o excedente |
| Cline | Full | Sem limite rígido; use `enabledTools` como whitelist |
| Roo Code | Full | Sem limite rígido |
| Windsurf | Lite | Limite de 100 ferramentas |
| JetBrains Junie | Lite | Limite de 100 ferramentas |
| Gemini CLI | Lite | Limite do cliente de ~100; use `excludeTools` para controle mais fino |
| Cursor | Full | Limite de ferramentas removido (Dynamic Context Discovery) |
| OpenCode | Minimal ou CLI | Os modelos pioram acima de ~40 ferramentas |
| LLMs locais (LM Studio, etc.) | Minimal ou CLI | A janela de contexto é o gargalo |

### 4. Use

Abra seu projeto Godot com o plugin ativado e use o Claude Code para interagir com o editor.

## Desfazer o que a IA mudou

Antes que uma ferramenta mude seu projeto pela primeira vez, o plugin cria sozinho um ponto de verificação. A aba **History** do painel MCP Pro mostra o que mudou desde então, com as linhas, e quem mudou: uma ferramenta, você no editor ou algo fora do Godot. Você pode restaurar tudo o que as ferramentas mudaram ou só os arquivos que escolher. O que você mesmo mudou nunca é selecionado por você. Antes de restaurar, o estado atual é copiado, então também dá para reverter a restauração.

Nos modos Full e Code, a IA também pode desfazer as próprias mudanças. Com Lite, 3D e Minimal os pontos de verificação são criados do mesmo jeito, e você restaura pelo painel.

**Não substitui o Git.** As cópias ficam dentro do projeto, em `.godot_mcp/` (o Git as ignora), com no máximo 1 GB no total. Elas contêm seus arquivos como são, então deixe essa pasta de fora quando entregar o projeto a alguém. Arquivos binários acima de 20 MB cada, ou acima de 500 MB no total, não são copiados. Em um projeto grande as primeiras cópias demoram um pouco (de 30 a 45 segundos para 10.000 arquivos no nosso computador); até lá, as ferramentas que mudam algo respondem que precisam esperar. Não é possível voltar para antes do primeiro ponto de verificação, e o que está fora da pasta do projeto não é incluído. Outros limites: [Known limits](FULL-VERSION.md#known-limits-of-125) (em inglês).

## Todas as 209 ferramentas

### Ferramentas de projeto (10)
| Ferramenta | Descrição |
|------|-------------|
| `get_project_info` | Metadados do projeto, versão, viewport, autoloads |
| `get_filesystem_tree` | Árvore de arquivos recursiva com filtragem |
| `search_files` | Busca de arquivos fuzzy/glob (ranqueamento pelo FuzzySearch da engine com `fuzzy` no Godot 4.8+) |
| `search_in_files` | Buscar conteúdo nos arquivos do projeto |
| `get_project_settings` | Ler configurações do project.godot |
| `set_project_setting` | Definir configurações do projeto via API do editor |
| `uid_to_project_path` | Conversão UID → res:// |
| `project_path_to_uid` | Conversão res:// → UID |
| `add_autoload` | Registrar singleton autoload |
| `remove_autoload` | Remover singleton autoload |

### Ferramentas de cena (11)
| Ferramenta | Descrição |
|------|-------------|
| `get_scene_tree` | Árvore de cena ao vivo com hierarquia |
| `get_scene_file_content` | Conteúdo bruto do arquivo .tscn |
| `create_scene` | Criar novos arquivos de cena |
| `open_scene` | Abrir cena no editor |
| `reload_scene_from_path` | Recarregar uma cena aberta a partir do arquivo, depois de uma mudança feita fora do editor |
| `delete_scene` | Excluir arquivo de cena |
| `add_scene_instance` | Instanciar cena como nó filho |
| `play_scene` | Executar cena (main/current/custom) |
| `stop_scene` | Parar a cena em execução |
| `save_scene` | Salvar a cena atual em disco |
| `get_scene_exports` | Listar as variáveis @export de todos os nós com script em um arquivo de cena |

### Ferramentas de nós (17)
| Ferramenta | Descrição |
|------|-------------|
| `add_node` | Adicionar nó com tipo e propriedades |
| `delete_node` | Excluir nó (com suporte a desfazer) |
| `duplicate_node` | Duplicar nó e filhos |
| `move_node` | Mover/alterar o pai de um nó |
| `update_property` | Definir qualquer propriedade (parsing automático de tipos) |
| `get_node_properties` | Obter todas as propriedades do nó |
| `add_resource` | Adicionar Shape/Material/etc. ao nó |
| `set_anchor_preset` | Definir preset de âncora de um Control |
| `rename_node` | Renomear um nó na cena |
| `connect_signal` | Conectar sinal entre nós |
| `disconnect_signal` | Desconectar conexão de sinal |
| `get_node_groups` | Obter os grupos aos quais um nó pertence |
| `set_node_groups` | Definir a participação do nó em grupos |
| `find_nodes_in_group` | Encontrar todos os nós de um grupo |
| `get_editor_selection` | Obter os nós selecionados no dock Scene |
| `select_nodes` | Selecionar (e opcionalmente focar/inspecionar) nós no dock Scene |
| `clear_editor_selection` | Limpar a seleção do dock Scene |

### Ferramentas de script (12)
| Ferramenta | Descrição |
|------|-------------|
| `list_scripts` | Listar todos os scripts com informações de classe |
| `read_script` | Ler conteúdo do script |
| `create_script` | Criar novo script a partir de template |
| `edit_script` | Buscar/substituir ou edição completa |
| `attach_script` | Anexar script a um nó |
| `validate_script` | Validar sintaxe GDScript |
| `lint_gdscript` | Check GDScript before or after writing: errors, analyzer warnings, indentation against the project setting, fixes |
| `get_class_reference` | Godot's class reference for the editor's exact version, offline (signatures and docs) |
| `build_csharp` | Build the project's C# code (Godot .NET) with the dotnet CLI; compiler errors and warnings with file, line and code |
| `close_script` | Fechar uma aba do editor de scripts; recusa se houver edições não salvas, a menos que seja instruído a descartá-las (Godot 4.7+) |
| `reload_open_scripts` | Recarregar do disco os scripts abertos, mantendo os buffers não salvos (Godot 4.7+) |
| `get_open_scripts` | Listar scripts abertos no editor |

### Ferramentas do editor (16)
| Ferramenta | Descrição |
|------|-------------|
| `get_editor_errors` | Obter erros e stack traces |
| `get_output_log` | Obter o conteúdo do painel de saída |
| `get_editor_screenshot` | Capturar o viewport do editor |
| `get_game_screenshot` | Capturar o jogo em execução |
| `execute_editor_script` | Executar GDScript arbitrário no editor |
| `clear_output` | Limpar o painel de saída |
| `get_signals` | Obter todos os sinais de um nó com suas conexões |
| `reload_plugin` | Recarregar o plugin MCP (reconexão automática) |
| `reload_project` | Reescanear o sistema de arquivos e recarregar scripts |
| `compare_screenshots` | Comparar duas capturas de tela |
| `set_auto_dismiss` | Fechar automaticamente diálogos bloqueantes do editor ("Reload from disk?" etc.) |
| `get_editor_camera` | Obter posição/rotação/FOV da câmera do editor 3D (+ configurações de snap no 4.6+) |
| `set_editor_camera` | Mover a câmera do editor 3D para enquadrar uma vista |
| `get_unsaved_state` | Informar cenas/scripts abertos com alterações não salvas (as listas de não salvos exigem Godot 4.7+) |
| `save_all` | Salvar todas as cenas abertas e os buffers de scripts modificados, informando o que foi salvo (scripts exigem Godot 4.7+) |
| `show_editor_dock` | Trazer para a frente um dock do editor ou uma tela principal (2D, 3D, Script, Game, FileSystem, Inspector, Output, ...), ou listá-los quando chamada sem nome (docks que não são telas principais exigem Godot 4.6+) |

### Ferramentas de entrada (5)
| Ferramenta | Descrição |
|------|-------------|
| `simulate_key` | Simular pressionar/soltar tecla |
| `simulate_mouse_click` | Simular clique do mouse em uma posição |
| `simulate_mouse_move` | Simular movimento do mouse |
| `simulate_action` | Simular uma Input Action do Godot |
| `simulate_sequence` | Sequência de eventos de entrada com atrasos em frames |

### Ferramentas de Input Map (2)
| Ferramenta | Descrição |
|------|-------------|
| `get_input_actions` | Listar todas as ações de entrada |
| `set_input_action` | Criar/modificar ação de entrada |

### Ferramentas de runtime (20)
| Ferramenta | Descrição |
|------|-------------|
| `get_game_scene_tree` | Árvore de cena do jogo em execução |
| `get_game_node_properties` | Propriedades de nós no jogo em execução |
| `set_game_node_property` | Definir propriedade de nó no jogo em execução |
| `execute_game_script` | Executar GDScript no contexto do jogo |
| `capture_frames` | Captura de tela de múltiplos frames |
| `record_frames` | Gravar muitos frames como arquivos PNG em disco |
| `monitor_properties` | Registrar valores de propriedades ao longo do tempo |
| `watch_signals` | Registrar emissões de sinais de nós durante um período |
| `start_recording` | Iniciar gravação de entrada |
| `stop_recording` | Parar gravação de entrada |
| `replay_recording` | Reproduzir a entrada gravada |
| `find_nodes_by_script` | Encontrar nós do jogo por script |
| `get_autoload` | Obter propriedades de um nó autoload |
| `find_ui_elements` | Encontrar elementos de UI no jogo |
| `click_button_by_text` | Clicar em um botão pelo texto |
| `wait_for_node` | Aguardar um nó aparecer |
| `find_nearby_nodes` | Encontrar nós próximos a uma posição |
| `navigate_to` | Navegar até a posição alvo |
| `move_to` | Fazer o personagem andar até o alvo |
| `batch_get_properties` | Obter em lote propriedades de vários nós |

### Ferramentas de animação (6)
| Ferramenta | Descrição |
|------|-------------|
| `list_animations` | Listar todas as animações de um AnimationPlayer |
| `create_animation` | Criar nova animação |
| `add_animation_track` | Adicionar trilha (value/position/rotation/method/bezier) com um modo de interpolação (makima no Godot 4.8+) |
| `set_animation_keyframe` | Inserir keyframe em uma trilha |
| `get_animation_info` | Informações detalhadas da animação com todas as trilhas/chaves |
| `remove_animation` | Remover uma animação |

### Ferramentas de TileMap (6)
| Ferramenta | Descrição |
|------|-------------|
| `tilemap_set_cell` | Definir uma única célula |
| `tilemap_fill_rect` | Preencher região retangular com tiles |
| `tilemap_get_cell` | Obter dados do tile de uma célula |
| `tilemap_clear` | Limpar todas as células |
| `tilemap_get_info` | Informações do TileMapLayer e fontes do tile set |
| `tilemap_get_used_cells` | Lista de células usadas |

### Ferramentas de tema e UI (9)
| Ferramenta | Descrição |
|------|-------------|
| `create_theme` | Criar arquivo de recurso Theme |
| `set_theme_color` | Definir override de cor do tema |
| `set_theme_constant` | Definir override de constante do tema |
| `set_theme_font_size` | Definir override de tamanho de fonte do tema |
| `set_theme_stylebox` | Definir override de StyleBoxFlat |
| `setup_control` | Configurar o layout de Control/Container em uma única chamada (`fit_text` ajusta o tamanho da fonte ao espaço disponível no Godot 4.8+) |
| `add_virtual_joystick` | Adicionar um VirtualJoystick na tela vinculado a ações de entrada (Godot 4.7+) |
| `set_theme_sound` | Definir ou remover um override de som do tema em um Control (pressed_sound, hover_sound, focus_sound, ...) (Godot 4.8+) · `theme_path` + `theme_type` → Theme resource |
| `get_theme_info` | Obter informações de overrides do tema (overrides de som no Godot 4.8+) |

### Ferramentas de profiling (2)
| Ferramenta | Descrição |
|------|-------------|
| `get_performance_monitors` | Todos os monitores de desempenho (FPS, memória, física, etc.) |
| `get_editor_performance` | Resumo rápido de desempenho |

### Ferramentas de lote e refatoração (7)
| Ferramenta | Descrição |
|------|-------------|
| `find_nodes_by_type` | Encontrar todos os nós de um tipo |
| `find_signal_connections` | Encontrar todas as conexões de sinais na cena |
| `batch_set_property` | Definir propriedade em todos os nós de um tipo |
| `batch_add_nodes` | Adicionar uma árvore de nós inteira em uma única chamada |
| `find_node_references` | Buscar um padrão nos arquivos do projeto |
| `get_scene_dependencies` | Obter dependências de recursos |
| `cross_scene_set_property` | Definir propriedade em todas as cenas |

### Ferramentas de shader (6)
| Ferramenta | Descrição |
|------|-------------|
| `create_shader` | Criar shader a partir de template |
| `read_shader` | Ler arquivo de shader |
| `edit_shader` | Editar shader (substituir/buscar-substituir) |
| `assign_shader_material` | Atribuir ShaderMaterial a um nó |
| `set_shader_param` | Definir parâmetro do shader |
| `get_shader_params` | Obter todos os parâmetros do shader |

### Ferramentas de exportação (4)
| Ferramenta | Descrição |
|------|-------------|
| `list_export_presets` | Listar presets de exportação |
| `export_project` | Obter o comando de exportação para um preset |
| `export_patch_pck` | Exportar um PCK de patch apenas com os arquivos alterados desde os packs base informados |
| `get_export_info` | Informações do projeto relacionadas à exportação |

### Ferramentas de recursos (5)
| Ferramenta | Descrição |
|------|-------------|
| `read_resource` | Ler propriedades de um recurso .tres |
| `edit_resource` | Editar propriedades de um recurso |
| `create_resource` | Criar novo recurso .tres |
| `get_resource_preview` | Obter miniatura do recurso |
| `wait_for_import` | Escanear e aguardar até que os arquivos indicados sejam importados (estado por arquivo, tempo limite) |

### Ferramentas de física (6)
| Ferramenta | Descrição |
|------|-------------|
| `setup_collision` | Adicionar formas de colisão a nós |
| `set_physics_layers` | Definir layer/mask de colisão |
| `get_physics_layers` | Obter informações de layer/mask de colisão |
| `add_raycast` | Adicionar nó RayCast2D/3D |
| `setup_physics_body` | Configurar propriedades do corpo físico |
| `get_collision_info` | Obter detalhes das formas de colisão |

### Ferramentas de cena 3D (9)
| Ferramenta | Descrição |
|------|-------------|
| `add_mesh_instance` | Adicionar MeshInstance3D com malha primitiva |
| `setup_lighting` | Adicionar/configurar nós de luz (sombras de contato no Godot 4.8+) |
| `set_material_3d` | Definir propriedades de StandardMaterial3D |
| `setup_environment` | Configurar WorldEnvironment |
| `setup_camera_3d` | Configurar propriedades de Camera3D |
| `add_gridmap` | Configurar nó GridMap |
| `get_gridmap_info` | Inspecionar um GridMap: MeshLibrary, limites, contagem por item, células filtradas (resumo de octantes no 4.7+) |
| `add_trail_3d` | Adicionar uma fita Trail3D desenhada atrás de um objeto em movimento (Godot 4.8+) |
| `focus_node` | Apontar a câmera do editor 3D para um nó de modo que ele preencha a vista (ângulos predefinidos, proporção de preenchimento) |

### Ferramentas de partículas (5)
| Ferramenta | Descrição |
|------|-------------|
| `create_particles` | Criar GPUParticles2D/3D |
| `set_particle_material` | Configurar ParticleProcessMaterial (`preserve_color` no Godot 4.8+) |
| `set_particle_color_gradient` | Definir gradiente de cor para partículas |
| `apply_particle_preset` | Aplicar preset (fire, smoke, sparks, etc.) |
| `get_particle_info` | Obter detalhes do sistema de partículas |

### Ferramentas de navegação (5)
| Ferramenta | Descrição |
|------|-------------|
| `setup_navigation_region` | Configurar NavigationRegion |
| `bake_navigation_mesh` | Fazer bake da malha de navegação |
| `setup_navigation_agent` | Configurar NavigationAgent |
| `set_navigation_layers` | Definir camadas de navegação |
| `get_navigation_info` | Obter informações da configuração de navegação |

### Ferramentas de áudio (6)
| Ferramenta | Descrição |
|------|-------------|
| `get_audio_bus_layout` | Obter informações do layout de barramentos de áudio |
| `add_audio_bus` | Adicionar barramento de áudio |
| `set_audio_bus` | Configurar propriedades do barramento de áudio |
| `add_audio_bus_effect` | Adicionar efeito a um barramento de áudio |
| `add_audio_player` | Adicionar nó AudioStreamPlayer |
| `get_audio_info` | Obter informações de nós relacionados a áudio |

### Ferramentas de AnimationTree (9)
| Ferramenta | Descrição |
|------|-------------|
| `create_animation_tree` | Criar AnimationTree |
| `get_animation_tree_structure` | Obter a estrutura da árvore |
| `add_state_machine_state` | Adicionar estado à máquina de estados |
| `remove_state_machine_state` | Remover estado da máquina de estados |
| `add_state_machine_transition` | Adicionar transição entre estados |
| `remove_state_machine_transition` | Remover transição de estado |
| `set_blend_tree_node` | Configurar nós da blend tree |
| `set_tree_parameter` | Definir parâmetro do AnimationTree |
| `setup_ik_modifier` | Adicionar e configurar um SkeletonModifier3D de IK (TwoBoneIK3D, CCDIK3D, FABRIK3D, ...) em um Skeleton3D (Godot 4.6+) |

### Ferramentas de análise e busca (6)
| Ferramenta | Descrição |
|------|-------------|
| `find_unused_resources` | Encontrar recursos não referenciados |
| `analyze_signal_flow` | Mapear conexões de sinais |
| `analyze_scene_complexity` | Analisar o desempenho da cena |
| `find_script_references` | Encontrar onde um script/recurso é usado |
| `detect_circular_dependencies` | Encontrar dependências circulares entre cenas |
| `get_project_statistics` | Obter estatísticas de todo o projeto |

### Ferramentas de testes e QA (6)
| Ferramenta | Descrição |
|------|-------------|
| `run_test_scenario` | Executar cenário de teste automatizado |
| `assert_node_state` | Verificar valores de propriedades de nós |
| `assert_screen_text` | Verificar texto na tela |
| `run_stress_test` | Executar teste de estresse de desempenho |
| `set_game_speed` | Ler/definir o Engine.time_scale do jogo em execução (câmera lenta / avanço rápido) |
| `get_test_report` | Obter relatório de resultados dos testes |

### Teste de fumaça (1)
| Ferramenta | Descrição |
|------|-------------|
| `run_smoke_test` | Jogar o jogo inteiro uma vez, de forma automática: apertar os botões, usar as ações de entrada, abrir cada cena. Retorna erros de script com arquivo, linha e a entrada anterior, travamentos, congelamentos, botões que não fazem nada ou estão cobertos, quedas sem fim e uma imagem das telas |

### Ferramentas de reprodução de bugs (4)
| Ferramenta | Descrição |
|------|-------------|
| `repro_record` | Iniciar o jogo e gravar toda a entrada por quadro, com passo de tempo e semente aleatória fixos |
| `repro_finish` | Encerrar a gravação, reproduzi-la uma vez e retornar a primeira falha com valor, entrada anterior, erros de script e imagem |
| `repro_replay` | Reproduzir a mesma entrada (p. ex., após uma correção): passes / still_fails / inconclusive, com imagens de antes e depois |
| `repro_list` | Listar os bugs gravados com o último veredito |

### Ferramentas de referências (2)
| Ferramenta | Descrição |
|------|-------------|
| `find_broken_references` | Referências a arquivos que não existem, com arquivo, linha e candidatos (mesmo nome, renomeação no Git); arquivos cuja importação falhou |
| `repair_references` | Mostrar o reparo como diff; aplicá-lo com backup, importar de novo e verificar se os arquivos carregam; desfazer |

### Ferramentas de pontos de verificação (4)
| Ferramenta | Descrição |
|------|-------------|
| `checkpoint_create` | Criar um ponto de verificação com nome do projeto, incluindo o trabalho não salvo no editor |
| `checkpoint_list` | Listar os pontos de verificação |
| `checkpoint_diff` | O que mudou desde um ponto de verificação, com as linhas e quem mudou: uma ferramenta, você no editor ou algo fora do Godot |
| `checkpoint_restore` | Mostrar o que seria restaurado; com `apply: true` desfaz o que as ferramentas mudaram. O que você mudou não é tocado |

### Ferramentas headless (4)
| Ferramenta | Descrição |
|------|-------------|
| `run_headless_scene` | Executar uma cena em um processo Godot headless separado (ex.: a suíte de testes de um projeto) |
| `run_headless_script` | Executar um script `extends SceneTree` com `godot --headless --script` |
| `get_godot_executable` | Caminho do binário Godot do editor, caminho do projeto e plataforma |
| `run_gut_tests` | Executar os testes unitários GUT do projeto em modo headless (suíte completa, scripts selecionados ou testes individuais); resultados estruturados a partir do JUnit XML do GUT |

### Ferramentas de Android (3)
| Ferramenta | Descrição |
|------|-------------|
| `list_android_devices` | Listar dispositivos Android visíveis ao adb |
| `get_android_preset_info` | Ler o nome do pacote/caminho de exportação de um preset de exportação Android |
| `deploy_to_android` | Exportar APK, instalar via adb e iniciar (como o Remote Deploy) |

### Ferramentas de conexão (1)
| Ferramenta | Descrição |
|------|-------------|
| `wait_for_editor` | Aguardar até que o editor Godot se conecte a este servidor (lado do servidor, tempo limite) |

## Principais recursos

- **Desfazer**: a maioria das edições de cena passa pelo UndoRedo do Godot e aceita Ctrl+Z. Scripts, outros arquivos e as configurações do projeto não, então mantenha o projeto no Git
- **Pontos de verificação**: restaure o que a IA mudou, inclusive arquivos e configurações do projeto. Não substituem o Git
- **Parsing inteligente de tipos**: `"Vector2(100, 200)"`, `"#ff0000"`, `"Color(1,0,0)"` são convertidos automaticamente
- **Reconexão automática**: reconexão com backoff exponencial (1s → 2s → 4s ... → 60s máx.)
- **Heartbeat**: ping/pong a cada 10s mantém a conexão ativa
- **Erros úteis**: as respostas de erro incluem sugestões de próximos passos

## Comparação

Há bons servidores MCP gratuitos para Godot. Fizemos o mesmo trabalho com [xo](https://github.com/xibbon/xo) 0.1.0 e [godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1, com um script e sem IA, 5 vezes cada (15 de dezembro de 2026, Windows 11, Godot 4.8): instalar, jogar com uma entrada fixa, mostrar a falha, mudar o código e repetir a mesma entrada. Os três concluíram todas as execuções.

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| Preço | US$ 15, pagamento único | grátis, código aberto | grátis, código aberto |
| Instalação | um comando | compilar (não havia download naquele dia) e 2 comandos | descompactar, uv ou Python, 2 cliques |
| Texto que a IA recebe no início | cerca de 220.000 caracteres; cerca de 5.000 no modo Code (1.25) | 3.800 | 127.100 |
| Grava o que uma pessoa joga | sim | não | não |
| Acha o primeiro momento da falha e avalia a correção | sim | você ou sua IA | você ou sua IA |
| Uma caixa movida ao acaso parou no mesmo lugar nas 5 repetições | sim | não | não |

**Escolha um gratuito** se uma lista fixa de entradas basta para mostrar seus bugs: os dois a repetiram de forma confiável. O xo é o mais leve de ler e tem breakpoints; o godot-ai não precisa de compilador e aceita muitos clientes. **Escolha o Godot MCP Pro** se você quer jogar até o bug aparecer e ter a gravação, o momento da falha e o resultado depois da correção.

## Licença

A versão completa é proprietária; as condições estão no arquivo `LICENSE` do pacote comprado. A compra inclui atualizações vitalícias. O plugin tem licença MIT ([LICENSE](../LICENSE)) e o servidor da edição gratuita, PolyForm Shield 1.0.0 ([server/LICENSE](../server/LICENSE)).

O código-fonte TypeScript do servidor está no zip (`server/src`), então você pode ler o que ele faz. A LICENSE do zip permite usar o pacote em qualquer número de projetos seus, inclusive comerciais, e instalá-lo em qualquer número de máquinas suas. Ela não permite redistribuí-lo nem compartilhá-lo, nem compartilhar qualquer parte do código-fonte, nem redistribuir uma versão modificada como produto concorrente.
