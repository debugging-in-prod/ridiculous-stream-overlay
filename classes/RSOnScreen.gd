# Shared builders for on-screen elements made in code (alerts, banners, ...).
#
# Click-through rule: everything made here must stay click-through on the
# overlay. RSMousePass and RSMouseTracker treat Controls in the "UI" group as
# interactive (their rects become input regions / disable passthrough), so
# nothing built here joins that group, and every Control gets
# MOUSE_FILTER_IGNORE so it never swallows mouse input either.
#
# Overlay gate rule: nothing built here may appear before the config window is
# first closed. Gate the event that triggers a one-shot element with
# RS.overlay_gate(kind), and draw state widgets only while RS.overlay_active
# (redraw on RS.overlay_activated). See the OVERLAY GATE notes in RSMain.gd.
class_name RSOnScreen


## A bare CanvasLayer named layer_name on layer layer_num. Not added to the tree
## and not in the "UI" group (see the click-through rule above).
static func make_layer(layer_num: int, layer_name: String) -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.name = layer_name
	layer.layer = layer_num
	return layer


## A Label with an outlined font that ignores the mouse and is not in the "UI"
## group. Position/anchors are left to the caller.
static func make_outlined_label(
		label_name: String,
		text: String,
		font_size: int,
		font_color: Color,
		outline_color: Color,
		outline_size: int,
		h_align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_CENTER,
		overrun: TextServer.OverrunBehavior = TextServer.OVERRUN_NO_TRIMMING) -> Label:
	var lb := Label.new()
	lb.name = label_name
	lb.text = text
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lb.horizontal_alignment = h_align
	lb.text_overrun_behavior = overrun
	lb.add_theme_font_size_override("font_size", font_size)
	lb.add_theme_color_override("font_color", font_color)
	lb.add_theme_color_override("font_outline_color", outline_color)
	lb.add_theme_constant_override("outline_size", outline_size)
	return lb


## Fades target's modulate alpha 0 -> 1 over fade_in, holds for hold, fades
## 1 -> 0 over fade_out, then queue_frees free_node (or hides target when
## free_node is null). The tween is bound to free_node when given (else to
## target), so freeing that node early also stops the tween. Call after the
## nodes are in the tree.
static func fade_in_hold_out(target: CanvasItem, fade_in: float, hold: float, fade_out: float, free_node: Node = null) -> Tween:
	target.modulate.a = 0.0
	var bind_to: Node = free_node if free_node != null else target
	var tw := bind_to.create_tween()
	tw.tween_property(target, "modulate:a", 1.0, fade_in)
	tw.tween_interval(hold)
	tw.tween_property(target, "modulate:a", 0.0, fade_out)
	if free_node != null:
		tw.tween_callback(free_node.queue_free)
	else:
		tw.tween_callback(target.hide)
	return tw
