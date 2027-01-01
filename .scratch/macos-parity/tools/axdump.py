import json,sys
d=json.load(open(sys.argv[1])); lim=int(sys.argv[2]) if len(sys.argv)>2 else 400
rows=[]
for e in d['elements']+d.get('observations',[]):
    f=e.get('frame');
    if not f: continue
    rows.append((f['y'],f['x'],e['role'],e.get('subrole',''),(e.get('label') or e.get('description') or e.get('title') or '')[:40],f['w'],f['h'],e.get('value','') if isinstance(e.get('value'),str) else ''))
rows.sort()
for r in rows[:lim]:
    print(f"y{r[0]:7.1f} x{r[1]:7.1f} w{r[5]:7.1f} h{r[6]:6.1f} {r[2]}/{r[3]} '{r[4]}'")
