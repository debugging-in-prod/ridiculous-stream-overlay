@tool
extends TextureRect
class_name TextureRectLoad

@export var url: String
@warning_ignore("unused_private_class_variable")
@export_tool_button("Reload url image") var _tool_btn_reload = load_from_url

@onready var _client: HTTPRequest = $TextureHTTPRequest


func _ready() -> void:
	%pnl_loading_simple.hide()


func load_from_url() -> void:
	if url.is_empty():
		texture = null
		return
	
	var file_type = url.get_extension()
	if not file_type in ["png", "jpeg", "jpg", "bmp", "webp", "svg"]:
		return
	
	%pnl_loading_simple.show()
	var tex_image: Image = Image.new()
	var img_buffer: PackedByteArray = PackedByteArray()
	
	_client.cancel_request()
	if _client.request(url) == OK:
		var response: Array = await _client.request_completed
		img_buffer = response[3]
	
	if !img_buffer.is_empty():
		match file_type:
			"png": tex_image.load_png_from_buffer(img_buffer)
			"jpeg", "jpg": tex_image.load_jpg_from_buffer(img_buffer)
			"bmp": tex_image.load_bmp_from_buffer(img_buffer)
			"webp": tex_image.load_webp_from_buffer(img_buffer)
			"svg": tex_image.load_svg_from_buffer(img_buffer)
	
	if !tex_image.is_empty():
		texture = ImageTexture.create_from_image(tex_image)
	
	%pnl_loading_simple.hide()


func _on_btn_reload_mouse_entered() -> void:
	if Engine.is_editor_hint(): return
	%reload_ico.show()

func _on_btn_reload_mouse_exited() -> void:
	if Engine.is_editor_hint(): return
	%reload_ico.hide()
