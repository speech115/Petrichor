import subprocess, sys, numpy as np, json
f=sys.argv[1]; y0,y1=int(sys.argv[2]),int(sys.argv[3]); thr=float(sys.argv[4])
W,H=3456,2168
pts=subprocess.run(['ffprobe','-v','error','-select_streams','v','-show_entries','frame=best_effort_timestamp_time','-of','csv=p=0',f],capture_output=True,text=True).stdout.split()
p=subprocess.Popen(['ffmpeg','-v','error','-i',f,'-fps_mode','passthrough','-vf',f'crop={W}:{y1-y0}:0:{y0},format=gray','-f','rawvideo','-'],stdout=subprocess.PIPE)
h=y1-y0; out=[]
i=0
while True:
  b=p.stdout.read(W*h)
  if len(b)<W*h: break
  a=np.frombuffer(b,np.uint8).reshape(h,W)
  med=np.median(a[:,2000:],axis=0)
  # edge: first x (from left within 2000..) where next 30 columns all >= thr
  ok=(med>=thr).astype(int); c=np.convolve(ok,np.ones(30,int),'valid')
  idx=np.argmax(c==30) if (c==30).any() else -1
  out.append((float(pts[i]), int(2000+idx) if idx>=0 else None)); i+=1
json.dump(out,open(f+'.edge.json','w'))
prev=None
for t,x in out:
  if x!=prev: print(f'{t:.4f} {x}'); prev=x
