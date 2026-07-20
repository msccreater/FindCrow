## 棋盘自绘管理器 —— 忠实复刻原版 page-main 的 GridRenderer + DrawGrid
## 原版用一个 Graphics 画布按公式一次性矢量绘制整个棋盘（不是 N 个节点）。
## 这里用 Godot 的 Control._draw() 1:1 复刻该绘制逻辑。
extends Control
class_name BoardManager

# ===== 信号（game_controller 连接）=====
signal all_cows_found()
signal error_made(cell_idx: int, errors: int, max_errors: int)
signal cow_found(count: int, total: int)

# ===== 原版 ZONE_COLORS（12 色，按顺序）=====
const ZONE_COLORS_HEX: Array[String] = [
	"#9179d1", # 0 紫
	"#5db2e3", # 1 蓝
	"#a2d289", # 2 绿
	"#e29eb8", # 3 粉
	"#409a9a", # 4 青
	"#9d5070", # 5 玫
	"#be9b3d", # 6 黄
	"#a3b7d2", # 7 灰蓝
	"#ffab6f", # 8 橙
	"#6082b2", # 9 钢蓝
	"#aa6a44", # 10 棕
	"#c75c5c", # 11 红
]
# ===== 原版 BoardMetrics =====
const CANVAS_INSET: float = 20.0
# CELL_MARGIN 由 cellMarginForDimension 决定（见 _margin_for）

# ===== 颜色常量 =====
const BG_COLOR := Color(0.933, 0.933, 0.933, 1.0)        # #EEEEEE
const EMPH_COLOR := Color(1.0, 0.863, 0.0, 1.0)          # 高亮黄 (255,220,0)
const CROSS_WRONG := Color(1.0, 0.0, 0.0, 1.0)           # 找错红叉
const CROSS_MARK := Color(1.0, 1.0, 1.0, 1.0)           # 标记白叉
const COORD_COLOR := Color(0.235, 0.235, 0.235, 1.0)     # 坐标字 (60,60,60)
const EMPH_LINE_W := 6.0

# ===== 纹理 =====
var cow_tex: Texture2D = null

# 复用的圆角样式盒（避免每帧每格 new）
var _sb: StyleBoxFlat = StyleBoxFlat.new()

# ===== 状态 =====
var grid_size: int = 4
var target_total: int = 4
var target_flags: Array = []
var zone_colors: Array = []
var marked_cells: Array[int] = []
var uncovered_cells: Array = []
var cross_progress: Array[float] = []
var cow_scales: Array[float] = []  # 找到的牛的弹出缩放（复刻原版牛 sprite 0→1.2→1.0 回弹），由 Tween 驱动
var found_count: int = 0
var error_count: int = 0
var finished: bool = false
var _revealing_all: bool = false   # 显示小牛进行中（防连点重入：同一回合只揭示一次）
var coords_on: bool = false
var emph_indices: Array[int] = []   # 提示高亮
var _stage_level: int = 1            # 当前关闯关序号（用于预置牛判断）
var is_survival: bool = false        # 生存模式：错格不扣命、不预置牛、找满牛交给 controller 推进下一轮

# survey 关卡按维度索引（生存模式随机取用），懒构建
var _survey_by_dim: Dictionary = {}

# ===== 几何（原版固定逻辑画布 CANVAS_EXTENT=650，按容器短边等比缩放）=====
var _canvas_extent: float = 650.0   # 固定逻辑尺寸（与原版一致）
var _draw_scale: float = 1.0        # 实际绘制缩放比
var _cell_side: float = 100.0
var _margin: float = 10.0
var _origin_x: float = 0.0
var _origin_y: float = 0.0
var _bg_radius: float = 12.0
var _cell_radius_base: float = 4.0

# ===== 输入追踪（复刻 DrawGrid.handlePointerDown/Move/Up）=====
const DRAG_THRESHOLD: float = 8.0
const DOUBLE_TAP_MS: int = 300
var _press_pos: Vector2 = Vector2.ZERO
var _press_cell: int = -1
var _dragging: bool = false
var _drag_state: bool = false            # true=本次拖拽标记为"叉", false=取消标记
var _drag_visited: Array[int] = []       # 本次拖拽已访问的格（避免重复触发）
var _prev_tap_ms: int = 0                # 上一次按下时间（双击检测）
var _prev_tap_idx: int = -1              # 上一次按下的格（双击检测）

var rng := RandomNumberGenerator.new()

# 关卡数据缓存（从 res://levels/levels.json 懒加载一次，按关卡号索引）
var _level_cache: Dictionary = {}


func _ready() -> void:
	name = "BoardManager"
	_load_textures()
	mouse_filter = Control.MOUSE_FILTER_STOP
	gui_input.connect(_on_gui_input)
	# 容器尺寸变化后需要重算几何
	resized.connect(queue_redraw)
	# 关键：动态 add_child 的节点容器可能未及时分发尺寸。
	# 不用 FULL_RECT（其 size 会被引擎用锚点覆盖回 0），改用 (0,0,0,0) 锚点，
	# 让 size/position 属性生效，再延迟同步父容器真实尺寸。
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	call_deferred("_sync_size_to_parent")


## 动态加入场景树后同步父容器尺寸，保证 _draw 居中 + 可点击区域正确。
## 锚点为 (0,0,0,0) 时 size 属性受引擎尊重（不会被锚点覆盖）。
func _sync_size_to_parent() -> void:
	var p := get_parent()
	if p == null:
		return
	# 等父容器完成布局（最多等 600 帧）。
	# 关键：绝不能用 call_deferred 递归自身——deferred 队列在同一帧的 idle 阶段会连续 flush，
	# 若父 size 始终无效则单帧内无限递归 → 栈溢出段错误（表现为“一进游戏就闪退”）。
	# 改用逐帧 await process_frame，每次真正等到下一帧，且节点被释放时安全退出。
	var tries := 0
	while (p.size.x <= 1.0 or p.size.y <= 1.0) and tries < 600:
		if not is_inside_tree():
			return
		await get_tree().process_frame
		if not is_instance_valid(p) or not is_inside_tree():
			return
		tries += 1
	if p.size.x <= 1.0 or p.size.y <= 1.0:
		# 兜底：父尺寸始终无效时用逻辑画布尺寸，至少保证可绘制/可点击（_draw 亦有兜底）
		size = Vector2(_canvas_extent, _canvas_extent)
		position = Vector2.ZERO
		queue_redraw()
		return
	size = p.size
	position = Vector2.ZERO
	queue_redraw()
	if not p.resized.is_connected(_on_parent_resized):
		p.resized.connect(_on_parent_resized)


func _on_parent_resized() -> void:
	var p := get_parent()
	if p != null and p.size.x > 1.0 and p.size.y > 1.0:
		size = p.size
		position = Vector2.ZERO
		queue_redraw()


func _load_textures() -> void:
	if ResourceLoader.exists("res://assets/textures/cow.png"):
		cow_tex = load("res://assets/textures/cow.png")


# ============================================================
#  关卡生成（复刻 LevelGenerator）
# ============================================================
static func dimension_for_stage(level: int) -> int:
	if level <= 2: return 4
	if level <= 9: return 6
	if level < 49: return 8
	if level < 100: return 10
	return 12


## 复刻 ShowTipGuide.survivalRoundToGridDimension（生存模式轮次→维度，含奇数维度）
static func survival_round_to_dimension(r: int) -> int:
	r = maxi(1, int(r))
	if r <= 1: return 4
	if r <= 3: return 5
	if r <= 5: return 6
	if r <= 7: return 7
	if r <= 9: return 8
	if r <= 11: return 9
	if r <= 13: return 10
	if r <= 15: return 11
	return 12


## 复刻 DrawGrid 生存模式：按轮次从 survey 关卡池随机取一关（维度=survivalRoundToGridDimension(round)）。
## 原版路径 survey/<sizeFolder>/<fileId>，sizeFolder 形如 "4x4".."12x12"，
## 我们按维度在已加载的 survey 数据中随机抽一条，等价于原版的随机 fileId。
func init_survival_round(round: int) -> void:
	is_survival = true
	_clear_state()
	var dim := survival_round_to_dimension(round)
	grid_size = dim
	target_total = dim
	var lay := _load_survey_layout(dim)
	if not lay.is_empty():
		grid_size = lay["n"]
		target_total = lay["total"]
		zone_colors = lay["colors"]
		target_flags = lay["flags"]
	else:
		var layout: Dictionary = _build_layout(dim)
		zone_colors = layout["zoneColorMap"]
		target_flags = layout["targetFlags"]
	_stage_level = 1
	found_count = 0
	error_count = 0
	finished = false
	emph_indices.clear()
	var n := grid_size * grid_size
	cross_progress.resize(n); cross_progress.fill(0.0)
	cow_scales.resize(n); cow_scales.fill(1.0)
	# 生存模式：不预置牛（原版 !survivalMode 才 revealFirstCowIfApplicable）
	queue_redraw()


## 构建 survey 关卡按维度索引（键形如 "survey/4x4/24"），供生存模式随机取用
func _build_survey_index() -> void:
	if _level_cache.is_empty():
		_load_levels_file()
	_survey_by_dim = {}
	for k in _level_cache.keys():
		if typeof(k) == TYPE_STRING and k.begins_with("survey/"):
			var d = _level_cache[k]
			if d is Dictionary and d.has("n"):
				var dim: int = d["n"]
				if not _survey_by_dim.has(dim):
					_survey_by_dim[dim] = []
				_survey_by_dim[dim].append(k)


## 随机取一个指定维度的 survey 关卡，返回 {n,total,colors,flags}；无则空
func _load_survey_layout(dim: int) -> Dictionary:
	if _survey_by_dim.is_empty():
		_build_survey_index()
	if not _survey_by_dim.has(dim) or _survey_by_dim[dim].is_empty():
		return {}
	var keys: Array = _survey_by_dim[dim]
	var key: String = keys[rng.randi_range(0, keys.size() - 1)]
	var d: Dictionary = _level_cache[key]
	var n: int = d["n"]
	var c: Array = d["c"]
	var cows: Array = d["cows"]
	var colors := Array()
	colors.resize(n * n)
	for i in n * n:
		var ci: int = c[i]
		colors[i] = ZONE_COLORS_HEX[ci % ZONE_COLORS_HEX.size()]
	var flags := Array()
	flags.resize(n * n)
	for i in n * n:
		flags[i] = false
	for cv in cows:
		flags[cv] = true
	return {"n": n, "total": cows.size(), "colors": colors, "flags": flags}


func init_board(level: int) -> void:
	_clear_state()
	# 优先加载原版固定关卡数据（res://levels/levels.json，按关卡号索引），
	# 与“每次进入都一样”的原版行为一致；找不到对应关卡时回退到算法生成。
	var lay := _load_layout(level)
	if not lay.is_empty():
		grid_size = lay["n"]
		target_total = lay["total"]
		zone_colors = lay["colors"]
		target_flags = lay["flags"]
	else:
		var dim := dimension_for_stage(level)
		grid_size = dim
		target_total = dim
		var layout: Dictionary = _build_layout(dim)
		zone_colors = layout["zoneColorMap"]
		target_flags = layout["targetFlags"]
	_stage_level = level
	is_survival = false
	found_count = 0
	error_count = 0
	finished = false
	emph_indices.clear()
	var n := grid_size * grid_size
	cross_progress.resize(n); cross_progress.fill(0.0)
	cow_scales.resize(n); cow_scales.fill(1.0)
	# 复刻 DrawGrid.revealFirstCowIfApplicable：第2关起默认翻开一头牛（原版主线行为）
	_reveal_first_cow_if_applicable(level)
	queue_redraw()


## 加载原版关卡数据：返回 {n, total, colors:[hex...], flags:[bool...]}
func _load_layout(level: int) -> Dictionary:
	if _level_cache.is_empty():
		_load_levels_file()
	var key := str(level)
	if not _level_cache.has(key):
		return {}
	var d: Dictionary = _level_cache[key]
	var n: int = d["n"]
	var c: Array = d["c"]
	var cows: Array = d["cows"]
	var colors := Array()
	colors.resize(n * n)
	for i in n * n:
		var ci: int = c[i]
		colors[i] = ZONE_COLORS_HEX[ci % ZONE_COLORS_HEX.size()]
	var flags := Array()
	flags.resize(n * n)
	for i in n * n:
		flags[i] = false
	for cv in cows:
		flags[cv] = true
	return {"n": n, "total": cows.size(), "colors": colors, "flags": flags}


## 读取 res://levels/levels.json（导出脚本由反编译工程生成）
func _load_levels_file() -> void:
	var path := "res://levels/levels.json"
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var txt := f.get_as_text()
	f.close()
	var j := JSON.new()
	if j.parse(txt) != OK:
		return
	var data: Variant = j.data
	if data is Dictionary and data.has("by_number"):
		_level_cache = data["by_number"]
	elif data is Dictionary:
		_level_cache = data


## 复刻 LevelGenerator.createProcedural：尝试生成满足三规则的布局
func _build_layout(dim: int) -> Dictionary:
	for i in range(2000):
		var lay := _attempt_layout(dim)
		if not lay.is_empty():
			return lay
	# 兜底：简化布局
	return _simple_layout(dim)


## 复刻 attemptLogicalLayout + distributeTargets + floodFillZones
func _attempt_layout(dim: int) -> Dictionary:
	var n := dim * dim
	var cows := _distribute_targets(dim)
	if cows == null:
		return {}
	var flags := Array()
	flags.resize(n)
	for i in n: flags[i] = false
	for c in cows: flags[c] = true
	var colors := _flood_zones(dim, cows)
	if colors.size() != n:
		return {}
	if not _validate_solvable(dim, colors, flags):
		return {}
	# 转成 {key: value} 形式返回（GDScript 字面量即 Dictionary）
	var result := Dictionary()
	result["dimension"] = dim
	result["zoneColorMap"] = colors
	result["targetFlags"] = flags
	result["targetCount"] = dim
	return result


## 复刻 attemptLogicalLayout + distributeTargets + floodFillZones（失败返回空 Dictionary）


## 复刻 distributeTargets：每行每列各一头牛（互不攻击的 Rook）
func _distribute_targets(dim: int) -> Array:
	var cols := Array()
	cols.resize(dim)
	for i in dim: cols[i] = i
	# Fisher–Yates 打乱
	for i in range(dim - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = cols[i]; cols[i] = cols[j]; cols[j] = t
	var cows := Array()
	for row in range(dim):
		cows.append(row * dim + cols[row])
	return cows


## 复刻 floodFillZones：从牛出发做连通区域填色，保证每个颜色区恰一头牛
func _flood_zones(dim: int, cows: Array) -> Array:
	var n := dim * dim
	var color := Array()
	color.resize(n)
	for i in n: color[i] = -1
	# 每个牛一个基准颜色（0..dim-1），由相应格式决定
	# 用 dim 种颜色循环，但需覆盖到 12 色板：取 (color_index % 12)
	var cow_color_idx := Array()
	for k in range(dim):
		cow_color_idx.append(k % ZONE_COLORS_HEX.size())
	for k in range(cows.size()):
		color[cows[k]] = cow_color_idx[k]
	var frontier: Array[int] = []
	frontier.assign(cows)
	while frontier.size() > 0:
		var next_frontier: Array[int] = []
		for p in frontier:
			var pr := p / dim
			var pc := p % dim
			for d in [[-1, 0], [1, 0], [0, -1], [0, 1]]:
				var nr: int = pr + d[0]
				var nc: int = pc + d[1]
				if nr < 0 or nr >= dim or nc < 0 or nc >= dim:
					continue
				var ni: int = nr * dim + nc
				if color[ni] == -1:
					color[ni] = color[p]
					next_frontier.append(ni)
		frontier = next_frontier
	# 若有未填充（孤立），随机补色
	for i in n:
		if color[i] == -1:
			color[i] = rng.randi_range(0, ZONE_COLORS_HEX.size() - 1)
	# 映射成 hex 字符串
	var out := Array()
	for i in n:
		out.append(ZONE_COLORS_HEX[color[i]])
	return out


## 复刻 validateSolvability 的简化版本：
## 该规则——每颜色区一头牛 + 每行每列一头牛 + 不相邻——在由
## "每行每列一头牛的 cows + 连通区域填色"构造下天然成立，这里做基本校验。
func _validate_solvable(dim: int, colors: Array, flags: Array) -> bool:
	# 每行每列一头牛
	var counts := Array()
	for r in range(dim):
		var c := 0
		for col in range(dim):
			if flags[r * dim + col]:
				c += 1
		if c != 1:
			return false
	for col in range(dim):
		var c := 0
		for r in range(dim):
			if flags[r * dim + col]:
				c += 1
		if c != 1:
			return false
	# 每个颜色区恰一头牛
	var by_color := {}
	for i in range(dim * dim):
		var hx: String = colors[i]
		if not by_color.has(hx):
			by_color[hx] = 0
		if flags[i]:
			by_color[hx] += 1
	for key in by_color.keys():
		if by_color[key] != 1:
			return false
	# 不相邻：8 邻域
	for i in range(dim * dim):
		if flags[i]:
			var r: int = int(i / dim)
			var col: int = i % dim
			for dr in [-1, 0, 1]:
				for dc in [-1, 0, 1]:
					if dr == 0 and dc == 0:
						continue
					var nr: int = r + dr
					var nc: int = col + dc
					if nr < 0 or nr >= dim or nc < 0 or nc >= dim:
						continue
					if flags[nr * dim + nc]:
						return false
	return true


## 兜底布局
func _simple_layout(dim: int) -> Dictionary:
	var n := dim * dim
	var colors := Array()
	for i in n:
		colors.append(ZONE_COLORS_HEX[rng.randi_range(0, ZONE_COLORS_HEX.size() - 1)])
	var flags := _distribute_targets(dim)
	var flag_arr := Array()
	flag_arr.resize(n)
	for i in n: flag_arr[i] = false
	for c in flags: flag_arr[c] = true
	return {"dimension": dim, "zoneColorMap": colors, "targetFlags": flag_arr, "targetCount": dim}


func _clear_state() -> void:
	marked_cells.clear()
	uncovered_cells.clear()
	emph_indices.clear()
	finished = false
	_revealing_all = false


## 复刻 DrawGrid.revealFirstCowIfApplicable：
## 原版在 !survivalMode && (dailyChallenge || stageIndex!=1 || 未启用第1关教程) 时，
## 选出含牛最少的颜色区，自动翻开一头牛（并计入已找到）。本复刻无 survival/daily/教程系统，
## 简化为：第2关起（stageIndex>=2）默认预置一头已找到的牛，让玩家从这头“送的”牛开始推理。
## 第1关保持纯净（对应原版教程引导自行放置第一头牛的语义）。
func _reveal_first_cow_if_applicable(level: int) -> void:
	if level < 2:
		return
	# 复刻原版 DrawGrid.revealFirstCowIfApplicable：
	# 统计「每个颜色区的格子总数」(遍历全部 zone_colors，不是只数牛)，
	# 在所有“含牛的区”里找格子数最少者，翻开该区里索引最小的那头牛。
	# （注意：原版数的是每区“格子数”，不是“牛数”——合法谜题每区恰好 1 头牛，
	#  若误数牛数则每区恒为 1、全打平，会退化成翻开第 0 区第一头牛，与原版不符。）
	var cell_counts := {}
	for hx in zone_colors:
		if not cell_counts.has(hx):
			cell_counts[hx] = 0
		cell_counts[hx] += 1
	# 在所有含牛的区里找最小格子数
	var min_cells := 1000000
	for i in target_flags.size():
		if target_flags[i]:
			var cnt: int = cell_counts.get(zone_colors[i], 0)
			if cnt < min_cells:
				min_cells = cnt
	if min_cells == 1000000:
		return
	# 翻开该区里索引最小、且为牛的格子（静默：只置状态，避免 init 阶段误触发信号/动画）
	for i in target_flags.size():
		if target_flags[i] and cell_counts.get(zone_colors[i], 0) == min_cells:
			uncovered_cells.append(i)
			if i in marked_cells:
				marked_cells.erase(i)
			cross_progress[i] = 0.0
			found_count += 1
			return


# ============================================================
#  几何（复刻 computeCellMetrics + 半径表）
# ============================================================
func _margin_for(dim: int) -> float:
	if dim <= 8: return 10.0
	if dim <= 10: return 6.0
	return 4.0


func _bg_radius_for(dim: int) -> float:
	match dim:
		4: return 32.0
		6: return 28.0
		8: return 24.0
		10: return 22.0
		12: return 18.0
		_: return clampf(40.0 - 1.2 * dim, 16.0, 32.0)


func _cell_radius_for(dim: int) -> float:
	match dim:
		4: return 12.0
		6: return 10.0
		8: return 8.0
		10: return 6.0
		12: return 4.0
		_: return clampf(20.0 - dim, 4.0, 12.0)


func _compute_geometry() -> void:
	# 原版用固定逻辑画布 650×650，这里保持一致。
	# 但原版坐标标签画在棋盘外侧约 35px（见 GridRenderer.paintCoordinates），
	# 而 Godot 的 Control._draw() 会把绘制裁剪到控件矩形内，
	# 因此缩放基准要额外预留标签空间，否则坐标标签被裁掉看不见。
	const COORD_MARGIN := 45.0
	var logical_extent := _canvas_extent + 2.0 * COORD_MARGIN
	var avail: float = minf(size.x, size.y)
	# 兜底：容器尺寸为0或过小时（headless/布局未完成），用逻辑画布本身作为基准
	if avail < 100.0:
		avail = logical_extent
	_draw_scale = avail / logical_extent if logical_extent > 0.0 else 1.0
	_margin = _margin_for(grid_size)
	_cell_side = (_canvas_extent - 2 * CANVAS_INSET - (grid_size - 1) * _margin) / float(grid_size)
	var total := grid_size * _cell_side + (grid_size - 1) * _margin
	_origin_x = -total / 2.0
	_origin_y = -total / 2.0
	_bg_radius = _bg_radius_for(grid_size)
	_cell_radius_base = _cell_radius_for(grid_size)


# ============================================================
#  绘制（复刻 GridRenderer.render）
# ============================================================
func _draw() -> void:
	if zone_colors.is_empty():
		return
	_compute_geometry()
	# 画布居中 + 等比缩放（逻辑 650 → 实际容器）
	var ctr := size / 2.0
	draw_set_transform(ctr, 0, Vector2(_draw_scale, _draw_scale))

	# 背景大圆角矩形（逻辑坐标）
	var half := _canvas_extent / 2.0
	_sb.bg_color = BG_COLOR
	_set_radius(_bg_radius)
	draw_style_box(_sb, Rect2(-half, -half, _canvas_extent, _canvas_extent))

	var emph_set := {}
	for e in emph_indices:
		emph_set[e] = true

	for idx in range(grid_size * grid_size):
		var col := idx % grid_size
		var row := idx / grid_size
		var base_x := _origin_x + col * (_cell_side + _margin)
		# Cocos 为 y 轴向上坐标系（row 0 在网格底部），Godot _draw 是 y 向下（row 0 在顶部）。
		# 为与原版视觉一致，这里把逻辑行翻转：row 0 画在底部。点击命中与坐标标签同步翻转。
		var base_y := _origin_y + (grid_size - 1 - row) * (_cell_side + _margin)
		var drawn := _cell_side
		var off := 0.5 * (_cell_side - drawn)
		var x := base_x + off
		var y := base_y + off
		var hex: String = zone_colors[idx]
		var col_c := Color(0.5, 0.5, 0.5)
		if Color.html_is_valid(hex):
			col_c = Color.from_string(hex, col_c)
		# 注：原版翻开找到的牛保持该格原本的色区颜色，仅在上方叠加牛贴图，不做整格变紫
		var radius := _cell_radius_base
		_sb.bg_color = col_c
		_set_radius(radius)
		draw_style_box(_sb, Rect2(x, y, drawn, drawn))
		# 高亮描边
		if emph_set.has(idx):
			draw_rect_border(x, y, drawn, drawn, radius, EMPH_COLOR, EMPH_LINE_W)
		# 牛 / 叉
		if idx in uncovered_cells:
			if target_flags[idx]:
				var cs := cow_scales[idx] if idx < cow_scales.size() else 1.0
				_paint_cow(x, y, drawn, cs)
			else:
				_paint_cross(x, y, drawn, cross_progress[idx], CROSS_WRONG)
		elif idx in marked_cells:
			_paint_cross(x, y, drawn, cross_progress[idx], CROSS_MARK)

	# 坐标标签（需抵消缩放以免文字模糊，改用屏幕坐标）
	if coords_on:
		_paint_coordinates(ctr)


func _set_radius(r: float) -> void:
	_sb.corner_radius_top_left = r
	_sb.corner_radius_top_right = r
	_sb.corner_radius_bottom_left = r
	_sb.corner_radius_bottom_right = r


## 画牛贴图（保持宽高比居中，复刻 positionTargetNode 0.8×side）
func _paint_cow(x: float, y: float, side: float, cow_scale: float = 1.0) -> void:
	if cow_tex == null:
		# 兜底：画一个简单牛形（圆）
		var r := side * 0.3 * cow_scale
		draw_circle(Vector2(x + side / 2.0, y + side / 2.0), r, Color(0.2, 0.12, 0.05))
		return
	var tw := float(cow_tex.get_width())
	var th := float(cow_tex.get_height())
	var ar := tw / th
	var l := 0.8 * side * cow_scale
	var w := l
	var h := l
	if ar > 1.0:
		h = l / ar
	else:
		w = l * ar
	var cx := x + side / 2.0
	var cy := y + side / 2.0
	draw_texture_rect(cow_tex, Rect2(cx - w / 2.0, cy - h / 2.0, w, h), false)


## 画叉（复刻 paintCross：圆头、线宽 side/140*18、臂长）
func _paint_cross(x: float, y: float, side: float, progress: float, color: Color) -> void:
	if progress <= 0.0:
		return
	var cx := x + side / 2.0
	var cy := y + side / 2.0
	var arm := (side / 2.0 - 0.25 * side) * progress
	var lw := side / 140.0 * 18.0
	# 用细矩形模拟圆头线段：画两条对角线
	_draw_line_rounded(cx - arm, cy + arm, cx + arm, cy - arm, lw, color)
	_draw_line_rounded(cx - arm, cy - arm, cx + arm, cy + arm, lw, color)


func _draw_line_rounded(x1: float, y1: float, x2: float, y2: float, lw: float, color: Color) -> void:
	# Godot 没有 round-cap 线段，用粗线 + 两端圆点模拟
	draw_line(Vector2(x1, y1), Vector2(x2, y2), color, lw, true)
	var r := lw / 2.0
	draw_circle(Vector2(x1, y1), r, color)
	draw_circle(Vector2(x2, y2), r, color)


func _paint_coordinates(ctr: Vector2) -> void:
	# 坐标标签在屏幕空间绘制（不受缩放影响，保持清晰）
	# 先重置变换到屏幕空间
	draw_set_transform(Vector2.ZERO)
	var font := get_theme_default_font()
	if font == null:
		return
	var fs := 24
	for s in range(grid_size):
		# 逻辑坐标 → 屏幕坐标
		var col_x := ctr.x + (_origin_x + s * (_cell_side + _margin) + _cell_side / 2.0) * _draw_scale
		var top_y := ctr.y + (_origin_y - 35.0) * _draw_scale
		_draw_coord_label(str(s + 1), col_x, top_y, font, fs)
		# 逻辑行 s 经 y 翻转后，实际位于 (grid_size-1-s) 的纵向位置
		var row_y := ctr.y + (_origin_y + (grid_size - 1 - s) * (_cell_side + _margin) + _cell_side / 2.0) * _draw_scale
		var left_x := ctr.x + (_origin_x - 35.0) * _draw_scale
		_draw_coord_label(_column_letter(s), left_x, row_y, font, fs)


## 复刻 GridRenderer 的字母编码：A,B,..,Z,AA..
func _column_letter(idx: int) -> String:
	var n := idx + 1
	var s := ""
	while n > 0:
		n -= 1
		s = String.chr(65 + (n % 26)) + s
		n = n / 26
	return s


func _draw_coord_label(txt: String, x: float, y: float, font: Font, fs: int) -> void:
	if font == null:
		return
	var sz := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, fs)
	draw_string(font, Vector2(x - sz.x / 2.0, y + sz.y / 2.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, COORD_COLOR)


func draw_rect_border(x: float, y: float, w: float, h: float, r: float, color: Color, lw: float) -> void:
	# 圆角矩形描边：用 4 段直线 + 4 角圆弧近似
	draw_line(Vector2(x + r, y), Vector2(x + w - r, y), color, lw, true)
	draw_line(Vector2(x + r, y + h), Vector2(x + w - r, y + h), color, lw, true)
	draw_line(Vector2(x, y + r), Vector2(x, y + h - r), color, lw, true)
	draw_line(Vector2(x + w, y + r), Vector2(x + w, y + h - r), color, lw, true)
	draw_arc(Vector2(x + r, y + r), r, PI, 1.5 * PI, 16, color, lw, true)
	draw_arc(Vector2(x + w - r, y + r), r, 1.5 * PI, 2.0 * PI, 16, color, lw, true)
	draw_arc(Vector2(x + r, y + h - r), r, 0.5 * PI, PI, 16, color, lw, true)
	draw_arc(Vector2(x + w - r, y + h - r), r, 0.0, 0.5 * PI, 16, color, lw, true)


# ============================================================
#  输入（复刻 DrawGrid 的 hitTestCell + 点击/拖拽）
# ============================================================
func _on_gui_input(ev: InputEvent) -> void:
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_on_press(mb.position, Time.get_ticks_msec())
			else:
				_on_release(mb.position, Time.get_ticks_msec())
	elif ev is InputEventMouseMotion:
		_on_move(ev as InputEventMouseMotion)


func _cell_at(local_pos: Vector2) -> int:
	_compute_geometry()
	# 屏幕坐标 → 逻辑坐标（逆向 draw_set_transform）
	var px := (local_pos.x - size.x / 2.0) / _draw_scale
	var py := (local_pos.y - size.y / 2.0) / _draw_scale
	var col := int(floor((px - _origin_x) / (_cell_side + _margin)))
	# 与渲染一致：逻辑行 s 的实际纵向位置为 (grid_size-1-s)，故逆向时 row = grid_size-1 - floor(...)
	var row := grid_size - 1 - int(floor((py - _origin_y) / (_cell_side + _margin)))
	if col < 0 or col >= grid_size or row < 0 or row >= grid_size:
		return -1
	var idx := row * grid_size + col
	# 落在间隙（margin）里则不算
	var cx := _origin_x + col * (_cell_side + _margin)
	var cy := _origin_y + (grid_size - 1 - row) * (_cell_side + _margin)
	if px < cx or px > cx + _cell_side or py < cy or py > cy + _cell_side:
		return -1
	return idx


func _on_press(pos: Vector2, t: int) -> void:
	if finished:
		return
	var idx := _cell_at(pos)
	_press_pos = pos
	_press_cell = idx
	if idx < 0:
		return
	# 双击检测 → 翻开（挖出）该格（复刻 handlePointerDown 的双击分支）
	if t - _prev_tap_ms <= DOUBLE_TAP_MS and _prev_tap_idx == idx:
		_dragging = false
		_uncover_cell(idx)
		_prev_tap_ms = 0
		_prev_tap_idx = -1
		return
	# 单次按下 = 进入"拖拽标记"模式，并立即对首格做标记/取消标记
	# 复刻：_dragState = !markedCells[t]; toggleCellMark(t, _dragState)
	_dragging = true
	_drag_visited.clear()
	_drag_state = not (idx in marked_cells)
	_set_mark(idx, _drag_state)
	_drag_visited.append(idx)
	_prev_tap_ms = t
	_prev_tap_idx = idx


func _on_move(mm: InputEventMouseMotion) -> void:
	if finished:
		return
	if _press_cell < 0:
		return
	# 必须按住左键才算拖拽；纯划过（未按键）绝不打叉 —— 修复"划过就打x"
	if mm.button_mask & MOUSE_BUTTON_MASK_LEFT == 0:
		return
	var pos := mm.position
	if not _dragging and pos.distance_to(_press_pos) > DRAG_THRESHOLD:
		_dragging = true
	if _dragging:
		var c := _cell_at(pos)
		if c >= 0 and not (c in _drag_visited):
			_set_mark(c, _drag_state)
			_drag_visited.append(c)


func _on_release(_pos: Vector2, _t: int) -> void:
	_dragging = false
	_drag_visited.clear()
	# 关键：释放后清空按下格，否则后续"纯划过"会被误判为拖拽而打叉
	_press_cell = -1


## 复刻 toggleCellMark(e, t)：t=true 打白叉标记（这里没牛），false 取消标记。
## 已翻开的格子不可再标记。
func _set_mark(idx: int, on: bool) -> void:
	if idx in uncovered_cells:
		return
	if (idx in marked_cells) == on:
		return
	if on:
		if not (idx in marked_cells):
			marked_cells.append(idx)
		AudioManager.play_sfx("cell_click")
	else:
		marked_cells.erase(idx)
	cross_progress[idx] = 1.0 if on else 0.0
	queue_redraw()


## 复刻 uncoverCell(e)：翻开（挖）该格。
## 是牛 → 找到（显示牛贴图）；不是牛 → 错误（红叉，扣一条命）。错误≥3 判负。
func _uncover_cell(idx: int) -> void:
	if finished or idx in uncovered_cells:
		return
	uncovered_cells.append(idx)
	# 翻开的格子不再需要提示高亮（避免已找到的牛仍残留一圈边框）
	if emph_indices.has(idx):
		emph_indices.erase(idx)
	if idx in marked_cells:
		marked_cells.erase(idx)
	cross_progress[idx] = 0.0
	if target_flags[idx]:
		# 找到牛！
		found_count += 1
		cow_found.emit(found_count, target_total)
		AudioManager.play_sfx("niu_success")
		# 复刻原版牛弹出动画：scale 0 → 1.2(backOut,0.2s) → 1.0(0.1s)，仅牛本身缩放
		_play_cow_pop(idx)
		if found_count >= target_total:
			# 生存模式：不置 finished，交给 controller 推进下一轮（计时累加、棋盘刷新）
			if not is_survival:
				finished = true
			all_cows_found.emit()
	else:
		# 翻错：红叉
		cross_progress[idx] = 1.0
		AudioManager.play_sfx("niu_fail")
		if is_survival:
			# 生存模式：只扣时间（由 controller 经 error_made 信号处理 -5s），不扣命、不结束本轮
			error_made.emit(idx, error_count, _max_errors())
		else:
			error_count += 1
			error_made.emit(idx, error_count, _max_errors())
		if error_count >= _max_errors():
			finished = true
	queue_redraw()


# 找到牛时的弹出动画：逐字复刻原版 Cocos（game.js:553）:
#   setScale(0) → tween 0→1.2(easing:"backOut",0.2s) → 1.2→1.0(0.1s)
# 用 Godot 原生 Tween 驱动（tween_method 注入归一化进度），曲线形状由
# _calc_cow_scale 精确复刻 Cocos 的 backOut（标准 s=1.70158，与本引擎一致）。
func _play_cow_pop(idx: int) -> void:
	cow_scales[idx] = 0.0
	queue_redraw()
	var tw := create_tween()
	# 用 lambda 确保参数顺序正确：tween_method 把归一化进度 0→1 作为第一个参数传入，
	# 再固定 idx。（切勿用 _set_cow_scale.bind(idx)——bind 追加在插值之后会导致参数错位！）
	tw.tween_method(func(t: float) -> void: _set_cow_scale(idx, t), 0.0, 1.0, 0.3)
	# 双保险：tween 结束再强制写一次终值，杜绝任何中断导致停在中间/0 值
	tw.finished.connect(func() -> void: _set_cow_scale(idx, 1.0))

func _set_cow_scale(idx: int, t: float) -> void:
	# 防御：若棋盘已重建（cow_scales 被 resize）而旧弹出动画 tween 仍在回调，
	# idx 可能越界，这里兜底跳过，避免 Invalid assignment 报错。
	if idx < 0 or idx >= cow_scales.size():
		return
	cow_scales[idx] = _calc_cow_scale(t)
	queue_redraw()

func _calc_cow_scale(t: float) -> float:
	# 原版两段在 0.2s/0.3s=0.6667 处分界：
	#   前段 t∈[0,0.6667): scale = 1.2 * backOut(u)，u=t/0.6667  → 0→过冲~1.305→1.2
	#   后段 t∈[0.6667,1]: scale = lerp(1.2, 1.0)                → 1.2→1.0 落定
	if t < 0.6667:
		return _back_out(t / 0.6667) * 1.2
	return lerp(1.2, 1.0, (t - 0.6667) / 0.3333)

# 标准 easeOutBack（Cocos "backOut" 同款公式，s=1.70158），t∈[0,1] 先过冲再落定
func _back_out(t: float, s: float = 1.70158) -> float:
	var p := t - 1.0
	return p * p * ((s + 1.0) * p + s) + 1.0


func _max_errors() -> int:
	return 3   # 原版 3 条命


# ============================================================
#  对外接口（game_controller 调用）
# ============================================================
func clear_all_crosses() -> void:
	marked_cells.clear()
	for i in range(grid_size * grid_size):
		if i in uncovered_cells:
			continue
		cross_progress[i] = 0.0
	queue_redraw()


## 显示当前回合所有尚未翻开的牛（原版“显示小牛”辅助功能）。
## 关键修复：先快照收集所有牛索引，再逐个翻开；且翻开过程不直接触发回合完成
## （all_cows_found），以免在迭代中途把棋盘重建掉，导致只显示几个牛。
## 全部翻开后若已集齐，则统一发一次 all_cows_found，由 controller 处理回合推进。
func show_all_cows() -> void:
	# 防连点重入：若本回合已在揭示中，或棋盘已结束/重建，直接忽略，避免连点触发多次重建造成卡顿
	if _revealing_all or finished:
		return
	var cows := []
	for i in range(grid_size * grid_size):
		if target_flags[i] and not (i in uncovered_cells):
			cows.append(i)
	if cows.is_empty():
		return
	# 先封锁输入，避免在揭示/停顿期间玩家误触
	finished = true
	_revealing_all = true
	for i in cows:
		_reveal_cow(i)
	AudioManager.play_sfx("niu_success")
	if found_count >= target_total:
		all_cows_found.emit()
	# 本轮揭示一次性完成（不 await）：回合推进/重建由 all_cows_found → controller 处理，
	# 那里会重新把 finished 复位为 false；这里提前解除重入门，允许下一回合再揭示。
	_revealing_all = false

## 内部：仅把该格作为“找到的牛”落定（计入 found_count、播放弹出动画、发 cow_found 信号），
## 不触发 all_cows_found（回合完成统一由 show_all_cows 末尾、或 _uncover_cell 正常流程处理）。
func _reveal_cow(idx: int) -> void:
	if idx in uncovered_cells:
		return
	uncovered_cells.append(idx)
	if emph_indices.has(idx):
		emph_indices.erase(idx)
	if idx in marked_cells:
		marked_cells.erase(idx)
	cross_progress[idx] = 0.0
	if target_flags[idx]:
		found_count += 1
		cow_found.emit(found_count, target_total)
		_play_cow_pop(idx)
	queue_redraw()


func use_hint() -> int:
	# 复刻原版 useHint：候选只在「尚未找到的牛」里挑（原版排除 _uncoveredCells）。
	# 若只排除 marked_cells，会选中已找到的牛 → 牛贴图盖住高亮边框，看起来“方框没显示”；
	# 也可能重复高亮同一格，造成“提示位置重复 / 点了没反应”。
	var candidates := []
	var fresh := []
	for i in range(grid_size * grid_size):
		if target_flags[i] and not (i in uncovered_cells):
			candidates.append(i)
			if not emph_indices.has(i):
				fresh.append(i)
	if candidates.is_empty():
		return -1
	# 优先挑一个还没被高亮过的牛，避免重复高亮同一格
	var pool := fresh if not fresh.is_empty() else candidates
	var pick: int = pool[rng.randi_range(0, pool.size() - 1)]
	if not emph_indices.has(pick):
		emph_indices.append(pick)
	queue_redraw()
	return pick


func reset_level() -> void:
	# 重试当前关：保留已加载的布局（zone_colors / target_flags），只复位对局状态，
	# 保证重试的是“同一关”，而非重新随机生成。
	_clear_state()
	found_count = 0
	error_count = 0
	finished = false
	var n := grid_size * grid_size
	cross_progress.resize(n); cross_progress.fill(0.0)
	cow_scales.resize(n); cow_scales.fill(1.0)
	# 重试同样要重新预置那头“送的”牛（复刻原版 restart 后的 revealFirstCowIfApplicable）
	_reveal_first_cow_if_applicable(_stage_level)
	queue_redraw()


func cell_center_global(cell_idx: int) -> Vector2:
	# 返回某格中心在全局坐标系下的位置（供 game_controller 在错误格处播放碎心动画）
	var col := cell_idx % grid_size
	var row := cell_idx / grid_size
	var lx := _origin_x + col * (_cell_side + _margin) + _cell_side / 2.0
	var ly := _origin_y + (grid_size - 1 - row) * (_cell_side + _margin) + _cell_side / 2.0
	var local := size / 2.0 + Vector2(lx, ly) * _draw_scale
	return get_global_transform() * local


func cell_side_px() -> float:
	# 单格在屏幕上的像素边长（= 逻辑边长 * 绘制缩放），供错误碎心动画按格子自适应大小
	return _cell_side * _draw_scale


## 复刻原版 syncRuleLabelColors：点错时算出"被违反的对应规则"。
## 返回 {sameColorTwice, sameRowOrCol, adjacentCows}，分别对应三条玩法规则。
func rule_violations_on_error() -> Dictionary:
	var list := []      # 已找到的牛（uncovered & target）
	var list2 := []     # 翻错的空格（uncovered & !target）
	for i in range(grid_size * grid_size):
		if not (i in uncovered_cells):
			continue
		if target_flags[i]:
			list.append(i)
		else:
			list2.append(i)
	if list2.is_empty():
		return {sameColorTwice=false, sameRowOrCol=false, adjacentCows=false}
	var agg := {sameColorTwice=false, sameRowOrCol=false, adjacentCows=false}
	for u in list2:
		var v := _hypothetical_violations(list + [u])
		if v.sameColorTwice: agg.sameColorTwice = true
		if v.sameRowOrCol: agg.sameRowOrCol = true
		if v.adjacentCows: agg.adjacentCows = true
	# 抑制：若对应规则与翻错格无关联，则不强亮该规则
	var supp_adj := _suppress_adjacent(list2)
	var supp_rowcol := _suppress_rowcol(list2)
	var supp_color := _suppress_samecolor(list2)
	if supp_adj: agg.adjacentCows = false
	if supp_rowcol: agg.sameRowOrCol = false
	if supp_color: agg.sameColorTwice = false
	# 兜底：若没有任何规则被违反，则高亮"未被抑制"的那条，保证玩家始终得到反馈
	if not (agg.sameColorTwice or agg.sameRowOrCol or agg.adjacentCows):
		agg = {sameColorTwice=not supp_color, sameRowOrCol=not supp_rowcol, adjacentCows=not supp_adj}
	return agg


func _hypothetical_violations(cows: Array) -> Dictionary:
	# 复刻 GridUtils.s：给定一组假设的牛，判断它们违反哪条规则
	if cows.size() < 2:
		return {sameColorTwice=false, sameRowOrCol=false, adjacentCows=false}
	var colors_seen := {}
	var same_color := false
	for idx in cows:
		var c: String = zone_colors[idx]
		if colors_seen.has(c): same_color = true
		else: colors_seen[c] = true
	var rows_seen := {}
	var cols_seen := {}
	var same_rc := false
	for idx in cows:
		var r: int = idx / grid_size
		var col: int = idx % grid_size
		if rows_seen.has(r) or cols_seen.has(col): same_rc = true
		rows_seen[r] = true
		cols_seen[col] = true
	var adj := false
	for a in range(cows.size()):
		for b in range(a + 1, cows.size()):
			var ra: int = cows[a] / grid_size
			var ca: int = cows[a] % grid_size
			var rb: int = cows[b] / grid_size
			var cb: int = cows[b] % grid_size
			if absi(ra - rb) <= 1 and absi(ca - cb) <= 1:
				adj = true
				break
		if adj: break
	return {sameColorTwice=same_color, sameRowOrCol=same_rc, adjacentCows=adj}


func _eight_neighbors(idx: int) -> Array:
	var r: int = idx / grid_size
	var c: int = idx % grid_size
	var out := []
	for dr in [-1, 0, 1]:
		for dc in [-1, 0, 1]:
			if dr == 0 and dc == 0: continue
			var nr: int = r + dr
			var nc: int = c + dc
			if nr >= 0 and nr < grid_size and nc >= 0 and nc < grid_size:
				out.append(nr * grid_size + nc)
	return out


func _suppress_adjacent(list2: Array) -> bool:
	# 复刻 shouldSuppressAdjacentRuleHighlight：翻错格的 8 邻域中只要有一个已被翻开，则不抑制
	for u in list2:
		for v in _eight_neighbors(u):
			if zone_colors[v] != null and (v in uncovered_cells):
				return false
	return true


func _suppress_rowcol(list2: Array) -> bool:
	# 复刻 shouldSuppressRowColRuleHighlight
	for u in list2:
		var r: int = u / grid_size
		var c: int = u % grid_size
		for k in range(grid_size):
			if k != c:
				var idx := r * grid_size + k
				if zone_colors[idx] != null and (idx in uncovered_cells):
					return false
		for rr in range(grid_size):
			if rr != r:
				var idx := rr * grid_size + c
				if zone_colors[idx] != null and (idx in uncovered_cells):
					return false
	return true


func _suppress_samecolor(list2: Array) -> bool:
	# 复刻 shouldSuppressSameColorRuleHighlight
	for u in list2:
		var color: String = zone_colors[u]
		for idx4 in range(target_flags.size()):
			if target_flags[idx4] and zone_colors[idx4] == color:
				if not (idx4 in uncovered_cells):
					return true
				break
	return false
