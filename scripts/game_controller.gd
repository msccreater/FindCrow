## 游戏主控制器
## 管理游戏状态机、计时器、事件、UI交互
## 对应原版 page-main/game.js 中的 PageMain 主逻辑
extends Control

const BoardManager = preload("res://scripts/board_manager.gd")
const SaveManager = preload("res://scripts/save_manager.gd")
# 游戏模式（"mainline" | "survival"）由主菜单在实例化 game 场景前通过 _apply_mode() 设置，
# 不依赖 autoload 全局单例（早期尝试用 Session autoload，但 --script 模式下 autoload 不注册，
# 且 const 预加载同名脚本会遮蔽单例 → 已弃用，统一改为场景实例化前传参）。

# 原版主线路总关数（= configs 关卡数，levels.json 的 by_number 共 2002 条）
const TOTAL_LEVELS: int = 2002

# 计时模式起始关：原版主线(普通关卡)全程无倒计时，仅 每日挑战/生存模式 有计时。
# 若要复刻“后续关卡才有时间限制”的体感，把此值改为想要的起始关（如 50 → 第50关起开始倒计时）。
# 默认 999999 = 主线从不计时（忠实原版主线行为）。
const TIMED_MODE_FROM_LEVEL: int = 999999

# ===== 生存模式常量（复刻 DaoJiShi / DrawGrid 源码）=====
const SURVIVAL_INIT_SECONDS: float = 60.0     # SURVIVAL_MODE_COUNTDOWN_SECONDS
const SURVIVAL_ERROR_PENALTY: float = 5.0    # _SURVIVAL_TIME_PENALTY_SEC
const SURVIVAL_REVIVE_SECONDS: float = 60.0   # onFuHuoRevive 生存复活 +60s（每局一次）

## 复刻原版 DrawGrid.resolveMainLineConfigLevel：
## 主线路正常进度 configs/1..TOTAL_LEVELS 与闯关序号一一对应；
## 超过后回绕到 501..TOTAL_LEVELS 之间循环（无尽模式），保证索引始终落在有数据的关卡内。
## 注意：返回的只是“config 索引”，顶栏显示的闯关序号（current_level）并不回绕。
static func resolve_main_line(level: int) -> int:
	if level <= TOTAL_LEVELS:
		return level
	return 501 + (level - TOTAL_LEVELS - 1) % (TOTAL_LEVELS - 501 + 1)

# ========== 信号 ==========
signal game_win(level: int, time_left: float)
signal game_lose(level: int, reason: String)
signal time_updated(seconds: float)

# ========== 节点引用（场景中连接）==========
@onready var lbl_level: Label = $TopBar/TopContent/Row1/CenterStack/LblLevel if has_node("TopBar/TopContent/Row1/CenterStack/LblLevel") else null
@onready var lbl_timer: Label = $StatusLine/StatusHBox/RightPill/TimerContent/LblTimer if has_node("StatusLine/StatusHBox/RightPill/TimerContent/LblTimer") else null
@onready var timer_pill: PanelContainer = $StatusLine/StatusHBox/RightPill if has_node("StatusLine/StatusHBox/RightPill") else null
@onready var hearts_container: HBoxContainer = $TopBar/TopContent/Row1/CenterStack/Hearts if has_node("TopBar/TopContent/Row1/CenterStack/Hearts") else null
@onready var grid_area: Control = $GridArea if has_node("GridArea") else null
@onready var lbl_remaining: Label = $StatusLine/StatusHBox/LeftPill/PillContent/LblRemaining if has_node("StatusLine/StatusHBox/LeftPill/PillContent/LblRemaining") else null
@onready var lbl_score: Label = $StatusLine/LblScore if has_node("StatusLine/LblScore") else null
@onready var btn_hint: Button = $BottomBar/BottomContent/BtnHint if has_node("BottomBar/BottomContent/BtnHint") else null
@onready var btn_clear: Button = $BottomBar/BottomContent/BtnClear if has_node("BottomBar/BottomContent/BtnClear") else null
@onready var btn_show_cows: Button = $BottomBar/BottomContent/BtnShowCows if has_node("BottomBar/BottomContent/BtnShowCows") else null
@onready var btn_coords: Button = $BottomBar/BottomContent/BtnCoords if has_node("BottomBar/BottomContent/BtnCoords") else null
@onready var result_popup: Control = $ResultPopup if has_node("ResultPopup") else null
@onready var btn_revive: Button = $ResultPopup/PopupMargin/PopupVBox/Buttons/BtnRevive if has_node("ResultPopup/PopupMargin/PopupVBox/Buttons/BtnRevive") else null
@onready var rule_label_1: Label = $RulesArea/RulesHBox/Rule1Txt if has_node("RulesArea/RulesHBox/Rule1Txt") else null
@onready var rule_label_2: Label = $RulesArea/RulesHBox/Rule2Txt if has_node("RulesArea/RulesHBox/Rule2Txt") else null
@onready var rule_label_3: Label = $RulesArea/RulesHBox/Rule3Txt if has_node("RulesArea/RulesHBox/Rule3Txt") else null

# ========== 子系统 ==========
var board: BoardManager = null
var timer_node: Timer = null

# ========== 游戏状态 ==========
var current_level: int = 1
var grid_size: int = 5
var target_total: int = 4
var time_limit: float = 30.0
var time_remaining: float = 30.0
var is_counting: bool = false
var timed_mode: bool = false   # 当前关是否处于计时模式（主线默认 false，忠实原版）
var is_paused: bool = false
var game_started: bool = false
var finished: bool = false

# 生命值（替代原体力系统，错误扣血）
const MAX_LIVES: int = 3
var current_lives: int = 3

# 坐标显示开关
var coords_visible: bool = false

# ===== 生存模式状态 =====
var game_mode: String = "mainline"   # "mainline" | "survival"（来自 Session.autoload）
var survival_round: int = 1          # 当前生存轮次（=原版 _survivalRound）
var survival_score: int = 0          # 本局累计找到的牛数（=原版 survivalCowsFoundThisRun）
var survival_revive_used: bool = false  # 本局是否已用过复活（每局一次）


func _ready() -> void:
	name = "GameController"
	_init_systems()
	_connect_signals()
	# 模式由主菜单在实例化本场景前通过 _apply_mode() 设置（mainline / survival）。
	# 默认 mainline。
	if game_mode == "survival":
		call_deferred("start_survival")
	else:
		# 进入游戏场景后从存档关卡继续（缺省第 1 关）。
		# 原版按 configs/1 → configs/2 → … 顺序从易到难游玩，
		# 这里直接以存档关号作为起始，不再强制跳到第 2 关，也不再被旧存档卡在很后面的难关。
		var saved_level := SaveManager.load_level()
		call_deferred("start_level", maxi(1, saved_level))
	# 让三条规则标签各自持有独立的 LabelSettings，便于分别做红色脉冲（避免共享子资源互串）
	for lb in [rule_label_1, rule_label_2, rule_label_3]:
		if lb != null and lb.label_settings != null:
			lb.label_settings = lb.label_settings.duplicate()

	# 游戏内设置弹窗增加一个“返回主页”按钮（主场景不需要，默认隐藏）
	var sp = get_node_or_null("SettingsPopup")
	if sp != null and sp.has_method("open"):
		sp.set_home_visible(true)
		if sp.has_signal("home_requested"):
			sp.home_requested.connect(go_home)


## 主菜单在加入场景树前调用，传入游戏模式（避免依赖 autoload 全局名，兼容性更好）
func _apply_mode(mode: String) -> void:
	game_mode = mode


## 初始化子系统
func _init_systems() -> void:
	# 创建棋盘管理器（自绘板），直接挂到 GridArea 下。
	# board 自身在 _ready 里用 (0,0,0,0) 锚点 + 延迟同步撑满父容器，
	# 避免 FULL_RECT 的 size 被引擎覆盖回 0 的旧问题。
	board = BoardManager.new()
	board.name = "BoardManager"
	if grid_area:
		grid_area.add_child(board)
	else:
		add_child(board)

	# 创建倒计时器（后台运行，不一定要显示在UI上）
	timer_node = Timer.new()
	timer_node.one_shot = false
	timer_node.wait_time = 1.0
	timer_node.timeout.connect(_on_timer_tick)
	add_child(timer_node)


## 连接信号
func _connect_signals() -> void:
	if board:
		board.all_cows_found.connect(_on_all_found)
		board.cow_found.connect(_on_cow_found)
		board.error_made.connect(_on_error_made)
	time_updated.connect(_on_time_updated)


## 开始新关卡（主线）
func start_level(level_idx: int) -> void:
	game_mode = "mainline"
	current_level = level_idx
	SaveManager.save_level(current_level)

	if board:
		board.is_survival = false

	# 初始化棋盘：顶栏显示的是“闯关序号”current_level；
	# 实际加载的 config 索引由 resolve_main_line 映射（原版 DrawGrid.resolveMainLineConfigLevel）。
	if board:
		board.init_board(resolve_main_line(current_level))
		grid_size = board.grid_size
		target_total = board.target_total
	time_limit = 30.0 + float(grid_size) * 3.0 - float(target_total) * 1.5
	time_limit = maxf(time_limit, 12.0)
	time_remaining = time_limit

	# 重新开始：先重置生命值与坐标状态，再刷新 UI，否则红心会以旧的扣血值渲染
	current_lives = MAX_LIVES
	coords_visible = false
	if board:
		board.coords_on = false

	# 更新UI
	_update_level_ui()
	_update_remaining_ui()
	_update_hearts_ui()
	# 主线：隐藏计时/分数，显示命数
	if hearts_container: hearts_container.visible = true
	if lbl_timer: lbl_timer.visible = false
	if timer_pill: timer_pill.visible = false
	if lbl_score: lbl_score.visible = false
	# 中间间隔仅在显示计时药丸时出现，保证只显示剩余小牛时整体居中
	var spacer_mid = get_node_or_null("StatusLine/StatusHBox/SpacerMid")
	if spacer_mid: spacer_mid.visible = false

	game_started = true
	is_paused = false
	finished = false

	# 倒计时：原版主线(普通关卡)无倒计时，仅 每日挑战/生存模式 有。
	# timed_mode 由 TIMED_MODE_FROM_LEVEL 控制；默认主线不计时（也不会因时间到而判负）。
	timed_mode = current_level >= TIMED_MODE_FROM_LEVEL
	if timed_mode:
		await get_tree().create_timer(1.5).timeout
		start_countdown()
	else:
		is_counting = false
		time_remaining = time_limit  # 占位，不参与判定


## 开始生存模式（复刻原版 survivalMode 主流程）
func start_survival() -> void:
	game_mode = "survival"
	survival_round = 1
	survival_score = 0
	survival_revive_used = false
	timed_mode = true
	is_counting = false
	finished = false
	game_started = true
	current_lives = MAX_LIVES
	coords_visible = false
	if board:
		board.coords_on = false
		board.is_survival = true
		board.init_survival_round(survival_round)
		grid_size = board.grid_size
		target_total = board.target_total
	# 生存模式隐藏命数（原版 HeartShowHide：survival 下隐藏 hearts），显示计时/分数
	if hearts_container: hearts_container.visible = false
	if lbl_timer: lbl_timer.visible = true
	if timer_pill: timer_pill.visible = true
	if lbl_score: lbl_score.visible = true
	# 显示计时药丸时，中间的固定间隔也要出现
	var spacer_mid = get_node_or_null("StatusLine/StatusHBox/SpacerMid")
	if spacer_mid: spacer_mid.visible = true
	time_remaining = SURVIVAL_INIT_SECONDS
	time_limit = SURVIVAL_INIT_SECONDS
	_update_level_ui()
	_update_remaining_ui()
	_update_survival_ui()
	# 进场节奏：1.5s 后开始倒计时（与原版一致）
	await get_tree().create_timer(1.5).timeout
	if finished:
		return
	start_countdown()


## 开始倒计时
func start_countdown() -> void:
	is_counting = true
	if timer_node:
		timer_node.start()


## 暂停倒计时
func pause_countdown() -> void:
	is_paused = true
	if timer_node:
		timer_node.stop()


## 恢复倒计时
func resume_countdown() -> void:
	is_paused = false
	if timer_node and is_counting:
		timer_node.start()


## 增加时间（提示/奖励）
func add_time(seconds: float) -> void:
	time_remaining += seconds
	time_remaining = minf(time_remaining, 999.0)


## 每秒回调
func _on_timer_tick() -> void:
	if is_paused or not is_counting or finished:
		return

	time_remaining -= 1.0
	time_updated.emit(time_remaining)

	if time_remaining <= 0.0:
		time_remaining = 0.0
		_on_timeout()


## 超时
func _on_timeout() -> void:
	is_counting = false
	finished = true
	if timer_node:
		timer_node.stop()
	AudioManager.play_sfx("game_fail")
	if game_mode == "survival":
		game_lose.emit(current_level, "survival_timeout")
	else:
		game_lose.emit(current_level, "timeout")
	show_result(false)


## 找到所有牛！
func _on_all_found() -> void:
	if game_mode == "survival":
		# 生存模式本轮完成：先让玩家看清本轮全部牛（含“显示小牛”揭示的所有牛、
		# 以及最后一头牛的弹出动画），短暂停顿后再刷新棋盘进入下一轮。
		# finished=true 同时阻止棋盘输入、并暂停计时（_on_timer_tick 以 finished 为门）。
		finished = true
		if board:
			board.finished = true
		await get_tree().create_timer(0.8).timeout
		# 停顿期间若被重试/重开/退出打断（board 失效或 finished 已被复位），放弃本次推进
		if not is_instance_valid(board) or not board.finished:
			return
		var bonus: float = _survival_time_bonus(survival_round)["pass"]
		if bonus > 0.0:
			add_time(bonus)
		survival_round += 1
		if board:
			board.init_survival_round(survival_round)   # 内部会把 board.finished 复位为 false
			grid_size = board.grid_size
			target_total = board.target_total
		finished = false   # 重新开启本回合计时/输入门
		_update_level_ui()
		_update_remaining_ui()
		_update_survival_ui()
		return
	# 主线：胜利（先让玩家看清本轮全部牛 + 最后一头牛的弹出动画，短暂停顿再弹结算）
	finished = true
	is_counting = false
	if timer_node:
		timer_node.stop()
	AudioManager.play_sfx("game_success")
	game_win.emit(current_level, time_remaining)
	await get_tree().create_timer(0.8).timeout
	# 停顿期间若被退出/重开打断（board 失效或 finished 已被复位），放弃弹结算
	if not is_instance_valid(board) or not board.finished:
		return
	show_result(true)


## 找到一头牛 → 更新剩余计数 / 生存模式计分+加时
func _on_cow_found(count: int, total: int) -> void:
	_update_remaining_ui()
	if game_mode == "survival":
		survival_score += 1
		var bonus: float = _survival_time_bonus(survival_round)["per"]
		if bonus > 0.0:
			add_time(bonus)
		_update_survival_ui()


## 犯错
func _on_error_made(cell_idx: int, errors: int, max_errors: int) -> void:
	_spawn_broken_heart(cell_idx)
	var viol := {}
	if board != null:
		viol = board.rule_violations_on_error()
	_pulse_rule_labels(viol)
	if game_mode == "survival":
		# 生存模式：只扣时间（-5s），不扣命（原版 errors 不消耗 lives）
		add_time(-SURVIVAL_ERROR_PENALTY)
		_update_survival_ui()
		return
	# 主线：扣命
	current_lives = maxi(0, current_lives - 1)
	_update_hearts_ui()
	if current_lives <= 0 and not finished:
		_on_timeout()


## 使用提示（原版无限次，仅以激励视频广告作为门槛；
## 复刻版无广告系统，故直接免费无限使用，且不计时间惩罚）
func _on_hint_pressed() -> void:
	AudioManager.play_sfx("button")
	if finished or not board:
		return
	board.use_hint()


## 显示所有牛（作弊/调试功能）
func _on_show_cows_pressed() -> void:
	AudioManager.play_sfx("button")
	if finished or not board:
		return
	board.show_all_cows()


## 切换坐标显示
func _on_coords_pressed() -> void:
	AudioManager.play_sfx("button")
	coords_visible = not coords_visible
	if board:
		board.coords_on = coords_visible
		board.queue_redraw()  # 立即重绘，否则坐标标签要等下次点击才出现


## 清除叉号
func _on_clear_pressed() -> void:
	AudioManager.play_sfx("button")
	if finished or not board:
		return
	board.clear_all_crosses()


## 打开设置弹窗（音乐 / 音效开关）
func _on_settings_pressed() -> void:
	AudioManager.play_sfx("button")
	if has_node("SettingsPopup"):
		get_node("SettingsPopup").open()


## 显示结果弹窗
func show_result(is_win: bool) -> void:
	if result_popup:
		result_popup.visible = true
		var title_lbl: Label = result_popup.get_node_or_null("PopupMargin/PopupVBox/PopupPanel/PopupInner/TitleLabel")
		var info_lbl: Label = result_popup.get_node_or_null("PopupMargin/PopupVBox/PopupPanel/PopupInner/InfoLabel")
		var btn_next: Button = result_popup.get_node_or_null("PopupMargin/PopupVBox/PopupPanel/PopupInner/Buttons/BtnNext")
		var btn_revive: Button = result_popup.get_node_or_null("PopupMargin/PopupVBox/PopupPanel/PopupInner/Buttons/BtnRevive")
		if game_mode == "survival":
			if title_lbl: title_lbl.text = "🔥 生存结束！"
			if info_lbl: info_lbl.text = "本局找到 %d 头牛 · 抵达第 %d 轮" % [survival_score, survival_round]
			if btn_next: btn_next.visible = false
			if btn_revive: btn_revive.visible = not survival_revive_used
		else:
			if title_lbl: title_lbl.text = "🎉 通过第 %d 关！" % current_level if is_win else "失败了！"
			if info_lbl:
				if is_win:
					info_lbl.text = "找到全部 %d 头牛！" % board.target_total
				else:
					info_lbl.text = "找到 %d/%d 头牛" % [board.found_count, board.target_total]
			if btn_next: btn_next.visible = is_win
			if btn_revive: btn_revive.visible = false


## 更新UI - 关卡信息
func _update_level_ui() -> void:
	if lbl_level:
		if game_mode == "survival":
			lbl_level.text = "生存模式 - 第 %d 轮" % survival_round
		else:
			lbl_level.text = "第 %d 关" % current_level


## 更新UI - 生存模式计时/分数
func _update_survival_ui() -> void:
	if lbl_timer:
		var mins := int(time_remaining) / 60
		var secs := int(time_remaining) % 60
		lbl_timer.text = "时间: %02d:%02d" % [mins, secs]
	if lbl_score:
		lbl_score.text = "🐄 %d" % survival_score


## 计时刷新（连接 time_updated 信号）
func _on_time_updated(seconds: float) -> void:
	if game_mode == "survival" and lbl_timer:
		var mins := int(seconds) / 60
		var secs := int(seconds) % 60
		lbl_timer.text = "时间: %02d:%02d" % [mins, secs]


## 生存模式每轮时间奖励（复刻 DrawGrid._survivalTimeBonusForRound）
func _survival_time_bonus(round: int) -> Dictionary:
	var r := maxi(1, round)
	if r <= 20: return {"per": 5.0, "pass": 15.0}
	if r <= 40: return {"per": 4.0, "pass": 10.0}
	if r <= 50: return {"per": 3.0, "pass": 5.0}
	if r <= 60: return {"per": 2.0, "pass": 0.0}
	return {"per": 0.0, "pass": 0.0}


## 更新UI - 剩余牛数
func _update_remaining_ui() -> void:
	if lbl_remaining and board:
		var remain := board.target_total - board.found_count
		lbl_remaining.text = "剩余: %d" % maxi(0, remain)


## 更新UI - 生命值心形（固定3条命，错误扣血）
func _update_hearts_ui() -> void:
	if not hearts_container:
		return
	for child in hearts_container.get_children():
		child.free()

	for i in range(MAX_LIVES):
		var heart := TextureRect.new()
		heart.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		heart.custom_minimum_size = Vector2(38, 38)
		if i < current_lives:
			heart.texture = load("res://assets/textures/heart_full.png")
		else:
			heart.texture = load("res://assets/textures/heart_gray.png")
		hearts_container.add_child(heart)


## 重试当前关卡 / 生存模式“再来一次”
func retry_level() -> void:
	AudioManager.play_sfx("button")
	if result_popup:
		result_popup.visible = false
	if game_mode == "survival":
		# 生存模式：整局重开（轮次归1、分数归零、时间重置）
		start_survival()
		return
	if board:
		board.reset_level()
	time_remaining = time_limit
	finished = false
	game_started = false
	start_level(current_level)


## 返回主页
func go_home() -> void:
	AudioManager.play_sfx("button")
	get_tree().change_scene_to_file("res://scenes/main.tscn")


## 下一关
func next_level() -> void:
	AudioManager.play_sfx("button")
	current_level += 1
	if result_popup:
		result_popup.visible = false
	start_level(current_level)


## 复活
func revive() -> void:
	AudioManager.play_sfx("button")
	if result_popup:
		result_popup.visible = false
	if game_mode == "survival":
		# 生存复活：每局一次，+60s 继续当前轮（复刻 onFuHuoRevive 生存分支）
		if survival_revive_used:
			return
		survival_revive_used = true
		finished = false
		is_counting = true
		time_remaining += SURVIVAL_REVIVE_SECONDS
		if timer_node:
			timer_node.start()
		_update_survival_ui()
		return
	# 主线复活：补足时间 + 至少1条命
	finished = false
	time_remaining = maxf(15.0, time_limit * 0.5)
	current_lives = maxi(1, current_lives)
	_update_hearts_ui()
	is_counting = true
	if timer_node:
		timer_node.start()


func _spawn_broken_heart(cell_idx: int) -> void:
	if not board:
		return
	var gp := board.cell_center_global(cell_idx)
	var tex := load("res://assets/textures/heart_broken.png")
	if tex == null:
		return
	var tr := TextureRect.new()
	tr.texture = tex
	tr.expand_mode = 6
	tr.stretch_mode = 5
	var cell_px := 48.0
	if board != null:
		cell_px = board.cell_side_px()
	var sz := Vector2(cell_px, cell_px)
	tr.custom_minimum_size = sz
	tr.size = sz
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(tr)
	tr.global_position = gp - sz / 2.0
	tr.modulate = Color(1, 1, 1, 0)
	tr.scale = Vector2(2, 2)
	var tw := create_tween()
	tw.tween_property(tr, "scale", Vector2(1, 1), 0.2).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_BACK)
	tw.parallel().tween_property(tr, "modulate:a", 1.0, 0.2)
	tw.tween_property(tr, "modulate:a", 0.0, 0.15).set_delay(0.2)
	tw.tween_callback(tr.queue_free)

func _pulse_rule_labels(viol: Dictionary) -> void:
	# 只让"被违反的对应规则"闪红；映射：Rule1=同色区 / Rule2=同行列 / Rule3=相邻
	var red := Color(0.86, 0.196, 0.196, 1.0)
	var normal := Color(0.3, 0.3, 0.3, 1.0)
	var mapping := [
		[rule_label_1, viol.get("sameColorTwice", false)],
		[rule_label_2, viol.get("sameRowOrCol", false)],
		[rule_label_3, viol.get("adjacentCows", false)],
	]
	for entry in mapping:
		var lb: Label = entry[0]
		var is_viol: bool = entry[1]
		if lb == null or not is_viol:
			continue
		var ls: LabelSettings = lb.label_settings
		if ls == null:
			continue
		var tw := create_tween()
		tw.tween_method(func(t: float): ls.font_color = normal.lerp(red, t), 0.0, 1.0, 0.12)
		tw.tween_method(func(t: float): ls.font_color = red.lerp(normal, t), 0.0, 1.0, 0.35)
