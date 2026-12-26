"""A small 3D renderer (distance fields, soft light) for the tile icons. Needs numpy and Pillow."""
import numpy as np, math
from PIL import Image, ImageFilter
F=np.float32
def srgb(h): 
    c=np.array([int(h[i:i+2],16)/255 for i in (0,2,4)]); return (c**2.2).astype(F)
# name: colour, gloss 0..1, metal
M={}
def mat(n,h,gloss=.55,metal=0.): M[n]=(srgb(h),gloss,metal)
for n,h,g,m in [('green','0E9B72',.6,0),('deep','046049',.6,0),('mint','A9E6CF',.45,0),('white','FBFCFA',.45,0),('cream','FFF3DC',.4,0),
  ('gold','FFB01F',.8,.12),('amber','FF9F1C',.6,0),('amberd','E0730B',.6,0),('coral','FF6F55',.6,0),('red','E5263F',.65,0),('rose','FFC3B5',.45,0),('sun','FFD66B',.5,0),
  ('skin','8A4B2A',.35,0),('skin2','6B3720',.35,0),('hair','1C1412',.55,0),('ink','17352C',.5,0),('grey','D7E3DE',.4,0),('teal','1691A8',.6,0),('sky','8FD8EA',.5,0),('violet','8B5BD6',.6,0),('lilac','D9C6F7',.45,0)]: mat(n,h,g,m)
M['white']=(M['white'][0]*1.18,)+M['white'][1:]

# --- shapes; every one takes x,y,z arrays
def L2(*a): return np.sqrt(sum(v*v for v in a))
def ball(x,y,z,cx,cy,cz,r): return L2(x-cx,y-cy,z-cz)-r
def ell(x,y,z,cx,cy,cz,rx,ry,rz):
    k0=L2((x-cx)/rx,(y-cy)/ry,(z-cz)/rz); k1=L2((x-cx)/rx**2,(y-cy)/ry**2,(z-cz)/rz**2); return k0*(k0-1)/np.maximum(k1,1e-6)
def box(x,y,z,c,h,r):
    q=[np.abs(p-a)-b+r for p,a,b in zip((x,y,z),c,h)]
    return L2(*[np.maximum(v,0) for v in q])+np.minimum(np.maximum(np.maximum(q[0],q[1]),q[2]),0)-r
def slab(x,y,z,c,h,rc,re):
    """a box with round corners rc seen from the front, and soft edges re"""
    qx=np.abs(x-c[0])-h[0]+rc; qy=np.abs(y-c[1])-h[1]+rc
    d=L2(np.maximum(qx,0),np.maximum(qy,0))+np.minimum(np.maximum(qx,qy),0)-rc
    return ext(d,z-c[2],h[2],re)
def ext(d,z,h,r):
    a=d+r; b=np.abs(z)-h+r
    return np.minimum(np.maximum(a,b),0)+L2(np.maximum(a,0),np.maximum(b,0))-r
def cap(x,y,z,a,b,r):
    ab=np.subtract(b,a); k=np.clip(((x-a[0])*ab[0]+(y-a[1])*ab[1]+(z-a[2])*ab[2])/max(float(ab@ab),1e-9),0,1)
    return L2(x-a[0]-k*ab[0],y-a[1]-k*ab[1],z-a[2]-k*ab[2])-r
def tube(x,y,z,pts,r):
    d=None
    for a,b in zip(pts,pts[1:]):
        e=cap(x,y,z,a,b,r); d=e if d is None else np.minimum(d,e)
    return d
def disc(x,y,z,c,R,h,re): return ext(L2(x-c[0],y-c[1])-R,z-c[2],h,re)
def torus(x,y,z,c,R,r): return L2(L2(x-c[0],y-c[1])-R,z-c[2])-r
def smin(a,b,k): 
    h=np.maximum(k-np.abs(a-b),0)/k; return np.minimum(a,b)-h*h*k*.25
def rot(a,b,t): c,s=math.cos(t),math.sin(t); return a*c-b*s,a*s+b*c
def D(t): return t*math.pi/180

class Flat:
    """distance to a flat outline (or to a row of points), looked up in a table"""
    N=360; E=1.5
    def __init__(s,pts=None,dots=None):
        g=np.linspace(-s.E,s.E,s.N,dtype=F); X,Y=np.meshgrid(g,g)
        if dots is not None:
            d=np.full(X.shape,9,F)
            for a,b in dots: d=np.minimum(d,L2(X-a,Y-b))
            s.t=d; return
        P=np.array(pts,F); Q=np.roll(P,-1,0); d=np.full(X.shape,81,F); sg=np.ones(X.shape,F)
        for (ax,ay),(bx,by) in zip(P,Q):
            ex,ey=bx-ax,by-ay; wx,wy=X-ax,Y-ay; l=ex*ex+ey*ey
            if l<1e-12: continue
            k=np.clip((wx*ex+wy*ey)/l,0,1); d=np.minimum(d,(wx-ex*k)**2+(wy-ey*k)**2)
            c1=Y>=ay; c2=Y<by; c3=ex*wy>ey*wx
            f=(c1&c2&c3)|(~c1&~c2&~c3); sg[f]*=-1
        s.t=sg*np.sqrt(d)
    def __call__(s,x,y):
        k=(s.N-1)/(2*s.E); u=np.clip((x+s.E)*k,0,s.N-1.001); v=np.clip((y+s.E)*k,0,s.N-1.001)
        i=u.astype(np.int32); j=v.astype(np.int32); fu=u-i; fv=v-j; t=s.t
        d=(t[j,i]*(1-fu)+t[j,i+1]*fu)*(1-fv)+(t[j+1,i]*(1-fu)+t[j+1,i+1]*fu)*fv
        o=np.maximum(np.maximum(np.abs(x),np.abs(y))-s.E,0); return d+o
def bez(p,q,r,s,n=14):
    return [tuple(((1-t)**3)*np.array(p)+3*(1-t)**2*t*np.array(q)+3*(1-t)*t*t*np.array(r)+t**3*np.array(s)) for t in np.linspace(0,1,n,endpoint=False)]
def path(start,*segs):
    """48 x 48 drawing units, y down"""
    P=[];c=start
    for s in segs:
        if len(s)==2: P.append(c); c=s
        else:
            a,b,e=(s[0:2],s[2:4],s[4:6]); P+=bez(c,a,b,e); c=e
    P.append(c); return [((x-24)/22,(24-y)/22) for x,y in P]
def along(pts,n,inset=0):
    P=np.array(pts+[pts[0]]); seg=np.linalg.norm(np.diff(P,axis=0),axis=1); L=np.concatenate([[0],np.cumsum(seg)]); out=[]
    for s in np.linspace(0,L[-1],n,endpoint=False):
        i=min(np.searchsorted(L,s,side='right')-1,len(seg)-1); k=(s-L[i])/max(seg[i],1e-9); out.append(tuple(P[i]*(1-k)+P[i+1]*k))
    return out

def render(scene,size=256,ss=2,yaw=-24,pitch=16,roll=0,zoom=1.12,shadow=True):
    n=size*ss; g=(np.arange(n,dtype=F)+.5)/n*2-1; U,V=np.meshgrid(g*zoom,-g*zoom); U=U.ravel();V=V.ravel()
    ya,pi_,ro=D(yaw),D(pitch),D(roll)
    def to(x,y,z):   # view -> object
        x,y=rot(x,y,-ro); y,z=rot(y,z,-pi_); x,z=rot(x,z,ya); return x,y,z
    def f(x,y,z):
        o=scene(*to(x,y,z)); d=o[0][0]
        for e,_ in o[1:]: d=np.minimum(d,e)
        return d
    T=np.zeros(n*n,F); hit=np.zeros(n*n,bool); act=np.arange(n*n); t=np.full(n*n,.0,F)
    for _ in range(90):
        d=f(U[act],V[act],2.2-t[act]); t[act]+=d*.88
        h=d<.0022; hit[act[h]]=True; act=act[(~h)&(t[act]<4.4)]
        if not len(act): break
    I=np.where(hit)[0]; x,y,z=U[I],V[I],2.2-t[I]
    e=.0035; nx=ny=nz=0
    for a,b,c in ((1,-1,-1),(-1,-1,1),(-1,1,-1),(1,1,1)):
        d=f(x+e*a,y+e*b,z+e*c); nx=nx+a*d; ny=ny+b*d; nz=nz+c*d
    l=L2(nx,ny,nz)+1e-9; nx,ny,nz=nx/l,ny/l,nz/l
    o=scene(*to(x,y,z)); ds=np.stack([q for q,_ in o]); k=ds.argmin(0); names=[m for _,m in o]
    col=np.stack([M[m][0] for m in names])[k]; gl=np.array([M[m][1] for m in names],F)[k]; me=np.array([M[m][2] for m in names],F)[k]
    ao=np.zeros(len(I),F); w=1.
    for s in (.03,.08,.16,.28): ao+=w*np.maximum(s-f(x+nx*s,y+ny*s,z+nz*s),0); w*=.62
    ao=np.clip(1-1.9*ao,0,1)
    K=np.array([-.52,.70,.62]); K/=np.linalg.norm(K); sh=np.ones(len(I),F); q=np.full(len(I),.03,F)
    for _ in range(22):
        d=f(x+nx*.012+K[0]*q,y+ny*.012+K[1]*q,z+nz*.012+K[2]*q); sh=np.minimum(sh,np.clip(.5+6*d/q,0,1)); q+=np.clip(d,.02,.12)
    sh=sh*sh*(3-2*sh)
    N=np.stack([nx,ny,nz],1); nl=N@K; dif=np.clip(nl*.82+.18,0,1)*(.28+.72*sh)
    up=.5+.5*ny; amb=np.outer(up,[.62,.74,.80])+np.outer(1-up,[.40,.36,.30])
    fill=np.clip(N@(np.array([.75,.1,.65])/1.0),0,1)
    lit=np.outer(dif,[2.05,1.96,1.82])+amb*.62*ao[:,None]+np.outer(fill*ao,[.20,.22,.25])
    c=col*lit*(1-.35*me[:,None])+col*((1-np.clip(nz,0,1))**2.2*.22*ao)[:,None]
    m=c.max(1,keepdims=True)*.92; tm=1-np.exp(-m*1.30); c=c/np.maximum(c.max(1,keepdims=True),1e-6)*tm; body=c; c=c*0
    # reflections of a studio: a wide soft box above left, a strip at the right, a pale floor
    R=np.stack([2*nz*nx,2*nz*ny,2*nz*nz-1],1); ss_=lambda a,b,v:(lambda t:t*t*(3-2*t))(np.clip((v-a)/(b-a),0,1))
    bx=R@np.array([-.45,.72,.53]); soft=ss_(.80,.95,bx); strip=ss_(.86,.97,R@np.array([.93,.20,.30])); sky=ss_(-.2,1,R[:,1])
    env=soft*1.35+strip*.55+sky*.22
    fr=.045+.955*(1-np.clip(nz,0,1))**5; ref=(fr*1.0+gl*.16)*(.35+.65*sh)*ao
    c=c+(env*ref*gl*1.7)[:,None]*(1-me[:,None]+me[:,None]*col*2.2)+(me*env*.55)[:,None]*col
    H=K+np.array([0,0,1]); H/=np.linalg.norm(H); sp=np.clip(N@H,0,1); c=c+(np.power(sp,18+170*gl*gl)*gl*1.05*sh)[:,None]
    s_=1-np.exp(-np.clip(c,0,9)*.85); c=body+(1-body)*s_; c=np.clip(c,0,1)**(1/2.2)
    # a touch more colour, as tone mapping greys it
    g_=c.mean(1,keepdims=True); c=np.clip(g_+(c-g_)*1.06,0,1)
    out=np.zeros((n*n,4),F); out[I,:3]=c; out[I,3]=1
    im=out.reshape(n,n,4); im=im.reshape(size,ss,size,ss,4).mean((1,3)); a=im[...,3:]; rgb=np.where(a>0,im[...,:3]/np.maximum(a,1e-4),0)
    pic=Image.fromarray((np.concatenate([rgb,a],2)*255+.5).astype(np.uint8),'RGBA')
    if not shadow: return pic
    s=pic.split()[3]; sx=Image.new('L',s.size,0); sx.paste(s.point(lambda v:int(v*.30)),(int(size*.012),int(size*.045))); sx=sx.filter(ImageFilter.GaussianBlur(size*.030))
    base=Image.merge('RGBA',[Image.new('L',s.size,v) for v in (6,52,40)]+[sx]); return Image.alpha_composite(base,pic)
