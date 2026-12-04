#!/bin/zsh
# snap.sh <pid> <wid> <outprefix>
cua-driver call get_window_state "{\"pid\":$1,\"window_id\":$2,\"tree_format\":\"elements\",\"max_elements\":2000,\"timeout_ms\":5000,\"max_image_dimension\":0,\"screenshot_out_file\":\"$3.png\",\"session\":\"parity-cli\"}" > $3-ax.json 2>&1
python3 - "$3-ax.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
if 'elements' not in d: print(json.dumps(d)[:400]); sys.exit()
print('elements',len(d['elements']),'obs',len(d.get('observations',[])),'img',d.get('screenshot_width'),d.get('screenshot_height'))
PY
