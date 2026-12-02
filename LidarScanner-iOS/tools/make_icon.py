from PIL import Image, ImageDraw, ImageFilter
import math, sys
S=2048; out=sys.argv[1]
def turbo(x):
    x=max(0,min(1,x))
    r=34.61+x*(1172.33-x*(10793.56-x*(33300.12-x*(38394.49-x*14825.05))))
    g=23.31+x*(557.33+x*(1225.33-x*(3574.96-x*(1073.77+x*707.56))))
    b=27.2+x*(3211.1-x*(15327.97-x*(27814-x*(22569.18-x*6838.66))))
    c=lambda v:int(max(0,min(255,v)))
    return (c(r),c(g),c(b))
# background: vertical gradient graphite -> near black
img=Image.new('RGB',(S,S))
px=img.load()
for y in range(S):
    t=y/S
    col=(int(28-14*t),int(32-16*t),int(40-20*t))
    for x in range(S): px[x,y]=col
d=ImageDraw.Draw(img)
# perspective dot grid (road surface) — point cloud
hy=S*0.50  # horizon
cx=S/2
glow=Image.new('RGB',(S,S),(0,0,0)); gd=ImageDraw.Draw(glow)
rows=16
for j in range(rows):
    z=1.0+j*0.55                 # distance
    y=hy+ (S*0.62)/z             # screen y
    if y>S*1.02: continue
    depth=(z-1)/(rows*0.55)      # 0 near ... 1 far
    col=turbo(0.95-0.85*depth)
    n=int(9+j*2.2)
    half=S*0.95/z*1.6
    rad=max(4, 34/z)
    for i in range(-n,n+1):
        x=cx+ i/n*half
        if x<-50 or x>S+50: continue
        # pothole dip: darken dots near a spot
        gd.ellipse([x-rad*2.2,y-rad*2.2,x+rad*2.2,y+rad*2.2],fill=tuple(int(c*0.35) for c in col))
        d.ellipse([x-rad,y-rad,x+rad,y+rad],fill=col)
glow=glow.filter(ImageFilter.GaussianBlur(18))
img=Image.blend(img, Image.composite(glow,img,Image.new('L',(S,S),0)),0)  # placeholder no-op
img=Image.fromarray if False else img
from PIL import ImageChops
img=ImageChops.add(img,glow)
d=ImageDraw.Draw(img)
# scan beam: fan from sensor to the grid
sx,sy=cx,S*0.30
beam=Image.new('L',(S,S),0); bd=ImageDraw.Draw(beam)
bd.polygon([(sx,sy),(cx-S*0.62,S*1.0),(cx+S*0.62,S*1.0)],fill=46)
beam=beam.filter(ImageFilter.GaussianBlur(30))
img=Image.composite(Image.new('RGB',(S,S),(120,255,190)),img,beam)
d=ImageDraw.Draw(img)
# sensor (LiDAR lens): rings
for r,col in [(250,(58,64,74)),(214,(16,18,22)),(150,(34,38,46)),(118,(8,9,11))]:
    d.ellipse([sx-r,sy-r,sx+r,sy+r],fill=col)
# lens highlight
d.ellipse([sx-70,sy-80,sx-20,sy-30],fill=(90,100,115))
# emitter dot green
d.ellipse([sx-26,sy-26,sx+26,sy+26],fill=(54,210,122))
# scan arcs above sensor (signal)
for k,(r,w) in enumerate([(330,26),(410,22),(490,18)]):
    a=200-k*55
    d.arc([sx-r,sy-r,sx+r,sy+r],start=215,end=325,fill=(54,210,122,a),width=w)
img=img.resize((1024,1024),Image.LANCZOS)
img.save(out)
