import subprocess,sys,re
# scan.py img axis(h|v) pos start end -> print runs of luminance
img,axis,pos,a,b=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4]),int(sys.argv[5])
geo=f"{b-a}x1+{a}+{pos}" if axis=='h' else f"1x{b-a}+{pos}+{a}"
out=subprocess.run(['magick',img,'-crop',geo,'+repage','-colorspace','gray','txt:-'],capture_output=True,text=True).stdout
vals=[int(re.search(r': \((\d+)',l).group(1)) if ': (' in l else None for l in out.splitlines()[1:]]
vals=[v for v in vals if v is not None]
runs=[];start=0
for i in range(1,len(vals)+1):
    if i==len(vals) or abs(vals[i]-vals[start])>3:
        runs.append((a+start,a+i-1,vals[start]));start=i
for r in runs:
    if r[1]-r[0]>=6: print(f"{r[0]}-{r[1]} ({(r[1]-r[0]+1)/2:.1f}pt) lum={r[2]}")
