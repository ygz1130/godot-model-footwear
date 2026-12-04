extends RefCounted
## Triangle picking adapter for native Godot triangle meshes, skin and blend shapes.
var app_ref: WeakRef
var parts: Array[Dictionary] = []
var occluders: Array[Dictionary] = []
var cache: Dictionary = {}


func register(node: MeshInstance3D, item := "") -> void:
	for surface in node.mesh.get_surface_count():
		var part := {"node": node, "surface": surface, "control": item}
		if item.is_empty():
			occluders.append(part)
		else:
			parts.append(part)
	invalidate()


func invalidate() -> void:
	cache.clear()


func _surface_visible(part: Dictionary) -> bool:
	return part.node.is_visible_in_tree()


func posed(part: Dictionary, need_tree := true, rest_pose := false, keep_morphs := false) -> Dictionary:
	var node: MeshInstance3D = part.node
	var key := str(node.get_instance_id()) + "/" + str(part.surface)
	var result: Dictionary = {} if rest_pose else cache.get(key, {})
	if result.is_empty():
		var arrays := node.mesh.surface_get_arrays(part.surface)
		var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX].duplicate()
		if (not rest_pose or keep_morphs) and node.mesh is ArrayMesh:
			var shapes := node.mesh.surface_get_blend_shape_arrays(part.surface)
			for index in shapes.size():
				var amount := node.get_blend_shape_value(index)
				if is_zero_approx(amount):
					continue
				var target: PackedVector3Array = shapes[index][Mesh.ARRAY_VERTEX]
				var relative: bool = node.mesh.blend_shape_mode == Mesh.BLEND_SHAPE_MODE_RELATIVE
				for i in points.size():
					var delta := target[i] if relative else target[i] - Vector3(arrays[Mesh.ARRAY_VERTEX][i])
					points[i] += delta * amount
		var matrices: Array[Transform3D] = []
		var skeleton := node.get_node_or_null(node.skeleton) as Skeleton3D
		if skeleton and node.skin and arrays[Mesh.ARRAY_BONES] != null:
			for bind in node.skin.get_bind_count():
				var bone := node.skin.get_bind_bone(bind)
				if bone < 0:
					bone = skeleton.find_bone(node.skin.get_bind_name(bind))
				var pose := skeleton.get_bone_global_rest(bone) if rest_pose else skeleton.get_bone_global_pose(bone)
				matrices.append(skeleton.global_transform * pose * node.skin.get_bind_pose(bind))
		var indices := PackedInt32Array()
		if arrays[Mesh.ARRAY_INDEX] != null:
			indices = arrays[Mesh.ARRAY_INDEX]
		var bones = arrays[Mesh.ARRAY_BONES]
		var weights = arrays[Mesh.ARRAY_WEIGHTS]
		var slots := int(weights.size() / points.size()) if not matrices.is_empty() else 0
		for i in points.size():
			var total := 0.0
			var position := Vector3.ZERO
			for slot in slots:
				var at := i * slots + slot
				if weights[at] > 0:
					position += (matrices[bones[at]] * points[i]) * weights[at]
					total += weights[at]
			points[i] = position / total if total > 0.0 else node.global_transform * points[i]
		result = {"vertices": points, "indices": indices, "arrays": arrays}
		if not rest_pose:
			cache[key] = result
	if need_tree and not result.has("tree"):
		var triangles := PackedVector3Array()
		if result.indices.is_empty():
			triangles = result.vertices
		else:
			for index in result.indices:
				triangles.append(result.vertices[index])
		var tree := TriangleMesh.new()
		tree.create_from_faces(triangles)
		result.tree = tree
	return result


func _hit(part: Dictionary, origin: Vector3, direction: Vector3, owners := PackedByteArray(), wanted_side := 0) -> Dictionary:
	var tree: TriangleMesh = posed(part).tree
	var start := origin
	for attempt in 32:
		var hit := tree.intersect_ray(start, direction)
		if hit.is_empty():
			return {}
		if wanted_side == 0 or (owners[hit.face_index] != 0) == (wanted_side == 1):
			hit.merge({"part": part, "control": part.control, "distance": origin.distance_to(hit.position)})
			return hit
		start = hit.position + direction * 0.00001
	return {}
