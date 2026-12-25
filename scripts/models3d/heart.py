# Seen from the front: your right side is on the left of the picture. x right, y up, z toward you.
import json
BLUE,RED="#5b7fd6","#d8453f"; WALLR,WALLL="#c9736c","#b9473f"
P=[]; M=[]
def add(**k): P.append(k)
def chamber(id,balls,wall,color,label,tag,apart,cut): add(id=id,shape="blob",balls=balls,wall=wall,mat="tissue",color=color,label=label,tag=tag,apart=apart,cut=cut)
chamber("right-atrium",[[-1.25,.85,-.05,.62],[-1.2,.45,.0,.55]],.1,"#8a86c9","Right atrium",[-1.7,.8,.1],[-1.5,.5,0],"z>0.1")
chamber("left-atrium",[[.25,.95,-.85,.6],[.75,.9,-.85,.5]],.1,"#e08a80","Left atrium",[1.05,1.05,-.6],[1.1,1.0,-.8],"z>-0.55")
chamber("right-ventricle",[[-.75,-.35,.3,.68],[-.3,-.85,.42,.58],[.15,-1.3,.4,.42],[-.35,.1,.5,.46]],.13,"#9a7fc0","Right ventricle",[-1.05,-.8,.5],[-1.1,-.7,.9],"z>0.52")
chamber("left-ventricle",[[.55,-.38,-.3,.76],[.72,-1.0,-.18,.66],[.86,-1.55,0,.46]],.27,WALLL,"Left ventricle",[1.42,-.7,0],[1.5,-.7,0],"z>-0.12")
def vessel(id,path,r,color,label=None,tag=None,apart=None,**k):
    d=dict(id=id,shape="pipe",path=path,r=r,hole=(r if isinstance(r,(int,float)) else r[0])*.78,mat="tissue",color=color); 
    if label:d["label"]=label
    if tag:d["tag"]=tag
    if apart:d["apart"]=apart
    d.update(k); P.append(d)
vessel("aorta",[[.42,.2,-.25],[.12,.75,-.12],[-.22,1.35,-.02],[-.25,1.95,-.05],[.05,2.4,-.2],[.5,2.42,-.5],[.82,2.05,-.85],[.88,1.4,-1.5],[.88,0,-1.65],[.8,-1.9,-1.6]],.29,RED,"Aorta",[-.25,2.0,.2],[0,1.5,-.3])
for i,(x,z) in enumerate([(-.05,-.22),(.25,-.34),(.52,-.5)]): vessel(f"arch-{i+1}",[[x,2.45,z],[x-.06+.08*i,3.0,z]],.1,RED,apart=[0,1.5,-.3])
vessel("pulmonary-artery",[[-.22,.35,.52],[.08,.95,.5],[.38,1.4,.2],[.55,1.6,-.15]],[.28,.27,.26,.25],BLUE,"Pulmonary artery",[.25,1.25,.55],[.5,1.0,1.2])
vessel("to-left-lung",[[.5,1.55,-.1],[1.1,1.72,-.4],[1.8,1.75,-.55]],.17,BLUE,apart=[.5,1.0,1.2])
vessel("to-right-lung",[[.5,1.55,-.15],[-.3,1.62,-.5],[-1.1,1.62,-.5],[-1.95,1.6,-.45]],.17,BLUE,apart=[.5,1.0,1.2])
vessel("upper-vena-cava",[[-1.28,2.75,-.1],[-1.3,1.9,-.1],[-1.27,1.2,-.05]],.25,BLUE,"Upper vena cava",[-1.35,2.3,.1],[-1.5,1.4,0])
vessel("lower-vena-cava",[[-1.25,-2.7,-.75],[-1.22,-.8,-.65],[-1.22,.25,-.25]],.27,BLUE,"Lower vena cava",[-1.3,-2.5,-.5],[-1.5,-.6,-.4])
for i,p in enumerate([[[-1.9,1.05,-1.0],[-.8,1.05,-1.05],[0,1.0,-.95]],[[-1.9,.65,-1.0],[-.8,.72,-1.05],[0,.8,-.95]],[[1.95,1.1,-.9],[1.1,1.0,-.9]],[[1.95,.65,-.9],[1.1,.8,-.9]]]):
    vessel(f"pulmonary-vein-{i+1}",p,.13,RED,*(["Pulmonary veins",[1.7,1.1,-.8]] if i==2 else [None,None]),[1.1,1.0,-1.6])
# Valves: two leaves each, hinged at the ring.
def valve(id,at,turn,r,label,color,opens,apart):
    add(id=id,shape="group",at=at,turn=turn,label=label,tag=[0,0,0],apart=apart)
    add(**{"id":id+"-ring","in":id,"shape":"torus","r":r,"thick":.035,"mat":"tissue","color":"#f3e3c3"})
    for s,n in ((-1,"a"),(1,"b")):
        add(**{"id":f"{id}-{n}","in":id,"shape":"box","size":[r*.96,.035,r*1.5],"at":[s*r*.5,0,0],"round":.015,"mat":"tissue","color":"#fbf0d6"})
        M.append({"part":f"{id}-{n}","spin":[0,0,1],"about":[s*r*.98,0,0],"keys":[[p,-s*a if False else s*a] for p,a in opens]})
# degrees each leaf hangs open (down through the ring)
fill=[[0,55],[.1,60],[.15,0],[.5,0],[.56,65],[.75,45]]; eject=[[0,0],[.18,0],[.24,62],[.4,55],[.48,0],[.9,0]]
valve("tricuspid-valve",[-1.0,.12,.1],[0,0,35],.36,"Tricuspid valve","",fill,[-1.3,-.1,.5])
valve("mitral-valve",[.52,.38,-.55],[-25,0,-8],.34,"Mitral valve","",fill,[1.3,.2,-.4])
valve("pulmonary-valve",[-.2,.42,.52],[0,0,153],.24,"Pulmonary valve","",eject,[0,.3,1.1])
valve("aortic-valve",[.34,.34,-.22],[0,0,208],.25,"Aortic valve","",eject,[.5,.6,-.2])
def flow(id,path,during,color,count=9,r=.06): add(id=id,shape="flow",path=path,r=r,count=count,during=during,color=color)
flow("in-from-body",[[-1.28,2.7,-.1],[-1.28,1.4,-.05],[-1.2,.7,0],[-1.0,.12,.1],[-.65,-.45,.3],[-.2,-.95,.42]],[.52,.13],"#2f56c4",12)
flow("in-from-below",[[-1.25,-2.6,-.75],[-1.22,-.8,-.65],[-1.2,.35,-.2],[-1.0,.12,.1],[-.65,-.45,.3]],[.52,.13],"#2f56c4")
flow("out-to-lungs",[[-.2,-.9,.42],[-.35,-.1,.5],[-.2,.42,.52],[.08,.95,.5],[.42,1.45,.15],[1.1,1.72,-.4],[1.8,1.75,-.55]],[.2,.5],"#2f56c4",11)
flow("in-from-lungs",[[1.9,1.1,-.9],[1.0,.98,-.88],[.6,.8,-.75],[.52,.35,-.55],[.75,-.4,-.3],[.86,-1.1,-.12]],[.52,.13],"#e8211b",11)
flow("out-to-body",[[.85,-1.1,-.12],[.6,-.3,-.25],[.34,.34,-.22],[.0,.95,-.08],[-.24,1.7,-.04],[.05,2.4,-.2],[.5,2.42,-.5],[.82,2.05,-.85],[.88,1.2,-1.5]],[.2,.5],"#e8211b",13)
def beat(ids,about,keys):
    for i in ids: M.append({"part":i,"grow":[1,1,1],"about":about,"keys":keys})
beat(["right-atrium"],[-1.2,.5,0],[[0,-.02],[.08,-.09],[.16,0],[.5,.04],[.7,0]])
beat(["left-atrium"],[.5,.7,-.8],[[0,-.02],[.08,-.09],[.16,0],[.5,.04],[.7,0]])
V=[[0,.02],[.14,.03],[.34,-.1],[.48,-.08],[.65,0]]
beat(["right-ventricle"],[-.4,.1,.35],V); beat(["left-ventricle"],[.65,.1,-.3],V)
json.dump({"title":"The heart","cycle":4,"parts":P,"motion":M},open("gen/heart.json","w"),separators=(",",":"))
print(len(P),"parts",len(M),"tracks")
