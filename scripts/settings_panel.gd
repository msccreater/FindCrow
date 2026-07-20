## 设置弹窗：音乐 / 音效 开关（原版 PopSetting 风格的开/关图标开关）
## 注意：AudioManager / SaveManager 是 autoload 单例，必须用注册名直接访问，
## 不能用 const X = preload(...) 预加载，否则会把单例遮蔽成类引用导致报错。
extends Control

# 游戏内“返回主页”按钮触发此信号，由 GameController 接管跳转
signal home_requested

@onready var tgl_music: Button = $Card/VBox/RowMusic/TglMusic if has_node("Card/VBox/RowMusic/TglMusic") else null
@onready var tgl_sfx: Button = $Card/VBox/RowSfx/TglSfx if has_node("Card/VBox/RowSfx/TglSfx") else null
@onready var btn_home: Button = $Card/VBox/BtnHome if has_node("Card/VBox/BtnHome") else null
@onready var btn_close: Button = $Card/VBox/BtnClose if has_node("Card/VBox/BtnClose") else null

var _sb_on: StyleBoxFlat
var _sb_off: StyleBoxFlat


func _ready() -> void:
	_sb_on = StyleBoxFlat.new()
	_sb_on.bg_color = Color(0.2, 0.7, 0.4, 1.0)
	_sb_on.set_corner_radius_all(25)
	_sb_on.content_margin_left = 14.0
	_sb_on.content_margin_right = 14.0

	_sb_off = StyleBoxFlat.new()
	_sb_off.bg_color = Color(0.62, 0.62, 0.68, 1.0)
	_sb_off.set_corner_radius_all(25)
	_sb_off.content_margin_left = 14.0
	_sb_off.content_margin_right = 14.0

	if tgl_music:
		tgl_music.pressed.connect(_on_music_toggled)
	if tgl_sfx:
		tgl_sfx.pressed.connect(_on_sfx_toggled)
	if btn_close:
		btn_close.pressed.connect(_close)
	if btn_home:
		btn_home.pressed.connect(_on_home_pressed)
	_refresh()


func _refresh() -> void:
	var m := AudioManager.music_enabled
	var s := AudioManager.sfx_enabled
	if tgl_music:
		tgl_music.text = "开" if m else "关"
		tgl_music.add_theme_stylebox_override("normal", _sb_on if m else _sb_off)
		tgl_music.add_theme_stylebox_override("pressed", _sb_on if m else _sb_off)
		tgl_music.add_theme_stylebox_override("hover", _sb_on if m else _sb_off)
		tgl_music.add_theme_stylebox_override("focus", _sb_on if m else _sb_off)
	if tgl_sfx:
		tgl_sfx.text = "开" if s else "关"
		tgl_sfx.add_theme_stylebox_override("normal", _sb_on if s else _sb_off)
		tgl_sfx.add_theme_stylebox_override("pressed", _sb_on if s else _sb_off)
		tgl_sfx.add_theme_stylebox_override("hover", _sb_on if s else _sb_off)
		tgl_sfx.add_theme_stylebox_override("focus", _sb_on if s else _sb_off)


func _on_music_toggled() -> void:
	AudioManager.set_music_enabled(not AudioManager.music_enabled)
	SaveManager.save_audio(AudioManager.music_enabled, AudioManager.sfx_enabled)
	_refresh()


func _on_sfx_toggled() -> void:
	AudioManager.set_sfx_enabled(not AudioManager.sfx_enabled)
	SaveManager.save_audio(AudioManager.music_enabled, AudioManager.sfx_enabled)
	_refresh()


func _close() -> void:
	visible = false


## “返回主页”按钮：先在游戏内关闭弹窗，再向外部（GameController）发出返回信号
func _on_home_pressed() -> void:
	AudioManager.play_sfx("button")
	visible = false
	home_requested.emit()


## 游戏内显示“返回主页”按钮；主场景默认隐藏
func set_home_visible(show: bool) -> void:
	if btn_home:
		btn_home.visible = show


## 供外部（main/game controller）调用打开弹窗
func open() -> void:
	visible = true
	_refresh()
