extends RefCounted
## Build a detached mesh only for the requested visible wardrobe surfaces.
## Vertices are sampled from the current skinned pose; textures stay shared.
const ShoeCollar=preload("res://addons/model_footwear/footwear_collar.gd")
const SockEnvelope=preload("res://addons/model_footwear/footwear_sock.gd")
const ROLL_STEPS := 17
const SECTIONS := 12
const SOCK_WORDS := ["sock","stocking","hosiery","ニーソ","ハイソ","ソックス","足袋","靴下","袜","襪"]
const SHOE_WORDS := ["shoe","boot","sandal","loafer","sneaker","zori","geta","tabi shoe","靴","鞋","履","サンダル","ブーツ","シューズ","下駄","草履"]
const ONE_PIECE := ["pantyhose","tights","连裤袜","連褲襪","パンスト","タイツ"]

static func kind(item:String,info:Dictionary)->String:
	var text:=(item+" "+str(info.get("label",""))+" "+str(info.get("source_label",""))).to_lower()
	for word in ["shoelace","lace only","鞋带","鞋帶","鞋扣","鞋饰","袜带","吊袜带","garter","sock color","shoe color"]:
		if word in text:return ""
	for word in ONE_PIECE:
		if word in text:return "tights"
	for word in SOCK_WORDS:
		if word in text:return "sock"
	for word in SHOE_WORDS:
		if word in text:return "shoe"
	return ""

static func _material(material:Material)->Material:
	if not material:return null
	if not material is ShaderMaterial and not material.next_pass:return material
	var copy:=material.duplicate(false) as Material
	if copy is ShaderMaterial and copy.shader:
		for parameter in copy.shader.get_shader_uniform_list():
			if parameter.name=="p3_full_normals":copy.set_shader_parameter("p3_full_normals",false)
			if parameter.name=="p3_surface_visible":copy.set_shader_parameter("p3_surface_visible",true)
	if material.next_pass:copy.next_pass=_material(material.next_pass)
	return copy

static func visible_material(material:Material)->Material:
	if not material:return null
	var copy:=material.duplicate(false) as Material
	if copy is ShaderMaterial and copy.shader:
		for uniform in copy.shader.get_shader_uniform_list():
			if uniform.name=="p3_surface_visible":copy.set_shader_parameter("p3_surface_visible",true)
	if material.next_pass:copy.next_pass=visible_material(material.next_pass)
	return copy

static func _joint_side(sk:Skeleton3D,i:int,labels:Dictionary)->int:
	var anchors:Dictionary=labels.get(sk,{})
	while i>=0:
		if anchors.has(i):return anchors[i]
		i=sk.get_bone_parent(i)
	return 0

static func _votes(part:Dictionary,arrays:Array,labels:Dictionary,count:int)->PackedFloat32Array:
	var votes:=PackedFloat32Array()
	votes.resize(count)
	var groups:=[]
	var palette:=PackedInt32Array()
	if part.has("attribute"):
		for target in part.attribute.pose.targets:
			palette.append(_joint_side(target.skeleton,target.index,labels))
		groups=part.weight_groups
	elif part.node.skin and arrays[Mesh.ARRAY_BONES]!=null:
		var skin:Skin=part.node.skin
		var sk:Skeleton3D=part.node.get_node_or_null(part.node.skeleton)
		if not sk:return votes
		for j in skin.get_bind_count():
			var i:=skin.get_bind_bone(j)
			if i<0:i=sk.find_bone(skin.get_bind_name(j))
			palette.append(_joint_side(sk,i,labels))
		groups=[{"joints":arrays[Mesh.ARRAY_BONES],"weights":arrays[Mesh.ARRAY_WEIGHTS]}]
	for group in groups:
		var weights=group.weights
		var joints=group.joints
		var slots:=int(weights.size()/count)
		for i in count:
			for j in slots:
				var at:=i*slots+j
				if weights[at]<=0.:continue
				var index:=int(joints[at])
				if index>=0 and index<palette.size():votes[i]+=weights[at]*palette[index]
	return votes

static func _leg_sq(p:Vector3,foot:Transform3D,length:float)->float:
	var leg:Vector3=foot.origin+foot.basis.y*clampf((p-foot.origin).dot(foot.basis.y),0.,length)
	return leg.distance_squared_to(p)

static func _weight_orientation(world:PackedVector3Array,votes:PackedFloat32Array,feet:Dictionary,lengths:Dictionary)->int:
	var direct:=0.;var reverse:=0.
	for i in range(0,world.size(),maxi(1,int(world.size()/160))):
		if absf(votes[i])<.6:continue
		var side:=1 if votes[i]>0. else -1
		direct+=_leg_sq(world[i],feet[side],lengths[side])
		reverse+=_leg_sq(world[i],feet[-side],lengths[-side])
	return -1 if reverse<direct*.75 else 1

static func _normals(points:PackedVector3Array,tri:PackedInt32Array)->PackedVector3Array:
	var normals:=PackedVector3Array()
	normals.resize(points.size())
	for k in range(0,tri.size(),3):
		var a:=tri[k];var b:=tri[k+1];var c:=tri[k+2]
		var face:=(points[c]-points[a]).cross(points[b]-points[a])
		normals[a]+=face;normals[b]+=face;normals[c]+=face
	for i in normals.size():normals[i]=normals[i].normalized()
	return normals

static func _section_index(value:float,low:float,high:float)->int:
	return clampi(roundi((value-low)/maxf(.0001,high-low)*(SECTIONS-1)),0,SECTIONS-1)

static func _profile(bucket:Dictionary,toe_world:Vector3,joined_shin:=0.)->SockEnvelope:
	var b:AABB=bucket.bounds
	var ankle:=clampf(0.,b.position.y+b.size.y*.07,b.end.y)
	var shaft:=[]
	shaft.resize(SECTIONS)
	for surf in bucket.surfaces:
		for p:Vector3 in surf.arrays[Mesh.ARRAY_VERTEX]:
			if p.y<ankle:continue
			var i:=_section_index(p.y,ankle,b.end.y)
			shaft[i]=AABB(p,Vector3.ZERO) if shaft[i]==null else shaft[i].expand(p)
	var known:=shaft.duplicate()
	for i in SECTIONS:
		if known[i]!=null:continue
		var low:=i-1;var high:=i+1
		while low>=0 and known[low]==null:low-=1
		while high<SECTIONS and known[high]==null:high+=1
		if low>=0 and high<SECTIONS:
			var pos:Vector3=known[low].get_center().lerp(known[high].get_center(),float(i-low)/(high-low))
			shaft[i]=AABB(pos,Vector3.ZERO)
		elif low>=0:shaft[i]=known[low]
		elif high<SECTIONS:shaft[i]=known[high]
		else:shaft[i]=b
	var tube:=SockEnvelope.new()
	tube.fit(b,shaft,ankle)
	if joined_shin>0.:
		tube.joined=true
		tube.shin_length=joined_shin
	tube.fit_foot(bucket.surfaces,bucket.frame.basis.inverse()*toe_world)
	return tube

static func _sole_clearance(bucket:Dictionary):
	var bounds:AABB=bucket.bounds
	var ease:=clampf(bounds.size.x*.015,.0006,.0025)
	var fitted:=bounds
	var clearance_top:=bounds.position.y+bounds.size.z*.62
	# Choose the side of the fabric geometrically. A downward-pointing foot
	# puts the top of its toe box in the same height band as the sole.
	# Weld directions at coincident vertices so UV and material seams agree.
	var outward:Dictionary={}
	for surface in bucket.surfaces:
		var arrays:Array=surface.arrays
		var positions:PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
		var normals:PackedVector3Array=arrays[Mesh.ARRAY_NORMAL]
		for i in positions.size():
			var p:=positions[i]
			if p.y>=clearance_top:continue
			outward[p]=Vector3(outward.get(p,Vector3.ZERO))+normals[i]
	for surface in bucket.surfaces:
		var arrays:Array=surface.arrays
		var pts:PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
		for i in pts.size():
			var p:=pts[i]
			var plantar:=1.-smoothstep(bounds.size.z*.30,bounds.size.z*.62,p.y-bounds.position.y)
			if p.y>=clearance_top or plantar<=0.:continue
			# A continuous offset keeps duplicated UV-seam vertices together.
			var lateral:=clampf(2.*(p.x-bounds.get_center().x)/maxf(.001,bounds.size.x),-1.,1.)
			var offset:=Vector3(lateral*.65,-1.,0.).normalized()
			var normal:=Vector3(outward[p]).normalized()
			var facing:=offset.dot(normal)
			pts[i]+=offset*ease*plantar*smoothstep(0.,.4,facing)
			fitted=fitted.expand(pts[i])
		arrays[Mesh.ARRAY_VERTEX]=pts
		arrays[Mesh.ARRAY_NORMAL]=_normals(pts,arrays[Mesh.ARRAY_INDEX])
	bucket.bounds=fitted

static func _extend_outline(outlines:Array,index:int,points:PackedVector3Array,ceiling:float=INF):
	var plane:=PackedVector2Array()
	if outlines[index]!=null:plane.append_array(outlines[index])
	for p in points:
		if p.y<=ceiling:plane.append(Vector2(p.y,p.z))
	if not plane.is_empty():outlines[index]=Geometry2D.convex_hull(plane)

static func _collision_points(points:PackedVector3Array)->PackedVector3Array:
	# Anterior and rear corners of a bounding box protrude beyond most lasts.
	# Retain actual surface points that support a small convex collision hull.
	var hull:=PackedVector3Array()
	for x in [-1.,0.,1.]:
		for y in [-1.,0.,1.]:
			for z in [-1.,0.,1.]:
				var axis:=Vector3(x,y,z)
				if axis==Vector3.ZERO:continue
				var far:=-INF;var point:=Vector3.ZERO
				for v in points:
					var d:=v.dot(axis)
					if d>far:far=d;point=v
				if not hull.has(point):hull.append(point)
	return hull

static func _fit_ankle(bucket:Dictionary)->Transform3D:
	var b:AABB=bucket.bounds
	# Some source rigs mirror the foot as well as its left/right bone names.
	# The shaft or collar identifies the heel; the longer end of the sole is the toe.
	var tall:=b.size.y>b.size.z*1.2
	var low:=b.position.y+b.size.y*(.24 if tall else .68)
	var high:=b.position.y+b.size.y*(.57 if tall else 1.)
	var collar:=AABB();var found:=false
	for surface in bucket.surfaces:
		for p:Vector3 in surface.arrays[Mesh.ARRAY_VERTEX]:
			if p.y<low or p.y>high:continue
			collar=AABB(p,Vector3.ZERO) if not found else collar.expand(p);found=true
	if not found:return Transform3D.IDENTITY
	var center:=collar.get_center()
	var reversed:=center.z>b.get_center().z+b.size.z*.075
	var offset:=Transform3D(Basis(Vector3.UP,PI) if reversed else Basis.IDENTITY,Vector3(center.x,0.,center.z))
	var inv:=offset.affine_inverse()
	for surface in bucket.surfaces:
		var a:Array=surface.arrays
		var pts:PackedVector3Array=a[Mesh.ARRAY_VERTEX]
		var normals:PackedVector3Array=a[Mesh.ARRAY_NORMAL] if a[Mesh.ARRAY_NORMAL]!=null else PackedVector3Array()
		for i in pts.size():
			pts[i]=inv*pts[i]
			if not normals.is_empty():normals[i]=inv.basis*normals[i]
		a[Mesh.ARRAY_VERTEX]=pts
		if not normals.is_empty():a[Mesh.ARRAY_NORMAL]=normals
	bucket.bounds=inv*b;bucket.frame=bucket.frame*offset
	return offset

static func _tights_legs(bucket:Dictionary,feet:Dictionary,lengths:Dictionary,toes:Dictionary)->Dictionary:
	var legs:={}
	for side in [1,-1]:legs[side]={"frame":feet[side],"samples":PackedVector3Array(),"indices":PackedInt32Array()}
	for surface in bucket.surfaces:
		var mix:=PackedFloat32Array()
		var remap:=PackedInt32Array()
		var waist:=PackedFloat32Array()
		for p:Vector3 in surface.arrays[Mesh.ARRAY_VERTEX]:
			var world:Vector3=bucket.frame*p
			var left:=sqrt(_leg_sq(world,feet[1],lengths[1]))
			var right:=sqrt(_leg_sq(world,feet[-1],lengths[-1]))
			# Blend the joined fabric across the crotch; each stocking below
			# it rolls around its own ankle and toe even in a staggered stance.
			var waist_weight:=_leg_weights(surface.leg_weights,surface.source_ids[mix.size()],true).w
			waist.append(waist_weight)
			var seam:float=minf(lengths[1],lengths[-1])*lerpf(.065,.32,waist_weight)
			var w:=smoothstep(-seam,seam,right-left)
			mix.append(w)
			var side:=1 if w>=.5 else -1
			remap.append(legs[side].samples.size())
			legs[side].samples.append(feet[side].affine_inverse()*world)
		# Only same-leg faces describe the calf cross-section. Including the
		# seam here expands the tube across the gap between the knees.
		var tri:PackedInt32Array=surface.arrays[Mesh.ARRAY_INDEX]
		for i in range(0,tri.size(),3):
			var side:=1 if mix[tri[i]]>=.5 else -1
			if (mix[tri[i+1]]>=.5)!=(side==1) or (mix[tri[i+2]]>=.5)!=(side==1):continue
			for j in 3:legs[side].indices.append(remap[tri[i+j]])
		# Distribute tension over neighbouring waist rings, including the
		# shared seam, without letting it spread into either lower leg.
		# UV islands and hard normals can split one cloth vertex into several
		# render vertices. Share the tension solve, leaving UVs and faces intact.
		var shared:={}
		var weld:=PackedInt32Array()
		for i in mix.size():
			var v:Vector3=surface.arrays[Mesh.ARRAY_VERTEX][i]
			var key:=Vector3i((v*100000.).round())
			if not shared.has(key):shared[key]=i
			weld.append(shared[key])
		for pass_index in 5:
			var sums:=PackedFloat32Array();sums.resize(mix.size())
			var count:=PackedInt32Array();count.resize(mix.size())
			for i in range(0,tri.size(),3):
				for j in 3:
					var k:=weld[tri[i+j]]
					if waist[k]<=0.:continue
					sums[k]+=mix[tri[i+(j+1)%3]]+mix[tri[i+(j+2)%3]]
					count[k]+=2
			for k in mix.size():
				if weld[k]!=k:mix[k]=mix[weld[k]]
				elif count[k]>0:mix[k]=lerpf(mix[k],sums[k]/count[k],waist[k]*.68)
		surface.leg_mix=mix
	for side in [1,-1]:
		var leg:Dictionary=legs[side]
		var points:PackedVector3Array=leg.samples
		if points.is_empty():return {}
		leg.bounds=AABB(points[0],Vector3.ZERO)
		for p in points:leg.bounds=leg.bounds.expand(p)
		var arrays:=[];arrays.resize(Mesh.ARRAY_MAX);arrays[Mesh.ARRAY_VERTEX]=points
		if not leg.indices.is_empty():arrays[Mesh.ARRAY_INDEX]=leg.indices
		leg.surfaces=[{"arrays":arrays}]
		_fit_ankle(leg)
		leg.profile=_profile(leg,toes[side],lengths[side])
		leg.from_root=leg.frame.affine_inverse()*bucket.frame
		leg.to_root=leg.from_root.affine_inverse()
	return legs

# Bind each source triangle once for the lifetime of this model's picker.
# Picking and taking a single garment off must use the very same partition.
static func face_owners(part:Dictionary,geo:Dictionary,feet:Dictionary,labels:Dictionary,lengths:Dictionary)->PackedByteArray:
	if part.has("footwear_faces"):return part.footwear_faces
	var points:PackedVector3Array=geo.vertices
	var idx:PackedInt32Array=geo.indices
	var votes:=_votes(part,geo.arrays,labels,points.size())
	var orientation:=_weight_orientation(points,votes,feet,lengths)
	part.footwear_orientation=orientation
	var owners:=PackedByteArray()
	owners.resize((points.size() if idx.is_empty() else idx.size())/3)
	for face in owners.size():
		var k:=3*face
		var a:=k if idx.is_empty() else idx[k]
		var b:=k+1 if idx.is_empty() else idx[k+1]
		var c:=k+2 if idx.is_empty() else idx[k+2]
		var weight:float=(votes[a]+votes[b]+votes[c])*orientation
		if absf(weight)<.001:
			var pos:=(points[a]+points[b]+points[c])/3.
			weight=1. if _leg_sq(pos,feet[1],lengths[1])<=_leg_sq(pos,feet[-1],lengths[-1]) else -1.
		owners[face]=1 if weight>0. else 0
	part.footwear_faces=owners
	return owners

static func collect(picker,item:String,style:String,feet:Dictionary,labels:Dictionary,lengths:Dictionary,visible_only:=true)->Array:
	var data:=capture(picker,item,style,feet,lengths,visible_only)
	var pieces:=bake(data,picker)
	for piece in pieces:upload(piece,picker)
	return pieces

# Only the main thread touches posed meshes, material uniforms and scene nodes.
static func _leg_binding(sk:Skeleton3D,index:int,chains:Dictionary)->int:
	var chain:Dictionary=chains.get(sk,{})
	if chain.has("thighL") and index>=0 and sk.get_bone_parent(chain.thighL)==index:return 3
	while index>=0:
		for region in 3:
			var name:String=["foot","shin","thigh"][region]
			if chain.get(name+"L",-1)==index or chain.get(name+"R",-1)==index:return region
		index=sk.get_bone_parent(index)
	return -1

# Carry the author's ankle/knee weights across the handoff. Classifying by
# height alone puts the back of a bent ankle on the wrong bone.
static func _stocking_weights(part:Dictionary,geo:Dictionary,chains:Dictionary)->Dictionary:
	var palette:=PackedInt32Array()
	var groups:=[]
	if part.has("attribute"):
		for target in part.attribute.pose.targets:palette.append(_leg_binding(target.skeleton,target.index,chains))
		groups=part.weight_groups
	elif part.node.skin and geo.arrays[Mesh.ARRAY_BONES]!=null:
		var sk:Skeleton3D=part.node.get_node_or_null(part.node.skeleton)
		var skin:Skin=part.node.skin
		if not sk:return {}
		for i in skin.get_bind_count():
			var bone:=skin.get_bind_bone(i)
			if bone<0:bone=sk.find_bone(skin.get_bind_name(i))
			palette.append(_leg_binding(sk,bone,chains))
		groups=[{"joints":geo.arrays[Mesh.ARRAY_BONES],"weights":geo.arrays[Mesh.ARRAY_WEIGHTS]}]
	return {"palette":palette,"groups":groups,"count":geo.vertices.size()}

static func _leg_weights(data:Dictionary,vertex:int,joined:bool)->Vector4:
	var totals:=Vector4.ZERO
	if data.is_empty():return totals
	for group in data.groups:
		var slots:int=group.weights.size()/data.count
		for i in range(vertex*slots,(vertex+1)*slots):
			if group.weights[i]<=0.:continue
			var index:=int(group.joints[i])
			if index<0 or index>=data.palette.size():continue
			var joint:int=data.palette[index]
			if joint>=0 and (joint<3 or joined):totals[joint]+=group.weights[i]
	var sum:=totals.x+totals.y+totals.z+totals.w
	return totals/sum if sum>.00001 else Vector4.ZERO

static func capture(picker,item:String,style:String,feet:Dictionary,lengths:Dictionary,visible_only:=true)->Dictionary:
	var owner=picker.app_ref.get_ref()
	var fx=owner.footwear
	var parts:=[]
	var neutral:={}
	if style in ["tights","sock"]:
		# A joined garment cannot be sectioned in an arbitrary ragdoll pose:
		# an ankle may be closer to the opposite knee than to its own hip.
		# Fit both tubes in the same neutral pose, then skin them to live bones.
		neutral={"feet":{},"lengths":{},"toes":{},"bind":fx.stocking_offsets(Transform3D.IDENTITY,true)}
		for side in [1,-1]:
			var suffix:="L" if side==1 else "R"
			var ankle:Dictionary=fx.bindings["foot"+suffix]
			var knee:Dictionary=fx.bindings["shin"+suffix]
			var sk:Skeleton3D=ankle.sk
			var pos:Vector3=(sk.global_transform*sk.get_bone_global_rest(ankle.i)).origin
			var pivot:Vector3=(knee.sk.global_transform*knee.sk.get_bone_global_rest(knee.i)).origin
			var up:=pos.direction_to(pivot)
			var heading:=Vector3.BACK
			for child in sk.get_bone_children(ankle.i):
				var name:=String(sk.get_bone_name(child)).to_lower()
				if "toe" in name or "つま先" in name or "足先" in name:
					heading=pos.direction_to((sk.global_transform*sk.get_bone_global_rest(child)).origin)
					break
			var z:=heading.slide(up).normalized()
			if z.is_zero_approx():z=Vector3.RIGHT.slide(up).normalized()
			neutral.feet[side]=Transform3D(Basis(up.cross(z),up,z),pos)
			neutral.toes[side]=heading
			neutral.lengths[side]=pos.distance_to(pivot)
	for part in picker.parts:
		if part.control!=item or (visible_only and not picker._surface_visible(part)):continue
		var geo:Dictionary
		if not neutral.is_empty():
			# Preserve active morphs while sampling the neutral skeleton.
			geo=picker.posed(part,false,true,true)
		else:geo=picker.posed(part,false)
		if geo.vertices.is_empty():continue
		var owners:PackedByteArray=PackedByteArray() if style=="tights" else fx.split.ownership(part,picker)
		parts.append({"geo":geo,"owners":owners,"renderer":part.node,"surface":part.surface,
			"leg_weights":_stocking_weights(part,geo,fx.lift.chains) if style!="shoe" else {},
			"material":_material(part.node.get_active_material(part.surface))})
	var label:=(item+" "+str(owner.active_model.wardrobe_items.get(item,{}).get("label",""))).to_lower()
	return {"parts":parts,"style":style,"feet":feet,"lengths":lengths,"label":label,"neutral":neutral,
		"toes":{1:fx._toe_direction(1),-1:fx._toe_direction(-1)}}

static func open_heel(label:String)->bool:
	for word in ["sandal","slipper","geta","zori","凉鞋","拖鞋","草履","下駄","サンダル"]:
		if word in label:return true
	return false

static func bake(data:Dictionary,picker=null)->Array:
	var style:String=data.style
	var feet:Dictionary=data.feet
	var toes:Dictionary=data.toes
	var lengths:Dictionary=data.lengths
	var neutral:Dictionary=data.get("neutral",{})
	var current_feet:=feet
	var live:=Transform3D.IDENTITY
	if not neutral.is_empty():
		live=Transform3D(feet[1].basis,(feet[1].origin+feet[-1].origin)*.5)
		feet=neutral.feet;toes=neutral.toes;lengths=neutral.lengths
	var buckets:={}
	var frames:=feet.duplicate()
	if style=="tights":
		frames[0]=Transform3D(feet[1].basis,(feet[1].origin+feet[-1].origin)*.5)
	for part:Dictionary in data.parts:
		var geo:Dictionary=part.geo
		var world:PackedVector3Array=geo.vertices
		if world.is_empty():continue
		var indices:PackedInt32Array=geo.indices
		var sets:={}
		var owners:PackedByteArray=part.owners
		for k in range(0,world.size() if indices.is_empty() else indices.size(),3):
			var a:=k if indices.is_empty() else indices[k]
			var b:=k+1 if indices.is_empty() else indices[k+1]
			var c:=k+2 if indices.is_empty() else indices[k+2]
			var side:=0 if style=="tights" else (1 if owners[k/3] else -1)
			if not sets.has(side):sets[side]=[]
			sets[side].append(a);sets[side].append(b);sets[side].append(c)
		for side in sets:
			if not buckets.has(side):buckets[side]={"side":side,"frame":frames[side],"surfaces":[]}
			var local:Transform3D=frames[side].affine_inverse()
			var vertices:=PackedVector3Array()
			var remap:={}
			var ids:=PackedInt32Array()
			var tri:=PackedInt32Array()
			for source_index:int in sets[side]:
				if not remap.has(source_index):
					remap[source_index]=vertices.size()
					var v:=local*world[source_index]
					if not v.is_finite():return []
					vertices.append(v);ids.append(source_index)
				tri.append(remap[source_index])
			var bounds:=AABB(vertices[0],Vector3.ZERO)
			for v in vertices:bounds=bounds.expand(v)
			var bucket:Dictionary=buckets[side]
			bucket.bounds=bucket.bounds.merge(bounds) if bucket.has("bounds") else bounds
			var arrays:=[]
			arrays.resize(Mesh.ARRAY_MAX)
			arrays[Mesh.ARRAY_VERTEX]=vertices;arrays[Mesh.ARRAY_INDEX]=tri
			arrays[Mesh.ARRAY_NORMAL]=_normals(vertices,tri)
			for channel in [Mesh.ARRAY_TEX_UV,Mesh.ARRAY_TEX_UV2,Mesh.ARRAY_COLOR]:
				var attr=geo.arrays[channel]
				if attr==null or attr.is_empty():continue
				var subset=attr.slice(0,0);subset.resize(ids.size())
				for n in ids.size():subset[n]=attr[ids[n]]
				arrays[channel]=subset
			bucket.surfaces.append({"arrays":arrays,"material":part.material,"renderer":part.renderer,"surface":part.surface,"indices":PackedInt32Array(sets[side]),"source_ids":ids,"leg_weights":part.get("leg_weights",{})})
	var pieces:=[]
	for bucket:Dictionary in buckets.values():
		var offset:=_fit_ankle(bucket)
		if style=="sock":_sole_clearance(bucket)
		var is_sock:=style!="shoe"
		var surfaces:=[]
		var collar:ShoeCollar
		if not is_sock:
			collar=ShoeCollar.new();collar.fit_rim(bucket)
			var label:String=data.label
			if open_heel(label):collar.open_back=true
			if not collar.open_back:
				if picker!=null:collar.measure_foot(picker,bucket.frame,bucket.side)
				else:
					collar.measure_samples(data.samples[bucket.side],bucket.frame,bucket.side,null,data.get("exposed",[]))
					if collar.source=="estimated" and not data.has("exposed"):return []
				if collar.rest_excess()>.001:collar._fit_shaft_section(bucket,true)
				preload("res://addons/model_footwear/footwear_lining.gd").open_interior(bucket,collar)
		var end_bounds:AABB=bucket.bounds
		var bounds_by_step:Array[AABB]=[bucket.bounds]
		var legs:=_tights_legs(bucket,feet,lengths,toes) if style=="tights" else {}
		var profile:=_profile(bucket,toes[bucket.side]) if is_sock and legs.is_empty() else null
		if profile:profile.shin_length=lengths[bucket.side]
		bounds_by_step.resize(ROLL_STEPS+1 if is_sock else 4)
		var outlines:=[];outlines.resize(bounds_by_step.size())
		var foot_outline:=[null]
		var collision_vertices:=PackedVector3Array()
		var toe_min:=PackedFloat32Array()
		if profile:
			toe_min.resize(ROLL_STEPS+1);toe_min.fill(INF)
		var first:=true
		for surface in bucket.surfaces:
			var src:Array=surface.arrays
			_extend_outline(outlines,0,src[Mesh.ARRAY_VERTEX])
			_extend_outline(foot_outline,0,src[Mesh.ARRAY_VERTEX],maxf(0.,bucket.bounds.position.y)+bucket.bounds.size.z*.28)
			var morphs:Array[Array]=[]
			if is_sock:
				# Foot, shin and thigh retain their posed transforms under a parked
				# stocking. Both legs share the crotch weights on joined tights.
				var bones:=PackedInt32Array()
				var weights:=PackedFloat32Array()
				for i in src[Mesh.ARRAY_VERTEX].size():
					var left_weight:float=surface.leg_mix[i] if not legs.is_empty() else (1. if bucket.side==1 else 0.)
					var exact:=_leg_weights(surface.leg_weights,surface.source_ids[i],bucket.side==0)
					if not exact.is_zero_approx() and (left_weight==0. or left_weight==1.):
						var start:=0 if left_weight==1. else 3
						for j in 3:
							bones.append(start+j);weights.append(exact[j])
						bones.append((6 if start==0 else 7) if exact.w>0. else start);weights.append(exact.w)
						continue
					if exact.w>0.:
						for slot in 2:
							var mix:float=left_weight if slot==0 else 1.-left_weight
							bones.append(slot*3+2);weights.append((1.-exact.w)*mix)
							bones.append(6+slot);weights.append(exact.w*mix)
						continue
					var world:Vector3=bucket.frame*src[Mesh.ARRAY_VERTEX][i]
					for side:int in [1,-1]:
						var foot:Transform3D=feet[side]
						var height:float=(world-foot.origin).dot(foot.basis.y)
						var leg_length:float=lengths[side]
						var region:=1 if height>leg_length*.54 else 0
						var joint_weight:=smoothstep(leg_length*.83,leg_length*1.11,height) if region==1 else smoothstep(leg_length*.01,leg_length*.21,height)
						var side_weight:=left_weight if side==1 else 1.-left_weight
						var first_bone:=region+(0 if side==1 else 3)
						bones.append(first_bone);bones.append(first_bone+1)
						weights.append(side_weight*(1.-joint_weight));weights.append(side_weight*joint_weight)
				src[Mesh.ARRAY_BONES]=bones;src[Mesh.ARRAY_WEIGHTS]=weights
				var allowances:=profile.chord_allowances(src[Mesh.ARRAY_VERTEX],src[Mesh.ARRAY_INDEX]) if profile else PackedFloat32Array()
				for step in ROLL_STEPS:
					var points:PackedVector3Array=src[Mesh.ARRAY_VERTEX].duplicate()
					var pose_box:=AABB()
					for i in points.size():
						var time:=minf(1.,float(step+1)/(ROLL_STEPS-1))
						if legs.is_empty():
							if step==0:toe_min[0]=minf(toe_min[0],profile.toe.dot(points[i]))
							points[i]=profile.gather(points[i],time,allowances[i],true)
							toe_min[step+1]=minf(toe_min[step+1],profile.toe.dot(points[i]))
						else:
							var w:float=surface.leg_mix[i]
							var a:Vector3=legs[1].to_root*legs[1].profile.gather(legs[1].from_root*points[i],time) if w>0. else Vector3.ZERO
							var b:Vector3=legs[-1].to_root*legs[-1].profile.gather(legs[-1].from_root*points[i],time) if w<1. else Vector3.ZERO
							points[i]=a*w+b*(1.-w)
						pose_box=AABB(points[i],Vector3.ZERO) if i==0 else pose_box.expand(points[i])
						if step+1==ROLL_STEPS:
							if first:end_bounds=AABB(points[i],Vector3.ZERO);first=false
							else:end_bounds=end_bounds.expand(points[i])
					bounds_by_step[step+1]=pose_box if surfaces.is_empty() else bounds_by_step[step+1].merge(pose_box)
					_extend_outline(outlines,step+1,points)
					if step+1==ROLL_STEPS:collision_vertices.append_array(points)
					var pose:=[]
					pose.resize(Mesh.ARRAY_MAX);pose[Mesh.ARRAY_VERTEX]=points
					pose[Mesh.ARRAY_NORMAL]=_normals(points,src[Mesh.ARRAY_INDEX])
					morphs.append(pose)
			else:
				collision_vertices.append_array(src[Mesh.ARRAY_VERTEX])
				for index in [1,2,3]:
					var opened:PackedVector3Array=src[Mesh.ARRAY_VERTEX].duplicate()
					var opened_box:=AABB()
					for i in opened.size():
						opened[i]=collar.stretch(opened[i]) if index==1 else (collar.peel_upper(opened[i]) if index==2 else collar.open_throat(opened[i]))
						opened_box=AABB(opened[i],Vector3.ZERO) if i==0 else opened_box.expand(opened[i])
					bounds_by_step[index]=opened_box if surfaces.is_empty() else bounds_by_step[index].merge(opened_box)
					_extend_outline(outlines,index,opened)
					var pose:=[]
					pose.resize(Mesh.ARRAY_MAX);pose[Mesh.ARRAY_VERTEX]=opened;pose[Mesh.ARRAY_NORMAL]=_normals(opened,src[Mesh.ARRAY_INDEX])
					morphs.append(pose)
			surfaces.append({"src":src,"morphs":morphs,"material":surface.material})
		if collar and picker==null:collar.plan(toes[bucket.side].dot(bucket.frame.basis.z))
		pieces.append({"surfaces":surfaces,"side":bucket.side,"frame":bucket.frame,"bounds":end_bounds,
			"toe_min":toe_min,"toe_axis":profile.toe if profile else Vector3.ZERO,"toe_tip":profile.tip if profile else 0.,
			"collar":collar,"picker":picker,"offset":offset,"hull":_collision_points(collision_vertices),"sources":bucket.surfaces.map(func(s):return {"node":s.renderer,"surface":s.surface,"indices":s.indices}),
			"worn":bucket.bounds,"steps":bounds_by_step,"outlines":outlines,
			"foot_outline":foot_outline[0] if foot_outline[0]!=null else outlines[0],"sock":is_sock})
		if not neutral.is_empty():
			var rest:Array[Transform3D]=[]
			for inv:Transform3D in neutral.bind:rest.append(inv*bucket.frame)
			if style=="sock":rest.resize(6)
			pieces.back().stocking_rest=rest
			pieces.back().frame=(current_feet[bucket.side] if style=="sock" else live)*offset
	return pieces


static func upload(piece:Dictionary,picker):
	var mesh:=ArrayMesh.new()
	var is_sock:bool=piece.sock
	mesh.blend_shape_mode=Mesh.BLEND_SHAPE_MODE_NORMALIZED
	if is_sock:
		for step in ROLL_STEPS:mesh.add_blend_shape("Cuff"+str(step+1))
	else:
		mesh.add_blend_shape("HeelOpening");mesh.add_blend_shape("PeelUpper");mesh.add_blend_shape("ElasticThroat")
	for surface in piece.surfaces:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,surface.src,surface.morphs)
		mesh.surface_set_material(mesh.get_surface_count()-1,surface.material)
	piece.erase("surfaces")
	piece.mesh=mesh
	piece.picker=picker
