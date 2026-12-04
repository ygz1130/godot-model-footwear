extends RefCounted
## Measurements use shoe-local metres, with the toe towards +Z.
const SPOKES:=20
const STOPS:=36
var rim:=PackedVector3Array()
var center:=Vector3.ZERO
var tilt:=0.
var polar_eye:=Vector2.ZERO
var bounds:AABB
var foot:=PackedVector3Array()
var poses:Array[Transform3D]=[]
var flex:=PackedFloat32Array()
var source:=""
var clear_fraction:=1.
var open_back:=false
var peeled:=false
var adaptive:=false
var largest_residual:=0.
var residual_at:=0.

func fit_rim(bucket:Dictionary):
	bounds=bucket.bounds
	# A ray in each vertical half-plane finds the inner lip visible from inside
	# the heel cup. This works on closed and double-walled meshes and across UV seams.
	var eye:=Vector3(0.,bounds.position.y+bounds.size.y*.30,0.)
	var min_r:=bounds.size.x*.19
	for i in SPOKES:
		var dir:=Vector2.from_angle(TAU*i/SPOKES)
		var best:=-INF;var best_p:=eye
		for surf in bucket.surfaces:
			var points:PackedVector3Array=surf.arrays[Mesh.ARRAY_VERTEX]
			var ids:PackedInt32Array=surf.arrays[Mesh.ARRAY_INDEX]
			for k in range(0,ids.size(),3):
				var a:=points[ids[k+2]]
				for j in 3:
					var b:=points[ids[k+j]]
					var da:=dir.cross(Vector2(a.x-eye.x,a.z-eye.z))
					var db:=dir.cross(Vector2(b.x-eye.x,b.z-eye.z))
					if (da<0.)!=(db<0.):
						var p:=a.lerp(b,da/(da-db))
						var d:=dir.dot(Vector2(p.x-eye.x,p.z-eye.z))
						if d>=min_r:
							var elevation:=(p.y-eye.y)/d
							if elevation>best:best=elevation;best_p=p
					a=b
		if best==-INF:
			# Open straps can have an unobstructed sector.
			var d:=bounds.size.x*.41
			best_p=Vector3(eye.x+dir.x*d,bounds.position.y+bounds.size.y*.68,eye.z+dir.y*d)
		rim.append(best_p);center+=best_p
	center/=SPOKES
	var rim_box:=AABB(rim[0],Vector3.ZERO)
	for v in rim:rim_box=rim_box.expand(v)
	if rim_box.size.y>bounds.size.z*.28 or rim_box.size.x<bounds.size.x*.5:
		_fit_shaft_section(bucket)
	var sum:=0.;var zz:=0.
	for p in rim:sum+=(p.y-center.y)*(p.z-center.z);zz+=(p.z-center.z)*(p.z-center.z)
	tilt=clampf(sum/maxf(zz,.000001),-.75,.75)

func _fit_shaft_section(bucket:Dictionary,fit_sample:=false):
	# Decorations and laces can win a vertical ray far below the actual cuff.
	# Trace horizontal triangle intersections and use the top complete sleeve.
	var best:=rest_excess() if fit_sample else INF
	for fraction:float in [.97,.94,.89,.83,.76,.68,.58,.50]:
		var y:=bounds.position.y+bounds.size.y*fraction
		var segments:=PackedVector2Array()
		for surf in bucket.surfaces:
			var points:PackedVector3Array=surf.arrays[Mesh.ARRAY_VERTEX]
			var ids:PackedInt32Array=surf.arrays[Mesh.ARRAY_INDEX]
			for k in range(0,ids.size(),3):
				var a:=points[ids[k+2]]
				for j in 3:
					var b:=points[ids[k+j]]
					if (a.y<y)!=(b.y<y):
						var v:=a.lerp(b,(y-a.y)/(b.y-a.y))
						segments.append(Vector2(v.x,v.z))
					a=b
		if segments.size()<8:continue
		var rect:=Rect2(segments[0],Vector2.ZERO)
		for v in segments:rect=rect.expand(v)
		if rect.size.x<bounds.size.x*.52 or rect.size.y<bounds.size.x*.55:continue
		var eye:=rect.get_center()
		var ring:=PackedVector3Array()
		for j in SPOKES:
			var dir:=Vector2.from_angle(TAU*j/SPOKES)
			var far:=-INF
			for k in range(0,segments.size(),2):
				var a:=segments[k]-eye;var b:=segments[k+1]-eye
				var da:=dir.cross(a);var db:=dir.cross(b)
				if (da<0.)!=(db<0.):far=maxf(far,dir.dot(a.lerp(b,da/(da-db))))
			if far<bounds.size.x*.18:break
			var v:=eye+dir*far;ring.append(Vector3(v.x,y,v.y))
		if ring.size()==SPOKES:
			var prior:=rim;var old_eye:=polar_eye;var old_center:=center;var old_tilt:=tilt
			rim=ring;polar_eye=eye;center=Vector3(eye.x,y,eye.y);tilt=0.
			if not fit_sample:return
			var miss:=rest_excess()
			if miss<best:
				best=miss
				if best<.001:return
			else:
				rim=prior;polar_eye=old_eye;center=old_center;tilt=old_tilt

func rest_excess()->float:
	var n:=Vector3(0.,1.,-tilt).normalized()
	var cut:=_section(n,n.dot(center))
	if cut.is_empty():return INF
	var poly:=_polygon(0.)
	var miss:=0.
	for j in poly.size():
		var a:=poly[j];var normal:=(poly[(j+1)%poly.size()]-a).orthogonal().normalized()
		if normal.dot(a)<0.:normal=-normal
		for v in cut:miss=maxf(miss,normal.dot(Vector2(v.x-center.x,v.z-center.z)-a))
	return miss

func stretch(p:Vector3)->Vector3:
	var a:=fposmod(atan2(p.z-polar_eye.y,p.x-polar_eye.x),TAU)*SPOKES/TAU
	var lip:=rim[floori(a)%SPOKES].lerp(rim[(floori(a)+1)%SPOKES],fmod(a,1.))
	var sole:=bounds.position.y+bounds.size.y*.13
	var band:=smoothstep(sole,maxf(sole+.003,lip.y-.004),p.y)
	var dist:=Vector2(p.x,p.z).length()-Vector2(lip.x,lip.z).length()
	band*=1.-smoothstep(bounds.size.z*.04,bounds.size.z*.28,dist)
	if open_back or source=="estimated" or bounds.size.y<bounds.size.z*.25 or bounds.size.y>bounds.size.z*1.75:
		return p+Vector3((p.x-center.x)*.65,0.,(p.z-center.z)*.98)*band
	# Keep the sole and toe box stable. Let the collar open into the narrower
	# waist of the last, with less displacement at its outermost edges.
	var span:=bounds.size.z
	var width:=bounds.size.x
	var wide:=smoothstep(.59,.68,width/span)
	var low:=1.-smoothstep(.46,.57,bounds.size.y/span)
	var level:=(p.y-bounds.position.y)/bounds.size.y
	var front:=1. if bounds.get_center().z>=polar_eye.y else -1.
	var along:=front*(p.z-polar_eye.y)/span
	var narrow:=(1.-low)*(1.-smoothstep(.38,.48,width/span))
	var wall:=smoothstep(.085,.32-.12*narrow,level)
	var cuff:=1.-smoothstep(.18+.21*narrow,.49+.095*narrow,along)
	var lateral:=(p.x-center.x)
	var tall:=smoothstep(.82,1.,bounds.size.y/span)
	var room:=maxf(0.,width*(.532+.011*wide+.044*narrow)-absf(p.x-bounds.get_center().x))
	var dx:=signf(lateral)*minf(absf(lateral)*(.46+.23*wide+.17*narrow),room*.95)*wall*cuff
	var vamp:=smoothstep(-.21,-.025,along)
	var lift:=low*span*(.14-.04*smoothstep(.04,.25,along))*smoothstep(.16,.48,level)*vamp*(1.-smoothstep(.26,.50,along))
	var sink:=wide*span*.10*smoothstep(.08,.15,level)*(1.-smoothstep(.17,.36,level))
	var dz:=clampf(front*(p.z-center.z)*(1.10-.89*low-.51*wide),-span*lerpf(.11+.18*tall+.045*narrow,.097,wide),span*(.14+.16*tall+.13*narrow))
	return p+Vector3(dx,lift-sink,front*dz*band*lerpf(cuff,1.,tall))

func peel_upper(p:Vector3)->Vector3:
	# Rotate the rear quarter away from the ankle. Fade into the toe box
	# and outsole, so a thick high-top cannot turn into a flat open box.
	var h:=smoothstep(bounds.position.y+bounds.size.y*.12,center.y,p.y)
	var along:=clampf((p.z-bounds.position.z)/bounds.size.z,0.,1.)
	var pivot:=Vector3(center.x,bounds.position.y+bounds.size.y*.18,center.z)
	var relative:=p-pivot
	var rear:=1.-smoothstep(.22,.74,along)
	var pitch:=-deg_to_rad(24.)*h*rear
	var moved:=pivot+Basis(Vector3.RIGHT,pitch)*relative
	var flare:=clampf((p.x-center.x)/maxf(bounds.size.x*.36,.002),-1.,1.)
	moved.x+=flare*bounds.size.x*.19*h
	moved.z+=bounds.size.z*.10*h*smoothstep(.45,.78,along)
	return moved

# The last blend shape opens an elastic throat for composite boots whose
# decorative straps make the first measured aperture too narrow.
func open_throat(p:Vector3)->Vector3:
	var a:=atan2(p.z-polar_eye.y,p.x-polar_eye.x)
	var station:=fposmod(a,TAU)*SPOKES/TAU
	var lip:=rim[floori(station)%SPOKES].lerp(rim[(floori(station)+1)%SPOKES],fmod(station,1.))
	var floor_y:=minf(bounds.position.y+bounds.size.y*.08,lip.y-.002)
	var weight:=smoothstep(floor_y,lip.y,p.y)
	var reach:=Vector2(cos(a)*bounds.size.x*.81,sin(a)*bounds.size.z*.94)
	var delta:=Vector2(center.x,center.z)+reach-Vector2(lip.x,lip.z)
	var distance:=Vector2(p.x-lip.x,p.z-lip.z).length()
	weight*=1.-smoothstep(bounds.size.z*.10,bounds.size.z*.62,distance)
	return p+Vector3(delta.x,tilt*delta.y,delta.y)*weight

func opened(p:Vector3)->Vector3:
	if adaptive:return open_throat(p)
	return peel_upper(p) if peeled else stretch(p)

func shape_index()->int:
	return 2 if adaptive else (1 if peeled else 0)

static func capture_parts(picker,parts:Array,side:=0)->Array:
	var samples:=[]
	for part in parts:
		var geo:Dictionary=picker.posed(part,false)
		var owners:=PackedByteArray()
		if side!=0:owners=picker.app_ref.get_ref().footwear.split.ownership(part,picker)
		samples.append({"vertices":geo.vertices,"indices":geo.indices,"owners":owners})
	return samples

func _sample_parts(samples:Array,frame:Transform3D,side:=0):
	var inv:=frame.affine_inverse()
	var zone:=bounds.grow(bounds.size.x*.06)
	zone.size.y+=bounds.size.z*.16
	for geo:Dictionary in samples:
		var pts:PackedVector3Array=geo.vertices
		var idx:PackedInt32Array=geo.indices
		var count:=idx.size() if not idx.is_empty() else pts.size()
		var owners:PackedByteArray=geo.owners
		var local:=PackedVector3Array();local.resize(pts.size())
		var inside:=PackedByteArray();inside.resize(pts.size())
		for i in pts.size():
			local[i]=inv*pts[i]
			inside[i]=1 if zone.has_point(local[i]) else 0
		for i in range(0,count,3):
			if not owners.is_empty() and (owners[i/3]!=0)!=(side==1):continue
			var a:=i if idx.is_empty() else idx[i]
			var b:=i+1 if idx.is_empty() else idx[i+1]
			var c:=i+2 if idx.is_empty() else idx[i+2]
			var contain:int=inside[a]+inside[b]+inside[c]
			if contain==3:
				foot.append(local[a]);foot.append(local[b]);foot.append(local[c]);continue
			var lo:=local[a].min(local[b]).min(local[c]);var hi:=local[a].max(local[b]).max(local[c])
			if not AABB(lo,hi-lo).intersects(zone):continue
			var poly:=PackedVector3Array([local[a],local[b],local[c]])
			for axis in 3:
				for sign_axis in [-1,1]:
					if poly.is_empty():break
					var limit:float=zone.end[axis] if sign_axis>0 else zone.position[axis]
					var next:=PackedVector3Array();var prev:Vector3=poly[-1]
					for v in poly:
						var d:float=(v[axis]-limit)*sign_axis
						var before:float=(prev[axis]-limit)*sign_axis
						if (d<0.)!=(before<0.):next.append(prev.lerp(v,before/(before-d)))
						if d<=0.:next.append(v)
						prev=v
					poly=next
			for j in range(1,poly.size()-1):
				foot.append(poly[0]);foot.append(poly[j]);foot.append(poly[j+1])

static func stocking_samples(picker,side:int)->Array:
	var socks:=[]
	var owner=picker.app_ref.get_ref()
	for part in picker.parts:
		var name:=str(part.control)+" "+str(owner.active_model.wardrobe_items.get(part.control,{}).get("label",""))
		if owner.footwear and owner.footwear.split.states.has(part.control):
			if not owner.footwear.split.wearing(part.control,side):continue
		elif not picker._surface_visible(part):continue
		for word in ["sock","stocking","tights","靴下","袜","ソックス","タイツ"]:
			if word in name.to_lower():socks.append(part);break
	return capture_parts(picker,socks,side)

func measure_foot(picker,frame:Transform3D,side:int):
	measure_samples(stocking_samples(picker,side),frame,side,picker)

func measure_samples(samples:Array,frame:Transform3D,side:int,picker=null,exposed:Array=[]):
	foot.clear()
	_sample_parts(samples,frame,side)
	source="stocking"
	if foot.size()<30 and picker!=null:
		foot.clear();_sample_parts(capture_parts(picker,picker.occluders),frame);source="foot"
	elif foot.size()<30 and not exposed.is_empty():
		foot.clear();_sample_parts(exposed,frame);source="foot"
	if foot.size()<30:
		# Open sandals and incomplete assets may have no fitted foot surface.
		# Build an interior last from the actual sole, heel and aperture dimensions.
		source="estimated";foot.clear()
		var footbox:=AABB(bounds.position+bounds.size*Vector3(.11,.08,.045),bounds.size*Vector3(.78,.60,.88))
		for j in 10:
			for i in 12:
				for ij:Vector2i in [Vector2i(i,j),Vector2i(i+1,j),Vector2i(i,j+1),Vector2i(i+1,j),Vector2i(i+1,j+1),Vector2i(i,j+1)]:
					var a:=TAU*ij.x/12;var z:=float(ij.y)/10
					var bulb:=maxf(.13,pow(sin(PI*z),.40))
					foot.append(Vector3(footbox.get_center().x+cos(a)*footbox.size.x*.5*bulb,footbox.get_center().y+sin(a)*footbox.size.y*.5*bulb,footbox.position.z+z*footbox.size.z))

var contact_hull:=PackedVector2Array()
var slices:Array=[]
func _index_sections():
	slices.clear()
	var cells:={}
	for i in range(0,foot.size(),3):
		var a:=foot[i];var b:=foot[i+1];var c:=foot[i+2]
		var mean:=(a+b+c)/3.-bounds.position
		var key:=Vector2i(floori(mean.y*8./maxf(.01,bounds.size.y)),floori(mean.z*8./maxf(.01,bounds.size.z)))
		if not cells.has(key):cells[key]={"box":AABB(a,Vector3.ZERO),"tri":[]}
		var cell:Dictionary=cells[key]
		cell.box=cell.box.expand(a).expand(b).expand(c)
		cell.tri.append(i)
	for cell:Dictionary in cells.values():
		slices.append([cell.box.get_center(),cell.box.size*.5,PackedInt32Array(cell.tri)])

func _section(n:Vector3,offset:float)->PackedVector3Array:
	var points:=PackedVector3Array()
	if slices.is_empty():
		for i in range(0,foot.size(),3):_intersect_triangle(i,n,offset,points)
	else:
		for cell in slices:
			if absf(n.dot(cell[0])-offset)>n.abs().dot(cell[1])+.000001:continue
			for i in cell[2]:_intersect_triangle(i,n,offset,points)
	return points

func _intersect_triangle(i:int,n:Vector3,offset:float,points:PackedVector3Array):
	var a:=foot[i+2];var da:=n.dot(a)-offset
	for j in 3:
		var b:=foot[i+j];var db:=n.dot(b)-offset
		if (da<0.)!=(db<0.):points.append(a.lerp(b,da/(da-db)))
		a=b;da=db

func _polygon(open:float)->PackedVector2Array:
	var p:=PackedVector2Array()
	for v in rim:
		var a:=v.lerp(opened(v),open)-center
		p.append(Vector2(a.x,a.z))
	return p

func _fits(points:PackedVector2Array,opening:float)->bool:
	var polygon:=_polygon(opening)
	for i in polygon.size():
		var a:=polygon[i]
		var n:=(polygon[(i+1)%polygon.size()]-a).orthogonal().normalized()
		if n.dot(a)<0.:n=-n
		var edge:=n.dot(a)-.0003
		for p in points:
			if n.dot(p)>edge:return false
	return true

func _align(points:PackedVector2Array,polygon:PackedVector2Array)->Vector3:
	# Project the section centre into the feasible half-planes of the opening.
	# Positive residual means the physical foot exceeds the current aperture.
	var constraints:=PackedVector3Array()
	for i in polygon.size():
		var a:=polygon[i];var b:=polygon[(i+1)%polygon.size()]
		var n:=(b-a).orthogonal().normalized()
		if n.dot(a)<0.:n=-n
		var edge:=n.dot(a);var support:=-INF
		for p in points:support=maxf(support,p.dot(n))
		constraints.append(Vector3(n.x,n.y,support-edge+.0008))
	var shift:=Vector2.ZERO
	for pass_index in 6:
		for c in constraints:
			var n:=Vector2(c.x,c.y)
			shift+=n*maxf(0.,c.z-shift.dot(n))
	var miss:=0.
	for c in constraints:miss=maxf(miss,c.z-Vector2(c.x,c.y).dot(shift))
	return Vector3(shift.x,shift.y,miss)

var toe_sign:=1.
var travel_time:=PackedFloat32Array()
var entry_flex:=0.
var exit_margin:=.0015
var ankle_pitch:=0.
var heel_path:=false
var front_support:=0.

func plan(toe_projection:float):
	if not foot.is_empty():
		var measured:=preload("res://addons/model_footwear/footwear_sock.gd").forefoot_direction(foot,bounds,Vector2(center.x,center.z),0.,Vector3(0.,0.,toe_projection))
		toe_projection=measured.z
	if absf(toe_projection)>.001:toe_sign=signf(toe_projection)
	if open_back:
		# An open heel slides out through the rear strap. A closed ankle ring
		# would fabricate an obstacle in the empty space behind a sandal.
		for i in STOPS+1:
			var t:=float(i)/STOPS
			var heel:=smoothstep(0.,.30,t)
			var u:=smoothstep(.25,1.,t)
			var pitch:=Basis(Vector3.RIGHT,-toe_sign*deg_to_rad(10.)*heel*(1.-u))
			var pivot:=Vector3(center.x,bounds.position.y,bounds.end.z if toe_sign>0. else bounds.position.z)
			var slide:=Vector3(0.,-.07*heel,toe_sign*1.08*u)*bounds.size.z
			poses.append(Transform3D(pitch,pivot-pitch*pivot+slide))
			flex.append(.12*sin(PI*u))
		clear_fraction=.50;source="open_heel";return
	var footprint:=PackedVector2Array()
	for point in foot:footprint.append(Vector2(point.y,point.z))
	contact_hull=Geometry2D.convex_hull(footprint)
	if _heel_first():return
	_index_sections()
	var tolerance:=maxf(.0025,bounds.size.z*.014)
	# First try the forefoot pivot. Tall or inclined shafts may need a longer
	# slide down the shin or a shallower bend before the instep comes clear.
	var forward:=toe_sign
	var high_z:=0.;var samples:=0
	for p in foot:
		if p.y>center.y:high_z+=p.z;samples+=1
	if absf(toe_projection)<=.001 and samples>0:
		var ankle_z:=high_z/samples
		if ankle_z-bounds.position.z>1.18*(bounds.end.z-ankle_z):forward=-1.
	toe_sign=forward
	var best:=INF;var saved_poses:Array[Transform3D]=[];var saved_flex:=PackedFloat32Array()
	var saved_clear:=1.;var saved_mode:=0
	var start_section:=PackedVector2Array()
	var normal:=Vector3(0.,1.,-tilt).normalized()
	for point in _section(normal,normal.dot(center)):
		start_section.append(Vector2(point.x-center.x,point.z-center.z))
	if start_section.size()>2:start_section=Geometry2D.convex_hull(start_section)
	# Prefer a shallow heel release whenever the measured foot fits. Only
	# rotate farther if even the elastic opening cannot pass the instep.
	for route:Vector2 in [Vector2(12.,.32),Vector2(25.,.38),Vector2(37.,.44),Vector2(62.,.32),Vector2(82.,0.)]:
		for mode in 3:
			peeled=mode==1;adaptive=mode==2
			poses.clear();flex.clear();clear_fraction=1.;largest_residual=0.
			_plan_path(forward,route.x,route.y)
			var score:=largest_residual
			if not _fits(start_section,1.):score+=bounds.size.z
			if score<best:
				best=score;saved_poses=poses.duplicate();saved_flex=flex.duplicate()
				saved_clear=clear_fraction;saved_mode=mode
			if best<=tolerance:break
		if best<=tolerance:break
	poses=saved_poses;flex=saved_flex;clear_fraction=saved_clear;peeled=saved_mode==1;adaptive=saved_mode==2
	largest_residual=best
	while entry_flex<1. and not _fits(start_section,entry_flex):
		entry_flex=minf(1.,entry_flex+.05)
	# Refine the winning route, including distances between the original
	# samples. Small toes and decorative uppers can cross a coarse interval.
	var refined:Array[Transform3D]=[];var openings:=PackedFloat32Array()
	for i in (poses.size()-1)*4+1:
		var k:=float(i)/4.
		var lo:=floori(k);var hi:=ceili(k)
		var tr:=poses[lo].interpolate_with(poses[hi],k-lo)
		var opened_fraction:=lerpf(flex[lo],flex[hi],k-lo)
		if i>0:
			var target:=tr*center
			var n:=tr.basis*Vector3(0.,1.,-tilt).normalized()
			var cuts:=_section(n,n.dot(target))
			if not cuts.is_empty():
				var points:=PackedVector2Array()
				for v in cuts:
					var q:=tr.basis.transposed()*(v-target)
					points.append(Vector2(q.x,q.z))
				points=Geometry2D.convex_hull(points)
				for j in 5:
					var shift:=_align(points,_polygon(opened_fraction))
					if shift.z<=.0003 or j==4:
						tr.origin+=tr.basis*Vector3(shift.x,tilt*shift.y,shift.y);break
					opened_fraction=lerpf(opened_fraction,1.,.6) if j<3 else 1.
		refined.append(tr);openings.append(opened_fraction)
	poses=[];flex=PackedFloat32Array()
	poses.append(refined[0]);flex.append(openings[0])
	for i in range(1,refined.size()):
		var a:=refined[i-1];var b:=refined[i]
		var steps:=clampi(ceili((a*center).distance_to(b*center)/maxf(.002,bounds.size.z*.023)),1,40)
		for j in range(1,steps):
			var w:=float(j)/steps
			var tr:=a.interpolate_with(b,w)
			var aperture:=lerpf(openings[i-1],openings[i],w)
			var cut_normal:=tr.basis*Vector3(0.,1.,-tilt).normalized()
			var origin:=tr*center
			var section:=PackedVector2Array()
			for v in _section(cut_normal,cut_normal.dot(origin)):
				var q:=tr.basis.transposed()*(v-origin)
				section.append(Vector2(q.x,q.z))
			if section.size()>2:
				section=Geometry2D.convex_hull(section)
				for attempt in 4:
					var shift:=_align(section,_polygon(aperture))
					if shift.z<=.0003 or attempt==3:
						tr.origin+=tr.basis*Vector3(shift.x,tilt*shift.y,shift.y);break
					aperture=lerpf(aperture,1.,.75)
			poses.append(tr);flex.append(aperture)
		poses.append(b);flex.append(openings[i])
	# A toe may intersect a narrow plane between two individually clear
	# stations. Fit the opening around the interpolated path as well.
	for i in range(1,poses.size()):
		var a:=poses[i-1];var b:=poses[i]
		var open:=minf(flex[i-1],flex[i])
		for w in [.25,.5,.75]:
			var tr:=a.interpolate_with(b,w)
			var target:=tr*center
			var n:=tr.basis*Vector3(0.,1.,-tilt).normalized()
			var cut:=_section(n,n.dot(target))
			if cut.is_empty():continue
			var points:=PackedVector2Array()
			for v in cut:
				var q:=tr.basis.transposed()*(v-target)
				points.append(Vector2(q.x,q.z))
			points=Geometry2D.convex_hull(points)
			while open<1. and not _fits(points,open):
				open=minf(1.,open+.12)
		if i>1:flex[i-1]=maxf(flex[i-1],open)
		flex[i]=maxf(flex[i],open)
	foot.clear();slices.clear()
	for i in range(1,flex.size()):flex[i]=maxf(flex[i],flex[i-1]-.035)
	for i in range(flex.size()-2,0,-1):flex[i]=maxf(flex[i],flex[i+1]-.035)

	# Irregular collar sections can move the fitted centre much farther in
	# one station than in its neighbours. Give longer segments more time.
	var total:=0.
	travel_time.append(0.)
	for i in range(1,poses.size()):
		var a:=poses[i-1];var b:=poses[i]
		var sweep:=bounds.size.z*a.basis.z.angle_to(b.basis.z)
		total+=maxf(bounds.size.z*.3/(poses.size()-1),(a*center).distance_to(b*center)+sweep)
		travel_time.append(total)
	for i in travel_time.size():travel_time[i]/=maxf(.00001,total)

func _plan_path(forward:float,degrees:float,delay:float):
	var native_normal:=Vector3(0.,1.,-tilt).normalized()
	var toe_z:=-INF if forward>0. else INF
	for p in foot:toe_z=maxf(toe_z,p.z) if forward>0. else minf(toe_z,p.z)
	var toe:=Vector3(center.x,bounds.position.y+bounds.size.y*.23,toe_z+forward*bounds.size.z*.10)
	poses.append(Transform3D.IDENTITY);flex.append(0.)
	for step in range(1,STOPS+1):
		var u:=float(step)/STOPS
		# Tip about the heel first. Sweep the oblique throat down the instep
		# while it turns to face the toes. The foot stays in its original pose.
		var bend:=smoothstep(delay,.80,u)
		var heel_pitch:=minf(9.,degrees)*smoothstep(0.,.29,u)
		var basis:=Basis(Vector3.RIGHT,-forward*deg_to_rad(lerpf(heel_pitch,degrees,bend)))
		var n:=basis*native_normal
		var travel:=smoothstep(.06,.97,u)
		var pivot:=Vector3(center.x,bounds.position.y+bounds.size.y*.20,toe_z)
		var heel_arc:=pivot+basis*(center-pivot)
		var target:=heel_arc.lerp(toe,travel)
		if delay>0.:
			# Tall shafts first travel down the shin, then turn around the heel.
			var heel_y:=minf(bounds.position.y+bounds.size.y*.32,center.y-bounds.size.z*.20)
			target.y=lerpf(center.y,heel_y,smoothstep(0.,.46,u))
			target.z=lerpf(center.z,toe.z,smoothstep(delay,.97,u))
		if u>.72:
			var far:=INF
			for point in foot:far=minf(far,n.dot(point))
			target-=n*maxf(0.,n.dot(target)-far+.004)*smoothstep(.72,1.,u)
		var cut:=_section(n,n.dot(target))
		var points:=PackedVector2Array()
		for v in cut:
			var q:=basis.transposed()*(v-target)
			points.append(Vector2(q.x,q.z))
		if points.size()>2:points=Geometry2D.convex_hull(points)
		var open:=smoothstep(0.,.24,u)*.38
		if not points.is_empty():
			for attempt in 5:
				var shift:=_align(points,_polygon(open))
				if shift.z<=.001 or attempt==4:
					target+=basis*Vector3(shift.x,tilt*shift.y,shift.y)
					if shift.z>largest_residual:
						largest_residual=shift.z;residual_at=u
					break
				open=1. if attempt==3 else lerpf(open,1.,.55)
		poses.append(Transform3D(basis,target-basis*center));flex.append(open)
		if cut.is_empty() and clear_fraction>=1. and u>.25:
			var separation:=INF
			for v in foot:separation=minf(separation,n.dot(v-target))
			if separation>.0015:clear_fraction=u

func draw_rim(body:RigidBody3D,opening:float):
	var guide:MeshInstance3D=body.get_node_or_null("HeldShoeMouth")
	if not guide:
		guide=MeshInstance3D.new()
		guide.name="HeldShoeMouth";guide.mesh=ImmediateMesh.new()
		guide.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var guide_material:=StandardMaterial3D.new()
		guide_material.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
		guide_material.cull_mode=BaseMaterial3D.CULL_DISABLED
		guide_material.transparency=BaseMaterial3D.TRANSPARENCY_ALPHA
		guide_material.no_depth_test=true;guide_material.render_priority=2
		guide_material.albedo_color=Color(.18,.84,.87,.84)
		guide.material_override=guide_material
		body.add_child(guide)
	guide.show()
	var guide_mesh:ImmediateMesh=guide.mesh
	guide_mesh.clear_surfaces();guide_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var up:=Vector3.UP*bounds.size.z*.008
	for i in SPOKES:
		var a:=rim[i].lerp(opened(rim[i]),opening)+up
		var b:=rim[(i+1)%SPOKES].lerp(opened(rim[(i+1)%SPOKES]),opening)+up
		var edge:=(b-a).cross(Vector3.UP).normalized()*bounds.size.z*.005
		for v:Vector3 in [a+edge,a-edge,b+edge,b+edge,a-edge,b-edge]:guide_mesh.surface_add_vertex(v)
	guide_mesh.surface_end()

func sample(t:float)->Array:
	var u0:=clampf(t,0.,1.)
	# Open around a stationary heel when the newly revealed foot requires
	# more space than the rest aperture. Translation starts after this step.
	const PREFLEX:=.035
	var initial:=maxf(entry_flex,flex[1] if adaptive else 0.)
	if heel_path and (flex[0]>.7 or bounds.size.x>bounds.size.z*.6):initial=0.
	if initial>0. and u0<PREFLEX:
		return [Transform3D.IDENTITY,initial*smoothstep(0.,PREFLEX,u0)]
	if initial>0.:u0=(u0-PREFLEX)/(1.-PREFLEX)
	u0+=.21*u0*(1.-u0)*(1.-u0)
	var f:=u0*(poses.size()-1)
	if not travel_time.is_empty():
		var next:=clampi(travel_time.bsearch(u0),1,travel_time.size()-1)
		f=next-1+inverse_lerp(travel_time[next-1],travel_time[next],u0)
	var i:=floori(f);var j:=mini(i+1,poses.size()-1);var u:=f-i
	return [poses[i].interpolate_with(poses[j],u),maxf(initial*(1.-smoothstep(.02,.18,u0)),lerpf(initial if i==0 and initial>0. else flex[i],flex[j],u))]


func _heel_first()->bool:
	var span:=bounds.size.z
	var height:=bounds.size.y/span
	if source=="estimated" or height<.25 or height>1.75:return false
	var toe:=Vector3.ZERO
	var far:=-INF
	for p in foot:
		if p.y>bounds.end.y:continue
		if toe_sign*p.z>far:far=toe_sign*p.z;toe=p
	if far-toe_sign*center.z<span*.17:return false
	heel_path=true
	front_support=far
	# Solve in the shoe frame. Roll the heel down around the forefoot,
	# slide the toes back under the tongue, then lift through the opening.
	var tip:=Vector3(center.x,toe.y,toe.z)
	var reach:=absf(tip.z-center.z)
	# Use the measured forefoot and the space ahead of it, independent
	# of the model's overall scale or the foot's left/right orientation.
	var spare:float=((bounds.end.z if toe_sign>0. else -bounds.position.z)-far)/span
	var room:=smoothstep(.14,.29,spare)*smoothstep(.48,.72,height)
	# A tall closed collar needs the ankle to extend even with little
	# spare toe room. Keep the pivot in foot space while the heel clears.
	ankle_pitch=deg_to_rad(18.)*maxf(room,smoothstep(.79,1.07,height))
	var angle:=clampf(reach/span*90.,34.,55.)
	var low:=1.-smoothstep(.46,.57,height)
	var wide:=smoothstep(.59,.68,bounds.size.x/span)
	var limit:=bounds.end.y+span*.22
	var relief:=1.-.50*room*(1.-.62*wide)
	entry_flex=(.36+.44*maxf(wide,low))*relief
	exit_margin=span*(.108+.22*wide+.25*low)
	for i in 81:
		var u:=i/80.
		var pitch:=deg_to_rad(angle)*sin(minf(1.,u/.7)*PI*.5)
		var basis:=Basis(Vector3.RIGHT,-toe_sign*pitch)
		var slide:=1.-pow(1.-u,2.)
		var q:=tip
		q.z=lerpf(tip.z,center.z,slide)+toe_sign*span*.062*sin(u*PI)
		q.y+=reach*.26*slide+(limit-tip.y-reach*.26)*u*u
		q.z-=toe_sign*span*low*(.32*smoothstep(.12,.65,u)+.13*smoothstep(.65,1.,u))
		q.y=lerpf(q.y,tip.y+span*.024*slide+(limit-tip.y-span*.024)*smoothstep(.48,1.,u),low)
		q.z+=toe_sign*span*wide*(.084*smoothstep(.09,.35,u)*(1.-smoothstep(.60,.85,u))-.26*smoothstep(.71,1.,u))
		# Use available length before stretching a tall cuff. The heel clears
		# first, then the toes pass through the middle of the opening.
		q.z+=toe_sign*span*room*(.065*smoothstep(.42,.61,u)*(1.-smoothstep(.7,.9,u))-.055*wide*smoothstep(.14,.31,u)*(1.-smoothstep(.35,.54,u)))
		poses.append(Transform3D(basis,tip-basis*q))
		flex.append(lerpf(entry_flex,(.76+.07*maxf(wide,low))*relief,smoothstep(0.,.145,u)))
	foot.clear()
	return true
