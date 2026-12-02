from PIL import Image, ImageDraw, ImageFilter, ImageChops
import math, sys
S=2048
def turbo(x):
    x=max(0,min(1,x))
    r=34.61+x*(1172.33-x*(10793.56-x*(33300.12-x*(38394.49-x*14825.05))))
    g=23.31+x*(557.33+x*(1225.33-x*(3574.96-x*(1073.77+x*707.56))))
    b=27.2+x*(3211.1-x*(15327.97-x*(27814-x*(22569.18-x*6838.66))))
    c=lambda v:int(max(0,min(255,v)));return (c(r),c(g),c(b))
img=Image.new('RGB',(S,S),(20,22,28))
d=ImageDraw.Draw(img)
for y in range(S):
    t=y/S; d.line([(0,y),(S,y)],fill=(int(30-14*t),int(34-16*t),int(44-22*t)))
# isometric cube of dots
cx,cy,a=S/2,S*0.5,S*0.185
def iso(x,y,z):  # x,y,z in [-1,1]
    return (cx+(x-z)*a*0.866, cy+(x+z)*a*0.5 - y*a*0.95)
glow=Image.new('RGB',(S,S),(0,0,0)); g=ImageDraw.Draw(glow)
N=7
pts=[]
for i in range(N):
  for j in range(N):
    for k in range(N):
      on=[i in (0,N-1), j in (0,N-1), k in (0,N-1)].count(True)
      if on==0: continue
      x,y,z=[v/(N-1)*2-1 for v in (i,j,k)]
      # only visible faces: top (y=1), front-left (z=1), front-right (x=1)
      if not (y==1 or z==1 or x==1): continue
      depth=( (1-x)+(1-z)+(1-y) )/6
      pts.append((depth,x,y,z,on))
pts.sort(key=lambda p:-p[0])
# faint edges
E=[((1,1,1),(-1,1,1)),((1,1,1),(1,1,-1)),((1,1,1),(1,-1,1)),((-1,1,1),(-1,-1,1)),((1,1,-1),(1,-1,-1)),((-1,1,1),(-1,1,-1)),((1,1,-1),(-1,1,-1)),((-1,-1,1),(1,-1,1)),((1,-1,1),(1,-1,-1))]
for p,q in E: d.line([iso(*p),iso(*q)],fill=(70,80,95),width=8)
for depth,x,y,z,on in pts:
    col=turbo(0.92-0.8*depth)
    r=30 if on>=2 else 23
    X,Y=iso(x,y,z)
    g.ellipse([X-r*2.4,Y-r*2.4,X+r*2.4,Y+r*2.4],fill=tuple(int(c*0.45) for c in col))
    d.ellipse([X-r,Y-r,X+r,Y+r],fill=col)
glow=glow.filter(ImageFilter.GaussianBlur(22))
img=ImageChops.add(img,glow)
d=ImageDraw.Draw(img)
# scan line sweeping across cube
y0=S*0.40
band=Image.new('L',(S,S),0); bd=ImageDraw.Draw(band)
bd.rectangle([0,y0-10,S,y0+10],fill=200)
band=band.filter(ImageFilter.GaussianBlur(14))
img=Image.composite(Image.new('RGB',(S,S),(110,255,180)),img,band)
d=ImageDraw.Draw(img)
# corner brackets (viewfinder)
m,L,w=S*0.12,S*0.13,30
col=(235,240,245)
for sx,sy in [(m,m),(S-m,m),(m,S-m),(S-m,S-m)]:
    dx=1 if sx<S/2 else -1; dy=1 if sy<S/2 else -1
    d.line([(sx,sy),(sx+dx*L,sy)],fill=col,width=w); d.line([(sx,sy),(sx,sy+dy*L)],fill=col,width=w)
img.resize((1024,1024),Image.LANCZOS).save(sys.argv[1])
