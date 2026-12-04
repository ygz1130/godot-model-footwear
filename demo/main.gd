extends Node3D

const Runtime = preload("res://addons/model_footwear/footwear_props.gd")
const Picker = preload("res://addons/model_footwear/native_picker.gd")
const Mannequin = preload("res://demo/mannequin.gd")
const SamplePolicy = preload("res://demo/sample_policy.gd")

var active_model := {"id": "last", "wardrobe_items": {"shoe": {"label": "鞋"}, "sock": {"label": "袜"}}}
var wardrobe_state := {"shoe": true, "sock": true}
var garment_picker := Picker.new()
var footwear := Runtime.new()
var camera := Camera3D.new()
var status := Label.new()
var pointer := -1


func _ready() -> void:
	var rig := Mannequin.skeleton()
	add_child(rig)
	add_child(footwear)
	footwear.split.bind(footwear, self, SamplePolicy)
	Runtime.loaded = true
	Runtime.enabled = true
	Runtime.hand_enabled = true
	garment_picker.app_ref = weakref(self)
	for side in [1, -1]:
		var suffix := "L" if side == 1 else "R"
		for limb in ["thigh", "shin", "foot"]:
			var id: String = limb + suffix
			footwear._bind_joint(id, rig, rig.find_bone(id))
		for item in ["skin", "sock", "shoe"]:
			var node := Mannequin.surface(rig, side, item)
			garment_picker.register(node, "" if item == "skin" else item)
	footwear.queue_warmup()
	build_stage()
	build_controls()


func build_stage() -> void:
	var floor_body := StaticBody3D.new()
	floor_body.collision_layer = Runtime.PROP_LAYER
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	floor_body.add_child(shape)
	add_child(floor_body)
	var floor_surface := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(16, 16)
	floor_surface.mesh = plane
	var floor_material := StandardMaterial3D.new()
	floor_material.albedo_color = Color("#586570")
	floor_surface.material_override = floor_material
	add_child(floor_surface)

	var lighting := WorldEnvironment.new()
	lighting.environment = Environment.new()
	lighting.environment.background_mode = Environment.BG_COLOR
	lighting.environment.background_color = Color("#33434c")
	lighting.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	lighting.environment.ambient_light_color = Color("#ecf4ff")
	lighting.environment.ambient_light_energy = .54
	add_child(lighting)
	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-55, -30, 0)
	key.light_energy = .92
	key.shadow_enabled = true
	add_child(key)
	add_child(camera)
	camera.position = Vector3(.63, .62, 1.42)
	camera.look_at(Vector3(.0, .39, .06))
	camera.fov = 37
	camera.current = true


func build_controls() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var controls := VBoxContainer.new()
	controls.position = Vector2(20, 16)
	layer.add_child(controls)
	var help := Label.new()
	help.text = "抓住鞋袜拖动，松手暂停。\n拖回原脚可穿回。"
	controls.add_child(help)
	for side in [1, -1]:
		var row := HBoxContainer.new()
		controls.add_child(row)
		for item in ["shoe", "sock"]:
			var button := Button.new()
			button.text = ("左" if side == 1 else "右") + ("鞋" if item == "shoe" else "袜")
			button.tooltip_text = "切换这一侧的穿着状态"
			button.pressed.connect(toggle.bind(item, side))
			row.add_child(button)
	var reset := Button.new()
	reset.text = "重新穿好"
	reset.pressed.connect(reset_outfit)
	controls.add_child(reset)
	controls.add_child(status)


func toggle(item: String, side: int) -> void:
	status.text = ""
	footwear.split.change(item, side, not footwear.split.wearing(item, side))


func show_shoe_first() -> void:
	status.text = Runtime.SHOE_FIRST


func set_clothing_visible(item: String, visible: bool) -> bool:
	wardrobe_state[item] = visible
	for part in garment_picker.parts:
		if part.control == item:
			part.node.visible = visible
	garment_picker.invalidate()
	return true


func reset_outfit() -> void:
	footwear.dispose()
	for item in wardrobe_state:
		set_clothing_visible(item, true)
	footwear.queue_warmup()
	status.text = ""
	pointer = -1


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		handle_press(event.position, 0, true)
	elif event is InputEventScreenTouch and event.pressed:
		handle_press(event.position, event.index + 1, true)
	if pointer >= 0:
		get_viewport().set_input_as_handled()


func _input(event: InputEvent) -> void:
	if pointer < 0:
		return
	if event is InputEventMouseButton and pointer == 0 and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		handle_press(event.position, 0, false)
	elif event is InputEventScreenTouch and pointer == event.index + 1 and not event.pressed:
		handle_press(event.position, pointer, false)
	elif (event is InputEventMouseMotion and pointer == 0) or (event is InputEventScreenDrag and pointer == event.index + 1):
		footwear.hand.move(event.position)
	else:
		return
	get_viewport().set_input_as_handled()


func handle_press(position_on_screen: Vector2, id: int, pressed: bool) -> void:
	if pressed and pointer == -1:
		garment_picker.invalidate()
		if footwear.hand.begin(camera, position_on_screen, id, [footwear]):
			pointer = id
	elif not pressed and pointer == id:
		footwear.hand.finish(position_on_screen)
		pointer = -1


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and pointer >= 0:
		footwear.hand.cancel()
		pointer = -1


func _exit_tree() -> void:
	footwear.dispose()
