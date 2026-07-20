## 统一持久化模块
## 用 FileAccess + JSON 将关卡进度写入 user://save.json
extends RefCounted
class_name SaveManager

const SAVE_PATH := "user://save.json"


## 读取整个存档字典（文件不存在/损坏时返回空字典）
static func _read() -> Dictionary:
	if not FileAccess.file_exists(SAVE_PATH):
		return {}
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return {}
	var txt := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(txt)
	if parsed is Dictionary:
		return parsed
	return {}


## 写回整个存档字典
static func _write(data: Dictionary) -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f == null:
		push_error("SaveManager: 无法写入存档 %s" % SAVE_PATH)
		return
	f.store_string(JSON.stringify(data))
	f.close()


## 保存关卡进度（已到达的最高/当前关卡）
static func save_level(level: int) -> void:
	var d := _read()
	d["level"] = level
	_write(d)


## 读取关卡进度，缺省返回 1
static func load_level() -> int:
	var d := _read()
	if d.has("level"):
		return int(d["level"])
	return 1


## 重置进度到第 1 关（保留 stamina 等其它字段）
static func reset_progress() -> void:
	var d := _read()
	d["level"] = 1
	_write(d)


## 保存音频开关（音乐 / 音效），缺省均为开启
static func save_audio(music_on: bool, sfx_on: bool) -> void:
	var d := _read()
	d["music_on"] = music_on
	d["sfx_on"] = sfx_on
	_write(d)


## 读取音频开关，缺省均为开启（true）
static func load_audio() -> Dictionary:
	var d := _read()
	return {
		"music": bool(d.get("music_on", true)),
		"sfx": bool(d.get("sfx_on", true)),
	}
