"""Draws the AfyaMkononi tile icons for both apps (product owner, 2026-12-26).

    python make_icons.py            all of them, into apps/*/assets/tiles
    python make_icons.py book,peer  only these

Original shapes, drawn here from code: a shield with the ribbon, a heart
bubble, beadwork and so on. Every icon ends up at the same visual size."""
from renderer import *
heart_p=path((24,40),(14,33,5,26.5,5,17),(5,10,10,6.5,14.8,6.5),(19,6.5,22.4,9,24,13),(25.6,9,29,6.5,33.2,6.5),(38,6.5,43,10,43,17),(43,26.5,34,33,24,40))
shield_p=path((24,3),(29,7.4,35,9,40.5,9),(42.4,9,43,10,43,12),(43,14,43,18,43,22),(43,33.5,35,41,24,45),(13,41,5,33.5,5,22),(5,18,5,14,5,12),(5,10,5.6,9,7.5,9),(13,9,19,7.4,24,3))
pin_p=path((24,46),(20,39,7.5,29.5,7.5,18.5),(7.5,9,15,2.5,24,2.5),(33,2.5,40.5,9,40.5,18.5),(40.5,29.5,28,39,24,46))
play_p=path((17,9),(17,6,20,5,22.4,6.6),(28,10,34,14.5,40,19.5),(43,22,43,26,40,28.5),(34,33.5,28,38,22.4,41.4),(20,43,17,42,17,39),(17,29,17,19,17,9))
HEART,SHIELD,PIN,PLAY=[Flat(p) for p in (heart_p,shield_p,pin_p,play_p)]
def sc(p,k,dx=0,dy=0): return [(x*k+dx,y*k+dy) for x,y in p]
SHIELD_IN=Flat(sc(shield_p,.76,0,.02)); SH_BEADS=Flat(dots=along(sc(shield_p,.885,0,.012),26))
def heart(x,y,z,cx,cy,cz,s,h,r): return ext(HEART((x-cx)/s,(y-cy)/s)*s,z-cz,h,r)
def bubble(x,y,z,c,h,rc,re,left=True):
    b=slab(x,y,z,c,h,rc,re); s=-1 if left else 1
    t=cap(x,y,z,(c[0]+s*h[0]*.50,c[1]-h[1]*.6,c[2]),(c[0]+s*h[0]*.72,c[1]-h[1]*1.26,c[2]),.10)
    t2=cap(x,y,z,(c[0]+s*h[0]*.22,c[1]-h[1]*.7,c[2]),(c[0]+s*h[0]*.70,c[1]-h[1]*1.22,c[2]),.11)
    return smin(b,smin(t,t2,.12),.14)
def plus(x,y,z,c,s,w,h,r): return np.minimum(slab(x,y,z,c,(s,w,h),w*.55,r),slab(x,y,z,c,(w,s,h),w*.55,r))

def prevention(x,y,z):
    rib=bez((-.29,-.50),(-.10,-.22),(.19,.10),(.17,.31),12)+bez((.17,.31),(.15,.56),(-.15,.56),(-.17,.31),12)+bez((-.17,.31),(-.19,.10),(.10,-.22),(.29,-.50),12)+[(.29,-.50)]
    P=[(a,b+.02,.30+.05*min(1,max(0,(i-10)/16))) for i,(a,b) in enumerate(rib)]
    r=tube(x,y,(z-.33)*1.5+.33,P,.082)*.8
    return [(ext(SHIELD(x,y),z,.22,.12),'green'),(ext(SHIELD_IN(x,y),z-.20,.08,.05),'white'),(L2(SH_BEADS(x,y),z-.215)-.052,'gold'),(r,'red')]
def chat(x,y,z,icon='heart'):
    xb,yb=x,y
    o=[(bubble(xb,yb,z,(.34,.40,-.20),(.58,.42,.16),.30,.12,False),'mint'),(bubble(x,y,z,(-.20,-.10,.16),(.74,.55,.19),.36,.14),'coral')]
    if icon=='heart': o.append((heart(x,y,z,-.20,-.10,.36,.40,.075,.06),'white'))
    else:
        for i,m in enumerate(('white','gold','white')): o.append((ball(x,y,z,-.55+.35*i,-.10,.36,.115),m))
    for i in range(3): o.append((ball(x,y,z,.42+.22*i,.50,-.04,.062),'deep'))
    return o
def cal(x,y,z,face,head='green',page='white'):
    d=slab(x,y,z,(0,-.06,0),(.84,.80,.17),.24,.09)
    top=np.maximum(slab(x,y,z,(0,-.06,.01),(.865,.825,.195),.26,.09),-(y-.34))
    o=[(d,page),(top,head)]
    for s in (-.42,0,.42): o.append((torus(*(lambda a,b,c:(b,c,a))(x-s,y-.76,z),(0,0,0),.15,.045),'gold'))
    return o+face(x,y,z)
def book(x,y,z):
    return cal(x,y,z,lambda x,y,z:[(heart(x,y,z,0,-.27,.19,.47,.075,.06),'red'),(plus(x,y,z,(0,-.24,.27),.17,.055,.05,.03),'white')])
def bookchat(x,y,z):
    # a chat, booked for a day: the calendar behind, the talk in front
    k=.80; o=cal((x+.20)/k,(y-.14)/k,(z+.10)/k,lambda x,y,z:[(np.minimum.reduce([slab(x,y,z,(-.42+.42*i,.10-.36*j,.19),(.11,.10,.04),.05,.03) for i in range(3) for j in range(2)]),'mint')])
    o=[(d*k,m) for d,m in o]
    o.append((bubble(x,y,z,(.30,-.34,.24),(.60,.44,.17),.30,.13,False),'coral'))
    for i in range(3): o.append((ball(x,y,z,.02+.28*i,-.34,.42,.092),'white'))
    return o
def person(x,y,z,cx,cz,skin,shirt,s=1.,oy=0):
    x=(x-cx)/s;y=(y-oy)/s;z=(z-cz)/s
    head=ell(x,y,z,0,.38,0,.30,.33,.30); neck=cap(x,y,z,(0,.05,0),(0,-.1,0),.13)
    body=np.maximum(ell(x,y,z,0,-.86,0,.60,.80,.40),-(y+.86))
    b=[]
    for i in range(9):
        a=D(200+17.5*i); b.append(((.27*math.cos(a)),-.055+.13*math.sin(a),.235+.10*abs(math.sin(a))))
    return head*s,np.minimum(head,neck)*s,body*s,b,(x,y,z)
def beads(x,y,z,b,s,cols,r=.05):
    return [(np.minimum.reduce([ball(x,y,z,*p,r) for p in b[i::len(cols)]])*s,c) for i,c in enumerate(cols)]
def peer(x,y,z):
    k=.84; x,y,z=(x+.05)/k,(y+.02)/k,z/k
    o=[]
    def one_(cx,oy,cz,s,skin,shirt,cols):
        a,c,e=(x-cx)/s,(y-oy)/s,(z-cz)/s
        head=ell(a,c,e,0,.30,.02,.33,.35,.32); ears=np.minimum(ball(a,c,e,-.33,.27,0,.075),ball(a,c,e,.33,.27,0,.075))
        body=np.maximum(ell(a,c,e,0,-.86,0,.62,.82,.42),-(c+.86))
        neck=cap(a,c,e,(0,.02,0),(0,-.12,0),.14)
        b=[(.29*math.cos(D(q)),-.10+.10*math.sin(D(q)),.245+.10*abs(math.sin(D(q)))) for q in np.linspace(200,340,9)]
        return a,c,e,np.minimum(np.minimum(head,ears),neck),body,b
    s=1.06; a,c,e,sk,bd,b=one_(-.30,-.04,.16,s,'skin','coral',0)
    o+=[(sk*s,'skin'),(bd*s,'coral')]
    # braids: a rounded cap swept back, a bun, two side braids of beads
    cap_=np.maximum(ell(a,c,e,0,.36,-.05,.385,.385,.37),-(.62*(c-.36)-.75*(e-.12)+.0)*1)
    cap_=np.maximum(ell(a,c,e,0,.36,-.04,.385,.385,.375),-((c-.44)*.80-(e-.10)*.60))
    bun=ball(a,c,e,.02,.80,-.10,.20)
    br=np.minimum.reduce([ball(a,c,e,-.37,.22-.105*i,.03,.062) for i in range(4)]+[ball(a,c,e,.37,.22-.105*i,.03,.062) for i in range(4)])
    o.append((np.minimum(np.minimum(cap_,bun),br)*s,'hair')); o.append((np.minimum(ball(a,c,e,-.37,-.21,.03,.058),ball(a,c,e,.37,-.21,.03,.058))*s,'gold'))
    o+=beads(a,c,e,b,s,('gold','white','deep'),.052)
    s=.94; a,c,e,sk,bd,b=one_(.50,-.14,-.34,s,'skin2','green',0)
    o+=[(sk*s,'skin2'),(bd*s,'green')]
    cap2=np.maximum(ell(a,c,e,0,.36,-.04,.365,.385,.365),-((c-.46)*.86-(e-.10)*.50)); o.append((cap2*s,'hair'))
    o.append((heart(x,y,z,.62,.70,.02,.26,.09,.07),'red')); return [(d*k,m) for d,m in o]
def bell(x,y,z):
    x,y=rot(x,y,D(-12)); r=L2(x,z)
    prof=Flat_BELL(np.minimum(r,1.4),y)
    b=prof; band=np.maximum(np.abs(L2(x,z)-(.60+.0*y))-.0,0)
    o=[(b,'gold'),(ball(x,y,z,0,-.74,0,.19),'red'),(torus(x,z,y,(0,0,.84),.12,.055),'green')]
    # a beaded band round the rim
    n=16; a=np.arctan2(z,x); k=np.round(a/(2*math.pi/n))*(2*math.pi/n); R=.655
    d=L2(x-R*np.cos(k),y+.30,z-R*np.sin(k)); ev=np.mod(np.round(a/(2*math.pi/n)),2)
    o+=[(np.where(ev==0,d-.075,.12+d*.3),'green'),(np.where(ev==1,d-.075,.12+d*.3),'white')]
    return o
def bellprof():
    R=bez((0,.80),(.22,.80),(.40,.74),(.46,.50))+bez((.46,.50),(.50,.28),(.50,.0),(.60,-.22))+bez((.60,-.22),(.66,-.36),(.76,-.42),(.80,-.50))+bez((.80,-.50),(.82,-.60),(.74,-.63),(.62,-.63),5)+[(0,-.63)]
    return Flat([(-a,b) for a,b in R[1:-1]][::-1]+R)
Flat_BELL=bellprof()
def records(x,y,z):
    o=[(np.minimum(slab(x,y,z,(0,-.02,-.20),(.88,.66,.07),.16,.05),slab(x,y,z,(-.46,.60,-.20),(.40,.20,.07),.13,.05)),'deep')]
    a,b=rot(x-.05,y-.18,D(-4)); o+=[(slab(a,b,z,(0,0,-.02),(.68,.68,.05),.10,.03),'white'),(slab(a,b,z,(-.18,.44,.04),(.32,.045,.03),.04,.02),'mint'),(slab(a,b,z,(-.02,.28,.04),(.48,.04,.03),.04,.02),'grey')]
    yy,zz=rot(y+.80,z-.10,D(14)); o.append((slab(x,yy,zz,(0,.52,.04),(.90,.52,.09),.17,.06),'green'))
    e=[(-.58,.50),(-.30,.50),(-.14,.76),(.10,.24),(.26,.50),(.58,.50)]; o.append((tube(x,yy,zz,[(p,q,.14) for p,q in e],.052),'white')); return o
def videos(x,y,z):
    a,b=rot(x-.44,y-.44,D(-10)); o=[(slab(a,b,z,(0,0,-.24),(.46,.46,.11),.16,.07),'white'),(tube(a,b,z,[(-.10,.12,-.11),(.03,-.01,-.11),(.28,.27,-.11)],.062),'green')]
    o+=[(slab(x,y,z,(-.12,-.18,.10),(.82,.62,.19),.26,.11),'violet'),(slab(x,y,z,(-.12,-.18,.22),(.66,.46,.10),.17,.05),'lilac'),(ext(PLAY((x+.13)/.36,(y+.18)/.36)*.36,z-.36,.09,.07),'white')]
    return o
def clinic(x,y,z):
    x,y,z=x/.88,(y-.06)/.88,z/.88
    o=[(np.maximum(ell(x,y,z,0,-.86,0,1.02,.22,.72),-(y+.90)),'mint')]
    o+=[(box(x,y,z,(-.10,-.32,0),(.60,.50,.38),.05),'white'),(box(x,y,z,(-.10,.20,0),(.68,.085,.46),.05),'green'),(box(x,y,z,(-.10,-.60,.38),(.15,.24,.04),.03),'teal')]
    for s in (-.46,.26): o.append((box(x,y,z,(s,-.18,.38),(.115,.12,.03),.03),'sky'))
    o.append((disc(x,y,z,(-.10,.40,.12),.23,.09,.05),'white')); o.append((plus(x,y,z,(-.10,.40,.21),.145,.052,.05,.03),'red'))
    s=.44; px,py,pz=(x-.62)/s,(y-.02)/s,(z-.46)/s
    o+=[(ext(PIN(px,py),pz,.26,.22)*s,'coral'),(ball(px,py,pz,0,.25,.20,.34)*s,'white')]
    for a,b in ((-.80,.30),(-.92,.05)): o.append((ball(x,y,z,a,-.68,b,.15),'green'))
    return [(d*.88,m) for d,m in o]
def more(x,y,z):
    o=[(box(x,y,z,(-.42,.42,0),(.34,.34,.26),.13),'green'),(box(x,y,z,(-.42,-.42,0),(.34,.34,.26),.13),'coral'),(box(x,y,z,(.42,-.42,0),(.34,.34,.26),.13),'mint')]
    a,b=rot(x-.42,y-.42,D(45)); o.append((box(a,b,z,(0,0,.06),(.30,.30,.26),.11),'gold')); return o
def clock(x,y,z,c=(0,0,0),s=1.,rim='green'):
    x,y,z=(x-c[0])/s,(y-c[1])/s,(z-c[2])/s
    o=[(disc(x,y,z,(0,0,0),.84,.20,.11)*s,rim),(disc(x,y,z,(0,0,.17),.66,.06,.03)*s,'white'),(cap(x,y,z,(0,0,.27),(0,.42,.27),.055)*s,'ink'),(cap(x,y,z,(0,0,.27),(.29,-.17,.27),.055)*s,'red'),(ball(x,y,z,0,0,.28,.09)*s,'gold')]
    o.append((np.minimum.reduce([ball(x,y,z,.53*math.cos(a),.53*math.sin(a),.235,.042) for a in (0,math.pi/2,math.pi,-math.pi/2)])*s,'gold')); return o
def today(x,y,z):
    def face(x,y,z):
        o=[(disc(x,y,z,(0,-.27,.16),.27,.09,.06),'gold')]
        o.append((np.minimum.reduce([ball(x,y,z,.42*math.cos(a),-.27+.42*math.sin(a),.18,.058) for a in np.arange(8)*math.pi/4]),'amber')); return o
    return cal(x,y,z,face)
def upcoming(x,y,z):
    o=clock(x,y,z,(0,-.06,0),1.02,'amber')
    for s in (-1,1): o+= [(ball(x,y,z,s*.52,.80,-.02,.22),'amberd'),(cap(x,y,z,(s*.50,-.78,-.02),(s*.62,-.96,-.02),.085),'amberd')]
    return o
def camera(x,y,z):
    lens=np.maximum(np.abs(z)-.0,0)
    fx=Flat_LENS(x,y)
    return [(slab(x,y,z,(-.24,-.06,0),(.70,.54,.28),.24,.13),'green'),(ext(fx,z,.22,.12),'mint'),(disc(x,y,z,(-.34,-.06,.26),.33,.07,.04),'white'),(ext(PLAY((x+.35)/.21,(y+.06)/.21)*.21,z-.34,.07,.045),'coral'),(ball(x,y,z,.24,.26,.26,.085),'red'),(cap(x,y,z,(-.52,.60,0),(.04,.60,0),.085),'gold')]
Flat_LENS=Flat([(.52,.16),(.92,.42),(1.0,.36),(1.0,-.48),(.92,-.54),(.52,-.28)])
def done(x,y,z):
    a=np.arctan2(y-.14,x); r=L2(x,y-.14); d=(r-.72-.045*np.cos(12*a))*.9
    o=[(slab(*rot(x+.30,y+.62,D(-18)),z,(0,0,-.12),(.17,.36,.06),.03,.03),'coral'),(slab(*rot(x-.30,y+.62,D(18)),z,(0,0,-.12),(.17,.36,.06),.03,.03),'coral')]
    n=16; k=np.round(a/(2*math.pi/n))*(2*math.pi/n)
    o+=[(ext(d,z,.20,.11),'green'),(disc(x,y,z,(0,.14,.17),.52,.06,.03),'white'),(L2(x-.60*np.cos(k),y-.14-.60*np.sin(k),z-.20)-.05,'gold'),(tube(x,y,z,[(-.24,.13,.28),(-.07,-.04,.28),(.27,.32,.28)],.085),'green')]
    return o
def clipboard(x,y,z):
    o=[(slab(x,y,z,(0,-.06,0),(.70,.86,.11),.18,.07),'green'),(slab(x,y,z,(0,-.10,.10),(.57,.71,.05),.09,.03),'white'),(slab(x,y,z,(0,.76,.12),(.30,.13,.11),.09,.05),'gold'),(ball(x,y,z,0,.88,.12,.12),'gold')]
    for i,m in enumerate(('green','green','mint')):
        yy=.30-.36*i; o+=[(ball(x,y,z,-.34,yy,.16,.105),m),(slab(x,y,z,(.12,yy,.15),(.27,.05,.035),.045,.02),'grey')]
    return o
QM=bez((-.20,.17),(-.20,.46),(.21,.48),(.21,.20))+bez((.21,.20),(.21,.05),(0,.04),(0,-.17))+[(0,-.17)]
def question(x,y,z):
    return [(bubble(x,y,z,(.36,.42,-.20),(.56,.40,.16),.30,.12,False),'cream'),(bubble(x,y,z,(-.18,-.08,.16),(.76,.60,.19),.36,.14),'amber'),(tube(x,y,z,[(a-.18,b-.05,.37) for a,b in QM],.082),'white'),(ball(x,y,z,-.18,-.42,.37,.095),'white')]
def avail(x,y,z):
    def face(x,y,z):
        o=[]
        for i,(a,b) in enumerate(((-.50,.10),(-.10,.10),(.30,.10),(-.50,-.26),(-.10,-.26),(-.50,-.60))): o.append((slab(x,y,z,(a,b,.17),(.125,.105,.045),.05,.03),'mint' if i%2 else 'green'))
        return o
    return cal(x,y,z,face)+clock(x,y,z,(.52,-.52,.30),.52,'amber')
def history(x,y,z):
    o=records(x,y,z)[:-1]; return o+clock(x,y,z,(.0,-.34,.36),.46,'gold')
ICONS=dict(prevention=prevention,chat=chat,book=book,bookchat=bookchat,peer=peer,bell=bell,records=records,videos=videos,clinic=clinic,more=more,today=today,upcoming=upcoming,camera=camera,done=done,clipboard=clipboard,question=question,chats=lambda x,y,z:chat(x,y,z,'dots'),avail=avail,history=history)
PATIENT=dict(bookchat='bookchat',prevention='prevention',support_chat='chat',book='book',peer='peer',reminders='bell',records='records',videos='videos',facilities='clinic',more='more')
DOCTOR=dict(today='today',upcoming='upcoming',in_progress='camera',completed='done',appointments='clipboard',questions='question',chats='chats',availability='avail',history='history')
SIZE=320          # pixels; the largest use is about 100 points at 3 pixels each
AREA,SIDE=.72,.86 # of the picture: the same area for all, no side longer

def one(job):
    """draws one icon large, trims it, and sets it at the common size over its shadow"""
    name,shape,out=job
    im=render(ICONS[shape],560,2,zoom=1.34,shadow=False); im=im.crop(im.getchannel('A').point(lambda v:255*(v>40)).getbbox())
    k=min(AREA/math.sqrt(im.width*im.height),SIDE/max(im.size))*SIZE
    im=im.resize((round(im.width*k),round(im.height*k)),Image.LANCZOS)
    pic=Image.new('RGBA',(SIZE,SIZE),(6,52,40,0)); at=((SIZE-im.width)//2,round((SIZE-im.height)/2-SIZE*.018))
    s=Image.new('L',pic.size,0); s.paste(im.getchannel('A').point(lambda v:int(v*.30)),(at[0]+round(SIZE*.010),at[1]+round(SIZE*.036))); s=s.filter(ImageFilter.GaussianBlur(SIZE*.024))
    pic.putalpha(s); top=Image.new('RGBA',pic.size,(0,0,0,0)); top.paste(im,at); pic=Image.alpha_composite(pic,top)
    pic.save(out,'WEBP',quality=88,alpha_quality=90,method=6); return name,im.size

if __name__=='__main__':
    import sys,os
    from concurrent.futures import ProcessPoolExecutor
    apps=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..','..','apps')
    only=sys.argv[1].split(',') if len(sys.argv)>1 else None; jobs=[]
    for app,icons in (('mobile_patient',PATIENT),('mobile',DOCTOR)):
        folder=os.path.join(apps,app,'assets','tiles'); os.makedirs(folder,exist_ok=True)
        jobs+=[(n,s,os.path.join(folder,n+'.webp')) for n,s in icons.items() if not only or n in only]
    with ProcessPoolExecutor(min(8,os.cpu_count() or 1)) as pool:
        for name,size in pool.map(one,jobs): print(name,size)
