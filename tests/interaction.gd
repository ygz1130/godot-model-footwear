extends SceneTree

const Scene = preload("res://demo/main.tscn")
const Runtime = preload("res://addons/model_footwear/footwear_props.gd")
const FootwearMesh = preload("res://addons/model_footwear/footwear_mesh.gd")
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		printerr("FAIL ", message)


func check_toe_box_clearance() -> void:
	# A thin fitted toe box puts the instep and sole in the same height band.
	var surfaces := []
	var original := []
	for upper in [true, false]:
		var height := 0.018 if upper else 0.0
		var points := PackedVector3Array([Vector3(-.04,height,0),Vector3(.04,height,0),Vector3(0,height,.16)])
		var indices := PackedInt32Array([0,1,2] if upper else [0,2,1])
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = points
		arrays[Mesh.ARRAY_INDEX] = indices
		arrays[Mesh.ARRAY_NORMAL] = FootwearMesh._normals(points,indices)
		surfaces.append({"arrays": arrays})
		original.append(points.duplicate())
	var bucket := {"bounds": AABB(Vector3(-.04,0,0),Vector3(.08,.12,.16)), "surfaces":surfaces}
	FootwearMesh._sole_clearance(bucket)
	for i in 3:
		check(surfaces[0].arrays[Mesh.ARRAY_VERTEX][i].is_equal_approx(original[0][i]), "upper toe box retains fitted surface")
		check(surfaces[1].arrays[Mesh.ARRAY_VERTEX][i].y < original[1][i].y, "sole still clears skin")


func run() -> void:
	check_toe_box_clearance()
	var app = Scene.instantiate()
	root.add_child(app)
	await physics_frame
	var fx = app.footwear
	check(fx.bindings.size() == 6, "six lower-limb joints")
	check(not fx.split.change("sock", 1, false), "shoe covers its sock")
	var shoe_point: Vector2 = app.camera.unproject_position(Vector3(.125, .145, .13))
	app.handle_press(shoe_point, 0, true)
	check(app.pointer == 0 and fx.hand.contact.get("control") == "shoe" and fx.hand.contact.get("side") == 1, "left shoe picked on its visible surface")
	fx.hand.move(shoe_point + Vector2(16, 20))
	for i in 8:
		await physics_frame
	app.handle_press(shoe_point + Vector2(16, 20), 0, false)
	if fx.pending.is_empty():
		check(false, "hand creates partial removal")
	else:
		var row: Dictionary = fx.pending[0]
		for i in 25:
			await physics_frame
		var parked := float(row.age)
		for i in 20:
			await physics_frame
		check(row.parked and parked > 0 and parked < .8 and absf(row.age - parked) < .001, "shoe stays at partial progress")
		check(fx.split.wearing("shoe", -1), "opposite shoe still worn")
	app.reset_outfit()
	for side in [1, -1]:
		for item in ["shoe", "sock"]:
			check(fx.split.change(item, side, false), "remove %s %s" % [side, item])
			if item == "sock" and not fx.pending.is_empty():
				var row: Dictionary = fx.pending.back()
				for amount in [0.4, 5.5, 16.0, 3.2, 3.2, 1.0, 0.0]:
					Runtime._set_sock_roll(row, amount)
					for step in row.visual.mesh.get_blend_shape_count():
						var expected := maxf(0.0, 1.0 - absf(amount - (step + 1)))
						check(is_equal_approx(row.visual.get_blend_shape_value(step), expected), "sock roll weight")
			for i in 150:
				await physics_frame
			check(fx.pending.is_empty(), "foot releases %s %s" % [side, item])
			var found := false
			for prop in fx.items.get(item, []):
				if prop.get_meta("wear_side") == side:
					found = not prop.freeze and prop.global_position.is_finite() and prop.global_position.y > -.1
			check(found, "independent rigid body above floor %s %s" % [side, item])
	for item in ["sock", "shoe"]:
		for side in [1, -1]:
			check(fx.split.change(item, side, true), "refit %s %s" % [side, item])
	check(fx.items.is_empty() and fx.split.states.is_empty(), "refitting removes loose duplicates")
	# Let deferred precomputation finish before tearing down the SceneTree.
	for i in 360:
		if not fx.split.warming:
			break
		await process_frame
	check(not fx.split.warming and fx.split.prepared.has("shoe"), "shoe cache rebuilt after refit")
	app.queue_free()
	await process_frame
	if failures.is_empty():
		print("FOOTWEAR_INTERACTION_OK")
	quit(0 if failures.is_empty() else 1)
