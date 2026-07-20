## 统一音频管理器（autoload：AudioManager）
## 复刻原版 manager.sound：bgm 循环播放（音量 0.7），各类 sfx 按需触发。
## 音乐/音效开关持久化到 SaveManager，跨场景保存（autoload 常驻）。
extends Node

const SaveManager = preload("res://scripts/save_manager.gd")

# 音频流（与 app-sound/config.json 的 sound name 一一对应）
const BGM := preload("res://assets/audio/bgm.mp3")
const SFX_NIU_FAIL := preload("res://assets/audio/sfx_niu_fail.mp3")
const SFX_GAME_FAIL := preload("res://assets/audio/sfx_game_fail.mp3")
const SFX_GAME_SUCCESS := preload("res://assets/audio/sfx_game_success.mp3")
const SFX_NIU_SUCCESS := preload("res://assets/audio/sfx_niu_success.mp3")
const SFX_CELL_CLICK := preload("res://assets/audio/sfx_cell_click.mp3")
const SFX_BUTTON := preload("res://assets/audio/sfx_button.mp3")

const MUSIC_DB := -4.0   # 约 0.7 线性音量（原版 bgm volume .7）

var _music_player: AudioStreamPlayer
var _sfx_player: AudioStreamPlayer
var _sfx := {}

var music_enabled := true
var sfx_enabled := true


func _ready() -> void:
	# 读取存档开关
	var a := SaveManager.load_audio()
	music_enabled = a["music"]
	sfx_enabled = a["sfx"]

	# 音乐播放器（循环）
	_music_player = AudioStreamPlayer.new()
	_music_player.stream = BGM
	_music_player.volume_db = MUSIC_DB if music_enabled else -80.0
	_music_player.bus = "Master"
	_music_player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_music_player)

	# 音效播放器（单发）
	_sfx_player = AudioStreamPlayer.new()
	_sfx_player.bus = "Master"
	_sfx_player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_sfx_player)

	_sfx = {
		"niu_fail": SFX_NIU_FAIL,
		"game_fail": SFX_GAME_FAIL,
		"game_success": SFX_GAME_SUCCESS,
		"niu_success": SFX_NIU_SUCCESS,
		"cell_click": SFX_CELL_CLICK,
		"button": SFX_BUTTON,
	}

	# 进入即按开关启动 BGM（复刻 page-home / page-main onLoad 播放 music/bgm）
	if music_enabled:
		play_music()


## 播放背景音乐（已播放则忽略，避免重复触发导致跳帧）
func play_music() -> void:
	if _music_player == null or _music_player.stream == null:
		return
	if _music_player.playing:
		return
	_music_player.volume_db = MUSIC_DB if music_enabled else -80.0
	_music_player.play()


func stop_music() -> void:
	if _music_player != null and _music_player.playing:
		_music_player.stop()


## 播放一次性音效；sfx 关闭或未知名则忽略
func play_sfx(name: String) -> void:
	if not sfx_enabled:
		return
	if _sfx_player == null:
		return
	if not _sfx.has(name):
		return
	_sfx_player.stream = _sfx[name]
	_sfx_player.play()


## 音乐开关：true=开。开则续播，关则静音。
func set_music_enabled(on: bool) -> void:
	music_enabled = on
	if _music_player != null:
		if on:
			_music_player.volume_db = MUSIC_DB
			if not _music_player.playing:
				_music_player.play()
		else:
			_music_player.volume_db = -80.0
	SaveManager.save_audio(music_enabled, sfx_enabled)


func set_sfx_enabled(on: bool) -> void:
	sfx_enabled = on
	SaveManager.save_audio(music_enabled, sfx_enabled)


func toggle_music() -> bool:
	set_music_enabled(not music_enabled)
	return music_enabled


func toggle_sfx() -> bool:
	set_sfx_enabled(not sfx_enabled)
	return sfx_enabled
