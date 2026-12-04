extends RefCounted
const Geometry=preload("res://addons/model_footwear/footwear_mesh.gd")
var item_policy:Script
var fx
var editor:WeakRef
var states:Dictionary={}
var transaction:=false
var restoring:=false
var buttons:Array=[]
var prepared:Dictionary={}
var warming:=false
var generation:=0
var coverage

func bind(manager,host,policy:Script):
	fx=manager;editor=weakref(host);item_policy=policy
	if host.has_method("_apply_body_coverage"):coverage=host.body_policy
	elif host.has_method("set_item") and host.host_ref.get_ref():coverage=host.host_ref.get_ref().candidate.get("body_policy")
	fx.queue_warmup()

func _prepare_coverage(id:String,picker):
	if not coverage or not coverage.has_method("prepare_pair") or kind(id)!="shoe":return
	var feet:={}
	for side in [1,-1]:
		var joint:Dictionary=fx.bindings["footL" if side==1 else "footR"]
		feet[side]=(joint.sk.global_transform*joint.sk.get_bone_global_rest(joint.i)).origin
	coverage.prepare_pair(id,picker,feet)

func _update_coverage(id:String,worn:Dictionary):
	if not coverage or not coverage.has_method("set_pair"):return
	if not coverage.set_pair(id,worn):return
	var host=editor.get_ref()
	if not is_instance_valid(host):return
	var picker=host.picker if host.has_method("set_item") else host.garment_picker
	if picker:picker.invalidate()

func invalidate():
	generation+=1
	prepared.clear()

static func _bake(data:Dictionary,result:Array,job:Dictionary):
	if not job.is_empty():job.run.call(job)
	if data.has("body"):
		data.exposed=[]
		for input in data.body.inputs:data.exposed.append(data.body.skin.call(input))
		data.erase("body")
	result.append_array(Geometry.bake(data))

# Warm one item at a time. The worker owns its numeric input until completion.
# A model change can discard a result without ever waiting on the render thread.
func warmup():
	if warming or not editor or not is_instance_valid(fx) or not fx.is_inside_tree():return
	var tree:SceneTree=fx.get_tree()
	if not fx.effects_active() or fx.bindings.size()!=6:return
	warming=true
	var revision:=generation
	await tree.create_timer(.95 if states.is_empty() else .4).timeout
	var host=editor.get_ref()
	if not is_instance_valid(host) or not is_instance_valid(fx) or not fx.is_inside_tree():warming=false;return
	var picker=host.picker if host.has_method("set_item") else host.garment_picker
	var ids:Array=host.wardrobe_state.keys()
	ids.sort_custom(func(a,b):return kind(a)=="shoe" and kind(b)!="shoe")
	for id:String in ids:
		if generation!=revision or not is_instance_valid(fx) or not fx.is_inside_tree() or not is_instance_valid(host) or not fx.effects_active():break
		if not host.wardrobe_state.get(id,false) or not eligible(id) or prepared.has(id):continue
		var style:=kind(id)
		_prepare_coverage(id,picker)
		# The next shoe toggle will change the heel morph and invalidate both
		# stockings. Only warm them once at least one shoe has been split.
		if style!="shoe" and states.is_empty() and fx.shoe_covers_sock(id,host.active_model,host.wardrobe_state,1) and fx.shoe_covers_sock(id,host.active_model,host.wardrobe_state,-1):continue
		var feet:={1:fx._frame(1),-1:fx._frame(-1)}
		var lengths:={1:fx._point("shinL").distance_to(feet[1].origin),-1:fx._point("shinR").distance_to(feet[-1].origin)}
		var data:=Geometry.capture(picker,id,style,feet,lengths)
		if data.parts.is_empty():continue
		var drivers:={1:fx._shoe_driver(1),-1:fx._shoe_driver(-1)}
		var bind_pose:Array=fx.stocking_offsets(Transform3D.IDENTITY) if style!="shoe" else []
		if style!="shoe":
			for source in data.parts:
				source.mesh=source.renderer.mesh
				source.weights=_morphs(source.renderer)
		if style=="shoe":
			data.samples={1:Geometry.ShoeCollar.stocking_samples(picker,1),-1:Geometry.ShoeCollar.stocking_samples(picker,-1)}
		var result:=[]
		var job:={}
		if host.has_method("_apply_selected_edit") and host.selected_runtime and host.foot_contact:
			job=host.selected_runtime.predict_removal(id,host.foot_contact)
		if style=="shoe" and not Geometry.open_heel(data.label) and (data.samples[1].is_empty() or data.samples[-1].is_empty()) and picker.has_method("exposed_foot_inputs"):
			data.body=picker.exposed_foot_inputs(id,job)
		var task:=WorkerThreadPool.add_task(_bake.bind(data,result,job),false,"Footwear "+style)
		while not WorkerThreadPool.is_task_completed(task):await tree.process_frame
		WorkerThreadPool.wait_for_task_completion(task)
		if generation!=revision or not is_instance_valid(fx) or not fx.is_inside_tree() or not is_instance_valid(host):break
		if result.is_empty() or not host.wardrobe_state.get(id,false):continue
		if not job.is_empty() and host.selected_runtime:host.selected_runtime.accept_removal(job,host.foot_contact)
		for piece in result:
			_remember_frame(piece,drivers,bind_pose)
			Geometry.upload(piece,picker)
		prepared[id]={"pieces":result,"feet":feet,"drivers":drivers,"parts":data.parts}
		await tree.process_frame
	warming=false
	if generation!=revision and is_instance_valid(fx) and fx.is_inside_tree():fx.queue_warmup()

func _morphs(node:MeshInstance3D)->PackedFloat32Array:
	var weights:=PackedFloat32Array()
	for i in node.mesh.get_blend_shape_count():weights.append(node.get_blend_shape_value(i))
	return weights

func _ready_pieces(id:String,side:int,picker)->Array:
	if not prepared.has(id):return []
	var cached:Dictionary=prepared[id]
	if kind(id)!="shoe":
		# Cloth uses all six saved bind transforms in follow_stocking.
		# A knee bend or independent ankle motion is not a mesh change.
		for source in cached.parts:
			if not is_instance_valid(source.renderer) or source.renderer.mesh!=source.mesh or _morphs(source.renderer)!=source.weights:return []
		var garments:=[]
		for piece in cached.pieces:
			var live:Dictionary=piece.duplicate()
			live.frame=fx._frame(piece.side)*piece.offset
			garments.append(live)
		return garments
	if side==0:return []
	var move:Transform3D=fx._shoe_driver(side)*cached.drivers[side].affine_inverse()
	# Validate the actual skinned garment, including any non-rigid changes
	# caused by a flexed ankle or a different outfit. Never reuse world poses.
	for source in cached.parts:
		if not is_instance_valid(source.renderer):return []
		var part:Dictionary={}
		for candidate in picker.parts:
			if candidate.node==source.renderer and candidate.surface==source.surface:part=candidate;break
		if part.is_empty():return []
		var current:PackedVector3Array=picker.posed(part,false).vertices
		var original:PackedVector3Array=source.geo.vertices
		if current.size()!=original.size():return []
		var indices:PackedInt32Array=source.geo.indices
		var owners:PackedByteArray=source.owners
		var faces:int=(original.size() if indices.is_empty() else indices.size())/3
		for face in range(0,faces,maxi(1,faces/128)):
			if side!=0 and (owners[face]!=0)!=(side==1):continue
			var i:=face*3 if indices.is_empty() else indices[face*3]
			if current[i].distance_squared_to(move*original[i])>.000004:
				return []
	var pieces:=[]
	for piece in cached.pieces:
		var copy:Dictionary=piece.duplicate()
		if piece.side==side:copy.frame=move*piece.frame
		pieces.append(copy)
	return pieces

func wearing(id:String,side:int)->bool:
	var host=editor.get_ref()
	if not host:return false
	if states.has(id):return states[id].worn.get(side,false)
	return host.wardrobe_state.get(id,false)

func ownership(part:Dictionary,picker)->PackedByteArray:
	if part.has("footwear_faces"):return part.footwear_faces
	# Calibrate mirrored imports in the bind pose. A temporarily lifted or
	# crossed leg must never reassign triangles to its neighbour.
	var feet:={};var lengths:={}
	for side in [1,-1]:
		var suffix:="L" if side==1 else "R"
		var foot:Dictionary=fx.bindings["foot"+suffix];var shin:Dictionary=fx.bindings["shin"+suffix]
		var frame:Transform3D=foot.sk.global_transform*foot.sk.get_bone_global_rest(foot.i)
		var knee:Vector3=shin.sk.global_transform*shin.sk.get_bone_global_rest(shin.i).origin
		var up:Vector3=frame.origin.direction_to(knee)
		feet[side]=Transform3D(Basis(Quaternion(Vector3.UP,up)) if not up.is_zero_approx() else Basis.IDENTITY,frame.origin)
		lengths[side]=frame.origin.distance_to(knee)
	var geometry:Dictionary=picker.posed(part,false,true)
	var owners:=Geometry.face_owners(part,geometry,feet,fx.sides,lengths)
	if part.footwear_orientation<0:
		if part.has("attribute"):
			for target in part.attribute.pose.targets:
				if fx.lift.chains.has(target.skeleton):fx.lift.mirrored[target.skeleton]=true
		elif part.node.skin:
			var skeleton=part.node.get_node_or_null(part.node.skeleton)
			if fx.lift.chains.has(skeleton):fx.lift.mirrored[skeleton]=true
	return owners

func hit_side(hit:Dictionary,picker)->int:
	if kind(hit.control)=="tights":return 0
	var owners:=ownership(hit.part,picker)
	return 1 if owners[hit.face_index] else -1

func eligible(id:String)->bool:
	var host=editor.get_ref()
	if not host or not host.active_model.wardrobe_items.has(id) or fx.bindings.size()!=6:return false
	var model:String=host.active_model.id
	return item_policy != null and not item_policy.item_hidden(model,id) and not item_policy.item_locked(model,id,host.wardrobe_state) and id not in host.active_model.get("automatic_wardrobe_items",[]) and Geometry.kind(id,host.active_model.wardrobe_items[id])!=""

func kind(id:String)->String:
	var host=editor.get_ref()
	return Geometry.kind(id,host.active_model.wardrobe_items.get(id,{}))

func _pair(id:String,on:bool)->bool:
	var host=editor.get_ref()
	transaction=true
	var ok:bool=host.set_item(id,on) if host.has_method("set_item") else host.set_clothing_visible(id,on)
	transaction=false
	if ok and kind(id)=="shoe":
		# Exposing the stocking can change its authored heel or toe shape.
		for item in prepared.keys():
			if kind(item) in ["sock","tights"]:prepared.erase(item)
		generation+=1
		fx.queue_warmup()
	return ok

func _remember_frame(piece:Dictionary,drivers:Dictionary,bind_pose:Array):
	if piece.sock:
		if piece.has("stocking_rest"):return
		var rest:Array[Transform3D]=[]
		for inverse:Transform3D in bind_pose:rest.append(inverse*piece.frame)
		piece.stocking_rest=rest
	elif piece.side!=0:
		piece.local_driver=drivers[piece.side].affine_inverse()*piece.frame

func _snapshot(id:String,side:int=0,on:bool=false)->Array:
	var host=editor.get_ref()
	var picker=host.picker if host.has_method("set_item") else host.garment_picker
	# A split pair has its own visible renderer. The original hidden pair
	# may already carry the barefoot morph. Keep the actual displayed half
	# and remap it from its original bones, never from its old world position.
	if side!=0 and states.has(id) and states[id].get("halves",{}).has(side):
		var half:Dictionary=states[id].halves[side].duplicate()
		half.frame=fx._frame(side)*half.offset if half.sock else fx._shoe_driver(side)*half.local_driver
		return [half]
	if on and prepared.has(id):return prepared[id].pieces
	if not on:
		var pieces:=_ready_pieces(id,side,picker)
		if not pieces.is_empty():return pieces
	picker.invalidate()
	var fresh:Array=fx.snapshot(picker,id,host.active_model,true,host.wardrobe_state.get(id,false))
	if side!=0 and not fresh.is_empty():
		var drivers:={1:fx._shoe_driver(1),-1:fx._shoe_driver(-1)}
		var bind_pose:Array=fx.stocking_offsets(Transform3D.IDENTITY) if fresh[0].sock else []
		for piece in fresh:_remember_frame(piece,drivers,bind_pose)
	return fresh

func change(id:String,side:int,on:bool,manual:=false)->bool:
	if not eligible(id):return false
	if kind(id)=="tights":side=0
	var host=editor.get_ref()
	if not on and fx.shoe_covers_sock(id,host.active_model,host.wardrobe_state,side):
		if host.has_method("show_shoe_first"):host.show_shoe_first()
		elif host.has_method("set_item"):host.host_ref.get_ref().message(fx.SHOE_FIRST)
		return false
	if wearing(id,side)==on:return true
	# When the last loose piece goes back on, the whole native shoe renderer
	# is already available. Do not resample a second set of skinned meshes.
	if on and states.has(id):
		var remaining:Dictionary=states[id].worn.duplicate()
		remaining[side]=true
		if remaining.values().all(func(value):return value):
			if not _pair(id,true):return false
			fx.reclaim(id);clear_item(id);_notify_edit(host);return true
	var worn_before:bool=host.wardrobe_state.get(id,false)
	if side!=0:_prepare_coverage(id,host.picker if host.has_method("set_item") else host.garment_picker)
	var pieces:=_snapshot(id,side,on)
	var target:Dictionary={}
	for piece in pieces:
		if piece.side==side:target=piece
	if target.is_empty():return false
	if not states.has(id):
		var worn:={}
		for piece in pieces:worn[piece.side]=worn_before
		var halves:={}
		for piece in pieces:
			if piece.side!=0:halves[piece.side]=piece
		states[id]={"worn":worn,"visuals":{},"halves":halves}
	var state:Dictionary=states[id]
	if worn_before and not _pair(id,false):
		clear_item(id);return false
	if not on and fx.effects_active() and not fx.prepare([target]):
		if worn_before:_pair(id,true);clear_item(id)
		return false
	state.worn[side]=on
	_update_coverage(id,state.worn)
	if on and state.worn.values().all(func(v):return v):
		if not _pair(id,true):state.worn[side]=false;return false
		fx.reclaim(id);clear_item(id)
	else:
		for piece in pieces:
			if state.worn.get(piece.side,false):
				if not state.visuals.has(piece.side):state.visuals[piece.side]=_wear_visuals(piece)
			else:_remove_visuals(state,piece.side)
		if on:fx.reclaim_side(id,side)
		elif fx.effects_active():
			fx.drop(id,[target],true)
			if manual and not fx.pending.is_empty():
				var row:Dictionary=fx.pending.back()
				row.manual=true;row.age=0.;row.target_age=0.
	refresh();_notify_edit(host)
	return true

func _notify_edit(host):
	fx._redraw()
	if not restoring and host.has_method("set_item"):
		var drawing=host.host_ref.get_ref()
		if drawing:drawing.commit_pose()

func _wear_visuals(piece:Dictionary)->Array:
	var instances:=[]
	for src in piece.sources:
		var source:MeshInstance3D=src.node
		var original:Mesh=source.mesh
		var mesh:=ArrayMesh.new();mesh.blend_shape_mode=original.blend_shape_mode
		for i in original.get_blend_shape_count():mesh.add_blend_shape(original.get_blend_shape_name(i))
		var arrays:=original.surface_get_arrays(src.surface)
		arrays[Mesh.ARRAY_INDEX]=src.indices
		var flags:int=original.surface_get_format(src.surface)&Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS if original is ArrayMesh else 0
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays,original.surface_get_blend_shape_arrays(src.surface),{},flags)
		var copy:=MeshInstance3D.new();copy.mesh=mesh
		copy.cast_shadow=source.cast_shadow;copy.layers=source.layers
		copy.set_surface_override_material(0,Geometry.visible_material(source.get_active_material(src.surface)))
		copy.transform=source.transform;source.get_parent().add_child(copy)
		var sk=source.get_node_or_null(source.skeleton)
		if sk:copy.skeleton=copy.get_path_to(sk);copy.skin=source.skin
		for i in original.get_blend_shape_count():copy.set_blend_shape_value(i,source.get_blend_shape_value(i))
		copy.custom_aabb=source.custom_aabb.grow(.5)
		source.set_meta("p3_worn_copies",int(source.get_meta("p3_worn_copies",0))+1)
		instances.append({"node":copy,"source":source})
	return instances

func _remove_visuals(state:Dictionary,side:int):
	for row in state.visuals.get(side,[]):
		if is_instance_valid(row.node):row.node.hide();row.node.queue_free()
		if is_instance_valid(row.source):
			var count:=int(row.source.get_meta("p3_worn_copies",1))-1
			if count>0:row.source.set_meta("p3_worn_copies",count)
			else:row.source.remove_meta("p3_worn_copies")
	state.visuals.erase(side)

func clear_item(id:String):
	if not states.has(id):return
	_update_coverage(id,{})
	for side in states[id].visuals.keys():_remove_visuals(states[id],side)
	states.erase(id)
	refresh()

func strip_remaining(id:String)->bool:
	for side in states[id].worn.keys():
		if wearing(id,side) and not change(id,side,false):return false
	return true

func add_buttons(parent:Control,id:String,height:float):
	if not eligible(id) or kind(id)=="tights":return
	var row:=HBoxContainer.new();parent.add_child(row)
	var host=editor.get_ref()
	var named:int=fx._side_hint(id+" "+str(host.active_model.wardrobe_items[id].get("label","")))
	for side in [1,-1]:
		if named!=0 and named!=side:continue
		var b:=Button.new();b.toggle_mode=true;b.custom_minimum_size.y=height;b.size_flags_horizontal=Control.SIZE_EXPAND_FILL
		b.text="左脚" if side==1 else "右脚";b.button_pressed=wearing(id,side)
		row.add_child(b);buttons.append({"ref":weakref(b),"id":id,"side":side})
		b.pressed.connect(func():change(id,side,b.button_pressed);refresh())

func refresh():
	for i in range(buttons.size()-1,-1,-1):
		var row:Dictionary=buttons[i];var b=row.ref.get_ref()
		if not is_instance_valid(b) or b.is_queued_for_deletion():buttons.remove_at(i);continue
		b.set_pressed_no_signal(wearing(row.id,row.side))

func save_partial()->Dictionary:
	var result:={}
	for id in states:
		var mask:=(1 if wearing(id,1) else 0)+(2 if wearing(id,-1) else 0)
		if mask in [1,2]:result[id]=mask
	return result

func restore_partial(saved:Variant):
	for id in states.keys():clear_item(id)
	if not saved is Dictionary:return
	restoring=true
	for id in saved:
		if id is String and int(saved[id]) in [1,2] and eligible(id):
			change(id,1 if int(saved[id])==1 else -1,true)
	restoring=false
