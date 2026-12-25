# Works out the numbers for the reference engine (cam contact, slider-crank gas column) and prints its JSON.
import math, json, sys
R,L=1.0,3.4; roof=5.5; crownTDC=5.15
rb,rn,d=.28,.10,.52
ci,ce=109.0,611.0
half=2*math.degrees(math.acos((rb-rn)/d))
def lift(crank,c):
    a=(crank-c+360)%720-360
    return max(0.0,d*math.cos(math.radians(a/2))+rn-rb) if abs(a)<half else 0.0
f=lambda x:float(f"{x:.4f}")
g=lambda x:float(f"{x:.3f}")
def keys(c,scale=1):
    ks=[]
    for a in [-half-1,-half+2,-110,-80,-55,-28,0,28,55,80,110,half-2,half+1]:
        ks.append([f(((c+a)%720)/720),f(lift(c+a,c)*scale)])
    return sorted(ks)
def drop(deg):
    a=math.radians(deg); s=R*math.sin(a)
    return R+L-(R*math.cos(a)+math.sqrt(L*L-s*s))
full=roof-crownTDC+2*R
gas=[[f(i/24),f((roof-crownTDC+drop(720*i/24))/full-1)] for i in range(24)]
def hull(r1,r2,dist,angle,n1=9,n2=5):
    # outline round two circles: base at 0, nose at dist, nose direction angle (deg)
    b=math.acos((r1-r2)/dist); pts=[]
    for i in range(n2):
        a=-b+2*b*i/(n2-1); pts.append((dist+r2*math.cos(a),r2*math.sin(a)))
    for i in range(n1):
        a=b+(2*math.pi-2*b)*i/(n1-1); pts.append((r1*math.cos(a),r1*math.sin(a)))
    t=math.radians(angle)
    return [[g(x*math.cos(t)-y*math.sin(t)),g(x*math.sin(t)+y*math.cos(t))] for x,y in pts]
web=[[0.42*math.cos(math.radians(a)),1+0.42*math.sin(math.radians(a))] for a in range(0,181,30)]
web+=[[1.5*math.cos(math.radians(a)),1.5*math.sin(math.radians(a))] for a in range(200,341,14)]
web=[[g(x),g(y)] for x,y in web]
def spring(x):
    turns,per=4,8; n=32
    return [[g(x+.17*math.cos(2*math.pi*i/per)),g(6.93+.66*i/(n-1)),g(.17*math.sin(2*math.pi*i/per))] for i in range(n)]
valve=[[0,-0.04],[0.36,-0.04],[0.36,0.02],[0.12,0.16],[0.055,0.4],[0.055,2.22],[0,2.22]]
steel,dark,alu="#9aa5b1","#5b6470","#c3cad2"
def side(n,x,c,color,label,camlabel):
    ang=-90+c/2
    p=[{"id":n+"-valve","shape":"group","at":[x,roof,0],"label":label,"apart":[x*1.2,1.0,0],"tag":[0,1.2,0]},
     {"id":n+"-poppet","in":n+"-valve","shape":"lathe","profile":valve,"mat":"metal","color":color},
     {"id":n+"-cap","in":n+"-valve","shape":"cylinder","r":.22,"h":.06,"at":[0,2.12,0],"mat":"metal","color":dark},
     {"id":n+"-spring","shape":"pipe","path":spring(x),"r":.03,"mat":"metal","color":dark,"apart":[x*1.2,1.4,0]},
     {"id":n+"-port","shape":"pipe","path":[[5*x+math.copysign(.1,x),6.5,0],[2.4*x,6.4,0],[1.25*x,6.1,0],[x,5.5,0]],"r":.33,"hole":.27,"mat":"metal","color":color,"cut":"z>0","apart":[0,1.9,0]},
     {"id":n+"-cam","shape":"group","at":[x,8.0,0],"apart":[x*1.4,2.6,0]},
     {"id":n+"-lobe","in":n+"-cam","shape":"plate","outline":hull(rb,rn,d,ang),"h":.34,"mat":"metal","color":steel},
     {"id":n+"-shaft","in":n+"-cam","shape":"cylinder","r":.13,"h":2.4,"turn":[90,0,0],"mat":"metal","color":dark}]
    if camlabel: p[5]["label"]=camlabel
    m=[{"part":n+"-valve","slide":[0,-1,0],"keys":keys(c)},
       {"part":n+"-spring","grow":[0,1,0],"about":[x,6.93,0],"keys":keys(c,-1/.66)},
       {"part":n+"-cam","spin":[0,0,-1],"turns":1}]
    for q in p:
        for k in ("path",):
            if k in q: q[k]=[[g(v) for v in pt] for pt in q[k]]
        if "apart" in q: q["apart"]=[g(v) for v in q["apart"]]
    return p,m
ip,im=side("intake",-.52,ci,"#6f9fd8","Intake valve","Camshaft")
ep,em=side("exhaust",.52,ce,"#c98a6b","Exhaust valve",None)
parts=[
 {"id":"crankcase","shape":"tube","r":1.98,"hole":1.82,"h":2.0,"turn":[90,0,0],"mat":"metal","color":alu,"cut":"z>0","apart":[0,-1.6,-1.6]},
 {"id":"case-back","shape":"cylinder","r":1.9,"h":.12,"at":[0,0,-.96],"turn":[90,0,0],"mat":"metal","color":alu,"apart":[0,-1.6,-1.6]},
 {"id":"cylinder","shape":"tube","r":1.3,"hole":1.03,"h":3.5,"at":[0,3.75,0],"mat":"metal","color":alu,"cut":"z>0","label":"Cylinder","tag":[1.15,-0.9,0],"apart":[-3.2,0,0]},
 {"id":"head","shape":"box","size":[3.0,1.4,2.7],"at":[0,6.2,0],"mat":"metal","color":alu,"cut":"z>0","label":"Cylinder head","tag":[-1.3,-0.45,0],"apart":[0,1.9,0]},
 {"id":"crank","shape":"group","label":"Crankshaft","tag":[0,-1.0,0.6],"apart":[0,-1.6,0]},
 {"id":"journal-front","in":"crank","shape":"cylinder","r":.34,"h":.9,"at":[0,0,1.05],"turn":[90,0,0],"mat":"metal","color":steel},
 {"id":"journal-back","in":"crank","shape":"cylinder","r":.34,"h":.9,"at":[0,0,-1.05],"turn":[90,0,0],"mat":"metal","color":steel},
 {"id":"web-front","in":"crank","shape":"plate","outline":web,"h":.26,"at":[0,0,.48],"mat":"metal","color":steel},
 {"id":"web-back","in":"crank","shape":"plate","outline":web,"h":.26,"at":[0,0,-.48],"mat":"metal","color":steel},
 {"id":"crankpin","in":"crank","shape":"cylinder","r":.285,"h":.72,"at":[0,1,0],"turn":[90,0,0],"mat":"metal","color":dark},
 {"id":"rod","shape":"group","label":"Connecting rod","tag":[0,2.7,0.12],"apart":[0,-0.3,0]},
 {"id":"rod-big-end","in":"rod","shape":"tube","r":.52,"hole":.3,"h":.5,"at":[0,1,0],"turn":[90,0,0],"mat":"metal","color":"#7f8a97"},
 {"id":"rod-shank","in":"rod","shape":"box","size":[.34,2.62,.24],"at":[0,2.78,0],"round":.08,"mat":"metal","color":"#7f8a97"},
 {"id":"rod-small-end","in":"rod","shape":"tube","r":.33,"hole":.17,"h":.4,"at":[0,4.4,0],"turn":[90,0,0],"mat":"metal","color":"#7f8a97"},
 {"id":"piston","shape":"group","at":[0,4.4,0],"label":"Piston","tag":[0.75,0.62,0],"apart":[0,0.9,0]},
 {"id":"piston-body","in":"piston","shape":"lathe","profile":[[0,.3],[.8,.2],[.8,-.55],[1,-.55]]+[pt for y in (.18,.34,.5) for pt in ([1,y],[.88,y],[.88,y+.08],[1,y+.08])]+[[1,.75],[0,.75]],"mat":"metal","color":"#d3a24c","cut":"z>0"},
 {"id":"ring-top","in":"piston","shape":"tube","r":1.02,"hole":.89,"h":.07,"at":[0,.54,0],"mat":"metal","color":dark,"cut":"z>0"},
 {"id":"ring-middle","in":"piston","shape":"tube","r":1.02,"hole":.89,"h":.07,"at":[0,.38,0],"mat":"metal","color":dark,"cut":"z>0"},
 {"id":"ring-oil","in":"piston","shape":"tube","r":1.02,"hole":.89,"h":.07,"at":[0,.22,0],"mat":"metal","color":dark,"cut":"z>0"},
 {"id":"wrist-pin","in":"piston","shape":"cylinder","r":.16,"h":1.62,"turn":[90,0,0],"mat":"metal","color":dark,"cut":"z>0.24"},
 {"id":"plug","shape":"lathe","at":[0,5.4,0],"profile":[[0,0],[.05,0],[.05,.12],[.12,.12],[.12,1.1],[.2,1.1],[.2,1.35],[.12,1.4],[.1,1.85],[0,1.85]],"mat":"plastic","color":"#f1f3f5","label":"Spark plug","tag":[0,1.7,0],"apart":[0,2.9,0]},
 {"id":"spark","shape":"blob","at":[0,5.36,0.06],"balls":[[0,0,0,.09],[.08,-.05,0,.05],[-.08,-.05,0,.05],[0,-.12,0,.05]],"color":"#ffd43b","apart":[0,2.9,0]},
 {"id":"gas","shape":"group","at":[0,roof,0],"apart":[0,1.9,0]},
 {"id":"charge","in":"gas","shape":"cylinder","r":1.0,"h":full,"at":[0,-full/2,0],"mat":"glass","color":"#4dabf7","alpha":.36,"cut":"z>0"},
 {"id":"burning","in":"gas","shape":"cylinder","r":1.0,"h":full,"at":[0,-full/2,0],"mat":"glass","color":"#ff6b1a","alpha":.55,"cut":"z>0"},
 {"id":"burnt","in":"gas","shape":"cylinder","r":1.0,"h":full,"at":[0,-full/2,0],"mat":"glass","color":"#868e96","alpha":.5,"cut":"z>0"},
 {"id":"air-in","shape":"flow","path":[[-2.6,6.5,0],[-1.25,6.4,0],[-.65,6.1,0],[-.62,5.35,.1],[-.5,4.6,.2]],"r":.075,"count":9,"during":[0,.27],"color":"#1c7ed6","apart":[0,1.9,0]},
 {"id":"gas-out","shape":"flow","path":[[.5,4.6,.2],[.62,5.35,.1],[.65,6.1,0],[1.25,6.4,0],[2.6,6.5,0]],"r":.075,"count":9,"during":[.74,1.0],"color":"#6b5a52","apart":[0,1.9,0]},
]
parts=parts[:4]+ip+ep+parts[4:]
for p in parts:
    if "h" in p: p["h"]=g(p["h"])
    if p.get("in")=="gas": p["at"]=[0,g(-full/2-.004),0]
motion=[{"crank":"crank","rod":"rod","piston":"piston","throw":R,"length":L,"turns":2}]+im+em+[
 {"part":"gas","grow":[0,1,0],"keys":gas},
 {"part":"charge","fade":True,"keys":[[0,0],[.06,.7],[.2,1],[.47,1],[.5,0]]},
 {"part":"burning","fade":True,"keys":[[.47,0],[.51,1],[.6,.9],[.7,.45],[.78,0]]},
 {"part":"burnt","fade":True,"keys":[[0,.25],[.04,0],[.62,0],[.76,1],[.9,.9]]},
 {"part":"spark","fade":True,"keys":[[.455,0],[.47,1],[.5,1],[.53,0]]},
]
scene={"title":"Four-stroke engine","cycle":6,"parts":parts,"motion":motion}
def dump(o): return json.dumps(o,separators=(",",":")).replace(".0,",",").replace(".0]","]")
lines=['{"title":"Four-stroke engine","cycle":6,"parts":[']
lines+=[dump(p)+("," if i<len(parts)-1 else "") for i,p in enumerate(parts)]
lines+=['],"motion":[']
lines+=[dump(p)+("," if i<len(motion)-1 else "") for i,p in enumerate(motion)]
lines+=[']}']
out="\n".join(lines); json.loads(out)
open(sys.argv[1],"w").write(out)
print(len(out),"chars",len(parts),"parts, valve half duration",half,"crank deg")
