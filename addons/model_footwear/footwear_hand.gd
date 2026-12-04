extends RefCounted
var fx
var contact:Dictionary={}
var pointer:=-99
var start:=Vector2.ZERO
var screen:=Vector2.ZERO
var camera:Camera3D
var held:RigidBody3D
var grip:=Vector3.ZERO
var depth:=0.
var dragged:=false
var changing:=false
var last_tap:=-1000
var pull_dir:=Vector2.DOWN
var pull_length:=60.
var last_free_screen:=Vector2.ZERO
var free_offset:=Vector3.ZERO
var grip_settle:=0.
var tracking_free:=false
var origin_age:=0.
var picked_direction:=false
var grip_path:=PackedVector3Array()

func near_feet(manager,cam:Camera3D,pixel:Vector2)->bool:
	if manager.bindings.size()!=6:return false
	for suffix in ["L","R"]:
		var ankle:Vector3=manager._point("foot"+suffix)
		if cam.is_position_behind(ankle):continue
		var a:=cam.unproject_position(ankle)
		var b:=cam.unproject_position(manager._point("shin"+suffix))
		var radius:=maxf(17.,cam.unproject_position(ankle+cam.global_basis.x*manager._point("shin"+suffix).distance_to(ankle)*.65).distance_to(a))
		if Geometry2D.get_closest_point_to_segment(pixel,a,b+Vector2(.0001,0.)).distance_to(pixel)<=radius:return true
		var thigh:=cam.unproject_position(manager._point("thigh"+suffix))
		if Geometry2D.get_closest_point_to_segment(pixel,b,thigh+Vector2(.0001,0.)).distance_to(pixel)<=radius:return true
	return false

func find_hit(cam:Camera3D,pixel:Vector2,managers:Array,include_off:=true)->Dictionary:
	var origin:=cam.project_ray_origin(pixel);var ray:=cam.project_ray_normal(pixel)
	var best:Dictionary={}
	var blocked:Dictionary={}
	for manager in managers:
		if not is_instance_valid(manager) or not near_feet(manager,cam,pixel):continue
		var host=manager.split.editor.get_ref()
		var picker=host.picker if host.has_method("set_item") else host.garment_picker
		for part in picker.parts:
			if not manager.split.eligible(part.control):continue
			var owners:=PackedByteArray()
			var wanted:=0
			if not include_off and manager.split.states.has(part.control) and manager.split.kind(part.control)!="tights":
				var worn:Dictionary=manager.split.states[part.control].worn
				if not worn.values().has(true):continue
				if not worn.get(1,false) or not worn.get(-1,false):
					wanted=1 if worn.get(1,false) else -1
					owners=manager.split.ownership(part,picker)
			var hit:Dictionary=picker._hit(part,origin,ray,owners,wanted)
			if hit.is_empty():continue
			var side:int=manager.split.hit_side(hit,picker)
			var wearing:bool=manager.split.wearing(part.control,side)
			if not wearing and not include_off:continue
			if wearing and not manager.split.states.has(part.control) and not picker._surface_visible(part):continue
			if wearing and manager.shoe_covers_sock(part.control,host.active_model,host.wardrobe_state,side):
				if hit.distance<blocked.get("distance",INF):
					hit.side=side;hit.manager=manager;hit.wearing=true;blocked=hit
				continue
			if hit.distance>=best.get("distance",INF):continue
			hit.side=side;hit.manager=manager;hit.wearing=wearing;best=hit
	# Attached props do not participate in world collisions. Pick their current
	# deformed bounds explicitly, including a cuff parked below its old surface.
	for manager in managers:
		for row in manager.pending:
			if not row.get("manual",false):continue
			var tr:Transform3D=row.body.global_transform
			var box:AABB=row.get("pick_bounds",row.worn)
			if row.sock and not row.get("rig_loose",false):
				var unposed:=box
				for bone in row.stocking_rig.get_bone_count():
					var skin_pose:Transform3D=row.stocking_rig.get_bone_global_pose(bone)
					box=box.merge(skin_pose*unposed)
			var local_hit=box.grow(.004).intersects_ray(tr.affine_inverse()*origin,tr.basis.inverse()*ray)
			if local_hit==null:continue
			var host=manager.split.editor.get_ref()
			var picker=host.picker if host.has_method("set_item") else host.garment_picker
			for surface in row.visual.mesh.get_surface_count():
				var piece:Dictionary={"node":row.visual,"surface":surface,"control":row.item}
				var key:=str(row.visual.get_instance_id())+"/"+str(surface)
				if row.get("pick_tick",-1)!=Engine.get_physics_frames():picker.cache.erase(key)
				var surface_hit:Dictionary=picker._hit(piece,origin,ray)
				if surface_hit.is_empty() or surface_hit.distance>best.get("distance",INF)+.001:continue
				best={"control":row.item,"side":row.side,"body":row.body,"row":row,"manager":manager,"wearing":false,"distance":surface_hit.distance,"position":surface_hit.position}
			row.pick_tick=Engine.get_physics_frames()
	if best.is_empty():best=blocked
	if not managers.is_empty():
		var query:=PhysicsRayQueryParameters3D.create(origin,origin+ray*24.,8)
		var floor_hit:=cam.get_world_3d().direct_space_state.intersect_ray(query)
		if not floor_hit.is_empty() and floor_hit.collider.has_meta("wear_item"):
			var body:RigidBody3D=floor_hit.collider
			var d:=origin.distance_to(floor_hit.position)
			if body.get_parent() in managers and d<best.get("distance",INF):
				best={"control":body.get_meta("wear_item"),"side":body.get_meta("wear_side"),"body":body,"wearing":false,"manager":body.get_parent(),"distance":d,"position":floor_hit.position}
	if not best.is_empty():
		var obstacle:=PhysicsRayQueryParameters3D.create(origin,origin+ray*maxf(.001,best.distance-.045),1)
		var front:=cam.get_world_3d().direct_space_state.intersect_ray(obstacle)
		if not front.is_empty():
			var host=best.manager.split.editor.get_ref()
			# Use visible geometry for bulky limb colliders that enclose the shoe.
			if not host.has_method("_is_body_hit") or not host._is_body_hit(front):return {}
			var picker=host.picker if host.has_method("set_item") else host.garment_picker
			for part in picker.occluders:
				if not picker._surface_visible(part):continue
				var nearer:Dictionary=picker._hit(part,origin,ray)
				if not nearer.is_empty() and nearer.distance+.015<best.distance:return {}
	return best

func visible_first(cam:Camera3D,pixel:Vector2,managers:Array)->Dictionary:
	var hit:=find_hit(cam,pixel,managers,false)
	return find_hit(cam,pixel,managers,true) if hit.is_empty() else hit

func begin(cam:Camera3D,pixel:Vector2,id:int,managers:Array)->bool:
	if not fx.hand_enabled:return false
	if pointer!=-99:cancel();return false
	var hit:=visible_first(cam,pixel,managers)
	if hit.is_empty():return false
	pointer=id;camera=cam;start=pixel;screen=pixel;contact=hit
	depth=maxf(.02,-(cam.global_transform.affine_inverse()*hit.position).z)
	if hit.has("body"):held=hit.body;grip=held.to_local(hit.position)
	dragged=false;tracking_free=false;free_offset=Vector3.ZERO;picked_direction=false;origin_age=0.
	if hit.has("row"):configure_pull(hit.row,true)
	return true

func configure_pull(row:Dictionary,resume:bool):
	var f:Transform3D=contact.manager._anchor(row)
	var scale:float=row.length
	if row.sock:scale=maxf(scale,(row.worn.size.y+row.worn.size.z*.65)*1.28/.82)
	var screen_scale:=camera.unproject_position(contact.position+camera.global_basis.x*scale).distance_to(camera.unproject_position(contact.position))
	pull_length=maxf(32.,screen_scale)
	var outward:Vector3=row.toe_axis if row.sock and row.side!=0 else Vector3(0.,-.35,float(row.collar.toe_sign) if not row.sock else 1.).normalized()
	var phase:=smoothstep(.20,.64,float(row.age))
	var direction:Vector3=f.basis*Vector3.DOWN.lerp(outward,phase).normalized()
	var along:=camera.unproject_position(contact.position+direction*scale)-camera.unproject_position(contact.position)
	pull_dir=along.normalized() if along.length()>3. else Vector2.DOWN
	origin_age=row.age if resume else 0.
	grip_path.clear()
	if not resume and not row.sock:
		for step in 21:
			var station:Transform3D=row.collar.sample(step/20.)[0]
			grip_path.append(f*station*grip)
	# On a new grip use the removal direction in this pose and camera.
	# An end-on view has no readable tangent; recover the stored local gesture.
	if row.sock and resume and not row.has("entry_transform"):
		# Keep the signed stroke across grips. Reproject it only when the
		# camera or the wearer's leg has moved since the grip began.
		if row.has("sock_stroke"):
			var basis:Basis=contact.manager._frame(row.stroke_side).basis
			var local:Vector3=basis*row.sock_stroke
			var projected:=Vector2(local.dot(camera.global_basis.x),-local.dot(camera.global_basis.y))
			if projected.length()>.20:pull_dir=projected.normalized()
		elif row.has("gesture_world"):
			var world:Vector3=row.gesture_world
			var projected:=Vector2(world.dot(camera.global_basis.x),-world.dot(camera.global_basis.y))
			if projected.length()>.20:pull_dir=projected.normalized()
	elif resume and along.length()<maxf(4.,screen_scale*.12) and row.has("gesture_local"):
		var p:=camera.unproject_position(contact.position+f.basis*row.gesture_local*scale)-camera.unproject_position(contact.position)
		if p.length()>4.:pull_dir=p.normalized()
	picked_direction=resume
	row.parked=false

func _reachable_progress(progress:float)->float:
	if grip_path.is_empty() or progress<.16 or progress>=1.:return progress
	var first:=camera.unproject_position(grip_path[0])
	var previous:=first
	var nearest:=INF;var station:=0.
	for i in range(1,grip_path.size()):
		var next:=camera.unproject_position(grip_path[i])
		var segment:=next-previous
		if segment.length_squared()>1.:
			var along:=clampf((screen-previous).dot(segment)/segment.length_squared(),0.,1.)
			var error:=screen.distance_to(previous+segment*along)
			if error<nearest:
				nearest=error;station=.84*(i-1+along)/(grip_path.size()-1)
		previous=next
	# Follow an attainable grip directly. A transverse pull still peels the
	# heel free, with only the bounded compliance supplied by the leg.
	var window:=maxf(6.,pull_length*.075)
	var weight:=(1.-smoothstep(window*.25,window,nearest))*smoothstep(.16,.25,progress)*smoothstep(.12,.20,station)
	return lerpf(progress,station,weight)

func move(pixel:Vector2):
	if pointer==-99:return
	screen=pixel
	if not dragged:
		if start.distance_to(screen)<clampf(camera.get_viewport().get_visible_rect().size.y*.007,5.,11.):return
		dragged=true;last_tap=-1000
		if not is_instance_valid(held):
			if not contact.wearing:return
			var manager=contact.manager
			changing=true
			var ok:bool=manager.split.change(contact.control,contact.side,false,true)
			changing=false
			if not ok:return
			for row in manager.pending:
				if row.item!=contact.control or row.side!=contact.side:continue
				held=row.body;grip=held.to_local(contact.position)
				configure_pull(row,false)
				break
		if is_instance_valid(held):
			fx.set_physics_process(true);held.sleeping=false
			held.set_meta("footwear_in_hand",true)
	if not is_instance_valid(held) or not held.freeze:return
	var displacement:=screen-start
	for row in contact.manager.pending:
		if row.body!=held:continue
		if not picked_direction:
			pull_dir=displacement.normalized()
			row.gesture_world=(camera.global_basis.x*pull_dir.x-camera.global_basis.y*pull_dir.y).normalized()
			if row.sock:
				var side:int=row.side
				if side==0:
					var a:Vector3=contact.manager._point("shinL")
					var b:Vector3=contact.manager._point("shinR")
					side=1 if contact.position.distance_squared_to(a)<contact.position.distance_squared_to(b) else -1
				row.stroke_side=side
				row.sock_stroke=contact.manager._frame(side).basis.inverse()*row.gesture_world
			picked_direction=true
		var previous:float=row.target_age
		var progress:=origin_age+displacement.dot(pull_dir)*1.28/pull_length
		if not row.sock:
			# Measure distance from the fitted position so turning the gesture
			# advances the shoe, while retracing the gesture slips it back on.
			var radial:=pull_dir*origin_age+displacement*(1.28/pull_length)
			progress=radial.length()
			if origin_age>0. and radial.dot(pull_dir)<=0. and absf(radial.cross(pull_dir))<.06:
				progress=0.
			if progress>.03:
				var heading:=radial.normalized()
				row.gesture_world=(camera.global_basis.x*heading.x-camera.global_basis.y*heading.y).normalized()
		if row.has("gesture_world"):row.gesture_local=contact.manager._anchor(row).basis.inverse()*row.gesture_world
		if not row.sock:progress=_reachable_progress(progress)
		elif progress<(.005 if row.side==0 else .035) and displacement.dot(pull_dir)<0.:progress=0.
		row.target_age=clampf(progress,0.,maxf(1.80,origin_age+.28))
		if row.get("refitting",false) and row.target_age>previous+.001:row.refitting=false
		if not row.sock:
			row.hand_grip=grip
			row.hand_goal=camera.project_position(screen,depth)
			row.hand_ray=camera.project_ray_normal(screen)
		break

func physics_step(delta:float)->bool:
	if not dragged or not is_instance_valid(held) or held.is_queued_for_deletion():return false
	if held.freeze:return true
	var dock_target:Variant=null
	if contact.has("body") and not contact.has("row") and held.has_meta("fit_path"):
		var row:Dictionary=held.get_meta("fit_path")
		var anchor:Transform3D=contact.manager._anchor(row)
		var entry:Transform3D=anchor*row.exit_local
		var radius:float=maxf(.035,float(row.length)*.70)
		var entry_grip:=entry*grip
		var px:=camera.unproject_position(entry_grip)
		var size:=camera.unproject_position(entry_grip+camera.global_basis.x*radius).distance_to(px)
		var foot_px:=camera.unproject_position(anchor.origin)
		var aiming_at_foot:=screen.distance_to(foot_px)<maxf(18.,size) and start.distance_to(foot_px)>screen.distance_to(foot_px)+8.
		var aiming_at_entry:=screen.distance_to(px)<maxf(18.,size) and start.distance_to(px)>screen.distance_to(px)+8.
		var docking:=start.distance_to(screen)>12. and (aiming_at_foot or aiming_at_entry)
		if docking:
			# Players aim at the foot itself. Use a physical spring to bring
			# the piece to the clear side of the toes before reverse fitting.
			dock_target=entry_grip
		# The grounded toe can be below the collision proxy of a resting leg.
		# Blend from the actual held transform when the prop reaches that foot.
		var grasp:=held.to_global(grip)
		var at_foot:=aiming_at_foot and grasp.distance_to(anchor.origin)<maxf(radius,row.length*.95)
		var at_entry:=grasp.distance_to(entry_grip)<radius
		if docking and not at_entry and grasp.distance_to(entry_grip)<radius+float(held.get_meta("wear_size")):
			# The leading edge can reach the foot before the point held by the player.
			var collider:CollisionShape3D=held.get_child(1)
			if collider.shape is ConvexPolygonShape3D:
				var local_target:=collider.to_local(entry_grip)
				for support:Vector3 in collider.shape.points:
					if support.distance_squared_to(local_target)<=radius*radius:
						at_entry=true;break
		if docking and (at_entry or at_foot):
			contact.manager.begin_refit(row)
			tracking_free=false
			contact.row=row;contact.position=held.to_global(grip);start=screen
			configure_pull(row,true)
			var out:=camera.unproject_position(entry_grip)-camera.unproject_position(anchor.origin)
			if out.length()>4.:pull_dir=out.normalized()
			row.gesture_world=(camera.global_basis.x*pull_dir.x-camera.global_basis.y*pull_dir.y).normalized()
			return true
	if not tracking_free:
		var from_rail:=contact.has("row") or not contact.has("body")
		if from_rail and held.get_meta("fit_path").sock and held.get_child(1).shape is ConvexPolygonShape3D:
			var nearest:=INF;var surface_grip:=grip
			for p:Vector3 in held.get_child(1).shape.points:
				var distance:=p.distance_squared_to(grip)
				if distance<nearest:nearest=distance;surface_grip=p
			grip=surface_grip
		tracking_free=true
		grip_settle=.14 if from_rail and not held.get_meta("fit_path").sock else 0.
		last_free_screen=screen
		free_offset=Vector3.ZERO
		if from_rail:
			# The original cuff can be a full shin away from the rolled sock.
			# Start a relative drag at the released surface for this gesture.
			var released_grip:=held.to_global(grip)
			depth=maxf(.02,-camera.to_local(released_grip).z)
			free_offset=released_grip-camera.project_position(screen,depth)
	elif not free_offset.is_zero_approx() and not held.get_meta("fit_path").sock:
		var hand_travel:=camera.project_position(screen,depth).distance_to(camera.project_position(last_free_screen,depth))
		free_offset=free_offset.move_toward(Vector3.ZERO,minf(hand_travel,delta*.75))
		last_free_screen=screen
	# The physics server can contribute an additional angular impulse on
	# unfreezing the collider. Dampen only the first held frames, never a toss.
	if grip_settle>0.:
		var turn_limit:=lerpf(1.35,6.,smoothstep(.0,.14,.14-grip_settle))
		held.angular_velocity=held.angular_velocity.limit_length(turn_limit)
		grip_settle=maxf(0.,grip_settle-delta)
	var point:=held.to_global(grip)
	var target:Vector3=camera.project_position(screen,depth)+free_offset if dock_target==null else dock_target
	# Preserve lateral travel when the drag plane meets the floor.
	target.y=maxf(.014,target.y)
	var arm:=point-held.global_transform*held.center_of_mass
	var error:=target-point
	var accel:=(error*220.-held.linear_velocity*27.+Vector3.UP*float(ProjectSettings.get_setting("physics/3d/default_gravity"))).limit_length(55.)
	held.sleeping=false
	held.apply_central_force(accel*held.mass)
	# Let the grip turn the shoe without letting a long lever fling its toe.
	if arm.length_squared()>.00001:
		var desired:=arm.cross(error)/maxf(.002,arm.length_squared())
		var angular:=(desired*24.-held.angular_velocity*5.).limit_length(22.)
		var inverse_inertia:=held.get_inverse_inertia_tensor()
		if absf(inverse_inertia.determinant())>.00001:held.apply_torque(inverse_inertia.inverse()*angular)
	fx._redraw()
	return true

func finish(pixel:Vector2,canceled:=false):
	if pointer==-99 or changing:return
	var hit:=contact.duplicate()
	var body:=held;var was_dragged:=dragged;var cam:=camera
	if is_instance_valid(body):
		var guide:=body.get_node_or_null("HeldShoeMouth")
		if guide:guide.hide()
	reset()
	if not is_instance_valid(hit.get("manager")):return
	var manager=hit.manager
	if was_dragged and is_instance_valid(body) and not body.is_queued_for_deletion():
		if not body.freeze:manager.track_landing(body)
		if body.freeze:
			for row in manager.pending:
				if row.body!=body:continue
				# Finish the last pointer displacement, then stay at that station.
				row.parked=true;row.erase("hand_goal")
				if row.target_age<=.001 and not canceled and row.age<=.012:manager.split.change(hit.control,hit.side,true)
				break

	elif not was_dragged and not canceled:
		var now:=Time.get_ticks_msec()
		if now-last_tap<=360:
			var tap:=visible_first(cam,pixel,[manager])
			if not tap.is_empty():manager.split.change(tap.control,tap.side,not manager.split.wearing(tap.control,tap.side))
			last_tap=-1000
		else:last_tap=now

func cancel():
	if not changing:finish(screen,true);last_tap=-1000
func reset():
	if is_instance_valid(held) and held.has_meta("footwear_in_hand"):held.remove_meta("footwear_in_hand")
	pointer=-99;contact={};held=null;camera=null;tracking_free=false;dragged=false
