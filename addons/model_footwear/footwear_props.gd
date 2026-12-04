extends Node3D
## 低开销模型穿脱鞋袜系统
const SYSTEM_NAME := "低开销模型穿脱鞋袜系统"
const Geometry=preload("res://addons/model_footwear/footwear_mesh.gd")
const CONFIG_PATH:="user://footwear-physics.cfg"
const GROUP:="p3_footwear_effects"
const BUTTON_GROUP:="p3_footwear_switch"
const PROP_LAYER:=8
static var loaded:=false
static var enabled:=false
static var hand_enabled:=false
var split=preload("res://addons/model_footwear/footwear_sides.gd").new()
var lift=preload("res://addons/model_footwear/footwear_lift.gd").new()
var hand=preload("res://addons/model_footwear/footwear_hand.gd").new()
var items:Dictionary={}
var pending:Array=[]
var bindings:Dictionary={}
var wearer_bodies:Dictionary={}
var separating:Array[Dictionary]=[]
var landing:Array[Dictionary]=[]
var sides:Dictionary={}
var visual_dirty:=false
var last_edits:Array=[]
var redraw_view:SubViewport
var support:StaticBody3D
const SHOE_FIRST:="请先脱下鞋，再脱袜子"

static func _side_hint(text:String)->int:
	var s:=" "+text.to_lower().replace("_"," ").replace("."," ").replace("-"," ").replace("/"," ")+" "
	if "left" in s or " l " in s or "左" in s:return 1
	if "right" in s or " r " in s or "右" in s:return -1
	return 0

func shoe_covers_sock(item:String,record:Dictionary,worn:Dictionary,chosen_side:=0)->bool:
	if not effects_active():return false
	var info:Dictionary=record.wardrobe_items.get(item,{})
	if Geometry.kind(item,info) not in ["sock","tights"]:return false
	var side:=chosen_side if chosen_side!=0 else _side_hint(item+" "+str(info.get("label","")))
	for id:String in worn:
		var other:Dictionary=record.wardrobe_items.get(id,{})
		if Geometry.kind(id,other)!="shoe":continue
		for row in pending:
			if row.item==id and row.get("manual",false) and (side==0 or row.side==side):return true
		if split.states.has(id):
			for s in split.states[id].worn:
				if split.wearing(id,s) and (side==0 or s==side):return true
			continue
		if not worn[id]:continue
		var shoe_side:=_side_hint(id+" "+str(other.get("label","")))
		if side==0 or shoe_side==0 or shoe_side==side:return true
	return false

static func preference()->bool:
	if not loaded:
		var cfg:=ConfigFile.new()
		if cfg.load(CONFIG_PATH)==OK:
			enabled=bool(cfg.get_value("effects","remove_footwear",false))
			hand_enabled=bool(cfg.get_value("effects","pull_by_hand",false))
		loaded=true
	return enabled

static func effects_active()->bool:
	preference()
	return enabled or hand_enabled

static func set_preference(tree:SceneTree,value:bool):
	var cfg:=ConfigFile.new()
	cfg.load(CONFIG_PATH)
	cfg.set_value("effects","remove_footwear",value)
	if cfg.save(CONFIG_PATH)!=OK:push_warning("鞋袜设置未能写入本机存储")
	enabled=value;loaded=true
	tree.call_group(BUTTON_GROUP,"set_pressed_no_signal",value)
	if value:tree.call_group(GROUP,"queue_warmup")
	if not effects_active():tree.call_group(GROUP,"clear")

static func set_hand(tree:SceneTree,value:bool):
	preference();hand_enabled=value
	var cfg:=ConfigFile.new();cfg.load(CONFIG_PATH);cfg.set_value("effects","pull_by_hand",value)
	if cfg.save(CONFIG_PATH)!=OK:push_warning("手拽设置未能保存")
	tree.call_group("p3_hand_switch","set_pressed_no_signal",value)
	if value:tree.call_group(GROUP,"queue_warmup")
	if not value:tree.call_group(GROUP,"cancel_hand")

func queue_warmup():
	if is_inside_tree() and effects_active():split.warmup()

func cancel_hand():hand.cancel()

static func add_switch(container:Control,height:float):
	var button:=CheckButton.new()
	button.name="FootwearRemovalEffect";button.text="鞋袜脱下过程与落地物理"
	button.tooltip_text=SYSTEM_NAME+"\n显示鞋袜从脚上脱下、落到地面的过程。"
	button.custom_minimum_size.y=height;button.button_pressed=preference()
	container.add_child(button);button.add_to_group(BUTTON_GROUP)
	button.toggled.connect(func(on):set_preference(button.get_tree(),on))
	var hand_button:=CheckButton.new()
	hand_button.name="PullFootwearByHand";hand_button.text="用手拽脱鞋袜";hand_button.custom_minimum_size.y=height
	hand_button.button_pressed=hand_enabled;container.add_child(hand_button);hand_button.add_to_group("p3_hand_switch")
	hand_button.tooltip_text="按住单只鞋或袜子，向顺手的方向拉开。松手停在当前位置，再抓住可继续拉或推回。脱下后可以拖回原脚。"
	hand_button.toggled.connect(func(on):set_hand(hand_button.get_tree(),on))
	return button

func _ready():
	hand.fx=self
	process_physics_priority=50
	set_process(false)
	add_to_group(GROUP)
	set_physics_process(false)

func bind_ragdoll(bridge):
	lift.clear();lift.chains.clear();lift.mirrored.clear();bindings.clear();sides.clear();wearer_bodies.clear()
	var ankles:={}
	var rows:Array=bridge.multi_bindings if not bridge.multi_bindings.is_empty() else bridge.bindings
	for row in rows:
		wearer_bodies[row.body.get_rid()]=true
		_bind_joint(str(row.body.name),row.get("skeleton",bridge.skeleton),row.index)
		if str(row.body.name) in ["footL","footR"]:ankles[str(row.body.name)]=row.body.global_position
	if ankles.size()==2 and bindings.size()==6:
		var body_span:Vector3=ankles.footL-ankles.footR
		var bone_span:=_point("footL")-_point("footR")
		if body_span.normalized().dot(bone_span.normalized())<-.70:
			# Match footwear labels and the regular ragdoll's colliders even on
			# imports whose bone origins are mirrored relative to their skin.
			for ids:Dictionary in [bindings]+lift.chains.values():
				for limb in ["thigh","shin","foot"]:
					if ids.has(limb+"L") and ids.has(limb+"R"):
						var old_left=ids[limb+"L"];ids[limb+"L"]=ids[limb+"R"];ids[limb+"R"]=old_left
			for sk in sides:
				for index in sides[sk]:sides[sk][index]*=-1


func bind_drawing(rig,view:SubViewport):
	redraw_view=view;set_process(true)
	for id in rig.targets:
		for row in rig.targets[id]:_bind_joint(id,row.skeleton,row.index)

func _bind_joint(id:String,sk:Skeleton3D,i:int):
	if not id in ["footL","footR","shinL","shinR","thighL","thighR"]:return
	lift.bind(id,sk,i)
	if not bindings.has(id):bindings[id]={"sk":sk,"i":i}
	if not sides.has(sk):sides[sk]={}
	sides[sk][i]=1 if id.ends_with("L") else -1

func _point(id:String)->Vector3:
	var row:Dictionary=bindings[id]
	return lift.world_bone(row.sk,row.i).origin

func _foot_bone(side:int)->Transform3D:
	var row:Dictionary=bindings["footR" if side==-1 else "footL"]
	var bone:Transform3D=lift.world_bone(row.sk,row.i)
	return Transform3D(bone.basis.orthonormalized(),bone.origin)

func _shoe_driver(side:int)->Transform3D:
	var joint:Dictionary=bindings["footL" if side==1 else "footR"]
	if not lift.mirrored.has(joint.sk):return _foot_bone(side)
	var id:int=lift.chains[joint.sk]["footR" if side==1 else "footL"]
	var pose:Transform3D=joint.sk.global_transform*joint.sk.get_bone_global_pose(id)
	return Transform3D(pose.basis.orthonormalized(),pose.origin)

func _wearer_ankle(side:int)->Vector3:
	var key:="footL" if side==1 else "footR"
	var joint:Dictionary=bindings[key]
	var sk:Skeleton3D=joint.sk
	if not lift.mirrored.has(sk):return _point(key)
	var driver:int=lift.chains[sk]["footR" if side==1 else "footL"]
	var pivot:=sk.get_bone_global_rest(driver).affine_inverse()*sk.get_bone_global_rest(joint.i).origin
	return (sk.global_transform*sk.get_bone_global_pose(driver))*pivot

func _anchor(row:Dictionary)->Transform3D:
	if not row.sock and row.has("driver_offset"):return _shoe_driver(row.side)*row.driver_offset
	var leg:Transform3D=_frame(row.side)*row.offset
	if row.side==0:return leg
	var foot:Transform3D=_foot_bone(row.side)*row.foot_offset
	if not row.sock:return foot
	if row.has("driver_offset"):foot=_shoe_driver(row.side)*row.driver_offset
	return leg.interpolate_with(foot,smoothstep(.14,.42,maxf(0.,row.age)))

func _toe_direction(side:int)->Vector3:
	var joint:Dictionary=bindings["footL" if side==1 else "footR"]
	var sk:Skeleton3D=joint.sk
	var ankle:Vector3=lift.world_bone(sk,joint.i).origin
	for child in sk.get_bone_children(joint.i):
		var label:=sk.get_bone_name(child).to_lower()
		if "toe" in label or "つま先" in label or "足先" in label:
			return lift.world_bone(sk,child).origin-ankle
	return Vector3.ZERO

func _frame(side:int)->Transform3D:
	if side==0:
		var left:=_frame(1)
		left.origin=(left.origin+_point("footR"))*.5
		return left
	var s:="L" if side==1 else "R"
	var ankle:=_point("foot"+s)
	var up:=(_point("shin"+s)-ankle).normalized()
	if up.is_zero_approx():up=Vector3.UP
	# The character's left/right hips define its lateral axis even with crossed ankles.
	var lateral:=(_point("thighL")-_point("thighR")).normalized()
	var forward:=lateral.cross(up).normalized()
	var toe:=_toe_direction(side).slide(up)
	if toe.length_squared()>.000001:forward=toe.normalized()
	if forward.is_zero_approx():forward=(Vector3.BACK if absf(up.z)<.9 else Vector3.RIGHT).slide(up).normalized()
	return Transform3D(Basis(up.cross(forward).normalized(),up,forward),ankle)

func snapshot(picker,item:String,record:Dictionary,force:=false,visible_only:=true)->Array:
	if (not force and not effects_active()) or picker==null or bindings.size()!=6:return []
	var style:=Geometry.kind(item,record.wardrobe_items.get(item,{}))
	if style.is_empty() or item in record.get("automatic_wardrobe_items",[]):return []
	var feet:={1:_frame(1),-1:_frame(-1)}
	var lengths:={1:_point("shinL").distance_to(feet[1].origin),-1:_point("shinR").distance_to(feet[-1].origin)}
	return Geometry.collect(picker,item,style,feet,sides,lengths,visible_only)

func _drawing_floor():
	if not redraw_view or is_instance_valid(support):return
	support=StaticBody3D.new()
	support.collision_layer=PROP_LAYER;support.collision_mask=PROP_LAYER
	var plane:=WorldBoundaryShape3D.new()
	var shape:=CollisionShape3D.new();shape.shape=plane
	support.add_child(shape);add_child(support)

func _exit_axis(frame:Transform3D,worn:AABB,toe_sign:=1.)->Vector3:
	var dir:Vector3=(frame.basis.z*toe_sign-frame.basis.y*.64).normalized()
	var gap:=maxf(0.,(frame*worn).position.y)
	if dir.y<0.:
		dir.y=maxf(dir.y,-gap/(maxf(.045,worn.size.z)*1.8))
		if dir.length_squared()<.03:dir=-frame.basis.y.slide(Vector3.UP)
	return frame.basis.inverse()*dir.normalized()

static func _support(outline:PackedVector2Array,axis:Vector2)->float:
	var extreme:=-INF
	for p in outline:extreme=maxf(extreme,p.dot(axis))
	return extreme

static func _foot_planes(outline:PackedVector2Array)->Array:
	var axes:Array[Vector2]=[Vector2(-1.,0.),Vector2(0.,1.)]
	for i in range(1,outline.size()):
		var normal:=(outline[i]-outline[i-1]).orthogonal().normalized()
		for n:Vector2 in [normal,-normal]:
			if n.length_squared()>.9 and not axes.any(func(v:Vector2):return n.dot(v)>.99999):axes.append(n)
	var planes:=[]
	for n in axes:planes.append(Vector3(n.x,n.y,_support(outline,n)))
	return planes

func _gap_on(row:Dictionary,normal:Vector3,far:float,relative:Transform3D,amount:float)->float:
	var lo:=floori(amount);var hi:=ceili(amount)
	var local:Vector3=relative.basis.transposed()*-normal
	var query:=Vector2(local.y,local.z)
	var near:=_support(row.outlines[lo],query)
	if lo!=hi:near=lerpf(near,_support(row.outlines[hi],query),amount-lo)
	return normal.dot(relative.origin)-near-far

func _cleared(row:Dictionary,relative:Transform3D,amount:float)->bool:
	for plane:Vector3 in row.planes:
		var normal:=Vector3(0.,plane.x,plane.y)
		if _gap_on(row,normal,plane.z,relative,amount)>.002:return true
	var first:=floori(amount);var last:=ceili(amount)
	for k in range(first,last+1):
		var hull:PackedVector2Array=row.outlines[k]
		for i in range(1,hull.size()):
			var n:Vector2=(hull[i]-hull[i-1]).orthogonal().normalized()
			var normal:Vector3=relative.basis*Vector3(0.,n.x,n.y)
			if normal.dot(row.axis)<0.:normal=-normal
			var far:=_support(row.foot_outline,Vector2(normal.y,normal.z))
			if _gap_on(row,normal,far,relative,amount)>.002:return true
	return false

func prepare(pieces:Array)->bool:
	for piece in pieces:
		var collar=piece.collar
		if not collar:continue
		if not collar.open_back and not collar.poses.is_empty() and piece.picker!=null and collar.source=="stocking":
			# Removing shoes can restore a compressed stocking shape.
			var fresh=Geometry.ShoeCollar.new()
			fresh.center=collar.center;fresh.bounds=collar.bounds;fresh.rim=collar.rim
			fresh.tilt=collar.tilt;fresh.polar_eye=collar.polar_eye
			piece.collar=fresh;collar=fresh
		if collar.poses.is_empty():
			if not collar.open_back:
				piece.picker.invalidate()
				collar.measure_foot(piece.picker,piece.frame,piece.side)
			collar.plan(_toe_direction(piece.side).dot(piece.frame.basis.z))

	return true

func drop(item:String,pieces:Array,append:=false):
	if pieces.is_empty() or not effects_active():return
	if not append:reclaim(item)
	_drawing_floor()
	if not items.has(item):items[item]=[]
	for piece in pieces:
		reclaim_side(item,piece.side)
		if not items.has(item):items[item]=[]
		var body:=RigidBody3D.new()
		body.set_meta("wear_item",item);body.set_meta("wear_side",piece.side)
		body.name="DetachedFootwear"
		body.freeze=true;body.collision_layer=0;body.collision_mask=0
		body.mass=.045 if piece.sock else .28
		body.linear_damp=.25;body.angular_damp=1.8
		body.physics_material_override=PhysicsMaterial.new()
		body.physics_material_override.friction=.78
		body.continuous_cd=true
		var visual:=MeshInstance3D.new();visual.mesh=piece.mesh
		body.add_child(visual)
		var col:=CollisionShape3D.new()
		var box:AABB=piece.bounds
		body.set_meta("wear_size",box.size.length())
		if piece.hull.size()>=4 and minf(box.size.x,minf(box.size.y,box.size.z))>.001:
			var hull:=ConvexPolygonShape3D.new();hull.margin=.001;hull.points=piece.hull;col.shape=hull
		else:
			var shape:=BoxShape3D.new();shape.size=box.size.max(Vector3(.008,.008,.008));col.position=box.get_center();col.shape=shape
		body.add_child(col)
		body.center_of_mass_mode=RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
		body.center_of_mass=box.get_center()
		if not piece.sock:
			# The shaft is mostly empty. Put the bulk of the weight in the sole.
			body.center_of_mass.y=box.position.y+.16*box.size.y
			body.center_of_mass.z=lerpf(box.get_center().z,piece.collar.center.z,.48)
		add_child(body);body.top_level=true;body.global_transform=piece.frame
		items[item].append(body)
		var worn:AABB=piece.worn
		var length:=maxf(.045,worn.size.z)
		var frame:Transform3D=piece.frame
		# Toe-down figures need space beside the sole. A foot resting flat
		# instead slips out along the toe, parallel to the floor.
		var axis:=_exit_axis(frame,worn)
		var profile:=worn
		profile.size.y=minf(profile.size.y,maxf(0.,-profile.position.y)+length*.28)
		var tip:=axis.dot(profile.get_support(axis))
		# Godot AABB.get_support returns the furthest corner along the direction.
		pending.append({"item":item,"body":body,"visual":visual,"side":piece.side,"length":length,
			"toe_min":piece.toe_min,"toe_axis":piece.toe_axis,"toe_tip":piece.toe_tip,
			"foot_offset":_foot_bone(piece.side).affine_inverse()*frame,
			"age":-.075 if piece.side==-1 else 0.,"sock":piece.sock,"box":box,"worn":worn,"steps":piece.steps,"offset":piece.offset,
			"axis":axis,"profile":profile,"tip":tip,"planes":_foot_planes(piece.foot_outline),
			"foot_outline":piece.foot_outline,"outlines":piece.outlines,"initial_floor":minf(.002,(frame*worn).position.y)})
		if piece.sock:
			bind_stocking(pending.back(),frame,piece.get("stocking_rest",[]))
			if piece.has("stocking_rest"):follow_stocking(pending.back(),frame,0.)
		elif not piece.collar.contact_hull.is_empty():
			pending.back().foot_outline=piece.collar.contact_hull
			pending.back().planes=_foot_planes(piece.collar.contact_hull)
		if piece.side!=0:
			# The rolled toe and the skinned foot must share the very same bind.
			# Recomputing this offset from the shin at grab time bakes the new
			# ankle angle into the final position a second time.
			var row:Dictionary=pending.back()
			row.driver_offset=row.stocking_rest[0 if piece.side==1 else 3] if piece.sock else _shoe_driver(piece.side).affine_inverse()*frame
		if piece.collar:
			pending.back().collar=piece.collar
			if piece.collar.shape_index()>0:
				pending.back().steps=[piece.steps[0],piece.steps[piece.collar.shape_index()+1]]
				pending.back().outlines=[piece.outlines[0],piece.outlines[piece.collar.shape_index()+1]]
		body.sleeping_state_changed.connect(_wake_render)
	set_physics_process(true)
	_redraw()

func _stocking_bone(id:String,at_rest:=false)->Transform3D:
	var joint:Dictionary=bindings[id]
	if at_rest:
		var driver:int=joint.i
		if lift.mirrored.has(joint.sk):
			driver=lift.chains[joint.sk][id.left(-1)+("R" if id.ends_with("L") else "L")]
		var rest:Transform3D=joint.sk.global_transform*joint.sk.get_bone_global_rest(driver)
		return Transform3D(rest.basis.orthonormalized(),rest.origin) if id.begins_with("foot") else rest
	if lift.mirrored.has(joint.sk):
		var counterpart:=id.left(-1)+("R" if id.ends_with("L") else "L")
		var driver:int=lift.chains[joint.sk][counterpart]
		var pose:Transform3D=joint.sk.global_transform*joint.sk.get_bone_global_pose(driver)
		return Transform3D(pose.basis.orthonormalized(),pose.origin) if id.begins_with("foot") else pose
	if id.begins_with("foot"):return _shoe_driver(1 if id.ends_with("L") else -1)
	return lift.world_bone(joint.sk,joint.i)

func _stocking_hip(at_rest:bool)->Transform3D:
	var joint:Dictionary=bindings.thighL
	var sk:Skeleton3D=joint.sk
	var hip:=sk.get_bone_parent(joint.i)
	if hip<0:return sk.global_transform
	return sk.global_transform*(sk.get_bone_global_rest(hip) if at_rest else sk.get_bone_global_pose(hip))

func stocking_offsets(frame:Transform3D,at_rest:=false)->Array:
	var original:Array[Transform3D]=[]
	for suffix in ["L","R"]:
		for limb in ["foot","shin","thigh"]:
			var id:String=limb+suffix
			var bone:=_stocking_bone(id,at_rest)
			original.append(bone.affine_inverse()*frame)
	if at_rest:original.append(_stocking_hip(true).affine_inverse()*frame)
	return original

func bind_stocking(row:Dictionary,frame:Transform3D,rest:Array=[]):
	var skeleton:=Skeleton3D.new()
	skeleton.name="StockingBones"
	var skin:=Skin.new()
	var original:=stocking_offsets(frame) if rest.is_empty() else rest
	for suffix in ["L","R"]:
		for limb in ["foot","shin","thigh"]:
			var id:String=limb+suffix
			var i:=skeleton.add_bone(id)
			skin.add_bind(i,Transform3D.IDENTITY)
	if original.size()>6:
		for name in ["waistL","waistR"]:skin.add_bind(skeleton.add_bone(name),Transform3D.IDENTITY)
	row.body.add_child(skeleton)
	row.visual.skeleton=NodePath("../StockingBones");row.visual.skin=skin
	row.stocking_rig=skeleton;row.stocking_rest=original


# Blend in joint space so rotation does not sweep the waist around the foot origin.
func _at_joint(a:Transform3D,b:Transform3D,p:Vector3,t:float)->Transform3D:
	if t<=0.:return a
	if t>=1.:return b
	var x:=a.interpolate_with(b,t)
	x.origin=(a*p).lerp(b*p,t)-x.basis*p
	return x

# Spend more of the pull crossing the bent knee. Use the same parameter for
# both the morph and the live rig, including reverse and parked gestures.
func _fabric_age(age:float)->float:
	if age<=0. or age>=.82:return age
	const X:=[0.,.05,.106,.248,.352,.50,.82]
	const Y:=[0.,.079,.131,.20,.269,.432,.82]
	const RATE:=[1.,1.22,.59,.53,.84,1.21,1.]
	for i in range(1,X.size()):
		if age>X[i]:continue
		var width:float=X[i]-X[i-1]
		var t:float=(age-X[i-1])/width
		return lerpf(Y[i-1],Y[i],t*t*(3.-2.*t))+width*t*(1.-t)*((1.-t)*RATE[i-1]-t*RATE[i])
	return age

func follow_stocking(row:Dictionary,anchor:Transform3D,age:float):
	if age>=.82 and row.get("rig_loose",false):return
	row.rig_loose=age>=.82
	if row.side==0:age=_fabric_age(age)
	var sk:Skeleton3D=row.stocking_rig
	var inv:=anchor.affine_inverse()
	for side_index in 2:
		if row.side!=0 and (row.side==1)!=(side_index==0):continue
		var pose:Array[Transform3D]=[]
		for j in 3:
			var i:=side_index*3+j
			var bone:=_stocking_bone(sk.get_bone_name(i))
			pose.append(inv*bone*row.stocking_rest[i])
		# Material gathered below a joint follows the next segment of the leg.
		var joined:=sk.get_bone_count()>6
		var knee:=smoothstep(.115,.212,age) if joined else smoothstep(.018,.186,age)
		if joined:
			var bind:Transform3D=row.stocking_rest[side_index*3+1]
			pose[2]=_at_joint(pose[2],pose[1],bind.affine_inverse().origin,knee)
		else:pose[2]=pose[2].interpolate_with(pose[1],knee)
		for j in [1,2]:pose[j]=pose[j].interpolate_with(pose[0],smoothstep(.34,.54,age) if joined else smoothstep(.31,.69,age))
		if joined:
			var hip:Transform3D=inv*_stocking_hip(false)*row.stocking_rest[6]
			sk.set_bone_pose(6+side_index,_at_joint(hip,pose[2],row.stocking_rest[side_index*3+2].affine_inverse().origin,smoothstep(.015,.15,age)))
		for j in 3:
			var i:=side_index*3+j
			# Joined tights must retain both current feet at release. An identity
			# transform would bring the legs back to the warmup stance.
			var final:=pose[j] if row.side==0 else pose[j].interpolate_with(Transform3D.IDENTITY,smoothstep(.64,.82,age))
			if not sk.get_bone_pose(i).is_equal_approx(final):sk.set_bone_pose(i,final)

func begin_refit(row:Dictionary):
	var body:RigidBody3D=row.body
	body.freeze=true;body.collision_layer=0;body.collision_mask=0
	body.linear_velocity=Vector3.ZERO;body.angular_velocity=Vector3.ZERO
	row.manual=true;row.parked=false;row.refitting=true
	row.age=row.exit_age+.22;row.target_age=row.age
	row.entry_transform=_anchor(row).affine_inverse()*body.global_transform
	row.erase("hand_goal");row.erase("leg_shift")
	pending.append(row);set_physics_process(true)

func _fit_released_sock(row:Dictionary,amount:float):
	# Freeze the collider in the same roll as the visible stocking. The
	# prebuilt relaxed hull is only valid at the very last morph station.
	var visual:MeshInstance3D=row.visual
	var points:=PackedVector3Array()
	var lo:=floori(amount)
	var hi:=ceili(amount)
	var rig:Skeleton3D=row.stocking_rig
	var poses:Array[Transform3D]=[]
	if not row.rig_loose or row.side==0:
		for i in rig.get_bone_count():poses.append(rig.get_bone_global_pose(i))
	for surface in visual.mesh.get_surface_count():
		var base:Array=visual.mesh.surface_get_arrays(surface)
		var shapes:Array=visual.mesh.surface_get_blend_shape_arrays(surface)
		var a:PackedVector3Array=base[Mesh.ARRAY_VERTEX] if lo==0 else shapes[lo-1][Mesh.ARRAY_VERTEX]
		var b:PackedVector3Array=a if lo==hi else shapes[hi-1][Mesh.ARRAY_VERTEX]
		for i in a.size():
			var p:=a[i].lerp(b[i],amount-lo)
			if not poses.is_empty():
				var skinned:=Vector3.ZERO
				for j in 4:
					var index:=4*i+j
					var pose:=poses[base[Mesh.ARRAY_BONES][index]]
					var w:float=base[Mesh.ARRAY_WEIGHTS][index]
					skinned+=(pose*p)*w
				p=skinned
			points.append(p)
	if points.is_empty():return
	var bounds:=AABB(points[0],Vector3.ZERO)
	for p in points:bounds=bounds.expand(p)
	var collider:CollisionShape3D=row.body.get_child(1)
	collider.position=Vector3.ZERO
	var hull:=Geometry._collision_points(points)
	if hull.size()>=4 and minf(bounds.size.x,minf(bounds.size.y,bounds.size.z))>.001:
		var shape:=ConvexPolygonShape3D.new()
		shape.margin=.001;shape.points=hull;collider.shape=shape
	else:
		var shape:=BoxShape3D.new()
		shape.size=bounds.size.max(Vector3(.004,.004,.004));collider.shape=shape
		collider.position=bounds.get_center()
	row.body.center_of_mass=bounds.get_center()
	row.body.set_meta("wear_size",bounds.size.length())

func _release_overlaps(body:RigidBody3D)->Array:
	var col:CollisionShape3D=body.get_child(1)
	var query:=PhysicsShapeQueryParameters3D.new()
	query.shape=col.shape;query.transform=col.global_transform;query.margin=.002
	query.collision_mask=1|PROP_LAYER;query.exclude=[body.get_rid()]
	var hits:=[]
	for hit in body.get_world_3d().direct_space_state.intersect_shape(query):
		if wearer_bodies.has(hit.rid) or hit.collider.has_meta("wear_item"):hits.append(hit.collider)
	return hits

func _release_contacts(row:Dictionary):
	var body:RigidBody3D=row.body
	var overlaps:=_release_overlaps(body)
	for other in overlaps:body.add_collision_exception_with(other)
	if not overlaps.is_empty():separating.append({"body":body,"others":overlaps})
	if not row.sock and not landing.has(row):landing.append(row)

# The ragdoll foot often ends at the ankle. While the lifted foot settles,
# resolve only approaching contacts with the free shoe. The sole can slide
# along the floor, and no impulse is applied to the leg or a distant shoe.
func _toe_contacts(delta:float):
	for row in landing:
		var body:RigidBody3D=row.body
		if not is_instance_valid(body) or body.is_queued_for_deletion() or body.freeze:continue
		if not row.has("toe_time") or row.toe_time<=0.:continue
		row.toe_time-=delta
		var anchor:=_anchor(row)
		var rel:=anchor.affine_inverse()*body.global_transform
		var size:float=row.length
		if absf(rel.origin.x)>row.worn.size.x or rel.origin.length()>size*1.65:
			row.toe_time=0.;continue
		var normal:=anchor.basis.z*float(row.collar.toe_sign)
		if absf(normal.y)>.88:continue
		# Do not push across empty space when one object is above the other.
		var y_extent:Vector2=Vector2(rel.basis.y.y,rel.basis.z.y)
		if rel.origin.y+_support(row.outlines[0],y_extent)<-_support(row.foot_outline,Vector2.LEFT)-.002:continue
		var gap:float=_gap_on(row,Vector3(0.,0.,row.collar.toe_sign),row.collar.front_support,rel,row.visual.get_blend_shape_value(row.collar.shape_index()))
		if gap>size*.12:row.toe_time=0.;continue
		if gap>size*.025:continue
		var dir:=normal.slide(Vector3.UP).normalized()
		var speed:=body.linear_velocity.dot(dir)
		var goal:=clampf((size*.028-gap)*19.,0.,minf(.65,size*3.))
		if goal>speed:
			body.apply_central_impulse(dir*body.mass*minf(delta*22.,goal-speed))

func _check_sole_landings():
	for i in range(landing.size()-1,-1,-1):
		var row:=landing[i]
		if not is_instance_valid(row.body) or row.body.is_queued_for_deletion() or row.body.freeze:
			landing.remove_at(i);continue
		var body:RigidBody3D=row.body
		if body.has_meta("footwear_in_hand") or body.linear_velocity.length_squared()>.18*.18 or body.angular_velocity.length_squared()>2.:continue
		if absf(body.global_basis.z.y)<.78:
			if body.sleeping:landing.remove_at(i)
			continue
		var col:CollisionShape3D=body.get_child(1)
		var query:=PhysicsShapeQueryParameters3D.new()
		query.shape=col.shape;query.transform=col.global_transform
		query.exclude=[body.get_rid()];query.margin=.004;query.collision_mask=body.collision_mask
		var space:=body.get_world_3d().direct_space_state
		var support:=space.get_rest_info(query)
		if support.is_empty() or support.normal.y<.85:
			if body.sleeping:landing.remove_at(i)
			continue
		var contacts:=space.intersect_shape(query,4)
		if contacts.size()!=1 or not contacts[0].collider is StaticBody3D:
			if body.sleeping:landing.remove_at(i)
			continue
		# A sparse convex toe can balance on a polygon edge. Apply a rolling
		# impulse at ground contact; retain free rotation in flight and in hand.
		var axis:=body.global_basis.y.cross(Vector3.UP)
		var inv:=body.get_inverse_inertia_tensor()
		if absf(inv.determinant())>.00001:
			body.apply_torque_impulse(inv.inverse()*(axis*.42))

func track_landing(body:RigidBody3D):
	if body.has_meta("fit_path"):
		var row:Dictionary=body.get_meta("fit_path")
		if not row.sock and not landing.has(row):
			landing.append(row);set_physics_process(true)

func _update_free():
	if not landing.is_empty() and Engine.get_physics_frames()%4==0:_check_sole_landings()
	if separating.is_empty() or Engine.get_physics_frames()%4!=0:return
	for i in range(separating.size()-1,-1,-1):
		var entry:=separating[i]
		var body:RigidBody3D=entry.body if is_instance_valid(entry.body) else null
		if body==null or body.is_queued_for_deletion():
			separating.remove_at(i);continue
		var touching:=_release_overlaps(body) if not body.freeze else []
		for other in entry.others.duplicate():
			if not is_instance_valid(other) or other not in touching:
				if is_instance_valid(other):body.remove_collision_exception_with(other)
				entry.others.erase(other)
		if entry.others.is_empty():separating.remove_at(i)

## Station zero is the base mesh. Only adjacent baked shapes contribute.
static func _set_sock_roll(row:Dictionary,amount:float) -> void:
	var previous:float=row.get("roll_station",0.0)
	if previous==amount:return
	var low:=maxi(1,floori(amount))
	var high:=ceili(amount)
	var visual:MeshInstance3D=row.visual
	for station in range(maxi(1,floori(previous)),ceili(previous)+1):
		if station<low or station>high:
			visual.set_blend_shape_value(station-1,0.0)
	for station in range(low,high+1):
		visual.set_blend_shape_value(station-1,1.0-absf(amount-station))
	row.roll_station=amount

func _advance(row:Dictionary,delta:float)->bool:
	var body:RigidBody3D=row.body
	if row.sock:
		for other in pending:
			if not other.sock and (row.side==0 or other.side==row.side):
				body.global_transform=_anchor(row);return false
	if row.has("target_age"):
		# Catch-up physics ticks share one visible motion budget. Keep the
		# latest finger target so even a short flick completes after release.
		var frame_id:=Engine.get_process_frames()
		if row.get("pull_frame",-1)!=frame_id:
			row.pull_frame=frame_id
			row.travel_left=.072 if row.sock else .060
		var step:=minf(row.travel_left,delta*(4.2 if row.sock else 3.2))
		var next:=move_toward(row.age,row.target_age,step)
		row.travel_left=maxf(0.,row.travel_left-absf(next-row.age))
		row.age=next
	else:row.age+=delta
	var age:float=maxf(row.age,0.)
	var anchor:=_anchor(row)
	if row.has("entry_transform") and age>row.exit_age:
		var between:=clampf((age-float(row.exit_age))/.22,0.,1.)
		body.global_transform=anchor*row.exit_local.interpolate_with(row.entry_transform,between)
		if not row.refitting:
			row.erase("entry_transform")
			_release_contacts(row)
			body.collision_layer=PROP_LAYER;body.collision_mask=1|PROP_LAYER;body.freeze=false
			body.sleeping=false;return true
		return false
	row.erase("entry_transform")

	var worn:AABB=row.worn;var box:=worn
	var length:float=row.length
	var axis:=_exit_axis(anchor,worn,1. if row.sock else float(row.collar.toe_sign))
	if not row.sock and not row.collar.open_back:
		# Continue out through the same plane the toes crossed. A fixed forward
		# axis on a mirrored boot can steer the upper straight back into the calf.
		var n:Vector3=row.collar.poses[-1].basis*Vector3(0.,1.,-float(row.collar.tilt)).normalized()
		axis=-n
		var world_axis:=anchor.basis*axis
		if world_axis.y<0. and world_axis.slide(Vector3.UP).length()>.3:
			axis=anchor.basis.inverse()*world_axis.slide(Vector3.UP).normalized()
	if row.sock and row.side!=0:axis=row.toe_axis
	row.axis=axis;row.tip=axis.dot(row.profile.get_support(axis))
	var local:=Transform3D.IDENTITY
	var shape_amount:=0.
	if row.sock:
		follow_stocking(row,anchor,age)
		var progress:=clampf(age/.82,0.,1.)
		if row.side!=0:progress=Geometry.SockEnvelope.peel_progress(progress)
		else:progress=_fabric_age(age)/.82 if age<.82 else 1.
		var amount:=progress*(Geometry.ROLL_STEPS-1)
		shape_amount=amount
		_set_sock_roll(row,amount)
		var a:AABB=row.steps[floori(amount)];var b:AABB=row.steps[ceili(amount)]
		box=AABB(a.position.lerp(b.position,fmod(amount,1.)),a.size.lerp(b.size,fmod(amount,1.)))
	else:
		var guided:Array=row.collar.sample(age/.84)
		local=guided[0];shape_amount=guided[1]
		row.visual.set_blend_shape_value(row.collar.shape_index(),shape_amount)
		var opened:AABB=row.steps[1]
		box=AABB(worn.position.lerp(opened.position,shape_amount),worn.size.lerp(opened.size,shape_amount))
	var elapsed:=maxf(0.,age-(.82 if row.sock else .84))
	var rise:=.10
	var ramp:=elapsed*elapsed/(2.*rise) if elapsed<rise else elapsed-rise*.5
	var travel:=length if row.sock else maxf(length,worn.size.y*.98)
	local.origin+=axis*travel*(2.0 if row.sock else 2.65)*ramp
	var current:=anchor*local
	var turn:=Vector3.ZERO
	if not row.sock and row.collar.ankle_pitch>0. and row.side!=0:
		# Predict the same ankle pivot used by the leg solver for floor clearance.
		var pivot:=_wearer_ankle(row.side)
		var hinge:=anchor.basis.x.normalized()*float(row.collar.toe_sign)
		# In a reclined pose keep the toes pointed until the collar slides
		# clear. The lift solver eases the ankle back after detachment.
		var reclining:=smoothstep(.54,.91,absf(anchor.basis.z.y))
		var hold:=reclining*smoothstep(.73,1.,worn.size.y/maxf(.001,worn.size.z))
		var roll:float=row.collar.ankle_pitch*smoothstep(.035,.38,age)*(1.-smoothstep(.50,.86,age)*(1.-hold))
		turn=hinge*roll
		var delta_pitch:=Basis(hinge,roll)
		current=Transform3D(delta_pitch*current.basis,pivot+delta_pitch*(current.origin-pivot))
	if not row.sock or row.side!=0:
		var lowest:=INF
		var shape:CollisionShape3D=body.get_child(1)
		if not row.sock and shape.shape is ConvexPolygonShape3D:
			for p:Vector3 in shape.shape.points:lowest=minf(lowest,(current*p).y)
		else:lowest=(current*box).position.y
		var floor_y:float=minf(.002,row.get("rest_floor",.002))
		if not row.has("rest_floor"):
			row.rest_floor=minf(.002,lowest)
			floor_y=row.rest_floor
		floor_y=lerpf(floor_y,.002,smoothstep(0.,.18,age))
		var need:=maxf(0.,floor_y-lowest)
		var shift:Vector3=row.get("leg_shift",Vector3.ZERO)
		var goal:=shift if row.get("parked",false) else Vector3.ZERO
		if row.has("hand_goal") and not row.sock:
			# The grip can slip sideways around the shoe. Transmit only a
			# small elastic deflection to the wearer, fading before release.
			var compliance:=length*.09*(1.-smoothstep(.48,.84,age))
			var grip_world:Vector3=current*row.hand_grip
			goal=(row.hand_goal-grip_world).slide(row.hand_ray).limit_length(compliance)
		if not row.sock and row.side!=0 and shape.shape is ConvexPolygonShape3D:
			var other:=_wearer_ankle(-row.side)
			var across:Vector3=(anchor.origin-other).slide(Vector3.UP)
			if across.length_squared()>.000004 and across.length()<row.length+worn.size.x:
				# While the heel turns, keep the inside edge of the boot
				# clear of the neighbouring ankle. Move the occupied shoe
				# and its foot together; preserve a previously parked grip.
				var outward:=across.normalized()
				var inside:=INF
				for v:Vector3 in shape.shape.points:
					inside=minf(inside,((current*v)-other).dot(outward))
				var clearance:=minf(worn.size.x*.59,across.length()*.5)
				var needed:=clampf(clearance-inside,0.,worn.size.x*.55)*smoothstep(.015,.17,age)
				goal+=outward*maxf(0.,needed-goal.dot(outward))
		shift=shift.move_toward(goal,delta*.32)
		shift.y=maxf(shift.y,minf(0.,-lowest+.002))
		row.leg_shift=shift
		if need>.0001 or not shift.is_zero_approx() or not turn.is_zero_approx() or lift.lifts.has(row.side):
			lift.reach(row.side,need,_frame(row.side).basis.z,shift,turn)
			anchor=_anchor(row);current=anchor*local
	var bottom:float=(current*box).position.y
	# While a foot occupies the mouth, moving the whole shoe independently
	# of the measured section would let skin pass through the upper.
	var floor_blend:=smoothstep(.82,1.18,age) if row.sock and row.side==0 else 0.
	var floor_gap:=maxf(0.,lerpf(row.initial_floor,.004,smoothstep(0.,.25,age))-bottom)
	if not row.sock and not row.collar.open_back and age>.84 and floor_gap>0.:
		var n:Vector3=current.basis*Vector3(0.,1.,-float(row.collar.tilt)).normalized()
		var correction:=Vector3.UP if n.y<=0. else Vector3.UP.slide(n)
		current.origin+=correction*(floor_gap/maxf(.04,correction.y))*smoothstep(.84,1.02,age)
	else:current.origin.y+=floor_gap*floor_blend
	var previous:=body.global_transform
	body.global_transform=current
	# Release on the first physical tick when the entire garment has passed
	# the foot support plane. Floor correction is included in this test.
	var relative:=anchor.affine_inverse()*current
	row.attached_local=relative
	var near_corner:=box.get_support(-(relative.basis.transposed()*axis))
	var gap:=axis.dot(relative*near_corner)-float(row.tip)
	if not row.sock and not row.collar.open_back and row.has("target_age"):
		if not row.get("parked",false):row.collar.draw_rim(body,shape_amount)
	row.pick_bounds=box
	if row.get("refitting",false) or age<=0.:return false
	if row.sock:
		if row.side==0:
			if age<.82:return false
		else:
			# The forward-most original toe must be behind the whole cloth,
			# even if the fabric was already clear of the shin or instep.
			var low:=lerpf(row.toe_min[floori(shape_amount)],row.toe_min[ceili(shape_amount)],fmod(shape_amount,1.))+axis.dot(relative.origin)
			if age<.82 or low<float(row.toe_tip)+.001:return false
	else:
		if not row.collar.open_back:
			var normal:Vector3=relative.basis*Vector3(0.,1.,-float(row.collar.tilt)).normalized()
			var mouth:Vector3=relative*row.collar.center
			for p:Vector2 in row.collar.contact_hull:
				if normal.y*p.x+normal.z*p.y-normal.dot(mouth)<row.collar.exit_margin:return false
		if not _cleared(row,relative,shape_amount) and (not row.collar.open_back or gap<.002):return false
	# Preserve the measured motion about the actual centre of mass. A lifted
	# foot can impart momentum, but stationary feet never give a synthetic kick.
	row.exit_local=relative;row.exit_age=age
	if not row.sock and row.collar.heel_path and lift.lifts.has(row.side):row.toe_time=.32
	if row.sock:_fit_released_sock(row,shape_amount)
	body.set_meta("fit_path",row)
	_release_contacts(row)
	var velocity:Vector3=((current*body.center_of_mass)-(previous*body.center_of_mass))/delta
	var rotation:Quaternion=(current.basis*previous.basis.transposed()).get_rotation_quaternion().normalized()
	if rotation.w<0.:rotation=-rotation
	body.collision_layer=PROP_LAYER;body.collision_mask=1|PROP_LAYER
	body.freeze=false
	# The last constrained pose may have advanced a whole screen frame in
	# one physics tick. A held shoe must enter the hand spring without a kick.
	var caught:bool=not row.sock and body.has_meta("footwear_in_hand")
	body.linear_velocity=velocity.limit_length(clampf(worn.size.z*1.35,.12,.42) if caught else 2.8)
	body.angular_velocity=rotation.get_axis()*minf(1.25 if caught else 9.,rotation.get_angle()/delta) if rotation.get_angle()>.00001 else Vector3.ZERO
	body.sleeping=false
	if not row.sock:
		var visual:MeshInstance3D=row.visual
		var guide:=body.get_node_or_null("HeldShoeMouth")
		if guide:guide.hide();guide.queue_free()
		var index:int=row.collar.shape_index()
		visual.create_tween().tween_method(func(value:float):visual.set_blend_shape_value(index,value),visual.get_blend_shape_value(index),0.,.16)
	return true

func _physics_process(delta:float):
	_update_free()
	var had_lift:bool=not lift.edits.is_empty()
	lift.unapply()
	for i in range(pending.size()-1,-1,-1):
		var row:Dictionary=pending[i]
		if _advance(row,delta):
			pending.remove_at(i)
		elif row.get("parked",false) and row.age<=.0001 and row.target_age<=.0001:
			split.change(row.item,row.side,true)
	var leg_moving:=lift.ease_back(delta)
	if not landing.is_empty():_toe_contacts(delta)
	if leg_moving or had_lift:
		var changed:bool=last_edits.size()!=lift.edits.size()
		if not changed:
			for i in last_edits.size():
				var previous:Dictionary=last_edits[i];var current:Dictionary=lift.edits[i]
				if previous.sk!=current.sk or previous.i!=current.i or not previous.after.is_equal_approx(current.after):
					changed=true;break
		if changed:
			last_edits=lift.edits.duplicate();visual_dirty=true
		var host=split.editor.get_ref() if split.editor else null
		if host:
			var picker=host.picker if host.has_method("set_item") else host.garment_picker
			if picker:picker.invalidate()
	if leg_moving:_redraw()
	if hand.physics_step(delta) or leg_moving:return
	if redraw_view:
		_redraw()
		if pending.is_empty():
			for group in items.values():
				for body in group:
					if is_instance_valid(body) and not body.sleeping:return
	if pending.is_empty() and separating.is_empty() and landing.is_empty():set_physics_process(false)

# Pose freezing and sleeping actors can skip the normal palette upload.
# After the bridge updates, restore this frame's additive leg pose before
# recording the skinned vertices that will actually be drawn.
func before_bridge():
	if not lift.edits.is_empty():lift.unapply()

func sync_visual(after_bridge:bool)->bool:
	if after_bridge:
		# The live ragdoll has just supplied a new base pose. Never replay
		# the previous tick's local rotations over the new physical joint angles.
		for side:int in lift.lifts.keys():
			var state:Dictionary=lift.lifts[side]
			lift.reach(side,state.y,state.pole,state.shift,state.turn)
		for row in pending:
			if not row.has("attached_local") or row.has("entry_transform"):continue
			var anchor:=_anchor(row)
			row.body.global_transform=anchor*row.attached_local
			if row.sock:follow_stocking(row,anchor,row.age)
	var dirty:=visual_dirty;visual_dirty=false
	return dirty

func _process(_delta:float):
	if not redraw_view or not sync_visual(false):return
	var host=split.editor.get_ref() if split.editor else null
	if host and host.get("selected_runtime"):host.selected_runtime.attributes.update_inputs(false)
	_redraw()

func _wake_render():
	if redraw_view and is_inside_tree():set_physics_process(true)

func _redraw():
	if redraw_view:redraw_view.render_target_update_mode=SubViewport.UPDATE_ONCE

func sync(worn:Dictionary):
	if split.transaction:return
	split.invalidate()
	queue_warmup()
	for id in split.states.keys():
		if worn.get(id,true):split.clear_item(id)
	for item in items.keys():
		if worn.get(item,true):reclaim(item)
	split.refresh()

func reclaim_side(item:String,side:int):
	if not items.has(item):return
	for i in range(pending.size()-1,-1,-1):
		if pending[i].item==item and pending[i].side==side:pending.remove_at(i)
	for body in items[item].duplicate():
		if body.get_meta("wear_side")!=side:continue
		items[item].erase(body);body.hide();body.collision_layer=0;body.collision_mask=0;body.freeze=true;body.queue_free()
	if items[item].is_empty():items.erase(item)

func reclaim(item:String):
	if not items.has(item):return
	for i in range(pending.size()-1,-1,-1):
		if pending[i].item==item:pending.remove_at(i)
	for body in items[item]:
		body.hide();body.collision_layer=0;body.collision_mask=0;body.freeze=true;body.queue_free()
	items.erase(item)
	_redraw()

func clear():
	split.invalidate()
	separating.clear();landing.clear()
	if not lift.edits.is_empty():visual_dirty=true
	last_edits.clear();lift.clear()
	hand.cancel()
	for item in items.keys():reclaim(item)
	if is_instance_valid(support):support.queue_free();support=null
	set_physics_process(false)

func dispose():
	hand.reset();clear()
	for id in split.states.keys():split.clear_item(id)
