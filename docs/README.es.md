> **Language:** [English](FULL-VERSION.md) | [日本語](README.ja.md) | [Português (BR)](README.pt-br.md) | Español | [Русский](README.ru.md) | [简体中文](README.zh.md) | [हिन्दी](README.hi.md)

# Godot MCP Pro

Servidor MCP (Model Context Protocol) premium para desarrollo de juegos con Godot potenciado por IA. Conecta asistentes de IA como Claude directamente a tu editor de Godot con **209 herramientas potentes**.

## Arquitectura

```
AI Assistant ←—stdio/MCP—→ Node.js Server ←—WebSocket:6505—→ Godot Editor Plugin
```

- **Tiempo real**: la conexión WebSocket ofrece respuesta instantánea, sin sondeo de archivos
- **Integración con el editor**: acceso completo a la API del editor de Godot, al sistema UndoRedo y al árbol de escena
- **JSON-RPC 2.0**: protocolo estándar con códigos de error y sugerencias adecuados

**Probado:** la versión 1.25 se probó en Windows 11 con Godot 4.4.1, 4.5.1, 4.6.2 y 4.8 stable, y 4.7.2 .NET. Esta versión no se probó en macOS ni en Linux. Con la 1.24, en macOS (Apple silicon) y Ubuntu (x64) solo se probó el setup, sin Godot.

## Qué contiene este repositorio

> Este repositorio contiene la [edición gratuita](../README.md) (63 herramientas: servidor y plugin) y el plugin, que usan ambas ediciones. La edición gratuita se descarga en [Releases](https://github.com/youichi-uda/godot-mcp-pro/releases/latest). El servidor de la versión completa (209 herramientas), que es la que describe esta página, está en el paquete de pago — **pago único**, actualizaciones de por vida:
>
> - **Buy Me a Coffee**: <https://buymeacoffee.com/y1uda/extras>
> - **itch.io**: <https://y1uda.itch.io/godot-mcp-pro>
>
> La carpeta `server/` de aquí es el servidor de la edición gratuita.

## Inicio rápido

Necesitas Godot 4.4+. El paquete de Windows incluye Node.js; en macOS y Linux el setup descarga el oficial en su carpeta si no tienes ninguno. (Windows on Arm usa la copia x64 y no se ha probado.) Con el paquete completo de pago:

1. Descomprime el zip en un lugar donde pueda quedarse.
2. Windows: haz doble clic en **`setup.cmd`**. macOS / Linux: `sh setup.sh`. Elige el proyecto y tus clientes de IA.
3. Abre el proyecto en Godot e inicia tu cliente de IA en la carpeta del proyecto.

El setup instala y activa el plugin, añade el servidor a la configuración de tus clientes (las demás entradas se quedan) y comprueba el resultado. `setup.cmd doctor --project <dir>` encuentra problemas, `repair --project <dir>` los arregla, `undo` devuelve los archivos cambiados por la última ejecución a como estaban. Sin `npm install`, sin compilar. Detalles, actualización y el método manual: [INSTALL.md](../INSTALL.md) ([日本語](../INSTALL.ja.md)).

**Claude Desktop** sin el setup: haz doble clic en `godot-mcp-pro.mcpb` del zip; el plugin sigue yendo al proyecto.

### 1. Elige tu modo

Godot MCP Pro ofrece cinco modos para adaptarse al límite de herramientas de cualquier cliente:

| Modo | Herramientas | Ideal para |
|------|-------|----------|
| **Full** (predeterminado) | 209 | Claude Code, Cline, VS Code Copilot, Cursor |
| **Code** (`--code`) | 3 | Clientes que cargan todas las definiciones de herramientas en el contexto |
| **3D** (`--3d`) | 100 | Antigravity y otros clientes con límite de 100 herramientas que necesitan 3D |
| **Lite** (`--lite`) | 94 | Windsurf, JetBrains Junie, Gemini CLI |
| **Minimal** (`--minimal`) | 35 | OpenCode, LLM locales con contexto pequeño |

Con el modo **Code**, 3 herramientas dan acceso a las 209, y la IA tiene que leer unos 5.000 caracteres en lugar de unos 220.000.

`--3d` incluye las herramientas principales más física, AnimationTree y navegación, pero omite `uid_to_project_path`, `project_path_to_uid`, `compare_screenshots`, `clear_output`, `close_script`, `reload_open_scripts`, `set_anchor_preset`, `click_button_by_text`, `clear_editor_selection`, `reload_plugin`, `build_csharp` y `show_editor_dock` para no superar el límite de 100 herramientas.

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

Sustituye `--lite` por `--minimal` para la menor huella posible.

- **Lite** incluye: herramientas de project, scene, node, script, editor, input, runtime e input_map.
- **Minimal** incluye: 35 herramientas esenciales — información del proyecto, gestión de escenas, CRUD de nodos, edición de scripts, errores del editor, simulación de entrada e inspección en tiempo de ejecución.

Si tienes varios proyectos abiertos en Godot, añade `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }` a la configuración del servidor. Así no envía nada a ningún otro proyecto. Sin ella usa el editor que se conecta primero, que puede no ser el que quieres.

### 2. Modo CLI (alternativa a MCP)

Para clientes sin soporte MCP, o cuando quieres cero sobrecarga de contexto, usa la CLI directamente desde una terminal/herramienta bash. La CLI no necesita compilación: el servidor del zip ya está listo para ejecutarse.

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

Sustituye `/path/to/` por la ruta real donde extrajiste los archivos.

La CLI se conecta directamente al plugin del editor de Godot mediante WebSocket. Requiere:
- El editor de Godot en ejecución con el plugin MCP activado
- Un puerto disponible en el rango 6510-6514

**Ventaja**: los LLM descubren las capacidades de forma progresiva mediante `--help` en lugar de cargar todas las definiciones de herramientas de antemano. Funciona con cualquier cliente LLM que tenga acceso a terminal, independientemente de los límites de herramientas.

### 3. Compatibilidad de clientes

| Cliente | Modo recomendado | Notas |
|--------|-----------------|-------|
| Claude Code | Full (predeterminado) | Carga diferida de herramientas — coste de contexto mínimo |
| VS Code Copilot | Full | Virtual Tools agrupa las herramientas automáticamente |
| OpenAI Codex CLI | Full | MCPSearch difiere el exceso |
| Cline | Full | Sin límite estricto; usa `enabledTools` como lista blanca |
| Roo Code | Full | Sin límite estricto |
| Windsurf | Lite | Límite de 100 herramientas |
| JetBrains Junie | Lite | Límite de 100 herramientas |
| Gemini CLI | Lite | Límite del cliente de ~100; usa `excludeTools` para un control más fino |
| Cursor | Full | Límite de herramientas eliminado (Dynamic Context Discovery) |
| OpenCode | Minimal o CLI | Los modelos empeoran a partir de ~40 herramientas |
| LLM locales (LM Studio, etc.) | Minimal o CLI | La ventana de contexto es el cuello de botella |

### 4. Úsalo

Abre tu proyecto de Godot con el plugin activado y usa Claude Code para interactuar con el editor.

## Deshacer lo que cambió la IA

Antes de que una herramienta cambie tu proyecto por primera vez, el plugin crea por sí solo un punto de control. La pestaña **History** del panel MCP Pro muestra lo que cambió desde entonces, con las líneas, y quién lo cambió: una herramienta, tú en el editor o algo fuera de Godot. Puedes restaurar todo lo que cambiaron las herramientas o solo los archivos que elijas. Lo que cambiaste tú nunca se selecciona por ti. Antes de restaurar se copia el estado actual, así que también puedes revertir la restauración.

En los modos Full y Code, la IA también puede deshacer sus propios cambios. Con Lite, 3D y Minimal los puntos de control se crean igualmente, y restauras desde el panel.

**No sustituye a Git.** Las copias están dentro del proyecto, en `.godot_mcp/` (Git las ignora), con un máximo de 1 GB en total. Contienen tus archivos tal como son, así que excluye esa carpeta cuando entregues el proyecto a alguien. Los archivos binarios de más de 20 MB cada uno, o de más de 500 MB en conjunto, no se copian. En un proyecto grande las primeras copias tardan un poco (de 30 a 45 segundos para 10.000 archivos en nuestro ordenador); hasta entonces, las herramientas que cambian algo responden que tienen que esperar. No se puede volver a antes del primer punto de control, ni se incluye lo que está fuera de la carpeta del proyecto. Otros límites: [Known limits](FULL-VERSION.md#known-limits-of-125) (en inglés).

## Las 209 herramientas

### Herramientas de proyecto (10)
| Herramienta | Descripción |
|------|-------------|
| `get_project_info` | Metadatos del proyecto, versión, viewport, autoloads |
| `get_filesystem_tree` | Árbol de archivos recursivo con filtrado |
| `search_files` | Búsqueda de archivos fuzzy/glob (ranking con FuzzySearch del motor al usar `fuzzy` en Godot 4.8+) |
| `search_in_files` | Buscar contenido en los archivos del proyecto |
| `get_project_settings` | Leer la configuración de project.godot |
| `set_project_setting` | Establecer ajustes del proyecto mediante la API del editor |
| `uid_to_project_path` | Conversión UID → res:// |
| `project_path_to_uid` | Conversión res:// → UID |
| `add_autoload` | Registrar un singleton autoload |
| `remove_autoload` | Eliminar un singleton autoload |

### Herramientas de escena (11)
| Herramienta | Descripción |
|------|-------------|
| `get_scene_tree` | Árbol de escena en vivo con jerarquía |
| `get_scene_file_content` | Contenido sin procesar del archivo .tscn |
| `create_scene` | Crear nuevos archivos de escena |
| `open_scene` | Abrir escena en el editor |
| `reload_scene_from_path` | Volver a cargar una escena abierta desde su archivo, después de un cambio hecho fuera del editor |
| `delete_scene` | Eliminar archivo de escena |
| `add_scene_instance` | Instanciar escena como nodo hijo |
| `play_scene` | Ejecutar escena (main/current/custom) |
| `stop_scene` | Detener la escena en ejecución |
| `save_scene` | Guardar la escena actual en disco |
| `get_scene_exports` | Listar las variables @export de todos los nodos con script de un archivo de escena |

### Herramientas de nodos (17)
| Herramienta | Descripción |
|------|-------------|
| `add_node` | Añadir nodo con tipo y propiedades |
| `delete_node` | Eliminar nodo (con soporte de deshacer) |
| `duplicate_node` | Duplicar nodo e hijos |
| `move_node` | Mover/cambiar el padre de un nodo |
| `update_property` | Establecer cualquier propiedad (análisis automático de tipos) |
| `get_node_properties` | Obtener todas las propiedades del nodo |
| `add_resource` | Añadir Shape/Material/etc. al nodo |
| `set_anchor_preset` | Establecer el preset de anclaje de un Control |
| `rename_node` | Renombrar un nodo de la escena |
| `connect_signal` | Conectar señal entre nodos |
| `disconnect_signal` | Desconectar conexión de señal |
| `get_node_groups` | Obtener los grupos a los que pertenece un nodo |
| `set_node_groups` | Establecer la pertenencia del nodo a grupos |
| `find_nodes_in_group` | Encontrar todos los nodos de un grupo |
| `get_editor_selection` | Obtener los nodos seleccionados en el dock Scene |
| `select_nodes` | Seleccionar (y opcionalmente enfocar/inspeccionar) nodos en el dock Scene |
| `clear_editor_selection` | Limpiar la selección del dock Scene |

### Herramientas de scripts (12)
| Herramienta | Descripción |
|------|-------------|
| `list_scripts` | Listar todos los scripts con información de clase |
| `read_script` | Leer el contenido de un script |
| `create_script` | Crear nuevo script con plantilla |
| `edit_script` | Buscar/reemplazar o edición completa |
| `attach_script` | Asignar script a un nodo |
| `validate_script` | Validar la sintaxis de GDScript |
| `lint_gdscript` | Check GDScript before or after writing: errors, analyzer warnings, indentation against the project setting, fixes |
| `get_class_reference` | Godot's class reference for the editor's exact version, offline (signatures and docs) |
| `build_csharp` | Build the project's C# code (Godot .NET) with the dotnet CLI; compiler errors and warnings with file, line and code |
| `close_script` | Cerrar una pestaña del editor de scripts; se niega si hay cambios sin guardar salvo que se indique descartarlos (Godot 4.7+) |
| `reload_open_scripts` | Recargar desde disco los scripts abiertos, conservando los búferes sin guardar (Godot 4.7+) |
| `get_open_scripts` | Listar los scripts abiertos en el editor |

### Herramientas del editor (16)
| Herramienta | Descripción |
|------|-------------|
| `get_editor_errors` | Obtener errores y stack traces |
| `get_output_log` | Obtener el contenido del panel de salida |
| `get_editor_screenshot` | Capturar el viewport del editor |
| `get_game_screenshot` | Capturar el juego en ejecución |
| `execute_editor_script` | Ejecutar GDScript arbitrario en el editor |
| `clear_output` | Limpiar el panel de salida |
| `get_signals` | Obtener todas las señales de un nodo con sus conexiones |
| `reload_plugin` | Recargar el plugin MCP (reconexión automática) |
| `reload_project` | Volver a escanear el sistema de archivos y recargar scripts |
| `compare_screenshots` | Comparar dos capturas de pantalla |
| `set_auto_dismiss` | Cerrar automáticamente diálogos bloqueantes del editor ("Reload from disk?", etc.) |
| `get_editor_camera` | Obtener posición/rotación/FOV de la cámara del editor 3D (+ ajustes de snap en 4.6+) |
| `set_editor_camera` | Mover la cámara del editor 3D para encuadrar una vista |
| `get_unsaved_state` | Informar de escenas/scripts abiertos con cambios sin guardar (las listas de cambios sin guardar requieren Godot 4.7+) |
| `save_all` | Guardar todas las escenas abiertas y los búferes de scripts modificados, e informar de lo guardado (los scripts requieren Godot 4.7+) |
| `show_editor_dock` | Traer al frente un dock del editor o una pantalla principal (2D, 3D, Script, Game, FileSystem, Inspector, Output, ...), o listarlos si se llama sin nombre (los docks que no son pantallas principales requieren Godot 4.6+) |

### Herramientas de entrada (5)
| Herramienta | Descripción |
|------|-------------|
| `simulate_key` | Simular pulsación/liberación de tecla |
| `simulate_mouse_click` | Simular clic del ratón en una posición |
| `simulate_mouse_move` | Simular movimiento del ratón |
| `simulate_action` | Simular una Input Action de Godot |
| `simulate_sequence` | Secuencia de eventos de entrada con retardos por frames |

### Herramientas de Input Map (2)
| Herramienta | Descripción |
|------|-------------|
| `get_input_actions` | Listar todas las acciones de entrada |
| `set_input_action` | Crear/modificar acción de entrada |

### Herramientas de runtime (20)
| Herramienta | Descripción |
|------|-------------|
| `get_game_scene_tree` | Árbol de escena del juego en ejecución |
| `get_game_node_properties` | Propiedades de nodos en el juego en ejecución |
| `set_game_node_property` | Establecer propiedad de nodo en el juego en ejecución |
| `execute_game_script` | Ejecutar GDScript en el contexto del juego |
| `capture_frames` | Captura de pantalla de múltiples frames |
| `record_frames` | Grabar muchos frames como archivos PNG en disco |
| `monitor_properties` | Registrar valores de propiedades a lo largo del tiempo |
| `watch_signals` | Registrar las emisiones de señales de nodos durante un periodo |
| `start_recording` | Iniciar grabación de entrada |
| `stop_recording` | Detener grabación de entrada |
| `replay_recording` | Reproducir la entrada grabada |
| `find_nodes_by_script` | Encontrar nodos del juego por script |
| `get_autoload` | Obtener propiedades de un nodo autoload |
| `find_ui_elements` | Encontrar elementos de UI en el juego |
| `click_button_by_text` | Hacer clic en un botón por su texto |
| `wait_for_node` | Esperar a que aparezca un nodo |
| `find_nearby_nodes` | Encontrar nodos cerca de una posición |
| `navigate_to` | Navegar a una posición objetivo |
| `move_to` | Hacer caminar al personaje hasta el objetivo |
| `batch_get_properties` | Obtener en lote propiedades de varios nodos |

### Herramientas de animación (6)
| Herramienta | Descripción |
|------|-------------|
| `list_animations` | Listar todas las animaciones de un AnimationPlayer |
| `create_animation` | Crear nueva animación |
| `add_animation_track` | Añadir pista (value/position/rotation/method/bezier) con un modo de interpolación (makima en Godot 4.8+) |
| `set_animation_keyframe` | Insertar keyframe en una pista |
| `get_animation_info` | Información detallada de la animación con todas las pistas/claves |
| `remove_animation` | Eliminar una animación |

### Herramientas de TileMap (6)
| Herramienta | Descripción |
|------|-------------|
| `tilemap_set_cell` | Establecer una sola celda |
| `tilemap_fill_rect` | Rellenar una región rectangular con tiles |
| `tilemap_get_cell` | Obtener los datos del tile de una celda |
| `tilemap_clear` | Limpiar todas las celdas |
| `tilemap_get_info` | Información del TileMapLayer y fuentes del tile set |
| `tilemap_get_used_cells` | Lista de celdas usadas |

### Herramientas de tema y UI (9)
| Herramienta | Descripción |
|------|-------------|
| `create_theme` | Crear archivo de recurso Theme |
| `set_theme_color` | Establecer override de color del tema |
| `set_theme_constant` | Establecer override de constante del tema |
| `set_theme_font_size` | Establecer override de tamaño de fuente del tema |
| `set_theme_stylebox` | Establecer override de StyleBoxFlat |
| `setup_control` | Configurar el layout de Control/Container en una sola llamada (`fit_text` ajusta el tamaño de fuente al espacio disponible en Godot 4.8+) |
| `add_virtual_joystick` | Añadir un VirtualJoystick en pantalla vinculado a acciones de entrada (Godot 4.7+) |
| `set_theme_sound` | Establecer o quitar un override de sonido del tema en un Control (pressed_sound, hover_sound, focus_sound, ...) (Godot 4.8+) · `theme_path` + `theme_type` → Theme resource |
| `get_theme_info` | Obtener información de overrides del tema (overrides de sonido en Godot 4.8+) |

### Herramientas de profiling (2)
| Herramienta | Descripción |
|------|-------------|
| `get_performance_monitors` | Todos los monitores de rendimiento (FPS, memoria, física, etc.) |
| `get_editor_performance` | Resumen rápido de rendimiento |

### Herramientas de lotes y refactorización (7)
| Herramienta | Descripción |
|------|-------------|
| `find_nodes_by_type` | Encontrar todos los nodos de un tipo |
| `find_signal_connections` | Encontrar todas las conexiones de señales de la escena |
| `batch_set_property` | Establecer una propiedad en todos los nodos de un tipo |
| `batch_add_nodes` | Añadir un árbol de nodos completo en una sola llamada |
| `find_node_references` | Buscar un patrón en los archivos del proyecto |
| `get_scene_dependencies` | Obtener dependencias de recursos |
| `cross_scene_set_property` | Establecer una propiedad en todas las escenas |

### Herramientas de shaders (6)
| Herramienta | Descripción |
|------|-------------|
| `create_shader` | Crear shader con plantilla |
| `read_shader` | Leer archivo de shader |
| `edit_shader` | Editar shader (reemplazar/buscar-reemplazar) |
| `assign_shader_material` | Asignar ShaderMaterial a un nodo |
| `set_shader_param` | Establecer parámetro del shader |
| `get_shader_params` | Obtener todos los parámetros del shader |

### Herramientas de exportación (4)
| Herramienta | Descripción |
|------|-------------|
| `list_export_presets` | Listar presets de exportación |
| `export_project` | Obtener el comando de exportación para un preset |
| `export_patch_pck` | Exportar un PCK de parche solo con los archivos modificados desde los packs base indicados |
| `get_export_info` | Información del proyecto relacionada con la exportación |

### Herramientas de recursos (5)
| Herramienta | Descripción |
|------|-------------|
| `read_resource` | Leer propiedades de un recurso .tres |
| `edit_resource` | Editar propiedades de un recurso |
| `create_resource` | Crear nuevo recurso .tres |
| `get_resource_preview` | Obtener miniatura del recurso |
| `wait_for_import` | Escanear y esperar hasta que los archivos indicados se importen (estado por archivo, tiempo límite) |

### Herramientas de física (6)
| Herramienta | Descripción |
|------|-------------|
| `setup_collision` | Añadir formas de colisión a nodos |
| `set_physics_layers` | Establecer capa/máscara de colisión |
| `get_physics_layers` | Obtener información de capa/máscara de colisión |
| `add_raycast` | Añadir nodo RayCast2D/3D |
| `setup_physics_body` | Configurar propiedades del cuerpo físico |
| `get_collision_info` | Obtener detalles de las formas de colisión |

### Herramientas de escena 3D (9)
| Herramienta | Descripción |
|------|-------------|
| `add_mesh_instance` | Añadir MeshInstance3D con malla primitiva |
| `setup_lighting` | Añadir/configurar nodos de luz (sombras de contacto en Godot 4.8+) |
| `set_material_3d` | Establecer propiedades de StandardMaterial3D |
| `setup_environment` | Configurar WorldEnvironment |
| `setup_camera_3d` | Configurar propiedades de Camera3D |
| `add_gridmap` | Configurar nodo GridMap |
| `get_gridmap_info` | Inspeccionar un GridMap: MeshLibrary, límites, recuento por ítem, celdas filtradas (resumen de octantes en 4.7+) |
| `add_trail_3d` | Añadir una cinta Trail3D que se dibuja detrás de un objeto en movimiento (Godot 4.8+) |
| `focus_node` | Apuntar la cámara del editor 3D a un nodo para que llene la vista (ángulos predefinidos, proporción de relleno) |

### Herramientas de partículas (5)
| Herramienta | Descripción |
|------|-------------|
| `create_particles` | Crear GPUParticles2D/3D |
| `set_particle_material` | Configurar ParticleProcessMaterial (`preserve_color` en Godot 4.8+) |
| `set_particle_color_gradient` | Establecer gradiente de color para partículas |
| `apply_particle_preset` | Aplicar preset (fire, smoke, sparks, etc.) |
| `get_particle_info` | Obtener detalles del sistema de partículas |

### Herramientas de navegación (5)
| Herramienta | Descripción |
|------|-------------|
| `setup_navigation_region` | Configurar NavigationRegion |
| `bake_navigation_mesh` | Hornear (bake) la malla de navegación |
| `setup_navigation_agent` | Configurar NavigationAgent |
| `set_navigation_layers` | Establecer capas de navegación |
| `get_navigation_info` | Obtener información de la configuración de navegación |

### Herramientas de audio (6)
| Herramienta | Descripción |
|------|-------------|
| `get_audio_bus_layout` | Obtener información del layout de buses de audio |
| `add_audio_bus` | Añadir bus de audio |
| `set_audio_bus` | Configurar propiedades del bus de audio |
| `add_audio_bus_effect` | Añadir efecto a un bus de audio |
| `add_audio_player` | Añadir nodo AudioStreamPlayer |
| `get_audio_info` | Obtener información de nodos relacionados con audio |

### Herramientas de AnimationTree (9)
| Herramienta | Descripción |
|------|-------------|
| `create_animation_tree` | Crear AnimationTree |
| `get_animation_tree_structure` | Obtener la estructura del árbol |
| `add_state_machine_state` | Añadir estado a la máquina de estados |
| `remove_state_machine_state` | Eliminar estado de la máquina de estados |
| `add_state_machine_transition` | Añadir transición entre estados |
| `remove_state_machine_transition` | Eliminar transición de estado |
| `set_blend_tree_node` | Configurar nodos del blend tree |
| `set_tree_parameter` | Establecer parámetro del AnimationTree |
| `setup_ik_modifier` | Añadir y configurar un SkeletonModifier3D de IK (TwoBoneIK3D, CCDIK3D, FABRIK3D, ...) en un Skeleton3D (Godot 4.6+) |

### Herramientas de análisis y búsqueda (6)
| Herramienta | Descripción |
|------|-------------|
| `find_unused_resources` | Encontrar recursos no referenciados |
| `analyze_signal_flow` | Mapear las conexiones de señales |
| `analyze_scene_complexity` | Analizar el rendimiento de la escena |
| `find_script_references` | Encontrar dónde se usa un script/recurso |
| `detect_circular_dependencies` | Encontrar dependencias circulares entre escenas |
| `get_project_statistics` | Obtener estadísticas de todo el proyecto |

### Herramientas de testing y QA (6)
| Herramienta | Descripción |
|------|-------------|
| `run_test_scenario` | Ejecutar escenario de prueba automatizado |
| `assert_node_state` | Verificar valores de propiedades de nodos |
| `assert_screen_text` | Comprobar texto en pantalla |
| `run_stress_test` | Ejecutar prueba de estrés de rendimiento |
| `set_game_speed` | Leer/establecer el Engine.time_scale del juego en ejecución (cámara lenta / avance rápido) |
| `get_test_report` | Obtener informe de resultados de pruebas |

### Prueba de humo (1)
| Herramienta | Descripción |
|------|-------------|
| `run_smoke_test` | Jugar todo el juego una vez de forma automática: pulsar los botones, usar las acciones de entrada, abrir cada escena. Devuelve errores de script con archivo, línea y la entrada anterior, cierres, bloqueos, botones que no hacen nada o están tapados, caídas sin fin y una imagen de las pantallas |

### Herramientas de reproducción de errores (4)
| Herramienta | Descripción |
|------|-------------|
| `repro_record` | Iniciar el juego y grabar toda la entrada por fotograma, con paso de tiempo y semilla aleatoria fijos |
| `repro_finish` | Terminar la grabación, reproducirla una vez y devolver el primer fallo con valor, entrada anterior, errores de script e imagen |
| `repro_replay` | Reproducir la misma entrada (p. ej., tras una corrección): passes / still_fails / inconclusive, con imágenes de antes y después |
| `repro_list` | Listar los errores grabados con su último veredicto |

### Herramientas de referencias (2)
| Herramienta | Descripción |
|------|-------------|
| `find_broken_references` | Referencias a archivos que no existen, con archivo, línea y candidatos (mismo nombre, renombrado en Git); archivos cuya importación falló |
| `repair_references` | Mostrar la reparación como diff; aplicarla con copia de seguridad, importar de nuevo y comprobar que los archivos cargan; deshacer |

### Herramientas de puntos de control (4)
| Herramienta | Descripción |
|------|-------------|
| `checkpoint_create` | Crear un punto de control con nombre del proyecto, incluido el trabajo sin guardar en el editor |
| `checkpoint_list` | Listar los puntos de control |
| `checkpoint_diff` | Qué cambió desde un punto de control, con las líneas y quién lo cambió: una herramienta, tú en el editor o algo fuera de Godot |
| `checkpoint_restore` | Mostrar lo que se restauraría; con `apply: true` deshace lo que cambiaron las herramientas. Lo que cambiaste tú no se toca |

### Herramientas headless (4)
| Herramienta | Descripción |
|------|-------------|
| `run_headless_scene` | Ejecutar una escena en un proceso de Godot headless separado (p. ej., la suite de pruebas de un proyecto) |
| `run_headless_script` | Ejecutar un script `extends SceneTree` con `godot --headless --script` |
| `get_godot_executable` | Ruta del binario de Godot del editor, ruta del proyecto y plataforma |
| `run_gut_tests` | Ejecutar las pruebas unitarias GUT del proyecto en modo headless (suite completa, scripts seleccionados o pruebas individuales); resultados estructurados a partir del JUnit XML de GUT |

### Herramientas de Android (3)
| Herramienta | Descripción |
|------|-------------|
| `list_android_devices` | Listar dispositivos Android visibles para adb |
| `get_android_preset_info` | Leer el nombre de paquete/ruta de exportación de un preset de exportación Android |
| `deploy_to_android` | Exportar APK, instalar mediante adb y lanzar (como Remote Deploy) |

### Herramientas de conexión (1)
| Herramienta | Descripción |
|------|-------------|
| `wait_for_editor` | Esperar hasta que el editor de Godot se conecte a este servidor (lado del servidor, tiempo límite) |

## Características principales

- **Deshacer**: la mayoría de las ediciones de escena pasan por UndoRedo de Godot y admiten Ctrl+Z. Los scripts, otros archivos y los ajustes del proyecto no, así que guarda el proyecto en Git
- **Puntos de control**: restaura lo que cambió la IA, también archivos y ajustes del proyecto. No sustituyen a Git
- **Análisis inteligente de tipos**: `"Vector2(100, 200)"`, `"#ff0000"`, `"Color(1,0,0)"` se convierten automáticamente
- **Reconexión automática**: reconexión con backoff exponencial (1s → 2s → 4s ... → 60s máx.)
- **Heartbeat**: ping/pong cada 10s mantiene la conexión activa
- **Errores útiles**: las respuestas de error incluyen sugerencias de siguientes pasos

## Comparación

Hay buenos servidores MCP gratuitos para Godot. Hicimos el mismo trabajo con [xo](https://github.com/xibbon/xo) 0.1.0 y [godot-ai](https://github.com/hi-godot/godot-ai) 4.6.1, con un script y sin IA, 5 veces cada uno (15 de diciembre de 2026, Windows 11, Godot 4.8): instalar, jugar con una entrada fija, mostrar el fallo, cambiar el código y repetir la misma entrada. Los tres completaron todas las ejecuciones.

| | Godot MCP Pro | xo | godot-ai |
|---|---|---|---|
| Precio | 15 USD, pago único | gratis, código abierto | gratis, código abierto |
| Instalación | un comando | compilarlo (ese día no había descarga) y 2 comandos | descomprimir, uv o Python, 2 clics |
| Texto que tu IA recibe al empezar | unos 220.000 caracteres; unos 5.000 en modo Code (1.25) | 3.800 | 127.100 |
| Graba lo que juega una persona | sí | no | no |
| Encuentra el primer momento del fallo y juzga el arreglo | sí | lo haces tú o tu IA | lo haces tú o tu IA |
| Una caja movida al azar acabó en el mismo sitio en las 5 repeticiones | sí | no | no |

**Elige uno gratuito** si una lista fija de entradas basta para mostrar tus errores: ambos la repitieron de forma fiable. xo es el más ligero de leer y tiene puntos de interrupción; godot-ai no necesita compilador y admite muchos clientes. **Elige Godot MCP Pro** si quieres jugar hasta que aparezca el error y obtener la grabación, el momento del fallo y el resultado tras el arreglo.

## Licencia

La versión completa es propietaria; sus condiciones están en el archivo `LICENSE` del paquete comprado. La compra incluye actualizaciones de por vida. El plugin tiene licencia MIT ([LICENSE](../LICENSE)) y el servidor de la edición gratuita, PolyForm Shield 1.0.0 ([server/LICENSE](../server/LICENSE)).

El código fuente TypeScript del servidor está en el zip (`server/src`), así que puedes leer lo que hace. La LICENSE del zip te permite usar el paquete en cualquier número de proyectos propios, también comerciales, e instalarlo en cualquier número de tus propias máquinas. No te permite redistribuirlo ni compartirlo, ni compartir ninguna parte de su código fuente, ni redistribuir una versión modificada como producto competidor.
