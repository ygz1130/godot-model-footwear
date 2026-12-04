extends RefCounted
## A metre-scale fitting last. All footwear and skin surfaces are generated here.
const SEGMENTS := 24


static func skeleton() -> Skeleton3D:
	var rig := Skeleton3D.new()
	for side in [1, -1]:
		var suffix := "L" if side == 1 else "R"
		var offsets := [Vector3(0.125 * side, 0.83, 0), Vector3(0, -0.34, 0.024),
				Vector3(0, -0.31, -0.024), Vector3(0, -0.04, 0.14)]
		var parent := -1
		for limb in ["thigh", "shin", "foot", "toe"]:
			var index := rig.get_bone_count()
			rig.add_bone(limb + suffix)
			rig.set_bone_parent(index, parent)
			rig.set_bone_rest(index, Transform3D(Basis.IDENTITY, offsets[index % 4]))
			parent = index
	rig.reset_bone_poses()
	return rig


static func surface(rig: Skeleton3D, side: int, item: String) -> MeshInstance3D:
	# Each ring gives centre height, centre depth, half-width and cross-section radius.
	var rings: Array[Vector4] = []
	if item == "skin":
		rings.append_array([Vector4(.84, 0, .054, .061), Vector4(.78, 0, .068, .070),
				Vector4(.66, .008, .061, .064), Vector4(.56, .016, .052, .052)])
	if item != "shoe":
		rings.append_array([Vector4(.49, .022, .047, .050), Vector4(.45, .018, .049, .051),
				Vector4(.39, .007, .051, .052), Vector4(.31, -.001, .043, .047),
				Vector4(.24, 0, .033, .039)])
	rings.append_array([Vector4(.193, 0, .033, .041), Vector4(.166, .003, .035, .047),
			Vector4(.142, .014, .039, .046), Vector4(.129, .039, .043, .039),
			Vector4(.123, .071, .047, .029), Vector4(.118, .106, .048, .025),
			Vector4(.114, .138, .042, .021), Vector4(.112, .160, .031, .016),
			Vector4(.112, .172, .012, .008), Vector4(.112, .174, .002, .002)])
	var thickness := 0.009 if item == "shoe" else (0.0035 if item == "sock" else 0.0)
	var suffix := "L" if side == 1 else "R"
	var thigh := rig.find_bone("thigh" + suffix)
	var shin := rig.find_bone("shin" + suffix)
	var foot := rig.find_bone("foot" + suffix)
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for ring in rings.size():
		var section := rings[ring]
		var before := rings[maxi(0, ring - 1)]
		var after := rings[mini(rings.size() - 1, ring + 1)]
		var tangent := Vector3(0, after.x - before.x, after.y - before.y).normalized()
		var radial_axis := tangent.cross(Vector3.RIGHT)
		for segment in SEGMENTS:
			var angle := TAU * segment / SEGMENTS
			var center := Vector3(.125 * side, section.x, section.y)
			var point := center + Vector3.RIGHT * cos(angle) * (section.z + thickness)
			point += radial_axis * sin(angle) * (section.w + thickness)
			# Extend the closed toe along the foot as well as across it.
			point.z += thickness * smoothstep(.12, .17, section.y)
			var shin_weight := smoothstep(.18, .26, section.x)
			var thigh_weight := smoothstep(.45, .53, section.x)
			tool.set_bones(PackedInt32Array([foot, shin, thigh, 0]))
			tool.set_weights(PackedFloat32Array([1.0 - shin_weight, shin_weight - thigh_weight, thigh_weight, 0]))
			tool.set_uv(Vector2(float(segment) / SEGMENTS, point.y))
			tool.set_uv2(Vector2(point.x - center.x, point.z))
			tool.add_vertex(point)
		if ring > 0:
			for segment in SEGMENTS:
				var a := (ring - 1) * SEGMENTS + segment
				var b := (ring - 1) * SEGMENTS + (segment + 1) % SEGMENTS
				for i in [a, a + SEGMENTS, b, b, a + SEGMENTS, b + SEGMENTS]:
					tool.add_index(i)
	var end := (rings.size() - 1) * SEGMENTS
	for segment in range(1, SEGMENTS - 1):
		for index in [end, end + segment + 1, end + segment]:
			tool.add_index(index)
	tool.generate_normals()
	var mesh := tool.commit()
	if item == "skin":
		var material := StandardMaterial3D.new()
		material.albedo_color = Color("#c4a88d")
		material.roughness = .88
		mesh.surface_set_material(0, material)
	else:
		var fabric := ShaderMaterial.new()
		fabric.shader = preload("res://demo/footwear.gdshader")
		fabric.set_shader_parameter("shoe", item == "shoe")
		mesh.surface_set_material(0, fabric)
	var node := MeshInstance3D.new()
	node.name = item + suffix
	node.mesh = mesh
	rig.add_child(node)
	node.skeleton = node.get_path_to(rig)
	node.skin = rig.create_skin_from_rest_transforms()
	return node
