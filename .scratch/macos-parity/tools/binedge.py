import sys, struct, numpy as np
f=open(sys.argv[1],'rb'); r0,r1=int(sys.argv[2]),int(sys.argv[3]); thr=float(sys.argv[4]); x0=int(sys.argv[5]) if len(sys.argv)>5 else 1000
prev=None; t0=None; out=[]
while True:
  h=f.read(16)
  if len(h)<16: break
  t,w,hh=struct.unpack('<dII',h); a=np.frombuffer(f.read(w*hh),np.uint8).reshape(hh,w)
  if t0 is None: t0=t
  med=np.median(a[r0:r1,x0:],axis=0); ok=(med>=thr).astype(int); c=np.convolve(ok,np.ones(15,int),'valid')
  x=int(x0+np.argmax(c==15)) if (c==15).any() else None
  out.append((t-t0,x))
  if x!=prev: print(f'{t-t0:.4f} {x}'); prev=x
