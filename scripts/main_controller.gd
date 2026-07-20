## 主页控制器
extends Control
signal start_game_requested()

const SaveManager = preload("res://scripts/save_manager.gd")
const GameScene = preload("res://scenes/game.tscn")

@onready var btn_start: Button = $CenterContainer/BtnStart if has_node("CenterContainer/BtnStart") else null


func _ready() -> void:
	name = "MainController"
	# 把“将从哪一关开始”直接显示在按钮上，避免“关卡数对不上”的困惑
	if btn_start != null:
		var lv := SaveManager.load_level()
		btn_start.text = "🎮 开始游戏（第 %d 关）" % lv

	
## 进入游戏场景，并在加入树之前设置模式（mainline / survival）
func _enter_game(mode: String) -> void:
	var inst = GameScene.instantiate()
	if inst.has_method("_apply_mode"):
		inst._apply_mode(mode)
	if get_tree().current_scene:
		get_tree().current_scene.queue_free()
	get_tree().root.add_child(inst)
	get_tree().current_scene = inst


func _on_start_pressed() -> void:
	AudioManager.play_sfx("button")
	_enter_game("mainline")


func _on_survival_pressed() -> void:
	AudioManager.play_sfx("button")
	_enter_game("survival")


## 重置进度：把存档关号清零到第 1 关，并更新按钮文案
func _on_reset_pressed() -> void:
	AudioManager.play_sfx("button")
	SaveManager.reset_progress()
	if btn_start != null:
		btn_start.text = "🎮 开始游戏（第 1 关）"


## 打开设置弹窗（音乐 / 音效开关）
func _on_settings_pressed() -> void:
	if has_node("SettingsPopup"):
		get_node("SettingsPopup").open()
