extends RefCounted
## Each cloth cross-section moves as a whole. Preserve its angular order and
## finite spacing between neighbouring rings, including at the instep.
var bounds:AABB
var ankle_y:float
var shin_length:=0.
var shaft_height:float
var joined:=false
var centres:=PackedVector2Array()
const SHAFT_SLICES:=32
var shaft_radii:=PackedFloat32Array()

func fit(box:AABB,sections:Array,ankle:float):
	bounds=box
	ankle_y=ankle
	shaft_height=maxf(.001,box.end.y-ankle)
	for section:AABB in sections:
		var p:=section.get_center()
		centres.append(Vector2(p.x,p.z))

func _centre(u:float)->Vector2:
	var k:=clampf(u,0.,1.)*(centres.size()-1)
	return centres[floori(k)].lerp(centres[ceili(k)],fmod(k,1.))

func _shaft(p:Vector3,t:float)->Vector3:
	var h:=maxf(p.y-ankle_y,0.)
	var u:=clampf(h/shaft_height,0.,1.)
	var pull:=smoothstep(0.,1.,t)
	if joined:pull=lerpf(pull,t,.36)
	# Lower the cuff first. Unreached fabric stays fitted. A positive axial
	# scale at full compression prevents the shaft becoming a flat ring.
	var front:=shaft_height*(1.-pull)
	var gathered:=maxf(h-front,0.)
	var spacing:=clampf(bounds.size.z*.28/shaft_height,.18,.78)
	if joined:spacing=clampf(bounds.size.z*.26/shaft_height,.115,.23)
	var height:=h-gathered*(1.-spacing)
	var centre:=_centre(u)
	var radius:=Vector2(p.x,p.z)-centre
	var fullness:=smoothstep(0.,maxf(.002,bounds.size.z*.075),gathered)
	var folds:=1.+fullness*(.09+.05*cos(u*TAU*2.))
	var ring_radius:=radius.length()*folds
	if absf(h-height)>.00001 and not shaft_radii.is_empty():
		var at:=clampf(height/shaft_height,0.,1.)*(SHAFT_SLICES-1)
		var spoke:=fposmod(radius.angle(),TAU)*SPOKES/TAU
		var j:=floori(spoke)%SPOKES
		var envelope:=0.
		for slice in [floori(at),ceili(at)]:
			envelope=maxf(envelope,maxf(shaft_radii[slice*SPOKES+j],shaft_radii[slice*SPOKES+(j+1)%SPOKES]))
		var room:=smoothstep(0.,.008,h-height)
		ring_radius=maxf(ring_radius,lerpf(radius.length(),envelope+bounds.size.x*.026,room))
	# A connected waistband travels along both leg profiles. Recover to
		# the occupied section instead of retaining the hip circumference.
		if joined and envelope>.0001:
			var compression:=smoothstep(0.,shaft_height*.115,gathered)
			var seam_room:=shin_length*(.021+.008*(.5+.5*cos(u*TAU*4.)))
			var sleeve:=envelope+seam_room+shin_length*.014*(1.-smoothstep(.56,.96,height/shin_length))
			ring_radius=lerpf(ring_radius,sleeve,compression)
	var ring:=_centre(height/shaft_height)+radius.normalized()*ring_radius
	if shin_length>.001 and shaft_height>.83*shin_length:
		# Reserve space only as the descending cuff crosses the knee cap.
		var level:=height/shin_length
		var bend:=smoothstep(.52,.88,level)*(1.-smoothstep(1.1,1.45,level))
		var arrival:=smoothstep(.005,.078,t)
		var d:=radius.normalized()
		ring+=d*shin_length*bend*arrival*(.019+.061*maxf(0.,d.y))
	return Vector3(ring.x,p.y-h+height,ring.y)

# Sections turn from planes across the ankle into planes across the toes.
# All three vertices of a face use the same continuous surface coordinates.
const STATIONS:=25
const SPOKES:=24
var toe:=Vector3.BACK
var tip:float
var cuff:float
var frames:Array[Transform3D]=[]
var widths:=PackedFloat32Array()
var span:float

func _station(p:Vector3)->float:
	var a:=maxf(0.,cuff-p.y)
	var b:=maxf(0.,tip-toe.dot(p))
	return a/maxf(.000001,a+b)

static func forefoot_direction(vertices:PackedVector3Array,bounds:AABB,fallback_ankle:Vector2,ankle_height:float,direction:Vector3)->Vector3:
	var ankle:=fallback_ankle
	var foot:=PackedVector3Array()
	var neck:=AABB();var has_neck:=false
	var rear:=INF;var front:=-INF
	for v in vertices:
		var above_sole:=v.y-bounds.position.y
		if above_sole>=bounds.size.z*.33 and above_sole<=bounds.size.z*.54:
			neck=neck.expand(v) if has_neck else AABB(v,Vector3.ZERO);has_neck=true
		if above_sole>bounds.size.z*.64:continue
		foot.append(v);rear=minf(rear,v.z);front=maxf(front,v.z)
	if has_neck:ankle=Vector2(neck.get_center().x,neck.get_center().z)
	var sign_z:=1. if front-ankle.y>=ankle.y-rear else -1.
	if absf(front+rear-2.*ankle.y)<bounds.size.z*.018 and absf(direction.z)>.001:sign_z=signf(direction.z)
	var far:=front if sign_z>0. else -rear
	var end:=Vector3.ZERO;var count:=0
	for v in foot:
		if v.z*sign_z>far-(front-rear)*.13:end+=v;count+=1
	if count>0:
		end/=count
		return (end-Vector3(ankle.x,ankle_height,ankle.y)).normalized()
	return direction.normalized() if direction.length_squared()>.000001 else Vector3.BACK

func fit_foot(surfaces:Array,direction:Vector3):
	_measure_shaft(surfaces)
	var vertices:=PackedVector3Array()
	for surface in surfaces:vertices.append_array(surface.arrays[Mesh.ARRAY_VERTEX])
	toe=forefoot_direction(vertices,bounds,_centre(.28),ankle_y,direction)
	var clouds:=[]
	var all:=PackedVector3Array()
	tip=-INF;cuff=-INF
	for surf in surfaces:
		var points:=PackedVector3Array()
		for v:Vector3 in surf.arrays[Mesh.ARRAY_VERTEX]:
			var gathered:=_shaft(v,1.)
			points.append(gathered);all.append(gathered)
			cuff=maxf(cuff,gathered.y)
			if v.y<=ankle_y+bounds.size.z*.28:tip=maxf(tip,toe.dot(v))
		clouds.append(points)
	for p in all:tip=maxf(tip,toe.dot(p))
	span=maxf(.04,bounds.size.z)
	for i in STATIONS:
		var u:=clampf(float(i)/(STATIONS-1),.004,.996)
		var axis:=Vector3.DOWN.lerp(toe,u)
		var direction_x:=Vector3.RIGHT.slide(axis.normalized()).normalized()
		var basis:=Basis(direction_x,axis.normalized().cross(direction_x),axis.normalized())
		var plane_offset:=lerpf(-cuff,tip,u)
		var hits:=PackedVector2Array()
		for j in clouds.size():
			var cloud:PackedVector3Array=clouds[j]
			var ids=surfaces[j].arrays[Mesh.ARRAY_INDEX]
			if ids==null:
				for point in cloud:
					if absf(_station(point)-u)<.09:hits.append(Vector2(point.dot(basis.x),point.dot(basis.y)))
				continue
			for k in range(0,ids.size(),3):
				var a:=cloud[ids[k+2]]
				var da:=axis.dot(a)-plane_offset
				for l in 3:
					var b:=cloud[ids[k+l]]
					var db:=axis.dot(b)-plane_offset
					if (da<0.)!=(db<0.):
						var point:=a.lerp(b,da/(da-db))
						hits.append(Vector2(point.dot(basis.x),point.dot(basis.y)))
					a=b;da=db
		if hits.is_empty():
			var nearest:=INF;var best:=Vector3.ZERO
			for v in all:
				var d:=absf(axis.dot(v)-plane_offset)
				if d<nearest:nearest=d;best=v
			hits.append(Vector2(best.dot(basis.x),best.dot(basis.y)))
		var box:=Rect2(hits[0],Vector2.ZERO)
		for point in hits:box=box.expand(point)
		var centre:=box.get_center()
		frames.append(Transform3D(basis,basis.x*centre.x+basis.y*centre.y+basis.z*plane_offset/axis.length()))
		var hull:=Geometry2D.convex_hull(hits)
		for j in SPOKES:
			var ray:=Vector2.from_angle(TAU*j/SPOKES)
			var radius:=.001
			for k in range(1,hull.size()):
				var a:=hull[k-1]-centre;var edge:=hull[k]-hull[k-1]
				var den:=ray.cross(edge)
				if absf(den)<.000001:continue
				var along:=a.cross(ray)/den
				if along>=0. and along<=1.:radius=maxf(radius,a.cross(edge)/den)
			widths.append(radius)

# The wide part of the calf must fit through the descending cuff. Sample
# horizontal intersections of its fitted fabric once when the sock is picked.
func _measure_shaft(surfaces:Array):
	var slices:Array=[]
	for i in SHAFT_SLICES:slices.append(PackedVector2Array())
	for surf in surfaces:
		var points:PackedVector3Array=surf.arrays[Mesh.ARRAY_VERTEX]
		var ids=surf.arrays[Mesh.ARRAY_INDEX]
		if ids==null:continue
		for k in range(0,ids.size(),3):
			var a:=points[ids[k+2]]
			for n in 3:
				var b:=points[ids[k+n]]
				if absf(b.y-a.y)>.000001:
					var first:=maxi(0,ceili((minf(a.y,b.y)-ankle_y)/shaft_height*(SHAFT_SLICES-1)))
					var last:=mini(SHAFT_SLICES-1,floori((maxf(a.y,b.y)-ankle_y)/shaft_height*(SHAFT_SLICES-1)))
					for i in range(first,last+1):
						var u:=float(i)/(SHAFT_SLICES-1)
						var pt:=a.lerp(b,clampf((ankle_y+shaft_height*u-a.y)/(b.y-a.y),0.,1.))
						slices[i].append(Vector2(pt.x,pt.z)-_centre(u))
				a=b
	for slice in slices:
		var hull:=Geometry2D.convex_hull(slice) if slice.size()>2 else PackedVector2Array()
		for j in SPOKES:
			var ray:=Vector2.from_angle(TAU*j/SPOKES)
			var width:=0.
			for k in range(1,hull.size()):
				var a:=hull[k-1];var edge:=hull[k]-a
				var den:=ray.cross(edge)
				if absf(den)<.000001:continue
				var t:=a.cross(ray)/den
				if t>=0. and t<=1.:width=maxf(width,a.cross(edge)/den)
			shaft_radii.append(width)

func _width(k:int,j:int,f:float)->float:
	return lerpf(widths[k*SPOKES+j],widths[k*SPOKES+(j+1)%SPOKES],f)

# A wide triangle cuts across a curved heel even when its three vertices
# lie on the envelope. Bound that chord's sagitta before baking the roll.
func chord_allowances(points:PackedVector3Array,indices:PackedInt32Array)->PackedFloat32Array:
	var allowances:=PackedFloat32Array()
	allowances.resize(points.size())
	var diameter:=maxf(.005,bounds.size.x)
	var directions:=PackedVector2Array()
	directions.resize(points.size())
	for i in points.size():
		var base:=_shaft(points[i],1.)
		var at:=_station(base)*(STATIONS-1)
		var section:=frames[floori(at)].interpolate_with(frames[ceili(at)],fmod(at,1.))
		var local:=section.affine_inverse()*base
		directions[i]=Vector2(local.x,local.y).normalized()
	for k in range(0,indices.size(),3):
		var a:=indices[k+2]
		for n in 3:
			var b:=indices[k+n]
			var axis:=Vector3.DOWN.lerp(toe,_station(_shaft((points[a]+points[b])*.5,1.))).normalized()
			var width_sq:=(points[a]-points[b]).slide(axis).length_squared()
			var extra:=minf(diameter*.14,width_sq/(4.*diameter))
			# A short edge at the cuff can span a much wider arc once it
			# opens around the heel. Preserve that angular clearance too.
			var half_cos:=sqrt(maxf(.25,(1.+directions[a].dot(directions[b]))*.5))
			extra=maxf(extra,diameter*.5*minf(.36,1./half_cos-1.))
			allowances[a]=maxf(allowances[a],extra);allowances[b]=maxf(allowances[b],extra)
			a=b
	return allowances

static func peel_progress(t:float)->float:
	if t<=.45:return t
	var pull:=smoothstep(.45,1.,t)
	return lerpf(.45,1.,pull*pull)

func gather(p:Vector3,t:float,chord:=0.,single_sock:=false)->Vector3:
	if t<=.45:return _shaft(p,t/.45)
	var base:=_shaft(p,1.)
	var u:=_station(base)
	var pull:=smoothstep(.45,1.,t)
	# The opening peels from heel to toe. Fabric ahead of the fold still
	# covers the plantar surface, including the closed toe pocket.
	var dest:=u+pull*(1.055-.69*u)
	var fold:=smoothstep(0.,.07,dest-u)
	if single_sock:
		# Bake at evenly spaced positions; the runtime drives these with
		# peel_progress so interpolation cannot take a shortcut at the heel.
		var front:=inverse_lerp(.45,1.,t)
		var spacing:=lerpf(.16,.31,smoothstep(.78,1.,front))
		var advance:=1.055*front+spacing*u-u
		# Give the fold room before it travels around the curved heel.
		fold=smoothstep(-.12,.015,advance)*smoothstep(0.,.08,front)
		if fold<=0.:return base
		dest=u+maxf(0.,advance)
	var a:=u*(STATIONS-1);var b:=minf(dest,1.)*(STATIONS-1)
	var src:=frames[floori(a)].interpolate_with(frames[ceili(a)],fmod(a,1.))
	var dst:=frames[floori(b)].interpolate_with(frames[ceili(b)],fmod(b,1.))
	var local:=src.affine_inverse()*base
	var radial:=Vector2(local.x,local.y)
	var angle:=fposmod(radial.angle(),TAU)*SPOKES/TAU
	var j:=floori(angle)%SPOKES;var f:=fmod(angle,1.)
	var dst_r:=lerpf(_width(floori(b),j,f),_width(ceili(b),j,f),fmod(b,1.))
	# The rendered triangles span adjacent spokes and animation stations.
	# Keep a turning fold outside the larger neighbouring cross section.
	var swept_width:=maxf(_width(floori(b),j,f),_width(ceili(b),j,f))
	dst_r=lerpf(dst_r,swept_width,smoothstep(.015,.12,dest-u))
	# Retain the gathered opening beyond the narrow toe tip, including its rim.
	var opening:=minf(bounds.size.x*.39,radial.length())*smoothstep(.64,.96,dest)
	var turn:=sin(PI*clampf(dest,0.,1.))
	var radius:=maxf(opening,dst_r)+span*(.018+.022*turn)
	var target:=radial.normalized()*(maxf(radius,radial.length()*.82)+chord*turn)
	radial=radial.lerp(target,fold)
	return dst*Vector3(radial.x,radial.y,local.z)+toe*maxf(0.,dest-1.)*span
