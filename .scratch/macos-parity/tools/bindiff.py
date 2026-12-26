import sys, struct, numpy as np
f=open(sys.argv[1],'rb'); fr=[]
while True:
  h=f.read(16)
  if len(h)<16: break
  t,w,hh=struct.unpack('<dII',h); fr.append((t,np.frombuffer(f.read(w*hh),np.uint8).reshape(hh,w).astype(np.int16)))
t0=fr[0][0]; x0=int(sys.argv[2]) if len(sys.argv)>2 else 0
# change between consecutive frames, region x>=x0
prev=None
for t,a in fr:
  if prev is not None:
    d=np.abs(a[:,x0:]-prev[:,x0:]); ch=(d>6).mean()*100
    if ch>0.05: print(f'{t-t0:.4f} changed%={ch:.2f}')
  prev=a
