extends RefCounted
## Convert a shallow closed liner into a hollow interior on detached shoes.
## The outer shoe, source UVs and material slots are retained.
static func open_interior(bucket:Dictionary,collar)->int:
	var changed:=0
	for surface in bucket.surfaces:
		changed+=_recess(surface.arrays,collar)
	return changed

static func _recess(arrays:Array,collar)->int:
	var vertices:PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
	var indices:PackedInt32Array=arrays[Mesh.ARRAY_INDEX]
	if indices.size()<48:return 0
	var faces:=PackedVector3Array()
	for index in indices:faces.append(vertices[index])
	var mesh:=TriangleMesh.new()
	if not mesh.create_from_faces(faces):return 0
	var box:AABB=collar.bounds
	var centre:Vector3=collar.center
	var eye:=centre+Vector3.UP*maxf(box.size.x*.65,box.end.y-centre.y+.01)
	var start:=mesh.intersect_ray(eye,Vector3.DOWN)
	if start.is_empty():return 0
	var cap:Vector3=start.position
	var depth:=centre.y-cap.y
	if depth<box.size.y*.018 or depth>box.size.y*.38 or absf(start.normal.y)<.55:return 0
	var radius:=0.
	for v:Vector3 in collar.rim:radius=maxf(radius,Vector2(v.x-centre.x,v.z-centre.z).length())
	var weld:={};var ids:=PackedInt32Array()
	for v in vertices:
		var key:=v.snappedf(.00001)
		if not weld.has(key):weld[key]=weld.size()
		ids.append(weld[key])
	var edges:={};var face_edges:=[]
	for face in indices.size()/3:
		var border:Array[Vector2i]=[]
		for j in 3:
			var a:=ids[indices[face*3+j]];var b:=ids[indices[face*3+(j+1)%3]]
			var edge:=Vector2i(mini(a,b),maxi(a,b))
			border.append(edge)
			if not edges.has(edge):edges[edge]=[]
			edges[edge].append(face)
		face_edges.append(border)
	var visited:={};var lining:={}
	var queue:Array[int]=[int(start.face_index)]
	while not queue.is_empty():
		var face:int=queue.pop_back()
		if visited.has(face):continue
		visited[face]=true
		var a:=faces[3*face];var b:=faces[3*face+1];var c:=faces[3*face+2]
		var mid:=(a+b+c)/3.
		if mid.y<cap.y-box.size.y*.04 or Vector2(mid.x-centre.x,mid.z-centre.z).length()>radius*1.19:continue
		if (c-a).cross(b-a).dot(eye-mid)<=0.:continue
		var ray:=eye.direction_to(mid)
		# An exterior panel has no further wall behind it. Retain that panel.
		if mesh.intersect_ray(mid+ray*.001,ray).is_empty():continue
		lining[face]=true
		for edge in face_edges[face]:
			for neighbour:int in edges[edge]:
				if not visited.has(neighbour):queue.append(neighbour)
	if lining.size()<5:return 0
	var fixed:={};var interior:={}
	for face in lining:
		for edge:Vector2i in face_edges[face]:
			interior[edge.x]=true;interior[edge.y]=true
			if edges[edge].size()!=2 or not lining.has(edges[edge][0]) or not lining.has(edges[edge][1]):
				fixed[edge.x]=true;fixed[edge.y]=true
	if fixed.size()<6:return 0
	var boundary_angles:=PackedFloat32Array()
	for i in vertices.size():
		if not fixed.has(ids[i]):continue
		var r:=Vector2(vertices[i].x-centre.x,vertices[i].z-centre.z)
		if r.length()<radius*.38:return 0
		boundary_angles.append(r.angle())
	boundary_angles.sort()
	var last:=boundary_angles[-1]-TAU
	for angle in boundary_angles:
		if angle-last>PI*.48:return 0
		last=angle
	# Reuse the actual outer shell's curvature for the lining. Stretching a
	# handful of cap triangles to the sole would cut diagonally through the foot.
	var panel:={};queue.assign([int(start.face_index)])
	while not queue.is_empty():
		var face:int=queue.pop_back()
		if panel.has(face):continue
		panel[face]=true
		for edge in face_edges[face]:
			for j:int in edges[edge]:
				if not panel.has(j):queue.append(j)
	var exterior:=PackedInt32Array();var inside:=PackedInt32Array()
	var wall_normals:={}
	for face in indices.size()/3:
		if lining.has(face):continue
		var a:=indices[face*3];var b:=indices[face*3+1];var c:=indices[face*3+2]
		exterior.append(a);exterior.append(b);exterior.append(c)
		if not panel.has(face):continue
		inside.append(a);inside.append(c);inside.append(b)
		var normal:=(vertices[c]-vertices[a]).cross(vertices[b]-vertices[a])
		for vertex in [a,b,c]:
			wall_normals[ids[vertex]]=wall_normals.get(ids[vertex],Vector3.ZERO)+normal
	var duplicates:={};var sources:=PackedInt32Array()
	for source in inside:
		if not duplicates.has(source):
			duplicates[source]=vertices.size()+sources.size();sources.append(source)
		exterior.append(duplicates[source])
	var normals:PackedVector3Array=arrays[Mesh.ARRAY_NORMAL]
	for source in sources:
		var normal:Vector3=wall_normals[ids[source]].normalized()
		var inset:=0. if fixed.has(ids[source]) else minf(.001,box.size.x*.005)
		vertices.append(vertices[source]-normal*inset);normals.append(-normal)
	for channel in [Mesh.ARRAY_TEX_UV,Mesh.ARRAY_TEX_UV2,Mesh.ARRAY_COLOR]:
		var attribute=arrays[channel]
		if attribute==null or attribute.is_empty():continue
		for source in sources:attribute.append(attribute[source])
		arrays[channel]=attribute
	arrays[Mesh.ARRAY_VERTEX]=vertices;arrays[Mesh.ARRAY_NORMAL]=normals;arrays[Mesh.ARRAY_INDEX]=exterior
	return lining.size()
