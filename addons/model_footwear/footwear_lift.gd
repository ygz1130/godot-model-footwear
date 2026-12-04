extends RefCounted
## Temporary two-bone adjustment providing space above the floor for the sole.
var chains:Dictionary={}
var edits:Array=[]
var lifts:Dictionary={}
var touched:Dictionary={}
var mirrored:Dictionary={}
var neutral:Dictionary={}
var anatomical:Dictionary={}

func world_bone(sk:Skeleton3D,i:int)->Transform3D:
	if anatomical.has(sk) and anatomical[sk].has(i):return anatomical[sk][i]
	return sk.global_transform*sk.get_bone_global_pose(i)

func _capture(sk:Skeleton3D,ids:Dictionary):
	if neutral.has(sk):return
	var frames:={}
	for bone:int in ids.values():
		frames[bone]=sk.global_transform*sk.get_bone_global_pose(bone)
	for suffix in ["L","R"]:
		for child in sk.get_bone_children(ids["foot"+suffix]):
			frames[child]=sk.global_transform*sk.get_bone_global_pose(child)
	neutral[sk]=frames;anatomical[sk]=frames.duplicate()

func bind(id:String,sk:Skeleton3D,i:int):
	if not chains.has(sk):chains[sk]={}
	chains[sk][id]=i

func unapply():
	for edit in edits:
		var sk:Skeleton3D=edit.sk
		if not is_instance_valid(sk):continue
		# Animation or ragdoll may already have written a newer pose.
		if sk.get_bone_pose(edit.i).is_equal_approx(edit.after):sk.set_bone_pose(edit.i,edit.before)
	edits.clear()
	neutral.clear();anatomical.clear();touched.clear()

func _write(sk:Skeleton3D,i:int,wanted:Transform3D):
	var prev:=sk.get_bone_pose(i)
	sk.set_bone_global_pose(i,wanted)
	edits.append({"sk":sk,"i":i,"before":prev,"after":sk.get_bone_pose(i)})

func reach(side:int,amount:float,pole:Vector3,shift:=Vector3.ZERO,turn:=Vector3.ZERO):
	touched[side]=true
	if amount<.0001 and shift.is_zero_approx() and turn.is_zero_approx():lifts.erase(side);return
	lifts[side]={"y":amount,"pole":pole,"shift":shift,"turn":turn}
	var suffix:="L" if side==1 else "R"
	for sk:Skeleton3D in chains:
		if not is_instance_valid(sk):continue
		var ids:Dictionary=chains[sk]
		if not ids.has("thigh"+suffix) or not ids.has("shin"+suffix) or not ids.has("foot"+suffix):continue
		var thigh:int=ids["thigh"+suffix];var shin:int=ids["shin"+suffix];var ankle:int=ids["foot"+suffix]
		var swapped:=mirrored.has(sk) and ids.size()==6
		if swapped:_capture(sk,ids)
		var h:=world_bone(sk,thigh);var k:=world_bone(sk,shin);var a:=world_bone(sk,ankle)
		var upper:=k.origin-h.origin;var lower:=a.origin-k.origin
		var l1:=upper.length();var l2:=lower.length()
		if l1<.001 or l2<.001:continue
		var target:=a.origin+shift+Vector3.UP*amount
		# A stretched diagonal leg can still raise its heel by bringing it
		# horizontally closer to the hip. A radial clamp used to discard
		# part of the vertical clearance and bury long boots in the floor.
		var reach_max:=l1+l2-.00001
		var dy:=clampf(target.y-h.origin.y,-reach_max,reach_max)
		var horizontal:=(target-h.origin).slide(Vector3.UP)
		var allowed:=sqrt(maxf(0.,reach_max*reach_max-dy*dy))
		target=h.origin+Vector3.UP*dy+horizontal.limit_length(allowed)
		var axis:=(target-h.origin).normalized()
		var span:=clampf(target.distance_to(h.origin),absf(l1-l2)+.00001,l1+l2-.00001)
		var along:=(span*span+l1*l1-l2*l2)/(2.*span)
		var bend:=upper.slide((a.origin-h.origin).normalized()).slide(axis)
		var preferred:=pole.slide(axis)
		if bend.length()<l1*.065:bend=preferred
		if bend.length_squared()<.00001:bend=Vector3.BACK.slide(axis)
		if bend.length_squared()<.00001:bend=Vector3.RIGHT.slide(axis)
		var knee:=h.origin+axis*along+bend.normalized()*sqrt(maxf(0.,l1*l1-along*along))
		var foot:=h.origin+axis*span
		var inv:=sk.global_transform.affine_inverse()
		var thigh_pose:=Transform3D(Basis(Quaternion(upper.normalized(),(knee-h.origin).normalized()))*h.basis,h.origin)
		var shin_pose:=Transform3D(Basis(Quaternion(lower.normalized(),(foot-knee).normalized()))*k.basis,knee)
		var orient:=a.basis
		if turn.length_squared()>.00000001:orient=Basis(turn.normalized(),turn.length())*orient
		var ankle_pose:=Transform3D(orient,foot)
		if not swapped:
			_write(sk,thigh,inv*thigh_pose);_write(sk,shin,inv*shin_pose);_write(sk,ankle,inv*ankle_pose)
			continue
		# Some imported skins carry left-leg vertices on right-named joints.
		# Apply the selected leg's world-space delta to its actual skin drivers,
		# around the selected knee/ankle, keeping the other visible leg still.
		var other:="R" if side==1 else "L"
		var wanted:=[thigh_pose,shin_pose,ankle_pose]
		var labels:=["thigh","shin","foot"]
		for j in 3:
			var logical:int=ids[labels[j]+suffix];var driver:int=ids[labels[j]+other]
			var motion:Transform3D=wanted[j]*neutral[sk][logical].affine_inverse()
			anatomical[sk][logical]=wanted[j]
			_write(sk,driver,inv*motion*neutral[sk][driver])
			if j==2:
				for child in sk.get_bone_children(logical):
					anatomical[sk][child]=motion*neutral[sk][child]


func ease_back(delta:float)->bool:
	for side:int in lifts.keys():
		if not touched.has(side):
			var state:Dictionary=lifts[side]
			reach(side,move_toward(state.y,0.,delta*.62),state.pole,state.shift.move_toward(Vector3.ZERO,delta*.85),state.turn.move_toward(Vector3.ZERO,delta*1.9))
	return not lifts.is_empty()

func clear():
	unapply();lifts.clear()
